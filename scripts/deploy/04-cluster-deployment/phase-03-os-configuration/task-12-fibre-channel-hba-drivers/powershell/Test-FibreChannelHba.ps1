<#
.SYNOPSIS
Checks Fibre Channel HBA models, drivers, and firmware on cluster nodes.

.DESCRIPTION
Performs a read-only check. It installs, changes, and restarts nothing. The
only optional output files are the evidence JSON and, if requested, a log.

https://learn.microsoft.com/azure/azure-local/deploy/enable-external-storage
lists Fibre Channel HBAs (Windows Server 2025 certified HBA and driver)
installed on all cluster nodes as a prerequisite. Its iSCSI prerequisite
ties NIC firmware and drivers to the Azure Local hardware catalog.
https://learn.microsoft.com/azure/azure-local/concepts/san-requirements
says all cluster nodes must have identical HBA configuration and zoning.

A script cannot look up Microsoft's certification of an HBA and driver.
This script checks that the HBAs named in the infrastructure file are
present, checks driver signatures, and compares reported driver and
firmware versions across nodes. It prints those versions for comparison
with the hardware vendor's list. The file has no required driver or
firmware version, so that comparison is always a Warning, never a pass.
Zoning is not checked.

Exit code 0 means all checks passed or there is no Fibre Channel HBA to
check; Warning rows are allowed. Exit code 1 means a check failed or a
node could not be read. Exit code 2 means a file value is missing or
unusable.

.PARAMETER InfrastructureFile
Path to the infrastructure file. Required.

.PARAMETER Credential
Optional credential for the cluster connection.

.PARAMETER EvidencePath
Optional folder for evidence JSON. Must be outside the repository.

.PARAMETER LogPath
Optional path for a log of status lines.

.EXAMPLE
./Test-FibreChannelHba.ps1 -InfrastructureFile ./infrastructure.json

