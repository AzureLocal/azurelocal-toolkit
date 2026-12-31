#Requires -Version 7.0
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }, powershell-yaml
# The one-run cluster deployment (pipelines/github-actions/deploy-cluster.yml): the stage table, the start-at and stop-after resolver, the lookup of
# an earlier run's artifact, and the workflow file itself. Nothing is contacted: the GitHub REST API is mocked.
# Run: Import-Module Pester -RequiredVersion 5.9.1; Invoke-Pester ./tests/pipelines/DeployClusterStages.Tests.ps1
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Pester scopes.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test helpers build in-memory fakes and temporary files.')]
param()

BeforeDiscovery {
    $script:StageIds = 'ztp', 'os-configuration', 'pre-cluster-verification', 'cluster-deployment', 'post-deployment'
    $script:StageCases = @(
        @{ Id = 'ztp'; File = 'ztp.yml'; Number = 1 }
        @{ Id = 'os-configuration'; File = 'os-configuration.yml'; Number = 2 }
        @{ Id = 'pre-cluster-verification'; File = 'pre-cluster-verification.yml'; Number = 3 }
        @{ Id = 'cluster-deployment'; File = 'arm-deployment.yml'; Number = 4 }
        @{ Id = 'post-deployment'; File = 'post-deployment.yml'; Number = 5 }
    )
    $script:AloneCases = $script:StageIds | Where-Object { $_ -ne 'post-deployment' } | ForEach-Object { @{ Id = $_ } }
}

BeforeAll {
    $script:Repo = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..'))
    Import-Module powershell-yaml
    $script:Folder = [IO.Path]::Combine($script:Repo, 'scripts', 'common', 'pipeline')
    Import-Module ([IO.Path]::Combine($script:Folder, 'AzlPipelineStage.psm1')) -Force
    $script:Entry = [IO.Path]::Combine($script:Folder, 'Resolve-AzlPipelineStage.ps1')
    $script:Workflows = [IO.Path]::Combine($script:Repo, 'pipelines', 'github-actions')
    function Get-Workflow([string]$Name) { ConvertFrom-Yaml ([IO.File]::ReadAllText([IO.Path]::Combine($script:Workflows, $Name))) -Ordered }
    # powershell-yaml reads the key "on" of a workflow as the boolean true
    function Get-On($Doc) { if ($Doc.Contains('on')) { $Doc['on'] } else { $Doc[$true] } }
    $script:Simplified = @{ scenario = @{ os_install = 'simplified' } }
    $script:Iso = @{ scenario = @{ os_install = 'iso' } }
    function New-File([string]$OsInstall = 'simplified') {
        $file = Join-Path $TestDrive "infra-$([guid]::NewGuid().ToString('N').Substring(0, 6)).yml"
        Set-Content -LiteralPath $file -Value "scenario:`n  os_install: $OsInstall`n"
        $file
    }
    function Invoke-Entry([hashtable]$Arguments) {
        $out = Join-Path $TestDrive "out-$([guid]::NewGuid().ToString('N').Substring(0, 6)).txt"
        $summary = Join-Path $TestDrive "summary-$([guid]::NewGuid().ToString('N').Substring(0, 6)).md"
        $global:LASTEXITCODE = $null
        $text = (& $script:Entry @Arguments -OutputFile $out -SummaryFile $summary 6>&1 3>&1 2>&1 | ForEach-Object { "$_" }) -join "`n"
        $values = @{}
        if (Test-Path -LiteralPath $out) { foreach ($line in Get-Content -LiteralPath $out) { $name, $value = $line -split '=', 2; $values[$name] = $value } }
        [pscustomobject]@{ ExitCode = $LASTEXITCODE; Text = $text; Values = $values; Summary = $(if (Test-Path -LiteralPath $summary) { Get-Content -LiteralPath $summary -Raw } else { '' }) }
    }
}

