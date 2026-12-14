#Requires -Version 7.0
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }, powershell-yaml
# Test-SanVisibility.ps1 (phase 03, task 14): the read only SAN visibility window check. Invoke-Command is mocked; no machine, SAN or Azure is used.
# Run: Import-Module Pester -RequiredVersion 5.9.1; Invoke-Pester ./tests/node-configuration/SanVisibility.Tests.ps1
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'A Pester mock body runs in the scope of the script under test; a global is how the test hands it the machine state and collects the calls.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Pester scopes.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test helpers build in-memory fakes.')]
param()

$script:DupUid = [guid]::NewGuid().ToString('N').ToUpperInvariant()

BeforeAll {
    function New-UniqueId {
        [guid]::NewGuid().ToString('N').ToUpperInvariant()
    }

    function New-NodeState {
        param(
            [string]$Computer,
            [bool]$MpioRead = $true,
            [array]$Disks = @()
        )
        @{ Computer = $Computer; MpioRead = $MpioRead; Disks = $Disks }
    }

    function New-DiskState {
        param(
            [string]$UniqueId,
            [string]$Serial = 'SN1',
            [string]$BusType = 'Fibre Channel',
            [uint64]$Size = 107374182400,
            [int]$Lun = -1,
            [int]$Paths = 2
        )
        @{ UniqueId = $UniqueId; Serial = $Serial; BusType = $BusType; Size = $Size; Lun = $Lun; Paths = $Paths }
    }

    function Get-CallBusName {
        param([pscustomobject]$Call)
        $arg = $Call.Arguments[0]
        if ($arg -is [array]) { return $arg[0] }
        return $arg
    }

    function New-InfraFile {
        param(
            [string]$StorageArchitecture = 'san',
            [string]$SanType = 'fibre_channel',
            [array]$Luns = @(),
            [array]$Nodes = @(
                [ordered]@{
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
                }
                [ordered]@{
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
                }
            ),
            [string]$ClusterName = 'iic-clus01',
            [switch]$NoSanType
        )
        $san = [ordered]@{ luns = $Luns }
        if (-not $NoSanType) { $san['type'] = $SanType }
        $infra = [ordered]@{
            scenario = [ordered]@{ storage_architecture = $StorageArchitecture }
            cluster = [ordered]@{ name = $ClusterName }
            nodes = $Nodes
            storage = [ordered]@{ san = $san }
        }
        $name = 'infra-{0}.yml' -f ([guid]::NewGuid().ToString('N').ToUpperInvariant())
        $path = Join-Path $TestDrive $name
        $infra | ConvertTo-Yaml | Set-Content -Path $path -Encoding ASCII
        $path
    }

    function Invoke-Vis {
        param(
            [string]$File,
            [hashtable]$Extra = @{}
        )
        $global:LASTEXITCODE = $null
        $fake = [pscredential]::new('iic-user', (ConvertTo-SecureString -String ([guid]::NewGuid().ToString()) -AsPlainText -Force))
        $all = & $script:Script -InfrastructureFile $File -Credential $fake @Extra 6>&1 3>&1 2>&1
        $code = $LASTEXITCODE
        [pscustomobject]@{
            ExitCode = $code
            Rows = @($all | Where-Object { $_.PSObject.Properties['Item'] -and $_.PSObject.Properties['Action'] })
            Text = (@($all | Where-Object { $_ -is [Management.Automation.InformationRecord] -or $_ -is [Management.Automation.WarningRecord] -or $_ -is [Management.Automation.ErrorRecord] } | ForEach-Object { "$_" }) -join "`n")
        }
    }
}

