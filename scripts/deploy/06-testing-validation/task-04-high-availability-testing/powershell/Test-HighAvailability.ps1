<#
.SYNOPSIS
    Validates high availability, live migration, and failover capabilities.

.DESCRIPTION
    Comprehensive HA validation including:
    - Cluster quorum configuration and witness health
    - Cluster Shared Volume availability
    - Live migration settings of each node
    - Live migration test that moves one VM to another node and back (only with -RunDisruptiveTests)
    - Node drain and failover test (only with -RunDisruptiveTests)
    - Azure Local update readiness (read only)
    - Generates validation report for customer handover

    By default this script is read only and changes nothing in the cluster. The tests that move or drain
    VMs are gated by -RunDisruptiveTests and by $PSCmdlet.ShouldProcess, so with -WhatIf the script only
    logs what it would do and calls no disruptive cmdlet.

    The live-migration test uses Move-ClusterVirtualMachineRole over remoting; this cmdlet cannot be run
    remotely without Credential Security Service Provider (CredSSP) authentication on the server computer,
    or the call fails.

    Values come only from infrastructure.yml (read through Import-AzlInfrastructure):
        cluster.name, nodes[] (the management addresses), identity.active_directory (the deployment user and its secret reference)
    Run it from the management host: every question is asked on a node over PowerShell remoting (scripts/common/remoting/AzlClusterConnection.psm1),
    so this host needs neither the failover clustering tools nor membership of the cluster's domain. The script asks nothing.

    Exit codes: 0 all checks passed; 1 any section reported FAIL or the cluster could not be reached; 2 cluster.name is missing or the file cannot be read.

.PARAMETER InfrastructureFile
    The master infrastructure.yml (schema 5). Only the keys listed in the description are read; the whole file is not validated here.

.PARAMETER ComputerName
    Optional. The machine to send the cluster questions to. Default: the first node of nodes[] that answers at its management address.

.PARAMETER Credential
    Optional. The account for the remoting sessions. Default: the deployment (LCM) user of the file, through the toolkit's secret resolver.

.PARAMETER OutputPath
    Path to save validation report. Default: .\logs\validation-reports\

.PARAMETER SkipMigrationTest
    Skips the live migration VM test. Live migration settings are still checked.

.PARAMETER RunDisruptiveTests
    Performs the tests that move a VM and drain a node. These require ShouldProcess approval and are skipped when -WhatIf is used.

.EXAMPLE
    .\Test-HighAvailability.ps1 -InfrastructureFile ./infrastructure.yml

.EXAMPLE
    .\Test-HighAvailability.ps1 -InfrastructureFile ./infrastructure.yml -RunDisruptiveTests

.EXAMPLE
    .\Test-HighAvailability.ps1 -InfrastructureFile ./infrastructure.yml -WhatIf -RunDisruptiveTests

.NOTES
    Author: AzureLocal Cloud Team Team
    Version: 1.0.0
    Stage: 06-cluster-testing-and-validation
    Task: task-04-high-availability-testing

.LINK
    https://learn.microsoft.com/en-us/powershell/module/failoverclusters/get-clusterquorum
.LINK
    https://learn.microsoft.com/en-us/powershell/module/failoverclusters/get-clustersharedvolume
.LINK
    https://learn.microsoft.com/en-us/powershell/module/failoverclusters/get-clusternode
.LINK
    https://learn.microsoft.com/en-us/powershell/module/failoverclusters/get-clustergroup
.LINK
    https://learn.microsoft.com/en-us/powershell/module/failoverclusters/get-clusterresource
.LINK
    https://learn.microsoft.com/en-us/powershell/module/failoverclusters/move-clustervirtualmachinerole
.LINK
    https://learn.microsoft.com/en-us/powershell/module/failoverclusters/suspend-clusternode
.LINK
    https://learn.microsoft.com/en-us/powershell/module/failoverclusters/resume-clusternode
.LINK
    https://learn.microsoft.com/en-us/powershell/module/hyper-v/get-vmhost
.LINK
    https://learn.microsoft.com/azure/azure-local/upgrade/install-enable-network-atc
.LINK
    https://learn.microsoft.com/azure/azure-local/update/update-best-practices
