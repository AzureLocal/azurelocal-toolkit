#Requires -Version 7.0
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }, powershell-yaml
# Phase 06 (post-deployment), task 12: Set-AzureLocalGpuPreparation.ps1 prepares the GPUs of every machine for DDA or GPU-P and checks that the machines are alike.
# Invoke-Command is mocked: no cluster, no machine, no GPU, no credential and no Azure. The script was never run on a real GPU machine.
# Run: Import-Module Pester -RequiredVersion 5.9.1; Invoke-Pester ./tests/post-deployment/GpuPreparation.Tests.ps1
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'A Pester mock body runs in the scope of the script under test; a global is how the test hands it the machine state and collects the calls.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Pester scopes.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test helpers build in-memory fakes.')]
param()

BeforeAll {
    $repo = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..'))
    $script:Script = [IO.Path]::Combine($repo, 'scripts', 'deploy', '04-cluster-deployment', 'phase-06-post-deployment', 'task-12-prepare-gpus', 'powershell', 'Set-AzureLocalGpuPreparation.ps1')
    $script:Text = Get-Content -LiteralPath $script:Script -Raw
    Import-Module powershell-yaml

    $script:A2 = 'PCI\VEN_10DE&DEV_25B6&SUBSYS_157E10DE&REV_A1\4&23AD3A43&0&0010'
    $script:A2b = 'PCI\VEN_10DE&DEV_25B6&SUBSYS_157E10DE&REV_A1\4&17F8422A&0&0010'
    $script:L4 = 'PCI\VEN_10DE&DEV_27B8&SUBSYS_16CA10DE&REV_A1\4&11111111&0&0010'

    function New-InfraFile {
        param([object]$Enabled = $true, [string]$Mode = 'DDA', [object]$Count = 2, [int]$Nodes = 2, [switch]$NoGpu)
        $doc = [ordered]@{
            cluster = [ordered]@{ name = 'azl-clus-01' }
            nodes   = @(1..$Nodes | ForEach-Object { [ordered]@{ name = "azl-n0$_"; management = [ordered]@{ ip_address = "192.0.2.1$_" } } })
        }
        if (-not $NoGpu) {
            $gpu = [ordered]@{ enabled = $Enabled }
            if ($Mode) { $gpu.mode = $Mode }
            if ($null -ne $Count) { $gpu.count_per_node = $Count }
            $doc.hardware = [ordered]@{ gpu = $gpu }
        }
        $file = Join-Path $TestDrive "infra-$([guid]::NewGuid().ToString('N').Substring(0, 6)).yml"
        Set-Content -LiteralPath $file -Value (ConvertTo-Yaml $doc)
        $file
    }
    function New-Machine([string[]]$Unprepared = @($script:A2, $script:A2b), [string[]]$Assignable = @(), [object[]]$Partitionable = @()) {
        @{
            Unprepared = @($Unprepared | ForEach-Object { @{ FriendlyName = '3D Video Controller'; InstanceId = $_ } })
            Assignable = @($Assignable | ForEach-Object { @{ InstanceId = $_; LocationPath = 'PCIROOT(0)#PCI(0100)' } })
            Partitionable = @($Partitionable)
        }
    }
    function Reset-MachineState {
        $global:AzlGpuCalls = [System.Collections.Generic.List[object]]::new()
        $global:AzlGpuMachines = @{ 'azl-n01' = (New-Machine); 'azl-n02' = (New-Machine) }
        $global:AzlGpuPnputilExit = 0
        $global:AzlGpuInfFound = $true
        $global:AzlGpuBound = @{ Status = 'OK'; ProblemCode = 0; Service = 'pcip'; OriginalFileName = 'C:\pkg\nvidia_azure_stack_A2_base.inf'; DriverVersion = '1.2.3.4' }
        $global:AzlGpuSmiExit = 0
        $global:AzlGpuUnreachable = @()
    }
    function Invoke-Gpu([string]$File, [hashtable]$Extra = @{}, [switch]$DryRun) {
        $global:LASTEXITCODE = $null
        $all = if ($DryRun) { & $script:Script -InfrastructureFile $File @Extra -WhatIf 6>&1 3>&1 2>&1 } else { & $script:Script -InfrastructureFile $File @Extra 6>&1 3>&1 2>&1 }
        [pscustomobject]@{
            ExitCode = $LASTEXITCODE
            Rows     = @($all | Where-Object { $_.PSObject.Properties['Check'] -and $_.PSObject.Properties['Result'] })
            Text     = (@($all | Where-Object { $_ -is [Management.Automation.InformationRecord] -or $_ -is [Management.Automation.WarningRecord] -or $_ -is [Management.Automation.ErrorRecord] } | ForEach-Object { "$_" }) -join "`n")
        }
    }
    function Get-Row($Run, [string]$Pattern, [string]$Machine = '') { @($Run.Rows | Where-Object { $_.Check -match $Pattern -and (-not $Machine -or $_.Node -eq $Machine) }) }
    function Get-Call([string]$Step) { @($global:AzlGpuCalls | Where-Object Step -EQ $Step) }
}

