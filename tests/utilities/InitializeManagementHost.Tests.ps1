#Requires -Version 7.0
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }, powershell-yaml
# Initialize-ManagementHost.ps1 checks (and with -Install installs) what the management host needs. Get-Module and Install-Module are mocked:
# nothing is read from the gallery or installed.
# Run: Import-Module Pester -RequiredVersion 5.9.1; Invoke-Pester ./tests/utilities/InitializeManagementHost.Tests.ps1
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'A Pester mock body runs in the scope of the script under test; a global is how the test hands it the host and collects the calls.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Pester scopes.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Stub parameters mirror the module cmdlets.')]
param()

BeforeAll {
    $repo = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..'))
    $script:Script = [IO.Path]::Combine($repo, 'scripts', 'common', 'utilities', 'tools', 'Initialize-ManagementHost.ps1')
    Import-Module powershell-yaml

    function Install-Module { [CmdletBinding()] param([string]$Name, [string]$Repository, [string]$Scope, [switch]$Force, [switch]$AllowClobber, [version]$MinimumVersion) }

    function New-InfraFile([hashtable]$Versions = @{}) {
        $doc = [ordered]@{ devops = [ordered]@{ pipelines = [ordered]@{ tool_versions = $Versions } } }
        $file = Join-Path $TestDrive "infra-$([guid]::NewGuid().ToString('N').Substring(0, 6)).yml"
        Set-Content -LiteralPath $file -Value (ConvertTo-Yaml $doc)
        $file
    }
    function Invoke-Host([hashtable]$Param = @{}, [switch]$DryRun) {
        $global:LASTEXITCODE = $null
        $all = if ($DryRun) { & $script:Script @Param -WhatIf 6>&1 3>&1 2>&1 } else { & $script:Script @Param 6>&1 3>&1 2>&1 }
        [pscustomobject]@{
            ExitCode = $global:LASTEXITCODE
            Rows     = @($all | Where-Object { $_.PSObject.Properties['Item'] -and $_.PSObject.Properties['Status'] })
            Text     = (@($all | Where-Object { $_ -is [Management.Automation.InformationRecord] -or $_ -is [Management.Automation.WarningRecord] -or $_ -is [Management.Automation.ErrorRecord] } | ForEach-Object { "$_" }) -join "`n")
        }
    }
}

