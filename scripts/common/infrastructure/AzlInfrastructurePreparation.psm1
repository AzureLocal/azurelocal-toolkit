#Requires -Version 7.0
<#
.SYNOPSIS
    The ordered steps that take an infrastructure.yml (a Trailwright export, or a blank file) to a file azurelocal-ztp can read.

.DESCRIPTION
    Used by Initialize-InfrastructureForZtp.ps1 (DC-138). Nothing here uses the network and nothing signs in. The steps, in order:

      1 Read        the file exists and is not blank (a blank file stops the run, or is seeded with -SeedFromExample)
      2 Validate    Test-AzlInfrastructure: the schema and the design rules
      3 Registry    the file's schema version is not newer than the registry's, and the registry and the generated schema agree
      4 Discovery   the discovered values are written back with Update-InfrastructureYml-FromDiscovery.ps1 and its -Apply path only;
                    this module never edits the file itself
      5 Validate    the same check again on the filled file
      6 Scope       a note when _metadata.scope is a planning scope (trailwright, surveyor) and not full or ztp

    Every step returns one object: Step, Status (Pass, Fail, Warn, Skipped), Detail. The module returns the steps; the script prints
    them and chooses the exit code.
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module ([IO.Path]::Combine($PSScriptRoot, 'AzlInfrastructure.psm1'))

function Get-AzlToolkitRoot {
    [OutputType([string])]
    param()
    [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..', '..'))
}

function New-AzlPreparationStep {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Builds an object; changes no system state.')]
    param([string]$Step, [ValidateSet('Pass', 'Fail', 'Warn', 'Skipped')][string]$Status, [string]$Detail)
    [pscustomobject][ordered]@{ Step = $Step; Status = $Status; Detail = $Detail }
}

function Test-AzlInfrastructureBlank {
    <#
    .SYNOPSIS
        True when the file holds nothing but whitespace and comments.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][string]$Path)
    $lines = @(Get-Content -LiteralPath $Path -ErrorAction Stop | Where-Object { $_.Trim() -and -not $_.TrimStart().StartsWith('#') -and $_.Trim() -ne '---' })
    return ($lines.Count -eq 0)
}

function Read-AzlPreparationFile {
    # The file as a map, or $null when it cannot be parsed (the Validate step then reports why).
    param([string]$Path)
    try { Import-Module powershell-yaml; ConvertFrom-Yaml -Yaml (Get-Content -LiteralPath $Path -Raw) -Ordered } catch { $null }
}

function Get-AzlRegistryVersion {
    <#
    .SYNOPSIS
        The infrastructure schema version the registry is at (_metadata.infrastructure_schema_version), read from the file text.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$RegistryPath = [IO.Path]::Combine((Get-AzlToolkitRoot), 'config', 'variables', 'schema', 'master-registry.yaml'))
    $m = Select-String -LiteralPath $RegistryPath -Pattern '^\s+infrastructure_schema_version:\s*"([0-9.]+)"' | Select-Object -First 1
    if (-not $m) { throw "The registry $RegistryPath has no _metadata.infrastructure_schema_version." }
    $m.Matches[0].Groups[1].Value
}

function Get-AzlRegistryGap {
    <#
    .SYNOPSIS
        The keys of the generated schema that the registry lacks or disagrees on (the check Compare-InfrastructureSchemaToRegistry.ps1 makes).
    #>
    [CmdletBinding()]
    param()
    $dir = [IO.Path]::Combine((Get-AzlToolkitRoot), 'config', 'variables')
    Import-Module ([IO.Path]::Combine($dir, 'scripts', 'VariableRegistry.psm1')) -Force
    $registry = @(Get-RegistryVariable -Path ([IO.Path]::Combine($dir, 'schema', 'master-registry.yaml')))
    $schema = @(Get-InfrastructureSchemaVariable -SchemaPath ([IO.Path]::Combine($dir, 'schema', 'infrastructure.schema.json')))
    $cmp = Compare-RegistryToSchema -Registry $registry -Schema $schema
    [pscustomobject]@{ Missing = @($cmp.Missing).Count; Conflict = @($cmp.Conflict).Count }
}