Describe 'The stage table (PipelineStages.psd1)' {
    It 'lists the five stages in order, numbered from 1, and stops after the cluster deployment by default' {
        $table = Get-AzlPipelineStageTable
        @($table['Stages'] | ForEach-Object { $_['Id'] }) | Should -Be @('ztp', 'os-configuration', 'pre-cluster-verification', 'cluster-deployment', 'post-deployment')
        @($table['Stages'] | ForEach-Object { $_['Number'] }) | Should -Be @(1, 2, 3, 4, 5)
        $table['DefaultStopAfter'] | Should -Be 'cluster-deployment'
        $table['FirstStage'] | Should -Be 'first'
    }

    It 'names an entry script that exists for every stage of the toolkit' {
        foreach ($s in (Get-AzlPipelineStageTable)['Stages']) {
            if ([string]$s['EntryPoint'] -like 'azurelocal-ztp:*') { continue }   # the zero touch provisioning repository
            (Test-Path -LiteralPath ([IO.Path]::Combine($script:Repo, $s['EntryPoint'])) -PathType Leaf) | Should -BeTrue -Because $s['EntryPoint']
        }
    }

    It 'refuses a table with a stage named twice, numbers out of order or a default stop that is not a stage' {
        $bad = Join-Path $TestDrive 'twice.psd1'
        Set-Content -LiteralPath $bad -Value "@{ Stages = @(@{ Id = 'a'; Number = 1; Name = 'A'; EntryPoint = 'x'; PlanMode = 'Plan'; DeployMode = 'Apply' }, @{ Id = 'a'; Number = 2; Name = 'A'; EntryPoint = 'x'; PlanMode = 'Plan'; DeployMode = 'Apply' }); DefaultStopAfter = 'a'; FirstStage = 'first' }"
        { Get-AzlPipelineStageTable -Path $bad } | Should -Throw '*twice*'
        Set-Content -LiteralPath $bad -Value "@{ Stages = @(@{ Id = 'a'; Number = 2; Name = 'A'; EntryPoint = 'x'; PlanMode = 'Plan'; DeployMode = 'Apply' }); DefaultStopAfter = 'a'; FirstStage = 'first' }"
        { Get-AzlPipelineStageTable -Path $bad } | Should -Throw '*in order*'
        Set-Content -LiteralPath $bad -Value "@{ Stages = @(@{ Id = 'a'; Number = 1; Name = 'A'; EntryPoint = 'x'; PlanMode = 'Plan'; DeployMode = 'Apply' }); DefaultStopAfter = 'b'; FirstStage = 'first' }"
        { Get-AzlPipelineStageTable -Path $bad } | Should -Throw '*is not a stage*'
    }
}

