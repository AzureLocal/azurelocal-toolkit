<#
.SYNOPSIS
Checks the SAN visibility window on every Azure Local node.

.DESCRIPTION
Produces plan-only evidence. This script does not configure disks, HBAs, zoning,
MPIO, or cluster storage. Discovery refreshes the host storage cache with
Update-HostStorageCache; the only optional file outputs are the evidence JSON
and the log file.

Azure Local external storage guidance says to run the Step 7 "Verify SAN Disks"
check on every node and compare UniqueId values: all nodes must see the same
set of LUNs, disk numbers can vary, and UniqueId is authoritative. Its
troubleshooting guidance recommends Update-HostStorageCache. Its prerequisite
note says not to zone FC HBA WWNs until after Azure Local deployment to avoid
deployment confusion from FC LUNs:
https://learn.microsoft.com/azure/azure-local/deploy/enable-external-storage

The SAN requirements call for LUNs to be presented to all nodes, not partially
presented, with identical HBA configuration and consistent MPIO:
https://learn.microsoft.com/azure/azure-local/concepts/san-requirements

Visible mode checks each configured LUN by UniqueId. Hidden mode checks that no
disk on the configured SAN bus is visible. Exit code 0 means the expectation
holds, or the design has no SAN; 1 means a check failed or a node could not be
read; 2 means required infrastructure input is missing or unusable.

.PARAMETER InfrastructureFile
Path to the infrastructure file. Required.

.PARAMETER Expect
Visibility window to check: Visible or Hidden. Defaults to Visible.

.PARAMETER Credential
Optional credential passed to the cluster connection resolver.

.PARAMETER EvidencePath
Optional folder outside the repository for a plan-only evidence JSON file.

.PARAMETER LogPath
Optional. Also append the progress lines to this file. Keep it out of the repository.

.EXAMPLE
./Test-SanVisibility.ps1 -InfrastructureFile ./infrastructure.yaml -Expect Visible

