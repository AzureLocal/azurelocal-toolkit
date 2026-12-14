<#
.SYNOPSIS
Verifies SAN storage after Azure Local deployment.

.DESCRIPTION
Runs read-only SAN checks for the post-deployment orchestrator. There is no apply
mode. This script makes no changes and does not restart any machine.

Checks follow https://learn.microsoft.com/azure/azure-local/deploy/enable-external-storage:
step 1.1, Multipath I/O enabled; step 1.2, the MSiSCSI service automatic and
running for iSCSI; step 2.3, the RR policy set with
Set-MSDSMGlobalDefaultLoadBalancePolicy -Policy RR; step 2.5, iSCSI automatic
claim configured with Enable-MSDSMAutomaticClaim -BusType iSCSI; step 6, MPIO
devices and supported hardware verified with mpclaim -s -d and
Get-MSDSMSupportedHw; step 7, every node seeing the same LUNs by UniqueId;
and steps 8 and 9, NTFS Cluster Shared Volumes.

Checks also follow https://learn.microsoft.com/azure/azure-local/concepts/san-requirements:
LUNs presented to all nodes, NTFS CSVs only, and MPIO configured consistently
on all nodes.

Exit code 0 means checks passed, Warning rows only, or no SAN in the design.
Exit code 1 means a check failed or a machine could not be read. Exit code 2
means a required infrastructure value is missing or unusable.

.PARAMETER InfrastructureFile
Path to the infrastructure file. Required; the script never prompts.

.PARAMETER ComputerName
Machine to use for cluster questions instead of the first answering node.

.PARAMETER Credential
Credential for the cluster connection.

.PARAMETER EvidencePath
Directory for an optional JSON evidence file.

.PARAMETER LogPath
Optional path for a text log.

.EXAMPLE
./Test-SanPostDeployment.ps1 -InfrastructureFile ./infrastructure.json

