#Requires -Version 7.0
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }, powershell-yaml
# Part 4, phase 01, tasks 01 and 03: the DHCP reservations of the iDRAC interfaces and of the management NICs (scripts/common/dhcp/AzlDhcpReservation.psm1 and the two
# Invoke-DhcpReservations*-Orchestrated.ps1 scripts). The DhcpServer cmdlets are never called: the module's four seams are mocked, so no DHCP server, no network and no
# Azure is involved. Nothing here was run against a real DHCP server.
# Run: Import-Module Pester -RequiredVersion 5.9.1; Invoke-Pester ./tests/deploy-scripts/DhcpReservations.Tests.ps1
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Pester scopes.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Pester blocks.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test helpers build in-memory fakes.')]
param()

BeforeAll {
    $script:Repo = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..'))
    $script:Module = [IO.Path]::Combine($script:Repo, 'scripts', 'common', 'dhcp', 'AzlDhcpReservation.psm1')
    $phase = [IO.Path]::Combine($script:Repo, 'scripts', 'deploy', '04-cluster-deployment', 'phase-01-hardware-provisioning')
    $script:IdracScript = [IO.Path]::Combine($phase, 'task-01-create-dhcp-reservations-for-idrac-interfaces', 'powershell', 'Invoke-DhcpReservationsIdrac-Orchestrated.ps1')
    $script:MgmtScript = [IO.Path]::Combine($phase, 'task-03-create-dhcp-reservations-for-management-nics', 'powershell', 'Invoke-DhcpReservationsMgmt-Orchestrated.ps1')
    Import-Module powershell-yaml
    Import-Module ([IO.Path]::Combine($script:Repo, 'scripts', 'common', 'infrastructure', 'AzlInfrastructure.psm1')) -Force
    Import-Module $script:Module -Force

    function New-InfraFile {
        param([switch]$NoIdracMac, [switch]$NoNodes, [string]$OobSubnet = '198.51.100.0/24', [switch]$DuplicateIp, [switch]$AdapterStyle)
        $nodes = @(1, 2 | ForEach-Object {
                $n = [ordered]@{
                    name = "azl-n0$_"; serial_number = "SERIAL0$_"
                    bmc  = [ordered]@{ ip_address = $(if ($DuplicateIp) { '198.51.100.11' } else { "198.51.100.1$_" }) }
                }
                if (-not ($NoIdracMac -and $_ -eq 2)) { $n.bmc.mac_address = "00:00:5E:00:53:1$_" }
                if ($AdapterStyle) {
                    $n.network_adapters = @(
                        [ordered]@{ name = 'Port1'; mac_address = "00:00:5E:00:53:0$_"; roles = @('management'); ip_assignment = 'dhcp_reservation'; ip_address = "192.0.2.1$_" }
                        [ordered]@{ name = 'Port2'; mac_address = "00:00:5E:00:53:2$_"; roles = @('storage') }
                    )
                }
                else { $n.management = [ordered]@{ ip_address = "192.0.2.1$_"; mac_address = "00:00:5E:00:53:0$_" } }
                $n
            })
        $doc = [ordered]@{
            cluster    = [ordered]@{ name = 'azl-clus-01' }
            networking = [ordered]@{ oob = [ordered]@{ subnet = $OobSubnet }; management = [ordered]@{ subnet = '192.0.2.0/25' } }
        }
        if (-not $NoNodes) { $doc.nodes = $nodes }
        $file = Join-Path $TestDrive "infra-$([guid]::NewGuid().ToString('N').Substring(0, 6)).yml"
        Set-Content -LiteralPath $file -Value (ConvertTo-Yaml $doc)
        $file
    }
    function Invoke-Script([string]$Path, [string]$File, [hashtable]$Extra = @{}) {
        $global:LASTEXITCODE = $null
        $all = & $Path -InfrastructureFile $File @Extra 6>&1 3>&1 2>&1
        [pscustomobject]@{
            ExitCode = $LASTEXITCODE
            Text     = (@($all | Where-Object { $_ -is [Management.Automation.InformationRecord] -or $_ -is [Management.Automation.WarningRecord] -or $_ -is [Management.Automation.ErrorRecord] } | ForEach-Object { "$_" }) -join "`n")
            Output   = @($all | Where-Object { $_.PSObject.Properties['Action'] })
        }
    }
}

