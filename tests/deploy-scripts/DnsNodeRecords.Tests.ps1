#Requires -Version 7.0
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }, powershell-yaml
# Stage 03 (on-premises readiness), phase 01, task 03: New-DnsNodeRecords.ps1 creates the node (and, without secure dynamic updates, the cluster)
# Host (A) records on the primary server of the zone. Every DnsServer and CIM cmdlet is mocked: no DNS server, no domain, no credential is used.
# Run: Import-Module Pester -RequiredVersion 5.9.1; Invoke-Pester ./tests/deploy-scripts/DnsNodeRecords.Tests.ps1
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'A Pester mock body runs in the scope of the script under test; a global is how the test hands it the zone and collects the calls.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Pester scopes.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test helpers build in-memory fakes.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Stub parameters mirror the DnsServer cmdlets.')]
param()

BeforeAll {
    $repo = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..'))
    $script:Script = [IO.Path]::Combine($repo, 'scripts', 'deploy', '03-onprem-readiness', 'phase-01-active-directory', 'task-03-dns-node-a-records', 'powershell', 'New-DnsNodeRecords.ps1')
    Import-Module powershell-yaml

    function Resolve-DnsName { [CmdletBinding()] param([string]$Name, [string]$Type, [string]$Server, [switch]$DnsOnly) }
    function New-CimSession { [CmdletBinding()] param([string]$ComputerName, [pscredential]$Credential) }
    function Remove-CimSession { [CmdletBinding()] param([object]$CimSession) }
    function Get-DnsServerZone { [CmdletBinding()] param([object]$CimSession, [string]$Name) }
    function Get-DnsServerResourceRecord { [CmdletBinding()] param([object]$CimSession, [string]$ZoneName, [string]$Name, [string]$RRType) }
    function Add-DnsServerResourceRecordA { [CmdletBinding()] param([object]$CimSession, [string]$ZoneName, [string]$Name, [string]$IPv4Address) }

    function New-InfraFile {
        param([hashtable]$Directory = @{}, [string]$Identity = 'active_directory', [object[]]$Nodes = $null, [string[]]$Dns = @('192.0.2.4', '192.0.2.5'), [switch]$NoPool)
        $ad = [ordered]@{ domain_fqdn = 'improbability.cloud'; domain_controllers = @('192.0.2.4', '192.0.2.5') }
        foreach ($k in $Directory.Keys) { if ($null -eq $Directory[$k]) { $ad.Remove($k) } else { $ad[$k] = $Directory[$k] } }
        if ($null -eq $Nodes) {
            $Nodes = @(
                [ordered]@{ name = 'iic-azl-n01'; network_adapters = @([ordered]@{ name = 'm1'; roles = @('management'); ip_address = '192.0.2.11' }) }
                [ordered]@{ name = 'iic-azl-n02'; management = [ordered]@{ ip_address = '192.0.2.12' } }
            )
        }
        $management = [ordered]@{ dns_servers = @($Dns) }
        if (-not $NoPool) { $management.infrastructure_pool = [ordered]@{ start = '192.0.2.50'; end = '192.0.2.60' } }
        $doc = [ordered]@{
            scenario = [ordered]@{ identity = $Identity }; identity = [ordered]@{ active_directory = $ad }
            networking = [ordered]@{ management = $management }; cluster = [ordered]@{ name = 'iic-azl-01' }; nodes = @($Nodes)
        }
        $file = Join-Path $TestDrive "infra-$([guid]::NewGuid().ToString('N').Substring(0, 6)).yml"
        Set-Content -LiteralPath $file -Value (ConvertTo-Yaml $doc)
        $file
    }
    function Reset-Dns {
        $global:AzlDnsAdds = [System.Collections.Generic.List[object]]::new()
        $global:AzlDnsExisting = @{}      # record name -> address already in the zone
        $global:AzlDnsSoaCalls = [System.Collections.Generic.List[string]]::new()
        $global:AzlDnsSoaFail = $false
        $global:AzlDnsZoneMissing = $false
        $global:AzlDnsSessions = [System.Collections.Generic.List[object]]::new()
    }
    function Invoke-Records([string]$File, [switch]$DryRun, [hashtable]$Extra = @{}) {
        $global:LASTEXITCODE = $null
        $all = if ($DryRun) { & $script:Script -InfrastructureFile $File @Extra -WhatIf 6>&1 3>&1 2>&1 } else { & $script:Script -InfrastructureFile $File @Extra 6>&1 3>&1 2>&1 }
        $code = $LASTEXITCODE
        [pscustomobject]@{
            ExitCode = $code
            Rows     = @($all | Where-Object { $_.PSObject.Properties['Record'] -and $_.PSObject.Properties['Action'] })
            Text     = (@($all | Where-Object { $_ -is [Management.Automation.InformationRecord] -or $_ -is [Management.Automation.WarningRecord] -or $_ -is [Management.Automation.ErrorRecord] } | ForEach-Object { "$_" }) -join "`n")
        }
    }
}

