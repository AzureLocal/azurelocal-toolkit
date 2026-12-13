#Requires -Version 7.0
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }, powershell-yaml
# Stage 03 (on-premises readiness), phase 03, task 04: Test-NetworkValidation.ps1 tests the BMCs and the outbound endpoints from the host.
# Test-NetConnection, Resolve-DnsName and Invoke-WebRequest are mocked: no BMC, DNS server or endpoint is contacted.
# Run: Import-Module Pester -RequiredVersion 5.9.1; Invoke-Pester ./tests/deploy-scripts/NetworkValidation.Tests.ps1
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'A Pester mock body runs in the scope of the script under test; a global is how the test hands it the network and collects the calls.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Pester scopes.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Stub parameters mirror the cmdlets.')]
param()

BeforeAll {
    $repo = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..'))
    $script:Script = [IO.Path]::Combine($repo, 'scripts', 'deploy', '03-onprem-readiness', 'phase-03-network-infrastructure', 'task-04-network-validation', 'powershell', 'Test-NetworkValidation.ps1')
    Import-Module powershell-yaml

    function Test-NetConnection { [CmdletBinding()] param([string]$ComputerName, [int]$Port) }
    function Resolve-DnsName { [CmdletBinding()] param([string]$Name) }
    function Invoke-WebRequest { [CmdletBinding()] param([string]$Uri, [string]$Method, [switch]$SkipCertificateCheck, [int]$TimeoutSec, [switch]$UseBasicParsing) }

    function New-InfraFile {
        param([string]$Cloud = 'public', [string]$Location = 'eastus', [object[]]$Nodes = $null)
        if ($null -eq $Nodes) {
            $Nodes = @(
                [ordered]@{ name = 'iic-azl-n01'; bmc = [ordered]@{ ip_address = '192.0.2.21' } }
                [ordered]@{ name = 'iic-azl-n02'; bmc = [ordered]@{ ip_address = '192.0.2.22' } }
            )
        }
        $doc = [ordered]@{ scenario = [ordered]@{ cloud = $Cloud }; azure = [ordered]@{ location = $Location }; nodes = @($Nodes) }
        $file = Join-Path $TestDrive "infra-$([guid]::NewGuid().ToString('N').Substring(0, 6)).yml"
        Set-Content -LiteralPath $file -Value (ConvertTo-Yaml $doc)
        $file
    }
    function Reset-Network {
        $global:AzlNetClosed = @()          # 'host:port' that do not answer
        $global:AzlNetNoDns = @()           # names that do not resolve
        $global:AzlNetRedfish = 'ok'        # ok | 401 | down
        $global:AzlNetTcp = [System.Collections.Generic.List[string]]::new()
        $global:AzlNetWeb = [System.Collections.Generic.List[object]]::new()
        $global:AzlNetDns = [System.Collections.Generic.List[string]]::new()
    }
    function Invoke-Validation([string]$File, [switch]$DryRun, [hashtable]$Extra = @{}) {
        $global:LASTEXITCODE = $null
        $all = if ($DryRun) { & $script:Script -InfrastructureFile $File @Extra -WhatIf 6>&1 3>&1 2>&1 } else { & $script:Script -InfrastructureFile $File @Extra 6>&1 3>&1 2>&1 }
        [pscustomobject]@{
            ExitCode = $global:LASTEXITCODE
            Rows     = @($all | Where-Object { $_.PSObject.Properties['Group'] -and $_.PSObject.Properties['Test'] -and $_.PSObject.Properties['Result'] })
            Text     = (@($all | Where-Object { $_ -is [Management.Automation.InformationRecord] -or $_ -is [Management.Automation.WarningRecord] -or $_ -is [Management.Automation.ErrorRecord] } | ForEach-Object { "$_" }) -join "`n")
        }
    }
}