Describe 'ConvertTo-AzlDhcpClientId and Get-AzlDhcpScopeId' {
    It 'writes a MAC as six hyphenated upper case pairs, whatever notation it came in' {
        ConvertTo-AzlDhcpClientId '00:00:5e:00:53:01' | Should -Be '00-00-5E-00-53-01'
        ConvertTo-AzlDhcpClientId '00-00-5E-00-53-01' | Should -Be '00-00-5E-00-53-01'
        ConvertTo-AzlDhcpClientId '00005e005301' | Should -Be '00-00-5E-00-53-01'
        ConvertTo-AzlDhcpClientId '0000.5e00.5301' | Should -Be '00-00-5E-00-53-01'
    }
    It 'answers $null for text that is not a MAC address' {
        ConvertTo-AzlDhcpClientId 'not-a-mac' | Should -BeNullOrEmpty
        ConvertTo-AzlDhcpClientId '00:00:5E:00:53' | Should -BeNullOrEmpty
        ConvertTo-AzlDhcpClientId '' | Should -BeNullOrEmpty
    }
    It 'gives the network address of a CIDR as the scope ID' {
        Get-AzlDhcpScopeId '192.0.2.0/25' | Should -Be '192.0.2.0'
        Get-AzlDhcpScopeId '198.51.100.77/24' | Should -Be '198.51.100.0'
        Get-AzlDhcpScopeId '192.0.2.200/25' | Should -Be '192.0.2.128'
        Get-AzlDhcpScopeId 'nonsense' | Should -BeNullOrEmpty
    }
}

Describe 'Get-AzlDhcpReservationRow' {
    It 'builds the iDRAC rows from nodes[].bmc and networking.oob.subnet, with the names and descriptions of the page' {
        $infra = Import-AzlInfrastructure -Path (New-InfraFile) -SkipValidation
        $rows = @(Get-AzlDhcpReservationRow -Infrastructure $infra -Kind Idrac)
        $rows.Count | Should -Be 2
        $rows[0].Name | Should -Be 'azl-n01-iDRAC'
        $rows[0].IPAddress | Should -Be '198.51.100.11'
        $rows[0].ClientId | Should -Be '00-00-5E-00-53-11'
        $rows[0].Description | Should -Be 'iDRAC for azl-n01 (Service Tag: SERIAL01)'
        $rows[0].ScopeId | Should -Be '198.51.100.0'
        @($rows | ForEach-Object { $_.Problems.Count }) | Should -Be @(0, 0)
    }
    It 'builds the management rows from the management port (nodes[].management)' {
        $infra = Import-AzlInfrastructure -Path (New-InfraFile) -SkipValidation
        $rows = @(Get-AzlDhcpReservationRow -Infrastructure $infra -Kind Management)
        $rows[1].Name | Should -Be 'azl-n02-mgmt'
        $rows[1].IPAddress | Should -Be '192.0.2.12'
        $rows[1].MacAddress | Should -Be '00:00:5E:00:53:02'
        $rows[1].Description | Should -Be 'Mgmt NIC for azl-n02 (Service Tag: SERIAL02)'
        $rows[1].ScopeId | Should -Be '192.0.2.0'
    }
    It 'takes the management port out of nodes[].network_adapters (the port with the management role, not the storage port)' {
        $infra = Import-AzlInfrastructure -Path (New-InfraFile -AdapterStyle) -SkipValidation
        $rows = @(Get-AzlDhcpReservationRow -Infrastructure $infra -Kind Management)
        $rows[0].MacAddress | Should -Be '00:00:5E:00:53:01'
        $rows[0].IPAddress | Should -Be '192.0.2.11'
    }
    It 'says what is wrong: a node with no MAC address, and takes -MacAddress for it without replacing a MAC the file has' {
        $infra = Import-AzlInfrastructure -Path (New-InfraFile -NoIdracMac) -SkipValidation
        $rows = @(Get-AzlDhcpReservationRow -Infrastructure $infra -Kind Idrac)
        $rows[1].Problems -join ' ' | Should -Match 'no MAC address'
        $fixed = @(Get-AzlDhcpReservationRow -Infrastructure $infra -Kind Idrac -MacAddress @{ 'azl-n02' = '00:00:5E:00:53:99'; 'azl-n01' = 'AA:AA:AA:AA:AA:AA' })
        $fixed[1].Problems.Count | Should -Be 0
        $fixed[1].MacSource | Should -Be '-MacAddress'
        $fixed[0].MacAddress | Should -Be '00:00:5E:00:53:11'
        $fixed[0].MacSource | Should -Be 'infrastructure.yml'
    }
    It 'says what is wrong: an address used twice, and an address outside the subnet' {
        $infra = Import-AzlInfrastructure -Path (New-InfraFile -DuplicateIp) -SkipValidation
        @(Get-AzlDhcpReservationRow -Infrastructure $infra -Kind Idrac)[0].Problems -join ' ' | Should -Match 'used by 2 nodes'
        $outside = Import-AzlInfrastructure -Path (New-InfraFile -OobSubnet '203.0.113.0/24') -SkipValidation
        @(Get-AzlDhcpReservationRow -Infrastructure $outside -Kind Idrac)[0].Problems -join ' ' | Should -Match 'outside networking.oob.subnet'
    }
}