Describe 'Resolve-AzlPipelineStage: which stages one run does' {
    It 'by default runs zero touch provisioning to the cluster deployment and leaves post-deployment out' {
        $r = Resolve-AzlPipelineStage -Infrastructure $script:Simplified
        $r.Stages | Should -Be @('ztp', 'os-configuration', 'pre-cluster-verification', 'cluster-deployment')
        $r.Mode | Should -Be 'Plan'
        ($r.Rows | Where-Object Id -EQ 'post-deployment').Runs | Should -BeFalse
        ($r.Rows | Where-Object Id -EQ 'post-deployment').Reason | Should -Be 'after the stop (cluster-deployment)'
    }

    It 'runs the plan mode of every stage in mode Plan and the working mode in mode Deploy' {
        @((Resolve-AzlPipelineStage -Infrastructure $script:Simplified -Mode Plan).Rows | Where-Object Runs | ForEach-Object StageMode) | Should -Be @('Plan', 'Plan', 'Plan', 'Plan')
        @((Resolve-AzlPipelineStage -Infrastructure $script:Simplified -Mode Deploy -StopAfter post-deployment).Rows | ForEach-Object StageMode) | Should -Be @('Execute', 'Apply', 'Verify', 'ValidateAndDeploy', 'Apply')
    }

    It 'runs <Id> alone when start at and stop after both name it' -ForEach $script:AloneCases {
        $r = Resolve-AzlPipelineStage -Infrastructure $script:Simplified -StartAt $Id -StopAfter $Id -Mode Deploy
        $r.Stages | Should -Be @($Id)
        @($r.Rows | Where-Object Runs).Count | Should -Be 1
    }

    It 'runs a range: start at os-configuration, stop after pre-cluster-verification' {
        $r = Resolve-AzlPipelineStage -Infrastructure $script:Simplified -StartAt os-configuration -StopAfter pre-cluster-verification
        $r.Stages | Should -Be @('os-configuration', 'pre-cluster-verification')
        ($r.Rows | Where-Object Id -EQ 'ztp').Reason | Should -Be 'before the start (os-configuration)'
    }

    It 'leaves zero touch provisioning out when the operating system is installed from an ISO, and starts at the OS configuration' {
        $r = Resolve-AzlPipelineStage -Infrastructure $script:Iso
        $r.Stages | Should -Be @('os-configuration', 'pre-cluster-verification', 'cluster-deployment')
        $r.StartAt | Should -Be 'os-configuration'
        ($r.Rows | Where-Object Id -EQ 'ztp').Runs | Should -BeFalse
    }

    It 'refuses a start at a stage that does not apply to the file' {
        { Resolve-AzlPipelineStage -Infrastructure $script:Iso -StartAt ztp } | Should -Throw "*cannot be met*scenario.os_install is 'iso'*"
    }

    It 'refuses a start that comes after the stop, and a name that is not a stage' {
        { Resolve-AzlPipelineStage -Infrastructure $script:Simplified -StartAt cluster-deployment -StopAfter os-configuration } | Should -Throw '*comes after stop after*'
        { Resolve-AzlPipelineStage -Infrastructure $script:Simplified -StartAt nowhere } | Should -Throw "*'nowhere' is not a stage*"
        { Resolve-AzlPipelineStage -Infrastructure $script:Simplified -StopAfter first } | Should -Throw "*'first' is not a stage*"
    }

    It 'runs post-deployment only when the stop is moved to it' {
        (Resolve-AzlPipelineStage -Infrastructure $script:Simplified -StopAfter post-deployment).Stages | Should -Contain 'post-deployment'
        (Resolve-AzlPipelineStage -Infrastructure $script:Simplified -StartAt post-deployment -StopAfter post-deployment).Stages | Should -Be @('post-deployment')
    }
}

Describe 'Find-AzlGitHubArtifactRun: the newest run that holds an artifact (one read)' {
    It 'returns the run of the newest artifact that has not expired, on the branch asked for' {
        Mock Invoke-RestMethod -ModuleName AzlPipelineStage {
            [pscustomobject]@{ artifacts = @(
                    [pscustomobject]@{ name = 'ztp-handoff'; expired = $false; created_at = '2026-01-02T10:00:00Z'; workflow_run = [pscustomobject]@{ id = 111; head_branch = 'main' } }
                    [pscustomobject]@{ name = 'ztp-handoff'; expired = $false; created_at = '2026-01-05T10:00:00Z'; workflow_run = [pscustomobject]@{ id = 222; head_branch = 'main' } }
                    [pscustomobject]@{ name = 'ztp-handoff'; expired = $true; created_at = '2026-01-09T10:00:00Z'; workflow_run = [pscustomobject]@{ id = 333; head_branch = 'main' } }
                    [pscustomobject]@{ name = 'ztp-handoff'; expired = $false; created_at = '2026-01-08T10:00:00Z'; workflow_run = [pscustomobject]@{ id = 444; head_branch = 'other' } }
                )
            }
        }
        $found = Find-AzlGitHubArtifactRun -Repository 'improbability-cloud/iic-azurelocal' -Name 'ztp-handoff' -Token 'not-a-token' -Branch 'main'
        $found.RunId | Should -Be '222'
        Should -Invoke Invoke-RestMethod -ModuleName AzlPipelineStage -Times 1 -Exactly -ParameterFilter {
            $Method -eq 'Get' -and $Uri -eq 'https://api.github.com/repos/improbability-cloud/iic-azurelocal/actions/artifacts?name=ztp-handoff&per_page=100' -and $Headers['Authorization'] -eq 'Bearer not-a-token'
        }
    }

    It 'returns an empty run ID when there is none, and when the read fails (a warning, not an error)' {
        Mock Invoke-RestMethod -ModuleName AzlPipelineStage { [pscustomobject]@{ artifacts = @() } }
        (Find-AzlGitHubArtifactRun -Repository 'o/r' -Name 'ztp-handoff' -Token 'not-a-token').RunId | Should -Be ''
        Mock Invoke-RestMethod -ModuleName AzlPipelineStage { throw 'Response status code does not indicate success: 403.' }
        $found = Find-AzlGitHubArtifactRun -Repository 'o/r' -Name 'ztp-handoff' -Token 'not-a-token' 3>&1
        @($found | Where-Object { $_ -is [Management.Automation.WarningRecord] }).Count | Should -Be 1
        ($found | Where-Object { $_ -isnot [Management.Automation.WarningRecord] }).RunId | Should -Be ''
    }
}

