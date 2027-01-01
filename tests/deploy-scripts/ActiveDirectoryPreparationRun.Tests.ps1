#Requires -Version 7.0
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }, powershell-yaml
# Stage 03 (on-premises readiness), phase 01: Invoke-ActiveDirectoryPreparation.ps1 runs the five Active Directory and DNS tasks in order, as a
# preview (mode Plan, the default) or for real (mode Apply). The directory, the DNS zone and Key Vault are in-memory fakes: no domain, no DNS
# server, no vault and no credential is used. Passwords come from environment variables made for the run.
# Run: Import-Module Pester -RequiredVersion 5.9.1; Invoke-Pester ./tests/deploy-scripts/ActiveDirectoryPreparationRun.Tests.ps1
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'The fakes run in the scope of the scripts under test; a global is how the test hands them the directory and collects the calls.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Pester scopes.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test helpers build in-memory fakes.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Stub parameters mirror the ActiveDirectory, DnsServer and Az.KeyVault cmdlets.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingConvertToSecureStringWithPlainText', '', Justification = 'Test values are random and made for the run.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidOverwritingBuiltInCmdlets', '', Justification = 'The fakes stand in for cmdlets of the same name.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingPlainTextForPassword', '', Justification = 'A parameter of a test helper that holds a secret reference, not a password.')]
param()