Describe 'Invoke-AzlDhcpReservation (the DhcpServer cmdlets are mocked)' {
    BeforeEach {
        $infra = Import-AzlInfrastructure -Path (New-InfraFile) -SkipValidation
        $script:Rows = @(Get-AzlDhcpReservationRow -Infrastructure $infra -Kind Idrac)
        $script:Existing = @()
        Mock -ModuleName AzlDhcpReservation Test-AzlDhcpServerModule { $true }
        Mock -ModuleName AzlDhcpReservation Get-AzlDhcpScopeRecord { [pscustomobject]@{ ScopeId = $ScopeId } }
        Mock -ModuleName AzlDhcpReservation Get-AzlDhcpReservationRecord { $script:Existing }
        Mock -ModuleName AzlDhcpReservation Add-AzlDhcpReservationRecord { }
    }
    It 'creates a reservation for every row of an empty scope, with the name, address, client ID and description of the row' {
        $r = @(Invoke-AzlDhcpReservation -Row $script:Rows -DhcpServer 'dhcp.contoso.com' -ScopeId '198.51.100.0')
        @($r.Action) | Should -Be @('Created', 'Created')
        Should -Invoke -ModuleName AzlDhcpReservation Add-AzlDhcpReservationRecord -Times 2 -Exactly
        Should -Invoke -ModuleName AzlDhcpReservation Add-AzlDhcpReservationRecord -Times 1 -Exactly -ParameterFilter { $DhcpServer -eq 'dhcp.contoso.com' -and $ScopeId -eq '198.51.100.0' -and $Row.Name -eq 'azl-n01-iDRAC' -and $Row.ClientId -eq '00-00-5E-00-53-11' -and $Row.IPAddress -eq '198.51.100.11' }
    }
    It 'with -WhatIf reads the scope and the reservations, says WouldCreate and creates nothing' {
        $r = @(Invoke-AzlDhcpReservation -Row $script:Rows -DhcpServer 'dhcp.contoso.com' -ScopeId '198.51.100.0' -WhatIf)
        @($r.Action) | Should -Be @('WouldCreate', 'WouldCreate')
        Should -Invoke -ModuleName AzlDhcpReservation Add-AzlDhcpReservationRecord -Times 0 -Exactly
        Should -Invoke -ModuleName AzlDhcpReservation Get-AzlDhcpReservationRecord -Times 1 -Exactly
    }
    It 'leaves a reservation that already has this address and client ID alone (the server writes the client ID in lower case)' {
        $script:Existing = @([pscustomobject]@{ Name = 'azl-n01-iDRAC'; IPAddress = [System.Net.IPAddress]::Parse('198.51.100.11'); ClientId = '00-00-5e-00-53-11' })
        $r = @(Invoke-AzlDhcpReservation -Row $script:Rows -DhcpServer 'dhcp' -ScopeId '198.51.100.0')
        @($r.Action) | Should -Be @('AlreadyExists', 'Created')
        Should -Invoke -ModuleName AzlDhcpReservation Add-AzlDhcpReservationRecord -Times 1 -Exactly
    }
    It 'reports a Conflict, and changes nothing for it, when the client ID has another address or the address another client ID' {
        $script:Existing = @(
            [pscustomobject]@{ Name = 'old'; IPAddress = '198.51.100.99'; ClientId = '00-00-5e-00-53-11' }
            [pscustomobject]@{ Name = 'other'; IPAddress = '198.51.100.12'; ClientId = 'aa-aa-aa-aa-aa-aa' }
        )
        $r = @(Invoke-AzlDhcpReservation -Row $script:Rows -DhcpServer 'dhcp' -ScopeId '198.51.100.0')
        @($r.Action) | Should -Be @('Conflict', 'Conflict')
        $r[0].Detail | Should -Match 'Remove-DhcpServerv4Reservation'
        Should -Invoke -ModuleName AzlDhcpReservation Add-AzlDhcpReservationRecord -Times 0 -Exactly
    }
    It 'throws when the DhcpServer module is missing, and when the scope does not exist' {
        Mock -ModuleName AzlDhcpReservation Test-AzlDhcpServerModule { $false }
        { Invoke-AzlDhcpReservation -Row $script:Rows -DhcpServer 'dhcp' -ScopeId '198.51.100.0' } | Should -Throw '*DhcpServer module is not installed*'
        Mock -ModuleName AzlDhcpReservation Test-AzlDhcpServerModule { $true }
        Mock -ModuleName AzlDhcpReservation Get-AzlDhcpScopeRecord { throw 'no such scope' }
        { Invoke-AzlDhcpReservation -Row $script:Rows -DhcpServer 'dhcp' -ScopeId '198.51.100.0' } | Should -Throw '*Scope 198.51.100.0 was not found*'
        Should -Invoke -ModuleName AzlDhcpReservation Add-AzlDhcpReservationRecord -Times 0 -Exactly
    }
}

