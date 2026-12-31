<#
.SYNOPSIS
    Prepares Active Directory and DNS for an Azure Local instance in one run: the five tasks of phase 01, in order, from infrastructure.yml.

.DESCRIPTION
    Stage 03 (on-premises readiness), phase 01 (Active Directory). Run it once per instance, before the cluster deployment pipeline. It runs
    the task scripts of this folder in their order and adds nothing of its own to the directory:

        1  task-01  Set-ADConfiguration.ps1        the dedicated OU and the LCM deployment user (Microsoft's New-HciAdObjectsPreCreation)
        2  task-02  New-ADSecurityGroups.ps1       the security groups of identity.active_directory.security_groups[]
        3  task-03  New-DnsNodeRecords.ps1         the Host (A) records of the machines, on the primary server of the zone
        4  task-04  New-BreakGlassSecret.ps1       the password of the break-glass account, generated into Key Vault (only with
                                                   -GenerateBreakGlassPassword, and only when the secret does not exist)
        5  task-04  New-ADAccounts.ps1             the optional domain join account and break-glass account
        6  task-05  Set-ADGroupMemberships.ps1     the members of the groups

    What Microsoft requires is on Microsoft Learn: Prepare Active Directory for Azure Local deployment
    (https://learn.microsoft.com/azure/azure-local/deploy/deployment-prep-active-directory) and Custom Active Directory configuration for
    your Azure Local instance (https://learn.microsoft.com/azure/azure-local/plan/configure-custom-settings-active-directory). Each task
    script names the page it follows.

    Mode Plan (the default) is the preview. Every task runs with -WhatIf: it reads the domain and the DNS zone and says what it would create.
    Nothing is created, changed or deleted, no secret value is read and none is written. A later step often depends on an object an earlier
    step would create (a group, an account). The preview says so ("an earlier step of this preview creates it") and does not call it a failure.
    Every step runs, so one preview shows everything.

    Mode Apply does the work. It stops at the first step that fails; the later steps are reported as not run. Every task is idempotent, so
    run it again after you correct the cause: what exists is reported and left alone. No task deletes or changes an existing object.

    Where to run it. On a computer that reaches a domain controller and the DNS server of the zone, with:
        ActiveDirectory module                  Remote Server Administration Tools, or a domain controller
        DnsServer module                        Remote Server Administration Tools, or a DNS server
        AsHciADArtifactsPreCreationTool         Install-Module AsHciADArtifactsPreCreationTool -Repository PSGallery (with -Credential it is
                                                needed on -PreparationHost instead)
        Az.KeyVault and an Azure sign-in        mode Apply only: the passwords are read from the secret references of the file
    The script checks these first and stops with the list of what is missing. It installs nothing.

    Values come only from infrastructure.yml, through the task scripts (see their help). This script reads scenario.identity and
    identity.active_directory.break_glass_account.password itself.

    Exit codes: 0 every step is in place (done now, already there, or planned in mode Plan); 1 a step failed or a module is missing;
    2 a value in the file is missing or not usable.

.PARAMETER InfrastructureFile
    The master infrastructure.yml (schema 5).

.PARAMETER Mode
    Plan (default): preview, changes nothing. Apply: create what is missing.

.PARAMETER Credential
    Optional. The account that creates the objects, passed to every task. Without it the account that runs the script is used.

.PARAMETER PreparationHost
    Optional. Passed to Set-ADConfiguration.ps1: the computer on which Microsoft's preparation cmdlet runs when -Credential is given.

.PARAMETER DnsServer
    Optional. Passed to New-DnsNodeRecords.ps1: the primary server of the zone, when its SOA record cannot be read.

.PARAMETER GenerateBreakGlassPassword
    Generate the password of the break-glass account into Key Vault when the secret does not exist yet. Without it the secret must exist
    before mode Apply creates the account. An existing secret is never overwritten.

.PARAMETER LogPath
    Optional. The task scripts also append their progress lines to this file. Keep it out of the repository.

.PARAMETER SummaryFile
    Optional. Append the summary table as Markdown to this file.

.EXAMPLE
    ./Invoke-ActiveDirectoryPreparation.ps1 -InfrastructureFile ./infrastructure.yml

    The preview: shows what each step would create. Changes nothing.

.EXAMPLE
    ./Invoke-ActiveDirectoryPreparation.ps1 -InfrastructureFile ./infrastructure.yml -Mode Apply -GenerateBreakGlassPassword

    Creates what is missing, in order, and stops at the first step that fails.
#>
#Requires -Version 7.0
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$InfrastructureFile,
    [ValidateSet('Plan', 'Apply')][string]$Mode = 'Plan',
    [pscredential]$Credential,
    [string]$PreparationHost,
    [string]$DnsServer,
    [switch]$GenerateBreakGlassPassword,
    [string]$LogPath,
    [string]$SummaryFile
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$common = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..', '..', 'common'))
Import-Module ([IO.Path]::Combine($common, 'infrastructure', 'AzlInfrastructure.psm1')) -Force
Import-Module ([IO.Path]::Combine($common, 'secrets', 'AzlBreakGlassSecret.psm1')) -Force

function Write-Line([string]$Text) { Write-Information -MessageData $Text -InformationAction Continue }

try { $infra = Import-AzlInfrastructure -Path $InfrastructureFile -SkipValidation }
catch { Write-Error "Cannot read the infrastructure file: $($_.Exception.Message)" -ErrorAction Continue; exit 2 }
$file = (Resolve-Path -LiteralPath $InfrastructureFile).Path

if (([string](Get-AzlInfrastructureValue -Infrastructure $infra -Path 'scenario.identity')).Trim().ToLowerInvariant() -eq 'local_identity') {
    Write-Line 'scenario.identity is local_identity: the instance has no Active Directory, so there is nothing to prepare.'
    exit 0
}
$glassReference = ([string](Get-AzlInfrastructureValue -Infrastructure $infra -Path 'identity.active_directory.break_glass_account.password')).Trim()

# ---- what the computer needs (read only; nothing is installed)
$needs = [ordered]@{
    'Get-ADUser'                  = 'the ActiveDirectory module (Remote Server Administration Tools, or run on a domain controller)'
    'Get-DnsServerResourceRecord' = 'the DnsServer module (Remote Server Administration Tools, or run on a DNS server)'
}
if (-not $Credential) { $needs['New-HciAdObjectsPreCreation'] = 'the module AsHciADArtifactsPreCreationTool (Install-Module AsHciADArtifactsPreCreationTool -Repository PSGallery), or give -Credential and -PreparationHost' }
$absent = @($needs.Keys | Where-Object { -not (Get-Command -Name $_ -ErrorAction SilentlyContinue) })
if ($absent.Count -gt 0) {
    foreach ($name in $absent) { Write-Line "[missing] $name : $($needs[$name])" }
    Write-Error "This computer cannot run the Active Directory preparation: $($absent.Count) of $($needs.Count) required commands were not found. Nothing was read or changed." -ErrorAction Continue
    exit 1
}

# ---- the steps, in order
$base = @{ InfrastructureFile = $file }
if ($LogPath) { $base.LogPath = $LogPath }
$directory = $base.Clone()
if ($Credential) { $directory.Credential = $Credential }
$first = $directory.Clone(); if ($PreparationHost) { $first.PreparationHost = $PreparationHost }
$dns = $directory.Clone(); if ($DnsServer) { $dns.DnsServer = $DnsServer }

$steps = @(
    @{ Number = 1; Name = 'The OU and the LCM deployment user'; Script = 'task-01-ou-creation-pre-creation-artifacts/powershell/Set-ADConfiguration.ps1'; Arguments = $first }
    @{ Number = 2; Name = 'The security groups'; Script = 'task-02-security-groups/powershell/New-ADSecurityGroups.ps1'; Arguments = $directory }
    @{ Number = 3; Name = 'The DNS records of the machines'; Script = 'task-03-dns-node-a-records/powershell/New-DnsNodeRecords.ps1'; Arguments = $dns }
    @{ Number = 4; Name = 'The break-glass password in Key Vault'; Script = 'task-04-service-admin-accounts/powershell/New-BreakGlassSecret.ps1'; Arguments = @{ InfrastructureFile = $file; GeneratePassword = $true }; Secret = $true }
    @{ Number = 5; Name = 'The domain join and break-glass accounts'; Script = 'task-04-service-admin-accounts/powershell/New-ADAccounts.ps1'; Arguments = $directory }
    @{ Number = 6; Name = 'The members of the groups'; Script = 'task-05-group-assignments/powershell/Set-ADGroupMemberships.ps1'; Arguments = $directory; Memberships = $true }
)

$summary = [System.Collections.Generic.List[object]]::new()
$plannedGroups = [System.Collections.Generic.List[string]]::new()
$plannedMembers = [System.Collections.Generic.List[string]]::new()
$stopped = $false

function Add-Summary($Step, [string]$Result, [object[]]$Rows = @(), [int]$ExitCode = 0, [string]$Detail = '') {
    $count = { param([string]$Pattern) @($Rows | Where-Object { [string]$_.Action -match $Pattern }).Count }
    $summary.Add([pscustomobject][ordered]@{
            Step          = $Step.Number
            Name          = $Step.Name
            Script        = Split-Path -Leaf $Step.Script
            Result        = $Result
            Created       = & $count '^(Created|Added)$'
            AlreadyExists = & $count '^Already'
            Planned       = & $count '^Would'
            Failed        = & $count '^Failed$'
            ExitCode      = $ExitCode
            Detail        = $Detail
        })
}

Write-Line "Active Directory and DNS preparation, mode $Mode$(if ($Mode -eq 'Plan') { ' (preview: nothing is changed)' })."
foreach ($step in $steps) {
    Write-Line ''
    Write-Line "== Step $($step.Number) of $($steps.Count): $($step.Name) ($(Split-Path -Leaf $step.Script))"
    if ($stopped) { Add-Summary $step 'NotRun' -Detail 'an earlier step failed'; Write-Line '[not run] an earlier step failed.'; continue }

    if ($step.ContainsKey('Secret')) {
        if (-not $glassReference) { Add-Summary $step 'NothingToDo' -Detail 'the file has no break_glass_account'; Write-Line 'The file has no identity.active_directory.break_glass_account: nothing to do.'; continue }
        if (-not $GenerateBreakGlassPassword) {
            Add-Summary $step 'Skipped' -Detail 'not asked (-GenerateBreakGlassPassword): the secret must exist before the account is created'
            Write-Line '[skipped] -GenerateBreakGlassPassword was not given. The secret of the break-glass account must exist before mode Apply creates the account.'
            continue
        }
        # An existing secret is never overwritten, and that is not a failure of a second run: look first (read only).
        $present = $false
        try {
            $m = [regex]::Match($glassReference, '^keyvault://(?<vault>[^/]+)/(?<secret>[^/]+)$', [Text.RegularExpressions.RegexOptions]::IgnoreCase)
            if ($m.Success) { $present = Test-AzlKeyVaultSecretPresent -VaultName $m.Groups['vault'].Value -Name $m.Groups['secret'].Value }
        }
        catch {
            $code = if ($_.Exception.Data.Contains('AzlExit')) { [int]$_.Exception.Data['AzlExit'] } else { 1 }
            Write-Error "The break-glass secret could not be looked up: $($_.Exception.Message)" -ErrorAction Continue
            Add-Summary $step 'Failed' -ExitCode $code -Detail $_.Exception.Message
            if ($Mode -eq 'Apply') { $stopped = $true }
            continue
        }
        if ($present) { Add-Summary $step 'AlreadyExists' -Rows @([pscustomobject]@{ Action = 'AlreadyExists' }) -Detail 'the secret exists and is left alone'; Write-Line '[exists]  the secret of the break-glass account. It is left alone.'; continue }
    }

    $arguments = $step.Arguments.Clone()
    if ($Mode -eq 'Plan') {
        $arguments.WhatIf = $true
        if ($step.ContainsKey('Memberships')) {
            if ($plannedGroups.Count -gt 0) { $arguments.PlannedGroup = @($plannedGroups) }
            if ($plannedMembers.Count -gt 0) { $arguments.PlannedMember = @($plannedMembers) }
        }
    }
    $path = [IO.Path]::Combine($PSScriptRoot, $step.Script)
    $rows = @()
    $code = 0
    $failure = ''
    try {
        $global:LASTEXITCODE = 0
        $rows = @(& $path @arguments | Where-Object { $_ -isnot [string] -and $_.PSObject.Properties['Action'] })
        $code = [int]$LASTEXITCODE
    }
    catch { $code = 1; $failure = $_.Exception.Message; Write-Error "Step $($step.Number) stopped: $failure" -ErrorAction Continue }

    # what a later step of the preview may count on
    foreach ($row in @($rows | Where-Object { [string]$_.Action -like 'Would*' })) {
        if ($row.PSObject.Properties['Group'] -and -not $row.PSObject.Properties['Member']) { $plannedGroups.Add([string]$row.Group) }
        if ($row.PSObject.Properties['Account']) { $plannedMembers.Add([string]$row.Account) }
        if ($row.PSObject.Properties['Item'] -and [string]$row.Item -match '^LCM user (?<name>.+)$') { $plannedMembers.Add($Matches['name']) }
    }

    $result =
    if ($code -ne 0) { 'Failed' }
    elseif (@($rows | Where-Object { [string]$_.Action -like 'Would*' }).Count -gt 0) { 'Planned' }
    elseif (@($rows | Where-Object { [string]$_.Action -match '^(Created|Added)$' }).Count -gt 0) { 'Done' }
    elseif ($rows.Count -gt 0) { 'AlreadyInPlace' }
    else { 'NothingToDo' }
    Add-Summary $step $result -Rows $rows -ExitCode $code -Detail $failure
    if ($code -ne 0 -and $Mode -eq 'Apply') { $stopped = $true }
}

# ---- the summary
Write-Line ''
Write-Line "Summary, mode ${Mode}:"
foreach ($s in $summary) {
    Write-Line ('  {0}  {1,-42} {2,-15} created {3}, existed {4}, planned {5}, failed {6}{7}' -f $s.Step, $s.Name, $s.Result, $s.Created, $s.AlreadyExists, $s.Planned, $s.Failed, $(if ($s.Detail) { "  ($($s.Detail))" } else { '' }))
}
if ($SummaryFile) {
    $lines = @(
        "### Active Directory and DNS preparation, mode $Mode"
        ''
        '| Step | What | Script | Result | Created | Existed | Planned | Failed |'
        '| --- | --- | --- | --- | --- | --- | --- | --- |'
    ) + @($summary | ForEach-Object { "| $($_.Step) | $($_.Name) | ``$($_.Script)`` | $($_.Result) | $($_.Created) | $($_.AlreadyExists) | $($_.Planned) | $($_.Failed) |" }) + @('')
    Add-Content -LiteralPath $SummaryFile -Value $lines
}
$summary

$codes = @($summary | ForEach-Object { $_.ExitCode })
if ($codes -contains 1 -or @($codes | Where-Object { $_ -notin 0, 2 }).Count -gt 0) {
    Write-Line $(if ($Mode -eq 'Plan') { 'The preview found a problem. Nothing was changed.' } else { 'A step failed. Correct the cause and run the script again: what exists is left alone.' })
    exit 1
}
if ($codes -contains 2) { Write-Line 'A value in the infrastructure file is missing or not usable. See the step above.'; exit 2 }
Write-Line $(if ($Mode -eq 'Plan') { 'The preview is clean. Nothing was changed. Run again with -Mode Apply to create what is planned.' } else { 'Active Directory and DNS are prepared.' })
exit 0