BeforeAll {
    $repo = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..'))
    $script:Script = [IO.Path]::Combine($repo, 'scripts', 'deploy', '03-onprem-readiness', 'phase-01-active-directory', 'Invoke-ActiveDirectoryPreparation.ps1')
    Import-Module powershell-yaml
    $script:Ou = 'OU=iic-azl-01,OU=AzureLocal,DC=improbability,DC=cloud'
    $global:AzlPrepOu = $script:Ou   # the fakes run in the scope of the scripts under test
    $env:AZL_TEST_LCM_PW = [guid]::NewGuid().ToString('N') + 'Aa1!'
    $env:AZL_TEST_GLASS_PW = [guid]::NewGuid().ToString('N') + 'Aa1!'

    # ---- the fake directory, zone and vault. A changing cmdlet records its call and changes the fake, so a later step sees what an earlier one made.
    function Add-Call([string]$Cmd, [string]$What) { $global:AzlPrep.Calls.Add([pscustomobject]@{ Cmd = $Cmd; What = $What }) }
    function Get-ADOrganizationalUnit { [CmdletBinding()] param([string]$Filter, [string]$Server, [pscredential]$Credential)
        $global:AzlPrep.Reads++
        if ($Credential) { $global:AzlPrep.CredentialUsers.Add($Credential.UserName) }
        $dn = if ($Filter -match "^DistinguishedName -eq '(?<dn>.*)'$") { $Matches['dn'] } else { '' }
        if ($global:AzlPrep.Ous -contains $dn) { [pscustomobject]@{ DistinguishedName = $dn } }
    }
    function New-ADOrganizationalUnit { [CmdletBinding()] param([string]$Name, [string]$Path, [string]$Server, [pscredential]$Credential) Add-Call 'ou' "OU=$Name,$Path"; $global:AzlPrep.Ous += "OU=$Name,$Path" }
    function Set-ADObject { [CmdletBinding()] param([object]$Identity, [hashtable]$Replace, [string]$Server, [pscredential]$Credential) Add-Call 'gpo' "$Identity" }
    function Get-ADUser { [CmdletBinding()] param([string]$Filter, [string]$Server, [pscredential]$Credential)
        $global:AzlPrep.Reads++
        $n = if ($Filter -match "'(?<n>[^']+)'") { $Matches['n'] } else { '' }
        if ($global:AzlPrep.Users -contains $n) { [pscustomobject]@{ SamAccountName = $n } }
    }
    function New-HciAdObjectsPreCreation { [CmdletBinding()] param([pscredential]$AzureStackLCMUserCredential, [string]$AsHciOUName)
        Add-Call 'prep' "$($AzureStackLCMUserCredential.UserName) in $AsHciOUName"
        $global:AzlPrep.Ous += $AsHciOUName; $global:AzlPrep.Users += $AzureStackLCMUserCredential.UserName
    }
    function Get-ADGroup { [CmdletBinding()] param([string]$Filter, [string]$Identity, [string]$Server, [pscredential]$Credential)
        $global:AzlPrep.Reads++
        if ($Identity) {
            if ($global:AzlPrep.Groups -notcontains $Identity) { throw "Cannot find an object with identity: '$Identity' under: 'DC=improbability,DC=cloud'." }
            return [pscustomobject]@{ Name = $Identity; DistinguishedName = "CN=$Identity,$global:AzlPrepOu" }
        }
        $n = if ($Filter -match "'(?<n>[^']+)'") { $Matches['n'] } else { '' }
        if ($global:AzlPrep.Groups -contains $n) { [pscustomobject]@{ Name = $n } }
    }
    function New-ADGroup { [CmdletBinding()] param([string]$Name, [string]$GroupScope, [string]$GroupCategory, [string]$Path, [string]$Description, [string]$Server, [pscredential]$Credential)
        if ($global:AzlPrep.FailGroups) { throw 'Insufficient access rights to perform the operation.' }
        Add-Call 'group' $Name; $global:AzlPrep.Groups += $Name
    }
    function New-ADUser { [CmdletBinding()] param([string]$Name, [string]$SamAccountName, [string]$UserPrincipalName, [string]$Path, [securestring]$AccountPassword, [bool]$Enabled, [string]$DisplayName, [bool]$PasswordNeverExpires, [bool]$CannotChangePassword, [string]$Server, [pscredential]$Credential)
        Add-Call 'user' $SamAccountName; $global:AzlPrep.Users += $SamAccountName
    }
    function Get-ADGroupMember { [CmdletBinding()] param([object]$Identity, [string]$Server, [pscredential]$Credential) @($global:AzlPrep.Members | Where-Object { $_.Group -eq $Identity.Name } | ForEach-Object { [pscustomobject]@{ DistinguishedName = $_.Dn } }) }
    function Get-ADObject { [CmdletBinding()] param([string]$LDAPFilter, [string]$Server, [pscredential]$Credential)
        $account = if ($LDAPFilter -match '=(?<v>[^)]+)\)') { $Matches['v'] } else { '' }
        if ($global:AzlPrep.Users -contains $account) { [pscustomobject]@{ DistinguishedName = "CN=$account,$global:AzlPrepOu" } }
    }
    function Add-ADGroupMember { [CmdletBinding()] param([object]$Identity, [object]$Members, [string]$Server, [pscredential]$Credential) Add-Call 'member' "$Members -> $($Identity.Name)"; $global:AzlPrep.Members += [pscustomobject]@{ Group = $Identity.Name; Dn = "$Members" } }
    function Resolve-DnsName { [CmdletBinding()] param([string]$Name, [string]$Type, [string]$Server, [switch]$DnsOnly) $global:AzlPrep.Reads++; [pscustomobject]@{ Name = $Name; Type = 'SOA'; PrimaryServer = 'dc01.improbability.cloud.' } }
    function New-CimSession { [CmdletBinding()] param([string]$ComputerName, [pscredential]$Credential) [pscustomobject]@{ ComputerName = $ComputerName } }
    function Remove-CimSession { [CmdletBinding(SupportsShouldProcess)] param([object]$CimSession) }
    function Get-DnsServerZone { [CmdletBinding()] param([object]$CimSession, [string]$Name) [pscustomobject]@{ ZoneName = $Name } }
    function Get-DnsServerResourceRecord { [CmdletBinding()] param([object]$CimSession, [string]$ZoneName, [string]$Name, [string]$RRType)
        if ($global:AzlPrep.Dns.ContainsKey($Name)) { [pscustomobject]@{ RecordData = [pscustomobject]@{ IPv4Address = $global:AzlPrep.Dns[$Name] } } }
    }
    function Add-DnsServerResourceRecordA { [CmdletBinding()] param([object]$CimSession, [string]$ZoneName, [string]$Name, [string]$IPv4Address) Add-Call 'dns' "$Name -> $IPv4Address"; $global:AzlPrep.Dns[$Name] = $IPv4Address }
    # Key Vault is called from a module, which sees only global commands.
    function global:Get-AzKeyVaultSecret { [CmdletBinding()] param([string]$VaultName, [string]$Name)
        $global:AzlPrep.Reads++
        if ($global:AzlPrep.Secrets -contains "$VaultName/$Name") { return [pscustomobject]@{ Name = $Name } }
        throw 'SecretNotFound: a secret with that name was not found in this key vault.'
    }
    function global:Set-AzKeyVaultSecret { [CmdletBinding()] param([string]$VaultName, [string]$Name, [securestring]$SecretValue) $global:AzlPrep.Calls.Add([pscustomobject]@{ Cmd = 'secret'; What = "$VaultName/$Name" }); $global:AzlPrep.Secrets += "$VaultName/$Name" }

    function Reset-Fake([switch]$Prepared) {
        $global:AzlPrep = @{
            Ous = @('OU=AzureLocal,DC=improbability,DC=cloud'); Users = @(); Groups = @(); Members = @(); Dns = @{}; Secrets = @()
            Calls = [System.Collections.Generic.List[object]]::new(); CredentialUsers = [System.Collections.Generic.List[string]]::new(); Reads = 0; FailGroups = $false
        }
        if ($Prepared) {
            $global:AzlPrep.Ous += $script:Ou
            $global:AzlPrep.Users = @('lcm-iic-azl-01', 'adm-bg-iic-azl-01')
            $global:AzlPrep.Groups = @('sg-iic-azl-01-admins', 'sg-iic-azl-01-operators')
            $global:AzlPrep.Members = @([pscustomobject]@{ Group = 'sg-iic-azl-01-admins'; Dn = "CN=adm-bg-iic-azl-01,$script:Ou" })
            $global:AzlPrep.Dns = @{ 'iic-azl-n01' = '192.0.2.11'; 'iic-azl-n02' = '192.0.2.12' }
        }
    }
    function New-InfraFile {
        param([string]$Identity = 'active_directory', [string]$GlassPassword = 'env://AZL_TEST_GLASS_PW', [string[]]$AdminMembers = @('adm-bg-iic-azl-01'))
        $doc = [ordered]@{
            scenario   = [ordered]@{ identity = $Identity }
            cluster    = [ordered]@{ name = 'iic-azl-01' }
            key_vaults = @([ordered]@{ name = 'kv-iic-01' })
            nodes      = @(
                [ordered]@{ name = 'iic-azl-n01'; management = [ordered]@{ ip_address = '192.0.2.11' } }
                [ordered]@{ name = 'iic-azl-n02'; management = [ordered]@{ ip_address = '192.0.2.12' } }
            )
            networking = [ordered]@{ management = [ordered]@{ dns_servers = @('192.0.2.4'); infrastructure_pool = [ordered]@{ start = '192.0.2.50'; end = '192.0.2.60' } } }
            identity   = [ordered]@{ active_directory = [ordered]@{
                    domain_fqdn = 'improbability.cloud'; netbios_name = 'IIC'; ou_path = $script:Ou; domain_controllers = @('192.0.2.4')
                    lcm_user = [ordered]@{ username = 'lcm-iic-azl-01'; password = 'env://AZL_TEST_LCM_PW' }
                    break_glass_account = [ordered]@{ username = 'adm-bg-iic-azl-01'; display_name = 'adm-AzureLocal-BreakGlass-iic-azl-01'; password = $GlassPassword }
                    security_groups = @([ordered]@{ name = 'sg-iic-azl-01-admins'; purpose = 'Administrators'; members = @($AdminMembers) }, [ordered]@{ name = 'sg-iic-azl-01-operators'; purpose = 'Operators' })
                }
            }
        }
        $file = Join-Path $TestDrive "infra-$([guid]::NewGuid().ToString('N').Substring(0, 6)).yml"
        Set-Content -LiteralPath $file -Value (ConvertTo-Yaml $doc)
        $file
    }
    function Invoke-Preparation([string]$File, [hashtable]$Extra = @{}) {
        $global:LASTEXITCODE = $null
        $all = & $script:Script -InfrastructureFile $File @Extra 6>&1 3>&1 2>&1
        $code = $LASTEXITCODE
        [pscustomobject]@{
            ExitCode = $code
            Steps    = @($all | Where-Object { $_ -isnot [string] -and $_.PSObject.Properties['Step'] -and $_.PSObject.Properties['Result'] })
            Text     = (@($all | Where-Object { $_ -is [Management.Automation.InformationRecord] -or $_ -is [Management.Automation.WarningRecord] -or $_ -is [Management.Automation.ErrorRecord] } | ForEach-Object { "$_" }) -join "`n")
        }
    }
}

