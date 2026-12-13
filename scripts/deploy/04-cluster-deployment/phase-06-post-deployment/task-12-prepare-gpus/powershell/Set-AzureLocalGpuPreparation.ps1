#Requires -Version 7.0
<#
.SYNOPSIS
    Phase 06 (post-deployment), Task 12: prepares the GPUs of every Azure Local machine for virtual machines, by DDA or GPU-P, and checks that the machines are alike.
    A manual-by-design task: the orchestrator Invoke-AzureLocalPostDeployment.ps1 does not run it.

.DESCRIPTION
    The page "Task 12: Prepare GPUs" follows Microsoft Learn "Prepare GPUs for Azure Local". This script does the PowerShell steps of the page on each machine of nodes[]
    over PowerShell remoting, in the order of the page, and reports every other step as a manual one. It never downloads a driver: the driver packages and the vGPU
    license come from NVIDIA and your hardware vendor, and you give the path of the package on the machines.

    -Mode Check (default) only reads: per machine, the GPUs that are not prepared (Get-PnpDevice -Status Error, the "3D Video Controller" devices in an error state),
    the GPUs already dismounted for DDA (Get-VMHostAssignableDevice), the partitionable GPUs for GPU-P (Get-VMHostPartitionableGpu: Name, ValidPartitionCounts,
    PartitionCount), and whether the machines carry the same GPU models in the same number, and for GPU-P the same PartitionCount (the homogeneity check; PowerShell does
    not enforce it, so the script checks it).

    -Mode Prepare does the steps of the model that is chosen. The model is -GpuModel, else hardware.gpu.mode of infrastructure.yml (DDA or GPU-P). A GPU is either DDA or
    GPU-P, never both.
      DDA     1. Disable-PnpDevice and Dismount-VMHostAssignableDevice -Force for each GPU that Get-VMHostAssignableDevice does not list yet (the page's step 1).
              2. With -MitigationDriverInf (the model-specific INF of the NVIDIA mitigation driver, a path on each machine): pnputil /add-driver <inf> /install. Exit code
                 259 means "already installed"; it is reported as AlreadyInstalled, never as a fresh install. Any other non-zero code fails.
              3. Verifies the binding, not only the staging: for each dismounted GPU (PCIP\VEN_10DE instance) the device status is OK, the problem code is 0, the service is
                 pcip and the published oem*.inf is the INF you gave (Get-WindowsDriver -Online -Driver). The driver version is shown; compare it with the package
                 (-MitigationDriverVersion checks it when you give it).
              The NVIDIA data-center driver in each guest is installed after the GPU is assigned to the VM: manual.
      GPU-P   1. With -HostDriverInf (nvgridswhci.inf of the vGPU host driver package, a path on each machine): pnputil /add-driver <inf> /install /force.
              2. Shows Get-PnpDevice -Class Display and nvidia-smi (the page's check that the driver is installed).
              3. With -PartitionCount: Set-VMHostPartitionableGpu -Name <GPU> -PartitionCount <n> for each partitionable GPU, only when n is one of its ValidPartitionCounts and
                 it is not set yet. Without it the valid counts are listed.
              The vGPU guest driver and its license in each VM: manual.
    -WhatIf (and -Mode Prepare without confirming) shows each change and makes none; the reads still run.

    Manual by design (listed as NotChecked in every report): virtualization support and SR-IOV in the BIOS of each machine (GPU-P; ask the hardware vendor if you cannot find
    the setting), the supported-GPU check against the Azure Local catalog, the guest drivers, and assigning the GPU to a VM in the portal or the Azure CLI. AKS enabled by Azure
    Arc supports DDA only. For a new DDA setup no NVIDIA host graphics or runtime driver may be installed; the script does not uninstall one and does not restart a machine.

    Login: -Credential, else the deployment user of the file (identity.active_directory.lcm_user, its password read through the secret resolver), else the account that runs
    the script; the same rules as the other post-deployment scripts. The script never prompts and writes no secret. The machines are the nodes of nodes[] (or -Node).

    NEVER RUN LIVE: this script was written from the Microsoft Learn pages below and tested with mocks only; no GPU machine was reachable. Test it on one machine with -Mode
    Check and then -Mode Prepare -WhatIf before the first change.

    Exit codes: 0 every machine passed the checks of its mode (or hardware.gpu.enabled is not true and nothing was done); 1 a machine could not be reached, a step failed, a
    GPU is not bound or the machines differ; 2 a value is missing or not usable (the file cannot be read, no model for -Mode Prepare, a path or count that does not fit).

.PARAMETER InfrastructureFile
    The master infrastructure.yml (schema 5). Keys read: hardware.gpu (enabled, mode, count_per_node), nodes[], cluster.name and the login keys.
.PARAMETER Mode
    Check (default, read only) or Prepare.
.PARAMETER GpuModel
    DDA or GPU-P. Default: hardware.gpu.mode. Needed for -Mode Prepare.
.PARAMETER MitigationDriverInf
    DDA. The full path, on each machine, of the model-specific INF of the NVIDIA mitigation driver (for example ...\nvidia_azure_stack_A2_base.inf).
.PARAMETER MitigationDriverVersion
    DDA. Optional. The version the package reports; the verification fails when a bound driver has another.
.PARAMETER HostDriverInf
    GPU-P. The full path, on each machine, of nvgridswhci.inf in the Display.Driver folder of the vGPU host driver package.
.PARAMETER PartitionCount
    GPU-P. The partition count to set on each partitionable GPU (one of its ValidPartitionCounts).
.PARAMETER Node
    Optional. Only these nodes of nodes[] (by name).
.PARAMETER Credential
    Optional. The account for the remoting sessions.
.PARAMETER ReportDirectory
    Optional. The folder for gpu-preparation-evidence.json (per machine: the GPUs found, every check and its result). It is created. Keep it out of the repository.
.PARAMETER LogPath
    Optional. Also append the progress lines to this file. Keep it out of the repository.

.EXAMPLE
    ./Set-AzureLocalGpuPreparation.ps1 -InfrastructureFile ./infrastructure.yml

    Reads the GPUs of every machine and checks that they are alike. Changes nothing.
.EXAMPLE
    ./Set-AzureLocalGpuPreparation.ps1 -InfrastructureFile ./infrastructure.yml -Mode Prepare -GpuModel DDA -MitigationDriverInf 'D:\nvidia\nvidia_azure_stack_A2_base.inf' -WhatIf

    Shows the dismount and the driver install of each machine. Changes nothing.

.LINK
    https://learn.microsoft.com/en-us/azure/azure-local/manage/gpu-preparation?view=azloc-2611
.LINK
    https://learn.microsoft.com/en-us/powershell/module/hyper-v/dismount-vmhostassignabledevice?view=windowsserver2025-ps
.LINK
    https://learn.microsoft.com/en-us/powershell/module/hyper-v/set-vmhostpartitionablegpu?view=windowsserver2025-ps
.LINK
    https://learn.microsoft.com/en-us/powershell/module/pnpdevice/disable-pnpdevice?view=windowsserver2025-ps
.LINK
    https://learn.microsoft.com/en-us/windows-server/virtualization/hyper-v/deploy/deploying-graphics-devices-using-dda
#>
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Each remote block takes the step name first, so one remoting call shape serves all of them.')]
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][string]$InfrastructureFile,
    [ValidateSet('Check', 'Prepare')][string]$Mode = 'Check',
    [ValidateSet('DDA', 'GPU-P')][string]$GpuModel,
    [string]$MitigationDriverInf,
    [string]$MitigationDriverVersion,
    [string]$HostDriverInf,
    [ValidateRange(1, 65535)][int]$PartitionCount,
    [string[]]$Node,
    [pscredential]$Credential,
    [string]$ReportDirectory,
    [string]$LogPath
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$logFile = $LogPath
$started = [datetime]::UtcNow

$common = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..', '..', '..', '..', 'common'))
Import-Module ([IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..', '..', '..', '..', 'common', 'infrastructure', 'AzlInfrastructure.psm1'))) -Force
Import-Module ([IO.Path]::Combine($common, 'remoting', 'AzlClusterConnection.psm1')) -Force

function Write-Line([string]$Text) {
    Write-Information -MessageData $Text -InformationAction Continue
    if ($logFile) { Add-Content -LiteralPath $logFile -Value ('[{0:yyyy-MM-dd HH:mm:ss}] {1}' -f (Get-Date), $Text) -WhatIf:$false }
}
function Exit-InputProblem([string]$Message) { Write-Error $Message -ErrorAction Continue; exit 2 }

# The commands that run on a machine. Each takes the step name first, so one remoting call shape serves all of them.
$Remote = @{
    Inventory = {
        param($Step)
        $gpuPattern = '3D Video Controller'
        @{
            Computer      = [string]$env:COMPUTERNAME
            Unprepared    = @(Get-PnpDevice -Status Error | Where-Object { [string]$_.FriendlyName -like "*$gpuPattern*" } | ForEach-Object { @{ FriendlyName = [string]$_.FriendlyName; InstanceId = [string]$_.InstanceId } })
            Assignable    = @(Get-VMHostAssignableDevice | ForEach-Object { @{ InstanceId = [string]$_.InstanceID; LocationPath = [string]$_.LocationPath } })
            Partitionable = @(Get-VMHostPartitionableGpu | ForEach-Object { @{ Name = [string]$_.Name; ValidPartitionCounts = @($_.ValidPartitionCounts | ForEach-Object { [int]$_ }); PartitionCount = [int]$_.PartitionCount } })
        }
    }
    Dismount  = {
        param($Step, $InstanceId)
        Disable-PnpDevice -InstanceId $InstanceId -Confirm:$false
        Dismount-VMHostAssignableDevice -InstancePath $InstanceId -Force
        @{ InstanceId = $InstanceId; Done = $true }
    }
    Pnputil   = {
        param($Step, $InfPath, $ForceInstall)
        if (-not (Test-Path -LiteralPath $InfPath -PathType Leaf)) { return @{ Found = $false; ExitCode = $null; Output = '' } }
        $arguments = @('/add-driver', $InfPath, '/install')
        if ($ForceInstall) { $arguments += '/force' }
        $text = (& pnputil.exe @arguments 2>&1 | Out-String).Trim()
        @{ Found = $true; ExitCode = [int]$LASTEXITCODE; Output = $text }
    }
    BoundDriver = {
        param($Step)
        $keys = 'DEVPKEY_Device_ProblemCode', 'DEVPKEY_Device_DriverInfPath', 'DEVPKEY_Device_DriverVersion', 'DEVPKEY_Device_Service'
        @(Get-VMHostAssignableDevice | Where-Object { [string]$_.InstanceID -like 'PCIP\VEN_10DE&*' } | ForEach-Object {
                $id = [string]$_.InstanceID
                $device = Get-PnpDevice -InstanceId $id
                $property = @{}
                foreach ($p in @(Get-PnpDeviceProperty -InstanceId $id -KeyName $keys)) { $property[[string]$p.KeyName] = $p.Data }
                $inf = [string]$property['DEVPKEY_Device_DriverInfPath']
                $original = ''
                if ($inf) { $original = [string](@(Get-WindowsDriver -Online -Driver $inf | Select-Object -ExpandProperty OriginalFileName -Unique)[0]) }
                @{
                    InstanceId = $id; Status = [string]$device.Status; FriendlyName = [string]$device.FriendlyName; ProblemCode = $property['DEVPKEY_Device_ProblemCode']
                    Service = [string]$property['DEVPKEY_Device_Service']; DriverInfPath = $inf; DriverVersion = [string]$property['DEVPKEY_Device_DriverVersion']; OriginalFileName = $original
                }
            })
    }
    HostDriver = {
        param($Step)
        $smi = $null
        if (Get-Command -Name nvidia-smi -ErrorAction SilentlyContinue) { $smi = @{ ExitCode = 0; Output = '' }; $smi.Output = (& nvidia-smi 2>&1 | Out-String).Trim(); $smi.ExitCode = [int]$LASTEXITCODE }
        @{
            Display   = @(Get-PnpDevice -Class Display | ForEach-Object { @{ FriendlyName = [string]$_.FriendlyName; InstanceId = [string]$_.InstanceId; Status = [string]$_.Status } })
            NvidiaSmi = $smi
        }
    }
    SetPartition = {
        param($Step, $GpuName, $Count)
        Set-VMHostPartitionableGpu -Name $GpuName -PartitionCount $Count
        $now = @(Get-VMHostPartitionableGpu | Where-Object { [string]$_.Name -eq $GpuName })
        @{ Name = $GpuName; PartitionCount = $(if ($now.Count -gt 0) { [int]$now[0].PartitionCount } else { -1 }) }
    }
}

# ---- the values, from infrastructure.yml only
try { $infra = Import-AzlInfrastructure -Path $InfrastructureFile -SkipValidation }
catch { Exit-InputProblem "Cannot read the infrastructure file: $($_.Exception.Message)" }
$gpu = Get-AzlInfrastructureValue -Infrastructure $infra -Path 'hardware.gpu'
$enabled = ($gpu -is [System.Collections.IDictionary] -and $gpu.Contains('enabled') -and $gpu['enabled'] -eq $true)
$modelFromFile = if ($gpu -is [System.Collections.IDictionary] -and $gpu.Contains('mode') -and $gpu['mode']) { [string]$gpu['mode'] } else { '' }
$expectedCount = if ($gpu -is [System.Collections.IDictionary] -and $gpu.Contains('count_per_node') -and $null -ne $gpu['count_per_node']) { [int]$gpu['count_per_node'] } else { $null }
$model = if ($GpuModel) { $GpuModel } else { $modelFromFile }
if (-not $enabled) {
    Write-Line 'hardware.gpu.enabled is not true in the file: the design has no GPUs, so there is nothing to prepare.'
    exit 0
}
if ($Mode -eq 'Prepare') {
    if ($model -notin 'DDA', 'GPU-P') { Exit-InputProblem 'No GPU model: set hardware.gpu.mode (DDA or GPU-P) in the file or pass -GpuModel. A GPU is either DDA or GPU-P.' }
    if ($model -eq 'DDA' -and $HostDriverInf) { Exit-InputProblem '-HostDriverInf is the GPU-P host driver; with DDA give -MitigationDriverInf.' }
    if ($model -eq 'GPU-P' -and ($MitigationDriverInf -or $MitigationDriverVersion)) { Exit-InputProblem 'The mitigation driver is for DDA; with GPU-P give -HostDriverInf.' }
    if ($model -eq 'DDA' -and $PartitionCount) { Exit-InputProblem '-PartitionCount is for GPU-P.' }
}
$nodes = @(Get-AzlInfrastructureNode -Infrastructure $infra | Where-Object { -not $Node -or $_.Name -in $Node })
if ($nodes.Count -eq 0) { Exit-InputProblem 'The file lists no nodes (or none of -Node): there is no machine to prepare.' }

$connection = Resolve-AzlClusterConnection -Infrastructure $infra -Credential $Credential -RemoteCommand { param([hashtable]$Call) Invoke-Command @Call }
Write-Line (Format-AzlClusterConnection -Connection $connection)
foreach ($note in $connection.Notes) { Write-Line "note: $note" }
Write-Line "GPU preparation: mode $Mode, model $(if ($model) { $model } else { 'not set' }), $($nodes.Count) machine(s)$(if ($WhatIfPreference) { ' (-WhatIf: nothing is changed)' })."

$results = [System.Collections.Generic.List[object]]::new()
function Add-Result([string]$Machine, [string]$Check, [string]$Result, [string]$Detail = '') {
    $results.Add([pscustomobject]@{ Node = $Machine; Check = $Check; Result = $Result; Detail = $Detail })
    Write-Line ('  [{0,-10}] {1}: {2}{3}' -f $Result, $Machine, $Check, $(if ($Detail) { " - $Detail" } else { '' }))
}
function Invoke-Step([string]$Machine, [string]$Step, [object[]]$Arguments = @()) {
    Invoke-AzlClusterCommand -Connection $connection -Node $Machine -ScriptBlock $Remote[$Step] -ArgumentList (@($Step) + $Arguments)
}
function Get-GpuToken([string[]]$Text) {
    @($Text | ForEach-Object { if ($_ -match '(?i)VEN_([0-9A-F]{4})&DEV_([0-9A-F]{4})') { "VEN_$($Matches[1].ToUpperInvariant())&DEV_$($Matches[2].ToUpperInvariant())" } elseif ($_ -match '(?i)VEN_([0-9A-F]{4})') { "VEN_$($Matches[1].ToUpperInvariant())" } } | Sort-Object)
}

$state = [ordered]@{}
foreach ($entry in $nodes) {
    $name = $entry.Name
    try { $inventory = Invoke-Step $name 'Inventory' }
    catch { Add-Result $name 'Reach the machine and read its GPUs' 'Failed' $_.Exception.Message; continue }
    $state[$name] = $inventory
    $unprepared = @($inventory.Unprepared); $assignable = @($inventory.Assignable); $partitionable = @($inventory.Partitionable)
    Add-Result $name 'GPUs found' 'Info' "$($unprepared.Count) not prepared (3D Video Controller in an error state), $($assignable.Count) dismounted for DDA, $($partitionable.Count) partitionable (GPU-P)"
    if ($Mode -ne 'Prepare') { continue }

    if ($model -eq 'DDA') {
        $already = @($assignable | ForEach-Object { [string]$_.InstanceId })
        foreach ($device in $unprepared) {
            $id = [string]$device.InstanceId
            if ($id -in $already) { Add-Result $name "Dismount $id" 'AlreadyDone' 'listed by Get-VMHostAssignableDevice'; continue }
            if ($PSCmdlet.ShouldProcess("$name $id", 'Disable the GPU and dismount it from the host (DDA)')) {
                try { $null = Invoke-Step $name 'Dismount' @($id); Add-Result $name "Dismount $id" 'Done' 'Disable-PnpDevice, Dismount-VMHostAssignableDevice -Force' }
                catch { Add-Result $name "Dismount $id" 'Failed' $_.Exception.Message }
            }
            else { Add-Result $name "Dismount $id" 'Planned' 'Disable-PnpDevice, Dismount-VMHostAssignableDevice -Force' }
        }
        if ($MitigationDriverInf) {
            if ($PSCmdlet.ShouldProcess("$name $MitigationDriverInf", 'Install the NVIDIA mitigation driver (pnputil /add-driver /install)')) {
                try {
                    $install = Invoke-Step $name 'Pnputil' @($MitigationDriverInf, $false)
                    if (-not $install.Found) { Add-Result $name 'Mitigation driver install' 'Failed' "the INF '$MitigationDriverInf' is not on the machine" }
                    elseif ($install.ExitCode -eq 0) { Add-Result $name 'Mitigation driver install' 'Done' 'pnputil exit code 0' }
                    elseif ($install.ExitCode -eq 259) { Add-Result $name 'Mitigation driver install' 'AlreadyInstalled' 'pnputil exit code 259: the package is already installed (not a fresh install); the binding is checked next' }
                    else { Add-Result $name 'Mitigation driver install' 'Failed' "pnputil exit code $($install.ExitCode): $($install.Output)" }
                }
                catch { Add-Result $name 'Mitigation driver install' 'Failed' $_.Exception.Message }
            }
            else { Add-Result $name 'Mitigation driver install' 'Planned' "pnputil /add-driver $MitigationDriverInf /install" }
        }
        else { Add-Result $name 'Mitigation driver install' 'NotChecked' 'no -MitigationDriverInf: install the NVIDIA mitigation driver by hand (page, DDA step 2)' }
    }
    elseif ($model -eq 'GPU-P') {
        if ($HostDriverInf) {
            if ($PSCmdlet.ShouldProcess("$name $HostDriverInf", 'Install the NVIDIA vGPU host driver (pnputil /add-driver /install /force)')) {
                try {
                    $install = Invoke-Step $name 'Pnputil' @($HostDriverInf, $true)
                    if (-not $install.Found) { Add-Result $name 'vGPU host driver install' 'Failed' "the INF '$HostDriverInf' is not on the machine" }
                    elseif ($install.ExitCode -in 0, 259) { Add-Result $name 'vGPU host driver install' $(if ($install.ExitCode -eq 0) { 'Done' } else { 'AlreadyInstalled' }) "pnputil exit code $($install.ExitCode)" }
                    else { Add-Result $name 'vGPU host driver install' 'Failed' "pnputil exit code $($install.ExitCode): $($install.Output)" }
                }
                catch { Add-Result $name 'vGPU host driver install' 'Failed' $_.Exception.Message }
            }
            else { Add-Result $name 'vGPU host driver install' 'Planned' "pnputil /add-driver $HostDriverInf /install /force" }
        }
        else { Add-Result $name 'vGPU host driver install' 'NotChecked' 'no -HostDriverInf: install the vGPU host driver by hand (page, GPU-P step 2)' }
    }
}

# ---- after the changes: read again, then verify. Under -WhatIf nothing changed, so the first read stands.
if ($Mode -eq 'Prepare' -and -not $WhatIfPreference) {
    foreach ($name in @($state.Keys)) {
        try { $state[$name] = Invoke-Step $name 'Inventory' }
        catch { Add-Result $name 'Read the GPUs again' 'Failed' $_.Exception.Message }
    }
}
foreach ($name in @($state.Keys)) {
    $inventory = $state[$name]
    if ($Mode -eq 'Prepare' -and $WhatIfPreference) { continue }
    if ($Mode -eq 'Prepare' -and $model -eq 'DDA' -and $MitigationDriverInf) {
        try {
            $bound = @(Invoke-Step $name 'BoundDriver')
            if ($bound.Count -eq 0) { Add-Result $name 'Mitigation driver bound' 'Failed' 'no dismounted NVIDIA GPU (PCIP\VEN_10DE) is listed by Get-VMHostAssignableDevice' }
            $wantInf = [IO.Path]::GetFileName($MitigationDriverInf)
            foreach ($b in $bound) {
                $problems = [System.Collections.Generic.List[string]]::new()
                if ($b.Status -ne 'OK') { $problems.Add("status $($b.Status), not OK") }
                if ([string]$b.ProblemCode -ne '0') { $problems.Add("problem code $($b.ProblemCode), not 0") }
                if ($b.Service -ne 'pcip') { $problems.Add("service '$($b.Service)', not pcip") }
                if ([IO.Path]::GetFileName([string]$b.OriginalFileName) -ne $wantInf) { $problems.Add("the published $($b.DriverInfPath) maps to '$($b.OriginalFileName)', not $wantInf") }
                if ($MitigationDriverVersion -and $b.DriverVersion -ne $MitigationDriverVersion) { $problems.Add("driver version $($b.DriverVersion), not $MitigationDriverVersion") }
                if ($problems.Count -gt 0) { Add-Result $name "Mitigation driver bound ($($b.InstanceId))" 'Failed' ($problems -join '; ') }
                else { Add-Result $name "Mitigation driver bound ($($b.InstanceId))" 'Pass' "status OK, problem code 0, service pcip, $($b.DriverInfPath) = $wantInf, version $($b.DriverVersion)$(if (-not $MitigationDriverVersion) { ' (compare it with the package: no -MitigationDriverVersion)' })" }
            }
        }
        catch { Add-Result $name 'Mitigation driver bound' 'Failed' $_.Exception.Message }
    }
    if ($Mode -eq 'Prepare' -and $model -eq 'GPU-P') {
        try {
            $host1 = Invoke-Step $name 'HostDriver'
            Add-Result $name 'Display devices' 'Info' ((@($host1.Display) | ForEach-Object { "$($_.FriendlyName) [$($_.Status)]" }) -join '; ')
            if ($host1.NvidiaSmi) { Add-Result $name 'nvidia-smi' $(if ($host1.NvidiaSmi.ExitCode -eq 0) { 'Pass' } else { 'Failed' }) "exit code $($host1.NvidiaSmi.ExitCode)" }
            else { Add-Result $name 'nvidia-smi' 'Failed' 'nvidia-smi is not on the machine: the vGPU host driver is not installed' }
        }
        catch { Add-Result $name 'vGPU host driver check' 'Failed' $_.Exception.Message }
        $parts = @($inventory.Partitionable)
        if ($parts.Count -eq 0) { Add-Result $name 'Partition count' 'Failed' 'Get-VMHostPartitionableGpu lists no GPU' }
        foreach ($p in $parts) {
            $valid = @($p.ValidPartitionCounts)
            if (-not $PartitionCount) { Add-Result $name "Partition count of $($p.Name)" 'Info' "now $($p.PartitionCount), valid: $($valid -join ', ') (give -PartitionCount to set it)"; continue }
            if ($PartitionCount -notin $valid) { Add-Result $name "Partition count of $($p.Name)" 'Failed' "$PartitionCount is not one of the valid counts ($($valid -join ', '))"; continue }
            if ([int]$p.PartitionCount -eq $PartitionCount) { Add-Result $name "Partition count of $($p.Name)" 'AlreadyDone' "already $PartitionCount"; continue }
            if ($PSCmdlet.ShouldProcess("$name $($p.Name)", "Set the GPU partition count to $PartitionCount")) {
                try {
                    $set = Invoke-Step $name 'SetPartition' @([string]$p.Name, $PartitionCount)
                    Add-Result $name "Partition count of $($p.Name)" $(if ($set.PartitionCount -eq $PartitionCount) { 'Done' } else { 'Failed' }) "read back $($set.PartitionCount)"
                    $p.PartitionCount = $set.PartitionCount
                }
                catch { Add-Result $name "Partition count of $($p.Name)" 'Failed' $_.Exception.Message }
            }
        }
    }
}

# ---- the homogeneity check: the same GPU models, the same number, and for GPU-P the same partition count on every machine
$signature = [ordered]@{}
foreach ($name in $state.Keys) {
    $i = $state[$name]
    $ids = @(@($i.Unprepared) | ForEach-Object { $_.InstanceId }) + @(@($i.Assignable) | ForEach-Object { $_.InstanceId }) + @(@($i.Partitionable) | ForEach-Object { $_.Name })
    $signature[$name] = [pscustomobject]@{ Tokens = @(Get-GpuToken $ids); Counts = @(@($i.Partitionable) | ForEach-Object { [int]$_.PartitionCount } | Sort-Object) }
}
$reference = $null
foreach ($name in $signature.Keys) {
    $s = $signature[$name]
    if ($null -ne $expectedCount) {
        if ($s.Tokens.Count -eq $expectedCount) { Add-Result $name 'GPU count (hardware.gpu.count_per_node)' 'Pass' "$($s.Tokens.Count) of $expectedCount" }
        else { Add-Result $name 'GPU count (hardware.gpu.count_per_node)' 'Failed' "$($s.Tokens.Count) found, the file says $expectedCount" }
    }
    if ($s.Tokens.Count -eq 0) { Add-Result $name 'Same GPUs as the other machines' 'Failed' 'no GPU found on this machine'; continue }
    if ($null -eq $reference) { $reference = $name; Add-Result $name 'Same GPUs as the other machines' 'Info' "reference: $($s.Tokens -join ', ')"; continue }
    $r = $signature[$reference]
    $same = (($s.Tokens -join ',') -eq ($r.Tokens -join ','))
    $sameCount = ($model -ne 'GPU-P') -or (($s.Counts -join ',') -eq ($r.Counts -join ','))
    if ($same -and $sameCount) { Add-Result $name 'Same GPUs as the other machines' 'Pass' "same as $reference" }
    else { Add-Result $name 'Same GPUs as the other machines' 'Failed' "differs from ${reference}: $($s.Tokens -join ', ') (partition counts $($s.Counts -join ', ')) against $($r.Tokens -join ', ') ($($r.Counts -join ', '))" }
}
foreach ($manual in @(
        @{ Check = 'BIOS: virtualization support and SR-IOV (GPU-P)'; Detail = 'check in the BIOS of each machine; ask the hardware vendor if you cannot find the setting' }
        @{ Check = 'GPU model and solution are supported'; Detail = 'check the Azure Local catalog and the supported-models table of the Learn page' }
        @{ Check = 'Guest driver in each VM'; Detail = 'install the NVIDIA data-center driver (DDA) or the vGPU guest driver and license (GPU-P) after the GPU is assigned' }
        @{ Check = 'Assign the GPU to a VM'; Detail = 'Azure portal (Virtual machines, Settings, Size, GPU Setup) or the Azure CLI; the system picks the GPU or partition' })) {
    Add-Result '(all machines)' $manual.Check 'NotChecked' $manual.Detail
}

$failed = @($results | Where-Object Result -EQ 'Failed')
$summary = if ($failed.Count -gt 0) { "$($failed.Count) check(s) failed" } else { 'every check of the mode passed' }
if ($ReportDirectory) {
    $null = New-Item -ItemType Directory -Force -Path $ReportDirectory -WhatIf:$false
    $evidence = [ordered]@{
        schemaVersion = 1; task = 'prepare-gpus'; mode = $Mode; gpuModel = $model; whatIf = [bool]$WhatIfPreference
        startedUtc = $started.ToString('o', [cultureinfo]::InvariantCulture); finishedUtc = [datetime]::UtcNow.ToString('o', [cultureinfo]::InvariantCulture)
        exitCode = $(if ($failed.Count -gt 0) { 1 } else { 0 }); result = $summary
        machines = @($state.Keys | ForEach-Object { [ordered]@{ node = $_; unprepared = @($state[$_].Unprepared); assignable = @($state[$_].Assignable); partitionable = @($state[$_].Partitionable) } })
        checks = @($results | ForEach-Object { [ordered]@{ node = $_.Node; check = $_.Check; result = $_.Result; detail = $_.Detail } })
    }
    [IO.File]::WriteAllText([IO.Path]::Combine($ReportDirectory, 'gpu-preparation-evidence.json'), (ConvertTo-Json -InputObject $evidence -Depth 8), [Text.UTF8Encoding]::new($false))
}
$results.ToArray()
Write-Line "Summary: $summary."
if ($failed.Count -gt 0) { exit 1 }
exit 0
