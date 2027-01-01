#Requires -Version 7.0
<#
.SYNOPSIS
    Which stages a one-run cluster deployment runs: the stage table, the start-at and stop-after choice, and the artifacts of earlier runs.

.DESCRIPTION
    The one-run cluster deployment is a chain of stages (PipelineStages.psd1): zero touch provisioning, OS configuration, pre-cluster verification,
    cluster deployment, post-deployment. A run may start at any stage and stop after any stage, so one stage or a range runs alone.

    Resolve-AzlPipelineStage answers, for one infrastructure file and one choice, which stages run, which are left out and why, and in which mode
    each one runs. It reads the file and nothing else: no call to Azure, a machine or a CI/CD platform.

    Find-AzlGitHubArtifactRun finds the newest run of a GitHub repository that holds an artifact of a given name, so a stage that starts a run
    reads what the stage before it published in an earlier run without anyone typing a run ID. It makes one read (GET) to the GitHub REST API
    (https://docs.github.com/en/rest/actions/artifacts#list-artifacts-for-a-repository).

    The table and the resolver hold nothing of one platform; the artifact lookup is the GitHub part. GitLab CI and Azure DevOps pass files between
    the jobs of one pipeline themselves, and are to read the same table when their one-run pipelines are built.
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:StageTablePath = Join-Path $PSScriptRoot 'PipelineStages.psd1'

function Get-AzlPipelineStageTable {
    <#
    .SYNOPSIS
        The stage table (PipelineStages.psd1), checked: unique ids, numbers in order, the default stop is a stage.
    #>
    [CmdletBinding()]
    param([string]$Path = $script:StageTablePath)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw "The stage table is not there: $Path" }
    $table = Import-PowerShellDataFile -LiteralPath $Path
    $stages = @($table['Stages'])
    if ($stages.Count -eq 0) { throw "The stage table $Path lists no stage." }
    $ids = @($stages | ForEach-Object { [string]$_['Id'] })
    if (@($ids | Sort-Object -Unique).Count -ne $ids.Count) { throw "The stage table $Path names a stage twice." }
    $numbers = @($stages | ForEach-Object { [int]$_['Number'] })
    for ($i = 0; $i -lt $numbers.Count; $i++) { if ($numbers[$i] -ne ($i + 1)) { throw "The stage numbers of $Path are not 1, 2, 3 in order." } }
    foreach ($s in $stages) { foreach ($k in 'Id', 'Number', 'Name', 'EntryPoint', 'PlanMode', 'DeployMode') { if (-not $s.ContainsKey($k) -or -not [string]$s[$k]) { throw "Stage '$($s['Id'])' of $Path has no $k." } } }
    if ([string]$table['DefaultStopAfter'] -notin $ids) { throw "DefaultStopAfter '$($table['DefaultStopAfter'])' of $Path is not a stage." }
    if (-not [string]$table['FirstStage'] -or [string]$table['FirstStage'] -in $ids) { throw "FirstStage of $Path must be a word that is not a stage id." }
    return $table
}

function Get-AzlPipelineFileValue {
    # One value of the infrastructure document by its dotted key, or $null.
    param([AllowNull()]$Document, [Parameter(Mandatory)][string]$Key)
    $node = $Document
    foreach ($part in $Key.Split('.')) {
        if ($node -isnot [System.Collections.IDictionary] -or -not $node.Contains($part)) { return $null }
        $node = $node[$part]
    }
    return $node
}