.LINK
    https://learn.microsoft.com/azure/azure-local/update/update-via-powershell-23h2
.LINK
    https://learn.microsoft.com/azure/azure-local/manage/troubleshoot-health-check-failures
#>

[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)]
    [string]$InfrastructureFile,

    [Parameter(Mandatory = $false)]
    [string]$OutputPath = ".\logs\validation-reports",

    [Parameter(Mandatory = $false)]
    [switch]$SkipMigrationTest,

    [Parameter(Mandatory = $false)]
    [switch]$RunDisruptiveTests,

    [Parameter(Mandatory = $false)]
    [string]$ComputerName,

    [Parameter(Mandatory = $false)]
    [pscredential]$Credential
)

#Requires -Version 7.0

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
Import-Module ([IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..', '..', '..', 'common', 'infrastructure', 'AzlInfrastructure.psm1'))) -Force
Import-Module ([IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..', '..', '..', 'common', 'remoting', 'AzlClusterConnection.psm1'))) -Force

# The questions, each run on a node of the cluster. They return plain values only (no live cluster objects cross the remoting boundary).
$Remote = @{
    Quorum     = {
        $q = Get-ClusterQuorum
        $r = $q.QuorumResource
        [pscustomobject]@{ QuorumType = [string]$q.QuorumType; WitnessName = $(if ($r) { [string]$r.Name } else { '' }); WitnessState = $(if ($r) { [string]$r.State } else { '' }) }
    }
    Csv        = {
        @(Get-ClusterSharedVolume | ForEach-Object {
                [pscustomobject]@{ Name = [string]$_.Name; State = [string]$_.State; FaultState = [string]$_.SharedVolumeInfo.FaultState; OwnerNode = [string]$_.OwnerNode.Name }
            })
    }
    Migration  = {
        $vmHost = Get-VMHost
        [pscustomobject]@{
            Enabled            = [bool]$vmHost.VirtualMachineMigrationEnabled
            AuthenticationType = [string]$vmHost.VirtualMachineMigrationAuthenticationType
            MaxMigrations      = [int]$vmHost.MaximumVirtualMachineMigrations
            PerformanceOption  = [string]$vmHost.VirtualMachineMigrationPerformanceOption
        }
    }
    FirstVm    = {
        # no Select-Object -First here: over remoting it stops the pipeline and the call fails with "The pipeline has been stopped" (seen on a live instance)
        $all = @(Get-ClusterResource | Where-Object { $_.ResourceType -eq 'Virtual Machine' })
        $vm = if ($all.Count -gt 0) { $all[0] } else { $null }
        if ($vm) { [pscustomobject]@{ Name = [string]$vm.Name; OwnerNode = [string]$vm.OwnerNode.Name } }
    }
    VmGroups   = {
        @(Get-ClusterGroup | Where-Object { $_.GroupType -eq 'VirtualMachine' } | ForEach-Object {
                [pscustomobject]@{ Name = [string]$_.Name; OwnerNode = [string]$_.OwnerNode.Name }
            })
    }
    MoveVm     = {
        # Move-ClusterVirtualMachineRole cannot be run remotely without Credential Security Service Provider (CredSSP) authentication on the server computer.
        # https://learn.microsoft.com/en-us/powershell/module/failoverclusters/move-clustervirtualmachinerole
        param($Name, $Node)
        Move-ClusterVirtualMachineRole -Name $Name -Node $Node -MigrationType Live -ErrorAction Stop
        (Get-ClusterGroup -Name $Name).OwnerNode.Name
    }
    SuspendDrain = {
        param($NodeName)
        Suspend-ClusterNode -Name $NodeName -Drain -Wait -ErrorAction Stop
        @(Get-ClusterGroup | Where-Object { $_.GroupType -eq 'VirtualMachine' } | ForEach-Object {
                [pscustomobject]@{ Name = [string]$_.Name; OwnerNode = [string]$_.OwnerNode.Name }
            })
    }
    ResumeNode = {
        param($NodeName)
        Resume-ClusterNode -Name $NodeName -ErrorAction Stop
        $remaining = 0
        for ($i = 0; $i -lt 60; $i++) {
            $jobs = @(Get-StorageJob)
            if ($jobs.Count -eq 0) { break }
            $remaining = $jobs.Count
            Start-Sleep -Seconds 30
        }
        [pscustomobject]@{ StorageJobsRemaining = [int]$remaining }
    }
    UpdateReadiness = {
        $env = Get-SolutionUpdateEnvironment
        $updates = @(Get-SolutionUpdate | ForEach-Object { [pscustomobject]@{ Version = [string]$_.Version; State = [string]$_.State; HealthState = [string]$_.HealthState } })
        [pscustomobject]@{
            CurrentVersion = [string]$env.CurrentVersion
            State          = [string]$env.State
            HealthState    = [string]$env.HealthState
            FailedChecks   = @($env.HealthCheckResult | Where-Object { $_.Status -ne 'SUCCESS' -and $_.Severity -ne 'INFORMATIONAL' } | ForEach-Object { [string]$_.Title })
            Updates        = $updates
        }
    }
    Nodes      = { @(Get-ClusterNode | ForEach-Object { [pscustomobject]@{ Name = [string]$_.Name; State = [string]$_.State; DrainStatus = [string]$_.DrainStatus } }) }
}

function Write-ValidationLog {
    param([string]$Message, [string]$Level = "INFO")
    $color = switch ($Level) {
        "INFO" { "White" }; "WARN" { "Yellow" }; "ERROR" { "Red" }; "SUCCESS" { "Green" }; "HEADER" { "Cyan" }
    }
    Write-Host "[$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')] [$Level] $Message" -ForegroundColor $color
}

#region Validation Functions

function Test-QuorumConfiguration {
    Write-ValidationLog "Validating quorum configuration..." -Level "HEADER"

    try {
        $quorum = Invoke-AzlClusterCommand -Connection $connection -ScriptBlock $Remote.Quorum
        Write-ValidationLog "  Quorum type: $($quorum.QuorumType)" -Level "INFO"

        $witnessOk = $false
        if ($quorum.WitnessName) {
            Write-ValidationLog "  Witness resource: $($quorum.WitnessName), State=$($quorum.WitnessState)" -Level $(if ($quorum.WitnessState -eq 'Online') { "SUCCESS" } else { "WARN" })
            $witnessOk = $quorum.WitnessState -eq 'Online'
        }
        else {
            Write-ValidationLog "  No quorum witness configured" -Level "WARN"
        }

        return [PSCustomObject]@{
            QuorumType   = [string]$quorum.QuorumType
            WitnessState = if ($quorum.WitnessName) { [string]$quorum.WitnessState } else { "None" }
            Status       = if ($witnessOk) { "PASS" } else { "WARN" }
        }
    }
    catch {
        Write-ValidationLog "  Quorum check failed - $_" -Level "ERROR"
        return [PSCustomObject]@{ QuorumType = "Error"; WitnessState = "Error"; Status = "FAIL" }
    }
}

function Test-CsvHealth {
    Write-ValidationLog "Validating Cluster Shared Volumes..." -Level "HEADER"
    $results = @()

    try {
        $csvs = @(Invoke-AzlClusterCommand -Connection $connection -ScriptBlock $Remote.Csv)

        foreach ($csv in $csvs) {
            $ok = ($csv.State -eq 'Online') -and ($csv.FaultState -eq 'NoFaults')

            Write-ValidationLog "  $($csv.Name): State=$($csv.State), FaultState=$($csv.FaultState), Owner=$($csv.OwnerNode)" -Level $(if ($ok) { "SUCCESS" } else { "WARN" })

            $results += [PSCustomObject]@{
                Name       = [string]$csv.Name
                State      = [string]$csv.State
                FaultState = [string]$csv.FaultState
                OwnerNode  = [string]$csv.OwnerNode
                Status     = if ($ok) { "PASS" } else { "FAIL" }
            }
        }
    }
    catch {
        Write-ValidationLog "  CSV check failed - $_" -Level "ERROR"
        $results += [PSCustomObject]@{ Name = 'Cluster Shared Volumes'; State = 'Error'; FaultState = 'Error'; OwnerNode = ''; Status = 'FAIL' }
    }

    return $results
}

function Test-LiveMigrationSetting {
    param([string[]]$NodeNames, [switch]$Skip)

    Write-ValidationLog "Validating live migration configuration..." -Level "HEADER"
    $results = @()

    foreach ($node in $NodeNames) {
        try {
            $migrationSettings = Invoke-AzlClusterCommand -Connection $connection -Node $node -ScriptBlock $Remote.Migration

            Write-ValidationLog "  $node - Migration=$($migrationSettings.Enabled), Auth=$($migrationSettings.AuthenticationType), Max=$($migrationSettings.MaxMigrations)" -Level $(if ($migrationSettings.Enabled) { "SUCCESS" } else { "WARN" })

            $results += [PSCustomObject]@{
                Node    = $node
                Enabled = [bool]$migrationSettings.Enabled
                Auth    = [string]$migrationSettings.AuthenticationType
                Status  = if ($migrationSettings.Enabled) { "PASS" } else { "FAIL" }
            }
        }
        catch {
            Write-ValidationLog "  ${node}: Migration settings check failed - $_" -Level "ERROR"
            $results += [PSCustomObject]@{ Node = $node; Enabled = $false; Auth = ''; Status = 'FAIL' }
        }
    }

    if (-not $Skip) {
        Write-ValidationLog "  Checking for test VM to validate live migration..." -Level "INFO"
        try {
            $testVm = Invoke-AzlClusterCommand -Connection $connection -ScriptBlock $Remote.FirstVm
            if ($testVm) {
                Write-ValidationLog "  Found VM: $($testVm.Name) on $($testVm.OwnerNode)" -Level "INFO"
                Write-ValidationLog "  Use -RunDisruptiveTests to perform the live migration" -Level "INFO"
            }
            else {
                Write-ValidationLog "  No VMs found for migration test - use -SkipMigrationTest to suppress" -Level "WARN"
            }
        }
        catch {
            Write-ValidationLog "  VM enumeration failed - $_" -Level "WARN"
        }
    }
    else {
        Write-ValidationLog "  Live migration VM search skipped (-SkipMigrationTest)" -Level "INFO"
    }

    return $results
}

function Test-LiveMigrationTest {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [switch]$Skip,
        [string[]]$UpNodes,
        [bool]$RunDisruptiveTests
    )

    Write-ValidationLog "Validating live migration by moving a VM..." -Level "HEADER"

    if ($Skip) {
        Write-ValidationLog "  Live migration VM test skipped (-SkipMigrationTest)" -Level "INFO"
        return [PSCustomObject]@{ VmName = ''; OwnerNode = ''; TargetNode = ''; Status = "SKIPPED"; Note = "-SkipMigrationTest" }
    }

    if ($UpNodes.Count -lt 2) {
        Write-ValidationLog "  Live migration test skipped: fewer than 2 Up nodes" -Level "WARN"
        return [PSCustomObject]@{ VmName = ''; OwnerNode = ''; TargetNode = ''; Status = "SKIPPED"; Note = "Fewer than 2 Up nodes" }
    }

    try {
        $vmGroup = Invoke-AzlClusterCommand -Connection $connection -ScriptBlock $Remote.VmGroups | Select-Object -First 1
    }
    catch {
        Write-ValidationLog "  Could not enumerate VM groups: $_" -Level "ERROR"
        return [PSCustomObject]@{ VmName = ''; OwnerNode = ''; TargetNode = ''; Status = "FAIL"; Note = "Enumeration error: $_" }
    }

    if (-not $vmGroup) {
        Write-ValidationLog "  No VM groups found for live migration test" -Level "WARN"
        return [PSCustomObject]@{ VmName = ''; OwnerNode = ''; TargetNode = ''; Status = "SKIPPED"; Note = "No VM groups found" }
    }

    $targetNode = $UpNodes | Where-Object { $_ -ne $vmGroup.OwnerNode } | Select-Object -First 1
    if (-not $targetNode) {
        Write-ValidationLog "  No other Up node found for live migration test" -Level "WARN"
        return [PSCustomObject]@{ VmName = $vmGroup.Name; OwnerNode = $vmGroup.OwnerNode; TargetNode = ''; Status = "SKIPPED"; Note = "No other Up node" }
    }

    if (-not $RunDisruptiveTests) {
        Write-ValidationLog "  RunDisruptiveTests not specified; live migration test will not move VM '$($vmGroup.Name)'" -Level "INFO"
        return [PSCustomObject]@{ VmName = $vmGroup.Name; OwnerNode = $vmGroup.OwnerNode; TargetNode = $targetNode; Status = "SKIPPED"; Note = "RunDisruptiveTests not specified" }
    }

    $action = "Live migrate VM '$($vmGroup.Name)' to node '$targetNode'"
    if (-not $PSCmdlet.ShouldProcess($vmGroup.Name, "Live migrate VM to $targetNode")) {
        if ($WhatIfPreference) { Write-ValidationLog "WhatIf: would $action" -Level "INFO" }
        return [PSCustomObject]@{ VmName = $vmGroup.Name; OwnerNode = $vmGroup.OwnerNode; TargetNode = $targetNode; Status = "SKIPPED"; Note = "Declined by ShouldProcess" }
    }

    $status = 'FAIL'
    $note = ''

    try {
        $ownerAfter = Invoke-AzlClusterCommand -Connection $connection -ScriptBlock $Remote.MoveVm -ArgumentList $vmGroup.Name, $targetNode
        if ($ownerAfter -eq $targetNode) {
            $status = 'PASS'
            $note = "VM moved to $targetNode and back"
        }
        else {
            $note = "VM owner after move is $ownerAfter, expected $targetNode"
        }
        Write-ValidationLog "  VM '$($vmGroup.Name)' moved to $ownerAfter" -Level $(if ($status -eq 'PASS') { 'SUCCESS' } else { 'ERROR' })
    }
    catch {
        $note = "Live migration failed: $_"
        Write-ValidationLog "  $note" -Level "ERROR"
    }
    finally {
        try {
            $currentOwner = Invoke-AzlClusterCommand -Connection $connection -ScriptBlock { param($Name) (Get-ClusterGroup -Name $Name).OwnerNode.Name } -ArgumentList $vmGroup.Name
            if ($currentOwner -ne $vmGroup.OwnerNode) {
                Write-ValidationLog "  Moving VM '$($vmGroup.Name)' back to original owner $($vmGroup.OwnerNode)..." -Level "INFO"
                Invoke-AzlClusterCommand -Connection $connection -ScriptBlock $Remote.MoveVm -ArgumentList $vmGroup.Name, $vmGroup.OwnerNode | Out-Null
                Write-ValidationLog "  VM '$($vmGroup.Name)' moved back to $($vmGroup.OwnerNode)" -Level "SUCCESS"
            }
        }
        catch {
            Write-ValidationLog "  Failed to move VM '$($vmGroup.Name)' back to original owner: $_" -Level "ERROR"
        }
    }

    return [PSCustomObject]@{ VmName = $vmGroup.Name; OwnerNode = $vmGroup.OwnerNode; TargetNode = $targetNode; Status = $status; Note = $note }
}

function Test-DrainFailover {
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [object[]]$ClusterNodes,
        [object]$QuorumResult,
        [object[]]$CsvResults,
        [bool]$RunDisruptiveTests
    )

    Write-ValidationLog "Validating drain and failover..." -Level "HEADER"

    $upNodes = @($ClusterNodes | Where-Object { $_.State -eq 'Up' } | ForEach-Object { [string]$_.Name })

    if ($upNodes.Count -lt 2) {
        Write-ValidationLog "  Drain test skipped: fewer than 2 Up nodes" -Level "WARN"
        return [PSCustomObject]@{ DrainNode = ''; VmCount = 0; Status = "SKIPPED"; Note = "Fewer than 2 Up nodes" }
    }

    if ($QuorumResult.Status -eq 'FAIL') {
        Write-ValidationLog "  Drain test skipped: quorum check failed" -Level "WARN"
        return [PSCustomObject]@{ DrainNode = ''; VmCount = 0; Status = "SKIPPED"; Note = "Quorum check failed" }
    }

    $csvFail = @($CsvResults | Where-Object { $_.Status -eq 'FAIL' }).Count
    if ($csvFail -gt 0) {
        Write-ValidationLog "  Drain test skipped: one or more CSVs failed" -Level "WARN"
        return [PSCustomObject]@{ DrainNode = ''; VmCount = 0; Status = "SKIPPED"; Note = "CSV check failed" }
    }

    try {
        $vmGroups = @(Invoke-AzlClusterCommand -Connection $connection -ScriptBlock $Remote.VmGroups)
    }
    catch {
        Write-ValidationLog "  Could not enumerate VM groups: $_" -Level "ERROR"
        return [PSCustomObject]@{ DrainNode = ''; VmCount = 0; Status = "FAIL"; Note = "Enumeration error: $_" }
    }

    $counts = @{}
    foreach ($n in $upNodes) { $counts[$n] = @($vmGroups | Where-Object { $_.OwnerNode -eq $n }).Count }
    $drainNode = ($counts.GetEnumerator() | Sort-Object -Property Value -Descending | Select-Object -First 1).Key

    if (-not $drainNode) { $drainNode = $upNodes[0] }

    $ownedBefore = @($vmGroups | Where-Object { $_.OwnerNode -eq $drainNode } | ForEach-Object { [string]$_.Name })

    if ($ownedBefore.Count -eq 0) {
        Write-ValidationLog "  Drain test skipped: node $drainNode owns no VMs" -Level "WARN"
        return [PSCustomObject]@{ DrainNode = $drainNode; VmCount = 0; Status = "SKIPPED"; Note = "No VMs on node $drainNode" }
    }

    if (-not $RunDisruptiveTests) {
        Write-ValidationLog "  RunDisruptiveTests not specified; drain and failover test will not suspend node '$drainNode'" -Level "INFO"
        return [PSCustomObject]@{ DrainNode = $drainNode; VmCount = $ownedBefore.Count; Status = "SKIPPED"; Note = "RunDisruptiveTests not specified" }
    }

    $action = "Drain and fail over VMs from node '$drainNode'"
    if (-not $PSCmdlet.ShouldProcess($drainNode, "Drain and fail over VMs")) {
        if ($WhatIfPreference) { Write-ValidationLog "WhatIf: would $action" -Level "INFO" }
        return [PSCustomObject]@{ DrainNode = $drainNode; VmCount = $ownedBefore.Count; Status = "SKIPPED"; Note = "Declined by ShouldProcess" }
    }

    $status = 'FAIL'
    $note = ''

    try {
        $afterGroups = Invoke-AzlClusterCommand -Connection $connection -ScriptBlock $Remote.SuspendDrain -ArgumentList $drainNode
        $stillOwned = @($afterGroups | Where-Object { $_.OwnerNode -eq $drainNode -and ($ownedBefore -contains $_.Name) } | ForEach-Object { $_.Name })

        if ($stillOwned.Count -gt 0) {
            $note = "VMs still on $drainNode after drain: $($stillOwned -join ', ')"
            Write-ValidationLog "  $note" -Level "ERROR"
        }
        else {
            $status = 'PASS'
            $note = "All $($ownedBefore.Count) VM(s) moved off $drainNode"
            Write-ValidationLog "  $note" -Level "SUCCESS"
        }
    }
    catch {
        $note = "Drain failed: $_"
        Write-ValidationLog "  $note" -Level "ERROR"
    }
    finally {
        try {
            $resumeResult = Invoke-AzlClusterCommand -Connection $connection -ScriptBlock $Remote.ResumeNode -ArgumentList $drainNode
            Write-ValidationLog "  Node $drainNode resumed (storage jobs remaining: $($resumeResult.StorageJobsRemaining))" -Level "SUCCESS"
            if ($resumeResult.StorageJobsRemaining -gt 0) {
                Write-ValidationLog "  Storage jobs remain after resume on $drainNode : $($resumeResult.StorageJobsRemaining)" -Level "WARN"
            }
        }
        catch {
            Write-ValidationLog "  Failed to resume node $drainNode : $_" -Level "ERROR"
        }
    }

    return [PSCustomObject]@{ DrainNode = $drainNode; VmCount = $ownedBefore.Count; Status = $status; Note = $note }
}

function Test-UpdateReadiness {
    <#
    .SYNOPSIS
        Reads Azure Local solution update readiness (read only).
    .DESCRIPTION
        Returns the environment state and pending solution updates from Get-SolutionUpdateEnvironment and Get-SolutionUpdate.
        This check starts nothing: no Start-SolutionUpdate, no Invoke-SolutionUpdatePrecheck, no -PrepareOnly, no Install.
    .LINK
        https://learn.microsoft.com/azure/azure-local/update/update-best-practices
    .LINK
        https://learn.microsoft.com/azure/azure-local/update/update-via-powershell-23h2
    .LINK
        https://learn.microsoft.com/azure/azure-local/manage/troubleshoot-health-check-failures
    #>

    Write-ValidationLog "Validating Azure Local update readiness..." -Level "HEADER"

    try {
        $readiness = Invoke-AzlClusterCommand -Connection $connection -ScriptBlock $Remote.UpdateReadiness
        $failedCount = @($readiness.FailedChecks).Count
        $failedUpdate = $readiness.Updates | Where-Object { $_.State -eq 'HealthCheckFailed' }

        if ($readiness.HealthState -eq 'Failure' -or $failedUpdate) {
            $status = 'FAIL'
            $note = "Environment HealthState=$($readiness.HealthState); FailedChecks=$failedCount; HealthCheckFailed updates present."
        }
        elseif ($failedCount -gt 0 -or ($readiness.HealthState -notin 'Success', 'InProgress')) {
            $status = 'WARN'
            $note = "Environment HealthState=$($readiness.HealthState); FailedChecks=$failedCount."
        }
        else {
            $status = 'PASS'
            $note = "Environment HealthState=$($readiness.HealthState); FailedChecks=$failedCount; Updates=$($readiness.Updates.Count)."
        }

        Write-ValidationLog "  Update readiness state: $($readiness.State), HealthState=$($readiness.HealthState), FailedChecks=$failedCount" -Level $(if ($status -eq 'PASS') { 'SUCCESS' } else { 'WARN' })

        return [PSCustomObject]@{
            CurrentVersion = [string]$readiness.CurrentVersion
            State          = [string]$readiness.State
            HealthState    = [string]$readiness.HealthState
            FailedChecks   = [int]$failedCount
            Status         = [string]$status
            Note           = [string]$note
        }
    }
    catch {
        Write-ValidationLog "  Update readiness check failed - $_" -Level "ERROR"
        return [PSCustomObject]@{ CurrentVersion = ''; State = ''; HealthState = ''; FailedChecks = 0; Status = 'FAIL'; Note = "Check failed: $_" }
    }
}

function Test-NodeDrainReadiness {
    param([object[]]$ClusterNodes)

    Write-ValidationLog "Validating node drain readiness..." -Level "HEADER"

    foreach ($clusterNode in $ClusterNodes) {
        Write-ValidationLog "  $($clusterNode.Name) - DrainStatus=$($clusterNode.DrainStatus), State=$($clusterNode.State)" -Level $(if ($clusterNode.State -eq 'Up') { "SUCCESS" } else { "WARN" })
    }
}

#endregion Validation Functions

#region Main

Write-ValidationLog "========================================" -Level "HEADER"
Write-ValidationLog "High Availability Validation" -Level "HEADER"
Write-ValidationLog "========================================" -Level "HEADER"

# ---- the values, from infrastructure.yml only
try { $infra = Import-AzlInfrastructure -Path $InfrastructureFile -SkipValidation }
catch { Write-ValidationLog "Cannot read the infrastructure file: $($_.Exception.Message)" -Level "ERROR"; exit 2 }
$ClusterName = ([string](Get-AzlInfrastructureValue -Infrastructure $infra -Path 'cluster.name')).Trim()
if (-not $ClusterName) {
    Write-ValidationLog "cluster.name is missing in the infrastructure file. It is the name of the cluster to test." -Level "ERROR"
    exit 2
}
$connection = Resolve-AzlClusterConnection -Infrastructure $infra -ComputerName $ComputerName -Credential $Credential -RemoteCommand { param([hashtable]$Call) Invoke-Command @Call }
try { $clusterNodes = @(Invoke-AzlClusterCommand -Connection $connection -ScriptBlock $Remote.Nodes) }
catch { Write-ValidationLog "The cluster could not be reached: $($_.Exception.Message)" -Level "ERROR"; exit 1 }
$nodes = @($clusterNodes | ForEach-Object { [string]$_.Name })
$upNodes = @($clusterNodes | Where-Object { $_.State -eq 'Up' } | ForEach-Object { [string]$_.Name })
Write-ValidationLog "Cluster: $ClusterName ($($nodes.Count) nodes)" -Level "INFO"
Write-Host ""

$report = @{ Timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"; ClusterName = $ClusterName; Sections = [ordered]@{} }

# 1. Quorum
$quorumResult = Test-QuorumConfiguration
$report.Sections["Quorum"] = $quorumResult
Write-Host ""

# 2. CSV Health
$csvResults = Test-CsvHealth
$report.Sections["CSV"] = $csvResults
Write-Host ""

# 3. Live Migration settings
$migrationResults = Test-LiveMigrationSetting -NodeNames $nodes -Skip:$SkipMigrationTest
$report.Sections["LiveMigration"] = $migrationResults
Write-Host ""

# 4. Live Migration test (only with -RunDisruptiveTests)
$liveMigrationTestResult = Test-LiveMigrationTest -Skip:$SkipMigrationTest -UpNodes $upNodes -RunDisruptiveTests:$RunDisruptiveTests
$report.Sections["LiveMigrationTest"] = $liveMigrationTestResult
Write-Host ""

# 5. Drain and failover (only with -RunDisruptiveTests)
$drainFailoverResult = Test-DrainFailover -ClusterNodes $clusterNodes -QuorumResult $quorumResult -CsvResults $csvResults -RunDisruptiveTests:$RunDisruptiveTests
$report.Sections["DrainFailover"] = $drainFailoverResult
Write-Host ""

# 6. Azure Local update readiness (read only)
$updateReadinessResult = Test-UpdateReadiness
$report.Sections["UpdateReadiness"] = $updateReadinessResult
Write-Host ""

# 7. Node drain readiness (read only)
Test-NodeDrainReadiness -ClusterNodes $clusterNodes
Write-Host ""

# Save report
if (-not (Test-Path $OutputPath)) { New-Item -Path $OutputPath -ItemType Directory -Force | Out-Null }
$reportFile = Join-Path $OutputPath "04-high-availability-$(Get-Date -Format 'yyyyMMdd-HHmmss').json"
$report | ConvertTo-Json -Depth 10 | Set-Content -Path $reportFile -Encoding UTF8
Write-ValidationLog "Report saved: $reportFile" -Level "INFO"

$csvPass = @($csvResults | Where-Object { $_.Status -eq "PASS" }).Count
$csvFail = @($csvResults | Where-Object { $_.Status -eq "FAIL" }).Count

Write-Host ""
Write-ValidationLog "========================================" -Level "HEADER"
Write-ValidationLog "High Availability Summary" -Level "SUCCESS"
Write-ValidationLog "  Quorum: $($quorumResult.Status)" -Level "INFO"
Write-ValidationLog "  CSVs: $csvPass pass / $csvFail fail" -Level "INFO"
Write-ValidationLog "  Migration enabled on $(@($migrationResults | Where-Object { $_.Status -eq 'PASS' }).Count) / $($nodes.Count) nodes" -Level "INFO"
Write-ValidationLog "  Live migration test: $($liveMigrationTestResult.Status)" -Level "INFO"
Write-ValidationLog "  Drain and failover: $($drainFailoverResult.Status)" -Level "INFO"
Write-ValidationLog "  Update readiness: $($updateReadinessResult.Status)" -Level "INFO"

$allResults = @()
foreach ($section in $report.Sections.Values) {
    if ($section -is [array]) { $allResults += $section } else { $allResults += $section }
}
$anyFail = @($allResults | Where-Object { $_.Status -eq 'FAIL' }).Count

if ($anyFail -gt 0) { exit 1 }
exit 0

#endregion Main