Describe 'Resolve-AzlPipelineStage.ps1: what job 0 of the one-run workflow writes' {
    It 'writes the stages, the mode of each stage and a table for the run page (mode Plan passes no run ID)' {
        $r = Invoke-Entry @{ InfrastructureFile = (New-File); RunId = '900' }
        $r.ExitCode | Should -Be 0 -Because $r.Text
        $r.Values['stages'] | Should -Be '["ztp","os-configuration","pre-cluster-verification","cluster-deployment"]'
        $r.Values['mode'] | Should -Be 'Plan'
        $r.Values['ztp_mode'] | Should -Be 'Plan'
        $r.Values['cluster_deployment_mode'] | Should -Be 'Plan'
        $r.Values['post_deployment_mode'] | Should -Be ''
        $r.Values['handoff_run_id'] | Should -Be ''
        $r.Values['os_configuration_run_id'] | Should -Be ''
        $r.Summary | Should -Match '\*\*Mode Plan: nothing is changed\.\*\*'
        $r.Summary | Should -Match '\| 5 \| Post-deployment \(`post-deployment`\) \| no \|  \| after the stop \(cluster-deployment\) \|'
    }

    It 'in mode Deploy passes this run as the source of the files a stage of the run produces' {
        $r = Invoke-Entry @{ InfrastructureFile = (New-File); Mode = 'Deploy'; RunId = '900' }
        $r.ExitCode | Should -Be 0 -Because $r.Text
        $r.Values['ztp_mode'] | Should -Be 'Execute'
        $r.Values['os_configuration_mode'] | Should -Be 'Apply'
        $r.Values['pre_cluster_verification_mode'] | Should -Be 'Verify'
        $r.Values['cluster_deployment_mode'] | Should -Be 'ValidateAndDeploy'
        $r.Values['handoff_run_id'] | Should -Be '900'
        $r.Values['os_configuration_run_id'] | Should -Be '900'
    }

    It 'a single stage is the only one in the list, and a stage whose producer is not in the run gets no run ID without a repository to search' {
        $r = Invoke-Entry @{ InfrastructureFile = (New-File); Mode = 'Deploy'; StartAt = 'cluster-deployment'; StopAfter = 'cluster-deployment'; RunId = '900' }
        $r.ExitCode | Should -Be 0 -Because $r.Text
        $r.Values['stages'] | Should -Be '["cluster-deployment"]'
        $r.Values['os_configuration_run_id'] | Should -Be ''
        $r.Summary | Should -Match 'os-configuration-report` \| not looked up'
    }

    It 'exits 2 and writes nothing for a choice that cannot be met or a file that is not there' {
        $r = Invoke-Entry @{ InfrastructureFile = (New-File); StartAt = 'post-deployment'; StopAfter = 'ztp' }
        $r.ExitCode | Should -Be 2
        $r.Text | Should -Match 'comes after stop after'
        $r.Values.Count | Should -Be 0
        (Invoke-Entry @{ InfrastructureFile = (New-File -OsInstall 'iso'); StartAt = 'ztp' }).ExitCode | Should -Be 2
        (Invoke-Entry @{ InfrastructureFile = (Join-Path $TestDrive 'absent.yml') }).ExitCode | Should -Be 2
    }
}

