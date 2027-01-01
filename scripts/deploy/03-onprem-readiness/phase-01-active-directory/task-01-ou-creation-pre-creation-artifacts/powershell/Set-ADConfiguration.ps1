<#
.SYNOPSIS
    Prepares Active Directory for Azure Local from infrastructure.yml: the dedicated OU and the LCM deployment user, and, when the file asks,
    the computer objects of the machines and the cluster.

.DESCRIPTION
    Phase 01 (Active Directory), Task 01. Azure Local needs a dedicated organizational unit (OU) with group policy inheritance blocked, and a
    deployment (LCM) user that has the rights on that OU (Microsoft Learn: Prepare Active Directory for Azure Local deployment). Microsoft's
    own module does this: New-HciAdObjectsPreCreation of AsHciADArtifactsPreCreationTool (Install-Module AsHciADArtifactsPreCreationTool
    -Repository PSGallery). This script calls that cmdlet with the OU and the LCM user of the file, so the toolkit builds nothing of its own.

    The LCM user name and the OU are the keys of the file; the password is read through the secret resolver
    (scripts/common/secrets/AzlSecret.psm1) from the reference in identity.active_directory.lcm_user.password, in memory only.

    Microsoft's cmdlet creates only the OU itself, inside a parent that must already exist (it checks the parent first and stops when it is
    missing). Learn recommends one OU per instance under a single parent OU when many instances are deployed. So before the cmdlet runs, the
    script checks every parent OU of identity.active_directory.ou_path, from the domain down. When one is missing:
        identity.active_directory.create_parent_ous true     the missing parent OUs are created, top-down, with New-ADOrganizationalUnit
                                                              (protected from accidental deletion, the cmdlet's default) and Block Inheritance
                                                              is set on them
        false or not set (default)                            the script stops with exit 1, names the first missing parent and changes nothing
    A parent OU that exists is never changed. A parent OU the script creates gets Block Inheritance (gPOptions 1), as Learn recommends for the
    parent and the instance OU; Microsoft's cmdlet blocks it on the instance OU itself. Nothing else is set on a created parent.

    When identity.active_directory.precreate_computer_objects is true, the script also creates a computer object for each machine (nodes[].name)
    and the cluster (cluster.name) in the OU, as Microsoft Learn allows instead of letting the deployment create them (Custom Active Directory
    configuration for your Azure Local instance; Prestage cluster computer objects). The cluster object is created disabled, as that page says.
    The LCM user creates these objects (Learn: they can be precreated "using the deployment user"), so it owns them. It has to: Microsoft's
    preparation gives the LCM user read, create and delete on the OU, not the right to reset the password of an object another account created,
    and a join that reuses such an object is refused (Learn: Active Directory domain join permissions, Reusing computer accounts during domain
    join, https://learn.microsoft.com/windows-server/identity/ad-ds/manage/active-directory-domain-join-permissions). An object that exists
    with another owner is left alone and a warning names its owner.
    Without the key, or with false, the objects are created by the OS configuration (the domain join) and the deployment.

    Idempotent. When the OU and the LCM user both exist, nothing is sent to the preparation module. When only one of the two exists, the
    script stops and says so: the module creates both, and a half-made preparation has to be looked at by a person. A computer object that
    exists is reported and left alone. -WhatIf changes nothing. The script never deletes anything.

    With scenario.identity local_identity the instance has no Active Directory: the script does nothing and exits 0.

    The script asks nothing and signs in nowhere. It needs the ActiveDirectory module (Remote Server Administration Tools or a domain
    controller) and the right to create an OU and a user in the domain.

    Who runs New-HciAdObjectsPreCreation: Microsoft's cmdlet takes no credential for the directory, it runs as the account of the session. So
    without -Credential the script calls it as the account that runs the script (which needs the AsHciADArtifactsPreCreationTool module
    here). With -Credential the script opens a PowerShell session on -PreparationHost (default: the domain, which a domain controller
    answers) as that account and runs the cmdlet there, so a management host that is not signed in as a domain administrator (for example
    under Run Command as SYSTEM) can still create the OU and the LCM user. The AsHciADArtifactsPreCreationTool module must then be
    installed on that host; the script checks it first and stops with the install command when it is not. The LCM password goes to the
    session as a secure string and is never written or shown.

    Values come only from infrastructure.yml (read through Import-AzlInfrastructure):
        scenario.identity
        identity.active_directory.domain_fqdn, .ou_path, .lcm_user.username, .lcm_user.password, .precreate_computer_objects,
        .create_parent_ous
        cluster.name, nodes[].name                  (only with precreate_computer_objects)

    Exit codes: 0 the OU, the user (and the objects) are in place (created now, already there, or planned under -WhatIf); 1 a precondition or a
    call failed (module missing, domain not reachable, a half-made preparation, a parent OU missing and not to be created, the secret could not
    be read); 2 a value in the file is missing or not usable (no domain, an OU that is not in the domain or not inside OUs, a user name
    Microsoft does not allow, no password reference).

.PARAMETER InfrastructureFile
    The master infrastructure.yml (schema 5). Only the keys above are read; the whole file is not validated here.

.PARAMETER Credential
    Optional. The account that creates the objects. Without it the account that runs the script is used. With it, the preparation runs in a
    session opened as this account (see the description).

.PARAMETER PreparationHost
    Optional. The computer (a domain controller) on which the session for -Credential is opened. Default: identity.active_directory.domain_fqdn.

.PARAMETER LogPath
    Optional. Also append the progress lines to this file. Keep it out of the repository.

.EXAMPLE
    ./Set-ADConfiguration.ps1 -InfrastructureFile ./infrastructure.yml -WhatIf

    Shows what would be created, and creates nothing.

.EXAMPLE
    ./Set-ADConfiguration.ps1 -InfrastructureFile ./infrastructure.yml

    Creates the OU and the LCM user. Run it again: both are reported as AlreadyExists.

.EXAMPLE
    # infrastructure.yml: identity.active_directory.ou_path OU=azl-01,OU=AzureLocal,DC=contoso,DC=com and create_parent_ous: true
    ./Set-ADConfiguration.ps1 -InfrastructureFile ./infrastructure.yml -WhatIf

    Shows that OU=AzureLocal would be created first when it is missing, then the OU and the LCM user.
#>
#Requires -Version 7.0
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][string]$InfrastructureFile,
    [pscredential]$Credential,
    [string]$PreparationHost,
    [string]$LogPath
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$logFile = $LogPath

$common = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..', '..', '..', '..', 'common'))
Import-Module ([IO.Path]::Combine($common, 'infrastructure', 'AzlInfrastructure.psm1')) -Force
Import-Module ([IO.Path]::Combine($common, 'secrets', 'AzlSecret.psm1')) -Force

function Write-Line([string]$Text) {
    Write-Information -MessageData $Text -InformationAction Continue
    if ($logFile) { Add-Content -LiteralPath $logFile -Value ('[{0:yyyy-MM-dd HH:mm:ss}] {1}' -f (Get-Date), $Text) -WhatIf:$false }
}
function Exit-InputProblem([string]$Message) { Write-Error $Message -ErrorAction Continue; exit 2 }
function Exit-Failed([string]$Message) { Write-Error $Message -ErrorAction Continue; exit 1 }
function Get-Field($Map, [string]$Key, $Default = $null) {
    if ($Map -is [System.Collections.IDictionary] -and $Map.Contains($Key) -and $null -ne $Map[$Key] -and "$($Map[$Key])" -ne '') { return $Map[$Key] }
    $Default
}
# Escapes a value for an LDAP filter (RFC 4515).
function ConvertTo-LdapValue([string]$Value) {
    $Value.Replace('\', '\5c').Replace('*', '\2a').Replace('(', '\28').Replace(')', '\29').Replace([string][char]0, '\00')
}

# ---- the values, from infrastructure.yml only
try { $infra = Import-AzlInfrastructure -Path $InfrastructureFile -SkipValidation }
catch { Exit-InputProblem "Cannot read the infrastructure file: $($_.Exception.Message)" }

if (([string](Get-AzlInfrastructureValue -Infrastructure $infra -Path 'scenario.identity')).Trim().ToLowerInvariant() -eq 'local_identity') {
    Write-Line 'scenario.identity is local_identity: the instance has no Active Directory, so there is nothing to prepare.'
    exit 0
}
$directory = Get-AzlInfrastructureValue -Infrastructure $infra -Path 'identity.active_directory'
$domain = ([string](Get-Field $directory 'domain_fqdn' '')).Trim()
$ouPath = ([string](Get-Field $directory 'ou_path' '')).Trim()
$lcm = Get-Field $directory 'lcm_user'
$lcmName = ([string](Get-Field $lcm 'username' '')).Trim()
$lcmReference = ([string](Get-Field $lcm 'password' '')).Trim()
$precreate = [string](Get-Field $directory 'precreate_computer_objects' 'false')

if (-not $domain) { Exit-InputProblem 'identity.active_directory.domain_fqdn is missing. It is the domain that is prepared.' }
if (-not $ouPath) { Exit-InputProblem 'identity.active_directory.ou_path is missing. It is the distinguished name of the dedicated OU.' }
if ($ouPath -notmatch '^OU=') { Exit-InputProblem "identity.active_directory.ou_path '$ouPath' is not the distinguished name of an OU (it has to start with OU=)." }
if ($ouPath -match '[&"''<>]') { Exit-InputProblem "identity.active_directory.ou_path '$ouPath' has a character Microsoft does not support in the path: & `" ' < >." }
$expectedSuffix = (@($domain.Split('.') | ForEach-Object { "DC=$_" }) -join ',')
if (-not $ouPath.EndsWith($expectedSuffix, [StringComparison]::OrdinalIgnoreCase)) { Exit-InputProblem "identity.active_directory.ou_path '$ouPath' is not in the domain $domain (it has to end with $expectedSuffix)." }
if (-not $lcmName) { Exit-InputProblem 'identity.active_directory.lcm_user.username is missing. It is the deployment user the preparation creates.' }
# Microsoft Learn: 1 to 20 characters, letters, numbers, hyphens and underscores, not starting with a hyphen or a number; not "admin"; no domain.
if ($lcmName -notmatch '^[A-Za-z_][A-Za-z0-9_-]{0,19}$') { Exit-InputProblem "identity.active_directory.lcm_user.username '$lcmName' is not allowed: 1 to 20 letters, numbers, hyphens and underscores, not starting with a hyphen or a number, and no domain name." }
if ($lcmName -ieq 'admin') { Exit-InputProblem "identity.active_directory.lcm_user.username can't be 'admin'." }
if (-not $lcmReference) { Exit-InputProblem 'identity.active_directory.lcm_user.password is missing. It is the secret reference of the deployment user''s password.' }
if ($precreate.Trim().ToLowerInvariant() -notin 'true', 'false') { Exit-InputProblem "identity.active_directory.precreate_computer_objects '$precreate' is not true or false." }
$precreateObjects = $precreate.Trim().ToLowerInvariant() -eq 'true'
$createParentsText = [string](Get-Field $directory 'create_parent_ous' 'false')
if ($createParentsText.Trim().ToLowerInvariant() -notin 'true', 'false') { Exit-InputProblem "identity.active_directory.create_parent_ous '$createParentsText' is not true or false." }
$createParents = $createParentsText.Trim().ToLowerInvariant() -eq 'true'

# The parent OUs of ou_path, from the domain down. A distinguished name is split at commas that are not escaped: a comma after an even number
# of backslashes (none, or escaped backslashes such as \\) separates two parts. An OU sits in the domain or in another OU, so every part
# between the OU and the first DC= is an OU, and every part after it is a DC=.
$parts = @([regex]::Split($ouPath, '(?<=(?:^|[^\\])(?:\\\\)*),') | ForEach-Object { $_.Trim() })
$firstDc = [Array]::FindIndex([string[]]$parts, [Predicate[string]] { param($p) $p -match '^DC=' })
if ($firstDc -lt 1 -or @($parts[$firstDc..($parts.Count - 1)] | Where-Object { $_ -notmatch '^DC=' }).Count -gt 0) {
    Exit-InputProblem "identity.active_directory.ou_path '$ouPath' is not an OU inside the domain (OU=...,DC=...)."
}
$parentOus = [System.Collections.Generic.List[object]]::new()
for ($i = $firstDc - 1; $i -ge 1; $i--) {
    if ($parts[$i] -notmatch '^OU=(?<name>.+)$') { Exit-InputProblem "identity.active_directory.ou_path '$ouPath' has '$($parts[$i])' above the OU: an OU can only sit in the domain or in another OU." }
    # the name as Active Directory takes it: the escapes of the distinguished name (RFC 4514: \ before a character, or \ and two hex digits) undone
    $name = [regex]::Replace($Matches['name'], '\\([0-9A-Fa-f]{2}|.)', { param($m) $v = $m.Groups[1].Value; if ($v.Length -eq 2) { [string][char][Convert]::ToInt32($v, 16) } else { $v } })
    $parentOus.Add([pscustomobject]@{ Dn = ($parts[$i..($parts.Count - 1)] -join ','); Name = $name; ParentDn = ($parts[($i + 1)..($parts.Count - 1)] -join ',') })
}

$objectNames = [System.Collections.Generic.List[object]]::new()
if ($precreateObjects) {
    $clusterName = ([string](Get-AzlInfrastructureValue -Infrastructure $infra -Path 'cluster.name')).Trim()
    if (-not $clusterName) { Exit-InputProblem 'cluster.name is missing. It is the name of the cluster object that is pre-created.' }
    $rawNodes = Get-AzlInfrastructureValue -Infrastructure $infra -Path 'nodes'
    $nodeNames = @(@($rawNodes) | Where-Object { $_ -is [System.Collections.IDictionary] } | ForEach-Object { ([string](Get-Field $_ 'name' '')).Trim() } | Where-Object { $_ })
    if ($nodeNames.Count -eq 0) { Exit-InputProblem 'nodes[].name is empty. The machines whose objects are pre-created are listed there.' }
    foreach ($n in $nodeNames) { $objectNames.Add([pscustomobject]@{ Name = $n; Kind = 'machine'; Enabled = $true }) }
    $objectNames.Add([pscustomobject]@{ Name = $clusterName; Kind = 'cluster'; Enabled = $false })
}

# ---- preconditions (read only)
$needed = @('Get-ADOrganizationalUnit', 'Get-ADUser')
if ($Credential) { $needed += 'New-PSSession', 'Invoke-Command' } else { $needed += 'New-HciAdObjectsPreCreation' }
if ($precreateObjects) { $needed += 'Get-ADComputer', 'New-ADComputer' }
if ($createParents -and $parentOus.Count -gt 0) { $needed += 'New-ADOrganizationalUnit', 'Set-ADObject' }
foreach ($cmd in $needed) {
    if (-not (Get-Command -Name $cmd -ErrorAction SilentlyContinue)) {
        $hint = if ($cmd -eq 'New-HciAdObjectsPreCreation') { 'Install the module: Install-Module AsHciADArtifactsPreCreationTool -Repository PSGallery.' } else { 'Install the ActiveDirectory module (Remote Server Administration Tools) or run the script on a domain controller.' }
        Exit-Failed "$cmd was not found. $hint"
    }
}
$adCommon = @{ Server = $domain; ErrorAction = 'Stop' }
if ($Credential) { $adCommon.Credential = $Credential }

$rows = [System.Collections.Generic.List[object]]::new()
function Add-Row([string]$Item, [string]$Action, [string]$Detail = '') {
    $rows.Add([pscustomobject][ordered]@{ Item = $Item; Action = $Action; Detail = $Detail })
    $tag = switch ($Action) { 'Failed' { '[failed]  ' } 'AlreadyExists' { '[exists]  ' } { $_ -like 'Would*' } { '[plan]    ' } default { '[created] ' } }
    Write-Line ("{0}{1}{2}" -f $tag, $Item, $(if ($Detail) { " ($Detail)" } else { '' }))
}

# The password of the LCM user, read when it is needed (never under -WhatIf), in memory only.
function Get-LcmPassword {
    try { Get-AzlSecretValue -Reference $lcmReference -Infrastructure $infra }
    catch {
        $code = if ($_.Exception.Data.Contains('AzlExit')) { [int]$_.Exception.Data['AzlExit'] } else { 1 }
        if ($code -eq 2) { Exit-InputProblem "identity.active_directory.lcm_user.password: $($_.Exception.Message)" }
        Exit-Failed "The password of the LCM user could not be read: $($_.Exception.Message)"
    }
}

# ---- the OU and the LCM user
$ouFilter = "DistinguishedName -eq '$($ouPath.Replace("'", "''"))'"
$userFilter = "SamAccountName -eq '$lcmName'"
try {
    $ouExists = [bool](Get-ADOrganizationalUnit -Filter $ouFilter @adCommon)
    $userExists = [bool](Get-ADUser -Filter $userFilter @adCommon)
}
catch { Exit-Failed "The domain $domain could not be read: $($_.Exception.Message)" }

if ($ouExists -and $userExists) {
    Add-Row "OU $ouPath" 'AlreadyExists'
    Add-Row "LCM user $lcmName" 'AlreadyExists'
}
elseif ($ouExists -or $userExists) {
    $what = if ($ouExists) { "The OU '$ouPath' exists and the user '$lcmName' does not" } else { "The user '$lcmName' exists and the OU '$ouPath' does not" }
    Add-Row "OU $ouPath / LCM user $lcmName" 'Failed' "$what. New-HciAdObjectsPreCreation creates both, so the script stops: finish or undo the earlier preparation by hand, then run it again."
}
else {
    # ---- the parent OUs: Microsoft's cmdlet needs the parent of the OU to exist. Read from the domain down; below a missing one, none exists.
    $missingParents = [System.Collections.Generic.List[object]]::new()
    try {
        foreach ($parent in $parentOus) {
            if ($missingParents.Count -gt 0 -or -not (Get-ADOrganizationalUnit -Filter "DistinguishedName -eq '$($parent.Dn.Replace("'", "''"))'" @adCommon)) { $missingParents.Add($parent) }
        }
    }
    catch { Exit-Failed "The parent OUs of '$ouPath' could not be read in the domain ${domain}: $($_.Exception.Message)" }

    if ($missingParents.Count -gt 0 -and -not $createParents) {
        Add-Row "parent OU $($missingParents[0].Dn)" 'Failed' "It does not exist, and New-HciAdObjectsPreCreation creates the OU only inside a parent that exists. Create the parent OU by hand, or set identity.active_directory.create_parent_ous to true, then run the script again."
    }
    else {
        foreach ($parent in $missingParents) {
            if ($PSCmdlet.ShouldProcess("domain $domain", "Create the parent OU '$($parent.Dn)'")) {
                try {
                    New-ADOrganizationalUnit -Name $parent.Name -Path $parent.ParentDn @adCommon
                    # Block Inheritance: gPOptions bit 1 on the OU (what Group Policy Management sets), as Learn recommends for the parent OU.
                    Set-ADObject -Identity $parent.Dn -Replace @{ gPOptions = 1 } @adCommon
                    Add-Row "parent OU $($parent.Dn)" 'Created' 'inheritance blocked'
                }
                catch { Add-Row "parent OU $($parent.Dn)" 'Failed' $_.Exception.Message; break }
            }
            else { Add-Row "parent OU $($parent.Dn)" 'WouldCreate' }
        }

        if (@($rows | Where-Object Action -EQ 'Failed').Count -eq 0) {
            if ($PSCmdlet.ShouldProcess("domain $domain", "Create the OU '$ouPath' and the LCM user '$lcmName' (New-HciAdObjectsPreCreation)")) {
                $secure = Get-LcmPassword
                $session = $null
                try {
                    if ($Credential) {
                        # Microsoft's cmdlet runs as the account of the session: open it as -Credential, on a host that has the module.
                        $target = if ($PreparationHost) { $PreparationHost } else { $domain }
                        $session = New-PSSession -ComputerName $target -Credential $Credential -ErrorAction Stop
                        $hasModule = [bool](Invoke-Command -Session $session -ScriptBlock { [bool](Get-Module -ListAvailable -Name 'AsHciADArtifactsPreCreationTool') } -ErrorAction Stop)
                        if (-not $hasModule) { throw "The module AsHciADArtifactsPreCreationTool is not installed on $target. Install it there: Install-Module AsHciADArtifactsPreCreationTool -Repository PSGallery. Or give -PreparationHost a domain controller that has it." }
                        $remoteBlock = {
                            param([string]$LcmUser, [securestring]$LcmSecret, [string]$OuName)
                            Import-Module AsHciADArtifactsPreCreationTool -ErrorAction Stop
                            New-HciAdObjectsPreCreation -AzureStackLCMUserCredential ([pscredential]::new($LcmUser, $LcmSecret)) -AsHciOUName $OuName
                        }
                        Invoke-Command -Session $session -ScriptBlock $remoteBlock -ArgumentList $lcmName, $secure, $ouPath -ErrorAction Stop | Out-Null
                    }
                    else {
                        $lcmCredential = [pscredential]::new($lcmName, $secure)
                        New-HciAdObjectsPreCreation -AzureStackLCMUserCredential $lcmCredential -AsHciOUName $ouPath
                    }
                    Add-Row "OU $ouPath" 'Created'
                    Add-Row "LCM user $lcmName" 'Created'
                }
                catch { Add-Row "OU $ouPath / LCM user $lcmName" 'Failed' $_.Exception.Message }
                finally { if ($session) { Remove-PSSession -Session $session -ErrorAction SilentlyContinue } }
            }
            else {
                Add-Row "OU $ouPath" 'WouldCreate'
                Add-Row "LCM user $lcmName" 'WouldCreate'
            }
        }
    }
}

# ---- the computer objects, when the file asks for them. The LCM user creates them, so it owns them and the join can reuse them (see the description).
$asLcm = @{ Server = $domain; ErrorAction = 'Stop' }
$ready = @($rows | Where-Object Action -EQ 'Failed').Count -eq 0
foreach ($object in $objectNames) {
    $item = "computer $($object.Name) ($($object.Kind))"
    if (-not $ready) { Add-Row $item 'Skipped' 'the OU or the user is not in place'; continue }
    try {
        $existing = Get-ADComputer -Filter "Name -eq '$(ConvertTo-LdapValue $object.Name)'" -Properties nTSecurityDescriptor @adCommon | Select-Object -First 1
        if ($existing) {
            $descriptor = if ($existing.PSObject.Properties['nTSecurityDescriptor']) { $existing.nTSecurityDescriptor } else { $null }
            $owner = if ($descriptor) { [string]$descriptor.Owner } else { '' }
            if ($owner -and ($owner -split '\\')[-1] -ine $lcmName) {
                Add-Row $item 'AlreadyExists' "owner $owner"
                Write-Warning "The computer object $($object.Name) belongs to $owner, not to the LCM user $lcmName. The domain join or the deployment can be refused when it reuses the object (access is denied, or error 2732). If no machine uses it, delete it and run this script again; or give $lcmName the rights Microsoft Learn lists in 'Active Directory domain join permissions'."
            }
            else { Add-Row $item 'AlreadyExists' }
            continue
        }
        if ($PSCmdlet.ShouldProcess("OU $ouPath", "Create the computer object '$($object.Name)' (enabled: $($object.Enabled))")) {
            if (-not $asLcm.ContainsKey('Credential')) { $asLcm.Credential = [pscredential]::new("$lcmName@$domain", (Get-LcmPassword)) }
            New-ADComputer -Name $object.Name -Path $ouPath -Enabled $object.Enabled @asLcm
            Add-Row $item 'Created' "by $lcmName"
        }
        else { Add-Row $item 'WouldCreate' }
    }
    catch { Add-Row $item 'Failed' $_.Exception.Message }
}

$failed = @($rows | Where-Object Action -EQ 'Failed').Count
Write-Line "Summary: $(@($rows | Where-Object Action -EQ 'Created').Count) created, $(@($rows | Where-Object Action -EQ 'AlreadyExists').Count) already existed, $(@($rows | Where-Object Action -Like 'Would*').Count) planned, $failed failed."
$rows
if ($failed -gt 0) { exit 1 }
exit 0
