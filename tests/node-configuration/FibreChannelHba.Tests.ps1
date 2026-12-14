#Requires -Version 7.0
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }, powershell-yaml
# Test-FibreChannelHba.ps1 (phase 03, task 12): the read only Fibre Channel HBA check. Invoke-Command is mocked; no machine, SAN or Azure is used.
# Run: Import-Module Pester -RequiredVersion 5.9.1; Invoke-Pester ./tests/node-configuration/FibreChannelHba.Tests.ps1
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'A Pester mock body runs in the scope of the script under test; a global is how the test hands it the machine state and collects the calls.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Pester scopes.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test helpers build in-memory fakes.')]
param()

BeforeAll {
    function New-TestInfrastructure {
        param(
            [string]$Architecture = 'san',
            [string]$SanType = 'fibre_channel',
            [int]$HbaCount = 1,
            [switch]$OmitArchitecture,
            [switch]$OmitSanType,
            [switch]$EmptyHbas,
            [switch]$HbasNotList,
            [switch]$OmitSlot,
            [switch]$EmptySlot,
            [switch]$OmitModel
        )

        $hbaList = @()
        for ($index = 0; $index -lt $HbaCount; $index++) {
            $hba = [ordered]@{}
            if (-not $OmitSlot) {
                $hba.slot = if ($EmptySlot) { '' } else { "Slot $($index + 3)" }
            }
            if (-not $OmitModel) {
                $hba.model = 'FCX-1000'
            }
            $hba.type = 'fibre_channel'
            $hbaList += , $hba
        }

        if ($EmptyHbas) {
            $hbasValue = @()
        }
        elseif ($HbasNotList) {
            $hbasValue = 'not-a-list'
        }
        else {
            $hbasValue = $hbaList
        }

        $node1 = [ordered]@{
            name = 'iic-n01'
            network_adapters = @(
                [ordered]@{
                    name = 'Port0'
                    mac_address = '00:00:5E:00:53:10'
                    roles = @('management')
                    ip_assignment = 'static'
                    ip_address = '192.0.2.11'
                }
            )
            san = [ordered]@{ hbas = $hbasValue }
        }

        $node2 = [ordered]@{
            name = 'iic-n02'
            network_adapters = @(
                [ordered]@{
                    name = 'Port0'
                    mac_address = '00:00:5E:00:53:11'
                    roles = @('management')
                    ip_assignment = 'static'
                    ip_address = '192.0.2.12'
                }
            )
            san = [ordered]@{ hbas = $hbasValue }
        }

        $scenario = [ordered]@{}
        if (-not $OmitArchitecture) {
            $scenario.storage_architecture = $Architecture
        }

        $san = [ordered]@{}
        if (-not $OmitSanType) {
            $san.type = $SanType
        }

        $document = [ordered]@{
            scenario = $scenario
            cluster = [ordered]@{ name = 'iic-clus01' }
            storage = [ordered]@{ san = $san }
            nodes = @($node1, $node2)
        }

        $file = Join-Path $TestDrive ("infrastructure-{0}.yaml" -f [guid]::NewGuid().ToString('N'))
        ConvertTo-Yaml $document | Set-Content -LiteralPath $file -Encoding utf8
        return $file
    }

    function New-RemoteHbaState {
        param(
            [string]$Computer,
            [int]$AdapterCount = 1,
            [string]$Model = 'Acme FCX-1000 Fibre Channel Adapter',
            [string]$ModelDescription = 'Acme FCX-1000 Fibre Channel Adapter',
            [string]$DriverVersion = '1.2.3',
            [string]$FirmwareVersion = 'F9',
            [bool]$IsSigned = $true,
            [string]$ProviderName = 'Acme Systems',
            [switch]$NoDrivers,
            [string]$ReadError = '',
            [string]$DriversReadError = ''
        )

        $adapters = @()
        for ($index = 0; $index -lt $AdapterCount; $index++) {
            $adapters += , @{
                Manufacturer = 'Acme Systems'
                Model = $Model
                ModelDescription = $ModelDescription
                DriverName = 'acmefc.sys'
                DriverVersion = $DriverVersion
                FirmwareVersion = $FirmwareVersion
            }
        }

        $drivers = @()
        if (-not $NoDrivers) {
            $drivers += , @{
                DeviceName = 'Acme Fibre Channel Adapter'
                ProviderName = $ProviderName
                DriverVersion = $DriverVersion
                IsSigned = $IsSigned
                Signer = 'Acme Systems'
            }
        }

        return @{
            Computer = $Computer
            Adapters = $adapters
            Drivers = $drivers
            ReadError = $ReadError
            DriversReadError = $DriversReadError
        }
    }

    function Set-DefaultRemoteHbaState {
        param(
            [string]$Model = 'Acme FCX-1000 Fibre Channel Adapter',
            [string]$ModelDescription = 'Acme FCX-1000 Fibre Channel Adapter',
            [string]$FirmwareN01 = 'F9',
            [string]$FirmwareN02 = 'F9',
            [string]$DriverVersion = '1.2.3',
            [bool]$IsSigned = $true,
            [string]$ProviderName = 'Acme Systems',
            [int]$AdapterCountN01 = 1,
            [int]$AdapterCountN02 = 1,
            [switch]$NoDriversN01,
            [switch]$NoDriversN02
        )

        $global:AzlHbaState['192.0.2.11'] = New-RemoteHbaState -Computer '192.0.2.11' -AdapterCount $AdapterCountN01 -Model $Model -ModelDescription $ModelDescription -DriverVersion $DriverVersion -FirmwareVersion $FirmwareN01 -IsSigned $IsSigned -ProviderName $ProviderName -NoDrivers:$NoDriversN01
        $global:AzlHbaState['192.0.2.12'] = New-RemoteHbaState -Computer '192.0.2.12' -AdapterCount $AdapterCountN02 -Model $Model -ModelDescription $ModelDescription -DriverVersion $DriverVersion -FirmwareVersion $FirmwareN02 -IsSigned $IsSigned -ProviderName $ProviderName -NoDrivers:$NoDriversN02
    }

    function Invoke-HbaTestScript {
        param(
            [Parameter(Mandatory)]
            [string]$File,
            [hashtable]$Extra = @{}
        )

        $fake = [pscredential]::new('iic-user', (ConvertTo-SecureString -String ([guid]::NewGuid().ToString()) -AsPlainText -Force))

        $global:LASTEXITCODE = 0
        $captured = @(& $script:Script -InfrastructureFile $File -Credential $fake @Extra 6>&1 3>&1 2>&1)
        $exitCode = $LASTEXITCODE

        $rows = @($captured | Where-Object {
                $null -ne $_ -and
                $null -ne $_.PSObject.Properties['Item'] -and
                $null -ne $_.PSObject.Properties['Action']
            })

        $text = (@($captured | ForEach-Object {
                    if ($_ -is [System.Management.Automation.InformationRecord]) { [string]$_.MessageData }
                    elseif ($_ -is [System.Management.Automation.WarningRecord]) { [string]$_.Message }
                    elseif ($_ -is [System.Management.Automation.ErrorRecord]) { [string]$_.ToString() }
                })) -join [Environment]::NewLine

        return [pscustomobject]@{
            Rows = $rows
            ExitCode = $exitCode
            Text = $text
        }
    }

    function Get-HbaRow {
        param(
            [Parameter(Mandatory)]$Result,
            [Parameter(Mandatory)][string]$Item
        )
        return @($Result.Rows | Where-Object { $_.Item -eq $Item })
    }

    function Get-FailedHbaRows {
        param([Parameter(Mandatory)]$Result)
        return @($Result.Rows | Where-Object { $_.Action -eq 'Failed' })
    }
}