Describe 'New-DnsNodeRecords.ps1' {
    AfterAll { Remove-Variable -Name AzlDnsAdds, AzlDnsExisting, AzlDnsSoaCalls, AzlDnsSoaFail, AzlDnsZoneMissing, AzlDnsSessions -Scope Global -ErrorAction SilentlyContinue }

    BeforeEach {
        Reset-Dns
        Mock Resolve-DnsName {
            $global:AzlDnsSoaCalls.Add($Server)
            if ($global:AzlDnsSoaFail) { throw 'DNS name does not exist' }
            [pscustomobject]@{ Name = $Name; Type = 'SOA'; PrimaryServer = 'dc02.improbability.cloud.' }
        }
        Mock New-CimSession { $s = [pscustomobject]@{ ComputerName = $ComputerName; Credential = $Credential }; $global:AzlDnsSessions.Add($s); $s }
        Mock Remove-CimSession { }
        Mock Get-DnsServerZone { if ($global:AzlDnsZoneMissing) { throw 'Zone not found' }; [pscustomobject]@{ ZoneName = $Name } }
        Mock Get-DnsServerResourceRecord {
            if ($global:AzlDnsExisting.ContainsKey($Name)) { [pscustomobject]@{ HostName = $Name; RecordData = [pscustomobject]@{ IPv4Address = [System.Net.IPAddress]::Parse($global:AzlDnsExisting[$Name]) } } }
        }
        Mock Add-DnsServerResourceRecordA { $global:AzlDnsAdds.Add([pscustomobject]@{ Name = $Name; Address = $IPv4Address; Zone = $ZoneName; Session = $CimSession }) }
    }

    Context 'the primary server of the zone' {
        It 'asks the SOA record and creates the records on the primary server it names, not on a server of the list' {
            $r = Invoke-Records (New-InfraFile)
            $r.ExitCode | Should -Be 0 -Because $r.Text
            $global:AzlDnsSoaCalls[0] | Should -Be '192.0.2.4'
            @($global:AzlDnsSessions).Count | Should -Be 1
            $global:AzlDnsSessions[0].ComputerName | Should -Be 'dc02.improbability.cloud'
            @($global:AzlDnsAdds.Session | ForEach-Object { $_.ComputerName } | Select-Object -Unique) | Should -Be @('dc02.improbability.cloud')
        }
        It 'tries the next DNS server when the first cannot answer, and stops with exit 1 when none can' {
            $global:AzlDnsSoaFail = $true
            $r = Invoke-Records (New-InfraFile)
            $r.ExitCode | Should -Be 1
            $global:AzlDnsSoaCalls.Count | Should -Be 2
            $r.Text | Should -Match 'primary server of the zone'
            $global:AzlDnsAdds.Count | Should -Be 0
        }
        It 'uses -DnsServer when the SOA cannot be read' {
            $global:AzlDnsSoaFail = $true
            $r = Invoke-Records (New-InfraFile) -Extra @{ DnsServer = 'dc01.improbability.cloud' }
            $r.ExitCode | Should -Be 0 -Because $r.Text
            $global:AzlDnsSessions[0].ComputerName | Should -Be 'dc01.improbability.cloud'
        }
        It 'stops with exit 1 when the server holds no copy of the zone, and creates nothing' {
            $global:AzlDnsZoneMissing = $true
            $r = Invoke-Records (New-InfraFile)
            $r.ExitCode | Should -Be 1
            $r.Text | Should -Match 'holds no copy of the zone'
            $global:AzlDnsAdds.Count | Should -Be 0
        }
        It 'opens the CIM session with the credential when one is given' {
            $cred = [pscredential]::new('user', (ConvertTo-SecureString ([guid]::NewGuid().ToString('N')) -AsPlainText -Force))
            $r = Invoke-Records (New-InfraFile) -Extra @{ Credential = $cred }
            $r.ExitCode | Should -Be 0 -Because $r.Text
            $global:AzlDnsSessions[0].Credential.UserName | Should -Be 'user'
        }
    }

    Context 'the records' {
        It 'creates the node A records from the management port address and nodes[].management.ip_address, in the zone of domain_fqdn' {
            $r = Invoke-Records (New-InfraFile)
            @($r.Rows | Where-Object Action -EQ 'Created').Count | Should -Be 2
            ($global:AzlDnsAdds | Where-Object Name -EQ 'iic-azl-n01').Address | Should -Be '192.0.2.11'
            ($global:AzlDnsAdds | Where-Object Name -EQ 'iic-azl-n02').Address | Should -Be '192.0.2.12'
            @($global:AzlDnsAdds.Zone | Select-Object -Unique) | Should -Be @('improbability.cloud')
        }
        It 'leaves the cluster record to the join when the DNS servers are domain controllers (secure dynamic updates)' {
            $null = Invoke-Records (New-InfraFile)
            $global:AzlDnsAdds.Name | Should -Not -Contain 'iic-azl-01'
        }
        It 'creates the cluster record at the first infrastructure address when dns_secure_dynamic_updates is false' {
            $r = Invoke-Records (New-InfraFile -Directory @{ dns_secure_dynamic_updates = $false })
            $r.ExitCode | Should -Be 0 -Because $r.Text
            ($global:AzlDnsAdds | Where-Object Name -EQ 'iic-azl-01').Address | Should -Be '192.0.2.50'
        }
        It 'derives no secure updates when a DNS server is not a domain controller, and creates the cluster record' {
            $null = Invoke-Records (New-InfraFile -Dns @('192.0.2.4', '198.51.100.9'))
            $global:AzlDnsAdds.Name | Should -Contain 'iic-azl-01'
        }
        It '-Force creates the cluster record under secure dynamic updates' {
            $null = Invoke-Records (New-InfraFile) -Extra @{ Force = $true }
            $global:AzlDnsAdds.Name | Should -Contain 'iic-azl-01'
        }
        It 'creates the client access point record when both its name and address are given' {
            $null = Invoke-Records (New-InfraFile) -Extra @{ ClientAccessPointName = 'iic-azl-cau'; ClientAccessPointAddress = '192.0.2.51' }
            ($global:AzlDnsAdds | Where-Object Name -EQ 'iic-azl-cau').Address | Should -Be '192.0.2.51'
        }
        It 'refuses a client access point name without its address (exit 2)' {
            $r = Invoke-Records (New-InfraFile) -Extra @{ ClientAccessPointName = 'iic-azl-cau' }
            $r.ExitCode | Should -Be 2
            $global:AzlDnsAdds.Count | Should -Be 0
        }
    }

    Context 'idempotence and safety' {
        It 'reports a record that exists with the same address as AlreadyExists and does not add it' {
            $global:AzlDnsExisting['iic-azl-n01'] = '192.0.2.11'
            $r = Invoke-Records (New-InfraFile)
            @($r.Rows | Where-Object Action -EQ 'AlreadyExists').Count | Should -Be 1
            $global:AzlDnsAdds.Name | Should -Not -Contain 'iic-azl-n01'
            $r.ExitCode | Should -Be 0
        }
        It 'fails a record that exists with another address and does not change it' {
            $global:AzlDnsExisting['iic-azl-n01'] = '198.51.100.77'
            $r = Invoke-Records (New-InfraFile)
            $r.ExitCode | Should -Be 1
            (@($r.Rows | Where-Object Action -EQ 'Failed')[0]).Detail | Should -Match '198\.51\.100\.77'
            $global:AzlDnsAdds.Name | Should -Not -Contain 'iic-azl-n01'
        }
        It '-WhatIf creates nothing and reports WouldCreate' {
            $r = Invoke-Records (New-InfraFile) -DryRun
            $r.ExitCode | Should -Be 0 -Because $r.Text
            $global:AzlDnsAdds.Count | Should -Be 0
            @($r.Rows | Where-Object Action -EQ 'WouldCreate').Count | Should -Be 2
        }
        It 'does nothing for local_identity and exits 0' {
            $r = Invoke-Records (New-InfraFile -Identity 'local_identity')
            $r.ExitCode | Should -Be 0
            $global:AzlDnsSessions.Count | Should -Be 0
        }
    }

    Context 'values the file must hold' {
        It 'exits 2 for a node with no management address' {
            $r = Invoke-Records (New-InfraFile -Nodes @([ordered]@{ name = 'iic-azl-n01' }))
            $r.ExitCode | Should -Be 2
            $r.Text | Should -Match 'management address'
        }
        It 'exits 2 for an address that is not IPv4' {
            $r = Invoke-Records (New-InfraFile -Nodes @([ordered]@{ name = 'iic-azl-n01'; management = [ordered]@{ ip_address = 'not-an-address' } }))
            $r.ExitCode | Should -Be 2
        }
        It 'exits 2 for a missing infrastructure pool when the cluster record is needed' {
            $r = Invoke-Records (New-InfraFile -Directory @{ dns_secure_dynamic_updates = $false } -NoPool)
            $r.ExitCode | Should -Be 2
            $r.Text | Should -Match 'infrastructure_pool'
        }
        It 'exits 2 for a file that cannot be read' {
            $r = Invoke-Records (Join-Path $TestDrive 'missing.yml')
            $r.ExitCode | Should -Be 2
        }
    }

    Context 'the standard' {
        It 'carries the header, supports -WhatIf, and holds no address, secret or lab name' {
            $text = Get-Content -LiteralPath $script:Script -Raw
            $text | Should -Match '#Requires -Version 7\.0'
            $text | Should -Match 'Set-StrictMode -Version Latest'
            $text | Should -Match ([regex]::Escape('$ErrorActionPreference = ''Stop'''))
            $text | Should -Match 'SupportsShouldProcess'
            $text | Should -Not -Match '\b(?:\d{1,3}\.){3}\d{1,3}\b'
            $text | Should -Not -Match '(?i)password\s*='
        }
    }
}