Describe 'Initialize-ManagementHost.ps1' {
    AfterAll { Remove-Variable -Name AzlHostModules, AzlHostInstalls, AzlHostInstallFails -Scope Global -ErrorAction SilentlyContinue }

    BeforeEach {
        # module name -> installed version (a string), as Get-Module -ListAvailable would list it
        $global:AzlHostModules = @{ 'Az.Accounts' = '5.0.0'; 'Az.KeyVault' = '6.6.1'; 'Az.Resources' = '8.0.0'; 'powershell-yaml' = '0.4.12'; 'AsHciADArtifactsPreCreationTool' = '1.0.0'; 'ActiveDirectory' = '1.0.1.0'; 'DnsServer' = '2.0.0.0' }
        $global:AzlHostInstalls = [System.Collections.Generic.List[object]]::new()
        $global:AzlHostInstallFails = @()
        Mock Get-Module {
            foreach ($n in @($Name)) { if ($global:AzlHostModules.ContainsKey($n)) { [pscustomobject]@{ Name = $n; Version = [version]$global:AzlHostModules[$n] } } }
        } -ParameterFilter { $ListAvailable }
        Mock Install-Module {
            if ($Name -in $global:AzlHostInstallFails) { throw 'No match was found for the specified search criteria' }
            $global:AzlHostInstalls.Add([pscustomobject]@{ Name = $Name; Repository = $Repository; Scope = $Scope; Min = $MinimumVersion })
            $global:AzlHostModules[$Name] = '9.9.9'
        }
    }

    It 'reports every item Ok and exits 0 on a host that has everything, and installs nothing' {
        $r = Invoke-Host
        $r.ExitCode | Should -Be 0 -Because $r.Text
        @($r.Rows | Where-Object Status -NE 'Ok').Count | Should -Be 0 -Because (($r.Rows | Where-Object Status -NE 'Ok' | ForEach-Object { "$($_.Item): $($_.Detail)" }) -join '; ')
        $global:AzlHostInstalls.Count | Should -Be 0
        @($r.Rows | ForEach-Object Item) | Should -Contain 'powershell-yaml'
        @($r.Rows | ForEach-Object Item) | Should -Contain 'AsHciADArtifactsPreCreationTool'
    }

    It 'in check mode lists a missing module with the command that installs it, exits 1 and installs nothing' {
        $global:AzlHostModules.Remove('AsHciADArtifactsPreCreationTool')
        $r = Invoke-Host
        $r.ExitCode | Should -Be 1
        $row = @($r.Rows | Where-Object Item -EQ 'AsHciADArtifactsPreCreationTool')[0]
        $row.Status | Should -Be 'Missing'
        $row.Detail | Should -Match 'Install-Module -Name AsHciADArtifactsPreCreationTool -Repository PSGallery'
        $global:AzlHostInstalls.Count | Should -Be 0
    }

    It 'with -Install installs only the missing modules, from the repository and scope given, and exits 0' {
        $global:AzlHostModules.Remove('Az.KeyVault'); $global:AzlHostModules.Remove('powershell-yaml')
        $r = Invoke-Host @{ Install = $true; Scope = 'AllUsers'; Repository = 'InternalGallery' }
        $r.ExitCode | Should -Be 0 -Because $r.Text
        @($global:AzlHostInstalls.Name | Sort-Object) | Should -Be @('Az.KeyVault', 'powershell-yaml')
        @($global:AzlHostInstalls.Scope | Select-Object -Unique) | Should -Be 'AllUsers'
        @($global:AzlHostInstalls.Repository | Select-Object -Unique) | Should -Be 'InternalGallery'
        @($r.Rows | Where-Object Status -EQ 'Installed').Count | Should -Be 2
    }

    It 'with -Install -WhatIf installs nothing and plans the missing module' {
        $global:AzlHostModules.Remove('Az.Resources')
        $r = Invoke-Host @{ Install = $true } -DryRun
        $global:AzlHostInstalls.Count | Should -Be 0
        (@($r.Rows | Where-Object Item -EQ 'Az.Resources')[0]).Status | Should -Be 'WouldInstall'
    }

    It 'reports a failed install as Failed and exits 1' {
        $global:AzlHostModules.Remove('Az.Accounts')
        $global:AzlHostInstallFails = @('Az.Accounts')
        $r = Invoke-Host @{ Install = $true }
        $r.ExitCode | Should -Be 1
        (@($r.Rows | Where-Object Item -EQ 'Az.Accounts')[0]).Status | Should -Be 'Failed'
    }

    It 'takes the minimum version of powershell-yaml and Az.KeyVault from the file, and reinstalls a module that is older' {
        $global:AzlHostModules['powershell-yaml'] = '0.4.1'
        $file = New-InfraFile @{ powershell_yaml = '0.4.12'; az_keyvault = '6.6.1' }
        $check = Invoke-Host @{ InfrastructureFile = $file }
        $check.ExitCode | Should -Be 1
        (@($check.Rows | Where-Object Item -EQ 'powershell-yaml')[0]).Status | Should -Be 'TooOld'
        $r = Invoke-Host @{ InfrastructureFile = $file; Install = $true }
        $r.ExitCode | Should -Be 0 -Because $r.Text
        $global:AzlHostInstalls[0].Name | Should -Be 'powershell-yaml'
        [string]$global:AzlHostInstalls[0].Min | Should -Be '0.4.12'
    }

    It 'accepts any installed version when the file sets none' {
        $global:AzlHostModules['powershell-yaml'] = '0.0.1'
        (Invoke-Host @{ InfrastructureFile = (New-InfraFile) }).ExitCode | Should -Be 0
    }

    It 'checks the RSAT modules but never installs them: a missing ActiveDirectory module is reported with the feature to install' {
        $global:AzlHostModules.Remove('ActiveDirectory')
        $r = Invoke-Host @{ Install = $true }
        $r.ExitCode | Should -Be 1
        $row = @($r.Rows | Where-Object Item -EQ 'ActiveDirectory')[0]
        $row.Status | Should -Be 'Missing'
        $row.Detail | Should -Match 'RSAT-AD-PowerShell'
        $global:AzlHostInstalls.Name | Should -Not -Contain 'ActiveDirectory'
    }

    It 'exits 2 for a file that cannot be read, and for a version that is not a version' {
        (Invoke-Host @{ InfrastructureFile = (Join-Path $TestDrive 'missing.yml') }).ExitCode | Should -Be 2
        (Invoke-Host @{ InfrastructureFile = (New-InfraFile @{ powershell_yaml = 'latest' }) }).ExitCode | Should -Be 2
    }

    It 'carries the standard header and holds no address, tenant, subscription or secret' {
        $text = Get-Content -LiteralPath $script:Script -Raw
        $text | Should -Match '#Requires -Version 7\.0'
        $text | Should -Match 'Set-StrictMode -Version Latest'
        $text | Should -Match ([regex]::Escape('$ErrorActionPreference = ''Stop'''))
        $text | Should -Match 'SupportsShouldProcess'
        $text | Should -Not -Match '\b(?:\d{1,3}\.){3}\d{1,3}\b'
        $text | Should -Not -Match '(?i)read-host|get-credential|connect-az'
    }
}