Describe 'Test-FibreChannelHba.ps1' {
    BeforeAll {
        $script:Script = Join-Path $PSScriptRoot '..\..\scripts\deploy\04-cluster-deployment\phase-03-os-configuration\task-12-fibre-channel-hba-drivers\powershell\Test-FibreChannelHba.ps1' |
            Resolve-Path |
            Select-Object -ExpandProperty Path
    }

    BeforeEach {
        $global:AzlHbaState = @{}
        $global:AzlHbaFail = @{}
        $global:AzlHbaCalls = [System.Collections.Generic.List[object]]::new()

        Mock Invoke-Command {
            if ($ScriptBlock.ToString().Trim() -eq '$true') { return $true }
            $global:AzlHbaCalls.Add([pscustomobject]@{
                    Step = [string]$ArgumentList[0]
                    ComputerName = [string]$ComputerName
                })
            if ($global:AzlHbaFail.ContainsKey([string]$ComputerName)) {
                throw [string]$global:AzlHbaFail[[string]$ComputerName]
            }
            $global:AzlHbaState[[string]$ComputerName]
        }
    }

    AfterAll {
        Remove-Variable -Name AzlHbaState, AzlHbaFail, AzlHbaCalls -Scope Global -ErrorAction SilentlyContinue
    }

    It 'exits 0 with a message when the storage architecture is s2d' {
        $file = New-TestInfrastructure -Architecture 's2d'
        $result = Invoke-HbaTestScript -File $file

        $result.ExitCode | Should -Be 0
        $result.Text | Should -Match 'no Fibre Channel HBA'
        @($result.Rows).Count | Should -Be 0
    }

    It 'exits 0 and mentions iSCSI when the SAN type is iscsi' {
        $file = New-TestInfrastructure -SanType 'iscsi'
        $result = Invoke-HbaTestScript -File $file

        $result.ExitCode | Should -Be 0
        $result.Text | Should -Match 'iSCSI'
    }

    It 'exits 2 when the infrastructure file is missing' {
        $result = Invoke-HbaTestScript -File (Join-Path $TestDrive 'missing-infrastructure.yaml')
        $result.ExitCode | Should -Be 2
    }

    It 'exits 2 when scenario.storage_architecture is missing' {
        $result = Invoke-HbaTestScript -File (New-TestInfrastructure -OmitArchitecture)
        $result.ExitCode | Should -Be 2
    }

    It 'exits 2 when the SAN type is neither fibre_channel nor iscsi' {
        $result = Invoke-HbaTestScript -File (New-TestInfrastructure -SanType 'ethernet')
        $result.ExitCode | Should -Be 2
    }

    It 'exits 2 when a node lists no Fibre Channel HBAs' {
        $result = Invoke-HbaTestScript -File (New-TestInfrastructure -EmptyHbas)
        $result.ExitCode | Should -Be 2
    }

    It 'exits 2 when hbas is not a list' {
        $result = Invoke-HbaTestScript -File (New-TestInfrastructure -HbasNotList)
        $result.ExitCode | Should -Be 2
    }

    It 'exits 2 when an HBA slot is missing' {
        $result = Invoke-HbaTestScript -File (New-TestInfrastructure -OmitSlot)
        $result.ExitCode | Should -Be 2
    }

    It 'exits 2 when an HBA slot is empty' {
        $result = Invoke-HbaTestScript -File (New-TestInfrastructure -EmptySlot)
        $result.ExitCode | Should -Be 2
    }

    It 'accepts an FC HBA without a ports key' {
        Set-DefaultRemoteHbaState
        $result = Invoke-HbaTestScript -File (New-TestInfrastructure)
        $result.ExitCode | Should -Not -Be 2
    }

    It 'verifies matching HBAs, signed drivers, and consistent versions on both nodes' {
        Set-DefaultRemoteHbaState
        $result = Invoke-HbaTestScript -File (New-TestInfrastructure)

        $result.ExitCode | Should -Be 0
        @(Get-FailedHbaRows -Result $result).Count | Should -Be 0
        (Get-HbaRow -Result $result -Item 'node iic-n01 HBAs')[0].Action | Should -Be 'Verified'
        (Get-HbaRow -Result $result -Item 'node iic-n01 HBA model')[0].Action | Should -Be 'Verified'
        (Get-HbaRow -Result $result -Item 'node iic-n01 HBA driver')[0].Action | Should -Be 'Verified'
        (Get-HbaRow -Result $result -Item 'same HBA driver and firmware on every node')[0].Action | Should -Be 'Verified'
        $oemRows = @(Get-HbaRow -Result $result -Item 'OEM driver and firmware version')
        $oemRows.Count | Should -Be 1
        $oemRows[0].Action | Should -Be 'Warning'
    }

    It 'checks an FC SAN when the storage architecture is hybrid' {
        Set-DefaultRemoteHbaState
        $result = Invoke-HbaTestScript -File (New-TestInfrastructure -Architecture 'hybrid')

        $result.ExitCode | Should -Be 0
        (Get-HbaRow -Result $result -Item 'node iic-n01 HBA model')[0].Action | Should -Be 'Verified'
    }

    It 'fails when a node reports zero adapters' {
        Set-DefaultRemoteHbaState -AdapterCountN01 0
        $result = Invoke-HbaTestScript -File (New-TestInfrastructure)

        $result.ExitCode | Should -Be 1
        (Get-HbaRow -Result $result -Item 'node iic-n01 HBAs')[0].Action | Should -Be 'Failed'
    }

    It 'fails when a node reports fewer adapters than the infrastructure file lists' {
        Set-DefaultRemoteHbaState -AdapterCountN01 1 -AdapterCountN02 1
        $result = Invoke-HbaTestScript -File (New-TestInfrastructure -HbaCount 2)

        $result.ExitCode | Should -Be 1
        (Get-HbaRow -Result $result -Item 'node iic-n01 HBAs')[0].Action | Should -Be 'Failed'
    }

    It 'fails when an adapter model does not match the configured model' {
        Set-DefaultRemoteHbaState -Model 'Acme FCX-2000 Fibre Channel Adapter' -ModelDescription 'Acme FCX-2000 Fibre Channel Adapter'
        $result = Invoke-HbaTestScript -File (New-TestInfrastructure)

        $result.ExitCode | Should -Be 1
        (Get-HbaRow -Result $result -Item 'node iic-n01 HBA model')[0].Action | Should -Be 'Failed'
    }

    It 'fails when a matching driver row is unsigned' {
        Set-DefaultRemoteHbaState -IsSigned $false
        $result = Invoke-HbaTestScript -File (New-TestInfrastructure)

        $result.ExitCode | Should -Be 1
        (Get-HbaRow -Result $result -Item 'node iic-n01 HBA driver')[0].Action | Should -Be 'Failed'
    }

    It 'warns rather than fails for a Microsoft driver provider' {
        Set-DefaultRemoteHbaState -ProviderName 'Microsoft Corporation'
        $result = Invoke-HbaTestScript -File (New-TestInfrastructure)

        $result.ExitCode | Should -Be 0
        (Get-HbaRow -Result $result -Item 'node iic-n01 HBA driver')[0].Action | Should -Be 'Warning'
    }

    It 'warns when there is no matching driver row' {
        Set-DefaultRemoteHbaState -NoDriversN01 -NoDriversN02
        $result = Invoke-HbaTestScript -File (New-TestInfrastructure)

        $result.ExitCode | Should -Be 0
        (Get-HbaRow -Result $result -Item 'node iic-n01 HBA driver')[0].Action | Should -Be 'Warning'
    }

    It 'fails a node-level read error and continues checking the other node' {
        Set-DefaultRemoteHbaState
        $global:AzlHbaFail['192.0.2.11'] = 'synthetic remote failure'
        $result = Invoke-HbaTestScript -File (New-TestInfrastructure)

        $result.ExitCode | Should -Be 1
        (Get-HbaRow -Result $result -Item 'node iic-n01 HBAs')[0].Action | Should -Be 'Failed'
        (Get-HbaRow -Result $result -Item 'node iic-n02 HBAs')[0].Action | Should -Be 'Verified'
    }

    It 'fails when a node returns ReadError text' {
        Set-DefaultRemoteHbaState
        $global:AzlHbaState['192.0.2.11'].ReadError = 'synthetic CIM read error'
        $result = Invoke-HbaTestScript -File (New-TestInfrastructure)

        $result.ExitCode | Should -Be 1
        (Get-HbaRow -Result $result -Item 'node iic-n01 HBAs')[0].Action | Should -Be 'Failed'
    }

    It 'fails when nodes report different firmware versions' {
        Set-DefaultRemoteHbaState -FirmwareN01 'F9' -FirmwareN02 'F10'
        $result = Invoke-HbaTestScript -File (New-TestInfrastructure)

        $result.ExitCode | Should -Be 1
        (Get-HbaRow -Result $result -Item 'same HBA driver and firmware on every node')[0].Action | Should -Be 'Failed'
    }

    It 'warns when the configured HBA model is omitted without failing' {
        Set-DefaultRemoteHbaState
        $result = Invoke-HbaTestScript -File (New-TestInfrastructure -OmitModel)

        $result.ExitCode | Should -Be 0
        (Get-HbaRow -Result $result -Item 'node iic-n01 HBA model')[0].Action | Should -Be 'Warning'
        @(Get-FailedHbaRows -Result $result).Count | Should -Be 0
    }

    It 'writes read-only evidence outside the repository and rejects evidence inside it' {
        $file = New-TestInfrastructure
        Set-DefaultRemoteHbaState

        $evidenceDirectory = Join-Path ([IO.Path]::GetTempPath()) ([guid]::NewGuid().ToString('N'))
        try {
            $result = Invoke-HbaTestScript -File $file -Extra @{ EvidencePath = $evidenceDirectory }
            $result.ExitCode | Should -Be 0

            $evidenceFiles = @(Get-ChildItem -LiteralPath $evidenceDirectory -Filter 'fc-hba-*.json' -File)
            $evidenceFiles.Count | Should -Be 1

            $evidence = Get-Content -LiteralPath $evidenceFiles[0].FullName -Raw | ConvertFrom-Json -AsHashtable
            $evidence.schema | Should -Be 1
            $evidence.mode | Should -Be 'read-only'
            @($evidence.nodes).Count | Should -BeGreaterThan 0
            @($evidence.rows).Count | Should -BeGreaterThan 0
        }
        finally {
            Remove-Item -LiteralPath $evidenceDirectory -Recurse -Force -ErrorAction SilentlyContinue
        }

        $repositoryRoot = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
        $insideRepository = Join-Path $repositoryRoot ('evidence-test-' + [guid]::NewGuid().ToString('N'))
        $insideResult = Invoke-HbaTestScript -File $file -Extra @{ EvidencePath = $insideRepository }
        $insideResult.ExitCode | Should -Be 2
        Test-Path -LiteralPath $insideRepository | Should -BeFalse
    }

    It 'contains no commands that install, change or restart anything' {
        $scriptText = Get-Content -LiteralPath $script:Script -Raw
        $scriptText | Should -Not -Match 'Install-|Enable-WindowsOptionalFeature|Restart-Computer|Set-MSDSM|Add-WindowsFeature'
    }

    It 'writes status lines to the requested log file' {
        Set-DefaultRemoteHbaState
        $logFile = Join-Path $TestDrive 'fibre-channel-hba.log'
        $result = Invoke-HbaTestScript -File (New-TestInfrastructure) -Extra @{ LogPath = $logFile }

        $result.ExitCode | Should -Be 0
        Test-Path -LiteralPath $logFile | Should -BeTrue
        (Get-Content -LiteralPath $logFile -Raw) | Should -Match 'Verified|Warning'
    }

    It 'records every remote call as a ReadHbas step' {
        Set-DefaultRemoteHbaState
        $result = Invoke-HbaTestScript -File (New-TestInfrastructure)

        $result.ExitCode | Should -Be 0
        $global:AzlHbaCalls.Count | Should -BeGreaterThan 0
        @($global:AzlHbaCalls | Where-Object { $_.Step -ne 'ReadHbas' }).Count | Should -Be 0
    }
}