function Resolve-AzlPipelineStage {
    <#
    .SYNOPSIS
        The stages one run does, from the infrastructure file and the start-at and stop-after choice.

    .DESCRIPTION
        Every stage of the table gets a row: it runs, or it is left out with the reason (before the start, after the stop, or it does not apply to
        this file). A choice that cannot be met is refused with an error and nothing is returned: a start that comes after the stop, a name that is
        not a stage, or a start at a stage that does not apply to the file (for example zero touch provisioning when scenario.os_install is iso).

    .PARAMETER Infrastructure
        The infrastructure document (the parsed infrastructure.yml).

    .PARAMETER StartAt
        A stage id, or the first-stage word of the table (default): the first stage that applies to the file.

    .PARAMETER StopAfter
        A stage id. Default: DefaultStopAfter of the table.

    .PARAMETER Mode
        Plan: every stage runs in its mode that changes nothing. Deploy: every stage does its work.

    .OUTPUTS
        One object: Mode, StartAt, StopAfter (as resolved), Stages (the ids that run, in order), Rows (one per stage of the table: Id, Number, Name,
        Runs, StageMode, Reason, Applies: the stage applies to this file, whether or not it is in the range), and MachinesNotInstalled: true only in mode
        Plan when zero touch provisioning is one of the stages. That run installs nothing, so its later stages have no installed machines to check.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][AllowNull()]$Infrastructure,
        [string]$StartAt = '',
        [string]$StopAfter = '',
        [ValidateSet('Plan', 'Deploy')][string]$Mode = 'Plan',
        [string]$TablePath = $script:StageTablePath
    )
    $table = Get-AzlPipelineStageTable -Path $TablePath
    $stages = @($table['Stages'])
    $ids = @($stages | ForEach-Object { [string]$_['Id'] })
    $first = [string]$table['FirstStage']
    if (-not $StartAt) { $StartAt = $first }
    if (-not $StopAfter) { $StopAfter = [string]$table['DefaultStopAfter'] }
    if ($StartAt -ne $first -and $StartAt -notin $ids) { throw "start at '$StartAt' is not a stage. Choose one of: $first, $($ids -join ', ')." }
    if ($StopAfter -notin $ids) { throw "stop after '$StopAfter' is not a stage. Choose one of: $($ids -join ', ')." }

    # Which stages apply to this file.
    $applies = [ordered]@{}
    $why = @{}
    foreach ($s in $stages) {
        $id = [string]$s['Id']
        $applies[$id] = $true
        if ($s.ContainsKey('Condition') -and $s['Condition']) {
            $key = [string]$s['Condition']['Key']; $want = [string]$s['Condition']['Equals']
            $have = [string](Get-AzlPipelineFileValue -Document $Infrastructure -Key $key)
            if ($have -ne $want) {
                $applies[$id] = $false
                $why[$id] = "does not apply: $key is '$have', and this stage runs when it is '$want'"
            }
        }
    }

    $startIndex = if ($StartAt -eq $first) {
        $firstApplying = @($ids | Where-Object { $applies[$_] }) | Select-Object -First 1
        [array]::IndexOf($ids, $firstApplying)
    }
    else {
        if (-not $applies[$StartAt]) { throw "start at '$StartAt' cannot be met: the stage $($why[$StartAt])." }
        [array]::IndexOf($ids, $StartAt)
    }
    $stopIndex = [array]::IndexOf($ids, $StopAfter)
    if ($startIndex -gt $stopIndex) { throw "start at '$($ids[$startIndex])' comes after stop after '$StopAfter'. The stages run in this order: $($ids -join ', ')." }

    $rows = for ($i = 0; $i -lt $stages.Count; $i++) {
        $s = $stages[$i]; $id = $ids[$i]
        $runs = $false; $reason = ''
        if ($i -lt $startIndex) { $reason = "before the start ($($ids[$startIndex]))" }
        elseif ($i -gt $stopIndex) { $reason = "after the stop ($StopAfter)" }
        elseif (-not $applies[$id]) { $reason = $why[$id] }
        else { $runs = $true }
        [pscustomobject]@{
            Id        = $id
            Number    = [int]$s['Number']
            Name      = [string]$s['Name']
            Runs      = $runs
            StageMode = if ($runs) { if ($Mode -eq 'Plan') { [string]$s['PlanMode'] } else { [string]$s['DeployMode'] } } else { '' }
            Reason    = $reason
            Applies   = [bool]$applies[$id]
            Produces  = if ($s.ContainsKey('Produces')) { [string]$s['Produces'] } else { '' }
        }
    }
    $run = @($rows | Where-Object Runs | ForEach-Object Id)
    if ($run.Count -eq 0) { throw "No stage runs between '$($ids[$startIndex])' and '$StopAfter' for this infrastructure file." }
    [pscustomobject]@{
        Mode                 = $Mode
        StartAt              = $ids[$startIndex]
        StopAfter            = $StopAfter
        Stages               = $run
        Rows                 = @($rows)
        MachinesNotInstalled = ($Mode -eq 'Plan' -and 'ztp' -in $run)
    }
}