Describe 'Invoke-AzlDhcpReservationTask (the whole task, the DhcpServer cmdlets mocked)' {
    BeforeEach {
        $script:Existing = @()
        Mock -ModuleName AzlDhcpReservation Test-AzlDhcpServerModule { $true }
        Mock -ModuleName AzlDhcpReservation Get-AzlDhcpScopeRecord { [pscustomobject]@{ ScopeId = $ScopeId } }
        Mock -ModuleName AzlDhcpReservation Get-AzlDhcpReservationRecord { $script:Existing }
        Mock -ModuleName AzlDhcpReservation Add-AzlDhcpReservationRecord { }
    }
    It 'WindowsDhcp: creates the management reservations in the scope of the subnet and writes an evidence report' {
        $report = Join-Path $TestDrive 'ev1'
        $r = Invoke-AzlDhcpReservationTask -Kind Management -InfrastructureFile (New-InfraFile) -Target WindowsDhcp -DhcpServer 'dhcp.contoso.com' -ReportDirectory $report 6>$null
        $r.ExitCode | Should -Be 0
        Should -Invoke -ModuleName AzlDhcpReservation Add-AzlDhcpReservationRecord -Times 2 -Exactly -ParameterFilter { $ScopeId -eq '192.0.2.0' }
        $evidence = Get-Content -LiteralPath (Join-Path $report 'dhcp-reservations-management-evidence.json') -Raw | ConvertFrom-Json
        $evidence.mode | Should -Be 'Apply'
        $evidence.target | Should -Be 'WindowsDhcp'
        $evidence.scopeId | Should -Be '192.0.2.0'
        @($evidence.nodes.action) | Should -Be @('Created', 'Created')
        (Get-Content -LiteralPath (Join-Path $report 'dhcp-reservations-management-evidence.json') -Raw) | Should -Not -Match '(?i)password|secret|token'
    }
    It '-Plan creates nothing and the evidence says Plan' {
        $report = Join-Path $TestDrive 'ev2'
        $r = Invoke-AzlDhcpReservationTask -Kind Idrac -InfrastructureFile (New-InfraFile) -Target WindowsDhcp -DhcpServer 'dhcp' -Plan -ReportDirectory $report 6>$null
        $r.ExitCode | Should -Be 0
        Should -Invoke -ModuleName AzlDhcpReservation Add-AzlDhcpReservationRecord -Times 0 -Exactly
        $evidence = Get-Content -LiteralPath (Join-Path $report 'dhcp-reservations-idrac-evidence.json') -Raw | ConvertFrom-Json
        $evidence.mode | Should -Be 'Plan'
        @($evidence.nodes.action) | Should -Be @('WouldCreate', 'WouldCreate')
    }
    It 'exit code 1 when a reservation conflicts' {
        $script:Existing = @([pscustomobject]@{ Name = 'x'; IPAddress = '198.51.100.11'; ClientId = 'aa-aa-aa-aa-aa-aa' })
        $r = Invoke-AzlDhcpReservationTask -Kind Idrac -InfrastructureFile (New-InfraFile) -Target WindowsDhcp -DhcpServer 'dhcp' 6>$null 2>$null
        $r.ExitCode | Should -Be 1
    }
    It 'exit code 1 when the scope does not exist' {
        Mock -ModuleName AzlDhcpReservation Get-AzlDhcpScopeRecord { throw 'no such scope' }
        $r = Invoke-AzlDhcpReservationTask -Kind Idrac -InfrastructureFile (New-InfraFile) -Target WindowsDhcp -DhcpServer 'dhcp' 6>$null 2>$null
        $r.ExitCode | Should -Be 1
        Should -Invoke -ModuleName AzlDhcpReservation Add-AzlDhcpReservationRecord -Times 0 -Exactly
    }
    It 'exit code 2 with WindowsDhcp and no -DhcpServer, and the DHCP server is not touched' {
        $r = Invoke-AzlDhcpReservationTask -Kind Idrac -InfrastructureFile (New-InfraFile) -Target WindowsDhcp 6>$null 2>$null
        $r.ExitCode | Should -Be 2
        Should -Invoke -ModuleName AzlDhcpReservation Get-AzlDhcpScopeRecord -Times 0 -Exactly
    }
    It 'exit code 2 when a node has no MAC address (the DHCP server is not touched)' {
        $r = Invoke-AzlDhcpReservationTask -Kind Idrac -InfrastructureFile (New-InfraFile -NoIdracMac) -Target WindowsDhcp -DhcpServer 'dhcp' 6>$null 2>$null
        $r.ExitCode | Should -Be 2
        Should -Invoke -ModuleName AzlDhcpReservation Get-AzlDhcpScopeRecord -Times 0 -Exactly
    }
    It 'Customer (the default): writes the request for the network team and the evidence, and calls no DHCP cmdlet' {
        $report = Join-Path $TestDrive 'ev3'
        $r = Invoke-AzlDhcpReservationTask -Kind Idrac -InfrastructureFile (New-InfraFile) -ReportDirectory $report 6>$null
        $r.ExitCode | Should -Be 0
        $md = Get-Content -LiteralPath (Join-Path $report 'dhcp-reservations-idrac-customer-request.md') -Raw
        $md | Should -Match '\| azl-n01 \| 00:00:5E:00:53:11 \| 198\.51\.100\.11 \| azl-n01-iDRAC \| iDRAC for azl-n01 \(Service Tag: SERIAL01\) \| 198\.51\.100\.0/24 \|'
        $md | Should -Match '- \[ \] every node has one reservation'
        Should -Invoke -ModuleName AzlDhcpReservation Get-AzlDhcpScopeRecord -Times 0 -Exactly
        Should -Invoke -ModuleName AzlDhcpReservation Add-AzlDhcpReservationRecord -Times 0 -Exactly
        (Get-Content -LiteralPath (Join-Path $report 'dhcp-reservations-idrac-evidence.json') -Raw | ConvertFrom-Json).nodes[0].action | Should -Be 'HandedOff'
    }
    It 'an empty node list is not an error' {
        $r = Invoke-AzlDhcpReservationTask -Kind Idrac -InfrastructureFile (New-InfraFile -NoNodes) 6>$null
        $r.ExitCode | Should -Be 0
    }
}

