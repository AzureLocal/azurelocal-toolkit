#Requires -Version 7.0
<#
.SYNOPSIS
    Works out which stages a one-run cluster deployment runs, and writes the answer for the pipeline and for the person watching it.

.DESCRIPTION
    The first job of the one-run cluster deployment calls this script. It reads the infrastructure file and the start-at, stop-after and mode
    choice, and resolves them against the stage table (PipelineStages.psd1, through AzlPipelineStage.psm1). It changes nothing: it reads one file
    and, on GitHub, makes read-only calls to the GitHub REST API to find the artifacts of an earlier run.

    What it writes:
      -OutputFile   one name=value line per answer, the format of GITHUB_OUTPUT and of a GitLab dotenv report:
                      stages                          JSON array of the stage ids that run, in order
                      mode, start_at, stop_after      the choice as resolved
                      <stage>_mode                    the mode of each stage's own pipeline (empty when the stage does not run);
                                                      the stage id with - written as _
                      handoff_run_id                  the run that holds the artifact ztp-handoff the OS configuration and the later stages read
                      os_configuration_run_id         the run that holds the artifact os-configuration-report the later stages read
                      machines_not_installed          true in mode Plan when zero touch provisioning is one of the stages: this run installs nothing,
                                                      so the later stages leave out the checks that need the installed machines and say which. false
                                                      in mode Deploy and when the run starts after zero touch provisioning
      -SummaryFile  a Markdown table of the stages (appended), for the run page.

    Run IDs. A stage reads the artifact of an earlier stage: the OS configuration, the pre-cluster verification and the cluster deployment read the
    ZTP handoff (the Arc machine of each node, as Azure named it), and the last two read the OS configuration report. When the stage that makes the
    artifact runs in this run, the ID is -RunId in mode Deploy and empty in mode Plan (a plan makes no artifact). When it does not (the run starts
    later), the newest run of the repository that holds the artifact is used, in both modes (-GitHubRepository and the token in the environment
    variable PIPELINE_GITHUB_TOKEN); when there is none, the value is empty and the stage runs as it does without a run ID. The handoff is not
    looked up when zero touch provisioning does not apply to the file. The result of the pre-cluster verification is not looked up: the cluster
    deployment reads it from the report folder of the infrastructure file, where the verification wrote it, and checks its verdict, its age and
    the file it was made for.

    Exit codes: 0 resolved; 2 the choice or the file cannot be used (the message says why; nothing is written).

.PARAMETER InfrastructureFile
    The infrastructure file (infrastructure.yml).

.PARAMETER StartAt
    A stage id, or 'first' (default): the first stage that applies to the file.

.PARAMETER StopAfter
    A stage id. Default: the DefaultStopAfter of the stage table.

.PARAMETER Mode
    Plan (default): every stage runs in its mode that changes nothing. Deploy: every stage does its work.

.PARAMETER RunId
    The ID of this pipeline run.

.PARAMETER OutputFile
    The file the name=value lines are appended to.

.PARAMETER SummaryFile
    The Markdown file the stage table is appended to.

.PARAMETER GitHubRepository
    owner/name of the GitHub repository whose earlier runs are searched for artifacts (GitHub Actions only).

.PARAMETER Branch
    Only artifacts of runs on this branch count.

.EXAMPLE
    ./scripts/common/pipeline/Resolve-AzlPipelineStage.ps1 -InfrastructureFile config/infrastructure.yml

.EXAMPLE
    ./scripts/common/pipeline/Resolve-AzlPipelineStage.ps1 -InfrastructureFile config/infrastructure.yml -StartAt os-configuration -StopAfter cluster-deployment -Mode Deploy
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$InfrastructureFile,
    [string]$StartAt = '',
    [string]$StopAfter = '',
    [ValidateSet('Plan', 'Deploy')][string]$Mode = 'Plan',
    [string]$RunId = '',
    [string]$OutputFile = '',
    [string]$SummaryFile = '',
    [string]$GitHubRepository = '',
    [string]$Branch = ''
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path $PSScriptRoot 'AzlPipelineStage.psm1') -Force
Import-Module powershell-yaml

function Exit-InputProblem([string]$Message) { Write-Error $Message -ErrorAction Continue; exit 2 }