function Find-AzlGitHubArtifactRun {
    <#
    .SYNOPSIS
        The ID of the newest run of a GitHub repository that holds an artifact of this name and has not expired, or an empty string.

    .DESCRIPTION
        One GET to https://api.github.com/repos/{owner}/{repo}/actions/artifacts?name=... with the token of the job (permission actions: read).
        Nothing is written. With -Branch only artifacts of runs on that branch count. A failed read is a warning and an empty result: the stage
        then runs as it does when no run ID is given.

    .OUTPUTS
        One object: RunId (string, empty when none), Created (UTC, when found), Artifact (the name).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$Repository,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$Token,
        [string]$Branch = '',
        [string]$ApiUrl = 'https://api.github.com'
    )
    $none = [pscustomobject]@{ RunId = ''; Created = $null; Artifact = $Name }
    try {
        $uri = '{0}/repos/{1}/actions/artifacts?name={2}&per_page=100' -f $ApiUrl.TrimEnd('/'), $Repository, [uri]::EscapeDataString($Name)
        $response = Invoke-RestMethod -Method Get -Uri $uri -Headers @{ Authorization = "Bearer $Token"; Accept = 'application/vnd.github+json'; 'X-GitHub-Api-Version' = '2022-11-28' }
    }
    catch {
        Write-Warning "The artifact '$Name' could not be looked up in $Repository ($($_.Exception.Message)). The stage runs without it."
        return $none
    }
    $found = @($response.artifacts | Where-Object { $_ -and -not $_.expired -and $_.workflow_run -and $_.workflow_run.id })
    if ($Branch) { $found = @($found | Where-Object { [string]$_.workflow_run.head_branch -eq $Branch }) }
    $newest = $found | Sort-Object { [datetime]$_.created_at } -Descending | Select-Object -First 1
    if (-not $newest) { return $none }
    [pscustomobject]@{ RunId = [string]$newest.workflow_run.id; Created = ([datetime]$newest.created_at).ToUniversalTime(); Artifact = $Name }
}

function Resolve-AzlPipelineArtifactSource {
    <#
    .SYNOPSIS
        Which pipeline run holds the files the stages of a run read from an earlier stage: the ZTP handoff and the OS configuration report.

    .DESCRIPTION
        The OS configuration, the pre-cluster verification and the cluster deployment read the ZTP handoff (the Arc machine of each node, as Azure
        named it; azurelocal-ztp writes it). The pre-cluster verification and the cluster deployment read the OS configuration report.
          The stage that makes the file runs in this run   mode Deploy: this run (-RunId). Mode Plan: none, a plan makes no file.
          It does not (the run starts later)               the newest run of the repository that holds the artifact, in both modes (one read-only
                                                           call to the GitHub REST API per artifact). Without -GitHubRepository or -Token: none.
          Zero touch provisioning does not apply to the file   the handoff is not looked up: an ISO installation has none.
        An empty run ID means the stage runs as it does when no run ID is given.

    .PARAMETER Plan
        The object Resolve-AzlPipelineStage returns.

    .OUTPUTS
        One object: RunIds (ordered: handoff_run_id, os_configuration_run_id) and Sources (ordered: artifact name -> where it is taken from, in words).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Plan,
        [string]$RunId = '',
        [string]$GitHubRepository = '',
        [string]$Token = '',
        [string]$Branch = ''
    )
    $runIds = [ordered]@{ handoff_run_id = ''; os_configuration_run_id = '' }
    $sources = [ordered]@{}
    $lookups = @(
        @{ Output = 'handoff_run_id'; Artifact = 'ztp-handoff'; Producer = 'ztp'; Readers = @('os-configuration', 'pre-cluster-verification', 'cluster-deployment') }
        @{ Output = 'os_configuration_run_id'; Artifact = 'os-configuration-report'; Producer = 'os-configuration'; Readers = @('pre-cluster-verification', 'cluster-deployment') }
    )
    foreach ($l in $lookups) {
        if (@($Plan.Stages | Where-Object { $_ -in $l.Readers }).Count -eq 0) { continue }
        $producer = $Plan.Rows | Where-Object Id -EQ $l.Producer | Select-Object -First 1
        if ($producer -and -not $producer.Applies) { continue }
        if ($l.Producer -in $Plan.Stages) {
            if ($Plan.Mode -eq 'Deploy') {
                $runIds[$l.Output] = $RunId
                $sources[$l.Artifact] = 'this run'
            }
            else { $sources[$l.Artifact] = 'none: the stage that makes it only plans in this run' }
        }
        elseif ($GitHubRepository -and $Token) {
            $found = Find-AzlGitHubArtifactRun -Repository $GitHubRepository -Name $l.Artifact -Token $Token -Branch $Branch
            $runIds[$l.Output] = $found.RunId
            $sources[$l.Artifact] = if ($found.RunId) { "run $($found.RunId) of $($found.Created.ToString('yyyy-MM-dd HH:mm')) UTC (the newest that holds it)" } else { 'none found: the stage runs without it' }
        }
        else { $sources[$l.Artifact] = 'not looked up: the stage runs without it' }
    }
    [pscustomobject]@{ RunIds = $runIds; Sources = $sources }
}

Export-ModuleMember -Function Get-AzlPipelineStageTable, Resolve-AzlPipelineStage, Find-AzlGitHubArtifactRun, Resolve-AzlPipelineArtifactSource