Describe 'Test-SanVisibility.ps1' {
    BeforeAll {
        $script:ScriptPath = Join-Path $PSScriptRoot '..\..\scripts\deploy\04-cluster-deployment\phase-03-os-configuration\task-14-present-san-luns\powershell\Test-SanVisibility.ps1' |
            Resolve-Path |
            Select-Object -ExpandProperty Path
        $script:Script = $script:ScriptPath
    }

    BeforeEach {
        $global:AzlVisCalls = [System.Collections.Generic.List[object]]::new()
        $global:AzlVisFail = @{}
        $global:AzlVisState = @{}
        Mock Invoke-Command {
            if ($ScriptBlock.ToString().Trim() -eq '$true') { return $true }
            $step = [string]$ArgumentList[0]
            $global:AzlVisCalls.Add([pscustomobject]@{
                Step = $step
                Computer = [string]$ComputerName
                Arguments = @($ArgumentList | Select-Object -Skip 1)
            })
            if ($global:AzlVisFail.ContainsKey([string]$ComputerName)) {
                throw $global:AzlVisFail[[string]$ComputerName]
            }
            $global:AzlVisState[[string]$ComputerName]
        }
    }

    AfterAll {
        Remove-Variable -Name AzlVisCalls, AzlVisState, AzlVisFail -Scope Global -ErrorAction SilentlyContinue
    }

    Context 'Visible mode on Fibre Channel SAN' {
        It 'reports all LUNs visible with multiple paths and a consistent cluster' {
            $uidA = New-UniqueId
            $uidB = New-UniqueId
            $luns = @(
                @{ name = 'LUN-A'; unique_id = $uidA }
                @{ name = 'LUN-B'; unique_id = $uidB }
            )
            $global:AzlVisState = @{
                '192.0.2.11' = New-NodeState -Computer '192.0.2.11' -MpioRead $true -Disks @(
                    New-DiskState -UniqueId $uidA -BusType 'Fibre Channel' -Paths 2
                    New-DiskState -UniqueId $uidB -BusType 'Fibre Channel' -Paths 2
                )
                '192.0.2.12' = New-NodeState -Computer '192.0.2.12' -MpioRead $true -Disks @(
                    New-DiskState -UniqueId $uidA -BusType 'Fibre Channel' -Paths 2
                    New-DiskState -UniqueId $uidB -BusType 'Fibre Channel' -Paths 2
                )
            }
            $file = New-InfraFile -Luns $luns
            $r = Invoke-Vis -File $file
            $r.ExitCode | Should -Be 0 -Because $r.Text

            $visible = $r.Rows | Where-Object { $_.Action -eq 'Visible' }
            $visible | Should -HaveCount 4
            $r.Rows | Where-Object { $_.Item -eq 'same LUNs on every node' -and $_.Action -eq 'Consistent' } | Should -Not -BeNullOrEmpty

            $global:AzlVisCalls | Should -HaveCount 2
            $global:AzlVisCalls[0].Step | Should -Be 'ReadSanDisks'
            $global:AzlVisCalls[1].Step | Should -Be 'ReadSanDisks'
            $global:AzlVisCalls | ForEach-Object { Get-CallBusName -Call $_ | Should -Be 'Fibre Channel' }
        }
    }

    Context 'iSCSI design' {
        It 'queries the iSCSI bus on each node' {
            $uid = New-UniqueId
            $luns = @(@{ name = 'LUN-i'; unique_id = $uid })
            $global:AzlVisState = @{
                '192.0.2.11' = New-NodeState -Computer '192.0.2.11' -MpioRead $true -Disks @(
                    New-DiskState -UniqueId $uid -BusType 'iSCSI' -Paths 2
                )
                '192.0.2.12' = New-NodeState -Computer '192.0.2.12' -MpioRead $true -Disks @(
                    New-DiskState -UniqueId $uid -BusType 'iSCSI' -Paths 2
                )
            }
            $file = New-InfraFile -SanType 'iscsi' -Luns $luns
            $r = Invoke-Vis -File $file
            $r.ExitCode | Should -Be 0 -Because $r.Text
            $global:AzlVisCalls | Should -HaveCount 2
            $global:AzlVisCalls | ForEach-Object { $_.Step | Should -Be 'ReadSanDisks' }
            $global:AzlVisCalls | ForEach-Object { Get-CallBusName -Call $_ | Should -Be 'iSCSI' }
        }
    }

    Context 'Missing LUN' {
        It 'fails when one node is missing a LUN' {
            $uidA = New-UniqueId
            $uidB = New-UniqueId
            $luns = @(
                @{ name = 'LUN-A'; unique_id = $uidA }
                @{ name = 'LUN-B'; unique_id = $uidB }
            )
            $global:AzlVisState = @{
                '192.0.2.11' = New-NodeState -Computer '192.0.2.11' -MpioRead $true -Disks @(
                    New-DiskState -UniqueId $uidA -BusType 'Fibre Channel' -Paths 2
                    New-DiskState -UniqueId $uidB -BusType 'Fibre Channel' -Paths 2
                )
                '192.0.2.12' = New-NodeState -Computer '192.0.2.12' -MpioRead $true -Disks @(
                    New-DiskState -UniqueId $uidA -BusType 'Fibre Channel' -Paths 2
                )
            }
            $file = New-InfraFile -Luns $luns
            $r = Invoke-Vis -File $file
            $r.ExitCode | Should -Be 1 -Because $r.Text
            $r.Rows | Where-Object { $_.Item -eq 'node iic-n02 LUN LUN-B' -and $_.Action -eq 'Missing' } | Should -Not -BeNullOrEmpty
            $r.Rows | Where-Object { $_.Item -eq 'same LUNs on every node' -and $_.Action -eq 'Failed' } | Should -Not -BeNullOrEmpty
        }
    }

    Context 'Case insensitive UniqueId matching' {
        It 'matches UniqueIds regardless of case' {
            $uid = New-UniqueId
            $luns = @(@{ name = 'LUN-C'; unique_id = $uid })
            $global:AzlVisState = @{
                '192.0.2.11' = New-NodeState -Computer '192.0.2.11' -MpioRead $true -Disks @(
                    New-DiskState -UniqueId $uid.ToLowerInvariant() -BusType 'Fibre Channel' -Paths 2
                )
                '192.0.2.12' = New-NodeState -Computer '192.0.2.12' -MpioRead $true -Disks @(
                    New-DiskState -UniqueId $uid.ToLowerInvariant() -BusType 'Fibre Channel' -Paths 2
                )
            }
            $file = New-InfraFile -Luns $luns
            $r = Invoke-Vis -File $file
            $r.ExitCode | Should -Be 0 -Because $r.Text
            $r.Rows | Where-Object { $_.Action -eq 'Visible' } | Should -HaveCount 2
        }
    }

    Context 'Wrong bus detection' {
        It 'fails when a configured LUN appears on a different bus' {
            $uid = New-UniqueId
            $luns = @(@{ name = 'LUN-W'; unique_id = $uid })
            $global:AzlVisState = @{
                '192.0.2.11' = New-NodeState -Computer '192.0.2.11' -MpioRead $true -Disks @(
                    New-DiskState -UniqueId $uid -BusType 'SAS' -Paths 2
                )
                '192.0.2.12' = New-NodeState -Computer '192.0.2.12' -MpioRead $true -Disks @(
                    New-DiskState -UniqueId $uid -BusType 'SAS' -Paths 2
                )
            }
            $file = New-InfraFile -Luns $luns
            $r = Invoke-Vis -File $file
            $r.ExitCode | Should -Be 1 -Because $r.Text
            $r.Rows | Where-Object { $_.Item -like '* LUN LUN-W' -and $_.Action -eq 'Failed' } | Should -HaveCount 2
        }
    }

    Context 'lun_id validation' {
        It 'fails on lun_id mismatch, passes on match, and ignores lun_id when disk reports -1' {
            $uidM = New-UniqueId
            $uidC = New-UniqueId
            $uidN = New-UniqueId
            $luns = @(
                @{ name = 'mismatch'; unique_id = $uidM; lun_id = 3 }
                @{ name = 'match'; unique_id = $uidC; lun_id = 2 }
                @{ name = 'nolid'; unique_id = $uidN }
            )
            $global:AzlVisState = @{
                '192.0.2.11' = New-NodeState -Computer '192.0.2.11' -MpioRead $true -Disks @(
                    New-DiskState -UniqueId $uidM -BusType 'Fibre Channel' -Lun 5 -Paths 2
                    New-DiskState -UniqueId $uidC -BusType 'Fibre Channel' -Lun 2 -Paths 2
                    New-DiskState -UniqueId $uidN -BusType 'Fibre Channel' -Lun -1 -Paths 2
                )
                '192.0.2.12' = New-NodeState -Computer '192.0.2.12' -MpioRead $true -Disks @(
                    New-DiskState -UniqueId $uidM -BusType 'Fibre Channel' -Lun 5 -Paths 2
                    New-DiskState -UniqueId $uidC -BusType 'Fibre Channel' -Lun 2 -Paths 2
                    New-DiskState -UniqueId $uidN -BusType 'Fibre Channel' -Lun -1 -Paths 2
                )
            }
            $file = New-InfraFile -Luns $luns
            $r = Invoke-Vis -File $file
            $r.ExitCode | Should -Be 1 -Because $r.Text
            $r.Rows | Where-Object { $_.Item -like '* LUN mismatch' -and $_.Action -eq 'Failed' } | Should -HaveCount 2
            $r.Rows | Where-Object { $_.Item -like '* LUN match' -and $_.Action -eq 'Visible' } | Should -HaveCount 2
            $r.Rows | Where-Object { $_.Item -like '* LUN nolid' -and $_.Action -eq 'Visible' } | Should -HaveCount 2
        }
    }

    Context 'MPIO warnings' {
        It 'warns when a visible LUN has fewer than two paths' {
            $uid = New-UniqueId
            $luns = @(@{ name = 'LUN-P'; unique_id = $uid })
            $global:AzlVisState = @{
                '192.0.2.11' = New-NodeState -Computer '192.0.2.11' -MpioRead $true -Disks @(
                    New-DiskState -UniqueId $uid -BusType 'Fibre Channel' -Paths 1
                )
                '192.0.2.12' = New-NodeState -Computer '192.0.2.12' -MpioRead $true -Disks @(
                    New-DiskState -UniqueId $uid -BusType 'Fibre Channel' -Paths 1
                )
            }
            $file = New-InfraFile -Luns $luns
            $r = Invoke-Vis -File $file
            $r.ExitCode | Should -Be 0 -Because $r.Text
            $r.Rows | Where-Object { $_.Item -like '* LUN LUN-P' -and $_.Action -eq 'Warning' } | Should -HaveCount 2
        }

        It 'warns when MPIO cannot be read on a node' {
            $uid = New-UniqueId
            $luns = @(@{ name = 'LUN-M'; unique_id = $uid })
            $global:AzlVisState = @{
                '192.0.2.11' = New-NodeState -Computer '192.0.2.11' -MpioRead $false -Disks @(
                    New-DiskState -UniqueId $uid -BusType 'Fibre Channel' -Paths 2
                )
                '192.0.2.12' = New-NodeState -Computer '192.0.2.12' -MpioRead $false -Disks @(
                    New-DiskState -UniqueId $uid -BusType 'Fibre Channel' -Paths 2
                )
            }
            $file = New-InfraFile -Luns $luns
            $r = Invoke-Vis -File $file
            $r.ExitCode | Should -Be 0 -Because $r.Text
            $r.Rows | Where-Object { $_.Item -eq 'node iic-n01' -and $_.Action -eq 'Warning' } | Should -Not -BeNullOrEmpty
            $r.Rows | Where-Object { $_.Item -eq 'node iic-n02' -and $_.Action -eq 'Warning' } | Should -Not -BeNullOrEmpty
        }
    }

    Context 'Node connectivity failure' {
        It 'still reads the healthy node and reports failure for the unreachable node' {
            $uid = New-UniqueId
            $luns = @(@{ name = 'LUN-F'; unique_id = $uid })
            $global:AzlVisState = @{
                '192.0.2.11' = New-NodeState -Computer '192.0.2.11' -MpioRead $true -Disks @(
                    New-DiskState -UniqueId $uid -BusType 'Fibre Channel' -Paths 2
                )
                '192.0.2.12' = New-NodeState -Computer '192.0.2.12' -MpioRead $true -Disks @(
                    New-DiskState -UniqueId $uid -BusType 'Fibre Channel' -Paths 2
                )
            }
            $global:AzlVisFail['192.0.2.11'] = 'cannot connect'
            $file = New-InfraFile -Luns $luns
            $r = Invoke-Vis -File $file
            $r.ExitCode | Should -Be 1 -Because $r.Text
            $r.Rows | Where-Object { $_.Item -eq 'node iic-n01' -and $_.Action -eq 'Failed' } | Should -Not -BeNullOrEmpty
            $r.Rows | Where-Object { $_.Action -eq 'Visible' } | Should -HaveCount 1
        }
    }

    Context 'Hidden mode' {
        It 'passes when no configured bus disks are seen on either node' {
            $global:AzlVisState = @{
                '192.0.2.11' = New-NodeState -Computer '192.0.2.11' -MpioRead $true -Disks @(
                    New-DiskState -UniqueId (New-UniqueId) -BusType 'SAS' -Paths 2
                )
                '192.0.2.12' = New-NodeState -Computer '192.0.2.12' -MpioRead $true -Disks @(
                    New-DiskState -UniqueId (New-UniqueId) -BusType 'SAS' -Paths 2
                )
            }
            $file = New-InfraFile -Luns @()
            $r = Invoke-Vis -File $file -Extra @{ Expect = 'Hidden' }
            $r.ExitCode | Should -Be 0 -Because $r.Text
            $r.Rows | Where-Object { $_.Action -eq 'Hidden' } | Should -HaveCount 2
        }

        It 'fails when a configured bus disk is still visible' {
            $uid = New-UniqueId
            $global:AzlVisState = @{
                '192.0.2.11' = New-NodeState -Computer '192.0.2.11' -MpioRead $true -Disks @(
                    New-DiskState -UniqueId $uid -BusType 'Fibre Channel' -Paths 2
                )
                '192.0.2.12' = New-NodeState -Computer '192.0.2.12' -MpioRead $true -Disks @(
                    New-DiskState -UniqueId $uid -BusType 'Fibre Channel' -Paths 2
                )
            }
            $file = New-InfraFile -Luns @(@{ name = 'LUN-H'; unique_id = $uid })
            $r = Invoke-Vis -File $file -Extra @{ Expect = 'Hidden' }
            $r.ExitCode | Should -Be 1 -Because $r.Text
            $r.Rows | Where-Object { $_.Action -eq 'StillVisible' } | Should -HaveCount 2
        }
    }

    Context 'Storage architecture handling' {
        It 'exits cleanly with no remote calls for s2d designs' {
            $file = New-InfraFile -StorageArchitecture 's2d' -Luns @()
            $r = Invoke-Vis -File $file
            $r.ExitCode | Should -Be 0 -Because $r.Text
            $global:AzlVisCalls | Should -HaveCount 0
        }

        It 'runs the visibility check for hybrid designs' {
            $uid = New-UniqueId
            $luns = @(@{ name = 'LUN-Y'; unique_id = $uid })
            $global:AzlVisState = @{
                '192.0.2.11' = New-NodeState -Computer '192.0.2.11' -MpioRead $true -Disks @(
                    New-DiskState -UniqueId $uid -BusType 'Fibre Channel' -Paths 2
                )
                '192.0.2.12' = New-NodeState -Computer '192.0.2.12' -MpioRead $true -Disks @(
                    New-DiskState -UniqueId $uid -BusType 'Fibre Channel' -Paths 2
                )
            }
            $file = New-InfraFile -StorageArchitecture 'hybrid' -Luns $luns
            $r = Invoke-Vis -File $file
            $r.ExitCode | Should -Be 0 -Because $r.Text
            $global:AzlVisCalls | Should -HaveCount 2
            $r.Rows | Where-Object { $_.Action -eq 'Visible' } | Should -HaveCount 2
        }
    }

    Context 'Input validation' {
        It 'returns exit code 2 for <description>' -ForEach @(
            @{ Description = 'missing SAN type'; NoSanType = $true; Luns = @(@{ name = 'LUN1'; unique_id = ([guid]::NewGuid().ToString('N').ToUpperInvariant()) }) }
            @{ Description = 'invalid SAN type'; SanType = 'sas'; Luns = @(@{ name = 'LUN1'; unique_id = ([guid]::NewGuid().ToString('N').ToUpperInvariant()) }) }
            @{ Description = 'empty nodes list'; Nodes = @() }
            @{ Description = 'Visible mode with no LUNs'; Luns = @() }
            @{ Description = 'LUN without unique_id'; Luns = @(@{ name = 'LUN1' }) }
            @{ Description = 'duplicate unique_id'; Luns = @(
                    @{ name = 'LUN1'; unique_id = $script:DupUid }
                    @{ name = 'LUN2'; unique_id = $script:DupUid }
                )
            }
            @{ Description = 'lun_id that is not a number'; Luns = @(@{ name = 'LUN1'; unique_id = ([guid]::NewGuid().ToString('N').ToUpperInvariant()); lun_id = 'abc' }) }
        ) {
            $splat = @{ Luns = $_.Luns }
            if ($_.ContainsKey('NoSanType')) { $splat['NoSanType'] = $true }
            if ($_.ContainsKey('SanType')) { $splat['SanType'] = $_.SanType }
            if ($_.ContainsKey('Nodes')) { $splat['Nodes'] = $_.Nodes }
            $file = New-InfraFile @splat
            $r = Invoke-Vis -File $file
            $r.ExitCode | Should -Be 2 -Because $r.Text
            $global:AzlVisCalls | Should -HaveCount 0
        }
    }

    Context 'Evidence and read-only safety' {
        It 'writes a sanitized evidence file for a passing check' {
            $uid = New-UniqueId
            $luns = @(@{ name = 'LUN-E'; unique_id = $uid })
            $global:AzlVisState = @{
                '192.0.2.11' = New-NodeState -Computer '192.0.2.11' -MpioRead $true -Disks @(
                    New-DiskState -UniqueId $uid -BusType 'Fibre Channel' -Paths 2
                )
                '192.0.2.12' = New-NodeState -Computer '192.0.2.12' -MpioRead $true -Disks @(
                    New-DiskState -UniqueId $uid -BusType 'Fibre Channel' -Paths 2
                )
            }
            $evPath = Join-Path $TestDrive ('evidence-pass-{0}' -f (New-UniqueId))
            $file = New-InfraFile -Luns $luns
            $r = Invoke-Vis -File $file -Extra @{ EvidencePath = $evPath }
            $r.ExitCode | Should -Be 0 -Because $r.Text

            $jsonFile = Get-ChildItem -Path $evPath -Filter 'san-visibility-*.json'
            $jsonFile | Should -HaveCount 1
            $content = Get-Content -Path $jsonFile.FullName -Raw
            $content | Should -Not -Match '(?i)Credential'
            $content | Should -Not -Match '(?i)password'
            $content | Should -Not -Match '192\.0\.2'

            $ev = $content | ConvertFrom-Json
            $ev.schema | Should -Be 1
            $ev.mode | Should -Be 'plan-only'
            $ev.expect | Should -Be 'Visible'
            $ev.sanType | Should -BeIn @('fibre_channel', 'Fibre Channel')
            $ev.nodes | Should -HaveCount 2
            $ev.rows | Should -Not -BeNullOrEmpty
        }

        It 'writes an evidence file even when the check fails' {
            $uid = New-UniqueId
            $luns = @(@{ name = 'LUN-MISS'; unique_id = $uid })
            $global:AzlVisState = @{
                '192.0.2.11' = New-NodeState -Computer '192.0.2.11' -MpioRead $true -Disks @(
                    New-DiskState -UniqueId $uid -BusType 'Fibre Channel' -Paths 2
                )
                '192.0.2.12' = New-NodeState -Computer '192.0.2.12' -MpioRead $true -Disks @()
            }
            $evPath = Join-Path $TestDrive ('evidence-fail-{0}' -f (New-UniqueId))
            $file = New-InfraFile -Luns $luns
            $r = Invoke-Vis -File $file -Extra @{ EvidencePath = $evPath }
            $r.ExitCode | Should -Be 1 -Because $r.Text

            $jsonFile = Get-ChildItem -Path $evPath -Filter 'san-visibility-*.json'
            $jsonFile | Should -HaveCount 1
            $ev = Get-Content -Path $jsonFile.FullName -Raw | ConvertFrom-Json
            $ev.rows | Where-Object { $_.Action -eq 'Missing' -or $_.Action -eq 'Failed' } | Should -Not -BeNullOrEmpty
        }

        It 'does not write evidence when EvidencePath is not supplied' {
            $uid = New-UniqueId
            $luns = @(@{ name = 'LUN-NE'; unique_id = $uid })
            $global:AzlVisState = @{
                '192.0.2.11' = New-NodeState -Computer '192.0.2.11' -MpioRead $true -Disks @(
                    New-DiskState -UniqueId $uid -BusType 'Fibre Channel' -Paths 2
                )
                '192.0.2.12' = New-NodeState -Computer '192.0.2.12' -MpioRead $true -Disks @(
                    New-DiskState -UniqueId $uid -BusType 'Fibre Channel' -Paths 2
                )
            }
            $file = New-InfraFile -Luns $luns
            $r = Invoke-Vis -File $file
            $r.ExitCode | Should -Be 0 -Because $r.Text
            Get-ChildItem -Path $TestDrive -Filter 'san-visibility-*.json' | Should -HaveCount 0
        }

        It 'only issues the read-only ReadSanDisks step' {
            $uid = New-UniqueId
            $luns = @(@{ name = 'LUN-R'; unique_id = $uid })
            $global:AzlVisState = @{
                '192.0.2.11' = New-NodeState -Computer '192.0.2.11' -MpioRead $true -Disks @(
                    New-DiskState -UniqueId $uid -BusType 'Fibre Channel' -Paths 2
                )
                '192.0.2.12' = New-NodeState -Computer '192.0.2.12' -MpioRead $true -Disks @(
                    New-DiskState -UniqueId $uid -BusType 'Fibre Channel' -Paths 2
                )
            }
            $file = New-InfraFile -Luns $luns
            Invoke-Vis -File $file | Out-Null
            $global:AzlVisCalls | Should -Not -BeNullOrEmpty
            $global:AzlVisCalls.Step | Sort-Object -Unique | Should -Be @('ReadSanDisks')
        }
    }

    Context 'Script static analysis' {
        It 'does not contain interactive or host output commands and InfrastructureFile is mandatory' {
            $tokens = $null
            $parseError = $null
            $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:ScriptPath, [ref]$tokens, [ref]$parseError)
            $parseError | Should -BeNullOrEmpty

            $commands = $ast.FindAll({ $args[0] -is [System.Management.Automation.Language.CommandAst] }, $true) |
                ForEach-Object { $_.CommandElements[0].Value }
            $commands | Should -Not -Contain 'Read-Host'
            $commands | Should -Not -Contain 'Get-Credential'
            $commands | Should -Not -Contain 'Write-Host'

            $paramBlock = $ast.Find({ $args[0] -is [System.Management.Automation.Language.ParamBlockAst] }, $true)
            $param = $paramBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -eq 'InfrastructureFile' }
            $param | Should -Not -BeNullOrEmpty
            $mandatory = $param.Attributes |
                ForEach-Object { $_.NamedArguments } |
                Where-Object { $_.ArgumentName -eq 'Mandatory' }
            $mandatory | Should -Not -BeNullOrEmpty
        }
    }
}