.EXAMPLE
./Test-SanVisibility.ps1 -InfrastructureFile ./infrastructure.yaml -Expect Hidden -EvidencePath ./evidence
#>
#Requires -Version 7.0
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$InfrastructureFile,

    [ValidateSet('Visible', 'Hidden')]
    [string]$Expect = 'Visible',

    [pscredential]$Credential,

    [string]$EvidencePath,

    [string]$LogPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module ([IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..', '..', '..', '..', 'common', 'infrastructure', 'AzlInfrastructure.psm1'))) -Force
Import-Module ([IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..', '..', '..', '..', 'common', 'remoting', 'AzlClusterConnection.psm1'))) -Force
$BusName = @{ fibre_channel = 'Fibre Channel'; iscsi = 'iSCSI' }   # Get-Disk BusType, as Learn lists it

# Progress lines are appended to LogPath when given; keep the log out of the repository.
$logFile = $LogPath
function Write-Line([string]$Text) {
    Write-Information -MessageData $Text -InformationAction Continue
    if ($logFile) { Add-Content -LiteralPath $logFile -Value ('[{0:yyyy-MM-dd HH:mm:ss}] {1}' -f (Get-Date), $Text) -WhatIf:$false }
}
function Exit-InputProblem([string]$Message) { Write-Error $Message -ErrorAction Continue; exit 2 }
function Exit-Failed([string]$Message) { Write-Error $Message -ErrorAction Continue; exit 1 }
function Get-Field($Map, [string]$Key, $Default = $null) {
    if ($Map -is [System.Collections.IDictionary] -and $Map.Contains($Key) -and $null -ne $Map[$Key] -and "$($Map[$Key])" -ne '') { return $Map[$Key] }
    $Default
}

$Remote = @{
    ReadSanDisks = {
        param($Step, $BusTypes)

        Update-HostStorageCache -ErrorAction Stop
        $paths = @{}; $mpioRead = $false
        try {
            foreach ($d in @((Get-CimInstance -Namespace root/wmi -ClassName MPIO_DISK_INFO -ErrorAction Stop).DriveInfo)) {
                $paths[([string]$d.SerialNumber).Trim()] = [int]$d.NumberPaths
            }
            $mpioRead = $true
        } catch { $paths = @{} }

        # Include both SAN buses so a configured UniqueId on the wrong bus
        # can be distinguished from a missing disk.
        $allowed = @($BusTypes) + @('Fibre Channel', 'iSCSI')
        $disks = @(Get-Disk -ErrorAction Stop |
            Where-Object { $allowed -contains ([string]$_.BusType) } |
            ForEach-Object {
                $serial = ([string]$_.SerialNumber).Trim()
                $lun = -1
                if (([string]$_.Location) -match 'L(\d+)\)?$') {
                    $lun = [int]$Matches[1]
                }
                @{
                    UniqueId = ([string]$_.UniqueId).Trim()
                    Serial   = $serial
                    BusType  = [string]$_.BusType
                    Size     = [long]$_.Size
                    Lun      = $lun
                    Paths    = if ($paths.ContainsKey($serial)) { $paths[$serial] } else { 0 }
                }
            })
        @{
            Computer = $env:COMPUTERNAME
            MpioRead = $mpioRead
            Disks    = $disks
        }
    }
}
function Invoke-Cluster([string]$Step, [object[]]$Arguments = @(), [string]$Target = '') {
    Invoke-AzlClusterCommand -Connection $script:connection -Node $Target -ScriptBlock $Remote[$Step] -ArgumentList (, $Step + $Arguments)
}

$script:rows = [System.Collections.Generic.List[object]]::new()
function Add-Row([string]$Item, [string]$Action, [string]$Detail = '') {
    $script:rows.Add([pscustomobject][ordered]@{
        Item   = $Item
        Action = $Action
        Detail = $Detail
    })
    $tag = if ($Action -in @('Failed', 'Missing', 'StillVisible')) {
        '[failed] '
    } elseif ($Action -eq 'Warning') {
        '[warning]'
    } else {
        '[ok]     '
    }
    Write-Line "$tag $Item : $Action - $Detail"
}

try { $infra = Import-AzlInfrastructure -Path $InfrastructureFile -SkipValidation }
catch { Exit-InputProblem "Cannot read the infrastructure file: $($_.Exception.Message)" }

try {
    $architecture = ([string](Get-AzlInfrastructureValue -Infrastructure $infra -Path 'scenario.storage_architecture')).Trim().ToLowerInvariant()
} catch {
    Exit-InputProblem "Cannot read scenario.storage_architecture: $($_.Exception.Message)"
}
if (-not $architecture) { Exit-InputProblem 'scenario.storage_architecture is missing.' }
if ($architecture -notin @('san', 'hybrid')) {
    Write-Line 'The design has no SAN visibility check; nothing to do.'
    exit 0
}

try {
    $san = Get-AzlInfrastructureValue -Infrastructure $infra -Path 'storage.san'
    $fileNodes = @(Get-AzlInfrastructureNode -Infrastructure $infra)
} catch {
    Exit-InputProblem "Cannot read SAN or node configuration: $($_.Exception.Message)"
}
if ($null -eq $san) { Exit-InputProblem 'storage.san is missing.' }
$sanType = ([string](Get-Field $san 'type')).Trim().ToLowerInvariant()
if (-not $BusName.ContainsKey($sanType)) {
    Exit-InputProblem 'storage.san.type must be fibre_channel or iscsi.'
}
$busType = $BusName[$sanType]
if ($fileNodes.Count -eq 0) { Exit-InputProblem 'nodes[] must not be empty.' }

$nodes = @(
    for ($i = 0; $i -lt $fileNodes.Count; $i++) {
        $fileNode = $fileNodes[$i]
        $name = ([string]$fileNode.Name).Trim()
        if (-not $name) { Exit-InputProblem "nodes[$i].name is missing." }
        $address = if ($fileNode.ManagementIp) { [string]$fileNode.ManagementIp } else { $name }
        [pscustomobject]@{ Name = $name; Address = $address }
    }
)

$lunList = @(@(Get-Field $san 'luns' @()) | Where-Object { $null -ne $_ })
$expectedLuns = @()
if ($Expect -eq 'Visible') {
    if ($lunList.Count -eq 0) {
        Exit-InputProblem 'storage.san.luns must not be empty in Visible mode.'
    }
    $uniqueIds = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    for ($i = 0; $i -lt $lunList.Count; $i++) {
        $lun = $lunList[$i]
        $name = ([string](Get-Field $lun 'name')).Trim()
        $uniqueId = ([string](Get-Field $lun 'unique_id')).Trim()
        if (-not $name -or $uniqueId -cnotmatch '^[A-Za-z0-9._:-]{8,128}$') {
            Exit-InputProblem "storage.san.luns[$i] needs a name and a usable unique_id."
        }
        if (-not $uniqueIds.Add($uniqueId)) {
            Exit-InputProblem "storage.san.luns[$i] has a duplicate unique_id."
        }

        $lunId = $null
        $rawLunId = Get-Field $lun 'lun_id'
        if ($null -ne $rawLunId) {
            $parsedLunId = 0
            if (-not [int]::TryParse(([string]$rawLunId).Trim(), [ref]$parsedLunId) -or $parsedLunId -lt 0) {
                Exit-InputProblem "storage.san.luns[$i].lun_id is not a non-negative integer."
            }
            $lunId = $parsedLunId
        }
        $expectedLuns += [pscustomobject]@{
            Name     = $name
            UniqueId = $uniqueId
            LunId    = $lunId
        }
    }
}

$script:connection = $null
$connectionFailure = ''
try {
    $script:connection = Resolve-AzlClusterConnection -Infrastructure $infra -Credential $Credential -RemoteCommand { param([hashtable]$Call) Invoke-Command @Call }
    foreach ($note in $connection.Notes) { Write-Warning $note }
} catch {
    $connectionFailure = $_.Exception.Message
}

$evidenceNodes = [System.Collections.Generic.List[object]]::new()
$readableSets = [System.Collections.Generic.List[object]]::new()
foreach ($node in $nodes) {
    $view = $null
    $readError = $connectionFailure
    if (-not $readError) {
        try { $view = Invoke-Cluster 'ReadSanDisks' @(, @($busType)) $node.Address }
        catch { $readError = $_.Exception.Message }
    }

    $nodeLuns = [System.Collections.Generic.List[object]]::new()
    if ($readError -or $null -eq $view) {
        if (-not $readError) { $readError = 'No disk data was returned.' }
        Add-Row "node $($node.Name)" 'Failed' $readError
        foreach ($lun in $expectedLuns) {
            $nodeLuns.Add([pscustomobject]@{
                name = $lun.Name; uniqueId = $lun.UniqueId; visible = $false; paths = 0
            })
        }
        $evidenceNodes.Add([pscustomobject]@{
            name = $node.Name; read = $false; mpioRead = $false
            disksSeen = 0; luns = @($nodeLuns.ToArray())
        })
        continue
    }

    $disks = @($view.Disks | Where-Object { $null -ne $_ })
    $sanDisks = @($disks | Where-Object { ([string]$_.BusType) -eq $busType })
    $mpioRead = [bool]$view.MpioRead

    if ($Expect -eq 'Hidden') {
        if ($sanDisks.Count -eq 0) {
            Add-Row "node $($node.Name)" 'Hidden' "No $busType disk is visible."
        } else {
            $seenIds = @($sanDisks | ForEach-Object { ([string]$_.UniqueId).Trim() })
            Add-Row "node $($node.Name)" 'StillVisible' "$($sanDisks.Count) $busType disk(s); UniqueIds: $($seenIds -join ', ')"
        }
    } else {
        $seenSet = [System.Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
        foreach ($lun in $expectedLuns) {
            $matchingDisks = @($disks | Where-Object { ([string]$_.UniqueId).Trim() -ieq $lun.UniqueId })
            $matchingDisk = @($matchingDisks | Where-Object { ([string]$_.BusType) -ieq $busType } | Select-Object -First 1)
            if ($matchingDisk.Count -eq 0 -and $matchingDisks.Count -gt 0) {
                $matchingDisk = @($matchingDisks[0])
            }
            $disk = if ($matchingDisk.Count -gt 0) { $matchingDisk[0] } else { $null }
            $visible = $null -ne $disk -and ([string]$disk.BusType) -eq $busType
            $paths = if ($null -ne $disk) { [int]$disk.Paths } else { 0 }
            if ($null -ne $disk) { [void]$seenSet.Add($lun.UniqueId) }
            $nodeLuns.Add([pscustomobject]@{
                name = $lun.Name; uniqueId = $lun.UniqueId
                visible = [bool]$visible; paths = $paths
            })

            $item = "node $($node.Name) LUN $($lun.Name)"
            if ($null -eq $disk) {
                Add-Row $item 'Missing' 'Present the LUN to this node, run Update-HostStorageCache, and check unique_id; partial presentation is not supported.'
            } elseif (-not $visible) {
                Add-Row $item 'Failed' "UniqueId was found on bus $($disk.BusType), not $busType."
            } elseif ($null -ne $lun.LunId -and [int]$disk.Lun -ge 0 -and [int]$disk.Lun -ne $lun.LunId) {
                Add-Row $item 'Failed' "Disk LUN number $($disk.Lun) differs from configured lun_id $($lun.LunId)."
            } else {
                $sizeGiB = [math]::Round(([double]$disk.Size / 1GB), 2)
                Add-Row $item 'Visible' "$busType; $sizeGiB GiB; $paths path(s)."
            }
            if ($visible -and $mpioRead -and $paths -lt 2) {
                Add-Row $item 'Warning' "Only $paths MPIO path(s) were reported; check redundant paths."
            }
        }
        $readableSets.Add($seenSet)
    }

    if (-not $mpioRead) {
        Add-Row "node $($node.Name)" 'Warning' 'MPIO path information could not be read.'
    }
    $evidenceNodes.Add([pscustomobject]@{
        name = $node.Name; read = $true; mpioRead = $mpioRead
        disksSeen = $sanDisks.Count; luns = @($nodeLuns.ToArray())
    })
}

if ($Expect -eq 'Visible') {
    $consistent = $true
    if ($readableSets.Count -gt 1) {
        for ($i = 1; $i -lt $readableSets.Count; $i++) {
            if (-not $readableSets[0].SetEquals($readableSets[$i])) {
                $consistent = $false
                break
            }
        }
    }
    if ($consistent) {
        Add-Row 'same LUNs on every node' 'Consistent' 'Readable nodes see identical sets of expected UniqueIds.'
    } else {
        Add-Row 'same LUNs on every node' 'Failed' 'Readable nodes do not see identical sets of expected UniqueIds.'
    }
}

if ($EvidencePath) {
    try {
        $folder = [IO.Path]::GetFullPath($EvidencePath)
        if (-not (Test-Path -LiteralPath $folder -PathType Container)) {
            [void](New-Item -ItemType Directory -Path $folder -Force)
        }
        $generatedUtc = (Get-Date).ToUniversalTime()
        $evidenceFile = Join-Path $folder ('san-visibility-{0}.json' -f $generatedUtc.ToString('yyyyMMddTHHmmssZ'))
        $evidence = [ordered]@{
            schema       = 1
            mode         = 'plan-only'
            expect       = $Expect
            sanType      = $sanType
            generatedUtc = $generatedUtc.ToString('o')
            nodes        = @($evidenceNodes.ToArray())
            rows         = @($rows.ToArray())
        }
        $evidence | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $evidenceFile -Encoding utf8
        Write-Line "Evidence: $evidenceFile"
    } catch {
        Exit-InputProblem "Cannot write evidence: $($_.Exception.Message)"
    }
}

$rows.ToArray()
if (@($rows | Where-Object { $_.Action -in @('Failed', 'Missing', 'StillVisible') }).Count -gt 0) { exit 1 }
exit 0
