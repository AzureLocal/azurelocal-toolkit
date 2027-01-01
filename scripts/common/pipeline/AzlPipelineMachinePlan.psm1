#Requires -Version 7.0
<#
.SYNOPSIS
    The plan of a run that also installs the machines: which checks need the installed machines, and what can be checked without them.

.DESCRIPTION
    In mode Plan nothing is installed. When zero touch provisioning is part of the same run, the machines still run what they ran before (or nothing),
    and their Azure Arc machines are not there yet, or are those of the installation that zero touch provisioning replaces. A later stage that reads the
    machines would then fail for that reason alone, or would check the wrong installation.

    The stage workflows call these functions only in that case (input machines_not_installed together with mode Plan). They never run in a mode that
    changes something, and not in a plan that starts after zero touch provisioning: there every check is made, as when the stage runs alone.

    Get-AzlPipelineMachineCheck                 the preconditions of the cluster deployment that need the installed machines, each with the reason.
    Write-AzlPipelineMachineCheckSetting        gives those names to the deployment run as its setting skipPreconditions (the documented
                                                deployment.skip_preconditions), on top of what the infrastructure file already skips, and writes them on
                                                the run page. Every other precondition runs and can fail.
    Write-AzlPipelineOsConfigurationInputCheck  checks the input of the OS configuration that needs no machine: the infrastructure file, and that the
                                                password of the local administrator can be read. It writes the summary the plan job publishes.

    Nothing here changes Azure or a machine. No secret value is returned, written or logged.
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', 'infrastructure', 'AzlInfrastructure.psm1'))
Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', 'secrets', 'AzlSecret.psm1'))

$script:Why = 'Zero touch provisioning is part of this run, and a plan installs nothing, so the machines do not run the new operating system yet.'
$script:HowToCheck = 'Mode `Deploy` makes these checks after the installation. To see them in a plan, install the machines first, then start a run in mode `Plan` with `start_at` `os-configuration`.'

function Get-AzlPipelineMachineCheck {
    <#
    .SYNOPSIS
        The preconditions of the cluster deployment that need the installed machines, for one infrastructure file: Name and Reason of each.

    .DESCRIPTION
        SbeValidatedWithSolution is in the list only when deployment.solution_version does not give the full solution version: the check then takes it from
        the installed machines. With the version in the file it needs no machine, and it runs.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Infrastructure)
    [pscustomobject]@{ Name = 'ArcMachinesConnected'; Reason = 'the installation registers the machines in Azure Arc' }
    [pscustomobject]@{ Name = 'ArcMachineNaming'; Reason = 'Azure names the Arc machines during the installation' }
    [pscustomobject]@{ Name = 'OsConfigurationConverged'; Reason = 'the OS configuration has not run on the new installation, so there is no report' }
    [pscustomobject]@{ Name = 'OsBuildConsistent'; Reason = 'the build of the operating system is read from the installed machines' }
    if ([string](Get-AzlInfrastructureValue -Infrastructure $Infrastructure -Path 'deployment.solution_version') -notmatch '^\d+\.\d+\.\d+\.\d+$') {
        [pscustomobject]@{ Name = 'SbeValidatedWithSolution'; Reason = 'the solution version comes from the installed machines (deployment.solution_version in the file makes this check possible now)' }
    }
}

