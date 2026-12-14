#Requires -Version 7.0
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }, powershell-yaml
# Test-SanPostDeployment.ps1 (phase 06, task 09): the read only SAN verification after deployment. Invoke-Command is mocked; no machine, SAN or Azure is used.
# Run: Import-Module Pester -RequiredVersion 5.9.1; Invoke-Pester ./tests/post-deployment/SanPostDeployment.Tests.ps1
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'A Pester mock body runs in the scope of the script under test; a global is how the test hands it the machine state and collects the calls.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Pester scopes.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test helpers build in-memory fakes.')]
param()

BeforeAll {
    function New-TestLuns {
        param([int]$Count = 2)

        $lunList = @()
        for ($index = 1; $index -le $Count; $index++) {
            $lunList += [ordered]@{
                name      = 'Data{0:D2}' -f $index
                unique_id = ([guid]::NewGuid().ToString('N').ToUpperInvariant())
            }
        }

        $script:TestLunIds = @($lunList | ForEach-Object { [string]$_.unique_id })
        return , $lunList
    }

    function New-SanTestFile {
        param(
            [string]$Architecture = 'san',
            [string]$SanType = 'fibre_channel',
            [int]$LunCount = 2,
            [object[]]$Luns,
            [switch]$OmitArchitecture
        )

        if ($PSBoundParameters.ContainsKey('Luns')) {
            $lunList = @($Luns)
            $script:TestLunIds = @($lunList | ForEach-Object { [string]$_.unique_id })
        }
        else {
            $lunList = @(New-TestLuns -Count $LunCount)
        }

        $scenario = [ordered]@{}
        if (-not $OmitArchitecture) {
            $scenario.storage_architecture = $Architecture
        }

        $infrastructure = [ordered]@{
            scenario = $scenario
            cluster  = [ordered]@{ name = 'iic-clus01' }
            storage  = [ordered]@{
                san = [ordered]@{
                    type = $SanType
                    luns = $lunList
                }
            }
            nodes    = @(
                [ordered]@{
                    name             = 'iic-n01'
                    network_adapters = @(
                        [ordered]@{
                            name          = 'Port0'
                            mac_address   = '00:00:5E:00:53:11'
                            roles         = @('management')
                            ip_assignment = 'static'
                            ip_address    = '192.0.2.11'
                        }
                    )
                },
                [ordered]@{
                    name             = 'iic-n02'
                    network_adapters = @(
                        [ordered]@{
                            name          = 'Port0'
                            mac_address   = '00:00:5E:00:53:12'
                            roles         = @('management')
                            ip_assignment = 'static'
                            ip_address    = '192.0.2.12'
                        }
                    )
                }
            )
        }

        $file = Join-Path $TestDrive ('infrastructure-{0}.yaml' -f ([guid]::NewGuid().ToString('N')))
        ConvertTo-Yaml -Data $infrastructure | Set-Content -LiteralPath $file
        return $file
    }

    function Set-HealthyRemoteState {
        param([string]$SanType = 'fibre_channel')

        $busType = if ($SanType -eq 'iscsi') { 'iSCSI' } else { 'Fibre Channel' }
        $nodes = @{}

        foreach ($computer in @('192.0.2.11', '192.0.2.12')) {
            $disks = @(
                for ($index = 0; $index -lt $script:TestLunIds.Count; $index++) {
                    @{
                        UniqueId    = $script:TestLunIds[$index]
                        Serial      = 'SERIAL{0:D2}' -f ($index + 1)
                        BusType     = $busType
                        Health      = 'Healthy'
                        Operational = 'OK'
                        Paths       = 2
                    }
                }
            )

            $nodes[$computer] = @{
                Computer          = $computer
                MultipathIo       = 'Enabled'
                LoadBalancePolicy = 'RR'
                SupportedHw       = @('Fictional|SAN Controller')
                IscsiService      = @{ Status = 'Running'; StartType = 'Automatic' }
                AutoClaimIscsi    = $true
                MpioRead          = $true
                Disks             = $disks
            }
        }

        $global:AzlPostState = $nodes
        $global:AzlPostCsv = @{
            Csvs = @(
                for ($index = 0; $index -lt $script:TestLunIds.Count; $index++) {
                    @{
                        Name  = 'Data{0:D2}' -f ($index + 1)
                        State = 'Online'
                        Path  = 'C:\ClusterStorage\Volume{0}' -f ($index + 1)
                    }
                }
            )
        }
    }

    function Invoke-SanTest {
        param(
            [Parameter(Mandatory)]
            [string]$File,
            [hashtable]$Extra = @{}
        )

        $fake = [pscredential]::new('iic-user', (ConvertTo-SecureString -String ([guid]::NewGuid().ToString()) -AsPlainText -Force))
        $global:LASTEXITCODE = 0
        $all = @(& $script:Script -InfrastructureFile $File -Credential $fake @Extra 6>&1 3>&1 2>&1)
        $code = $global:LASTEXITCODE

        $rows = @($all | Where-Object {
                $null -ne $_ -and
                $null -ne $_.PSObject.Properties['Item'] -and
                $null -ne $_.PSObject.Properties['Action']
            })

        $textParts = @(foreach ($entry in $all) {
                if ($entry -is [System.Management.Automation.InformationRecord]) { [string]$entry.MessageData }
                elseif ($entry -is [System.Management.Automation.WarningRecord]) { [string]$entry.Message }
                elseif ($entry -is [System.Management.Automation.ErrorRecord]) { [string]$entry }
            })

        [pscustomobject]@{
            ExitCode = $code
            Rows     = $rows
            Text     = ($textParts -join [Environment]::NewLine)
        }
    }

    function Get-TestRow {
        param(
            [object[]]$Rows,
            [string]$Item
        )
        return @($Rows | Where-Object { [string]$_.Item -eq $Item })
    }

    function Assert-TestRow {
        param(
            [object[]]$Rows,
            [string]$Item,
            [string]$Action
        )

        $found = @(Get-TestRow -Rows $Rows -Item $Item)
        $found.Count | Should -Be 1 -Because "one row '$Item' is expected"
        $found[0].Action | Should -Be $Action -Because "row '$Item'"
    }
}