.EXAMPLE
./Test-FibreChannelHba.ps1 -InfrastructureFile ./infrastructure.json -EvidencePath /tmp/fc-evidence
#>
#Requires -Version 7.0
[CmdletBinding()]
param(
    [Parameter(Mandatory)]
    [string]$InfrastructureFile,
    [pscredential]$Credential,
    [string]$EvidencePath,
    [string]$LogPath
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module ([IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..', '..', '..', '..', 'common', 'infrastructure', 'AzlInfrastructure.psm1'))) -Force
Import-Module ([IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..', '..', '..', '..', 'common', 'remoting', 'AzlClusterConnection.psm1'))) -Force
$logFile = $LogPath
function Write-Line([string]$Text) {
    Write-Information -MessageData $Text -InformationAction Continue
    if ($logFile) { Add-Content -LiteralPath $logFile -Value ('[{0:yyyy-MM-dd HH:mm:ss}] {1}' -f (Get-Date), $Text) -WhatIf:$false }
}
function Exit-InputProblem([string]$Message) { Write-Error $Message -ErrorAction Continue; exit 2 }
function Get-Field($Map, [string]$Key, $Default = $null) {
    if ($Map -is [System.Collections.IDictionary] -and $Map.Contains($Key) -and $null -ne $Map[$Key] -and "$($Map[$Key])" -ne '') { return $Map[$Key] }
    $Default
}

$rows = [System.Collections.Generic.List[object]]::new()
function Add-Row([string]$Item, [string]$Action, [string]$Detail) {
    $row = [pscustomobject][ordered]@{ Item = $Item; Action = $Action; Detail = $Detail }
    $script:rows.Add($row)
    Write-Line ('[{0}] {1}: {2}' -f $Action, $Item, $Detail)
}

$Remote = @{
    ReadHbas = {
        param($Step)
        $adapters = @()
        $drivers = @()
        $readError = ''
        $driversReadError = ''
        try {
            $adapters = @(Get-CimInstance -Namespace root/wmi -ClassName MSFC_FCAdapterHBAAttributes |
                ForEach-Object {
                    @{
                        Manufacturer     = [string]$_.Manufacturer
                        Model            = [string]$_.Model
                        ModelDescription = [string]$_.ModelDescription
                        DriverName       = [string]$_.DriverName
                        DriverVersion    = [string]$_.DriverVersion
                        FirmwareVersion  = [string]$_.FirmwareVersion
                    }
                })
        } catch {
            $adapters = @()
            $readError = $_.Exception.Message
        }
        try {
            $drivers = @(Get-CimInstance -ClassName Win32_PnPSignedDriver |
                Where-Object { $_.DeviceClass -eq 'SCSIADAPTER' } |
                ForEach-Object {
                    @{
                        DeviceName    = [string]$_.DeviceName
                        ProviderName  = [string]$_.DriverProviderName
                        DriverVersion = [string]$_.DriverVersion
                        IsSigned      = [bool]$_.IsSigned
                        Signer        = [string]$_.Signer
                    }
                })
        } catch {
            $drivers = @()
            $driversReadError = $_.Exception.Message
        }
        @{
            Computer         = [string]$env:COMPUTERNAME
            Adapters         = $adapters
            Drivers          = $drivers
            ReadError        = $readError
            DriversReadError = $driversReadError
        }
    }
}
function Invoke-Cluster([string]$Step, [object[]]$Arguments = @(), [string]$Target = '') {
    Invoke-AzlClusterCommand -Connection $script:connection -Node $Target -ScriptBlock $Remote[$Step] -ArgumentList (, $Step + $Arguments)
}

try { $infra = Import-AzlInfrastructure -Path $InfrastructureFile -SkipValidation } catch { Exit-InputProblem "Cannot read the infrastructure file: $($_.Exception.Message)" }
try {
    $architectureValue = Get-AzlInfrastructureValue -Infrastructure $infra -Path 'scenario.storage_architecture'
    $v = ([string]$architectureValue).Trim().ToLowerInvariant()
} catch { Exit-InputProblem "Cannot read scenario.storage_architecture: $($_.Exception.Message)" }
if (-not $v) { Exit-InputProblem 'Missing scenario.storage_architecture.' }
if ($v -notin @('san', 'hybrid')) {
    Write-Line 'The design has no Fibre Channel HBA to check.'
    exit 0
}
try {
    $san = Get-AzlInfrastructureValue -Infrastructure $infra -Path 'storage.san'
} catch { Exit-InputProblem "Cannot read storage.san: $($_.Exception.Message)" }
$sanType = ([string](Get-Field $san 'type')).Trim().ToLowerInvariant()
if ($sanType -eq 'iscsi') {
    Write-Line 'iSCSI uses Ethernet adapters; Learn ties their firmware and drivers to the Azure Local hardware catalog. This script checks Fibre Channel HBAs only.'
    exit 0
}
if ($sanType -ne 'fibre_channel') {
    Exit-InputProblem 'storage.san.type must be fibre_channel or iscsi.'
}

try { $fileNodes = @(Get-AzlInfrastructureNode -Infrastructure $infra) } catch { Exit-InputProblem "Cannot read nodes: $($_.Exception.Message)" }
if ($fileNodes.Count -eq 0) { Exit-InputProblem 'Missing nodes[].' }

$nodePlans = [System.Collections.Generic.List[object]]::new()
for ($i = 0; $i -lt $fileNodes.Count; $i++) {
    $fileNode = $fileNodes[$i]
    if ($null -eq $fileNode) { Exit-InputProblem "nodes[$i] is empty." }
    $nodeName = ([string]$fileNode.Name).Trim()
    if (-not $nodeName) { Exit-InputProblem "nodes[$i].name is missing." }
    $address = if ($fileNode.ManagementIp) { [string]$fileNode.ManagementIp } else { $nodeName }
    $nodeEntry = $fileNode.Node
    $nodeSan = Get-Field $nodeEntry 'san'
    $hbaValues = $null
    if ($nodeSan -is [System.Collections.IDictionary] -and $nodeSan.Contains('hbas')) {
        $hbaValues = $nodeSan['hbas']
    }
    if ($null -eq $hbaValues -or $hbaValues -is [string] -or $hbaValues -is [System.Collections.IDictionary]) {
        Exit-InputProblem "nodes[$i].san.hbas must be a list."
    }
    $hbas = @($hbaValues)
    $fcHbas = [System.Collections.Generic.List[object]]::new()
    for ($j = 0; $j -lt $hbas.Count; $j++) {
        $hba = $hbas[$j]
        if ($hba -isnot [System.Collections.IDictionary]) {
            Exit-InputProblem "nodes[$i].san.hbas[$j] must be an HBA entry."
        }
        $type = ([string](Get-Field $hba 'type' 'fibre_channel')).Trim().ToLowerInvariant()
        if ($type -notin @('fibre_channel', 'iscsi_offload')) {
            Exit-InputProblem "nodes[$i].san.hbas[$j].type is not usable."
        }
        if ($type -eq 'iscsi_offload') { continue }
        $slotValue = Get-Field $hba 'slot'
        $modelValue = Get-Field $hba 'model'
        if ($slotValue -isnot [string] -or -not $slotValue.Trim()) {
            Exit-InputProblem "nodes[$i].san.hbas[$j].slot must be a nonempty string."
        }
        if ($null -ne $modelValue -and $modelValue -isnot [string]) {
            Exit-InputProblem "nodes[$i].san.hbas[$j].model must be a string."
        }
        $fcHbas.Add([pscustomobject]@{
            Slot  = $slotValue.Trim()
            Model = ([string]$modelValue).Trim()
        })
    }
    if ($fcHbas.Count -eq 0) {
        Exit-InputProblem "nodes[$i] ($nodeName) names no Fibre Channel HBA; Learn requires HBAs on all cluster nodes."
    }
    $nodePlans.Add([pscustomobject]@{
        Name    = $nodeName
        Address = $address
        Hbas    = @($fcHbas.ToArray())
    })
}

$evidenceFolder = ''
if ($EvidencePath) {
    try {
        $evidenceFolder = [IO.Path]::GetFullPath($EvidencePath, (Get-Location).ProviderPath)
        $repositoryRoot = [IO.Path]::GetFullPath(
            [IO.Path]::Combine($PSScriptRoot, '..', '..', '..', '..', '..', '..'))
        $relative = [IO.Path]::GetRelativePath($repositoryRoot, $evidenceFolder)
        if ($relative -eq '.' -or
            ($relative -ne '..' -and
             -not $relative.StartsWith("..$([IO.Path]::DirectorySeparatorChar)", [StringComparison]::Ordinal) -and
             -not [IO.Path]::IsPathRooted($relative))) {
            Exit-InputProblem 'EvidencePath must be outside the repository.'
        }
    } catch {
        Exit-InputProblem "EvidencePath is not usable: $($_.Exception.Message)"
    }
}

$nodeResults = [System.Collections.Generic.List[object]]::new()
$connection = $null
try {
    $connection = Resolve-AzlClusterConnection -Infrastructure $infra -Credential $Credential -RemoteCommand { param([hashtable]$Call) Invoke-Command @Call }
    foreach ($note in $connection.Notes) { Write-Warning $note }
} catch {
    $connectionError = $_.Exception.Message
    foreach ($plan in $nodePlans) {
        Add-Row "node $($plan.Name) HBAs" 'Failed' "Cannot establish cluster connection: $connectionError"
        $nodeResults.Add([pscustomobject]@{ Name = $plan.Name; Read = $false; Adapters = @() })
    }
}

if ($null -ne $connection) {
    foreach ($fileNode in $fileNodes) {
        $address = if ($fileNode.ManagementIp) { $fileNode.ManagementIp } else { $fileNode.Name }
        $plan = @($nodePlans | Where-Object { $_.Name -eq $fileNode.Name })[0]
        $nodeName = $plan.Name
        try { $view = Invoke-Cluster 'ReadHbas' @() $address } catch {
            Add-Row "node $nodeName HBAs" 'Failed' "Cannot read node: $($_.Exception.Message)"
            $nodeResults.Add([pscustomobject]@{ Name = $nodeName; Read = $false; Adapters = @() })
            continue
        }

        if ($null -eq $view) {
            Add-Row "node $nodeName HBAs" 'Failed' 'The node returned no HBA data.'
            $nodeResults.Add([pscustomobject]@{ Name = $nodeName; Read = $false; Adapters = @() })
            continue
        }
        $adapters = @($view.Adapters | Where-Object { $null -ne $_ })
        $drivers = @($view.Drivers | Where-Object { $null -ne $_ })
        $readError = [string]$view.ReadError
        $readable = -not $readError -and $adapters.Count -gt 0
        $nodeResults.Add([pscustomobject]@{
            Name     = $nodeName
            Read     = $readable
            Adapters = $adapters
        })

        if ($readError) {
            Add-Row "node $nodeName HBAs" 'Failed' "Cannot read Fibre Channel adapters: $readError"
        } elseif ($adapters.Count -eq 0) {
            Add-Row "node $nodeName HBAs" 'Failed' "Reported 0 Fibre Channel adapters; file lists $($plan.Hbas.Count)."
        } elseif ($adapters.Count -lt $plan.Hbas.Count) {
            Add-Row "node $nodeName HBAs" 'Failed' "Reported $($adapters.Count) Fibre Channel adapters; file lists $($plan.Hbas.Count)."
        } else {
            Add-Row "node $nodeName HBAs" 'Verified' "Reported $($adapters.Count) Fibre Channel adapters; file lists $($plan.Hbas.Count)."
        }

        foreach ($hba in $plan.Hbas) {
            if (-not $hba.Model) {
                Add-Row "node $nodeName HBA model" 'Warning' "The file names no model for slot $($hba.Slot), so the model is not compared."
                continue
            }
            $found = $false
            foreach ($adapter in $adapters) {
                if (([string]$adapter.Model).IndexOf($hba.Model, [StringComparison]::OrdinalIgnoreCase) -ge 0 -or
                    ([string]$adapter.ModelDescription).IndexOf($hba.Model, [StringComparison]::OrdinalIgnoreCase) -ge 0) {
                    $found = $true
                    break
                }
            }
            if ($found) {
                Add-Row "node $nodeName HBA model" 'Verified' "Slot $($hba.Slot): reported model matches $($hba.Model)."
            } else {
                Add-Row "node $nodeName HBA model" 'Failed' "Slot $($hba.Slot): no reported adapter matches $($hba.Model)."
            }
        }

        foreach ($adapter in $adapters) {
            $version = [string]$adapter.DriverVersion
            $driverName = [string]$adapter.DriverName
            $driver = @($drivers | Where-Object { $_.DriverVersion -eq $version } | Select-Object -First 1)
            if ($driver.Count -eq 0) {
                $reason = if ([string]$view.DriversReadError) { [string]$view.DriversReadError } else { 'no matching SCSI adapter driver row' }
                Add-Row "node $nodeName HBA driver" 'Warning' "Driver $driverName, version $version, provider unknown: signature not readable ($reason)."
                continue
            }
            $provider = [string]$driver[0].ProviderName
            $detail = "Driver $driverName, version $version, provider $provider."
            if ($driver[0].IsSigned -ne $true) {
                Add-Row "node $nodeName HBA driver" 'Failed' "$detail Driver is not signed."
            } elseif ($provider -match '^\s*Microsoft(?:\s|$)') {
                Add-Row "node $nodeName HBA driver" 'Warning' "$detail Microsoft inbox driver; compare with the vendor's Windows Server 2025 certified HBA and driver list."
            } else {
                Add-Row "node $nodeName HBA driver" 'Verified' "$detail Driver is signed."
            }
        }
    }
}

$readableNodes = @($nodeResults | Where-Object { $_.Read })
if ($readableNodes.Count -ge 2) {
    $signatures = @($readableNodes | ForEach-Object {
        $values = @($_.Adapters | ForEach-Object {
            '{0}|{1}|{2}' -f ([string]$_.Model), ([string]$_.DriverVersion), ([string]$_.FirmwareVersion)
        } | Sort-Object)
        [pscustomobject]@{ Name = $_.Name; Value = ($values -join '; ') }
    })
    $different = @($signatures | Where-Object { $_.Value -cne $signatures[0].Value })
    $detail = (@($signatures | ForEach-Object { "$($_.Name): $($_.Value)" }) -join ' / ')
    if ($different.Count -eq 0) {
        Add-Row 'same HBA driver and firmware on every node' 'Verified' $detail
    } else {
        Add-Row 'same HBA driver and firmware on every node' 'Failed' $detail
    }
}

$versionDetails = @($nodeResults | ForEach-Object {
    $result = $_
    if (-not $result.Read) {
        "$($result.Name): not readable"
    } else {
        $entries = @($result.Adapters | ForEach-Object {
            "model $([string]$_.Model), driver version $([string]$_.DriverVersion), firmware version $([string]$_.FirmwareVersion)"
        })
        "$($result.Name): $($entries -join '; ')"
    }
})
Add-Row 'OEM driver and firmware version' 'Warning' "The infrastructure file names no required driver or firmware version. Compare these reported versions by hand with the hardware vendor's list for the Windows Server 2025 certified HBA and driver: $($versionDetails -join ' / ')"

$evidenceFailed = $false
if ($evidenceFolder) {
    try {
        [void](New-Item -ItemType Directory -Path $evidenceFolder -Force)
        $generated = [datetime]::UtcNow
        $evidenceNodes = @($nodeResults | ForEach-Object {
            $result = $_
            @{
                name     = $result.Name
                read     = $result.Read
                adapters = @($result.Adapters | ForEach-Object {
                    @{
                        model           = [string]$_.Model
                        driverName      = [string]$_.DriverName
                        driverVersion   = [string]$_.DriverVersion
                        firmwareVersion = [string]$_.FirmwareVersion
                    }
                })
            }
        })
        $evidence = @{
            schema       = 1
            mode         = 'read-only'
            generatedUtc = $generated.ToString('o')
            nodes        = $evidenceNodes
            rows         = @($rows.ToArray())
        }
        $evidenceFile = Join-Path $evidenceFolder ('fc-hba-{0}.json' -f $generated.ToString("yyyyMMdd'T'HHmmss'Z'"))
        $evidence | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $evidenceFile -Encoding utf8
        Write-Line "Evidence: $evidenceFile"
    } catch {
        Write-Error "Cannot write evidence: $($_.Exception.Message)" -ErrorAction Continue
        $evidenceFailed = $true
    }
}

foreach ($row in $rows) { Write-Output $row }
if ($evidenceFailed -or @($rows | Where-Object { $_.Action -eq 'Failed' }).Count -gt 0) { exit 1 }
exit 0