if (-not (Test-Path -LiteralPath $InfrastructureFile -PathType Leaf)) { Exit-InputProblem "The infrastructure file is not there: $InfrastructureFile" }
try { $infrastructure = ConvertFrom-Yaml (Get-Content -LiteralPath $InfrastructureFile -Raw) }
catch { Exit-InputProblem "The infrastructure file $InfrastructureFile is not valid YAML: $($_.Exception.Message)" }

try { $plan = Resolve-AzlPipelineStage -Infrastructure $infrastructure -StartAt $StartAt -StopAfter $StopAfter -Mode $Mode }
catch { Exit-InputProblem $_.Exception.Message }

# The artifacts a stage reads from an earlier stage: of this run when the stage that makes it runs in it, else of the newest earlier run (GitHub).
$artifacts = Resolve-AzlPipelineArtifactSource -Plan $plan -RunId $RunId -GitHubRepository $GitHubRepository -Token ([string]$env:PIPELINE_GITHUB_TOKEN) -Branch $Branch
$runIds = $artifacts.RunIds
$sources = $artifacts.Sources

if ($OutputFile) {
    $lines = [System.Collections.Generic.List[string]]::new()
    $lines.Add('stages=' + (ConvertTo-Json -InputObject @($plan.Stages) -Compress))
    $lines.Add("mode=$($plan.Mode)")
    $lines.Add("start_at=$($plan.StartAt)")
    $lines.Add("stop_after=$($plan.StopAfter)")
    foreach ($row in $plan.Rows) { $lines.Add(($row.Id -replace '-', '_') + "_mode=$($row.StageMode)") }
    foreach ($k in $runIds.Keys) { $lines.Add("$k=$($runIds[$k])") }
    $lines.Add("machines_not_installed=$($plan.MachinesNotInstalled.ToString().ToLowerInvariant())")
    Add-Content -LiteralPath $OutputFile -Value $lines
}

$summary = [System.Collections.Generic.List[string]]::new()
$summary.Add("## Cluster deployment: what this run does")
$summary.Add('')
$summary.Add($(if ($plan.Mode -eq 'Plan') { '**Mode Plan: nothing is changed.** Every stage below runs its plan only.' } else { '**Mode Deploy: the stages below do their work.** A stage waits only when its environment has required reviewers.' }))
$summary.Add('')
$summary.Add("Infrastructure file: ``$InfrastructureFile``. Start at: ``$($plan.StartAt)``. Stop after: ``$($plan.StopAfter)``.")
$summary.Add('')
$summary.Add('| # | Stage | Runs | Mode of the stage | Why not |')
$summary.Add('| --- | --- | --- | --- | --- |')
foreach ($row in $plan.Rows) { $summary.Add("| $($row.Number) | $($row.Name) (``$($row.Id)``) | $(if ($row.Runs) { 'yes' } else { 'no' }) | $($row.StageMode) | $($row.Reason) |") }
if ($plan.MachinesNotInstalled -and @($plan.Stages).Count -gt 1) {
    $summary.Add('')
    $summary.Add('**This plan does not check the installed machines.** Zero touch provisioning is part of the run and a plan installs nothing, so the later stages check what they can without the new operating system. Each one lists what it did not check, and why. After the installation, a run in mode `Plan` with `start_at` `os-configuration` checks everything.')
}
if ($sources.Count) {
    $summary.Add('')
    $summary.Add('| File from an earlier stage | Taken from |')
    $summary.Add('| --- | --- |')
    foreach ($k in $sources.Keys) { $summary.Add("| ``$k`` | $($sources[$k]) |") }
}
if ($SummaryFile) { Add-Content -LiteralPath $SummaryFile -Value $summary }

foreach ($row in $plan.Rows) {
    $state = if ($row.Runs) { "runs ($($row.StageMode))" } else { "left out: $($row.Reason)" }
    Write-Information -MessageData ("{0} {1,-26} {2}" -f $row.Number, $row.Id, $state) -InformationAction Continue
}
foreach ($k in $sources.Keys) { Write-Information -MessageData "$k`: $($sources[$k])" -InformationAction Continue }
exit 0