Describe 'Test-SanPostDeployment.ps1' {
    BeforeAll {
        $script:Script = Join-Path $PSScriptRoot '..\..\scripts\deploy\04-cluster-deployment\phase-06-post-deployment\task-09-post-deployment-verification\powershell\Test-SanPostDeployment.ps1' |
            Resolve-Path |
            Select-Object -ExpandProperty Path
    }

    BeforeEach {
        $global:AzlPostCalls = @()
        $global:AzlPostState = @{}
        $global:AzlPostFail = @{}
        $global:AzlPostCsv = @{ Csvs = @() }
        $global:AzlPostCsvFail = $null

        Mock Invoke-Command {
            if ($ScriptBlock.ToString().Trim() -eq '$true') { return $true }

            $step = [string]$ArgumentList[0]
            $computer = [string]$ComputerName
            $global:AzlPostCalls += [pscustomobject]@{
                Step      = $step
                Computer  = $computer
                Arguments = @($ArgumentList | Select-Object -Skip 1)
            }

            if ($step -eq 'ReadCsv') {
                if ($global:AzlPostCsvFail) { throw [string]$global:AzlPostCsvFail }
                return $global:AzlPostCsv
            }

            if ($global:AzlPostFail.ContainsKey($computer)) {
                throw [string]$global:AzlPostFail[$computer]
            }

            return $global:AzlPostState[$computer]
        }
    }

    AfterAll {
        Remove-Variable -Name AzlPostCalls, AzlPostState, AzlPostFail, AzlPostCsv, AzlPostCsvFail -Scope Global -ErrorAction SilentlyContinue
    }

    It 'returns exit code 2 when storage_architecture is missing' {
        $result = Invoke-SanTest -File (New-SanTestFile -OmitArchitecture)
        $result.ExitCode | Should -Be 2
    }

    It 'returns exit code 2 when the SAN type is unsupported' {
        $result = Invoke-SanTest -File (New-SanTestFile -SanType 'fcoe')
        $result.ExitCode | Should -Be 2
    }

    It 'returns exit code 0 and a message when the design has no SAN' {
        $result = Invoke-SanTest -File (New-SanTestFile -Architecture 's2d')
        $result.ExitCode | Should -Be 0
        $result.Text | Should -Match 'The design has no SAN; no SAN checks are needed\.'
        @($global:AzlPostCalls | Where-Object Step -eq 'ReadNode').Count | Should -Be 0
    }

    It 'checks SAN storage for a hybrid design' {
        $file = New-SanTestFile -Architecture 'hybrid'
        Set-HealthyRemoteState
        $result = Invoke-SanTest -File $file
        $result.ExitCode | Should -Be 0
        @($global:AzlPostCalls | Where-Object Step -eq 'ReadNode').Count | Should -Be 2
    }

    It 'returns exit code 0 when the SAN has no LUNs' {
        $result = Invoke-SanTest -File (New-SanTestFile -LunCount 0)
        $result.ExitCode | Should -Be 0
        $result.Text | Should -Match 'The design has no SAN LUNs'
    }

    It 'returns exit code 2 when a LUN name is blank' {
        $file = New-SanTestFile -Luns @([ordered]@{ name = ' '; unique_id = 'A1B2C3D4E5' })
        (Invoke-SanTest -File $file).ExitCode | Should -Be 2
    }

    It 'returns exit code 2 when a LUN unique_id is malformed' {
        $file = New-SanTestFile -Luns @([ordered]@{ name = 'Data01'; unique_id = 'short' })
        (Invoke-SanTest -File $file).ExitCode | Should -Be 2
    }

    It 'returns exit code 2 when LUN names are duplicated' {
        $file = New-SanTestFile -Luns @(
            [ordered]@{ name = 'Data01'; unique_id = 'UNIQUE-ID-0001' },
            [ordered]@{ name = 'Data01'; unique_id = 'UNIQUE-ID-0002' }
        )
        (Invoke-SanTest -File $file).ExitCode | Should -Be 2
    }

    It 'returns exit code 2 when LUN unique_ids are duplicated' {
        $file = New-SanTestFile -Luns @(
            [ordered]@{ name = 'Data01'; unique_id = 'UNIQUE-ID-0001' },
            [ordered]@{ name = 'Data02'; unique_id = 'UNIQUE-ID-0001' }
        )
        (Invoke-SanTest -File $file).ExitCode | Should -Be 2
    }

    It 'returns exit code 2 when the infrastructure file is missing' {
        (Invoke-SanTest -File (Join-Path $TestDrive 'does-not-exist.yaml')).ExitCode | Should -Be 2
    }

    It 'verifies all expected rows for a healthy Fibre Channel deployment' {
        $file = New-SanTestFile -SanType 'fibre_channel'
        Set-HealthyRemoteState -SanType 'fibre_channel'

        $result = Invoke-SanTest -File $file

        $result.ExitCode | Should -Be 0
        @($result.Rows | Where-Object Action -eq 'Failed').Count | Should -Be 0

        foreach ($nodeName in @('iic-n01', 'iic-n02')) {
            Assert-TestRow -Rows $result.Rows -Item "node $nodeName Multipath I/O" -Action 'Verified'
            Assert-TestRow -Rows $result.Rows -Item "node $nodeName load balance policy" -Action 'Verified'
            Assert-TestRow -Rows $result.Rows -Item "node $nodeName MSDSM hardware" -Action 'Verified'
            foreach ($lunName in @('Data01', 'Data02')) {
                Assert-TestRow -Rows $result.Rows -Item "node $nodeName LUN $lunName" -Action 'Verified'
                @(Get-TestRow -Rows $result.Rows -Item "node $nodeName LUN $lunName paths").Count | Should -Be 0
            }
            @(Get-TestRow -Rows $result.Rows -Item "node $nodeName iSCSI service").Count | Should -Be 0
        }

        Assert-TestRow -Rows $result.Rows -Item 'same LUNs on every node' -Action 'Verified'
        Assert-TestRow -Rows $result.Rows -Item 'CSV Data01' -Action 'Verified'
        Assert-TestRow -Rows $result.Rows -Item 'CSV Data02' -Action 'Verified'
    }

    It 'verifies the iSCSI service and auto-claim rows for an iSCSI deployment' {
        $file = New-SanTestFile -SanType 'iscsi'
        Set-HealthyRemoteState -SanType 'iscsi'

        $result = Invoke-SanTest -File $file

        $result.ExitCode | Should -Be 0
        foreach ($nodeName in @('iic-n01', 'iic-n02')) {
            Assert-TestRow -Rows $result.Rows -Item "node $nodeName iSCSI service" -Action 'Verified'
            Assert-TestRow -Rows $result.Rows -Item "node $nodeName iSCSI auto-claim" -Action 'Verified'
        }
    }

    It 'fails when Multipath I/O is disabled' {
        $file = New-SanTestFile
        Set-HealthyRemoteState
        $global:AzlPostState['192.0.2.11'].MultipathIo = 'Disabled'

        $result = Invoke-SanTest -File $file

        $result.ExitCode | Should -Be 1
        Assert-TestRow -Rows $result.Rows -Item 'node iic-n01 Multipath I/O' -Action 'Failed'
    }

    It 'fails when the load balance policy is not RR' {
        $file = New-SanTestFile
        Set-HealthyRemoteState
        $global:AzlPostState['192.0.2.11'].LoadBalancePolicy = 'None'

        $result = Invoke-SanTest -File $file

        $result.ExitCode | Should -Be 1
        Assert-TestRow -Rows $result.Rows -Item 'node iic-n01 load balance policy' -Action 'Failed'
    }

    It 'warns when MSDSM supported hardware is empty without failing' {
        $file = New-SanTestFile
        Set-HealthyRemoteState
        $global:AzlPostState['192.0.2.11'].SupportedHw = @()

        $result = Invoke-SanTest -File $file

        $result.ExitCode | Should -Be 0
        Assert-TestRow -Rows $result.Rows -Item 'node iic-n01 MSDSM hardware' -Action 'Warning'
    }

    It 'fails when the iSCSI service is stopped' {
        $file = New-SanTestFile -SanType 'iscsi'
        Set-HealthyRemoteState -SanType 'iscsi'
        $global:AzlPostState['192.0.2.11'].IscsiService.Status = 'Stopped'

        $result = Invoke-SanTest -File $file

        $result.ExitCode | Should -Be 1
        Assert-TestRow -Rows $result.Rows -Item 'node iic-n01 iSCSI service' -Action 'Failed'
    }

    It 'fails when iSCSI auto-claim is false' {
        $file = New-SanTestFile -SanType 'iscsi'
        Set-HealthyRemoteState -SanType 'iscsi'
        $global:AzlPostState['192.0.2.11'].AutoClaimIscsi = $false

        $result = Invoke-SanTest -File $file

        $result.ExitCode | Should -Be 1
        Assert-TestRow -Rows $result.Rows -Item 'node iic-n01 iSCSI auto-claim' -Action 'Failed'
    }

    It 'fails when a LUN is missing on one node and the node LUN sets differ' {
        $file = New-SanTestFile
        Set-HealthyRemoteState
        $global:AzlPostState['192.0.2.12'].Disks = @($global:AzlPostState['192.0.2.12'].Disks | Select-Object -First 1)

        $result = Invoke-SanTest -File $file

        $result.ExitCode | Should -Be 1
        Assert-TestRow -Rows $result.Rows -Item 'node iic-n02 LUN Data02' -Action 'Failed'
        Assert-TestRow -Rows $result.Rows -Item 'same LUNs on every node' -Action 'Failed'
    }

    It 'fails when a LUN has the wrong bus type' {
        $file = New-SanTestFile
        Set-HealthyRemoteState
        $global:AzlPostState['192.0.2.11'].Disks[0].BusType = 'iSCSI'

        $result = Invoke-SanTest -File $file

        $result.ExitCode | Should -Be 1
        Assert-TestRow -Rows $result.Rows -Item 'node iic-n01 LUN Data01' -Action 'Failed'
    }

    It 'fails when a LUN health state is not Healthy' {
        $file = New-SanTestFile
        Set-HealthyRemoteState
        $global:AzlPostState['192.0.2.11'].Disks[0].Health = 'Unhealthy'

        $result = Invoke-SanTest -File $file

        $result.ExitCode | Should -Be 1
        Assert-TestRow -Rows $result.Rows -Item 'node iic-n01 LUN Data01' -Action 'Failed'
    }

    It 'warns when a LUN has one path and exits successfully' {
        $file = New-SanTestFile -LunCount 1
        Set-HealthyRemoteState
        $global:AzlPostState['192.0.2.11'].Disks[0].Paths = 1

        $result = Invoke-SanTest -File $file

        $result.ExitCode | Should -Be 0
        Assert-TestRow -Rows $result.Rows -Item 'node iic-n01 LUN Data01 paths' -Action 'Warning'
    }

    It 'does not produce a paths row when MPIO cannot be read and the path count is zero' {
        $file = New-SanTestFile -LunCount 1
        Set-HealthyRemoteState
        $global:AzlPostState['192.0.2.11'].MpioRead = $false
        $global:AzlPostState['192.0.2.11'].Disks[0].Paths = 0

        $result = Invoke-SanTest -File $file

        $result.ExitCode | Should -Be 0
        @(Get-TestRow -Rows $result.Rows -Item 'node iic-n01 LUN Data01 paths').Count | Should -Be 0
    }

    It 'continues checking the other node when one node call throws' {
        $file = New-SanTestFile
        Set-HealthyRemoteState
        $global:AzlPostFail['192.0.2.11'] = 'Fictional node connection failure'

        $result = Invoke-SanTest -File $file

        $result.ExitCode | Should -Be 1
        Assert-TestRow -Rows $result.Rows -Item 'node iic-n01' -Action 'Failed'
        Assert-TestRow -Rows $result.Rows -Item 'node iic-n02 Multipath I/O' -Action 'Verified'
    }

    It 'fails when a CSV is Offline' {
        $file = New-SanTestFile -LunCount 1
        Set-HealthyRemoteState
        $global:AzlPostCsv.Csvs[0].State = 'Offline'

        $result = Invoke-SanTest -File $file

        $result.ExitCode | Should -Be 1
        Assert-TestRow -Rows $result.Rows -Item 'CSV Data01' -Action 'Failed'
    }

    It 'fails when a LUN CSV is missing' {
        $file = New-SanTestFile -LunCount 1
        Set-HealthyRemoteState
        $global:AzlPostCsv.Csvs = @()

        $result = Invoke-SanTest -File $file

        $result.ExitCode | Should -Be 1
        Assert-TestRow -Rows $result.Rows -Item 'CSV Data01' -Action 'Failed'
    }

    It 'fails with a cluster shared volumes row when ReadCsv throws' {
        $file = New-SanTestFile
        Set-HealthyRemoteState
        $global:AzlPostCsvFail = 'Fictional CSV query failure'

        $result = Invoke-SanTest -File $file

        $result.ExitCode | Should -Be 1
        Assert-TestRow -Rows $result.Rows -Item 'cluster shared volumes' -Action 'Failed'
    }

    It 'writes evidence JSON with the required schema, mode, SAN type, nodes, and rows' {
        $file = New-SanTestFile -SanType 'fibre_channel'
        Set-HealthyRemoteState
        $evidencePath = Join-Path $TestDrive 'evidence'

        $result = Invoke-SanTest -File $file -Extra @{ EvidencePath = $evidencePath }

        $result.ExitCode | Should -Be 0
        $evidenceFiles = @(Get-ChildItem -LiteralPath $evidencePath -Filter 'san-post-*.json' -File)
        $evidenceFiles.Count | Should -Be 1

        $evidence = Get-Content -LiteralPath $evidenceFiles[0].FullName -Raw | ConvertFrom-Json
        $evidence.schema | Should -Be 1
        $evidence.mode | Should -Be 'read-only'
        $evidence.sanType | Should -Be 'fibre_channel'
        @($evidence.nodes).Count | Should -BeGreaterThan 0
        @($evidence.rows).Count | Should -BeGreaterThan 0
    }

    It 'writes status lines to the requested log path' {
        $file = New-SanTestFile
        Set-HealthyRemoteState
        $logPath = Join-Path $TestDrive 'san-post-deployment.log'

        $result = Invoke-SanTest -File $file -Extra @{ LogPath = $logPath }

        $result.ExitCode | Should -Be 0
        Test-Path -LiteralPath $logPath -PathType Leaf | Should -BeTrue
        (Get-Item -LiteralPath $logPath).Length | Should -BeGreaterThan 0
    }

    It 'passes the expected bus type as the argument of every ReadNode call' {
        $file = New-SanTestFile -SanType 'fibre_channel'
        Set-HealthyRemoteState -SanType 'fibre_channel'

        $result = Invoke-SanTest -File $file

        $result.ExitCode | Should -Be 0
        $nodeCalls = @($global:AzlPostCalls | Where-Object Step -eq 'ReadNode')
        $nodeCalls.Count | Should -Be 2
        foreach ($call in $nodeCalls) {
            $call.Arguments[0] | Should -Be 'Fibre Channel'
        }

        $global:AzlPostCalls = @()
        $iscsiFile = New-SanTestFile -SanType 'iscsi'
        Set-HealthyRemoteState -SanType 'iscsi'
        $iscsiResult = Invoke-SanTest -File $iscsiFile

        $iscsiResult.ExitCode | Should -Be 0
        $iscsiCalls = @($global:AzlPostCalls | Where-Object Step -eq 'ReadNode')
        $iscsiCalls.Count | Should -Be 2
        foreach ($call in $iscsiCalls) {
            $call.Arguments[0] | Should -Be 'iSCSI'
        }
    }

    It 'contains no feature installation, restart, or MSDSM modification commands' {
        # The help block names Set-MSDSM and Enable-MSDSM only to quote the Learn steps; check the code, not the help.
        $scriptText = [regex]::Replace((Get-Content -LiteralPath $script:Script -Raw), '(?s)<#.*?#>', '')
        $scriptText | Should -Not -Match 'Install-WindowsFeature|Enable-WindowsOptionalFeature|Restart-Computer|Add-WindowsFeature|Set-MSDSM|Enable-MSDSM'
    }
}