Describe 'Test-NetworkValidation.ps1' {
    AfterAll { Remove-Variable -Name AzlNetClosed, AzlNetNoDns, AzlNetRedfish, AzlNetTcp, AzlNetWeb, AzlNetDns -Scope Global -ErrorAction SilentlyContinue }

    BeforeEach {
        Reset-Network
        Mock Test-NetConnection {
            $global:AzlNetTcp.Add("${ComputerName}:$Port")
            [pscustomobject]@{ TcpTestSucceeded = ("${ComputerName}:$Port" -notin $global:AzlNetClosed) }
        }
        Mock Resolve-DnsName {
            $global:AzlNetDns.Add($Name)
            if ($Name -in $global:AzlNetNoDns) { throw 'DNS name does not exist' }
            [pscustomobject]@{ Name = $Name; IPAddress = '203.0.113.9' }
        }
        Mock Invoke-WebRequest {
            $global:AzlNetWeb.Add([pscustomobject]@{ Uri = $Uri; Method = $Method; Skip = [bool]$SkipCertificateCheck; Timeout = $TimeoutSec })
            switch ($global:AzlNetRedfish) {
                'ok' { [pscustomobject]@{ StatusCode = 200 } }
                '401' {
                    $e = [System.Net.Http.HttpRequestException]::new('Response status code does not indicate success: 401 (Unauthorized).')
                    $e | Add-Member -NotePropertyName Response -NotePropertyValue ([pscustomobject]@{ StatusCode = 401 }) -Force
                    throw $e
                }
                default { throw 'The operation has timed out.' }
            }
        }
    }

    Context 'the BMCs' {
        It 'tests 443, 22 and the Redfish service root of every nodes[].bmc.ip_address from the file, and passes' {
            $r = Invoke-Validation (New-InfraFile) -Extra @{ AdditionalEndpoint = 'support.example.invalid' }
            $global:AzlNetTcp | Should -Contain '192.0.2.21:443'
            $global:AzlNetTcp | Should -Contain '192.0.2.22:22'
            @($global:AzlNetWeb.Uri) | Should -Be @('https://192.0.2.21/redfish/v1', 'https://192.0.2.22/redfish/v1')
            @($r.Rows | Where-Object { $_.Group -eq 'BMC' -and $_.Result -ne 'Passed' }).Count | Should -Be 0
        }
        It 'sends one GET to the service root, without a login' {
            $null = Invoke-Validation (New-InfraFile) -Extra @{ AdditionalEndpoint = 'support.example.invalid' }
            @($global:AzlNetWeb.Method | Select-Object -Unique) | Should -Be 'Get'
            @($global:AzlNetWeb | Where-Object Skip).Count | Should -Be 2
        }
        It 'passes a BMC that answers 401 on the service root (it is reachable)' {
            $global:AzlNetRedfish = '401'
            $r = Invoke-Validation (New-InfraFile) -Extra @{ AdditionalEndpoint = 'support.example.invalid' }
            (@($r.Rows | Where-Object { $_.Group -eq 'BMC' -and $_.Test -eq 'Redfish service root' })[0]).Result | Should -Be 'Passed'
        }
        It 'fails a BMC whose port 443 is closed and does not try Redfish on it; exit 1' {
            $global:AzlNetClosed = @('192.0.2.22:443')
            $r = Invoke-Validation (New-InfraFile) -Extra @{ AdditionalEndpoint = 'support.example.invalid' }
            $r.ExitCode | Should -Be 1
            (@($r.Rows | Where-Object { $_.Target -like '*192.0.2.22' -and $_.Test -eq 'TCP 443' })[0]).Result | Should -Be 'Failed'
            @($global:AzlNetWeb.Uri) | Should -Be @('https://192.0.2.21/redfish/v1')
        }
        It 'warns, but does not fail, when only SSH is closed' {
            $global:AzlNetClosed = @('192.0.2.21:22')
            $r = Invoke-Validation (New-InfraFile) -Extra @{ AdditionalEndpoint = 'support.example.invalid' }
            $r.ExitCode | Should -Be 0 -Because $r.Text
            (@($r.Rows | Where-Object { $_.Test -eq 'TCP 22' -and $_.Target -like '*192.0.2.21' })[0]).Result | Should -Be 'Warning'
        }
        It 'fails a BMC that does not answer the service root' {
            $global:AzlNetRedfish = 'down'
            $r = Invoke-Validation (New-InfraFile)
            $r.ExitCode | Should -Be 1
        }
        It 'skips a node with no bmc.ip_address and tests the others' {
            $nodes = @([ordered]@{ name = 'iic-azl-n01' }, [ordered]@{ name = 'iic-azl-n02'; bmc = [ordered]@{ ip_address = '192.0.2.22' } })
            $r = Invoke-Validation (New-InfraFile -Nodes $nodes) -Extra @{ AdditionalEndpoint = 'support.example.invalid' }
            $r.Text | Should -Match 'iic-azl-n01 has no bmc.ip_address'
            @($global:AzlNetWeb.Uri) | Should -Be @('https://192.0.2.22/redfish/v1')
        }
    }

    Context 'the endpoints' {
        It 'tests the documented endpoints of azure.location: the name resolves and the port answers' {
            $r = Invoke-Validation (New-InfraFile)
            $azure = @($r.Rows | Where-Object Group -EQ 'Azure')
            $azure.Count | Should -BeGreaterThan 10
            @($azure | Where-Object Test -EQ 'DNS').Count | Should -BeGreaterThan 5
            $global:AzlNetDns | Should -Contain 'management.azure.com'
            $global:AzlNetTcp | Should -Contain 'management.azure.com:443'
        }
        It 'fails a Required endpoint that does not resolve, and does not test its port' {
            $global:AzlNetNoDns = @('management.azure.com')
            $r = Invoke-Validation (New-InfraFile)
            $r.ExitCode | Should -Be 1
            (@($r.Rows | Where-Object { $_.Target -eq 'management.azure.com' -and $_.Test -eq 'DNS' })[0]).Result | Should -Be 'Failed'
            $global:AzlNetTcp | Should -Not -Contain 'management.azure.com:443'
        }
        It 'tests an additional endpoint as host:port and as host (443), and fails it when closed' {
            $global:AzlNetClosed = @('vendor.example.invalid:8443')
            $r = Invoke-Validation (New-InfraFile) -Extra @{ AdditionalEndpoint = @('vendor.example.invalid:8443', 'other.example.invalid') }
            $global:AzlNetTcp | Should -Contain 'other.example.invalid:443'
            (@($r.Rows | Where-Object { $_.Target -eq 'vendor.example.invalid' -and $_.Test -eq 'TCP 8443' })[0]).Result | Should -Be 'Failed'
            $r.ExitCode | Should -Be 1
        }
        It 'tests no Azure endpoint for a cloud other than public and says so' {
            $r = Invoke-Validation (New-InfraFile -Cloud 'usgov') -Extra @{ AdditionalEndpoint = 'vendor.example.invalid' }
            @($r.Rows | Where-Object Group -EQ 'Azure').Count | Should -Be 0
            $r.Text | Should -Match 'public cloud only'
        }
    }

    Context '-WhatIf and bad input' {
        It 'plans the tests and contacts nothing' {
            $r = Invoke-Validation (New-InfraFile) -DryRun
            $r.ExitCode | Should -Be 0 -Because $r.Text
            $global:AzlNetTcp.Count | Should -Be 0
            $global:AzlNetDns.Count | Should -Be 0
            $global:AzlNetWeb.Count | Should -Be 0
            @($r.Rows | Where-Object Result -NE 'WouldTest').Count | Should -Be 0
            $r.Rows.Count | Should -BeGreaterThan 6
        }
        It 'exits 2 for a BMC address that is not IPv4, a malformed endpoint, a missing location and an unreadable file' {
            (Invoke-Validation (New-InfraFile -Nodes @([ordered]@{ name = 'n1'; bmc = [ordered]@{ ip_address = 'bmc-one' } }))).ExitCode | Should -Be 2
            (Invoke-Validation (New-InfraFile) -Extra @{ AdditionalEndpoint = 'bad host name' }).ExitCode | Should -Be 2
            (Invoke-Validation (New-InfraFile -Location '')).ExitCode | Should -Be 2
            (Invoke-Validation (Join-Path $TestDrive 'missing.yml')).ExitCode | Should -Be 2
            $global:AzlNetTcp.Count | Should -Be 0
        }
    }

    Context 'the standard' {
        It 'carries the header and holds no address, name or secret of a lab' {
            $text = Get-Content -LiteralPath $script:Script -Raw
            $text | Should -Match '#Requires -Version 7\.0'
            $text | Should -Match 'Set-StrictMode -Version Latest'
            $text | Should -Match ([regex]::Escape('$ErrorActionPreference = ''Stop'''))
            $text | Should -Match 'SupportsShouldProcess'
            $text | Should -Not -Match '\b(?:\d{1,3}\.){3}\d{1,3}\b'
            $text | Should -Not -Match '(?i)read-host|get-credential|connect-az|downloads\.dell\.com'
        }
    }
}