function Invoke-AzlDiscoveryWriteBack {
    <#
    .SYNOPSIS
        Runs Update-InfrastructureYml-FromDiscovery.ps1 in its own process: a preview, or with -Apply the write.
    .DESCRIPTION
        The only way this module changes the file. The updater ends with exit, so it runs in a child process. With -Apply it is given
        -Apply -Force (this module's caller has already confirmed through ShouldProcess). Returns ExitCode and the last lines of output.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$InfrastructureFile,
        [string]$DiscoveryPath,
        [switch]$Apply
    )
    $updater = [IO.Path]::Combine((Get-AzlToolkitRoot), 'scripts', 'deploy', '04-cluster-deployment', 'phase-01-hardware-provisioning', 'task-02-hardware-discovery-via-dell-redfish-api', 'powershell', 'Update-InfrastructureYml-FromDiscovery.ps1')
    $arguments = @('-NoProfile', '-File', $updater, '-InfrastructureFile', $InfrastructureFile)
    if ($DiscoveryPath) { $arguments += @('-DiscoveryPath', $DiscoveryPath) }
    if ($Apply) { $arguments += @('-Apply', '-Force') }
    $output = @(& pwsh @arguments 2>&1 | ForEach-Object { "$_" })
    [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = @($output | Select-Object -Last 8) }
}

function Get-AzlValidationStep {
    # One Validate step from the findings of Test-AzlInfrastructure.
    param([string]$Name, [string]$Path)
    $findings = @(Test-AzlInfrastructure -Path $Path)
    $errors = @($findings | Where-Object Severity -EQ 'error')
    $warnings = @($findings | Where-Object Severity -EQ 'warning')
    $status = if ($errors.Count -gt 0) { 'Fail' } elseif ($warnings.Count -gt 0) { 'Warn' } else { 'Pass' }
    $step = New-AzlPreparationStep $Name $status ("{0} error(s), {1} warning(s)" -f $errors.Count, $warnings.Count)
    [pscustomobject]@{ Step = $step; Findings = $findings; Errors = $errors }
}

