#Requires -Version 7.0
<#
.SYNOPSIS
    Takes an infrastructure.yml (a Trailwright export, or a blank file) through ordered steps to a file azurelocal-ztp can read, and prints a pass/fail summary.

.DESCRIPTION
    DC-138. The steps, in order: read the file; validate it (schema and design rules); check it against the registry; write the discovered
    values back through Update-InfrastructureYml-FromDiscovery.ps1 -Apply (the only way this script changes the file); validate again; note
    the scope. The summary lists every step with Pass, Warn, Fail or Skipped, then the errors still open.

    Nothing is written without -Apply: without it the discovery step is a preview. -WhatIf is a preview too, and a blank file is not seeded
    under it. The script uses no network and signs in nowhere.

    Exit codes: 0 every step passed (warnings allowed); 1 a step failed or errors are still open; 2 the file cannot be read.

.PARAMETER InfrastructureFile
    The file: a Trailwright export, or a blank file.

.PARAMETER DiscoveryPath
    The discovery folder or file. Default: hardware.discovery.output_directory and the other defaults of Resolve-AzlDiscoveryDirectory.

.PARAMETER SeedFromExample
    A blank file is started from config/variables/examples/infrastructure.ztp.example.yml.

.PARAMETER SkipRegistryCheck
    Leave out the registry check (it reads the registry and takes some seconds).

.PARAMETER Apply
    Write the discovered values into the file (a backup <file>.bak.<time> is kept by the updater).

.EXAMPLE
    ./Initialize-InfrastructureForZtp.ps1 -InfrastructureFile ./infrastructure.yml -WhatIf

.EXAMPLE
    ./Initialize-InfrastructureForZtp.ps1 -InfrastructureFile ./infrastructure.yml -DiscoveryPath ./discovery -Apply
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][string]$InfrastructureFile,
    [string]$DiscoveryPath,
    [switch]$SeedFromExample,
    [switch]$SkipRegistryCheck,
    [switch]$Apply
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module ([IO.Path]::Combine($PSScriptRoot, 'AzlInfrastructurePreparation.psm1')) -Force

if (-not (Test-Path -LiteralPath $InfrastructureFile -PathType Leaf)) {
    Write-Error "The infrastructure file '$InfrastructureFile' was not found." -ErrorAction Continue
    exit 2
}
$run = Invoke-AzlInfrastructurePreparation -InfrastructureFile $InfrastructureFile -DiscoveryPath $DiscoveryPath -SeedFromExample:$SeedFromExample -SkipRegistryCheck:$SkipRegistryCheck -Apply:$Apply -WhatIf:$WhatIfPreference

Write-Information '' -InformationAction Continue
foreach ($s in $run.Steps) { Write-Information ('[{0,-7}] {1}: {2}' -f $s.Status, $s.Step, $s.Detail) -InformationAction Continue }
if ($run.Open.Count -gt 0) {
    Write-Information '' -InformationAction Continue
    Write-Information "Still open ($($run.Open.Count) error(s)):" -InformationAction Continue
    foreach ($f in $run.Open) { Write-Information ("  {0} {1}: {2}" -f $f.Id, $f.Path, $f.Message) -InformationAction Continue }
}
$passed = $run.Passed -and $run.Open.Count -eq 0
Write-Information '' -InformationAction Continue
Write-Information $(if ($passed) { 'RESULT: PASS. The file is ready for azurelocal-ztp.' } else { 'RESULT: FAIL. The file is not ready yet; see the steps above.' }) -InformationAction Continue
exit ([int](-not $passed))