Describe 'deploy-cluster.yml: one run, any stage or range, no run ID typed' {
    BeforeAll {
        $script:Doc = Get-Workflow 'deploy-cluster.yml'
        $script:Inputs = (Get-On $script:Doc)['workflow_dispatch']['inputs']
        $script:Table = Get-AzlPipelineStageTable
        $script:Ids = @($script:Table['Stages'] | ForEach-Object { [string]$_['Id'] })
    }

    It 'is started by hand only, and every input has a default, so nothing is typed' {
        @((Get-On $script:Doc).Keys) | Should -Be @('workflow_dispatch')
        foreach ($name in $script:Inputs.Keys) { $script:Inputs[$name].Contains('default') | Should -BeTrue -Because $name }
        @($script:Inputs.Keys | Where-Object { $_ -match 'run_id' }) | Should -BeNullOrEmpty -Because 'no run ID is typed'
        @($script:Inputs.Keys | Where-Object { $_ -match 'infrastructure|environment|runner' }) | Should -BeNullOrEmpty -Because 'the file, the environments and the runner are settings, never a run parameter'
    }

    It 'defaults to mode Plan, to the first stage and to a stop after the cluster deployment' {
        $script:Inputs['mode']['default'] | Should -Be 'Plan'
        @($script:Inputs['mode']['options']) | Should -Be @('Plan', 'Deploy')
        $script:Inputs['start_at']['default'] | Should -Be $script:Table['FirstStage']
        $script:Inputs['stop_after']['default'] | Should -Be $script:Table['DefaultStopAfter']
    }

    It 'offers exactly the stages of the stage table as start at and stop after' {
        @($script:Inputs['start_at']['options']) | Should -Be (@($script:Table['FirstStage']) + $script:Ids)
        @($script:Inputs['stop_after']['options']) | Should -Be $script:Ids
    }

    It 'names the run so the Actions page shows the mode and the range' {
        $script:Doc['run-name'] | Should -Match '\$\{\{ inputs\.mode \}\}'
        $script:Doc['run-name'] | Should -Match '\$\{\{ inputs\.start_at \}\} to \$\{\{ inputs\.stop_after \}\}'
    }

    It 'job 0 checks the infrastructure file and resolves the stages, and binds no environment' {
        $plan = $script:Doc['jobs']['plan']
        $plan['name'] | Should -Match '^0 '
        $plan.Contains('environment') | Should -BeFalse
        $text = ($plan['steps'] | ForEach-Object { [string]$_['run'] }) -join "`n"
        $text | Should -Match 'Test-InfrastructureFile\.ps1'
        $text | Should -Match 'Resolve-AzlPipelineStage\.ps1'
        foreach ($o in 'stages', 'ztp_mode', 'os_configuration_mode', 'pre_cluster_verification_mode', 'cluster_deployment_mode', 'post_deployment_mode', 'handoff_run_id', 'os_configuration_run_id') {
            [string]$plan['outputs'][$o] | Should -Be ('${{ steps.resolve.outputs.' + $o + ' }}')
        }
    }

    It 'has no job that waits for a person: the one-run file binds no environment of its own' {
        foreach ($job in $script:Doc['jobs'].Keys) { $script:Doc['jobs'][$job].Contains('environment') | Should -BeFalse -Because $job }
    }

    It 'stage <Id>: job <Number> calls <File>, runs only when the plan lists it, in the mode the plan gives' -ForEach $script:StageCases {
        $job = $script:Doc['jobs'][$Id]
        $job | Should -Not -BeNullOrEmpty
        [string]$job['name'] | Should -Match "^$Number "
        $job['uses'] | Should -Be "./.github/workflows/$File"
        $job['secrets'] | Should -Be 'inherit'
        [string]$job['if'] | Should -Match ([regex]::Escape("contains(fromJSON(needs.plan.outputs.stages), '$Id')"))
        [string]$job['if'] | Should -Match ([regex]::Escape("needs.plan.result == 'success'"))
        [string]$job['if'] | Should -Match ([regex]::Escape('!cancelled()'))
        $job['with']['mode'] | Should -Be ('${{ needs.plan.outputs.' + ($Id -replace '-', '_') + '_mode }}')
        # it waits for the plan and for every stage before it, so the stages never run at the same time
        $index = [array]::IndexOf($script:Ids, $Id)
        $expected = @('plan') + @($script:Ids | Select-Object -First $index)
        @($job['needs']) | Should -Be $expected
        # in mode Deploy a failed stage stops the run; in mode Plan every plan still runs
        if ($index -gt 0) { [string]$job['if'] | Should -Match ([regex]::Escape("(inputs.mode == 'Plan' || !contains(needs.*.result, 'failure'))")) }
    }

    It 'stage <Id>: the modes of the stage table are modes <File> accepts' -ForEach $script:StageCases {
        $stage = $script:Table['Stages'] | Where-Object { $_['Id'] -eq $Id }
        $called = Get-Workflow $File
        $on = Get-On $called
        $on.Contains('workflow_call') | Should -BeTrue -Because "$File is called by deploy-cluster.yml"
        $options = @($on['workflow_dispatch']['inputs']['mode']['options'])
        $options | Should -Contain $stage['PlanMode']
        $options | Should -Contain $stage['DeployMode']
        $on['workflow_call']['inputs'].Contains('mode') | Should -BeTrue
        # every value the one-run file passes is an input the called file declares
        foreach ($name in $script:Doc['jobs'][$Id]['with'].Keys) { $on['workflow_call']['inputs'].Contains($name) | Should -BeTrue -Because "$File must declare the input $name" }
    }

    It 'passes the files between the stages without a typed run ID' {
        $jobs = $script:Doc['jobs']
        $jobs['os-configuration']['with']['handoff_run_id'] | Should -Be '${{ needs.plan.outputs.handoff_run_id }}'
        $jobs['pre-cluster-verification']['with']['os_configuration_run_id'] | Should -Be '${{ needs.plan.outputs.os_configuration_run_id }}'
        $jobs['cluster-deployment']['with']['os_configuration_run_id'] | Should -Be '${{ needs.plan.outputs.os_configuration_run_id }}'
        [string]$jobs['cluster-deployment']['with']['pre_cluster_verification_run_id'] | Should -Match "needs\.pre-cluster-verification\.result == 'success' && github\.run_id"
    }

    It 'allows one cluster deployment at a time and never cancels one that runs' {
        $script:Doc['concurrency']['cancel-in-progress'] | Should -BeFalse
        $script:Doc['permissions']['id-token'] | Should -Be 'write'
        $script:Doc['permissions']['actions'] | Should -Be 'read'
    }
}

Describe 'The stage workflows: names that read in order on the run page' {
    It '<File>: every job name starts with the number of the stage, and every step has a name' -ForEach $script:StageCases {
        $doc = Get-Workflow $File
        [string]$doc['run-name'] | Should -Match "^$Number "
        foreach ($job in $doc['jobs'].Keys) {
            $j = $doc['jobs'][$job]
            # the refusal job of an empty approval environment says what it is, without a number
            if ($job -like '*approval-environment-not-set*') { continue }
            [string]$j['name'] | Should -Match "^$Number\.\d " -Because "$File job $job"
            foreach ($step in @($j['steps'])) { [string]$step['name'] | Should -Not -BeNullOrEmpty -Because "$File job $job has a step without a name" }
        }
    }
}