Describe 'The two scripts' {
    It '<Name> has the standard header, a mandatory -InfrastructureFile, -Plan, supports -WhatIf and is not a placeholder, and its help has .LINK sources' -ForEach @(
        @{ Name = 'Invoke-DhcpReservationsIdrac-Orchestrated.ps1'; Path = $null }
        @{ Name = 'Invoke-DhcpReservationsMgmt-Orchestrated.ps1'; Path = $null }
    ) {
        $path = if ($Name -like '*Idrac*') { $script:IdracScript } else { $script:MgmtScript }
        $text = Get-Content -LiteralPath $path -Raw
        $text | Should -Match '(?m)^#Requires -Version 7\.0'
        $text | Should -Match 'Set-StrictMode -Version Latest'
        $text | Should -Match "\`$ErrorActionPreference = 'Stop'"
        $text | Should -Not -Match '(?m)^# PLACEHOLDER:|Invoke-Deployment(AzCliPowerShell|Orchestrated|Standalone)'
        $text | Should -Match 'learn\.microsoft\.com/en-us/powershell/module/dhcpserver/add-dhcpserverv4reservation'
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$null, [ref]$null)
        $names = @($ast.ParamBlock.Parameters | ForEach-Object { $_.Name.VariablePath.UserPath })
        $names | Should -Contain 'InfrastructureFile'
        $names | Should -Contain 'Plan'
        $names | Should -Not -Contain 'ConfigPath'
        $text | Should -Match 'SupportsShouldProcess'
    }
    It '<Name> exits 2 with "Cannot read the infrastructure file" when the file does not exist' -ForEach @(
        @{ Name = 'iDRAC'; Which = 'Idrac' }
        @{ Name = 'management'; Which = 'Mgmt' }
    ) {
        $path = if ($Which -eq 'Idrac') { $script:IdracScript } else { $script:MgmtScript }
        $r = Invoke-Script $path (Join-Path $TestDrive 'does-not-exist.yml')
        $r.ExitCode | Should -Be 2
        $r.Text | Should -Match 'Cannot read the infrastructure file'
    }
    It '<Name> hands the request off by default and writes the evidence (nothing is sent to a server)' -ForEach @(
        @{ Name = 'iDRAC'; Which = 'Idrac' }
        @{ Name = 'management'; Which = 'Mgmt' }
    ) {
        $path = if ($Which -eq 'Idrac') { $script:IdracScript } else { $script:MgmtScript }
        $report = Join-Path $TestDrive "script-$Which"
        $r = Invoke-Script $path (New-InfraFile) @{ ReportDirectory = $report }
        $r.ExitCode | Should -Be 0 -Because $r.Text
        @(Get-ChildItem -LiteralPath $report -File | ForEach-Object Name | Sort-Object) | Should -Be @("dhcp-reservations-$($Which -eq 'Idrac' ? 'idrac' : 'management')-customer-request.md", "dhcp-reservations-$($Which -eq 'Idrac' ? 'idrac' : 'management')-evidence.json")
    }
    It 'the iDRAC script takes -MacAddress for a node the file has no MAC for' {
        $r = Invoke-Script $script:IdracScript (New-InfraFile -NoIdracMac) @{ MacAddress = @{ 'azl-n02' = '00:00:5E:00:53:12' } }
        $r.ExitCode | Should -Be 0 -Because $r.Text
        $r.Text | Should -Match 'MAC from -MacAddress'
        $bad = Invoke-Script $script:IdracScript (New-InfraFile -NoIdracMac)
        $bad.ExitCode | Should -Be 2
        $bad.Text | Should -Match 'azl-n02: no MAC address'
    }
    It 'neither script asks for a value, signs in, or calls Azure' {
        foreach ($p in $script:IdracScript, $script:MgmtScript, $script:Module) {
            $text = Get-Content -LiteralPath $p -Raw
            $text | Should -Not -Match '(?i)Read-Host|Get-Credential|Connect-AzAccount|az login|az account|client_secret|ClientSecret'
        }
    }
}