AfterAll {
    Remove-Variable -Name AzlPrep, AzlPrepOu -Scope Global -ErrorAction SilentlyContinue
    Remove-Item Function:\Get-AzKeyVaultSecret, Function:\Set-AzKeyVaultSecret -ErrorAction SilentlyContinue
    Remove-Item Env:AZL_TEST_LCM_PW, Env:AZL_TEST_GLASS_PW -ErrorAction SilentlyContinue
}

Describe 'Invoke-ActiveDirectoryPreparation.ps1' {
    BeforeEach { Reset-Fake }

    Context 'mode Plan, the default: a preview that changes nothing' {
        It 'previews every step on a domain that has nothing yet, exits 0 and changes nothing' {
            $r = Invoke-Preparation (New-InfraFile)
            $r.ExitCode | Should -Be 0 -Because $r.Text
            $global:AzlPrep.Calls.Count | Should -Be 0 -Because 'a preview creates nothing in the directory, the zone or the vault'
            $r.Steps.Count | Should -Be 6
            ($r.Steps | Where-Object Step -In 1, 2, 3, 5, 6).Result | Should -Be @('Planned', 'Planned', 'Planned', 'Planned', 'Planned')
            ($r.Steps | Where-Object Step -EQ 4).Result | Should -Be 'Skipped'
            ($r.Steps | Measure-Object -Property Failed -Sum).Sum | Should -Be 0
            $r.Text | Should -Match 'The preview is clean\. Nothing was changed\.'
            $global:AzlPrep.Reads | Should -BeGreaterThan 0 -Because 'the preview reads the domain'
        }

        It 'does not call a membership a failure when an earlier step of the preview creates the group and the account' {
            $r = Invoke-Preparation (New-InfraFile)
            $r.Text | Should -Match 'WouldAdd \(the group does not exist yet: an earlier step of this preview creates it; the account does not exist yet: an earlier step of this preview creates it\)'
            ($r.Steps | Where-Object Step -EQ 6).Planned | Should -Be 1
            # the group exists, the account does not: the account of step 5 is still planned
            $global:AzlPrep.Ous += $script:Ou; $global:AzlPrep.Groups = @('sg-iic-azl-01-admins', 'sg-iic-azl-01-operators'); $global:AzlPrep.Users = @('lcm-iic-azl-01')
            $r = Invoke-Preparation (New-InfraFile)
            $r.ExitCode | Should -Be 0 -Because $r.Text
            $r.Text | Should -Match 'the account does not exist yet: an earlier step of this preview creates it'
        }

        It 'still reports a member that no step creates, exits 1 and changes nothing' {
            $r = Invoke-Preparation (New-InfraFile -AdminMembers 'adm-bg-iic-azl-01', 'someone-else')
            $r.ExitCode | Should -Be 1
            ($r.Steps | Where-Object Step -EQ 6).Result | Should -Be 'Failed'
            $r.Text | Should -Match "No account 'someone-else' was found"
            $r.Text | Should -Match 'The preview found a problem\. Nothing was changed\.'
            $global:AzlPrep.Calls.Count | Should -Be 0
        }

        It 'reports everything as in place when the preparation was done before' {
            Reset-Fake -Prepared
            $r = Invoke-Preparation (New-InfraFile)
            $r.ExitCode | Should -Be 0 -Because $r.Text
            ($r.Steps | Where-Object Step -In 1, 2, 3, 5, 6).Result | Should -Be @('AlreadyInPlace', 'AlreadyInPlace', 'AlreadyInPlace', 'AlreadyInPlace', 'AlreadyInPlace')
            $global:AzlPrep.Calls.Count | Should -Be 0
        }

        It 'plans the break-glass secret with -GenerateBreakGlassPassword and writes nothing to the vault' {
            $r = Invoke-Preparation (New-InfraFile -GlassPassword 'keyvault://kv-iic-01/adm-breakglass-password') -Extra @{ GenerateBreakGlassPassword = $true }
            $r.ExitCode | Should -Be 0 -Because $r.Text
            ($r.Steps | Where-Object Step -EQ 4).Result | Should -Be 'Planned'
            @($global:AzlPrep.Calls | Where-Object Cmd -EQ 'secret').Count | Should -Be 0
        }

        It 'leaves an existing break-glass secret alone and does not call that a failure' {
            $global:AzlPrep.Secrets = @('kv-iic-01/adm-breakglass-password')
            $r = Invoke-Preparation (New-InfraFile -GlassPassword 'keyvault://kv-iic-01/adm-breakglass-password') -Extra @{ GenerateBreakGlassPassword = $true }
            $r.ExitCode | Should -Be 0 -Because $r.Text
            ($r.Steps | Where-Object Step -EQ 4).Result | Should -Be 'AlreadyExists'
            @($global:AzlPrep.Calls | Where-Object Cmd -EQ 'secret').Count | Should -Be 0
        }

        It 'writes the summary table to -SummaryFile' {
            $summary = Join-Path $TestDrive 'summary.md'
            $null = Invoke-Preparation (New-InfraFile) -Extra @{ SummaryFile = $summary }
            $text = Get-Content -LiteralPath $summary -Raw
            $text | Should -Match '### Active Directory and DNS preparation, mode Plan'
            $text | Should -Match '\| 1 \| The OU and the LCM deployment user \| `Set-ADConfiguration\.ps1` \| Planned \|'
            $text | Should -Match '\| 6 \| The members of the groups \| `Set-ADGroupMemberships\.ps1` \| Planned \|'
        }
    }

    Context 'mode Apply' {
        It 'creates what is missing, in the order of the tasks' {
            $r = Invoke-Preparation (New-InfraFile) -Extra @{ Mode = 'Apply' }
            $r.ExitCode | Should -Be 0 -Because $r.Text
            ($global:AzlPrep.Calls | ForEach-Object Cmd) | Should -Be @('prep', 'group', 'group', 'dns', 'dns', 'user', 'member')
            ($r.Steps | Where-Object Step -In 1, 2, 3, 5, 6).Result | Should -Be @('Done', 'Done', 'Done', 'Done', 'Done')
            ($r.Steps | Where-Object Step -EQ 4).Result | Should -Be 'Skipped'
            $r.Text | Should -Match 'Active Directory and DNS are prepared\.'
        }

        It 'changes nothing on a second run' {
            $null = Invoke-Preparation (New-InfraFile) -Extra @{ Mode = 'Apply' }
            $before = $global:AzlPrep.Calls.Count
            $r = Invoke-Preparation (New-InfraFile) -Extra @{ Mode = 'Apply' }
            $r.ExitCode | Should -Be 0 -Because $r.Text
            $global:AzlPrep.Calls.Count | Should -Be $before
            ($r.Steps | Where-Object Step -In 1, 2, 3, 5, 6).Result | Should -Be @('AlreadyInPlace', 'AlreadyInPlace', 'AlreadyInPlace', 'AlreadyInPlace', 'AlreadyInPlace')
        }

        It 'stops at the first step that fails and does not run the later steps' {
            $global:AzlPrep.FailGroups = $true
            $r = Invoke-Preparation (New-InfraFile) -Extra @{ Mode = 'Apply' }
            $r.ExitCode | Should -Be 1
            ($r.Steps | Where-Object Step -EQ 2).Result | Should -Be 'Failed'
            ($r.Steps | Where-Object Step -In 3, 4, 5, 6).Result | Should -Be @('NotRun', 'NotRun', 'NotRun', 'NotRun')
            ($global:AzlPrep.Calls | ForEach-Object Cmd) | Should -Be @('prep')
        }
    }

    Context 'before any step' {
        It 'stops with the list of missing modules, and reads nothing' {
            Mock Get-Command { [pscustomobject]@{ Name = "$Name" } }
            Mock Get-Command { $null } -ParameterFilter { $Name -eq 'Get-DnsServerResourceRecord' }
            $r = Invoke-Preparation (New-InfraFile)
            $r.ExitCode | Should -Be 1
            $r.Text | Should -Match '\[missing\] Get-DnsServerResourceRecord : the DnsServer module'
            $r.Text | Should -Match 'Nothing was read or changed'
            $global:AzlPrep.Reads | Should -Be 0
        }

        It 'does nothing for a local identity instance' {
            $r = Invoke-Preparation (New-InfraFile -Identity 'local_identity')
            $r.ExitCode | Should -Be 0
            $r.Text | Should -Match 'no Active Directory'
            $global:AzlPrep.Reads | Should -Be 0
        }

        It 'exits 2 when the file cannot be read' {
            $r = Invoke-Preparation (Join-Path $TestDrive 'absent.yml')
            $r.ExitCode | Should -Be 2
        }

        It 'passes -Credential to the tasks' {
            function New-PSSession { [CmdletBinding()] param([string]$ComputerName, [pscredential]$Credential) }
            function Invoke-Command { [CmdletBinding()] param([object]$Session, [scriptblock]$ScriptBlock, [object[]]$ArgumentList) }
            $cred = [pscredential]::new('IIC\prep-admin', (ConvertTo-SecureString -String ([guid]::NewGuid().ToString()) -AsPlainText -Force))
            $r = Invoke-Preparation (New-InfraFile) -Extra @{ Credential = $cred }
            $r.ExitCode | Should -Be 0 -Because $r.Text
            $global:AzlPrep.CredentialUsers | Should -Contain 'IIC\prep-admin'
            $global:AzlPrep.Calls.Count | Should -Be 0
        }
    }

    Context 'the script text' {
        BeforeAll { $script:Text = Get-Content -LiteralPath $script:Script -Raw }

        It 'carries the standard header, defaults to the preview and never prompts' {
            $script:Text | Should -Match '(?m)^#Requires -Version 7\.0'
            $script:Text | Should -Match 'Set-StrictMode -Version Latest'
            $script:Text | Should -Match "\`$ErrorActionPreference = 'Stop'"
            $script:Text | Should -Match "\[ValidateSet\('Plan', 'Apply'\)\]\[string\]\`$Mode = 'Plan'"
            $script:Text | Should -Not -Match 'Read-Host|Get-Credential|\$Host\.UI\.Prompt'
        }

        It 'creates, changes and deletes nothing itself: the task scripts do the work' {
            $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:Script, [ref]$null, [ref]$null)
            $commands = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true) | ForEach-Object { $_.GetCommandName() } | Where-Object { $_ } | Sort-Object -Unique)
            @($commands | Where-Object { $_ -match '^(New|Set|Remove|Add|Disable|Move|Install|Invoke|Enable|Register)-' -and $_ -notin 'Add-Summary', 'Add-Content', 'Set-StrictMode' }) | Should -BeNullOrEmpty
        }

        It 'runs the task scripts that exist, in the order of the tasks' {
            $names = @([regex]::Matches($script:Text, "Script = '(?<s>[^']+)'") | ForEach-Object { $_.Groups['s'].Value })
            $names.Count | Should -Be 6
            foreach ($n in $names) { (Test-Path -LiteralPath ([IO.Path]::Combine((Split-Path -Parent $script:Script), $n))) | Should -BeTrue -Because $n }
            ($names | ForEach-Object { ($_ -split '/')[0].Substring(0, 7) }) | Should -Be @('task-01', 'task-02', 'task-03', 'task-04', 'task-04', 'task-05')
        }

        It 'cites Microsoft Learn' {
            $script:Text | Should -Match 'https://learn\.microsoft\.com/azure/azure-local/deploy/deployment-prep-active-directory'
        }
    }
}