Describe 'Set-AzureLocalGpuPreparation.ps1' {
    AfterAll { Remove-Variable -Name AzlGpuCalls, AzlGpuMachines, AzlGpuPnputilExit, AzlGpuInfFound, AzlGpuBound, AzlGpuSmiExit, AzlGpuUnreachable -Scope Global -ErrorAction SilentlyContinue }

    BeforeEach {
        Reset-MachineState
        Mock Invoke-Command {
            $step = if ($ArgumentList) { [string]$ArgumentList[0] } else { '' }
            $computer = [string]$ComputerName
            $global:AzlGpuCalls.Add([pscustomobject]@{ Step = $step; Computer = $computer; Arguments = @($ArgumentList | Select-Object -Skip 1) })
            if ($computer -in @($global:AzlGpuUnreachable)) { throw "simulated: $computer does not answer" }
            $machine = $global:AzlGpuMachines[$computer]
            switch ($step) {
                '' { return $true }
                'Inventory' { return @{ Computer = $computer; Unprepared = @($machine.Unprepared); Assignable = @($machine.Assignable); Partitionable = @($machine.Partitionable) } }
                'Dismount' {
                    $id = [string]$ArgumentList[1]
                    $machine.Unprepared = @($machine.Unprepared | Where-Object { $_.InstanceId -ne $id })
                    $machine.Assignable = @($machine.Assignable) + @(@{ InstanceId = ($id -replace '^PCI\\', 'PCIP\'); LocationPath = 'x' })
                    return @{ InstanceId = $id; Done = $true }
                }
                'Pnputil' { return @{ Found = [bool]$global:AzlGpuInfFound; ExitCode = [int]$global:AzlGpuPnputilExit; Output = 'pnputil output' } }
                'BoundDriver' {
                    return @($machine.Assignable | ForEach-Object { @{ InstanceId = $_.InstanceId; Status = $global:AzlGpuBound.Status; FriendlyName = 'NVIDIA A2'; ProblemCode = $global:AzlGpuBound.ProblemCode; Service = $global:AzlGpuBound.Service; DriverInfPath = 'oem12.inf'; DriverVersion = $global:AzlGpuBound.DriverVersion; OriginalFileName = $global:AzlGpuBound.OriginalFileName } })
                }
                'HostDriver' { return @{ Display = @(@{ FriendlyName = 'NVIDIA A2'; InstanceId = 'x'; Status = 'OK' }); NvidiaSmi = $(if ($null -ne $global:AzlGpuSmiExit) { @{ ExitCode = [int]$global:AzlGpuSmiExit; Output = 'smi' } } else { $null }) } }
                'SetPartition' {
                    $name = [string]$ArgumentList[1]
                    $count = [int]$ArgumentList[2]
                    foreach ($p in @($machine.Partitionable)) { if ($p.Name -eq $name) { $p.PartitionCount = $count } }
                    return @{ Name = $name; PartitionCount = $count }
                }
                default { throw "unexpected step '$step'" }
            }
        }
    }

    Context 'the file' {
        It 'exits 2 and says so when the file cannot be read' {
            $r = Invoke-Gpu (Join-Path $TestDrive 'nope.yml')
            $r.ExitCode | Should -Be 2
            $r.Text | Should -Match 'Cannot read the infrastructure file'
            Should -Invoke Invoke-Command -Times 0 -Exactly
        }
        It 'does nothing and exits 0 when hardware.gpu.enabled is not true (no GPU key, or false)' {
            foreach ($file in (New-InfraFile -NoGpu), (New-InfraFile -Enabled $false)) {
                $r = Invoke-Gpu $file
                $r.ExitCode | Should -Be 0
                $r.Text | Should -Match 'hardware.gpu.enabled is not true'
            }
            Should -Invoke Invoke-Command -Times 0 -Exactly
        }
        It '-Mode Prepare without a model (no hardware.gpu.mode and no -GpuModel) exits 2 before any machine is touched' {
            $r = Invoke-Gpu (New-InfraFile -Mode '') @{ Mode = 'Prepare' }
            $r.ExitCode | Should -Be 2
            $r.Text | Should -Match 'No GPU model'
            Should -Invoke Invoke-Command -Times 0 -Exactly
        }
        It 'refuses a DDA run with the GPU-P driver, a GPU-P run with the mitigation driver, and -PartitionCount with DDA (a GPU is either DDA or GPU-P)' {
            (Invoke-Gpu (New-InfraFile -Mode 'DDA') @{ Mode = 'Prepare'; HostDriverInf = 'C:\x.inf' }).ExitCode | Should -Be 2
            (Invoke-Gpu (New-InfraFile -Mode 'GPU-P') @{ Mode = 'Prepare'; MitigationDriverInf = 'C:\x.inf' }).ExitCode | Should -Be 2
            (Invoke-Gpu (New-InfraFile -Mode 'DDA') @{ Mode = 'Prepare'; PartitionCount = 4 }).ExitCode | Should -Be 2
            Should -Invoke Invoke-Command -Times 0 -Exactly
        }
    }

    Context '-Mode Check (the default): reads only' {
        It 'reads every machine, changes nothing, passes when the machines carry the same GPUs, and lists the manual steps as NotChecked' {
            $r = Invoke-Gpu (New-InfraFile)
            $r.ExitCode | Should -Be 0 -Because $r.Text
            @('Dismount', 'Pnputil', 'SetPartition', 'BoundDriver') | ForEach-Object { Get-Call $_ | Should -BeNullOrEmpty -Because "$_ changes or reads in Prepare only" }
            (Get-Call 'Inventory').Count | Should -Be 2
            (Get-Row $r 'Same GPUs' 'azl-n02')[0].Result | Should -Be 'Pass'
            (Get-Row $r 'GPU count' 'azl-n01')[0].Result | Should -Be 'Pass'
            @(Get-Row $r 'BIOS|GPU model and solution|Guest driver|Assign the GPU').Result | Should -Be @('NotChecked', 'NotChecked', 'NotChecked', 'NotChecked')
        }
        It 'fails (exit 1) when the machines carry different GPU models' {
            $global:AzlGpuMachines['azl-n02'] = New-Machine -Unprepared @($script:L4, $script:L4)
            $r = Invoke-Gpu (New-InfraFile)
            $r.ExitCode | Should -Be 1
            (Get-Row $r 'Same GPUs' 'azl-n02')[0].Result | Should -Be 'Failed'
            (Get-Row $r 'Same GPUs' 'azl-n02')[0].Detail | Should -Match 'differs from azl-n01'
        }
        It 'fails (exit 1) when a machine has another number of GPUs than hardware.gpu.count_per_node, or none' {
            $global:AzlGpuMachines['azl-n02'] = New-Machine -Unprepared @($script:A2)
            $r = Invoke-Gpu (New-InfraFile)
            $r.ExitCode | Should -Be 1
            (Get-Row $r 'GPU count' 'azl-n02')[0].Result | Should -Be 'Failed'
            $global:AzlGpuMachines['azl-n02'] = New-Machine -Unprepared @()
            (Get-Row (Invoke-Gpu (New-InfraFile)) 'Same GPUs' 'azl-n02')[0].Detail | Should -Match 'no GPU found'
        }
        It 'counts GPUs that are already dismounted (DDA) the same as GPUs that are not prepared yet' {
            $global:AzlGpuMachines['azl-n02'] = New-Machine -Unprepared @() -Assignable @(($script:A2 -replace '^PCI\\', 'PCIP\'), ($script:A2b -replace '^PCI\\', 'PCIP\'))
            (Invoke-Gpu (New-InfraFile)).ExitCode | Should -Be 0
        }
        It 'fails (exit 1) for a machine that does not answer, and still checks the others' {
            $global:AzlGpuUnreachable = @('azl-n02')
            $r = Invoke-Gpu (New-InfraFile)
            $r.ExitCode | Should -Be 1
            (Get-Row $r 'Reach the machine' 'azl-n02')[0].Result | Should -Be 'Failed'
            (Get-Row $r 'GPUs found' 'azl-n01')[0].Result | Should -Be 'Info'
        }
        It '-Node limits the run to the named machines' {
            $r = Invoke-Gpu (New-InfraFile) @{ Node = 'azl-n01' }
            (Get-Call 'Inventory').Count | Should -Be 1
            (Get-Call 'Inventory')[0].Computer | Should -Be 'azl-n01'
        }
    }

    Context '-Mode Prepare, DDA' {
        It 'with -WhatIf plans the dismount and the driver install on every machine and sends no change to a machine' {
            $r = Invoke-Gpu (New-InfraFile) @{ Mode = 'Prepare'; MitigationDriverInf = 'D:\nvidia\nvidia_azure_stack_A2_base.inf' } -DryRun
            $r.ExitCode | Should -Be 0 -Because $r.Text
            @('Dismount', 'Pnputil', 'SetPartition', 'BoundDriver') | ForEach-Object { Get-Call $_ | Should -BeNullOrEmpty }
            @(Get-Row $r '^Dismount' 'azl-n01').Result | Should -Be @('Planned', 'Planned')
            (Get-Row $r 'Mitigation driver install' 'azl-n01')[0].Result | Should -Be 'Planned'
            (Get-Row $r 'Mitigation driver install' 'azl-n01')[0].Detail | Should -Match 'pnputil /add-driver D:\\nvidia'
        }
        It 'dismounts each GPU that is not listed yet, installs the INF, and verifies the binding: status OK, problem code 0, service pcip, the INF of the package' {
            $r = Invoke-Gpu (New-InfraFile) @{ Mode = 'Prepare'; MitigationDriverInf = 'D:\nvidia\nvidia_azure_stack_A2_base.inf'; MitigationDriverVersion = '1.2.3.4' }
            $r.ExitCode | Should -Be 0 -Because $r.Text
            (Get-Call 'Dismount').Count | Should -Be 4
            (Get-Call 'Dismount')[0].Arguments[0] | Should -Be $script:A2
            (Get-Call 'Pnputil').Count | Should -Be 2
            (Get-Call 'Pnputil')[0].Arguments[0] | Should -Be 'D:\nvidia\nvidia_azure_stack_A2_base.inf'
            (Get-Call 'Pnputil')[0].Arguments[1] | Should -BeFalse
            @(Get-Row $r 'Mitigation driver bound' 'azl-n01').Result | Should -Be @('Pass', 'Pass')
            (Get-Row $r 'Same GPUs' 'azl-n02')[0].Result | Should -Be 'Pass'
        }
        It 'does not dismount a GPU that Get-VMHostAssignableDevice already lists' {
            $pcip = $script:A2 -replace '^PCI\\', 'PCIP\'
            $global:AzlGpuMachines['azl-n01'] = New-Machine -Unprepared @($script:A2) -Assignable @($script:A2)
            $r = Invoke-Gpu (New-InfraFile) @{ Mode = 'Prepare'; Node = 'azl-n01' }
            (Get-Call 'Dismount') | Should -BeNullOrEmpty
            (Get-Row $r '^Dismount' 'azl-n01')[0].Result | Should -Be 'AlreadyDone'
            $pcip | Should -Not -BeNullOrEmpty
        }
        It 'pnputil exit code 259 is AlreadyInstalled, not a fresh install; the binding is still checked' {
            $global:AzlGpuPnputilExit = 259
            $r = Invoke-Gpu (New-InfraFile) @{ Mode = 'Prepare'; MitigationDriverInf = 'D:\a.inf' }
            (Get-Row $r 'Mitigation driver install' 'azl-n01')[0].Result | Should -Be 'AlreadyInstalled'
            (Get-Call 'BoundDriver').Count | Should -Be 2
            $r.ExitCode | Should -Be 1 -Because 'the INF of the bound driver is a.inf only when the fake says so'
        }
        It 'any other pnputil exit code fails the machine (exit 1)' {
            $global:AzlGpuPnputilExit = 5
            $r = Invoke-Gpu (New-InfraFile) @{ Mode = 'Prepare'; MitigationDriverInf = 'D:\a.inf' }
            $r.ExitCode | Should -Be 1
            (Get-Row $r 'Mitigation driver install' 'azl-n01')[0].Result | Should -Be 'Failed'
            (Get-Row $r 'Mitigation driver install' 'azl-n01')[0].Detail | Should -Match 'exit code 5'
        }
        It 'fails when the INF is not on the machine' {
            $global:AzlGpuInfFound = $false
            $r = Invoke-Gpu (New-InfraFile) @{ Mode = 'Prepare'; MitigationDriverInf = 'D:\missing.inf' }
            $r.ExitCode | Should -Be 1
            (Get-Row $r 'Mitigation driver install' 'azl-n01')[0].Detail | Should -Match 'is not on the machine'
        }
        It 'a staged driver is not a bound driver: a wrong service, a problem code or another INF fails the check' {
            foreach ($case in @(
                    @{ Key = 'Service'; Value = 'other'; Pattern = 'not pcip' }
                    @{ Key = 'ProblemCode'; Value = 31; Pattern = 'problem code 31' }
                    @{ Key = 'Status'; Value = 'Error'; Pattern = 'not OK' }
                    @{ Key = 'OriginalFileName'; Value = 'C:\pkg\nvidia_azure_stack_L4_base.inf'; Pattern = 'maps to' }
                    @{ Key = 'DriverVersion'; Value = '9.9.9.9'; Pattern = 'not 1.2.3.4' })) {
                Reset-MachineState
                $global:AzlGpuBound[$case.Key] = $case.Value
                $r = Invoke-Gpu (New-InfraFile) @{ Mode = 'Prepare'; MitigationDriverInf = 'D:\nvidia\nvidia_azure_stack_A2_base.inf'; MitigationDriverVersion = '1.2.3.4' }
                $r.ExitCode | Should -Be 1 -Because $case.Key
                (Get-Row $r 'Mitigation driver bound' 'azl-n01')[0].Detail | Should -Match $case.Pattern
            }
        }
        It 'without -MitigationDriverInf the install is left to the person (NotChecked) and no binding is claimed' {
            $r = Invoke-Gpu (New-InfraFile) @{ Mode = 'Prepare' }
            (Get-Row $r 'Mitigation driver install' 'azl-n01')[0].Result | Should -Be 'NotChecked'
            Get-Call 'Pnputil' | Should -BeNullOrEmpty
            Get-Row $r 'Mitigation driver bound' | Should -BeNullOrEmpty
        }
        It 'a dismount that fails on one machine fails the run and the other machine is still done' {
            $global:AzlGpuMachines['azl-n01'].Unprepared = @(@{ FriendlyName = '3D Video Controller'; InstanceId = $script:A2 })
            Mock Invoke-Command { throw 'simulated: access denied' } -ParameterFilter { $ArgumentList -and $ArgumentList[0] -eq 'Dismount' -and $ComputerName -eq 'azl-n01' }
            $r = Invoke-Gpu (New-InfraFile -Count $null) @{ Mode = 'Prepare' }
            $r.ExitCode | Should -Be 1
            (Get-Row $r '^Dismount' 'azl-n01')[0].Result | Should -Be 'Failed'
            (Get-Row $r '^Dismount' 'azl-n02')[0].Result | Should -Be 'Done'
        }
    }

    Context '-Mode Prepare, GPU-P' {
        BeforeEach {
            $parts = { param($count) @(@{ Name = '\\?\PCI#VEN_10DE&DEV_25B6&SUBSYS_157E10DE&REV_A1#4&18416dc3&0&0000#{064092b3}'; ValidPartitionCounts = @(16, 8, 4, 2); PartitionCount = $count }) }
            $global:AzlGpuMachines = @{ 'azl-n01' = (New-Machine -Unprepared @() -Partitionable (& $parts 0)); 'azl-n02' = (New-Machine -Unprepared @() -Partitionable (& $parts 0)) }
        }
        It 'installs the vGPU host driver with /force, shows the display devices and nvidia-smi, and sets a valid partition count on every machine' {
            $r = Invoke-Gpu (New-InfraFile -Mode 'GPU-P' -Count 1) @{ Mode = 'Prepare'; HostDriverInf = 'D:\vgpu\Display.Driver\nvgridswhci.inf'; PartitionCount = 4 }
            $r.ExitCode | Should -Be 0 -Because $r.Text
            (Get-Call 'Pnputil')[0].Arguments[1] | Should -BeTrue
            (Get-Row $r 'nvidia-smi' 'azl-n01')[0].Result | Should -Be 'Pass'
            (Get-Call 'SetPartition').Count | Should -Be 2
            (Get-Call 'SetPartition')[0].Arguments[1] | Should -Be 4
            (Get-Row $r 'Partition count' 'azl-n02')[0].Result | Should -Be 'Done'
            (Get-Row $r 'Same GPUs' 'azl-n02')[0].Result | Should -Be 'Pass'
        }
        It 'rejects a partition count that is not one of ValidPartitionCounts, and sets nothing' {
            $r = Invoke-Gpu (New-InfraFile -Mode 'GPU-P' -Count 1) @{ Mode = 'Prepare'; PartitionCount = 3 }
            $r.ExitCode | Should -Be 1
            (Get-Row $r 'Partition count' 'azl-n01')[0].Detail | Should -Match 'not one of the valid counts \(16, 8, 4, 2\)'
            Get-Call 'SetPartition' | Should -BeNullOrEmpty
        }
        It 'does not set a count that is already set, and fails the homogeneity check when the machines have different counts' {
            $global:AzlGpuMachines['azl-n01'].Partitionable[0].PartitionCount = 4
            $r = Invoke-Gpu (New-InfraFile -Mode 'GPU-P' -Count 1) @{ Mode = 'Check'; GpuModel = 'GPU-P' }
            $r.ExitCode | Should -Be 1
            (Get-Row $r 'Same GPUs' 'azl-n02')[0].Detail | Should -Match 'partition counts'
            $r2 = Invoke-Gpu (New-InfraFile -Mode 'GPU-P' -Count 1) @{ Mode = 'Prepare'; PartitionCount = 4 }
            (Get-Row $r2 'Partition count' 'azl-n01')[0].Result | Should -Be 'AlreadyDone'
            (Get-Call 'SetPartition').Count | Should -Be 1
            $r2.ExitCode | Should -Be 0 -Because $r2.Text
        }
        It 'without -PartitionCount lists the valid counts and changes nothing' {
            $r = Invoke-Gpu (New-InfraFile -Mode 'GPU-P' -Count 1) @{ Mode = 'Prepare' }
            (Get-Row $r 'Partition count' 'azl-n01')[0].Detail | Should -Match 'valid: 16, 8, 4, 2'
            Get-Call 'SetPartition' | Should -BeNullOrEmpty
        }
        It 'with -WhatIf sets nothing and installs nothing' {
            $r = Invoke-Gpu (New-InfraFile -Mode 'GPU-P' -Count 1) @{ Mode = 'Prepare'; HostDriverInf = 'D:\x.inf'; PartitionCount = 4 } -DryRun
            $r.ExitCode | Should -Be 0 -Because $r.Text
            Get-Call 'SetPartition' | Should -BeNullOrEmpty
            Get-Call 'Pnputil' | Should -BeNullOrEmpty
            (Get-Row $r 'vGPU host driver install' 'azl-n01')[0].Result | Should -Be 'Planned'
        }
        It 'fails when nvidia-smi is not on the machine' {
            $global:AzlGpuSmiExit = $null
            $r = Invoke-Gpu (New-InfraFile -Mode 'GPU-P' -Count 1) @{ Mode = 'Prepare' }
            $r.ExitCode | Should -Be 1
            (Get-Row $r 'nvidia-smi' 'azl-n01')[0].Detail | Should -Match 'not on the machine'
        }
    }

    Context 'the evidence report and the source' {
        It 'writes gpu-preparation-evidence.json with the GPUs found and every check, and no secret' {
            $report = Join-Path $TestDrive 'gpu-evidence'
            $r = Invoke-Gpu (New-InfraFile) @{ ReportDirectory = $report }
            $r.ExitCode | Should -Be 0
            $raw = Get-Content -LiteralPath (Join-Path $report 'gpu-preparation-evidence.json') -Raw
            $evidence = $raw | ConvertFrom-Json
            $evidence.task | Should -Be 'prepare-gpus'
            $evidence.mode | Should -Be 'Check'
            @($evidence.machines).Count | Should -Be 2
            @($evidence.checks | Where-Object result -EQ 'NotChecked').Count | Should -Be 4
            $raw | Should -Not -Match '(?i)password|secret|token'
        }
        It 'has the standard header, the Learn sources in .LINK, no prompt, no Azure sign-in and no client secret' {
            $script:Text | Should -Match '(?m)^#Requires -Version 7\.0'
            $script:Text | Should -Match 'Set-StrictMode -Version Latest'
            $script:Text | Should -Match "\`$ErrorActionPreference = 'Stop'"
            $script:Text | Should -Match 'learn\.microsoft\.com/en-us/azure/azure-local/manage/gpu-preparation'
            $script:Text | Should -Match 'learn\.microsoft\.com/en-us/powershell/module/hyper-v/dismount-vmhostassignabledevice'
            $script:Text | Should -Not -Match '(?i)Read-Host|Get-Credential|Connect-AzAccount|az login|client_secret|ClientSecret|Invoke-WebRequest|Restart-Computer'
        }
    }
}