function Write-AzlPipelineMachineCheckSetting {
    <#
    .SYNOPSIS
        Writes the settings file that leaves out the preconditions of Get-AzlPipelineMachineCheck, and says so on the run page.

    .DESCRIPTION
        The settings file of a deployment run replaces the list of the infrastructure file, so the names of deployment.skip_preconditions are kept in it.
        Other settings that are already in the settings file are kept too.

    .PARAMETER SettingsFile
        The JSON settings file (-SettingsFile of the deployment script). Created when it is not there.

    .PARAMETER SummaryFile
        The Markdown file the text is appended to (GITHUB_STEP_SUMMARY).

    .OUTPUTS
        The checks that are left out (Name, Reason).
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string]$InfrastructureFile,
        [Parameter(Mandatory)][string]$SettingsFile,
        [string]$SummaryFile = ''
    )
    # Only read here: the deployment script checks the file itself and fails on an error in it.
    $infrastructure = Import-AzlInfrastructure -Path $InfrastructureFile -SkipValidation
    $checks = @(Get-AzlPipelineMachineCheck -Infrastructure $infrastructure)

    $settings = if (Test-Path -LiteralPath $SettingsFile -PathType Leaf) { Get-Content -LiteralPath $SettingsFile -Raw | ConvertFrom-Json -AsHashtable -Depth 10 } else { @{} }
    # Three lists in one: ForEach-Object takes each list apart (a list from the file arrives as one object).
    $lists = (Get-AzlInfrastructureValue -Infrastructure $infrastructure -Path 'deployment.skip_preconditions'), $settings['skipPreconditions'], $checks.Name
    $settings['skipPreconditions'] = @($lists | ForEach-Object { $_ } | Where-Object { $_ } | ForEach-Object { [string]$_ } | Select-Object -Unique)
    ConvertTo-Json -InputObject $settings -Depth 10 | Set-Content -LiteralPath $SettingsFile

    $text = @(
        '## Cluster deployment: not checked in this plan'
        ''
        $script:Why
        ''
        '| Check | Why it was not made |'
        '| --- | --- |'
        $checks | ForEach-Object { "| ``$($_.Name)`` | $($_.Reason) |" }
        ''
        "Every other check is made, and its result is below. $script:HowToCheck"
        ''
    )
    if ($SummaryFile) { Add-Content -LiteralPath $SummaryFile -Value $text }
    foreach ($c in $checks) { Write-Information -MessageData "not checked: $($c.Name) ($($c.Reason))" -InformationAction Continue }
    return $checks
}

function Write-AzlPipelineOsConfigurationInputCheck {
    <#
    .SYNOPSIS
        Checks what the OS configuration needs apart from the machines, and writes summary.md of the plan. Returns Passed and Problems.

    .DESCRIPTION
        Two checks, the ones Invoke-AzureLocalOsConfiguration.ps1 makes before it opens a session: the infrastructure file is valid (schema and rules, the
        rules of the connection to the nodes included), and the secret of identity.local_admin.password can be read. The secret is read to prove that it can
        be read, then discarded.

    .PARAMETER ReportDirectory
        The folder of the plan report. summary.md is written there; the job publishes it.
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][string]$InfrastructureFile,
        [Parameter(Mandatory)][string]$ReportDirectory
    )
    $problems = [System.Collections.Generic.List[string]]::new()
    $rows = [System.Collections.Generic.List[string]]::new()
    $infrastructure = $null
    try {
        $infrastructure = Import-AzlInfrastructure -Path $InfrastructureFile
        $rows.Add('| The infrastructure file (schema and rules, the connection to the nodes included) | passed |')
    }
    catch {
        $problems.Add($_.Exception.Message)
        $rows.Add('| The infrastructure file (schema and rules, the connection to the nodes included) | **failed**: see the log of this job |')
    }
    if ($infrastructure) {
        $secret = Test-AzlSecretReference -Reference ([string](Get-AzlInfrastructureValue -Infrastructure $infrastructure -Path 'identity.local_admin.password')) -Infrastructure $infrastructure -Detailed
        if ($secret.Resolvable) { $rows.Add('| The password of the local administrator (`identity.local_admin.password`) can be read | passed |') }
        else {
            $problems.Add("identity.local_admin.password cannot be read: $($secret.Message)")
            $rows.Add('| The password of the local administrator (`identity.local_admin.password`) can be read | **failed**: see the log of this job |')
        }
    }
    else { $rows.Add('| The password of the local administrator (`identity.local_admin.password`) can be read | not checked: the file has errors |') }

    $text = @(
        '**The machines were not checked.** ' + $script:Why
        ''
        '| Checked now | Result |'
        '| --- | --- |'
        $rows
        ''
        '| Not checked | Why |'
        '| --- | --- |'
        '| The connection to each machine and its identity | the new operating system is not installed |'
        '| The Azure Arc machine of each node | the installation creates it |'
        '| What the OS configuration would change on each machine | it is compared with the installed machine |'
        '| The wipe list (`os_configuration.clear_storage`) | the disks are read from the installed machine |'
        ''
        $script:HowToCheck
    )
    $null = New-Item -ItemType Directory -Path $ReportDirectory -Force
    Set-Content -LiteralPath (Join-Path $ReportDirectory 'summary.md') -Value $text
    [pscustomobject]@{ Passed = ($problems.Count -eq 0); Problems = $problems.ToArray() }
}

Export-ModuleMember -Function Get-AzlPipelineMachineCheck, Write-AzlPipelineMachineCheckSetting, Write-AzlPipelineOsConfigurationInputCheck