function Invoke-AzlInfrastructurePreparation {
    <#
    .SYNOPSIS
        Takes an infrastructure.yml through the ordered steps and returns the steps, the findings still open and the result.
    .PARAMETER InfrastructureFile
        The file: a Trailwright export, or a blank file.
    .PARAMETER DiscoveryPath
        The discovery folder or file. Default: the folder Resolve-AzlDiscoveryDirectory names for the file.
    .PARAMETER SeedFromExample
        When the file is blank, start it from config/variables/examples/infrastructure.ztp.example.yml (its placeholder values are
        reported by the validator, so the file does not pass until they are replaced).
    .PARAMETER SkipRegistryCheck
        Leave out step 3 (it reads the registry, which takes some seconds).
    .PARAMETER Apply
        Write the discovered values (the updater's -Apply path). Without it the discovery step is a preview.
    .OUTPUTS
        Steps (the step objects), Open (the error findings of the last validation), Passed (true when no step failed).
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$InfrastructureFile,
        [string]$DiscoveryPath,
        [switch]$SeedFromExample,
        [switch]$SkipRegistryCheck,
        [switch]$Apply
    )
    $steps = [System.Collections.Generic.List[object]]::new()
    $open = @()
    $finish = {
        [pscustomobject]@{ Steps = @($steps); Open = @($open); Passed = (@($steps | Where-Object Status -EQ 'Fail').Count -eq 0) }
    }

    # 1 Read
    if (-not (Test-Path -LiteralPath $InfrastructureFile -PathType Leaf)) {
        $steps.Add((New-AzlPreparationStep '1 Read' 'Fail' "The file '$InfrastructureFile' does not exist. Create a blank file, or export one from Trailwright."))
        return (& $finish)
    }
    if (Test-AzlInfrastructureBlank -Path $InfrastructureFile) {
        if ($SeedFromExample) {
            $example = [IO.Path]::Combine((Get-AzlToolkitRoot), 'config', 'variables', 'examples', 'infrastructure.ztp.example.yml')
            if ($PSCmdlet.ShouldProcess($InfrastructureFile, 'Start the blank file from the ZTP example')) {
                Copy-Item -LiteralPath $example -Destination $InfrastructureFile -Force
                $steps.Add((New-AzlPreparationStep '1 Read' 'Warn' 'The file was blank; it now holds the ZTP example. Replace every placeholder value.'))
            }
            else {
                $steps.Add((New-AzlPreparationStep '1 Read' 'Fail' 'The file is blank; it would be started from the ZTP example. The later steps are not run.'))
                return (& $finish)
            }
        }
        else {
            $steps.Add((New-AzlPreparationStep '1 Read' 'Fail' 'The file is blank. Export it from Trailwright, copy config/variables/examples/infrastructure.ztp.example.yml, or run again with -SeedFromExample.'))
            return (& $finish)
        }
    }
    else { $steps.Add((New-AzlPreparationStep '1 Read' 'Pass' 'The file has content.')) }

    $infra = Read-AzlPreparationFile -Path $InfrastructureFile

    # 2 Validate
    try { $first = Get-AzlValidationStep '2 Validate' $InfrastructureFile }
    catch { $steps.Add((New-AzlPreparationStep '2 Validate' 'Fail' "The file cannot be checked: $($_.Exception.Message)")); return (& $finish) }
    $steps.Add($first.Step)
    $open = $first.Errors

    # 3 Registry
    if ($SkipRegistryCheck) { $steps.Add((New-AzlPreparationStep '3 Registry' 'Skipped' 'Left out with -SkipRegistryCheck.')) }
    else {
        try {
            $registryVersion = [version](Get-AzlRegistryVersion)
            $fileVersionText = if ($infra -is [System.Collections.IDictionary]) { [string](Get-AzlInfrastructureValue -Infrastructure $infra -Path '_metadata.schema_version') } else { '' }
            $problems = [System.Collections.Generic.List[string]]::new()
            $fileVersion = $null
            if ([version]::TryParse($fileVersionText, [ref]$fileVersion)) {
                if ($fileVersion -gt $registryVersion) { $problems.Add("The file is schema $fileVersion, newer than the registry ($registryVersion).") }
            }
            else { $problems.Add("_metadata.schema_version '$fileVersionText' is not a version.") }
            $gap = Get-AzlRegistryGap
            if ($gap.Missing -gt 0 -or $gap.Conflict -gt 0) { $problems.Add("The registry and the generated schema differ ($($gap.Missing) missing, $($gap.Conflict) in conflict): run the generators.") }
            if ($problems.Count -gt 0) { $steps.Add((New-AzlPreparationStep '3 Registry' 'Fail' ($problems -join ' '))) }
            else { $steps.Add((New-AzlPreparationStep '3 Registry' 'Pass' "The file (schema $fileVersionText) is not newer than the registry ($registryVersion); no gap to the generated schema.")) }
        }
        catch { $steps.Add((New-AzlPreparationStep '3 Registry' 'Fail' "The registry check failed: $($_.Exception.Message)")) }
    }

    # 4 Discovery
    if (-not $DiscoveryPath -and $infra -is [System.Collections.IDictionary]) {
        $DiscoveryPath = Resolve-AzlDiscoveryDirectory -Infrastructure $infra -InfrastructureFile $InfrastructureFile
    }
    $hasDiscovery = $DiscoveryPath -and (Test-Path -LiteralPath $DiscoveryPath) -and
    @(if (Test-Path -LiteralPath $DiscoveryPath -PathType Leaf) { 1 } else { Get-ChildItem -LiteralPath $DiscoveryPath -File -ErrorAction SilentlyContinue | Where-Object Extension -In '.json', '.yml', '.yaml' }).Count -gt 0
    if (-not $hasDiscovery) {
        $steps.Add((New-AzlPreparationStep '4 Discovery' 'Skipped' "No discovery output at '$DiscoveryPath'. Run Invoke-HardwareDiscovery.ps1 or Get-HardwareInventory.ps1, then run this again."))
    }
    else {
        $write = $Apply.IsPresent -and $PSCmdlet.ShouldProcess($InfrastructureFile, "Write the discovered values from '$DiscoveryPath' (Update-InfrastructureYml-FromDiscovery.ps1 -Apply)")
        $result = Invoke-AzlDiscoveryWriteBack -InfrastructureFile $InfrastructureFile -DiscoveryPath $DiscoveryPath -Apply:$write
        $mode = if ($write) { 'written' } else { 'previewed, nothing written' }
        if ($result.ExitCode -eq 0) { $steps.Add((New-AzlPreparationStep '4 Discovery' 'Pass' "The discovered values were $mode.")) }
        else { $steps.Add((New-AzlPreparationStep '4 Discovery' 'Fail' ("The updater ended with exit code $($result.ExitCode) ($mode): " + (@($result.Output) -join ' | ')))) }
    }

    # 5 Validate again
    try { $final = Get-AzlValidationStep '5 Validate (after discovery)' $InfrastructureFile }
    catch { $steps.Add((New-AzlPreparationStep '5 Validate (after discovery)' 'Fail' "The file cannot be checked: $($_.Exception.Message)")); return (& $finish) }
    $steps.Add($final.Step)
    $open = $final.Errors

    # 6 Scope
    if ($infra -is [System.Collections.IDictionary]) {
        $scope = Get-AzlInfrastructureScope -Infrastructure $infra
        if ($scope -in 'full', 'ztp') { $steps.Add((New-AzlPreparationStep '6 Scope' 'Pass' "_metadata.scope is $scope.")) }
        else { $steps.Add((New-AzlPreparationStep '6 Scope' 'Warn' "_metadata.scope is $scope, a planning scope. Set it to full (or ztp) once the file is complete, before the ZTP run.")) }
    }
    return (& $finish)
}

Export-ModuleMember -Function Invoke-AzlInfrastructurePreparation, Invoke-AzlDiscoveryWriteBack, Test-AzlInfrastructureBlank, Get-AzlRegistryVersion, Get-AzlRegistryGap