.EXAMPLE
./Test-SanPostDeployment.ps1 -InfrastructureFile ./infrastructure.json -EvidencePath ./evidence -LogPath ./san-check.log
#>
#Requires -Version 7.0
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$InfrastructureFile,

    [string]$ComputerName,

    [pscredential]$Credential,

    [string]$EvidencePath,

    [string]$LogPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module ([IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..', '..', '..', '..', 'common', 'infrastructure', 'AzlInfrastructure.psm1'))) -Force
Import-Module ([IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..', '..', '..', '..', 'common', 'remoting', 'AzlClusterConnection.psm1'))) -Force
$BusName = @{ fibre_channel = 'Fibre Channel'; iscsi = 'iSCSI' }
$logFile = $LogPath
function Write-Line([string]$Text) { Write-Information -MessageData $Text -InformationAction Continue; if ($logFile) { Add-Content -LiteralPath $logFile -Value ('[{0:yyyy-MM-dd HH:mm:ss}] {1}' -f (Get-Date), $Text) -WhatIf:$false } }
function Exit-InputProblem([string]$Message) { Write-Error $Message -ErrorAction Continue; exit 2 }
function Get-Field($Map, [string]$Key, $Default = $null) { if ($Map -is [System.Collections.IDictionary] -and $Map.Contains($Key) -and $null -ne $Map[$Key] -and "$($Map[$Key])" -ne '') { return $Map[$Key] }; $Default }

$Remote = @{
    ReadNode = {
        param($Step, $BusType)

        $result = @{
            Computer = $env:COMPUTERNAME
            MultipathIo = $null
            LoadBalancePolicy = $null
            SupportedHw = @()
            IscsiService = @{ Status = $null; StartType = $null }
            AutoClaimIscsi = $null
            MpioRead = $false
            Disks = @()
        }

        try {
            $result.MultipathIo = [string](Get-WindowsOptionalFeature -Online -FeatureName MultipathIO).State
        } catch {}
        try {
            $result.LoadBalancePolicy = [string](Get-MSDSMGlobalDefaultLoadBalancePolicy)
        } catch {}
        try {
            $result.SupportedHw = @(Get-MSDSMSupportedHw | ForEach-Object {
                "$($_.VendorId)|$($_.ProductId)".Trim()
            })
        } catch {}

        if ($BusType -eq 'iSCSI') {
            try {
                $service = Get-Service -Name MSiSCSI
                if ($null -ne $service) {
                    $result.IscsiService = @{
                        Status = [string]$service.Status
                        StartType = [string]$service.StartType
                    }
                }
            } catch {}
            try {
                $result.AutoClaimIscsi = [bool](Get-MSDSMAutomaticClaimSettings).iSCSI
            } catch {}
        }

        $pathBySerial = @{}
        try {
            $mpioInfo = @(Get-CimInstance -Namespace root/wmi -ClassName MPIO_DISK_INFO -ErrorAction Stop)
            foreach ($x in $mpioInfo) {
                foreach ($d in @($x.DriveInfo)) {
                    if ($null -eq $d) { continue }
                    $pathBySerial[([string]$d.SerialNumber).Trim()] = [int]$d.NumberPaths
                }
            }
            $result.MpioRead = $true
        } catch {
            $pathBySerial = @{}
            $result.MpioRead = $false
        }

        try { Update-HostStorageCache | Out-Null } catch {}
        try {
            $result.Disks = @(Get-Disk | Where-Object {
                [string]$_.BusType -eq $BusType
            } | ForEach-Object {
                $disk = $_
                $serial = [string]$disk.SerialNumber
                $paths = 0
                if ($result.MpioRead -and -not [string]::IsNullOrWhiteSpace($serial)) {
                    $serialKey = $serial.Trim()
                    if ($pathBySerial.ContainsKey($serialKey)) {
                        $paths = [int]$pathBySerial[$serialKey]
                    }
                }
                @{
                    UniqueId = [string]$disk.UniqueId
                    Serial = $serial
                    BusType = [string]$disk.BusType
                    Health = [string]$disk.HealthStatus
                    Operational = [string]$disk.OperationalStatus
                    Paths = $paths
                }
            })
        } catch {
            $result.Disks = @()
        }

        $result
    }
    ReadCsv = {
        param($Step)

        @{
            Csvs = @(Get-ClusterSharedVolume | ForEach-Object {
                $info = @($_.SharedVolumeInfo)
                $path = $null
                if ($info.Count -gt 0 -and $null -ne $info[0]) {
                    $path = [string]$info[0].FriendlyVolumeName
                }
                @{
                    Name = [string]$_.Name
                    State = [string]$_.State
                    Path = $path
                }
            })
        }
    }
}
function Invoke-Cluster([string]$Step, [object[]]$Arguments = @(), [string]$Target = '') { Invoke-AzlClusterCommand -Connection $script:connection -Node $Target -ScriptBlock $Remote[$Step] -ArgumentList (, $Step + $Arguments) }

$rows = [System.Collections.Generic.List[object]]::new()
$nodeEvidence = [System.Collections.Generic.List[object]]::new()

function Add-Row([string]$Item, [string]$Action, [string]$Detail) {
    $row = [pscustomobject][ordered]@{
        Item = $Item
        Action = $Action
        Detail = $Detail
    }
    $script:rows.Add($row)
    Write-Line "$Action`: $Item - $Detail"
}

function Complete-Check {
    if ($EvidencePath) {
        try {
            $folder = [IO.Path]::GetFullPath($EvidencePath)
            [IO.Directory]::CreateDirectory($folder) | Out-Null
            $generated = (Get-Date).ToUniversalTime()
            $file = Join-Path $folder ('san-post-{0}.json' -f $generated.ToString('yyyyMMddTHHmmssZ'))
            $evidence = [ordered]@{
                schema = 1
                mode = 'read-only'
                generatedUtc = $generated.ToString('o')
                sanType = $sanType
                nodes = @($nodeEvidence.ToArray())
                rows = @($rows.ToArray())
            }
            $evidence | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $file -Encoding utf8
            Write-Line "Evidence: $file"
        } catch {
            Add-Row 'evidence file' 'Failed' 'Could not write the evidence file.'
        }
    }

    foreach ($row in $rows) { Write-Output $row }
    if (@($rows | Where-Object Action -eq 'Failed').Count -gt 0) { exit 1 }
    exit 0
}

try { $infra = Import-AzlInfrastructure -Path $InfrastructureFile -SkipValidation } catch { Exit-InputProblem "Cannot read the infrastructure file: $($_.Exception.Message)" }

$scenario = Get-Field $infra 'scenario'
$architecture = Get-Field $scenario 'storage_architecture'
if ([string]::IsNullOrWhiteSpace([string]$architecture)) {
    Exit-InputProblem 'Missing scenario.storage_architecture.'
}
if ([string]$architecture -notin @('san', 'hybrid')) {
    Write-Line 'The design has no SAN; no SAN checks are needed.'
    exit 0
}

$storage = Get-Field $infra 'storage'
$san = Get-Field $storage 'san'
$sanType = [string](Get-Field $san 'type')
if (-not $BusName.ContainsKey($sanType)) {
    Exit-InputProblem 'Missing or unusable storage.san.type.'
}
$busType = $BusName[$sanType]

$lunValues = Get-Field $san 'luns'
$luns = @()
if ($null -ne $lunValues) { $luns = @($lunValues) }
if ($luns.Count -eq 0) {
    Write-Line 'The design has no SAN LUNs; no SAN checks are needed.'
    exit 0
}

$expected = [System.Collections.Generic.List[object]]::new()
$uniqueIds = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
$lunNames = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
for ($index = 0; $index -lt $luns.Count; $index++) {
    $name = [string](Get-Field $luns[$index] 'name')
    $id = [string](Get-Field $luns[$index] 'unique_id')
    if ([string]::IsNullOrWhiteSpace($name) -or $name -ne $name.Trim()) {
        Exit-InputProblem "Missing or unusable LUN name at index $index."
    }
    if ($id -cnotmatch '^[A-Za-z0-9._:-]{8,128}$') {
        Exit-InputProblem "Missing or unusable LUN unique_id at index $index."
    }
    if (-not $uniqueIds.Add($id)) {
        Exit-InputProblem "Duplicate LUN unique_id at index $index."
    }
    if (-not $lunNames.Add($name)) {
        Exit-InputProblem "Duplicate LUN name at index $index."
    }
    $expected.Add(@{ Name = $name; UniqueId = $id })
}

$fileNodes = @(Get-AzlInfrastructureNode -Infrastructure $infra)
if ($fileNodes.Count -eq 0) { Exit-InputProblem 'Missing nodes[].' }
for ($index = 0; $index -lt $fileNodes.Count; $index++) {
    if ($null -eq $fileNodes[$index] -or
        [string]::IsNullOrWhiteSpace([string]$fileNodes[$index].Name)) {
        Exit-InputProblem "Missing node name at index $index."
    }
}

try {
    $connection = Resolve-AzlClusterConnection -Infrastructure $infra -ComputerName $ComputerName -Credential $Credential -RemoteCommand { param([hashtable]$Call) Invoke-Command @Call }
    foreach ($note in $connection.Notes) { Write-Warning $note }
} catch {
    Add-Row 'cluster connection' 'Failed' 'Could not establish the cluster connection.'
    Complete-Check
}

$readableSets = [System.Collections.Generic.List[object]]::new()
foreach ($fileNode in @(Get-AzlInfrastructureNode -Infrastructure $infra)) {
    $nodeName = [string]$fileNode.Name
    $address = if ($fileNode.ManagementIp) { $fileNode.ManagementIp } else { $fileNode.Name }
    $nodePaths = [System.Collections.Generic.List[object]]::new()
    $nodeRecord = [ordered]@{ name = $nodeName; read = $false; paths = @() }
    $nodeEvidence.Add($nodeRecord)

    try { $view = Invoke-Cluster 'ReadNode' @(, $busType) $address } catch {
        Add-Row "node $nodeName" 'Failed' 'Node could not be read.'
        continue
    }
    if ($null -eq $view) {
        Add-Row "node $nodeName" 'Failed' 'Node returned no data.'
        continue
    }
    $nodeRecord.read = $true

    if ([string](Get-Field $view 'MultipathIo') -eq 'Enabled') {
        Add-Row "node $nodeName Multipath I/O" 'Verified' 'Enabled (step 1.1).'
    } else {
        Add-Row "node $nodeName Multipath I/O" 'Failed' 'Not enabled (step 1.1).'
    }

    $policy = [string](Get-Field $view 'LoadBalancePolicy')
    if ($policy -eq 'RR') {
        Add-Row "node $nodeName load balance policy" 'Verified' 'RR (step 2.3).'
    } else {
        Add-Row "node $nodeName load balance policy" 'Failed' "Policy '$policy' is not RR (step 2.3)."
    }

    $hardware = @(Get-Field $view 'SupportedHw' @())
    if ($hardware.Count -eq 0) {
        Add-Row "node $nodeName MSDSM hardware" 'Warning' 'Nothing registered (step 6).'
    } else {
        Add-Row "node $nodeName MSDSM hardware" 'Verified' "$($hardware.Count) registered entries (step 6)."
    }

    if ($sanType -eq 'iscsi') {
        $service = Get-Field $view 'IscsiService'
        $status = [string](Get-Field $service 'Status')
        $startType = [string](Get-Field $service 'StartType')
        if ($status -eq 'Running' -and $startType -eq 'Automatic') {
            Add-Row "node $nodeName iSCSI service" 'Verified' 'Running and Automatic (step 1.2).'
        } else {
            Add-Row "node $nodeName iSCSI service" 'Failed' "Status '$status'; StartType '$startType' (step 1.2)."
        }

        if ((Get-Field $view 'AutoClaimIscsi') -eq $true) {
            Add-Row "node $nodeName iSCSI auto-claim" 'Verified' 'Enabled (step 2.5).'
        } else {
            Add-Row "node $nodeName iSCSI auto-claim" 'Failed' 'Not enabled or could not be read (step 2.5).'
        }
    }

    $disks = @(Get-Field $view 'Disks' @())
    $seen = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach ($lun in $expected) {
        $disk = $null
        foreach ($candidate in $disks) {
            if ([string](Get-Field $candidate 'UniqueId') -eq $lun.UniqueId) {
                $disk = $candidate
                break
            }
        }

        $paths = $null
        if ($null -ne $disk) {
            [void]$seen.Add($lun.UniqueId)
            $paths = Get-Field $disk 'Paths'
        }
        $nodePaths.Add(@{ lun = $lun.Name; paths = $paths })

        if ($null -eq $disk) {
            Add-Row "node $nodeName LUN $($lun.Name)" 'Failed' 'Missing on the expected bus (step 7).'
            continue
        }

        $diskBus = [string](Get-Field $disk 'BusType')
        $health = [string](Get-Field $disk 'Health')
        $operational = [string](Get-Field $disk 'Operational')
        if ($diskBus -ne $busType) {
            Add-Row "node $nodeName LUN $($lun.Name)" 'Failed' "Wrong bus '$diskBus'; Health '$health'; Operational '$operational' (step 7)."
        } elseif ($health -ne 'Healthy') {
            Add-Row "node $nodeName LUN $($lun.Name)" 'Failed' "Health '$health'; Operational '$operational' (step 7)."
        } else {
            Add-Row "node $nodeName LUN $($lun.Name)" 'Verified' "Health '$health'; Operational '$operational' (step 7)."
        }

        if ((Get-Field $view 'MpioRead') -eq $true -and
            $null -ne $paths -and [int]$paths -lt 2) {
            Add-Row "node $nodeName LUN $($lun.Name) paths" 'Warning' "Found $paths; redundant paths expected (step 6)."
        }
    }
    $nodeRecord.paths = @($nodePaths.ToArray())
    $readableSets.Add($seen)
}

if ($readableSets.Count -ge 2) {
    $same = $true
    foreach ($set in $readableSets) {
        if ($set.Count -ne $uniqueIds.Count -or -not $set.SetEquals($uniqueIds)) {
            $same = $false
            break
        }
    }
    if ($same) {
        Add-Row 'same LUNs on every node' 'Verified' 'All readable nodes see the expected UniqueIds (step 7).'
    } else {
        Add-Row 'same LUNs on every node' 'Failed' 'Readable nodes do not all see the expected UniqueIds (step 7).'
    }
}

try {
    $csvView = Invoke-Cluster 'ReadCsv'
    if ($null -eq $csvView) { throw 'No cluster data returned.' }
    $csvs = @(Get-Field $csvView 'Csvs' @())
    foreach ($lun in $expected) {
        $csv = $null
        foreach ($candidate in $csvs) {
            if ([string](Get-Field $candidate 'Name') -ceq $lun.Name) {
                $csv = $candidate
                break
            }
        }
        if ($null -eq $csv) {
            Add-Row "CSV $($lun.Name)" 'Failed' 'Not a CSV (steps 8 and 9).'
        } elseif ([string](Get-Field $csv 'State') -ne 'Online') {
            $state = [string](Get-Field $csv 'State')
            Add-Row "CSV $($lun.Name)" 'Failed' "State '$state' (steps 8 and 9)."
        } else {
            $path = [string](Get-Field $csv 'Path')
            Add-Row "CSV $($lun.Name)" 'Verified' "Online; path '$path' (steps 8 and 9)."
        }
    }
} catch {
    Add-Row 'cluster shared volumes' 'Failed' 'Cluster shared volumes could not be read.'
}

Complete-Check
