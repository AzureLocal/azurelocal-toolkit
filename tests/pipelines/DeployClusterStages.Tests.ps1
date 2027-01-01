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
    # The cluster deployment has two engines (input deployment_engine): the job above, and this one for Terraform.
    $script:JobCases = @($script:StageCases | ForEach-Object { $_ + @{ Job = $_.Id } }) + @{ Id = 'cluster-deployment'; File = 'terraform-cluster-deployment.yml'; Number = 4; Job = 'cluster-deployment-terraform' }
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
    It 'writes the stages, the mode of each stage and a table for the run page (a plan makes no file, so mode Plan passes no run ID of this run)' {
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
        $r.Summary | Should -Match 'ztp-handoff` \| none: the stage that makes it only plans in this run'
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

    It 'a run that starts after zero touch provisioning hands the newest handoff and OS configuration report to the later stages, in mode <Mode>' -ForEach @(@{ Mode = 'Deploy' }, @{ Mode = 'Plan' }) {
        Mock Invoke-RestMethod -ModuleName AzlPipelineStage {
            $name = if ($Uri -match 'name=([^&]+)') { $Matches[1] } else { '' }
            $run = if ($name -eq 'ztp-handoff') { 701 } else { 702 }
            [pscustomobject]@{ artifacts = @([pscustomobject]@{ name = $name; expired = $false; created_at = '2026-01-05T10:00:00Z'; workflow_run = [pscustomobject]@{ id = $run; head_branch = 'main' } }) }
        }
        $plan = Resolve-AzlPipelineStage -Infrastructure $script:Simplified -StartAt 'pre-cluster-verification' -StopAfter 'cluster-deployment' -Mode $Mode
        $a = Resolve-AzlPipelineArtifactSource -Plan $plan -RunId '900' -GitHubRepository 'improbability-cloud/iic-azurelocal' -Token 'not-a-token' -Branch 'main'
        $a.RunIds['handoff_run_id'] | Should -Be '701' -Because 'the Arc machine of a node is named by Azure, and only the handoff holds the name'
        $a.RunIds['os_configuration_run_id'] | Should -Be '702'
        $a.Sources['ztp-handoff'] | Should -Match '^run 701 '
    }

    It 'gives the OS configuration alone the newest handoff, and a stage of a full run the handoff of the run itself' {
        Mock Invoke-RestMethod -ModuleName AzlPipelineStage { [pscustomobject]@{ artifacts = @([pscustomobject]@{ name = 'ztp-handoff'; expired = $false; created_at = '2026-01-05T10:00:00Z'; workflow_run = [pscustomobject]@{ id = 701; head_branch = 'main' } }) } }
        $alone = Resolve-AzlPipelineStage -Infrastructure $script:Simplified -StartAt 'os-configuration' -StopAfter 'os-configuration' -Mode Deploy
        (Resolve-AzlPipelineArtifactSource -Plan $alone -RunId '900' -GitHubRepository 'o/r' -Token 'not-a-token').RunIds['handoff_run_id'] | Should -Be '701'
        $full = Resolve-AzlPipelineStage -Infrastructure $script:Simplified -Mode Deploy
        $a = Resolve-AzlPipelineArtifactSource -Plan $full -RunId '900' -GitHubRepository 'o/r' -Token 'not-a-token'
        $a.RunIds['handoff_run_id'] | Should -Be '900'
        $a.RunIds['os_configuration_run_id'] | Should -Be '900'
        Should -Invoke Invoke-RestMethod -ModuleName AzlPipelineStage -Times 1 -Exactly
    }

    It 'looks up no handoff when zero touch provisioning does not apply to the file (an ISO installation has none)' {
        Mock Invoke-RestMethod -ModuleName AzlPipelineStage { [pscustomobject]@{ artifacts = @([pscustomobject]@{ name = 'os-configuration-report'; expired = $false; created_at = '2026-01-05T10:00:00Z'; workflow_run = [pscustomobject]@{ id = 703; head_branch = 'main' } }) } }
        $plan = Resolve-AzlPipelineStage -Infrastructure $script:Iso -StartAt 'cluster-deployment' -StopAfter 'cluster-deployment' -Mode Deploy
        $a = Resolve-AzlPipelineArtifactSource -Plan $plan -RunId '900' -GitHubRepository 'o/r' -Token 'not-a-token'
        $a.RunIds['handoff_run_id'] | Should -Be ''
        $a.Sources.Contains('ztp-handoff') | Should -BeFalse
        $a.RunIds['os_configuration_run_id'] | Should -Be '703'
        Should -Invoke Invoke-RestMethod -ModuleName AzlPipelineStage -Times 1 -Exactly -ParameterFilter { $Uri -match 'name=os-configuration-report' }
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
        foreach ($o in 'stages', 'ztp_mode', 'os_configuration_mode', 'pre_cluster_verification_mode', 'cluster_deployment_mode', 'post_deployment_mode', 'handoff_run_id', 'os_configuration_run_id', 'machines_not_installed') {
            [string]$plan['outputs'][$o] | Should -Be ('${{ steps.resolve.outputs.' + $o + ' }}')
        }
    }

    It 'has no job that waits for a person: the one-run file binds no environment of its own' {
        foreach ($job in $script:Doc['jobs'].Keys) { $script:Doc['jobs'][$job].Contains('environment') | Should -BeFalse -Because $job }
    }

    It 'stage <Id>: job <Number> calls <File>, runs only when the plan lists it, in the mode the plan gives' -ForEach $script:JobCases {
        $job = $script:Doc['jobs'][$Job]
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
        if ($expected -contains 'cluster-deployment') { $expected += 'cluster-deployment-terraform' }
        @($job['needs']) | Should -Be $expected
        # in mode Deploy a failed stage stops the run; in mode Plan every plan still runs
        if ($index -gt 0) { [string]$job['if'] | Should -Match ([regex]::Escape("(inputs.mode == 'Plan' || !contains(needs.*.result, 'failure'))")) }
    }

    It 'stage <Id>: the modes of the stage table are modes <File> accepts' -ForEach $script:JobCases {
        $stage = $script:Table['Stages'] | Where-Object { $_['Id'] -eq $Id }
        $called = Get-Workflow $File
        $on = Get-On $called
        $on.Contains('workflow_call') | Should -BeTrue -Because "$File is called by deploy-cluster.yml"
        $options = @($on['workflow_dispatch']['inputs']['mode']['options'])
        $options | Should -Contain $stage['PlanMode']
        $options | Should -Contain $stage['DeployMode']
        $on['workflow_call']['inputs'].Contains('mode') | Should -BeTrue
        # every value the one-run file passes is an input the called file declares
        foreach ($name in $script:Doc['jobs'][$Job]['with'].Keys) { $on['workflow_call']['inputs'].Contains($name) | Should -BeTrue -Because "$File must declare the input $name" }
    }

    It 'deploys the cluster with one engine: ARM unless terraform is chosen, and gives both engines the same inputs' {
        $script:Inputs['deployment_engine']['default'] | Should -Be 'arm'
        @($script:Inputs['deployment_engine']['options']) | Should -Be @('arm', 'terraform')
        $arm = $script:Doc['jobs']['cluster-deployment']
        $terraform = $script:Doc['jobs']['cluster-deployment-terraform']
        [string]$arm['if'] | Should -Match ([regex]::Escape("&& inputs.deployment_engine != 'terraform' }}"))
        [string]$terraform['if'] | Should -Be ([string]$arm['if']).Replace("deployment_engine != 'terraform'", "deployment_engine == 'terraform'")
        ($terraform['with'] | ConvertTo-Json) | Should -Be ($arm['with'] | ConvertTo-Json)
    }

    It 'passes the files between the stages without a typed run ID' {
        $jobs = $script:Doc['jobs']
        # the ZTP handoff goes to every stage that looks up an Arc machine: Azure names it, and the name is not the node name
        foreach ($reader in 'os-configuration', 'pre-cluster-verification', 'cluster-deployment') { $jobs[$reader]['with']['handoff_run_id'] | Should -Be '${{ needs.plan.outputs.handoff_run_id }}' -Because $reader }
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
    It '<File>: every job name starts with the number of the stage, and every step has a name' -ForEach $script:JobCases {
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

Describe 'The OS configuration through Ansible (input with_ansible)' {
    BeforeAll { $script:Os = Get-Workflow 'os-configuration.yml'; $script:One = Get-Workflow 'deploy-cluster.yml' }
    It 'is off by default, by hand and when the one-run workflow calls it, and the one-run workflow passes its own choice on' {
        foreach ($i in (Get-On $script:Os)['workflow_dispatch']['inputs']['with_ansible'], (Get-On $script:Os)['workflow_call']['inputs']['with_ansible'], (Get-On $script:One)['workflow_dispatch']['inputs']['with_ansible']) {
            $i['type'] | Should -Be 'boolean'
            $i['default'] | Should -BeFalse
        }
        [string]$script:One['jobs']['os-configuration']['with']['with_ansible'] | Should -Be '${{ inputs.with_ansible }}'
    }
    It 'every job runs on the Ansible runner when it is on, and on the general runner when it is off or no Ansible runner is set' {
        foreach ($job in $script:Os['jobs'].Keys) {
            $on = @($script:Os['jobs'][$job]['runs-on'])
            $on[1] | Should -Be '${{ inputs.with_ansible && vars.AZL_ANSIBLE_RUNNER_OS || vars.AZL_RUNNER_OS }}' -Because $job
            $on[2] | Should -Be '${{ inputs.with_ansible && vars.AZL_ANSIBLE_RUNNER_LABEL || vars.AZL_RUNNER_LABEL }}' -Because $job
        }
    }
    It 'job <Job>: checks the runner first, then runs exactly one of the playbook and the script' -ForEach @(@{ Job = 'plan'; Phase = 'plan' }, @{ Job = 'apply'; Phase = 'apply' }) {
        $steps = @($script:Os['jobs'][$Job]['steps'])
        $check = $steps | Where-Object { [string]$_['name'] -eq 'Check that this runner can run Ansible' }
        [string]$check['if'] | Should -Be '${{ inputs.with_ansible }}'
        [string]$check['run'] | Should -Match '\$IsWindows'
        $ansible = @($steps | Where-Object { [string]$_['run'] -match 'playbooks/02-os-configuration\.yml' })
        $script = @($steps | Where-Object { [string]$_['run'] -match '& \$env:OSCONFIG_SCRIPT' })
        $ansible.Count | Should -Be 1; $script.Count | Should -Be 1
        # the plan job runs neither when the run also installs the machines (mode Plan only); the apply job always runs one of them
        $not = if ($Job -eq 'plan') { " && !(inputs.machines_not_installed && inputs.mode == 'Plan')" } else { '' }
        [string]$ansible[0]['if'] | Should -Be ('${{ inputs.with_ansible' + $not + ' }}')
        [string]$script[0]['if'] | Should -Be ('${{ !inputs.with_ansible' + $not + ' }}')
        [string]$ansible[0]['run'] | Should -Match "azurelocal_os_configuration_phase = '$Phase'"
        [array]::IndexOf($steps, $check) | Should -BeLessThan ([array]::IndexOf($steps, $ansible[0]))
    }
    It 'every variable the workflow passes to the playbook is a variable of the role' {
        $defaults = ConvertFrom-Yaml ([IO.File]::ReadAllText([IO.Path]::Combine($script:Repo, 'src', 'ansible', 'roles', 'azurelocal_os_configuration', 'defaults', 'main.yml'))) -Ordered
        $text = [IO.File]::ReadAllText([IO.Path]::Combine($script:Workflows, 'os-configuration.yml'))
        $names = @([regex]::Matches($text, '\bazurelocal_os_configuration_[a-z_]+') | ForEach-Object Value | Sort-Object -Unique)
        $names.Count | Should -BeGreaterThan 7
        foreach ($n in $names) { $defaults.Contains($n) | Should -BeTrue -Because $n }
    }
}

Describe 'The confirmation to wipe the disks of an earlier cluster (input confirm_wipe_deployed_cluster)' {
    BeforeAll { $script:Os = Get-Workflow 'os-configuration.yml'; $script:One = Get-Workflow 'deploy-cluster.yml' }
    It 'is off by default, and the one-run workflow passes its own choice on' {
        $i = (Get-On $script:One)['workflow_dispatch']['inputs']['confirm_wipe_deployed_cluster']
        $i['type'] | Should -Be 'boolean'
        $i['default'] | Should -BeFalse
        [string]$script:One['jobs']['os-configuration']['with']['confirm_wipe_deployed_cluster'] | Should -Be '${{ inputs.confirm_wipe_deployed_cluster }}'
    }
    It 'job <_> gives it to the script: the plan lists the disks the apply may wipe' -ForEach 'plan', 'apply' {
        $step = @($script:Os['jobs'][$_]['steps'] | Where-Object { [string]$_['run'] -match '& \$env:OSCONFIG_SCRIPT' })
        $step.Count | Should -Be 1
        [string]$step[0]['env']['CONFIRM_WIPE_DEPLOYED_CLUSTER'] | Should -Be '${{ inputs.confirm_wipe_deployed_cluster }}'
        [string]$step[0]['run'] | Should -Match 'if \(\$env:CONFIRM_WIPE_DEPLOYED_CLUSTER -eq ''true''\) \{ \$p\.ConfirmWipeDeployedCluster = \$true \}'
    }
}

Describe 'A plan that also contains zero touch provisioning: no check needs the machines, which are not installed yet' {
    BeforeDiscovery {
        # the files that take machines_not_installed, the jobs that must read it and the jobs of deploy-cluster.yml that pass it
        $script:NotInstalledFiles = @(
            @{ File = 'os-configuration.yml'; Caller = 'os-configuration'; NamedJob = 'plan'; Name = '2.1 Plan the OS configuration (read only)' }
            @{ File = 'arm-deployment.yml'; Caller = 'cluster-deployment'; NamedJob = 'preconditions'; Name = '4.1 Check the preconditions (read only)' }
            @{ File = 'terraform-cluster-deployment.yml'; Caller = 'cluster-deployment-terraform'; NamedJob = 'plan'; Name = '4.1 Check and validate the Terraform (changes nothing)' }
            @{ File = 'post-deployment.yml'; Caller = 'post-deployment'; NamedJob = 'validate'; Name = '5.1 Check the infrastructure file (read only)' }
        )
        $script:SkipFiles = @(@{ File = 'arm-deployment.yml'; Job = 'preconditions' }, @{ File = 'terraform-cluster-deployment.yml'; Job = 'plan' })
        $script:RangeCases = @(
            @{ Mode = 'Plan'; Os = 'simplified'; StartAt = 'first'; StopAfter = 'cluster-deployment'; Expected = 'true' }
            @{ Mode = 'Plan'; Os = 'simplified'; StartAt = 'ztp'; StopAfter = 'post-deployment'; Expected = 'true' }
            @{ Mode = 'Plan'; Os = 'simplified'; StartAt = 'os-configuration'; StopAfter = 'cluster-deployment'; Expected = 'false' }
            @{ Mode = 'Plan'; Os = 'simplified'; StartAt = 'cluster-deployment'; StopAfter = 'cluster-deployment'; Expected = 'false' }
            @{ Mode = 'Plan'; Os = 'iso'; StartAt = 'first'; StopAfter = 'cluster-deployment'; Expected = 'false' }
            @{ Mode = 'Deploy'; Os = 'simplified'; StartAt = 'first'; StopAfter = 'cluster-deployment'; Expected = 'false' }
            @{ Mode = 'Deploy'; Os = 'simplified'; StartAt = 'os-configuration'; StopAfter = 'cluster-deployment'; Expected = 'false' }
        )
    }
    BeforeAll {
        Import-Module ([IO.Path]::Combine($script:Repo, 'scripts', 'common', 'arm-deployment', 'AzlArmDeploymentRun.psm1'))
        Import-Module ([IO.Path]::Combine($script:Folder, 'AzlPipelineMachinePlan.psm1')) -Force
        $script:Guard = "inputs.machines_not_installed && inputs.mode == 'Plan'"
        $script:One = Get-Workflow 'deploy-cluster.yml'
        $script:Example = [IO.Path]::Combine($script:Repo, 'config', 'variables', 'examples', 'infrastructure.ztp.example.yml')
        function New-Folder { $d = Join-Path $TestDrive ([guid]::NewGuid().ToString('N').Substring(0, 8)); $null = New-Item -ItemType Directory -Path $d; $d }
        function New-DeploymentFile([string]$Deployment) {
            $file = Join-Path (New-Folder) 'infrastructure.yml'
            Set-Content -LiteralPath $file -Value "deployment:`n$Deployment`n"
            $file
        }
        # Runs the script of one step the way the runner does: from the repository root, with the environment of the job.
        function Invoke-Step($Step, [string]$InfrastructureFile, [string]$Temp) {
            $saved = @{}
            $values = @{ AZL_INFRASTRUCTURE_FILE = $InfrastructureFile; RUNNER_TEMP = $Temp; GITHUB_STEP_SUMMARY = (Join-Path $Temp 'summary.md'); GITHUB_ENV = (Join-Path $Temp 'env.txt') }
            foreach ($k in $values.Keys) { $saved[$k] = [Environment]::GetEnvironmentVariable($k); [Environment]::SetEnvironmentVariable($k, $values[$k]) }
            Push-Location $script:Repo
            try { & ([scriptblock]::Create([string]$Step['run'])) 6>$null }
            finally { Pop-Location; foreach ($k in $saved.Keys) { [Environment]::SetEnvironmentVariable($k, $saved[$k]) } }
        }
    }

    It 'job 0 says machines_not_installed=<Expected> for mode <Mode>, <Os>, <StartAt> to <StopAfter>' -ForEach $script:RangeCases {
        $r = Invoke-Entry @{ InfrastructureFile = (New-File -OsInstall $Os); Mode = $Mode; StartAt = $StartAt; StopAfter = $StopAfter; RunId = '900' }
        $r.ExitCode | Should -Be 0 -Because $r.Text
        $r.Values['machines_not_installed'] | Should -Be $Expected
        if ($Expected -eq 'true') { $r.Summary | Should -Match 'This plan does not check the installed machines' } else { $r.Summary | Should -Not -Match 'does not check the installed machines' }
    }

    It '<File>: takes the answer from job 0, defaults to false and is not offered when the file is run by hand' -ForEach $script:NotInstalledFiles {
        [string]$script:One['jobs'][$Caller]['with']['machines_not_installed'] | Should -Be "`${{ needs.plan.outputs.machines_not_installed == 'true' }}"
        $on = Get-On (Get-Workflow $File)
        $on['workflow_call']['inputs']['machines_not_installed']['type'] | Should -Be 'boolean'
        $on['workflow_call']['inputs']['machines_not_installed']['default'] | Should -BeFalse
        $on['workflow_dispatch']['inputs'].Contains('machines_not_installed') | Should -BeFalse
    }

    It '<File>: reads the input only together with mode Plan, so a mode that changes something never leaves a check out' -ForEach $script:NotInstalledFiles {
        $text = [IO.File]::ReadAllText([IO.Path]::Combine($script:Workflows, $File))
        $reads = [regex]::Matches($text, 'inputs\.machines_not_installed').Count
        $reads | Should -BeGreaterThan 1
        [regex]::Matches($text, [regex]::Escape($script:Guard)).Count | Should -Be $reads
    }

    It '<File>: the job says in its name that the machines are left out, and keeps its name in every other run' -ForEach $script:NotInstalledFiles {
        $actual = [string](Get-Workflow $File)['jobs'][$NamedJob]['name']
        $actual | Should -Match 'not installed yet|no cluster yet'
        ($actual -replace '\$\{\{.*?\}\}', '') | Should -Be $Name
        $actual | Should -Match "\|\| '' \}\}"
    }

    It 'post-deployment.yml: checks the file and leaves out only the plan that reads the cluster' {
        $jobs = (Get-Workflow 'post-deployment.yml')['jobs']
        $jobs['validate'].Contains('if') | Should -BeFalse
        [string]$jobs['plan']['if'] | Should -Be ('${{ !(' + $script:Guard + ') }}')
        $temp = New-Folder
        Invoke-Step -Step (@($jobs['validate']['steps']) | Where-Object { [string]$_['if'] -eq ('${{ ' + $script:Guard + ' }}') }) -InfrastructureFile $script:Example -Temp $temp
        Get-Content -LiteralPath (Join-Path $temp 'summary.md') -Raw | Should -Match 'that cluster does not exist yet'
    }

    It 'leaves out only preconditions that exist, and keeps every check that needs no installed machine' {
        $left = @((Get-AzlPipelineMachineCheck -Infrastructure @{}).Name)
        $left | Should -Be @('ArcMachinesConnected', 'ArcMachineNaming', 'OsConfigurationConverged', 'OsBuildConsistent', 'SbeValidatedWithSolution')
        $known = @(Get-AzlArmPreconditionName)
        foreach ($n in $left) { $known | Should -Contain $n }
        foreach ($n in 'AzureContext', 'ResourceGroup', 'ResourceProviders', 'Permissions', 'NamesAvailable', 'KeyVaultSecrets', 'DnsAndTime', 'ActiveDirectoryPrepared', 'NoLeftoverFailedDeployment') { $left | Should -Not -Contain $n }
    }

    It 'still compares the SBE with the solution when the file gives the full solution version' {
        @((Get-AzlPipelineMachineCheck -Infrastructure @{ deployment = @{ solution_version = '12.2611.1004.9' } }).Name) | Should -Not -Contain 'SbeValidatedWithSolution'
        @((Get-AzlPipelineMachineCheck -Infrastructure @{ deployment = @{ solution_version = '2611' } }).Name) | Should -Contain 'SbeValidatedWithSolution'
    }

    It '<File>: the step gives the names to the deployment script, keeps the skips of the file and other settings, and lists each check on the run page' -ForEach $script:SkipFiles {
        $steps = @((Get-Workflow $File)['jobs'][$Job]['steps'])
        $step = @($steps | Where-Object { [string]$_['run'] -match 'Write-AzlPipelineMachineCheckSetting' })
        $step.Count | Should -Be 1
        [string]$step[0]['if'] | Should -Be ('${{ ' + $script:Guard + ' }}')
        # after the settings of the verification result and the modules, before the script reads the file
        $script = $steps | Where-Object { [string]$_['run'] -match '\$p\.SettingsFile = \$env:ARM_SETTINGS_FILE' }
        [array]::IndexOf($steps, $step[0]) | Should -BeLessThan ([array]::IndexOf($steps, $script))
        [array]::IndexOf($steps, $step[0]) | Should -BeGreaterThan ([array]::IndexOf($steps, ($steps | Where-Object { [string]$_['run'] -match 'preClusterVerificationReportDirectory' })))

        $temp = New-Folder
        $settings = Join-Path $temp 'arm-settings.json'
        '{ "preClusterVerificationReportDirectory": "kept" }' | Set-Content -LiteralPath $settings
        $file = New-DeploymentFile "  solution_version: 12.2611.1004.9`n  skip_preconditions: [DnsAndTime, ArcMachineNaming]"
        Invoke-Step -Step $step[0] -InfrastructureFile $file -Temp $temp
        Get-Content -LiteralPath (Join-Path $temp 'env.txt') | Should -Match '^ARM_SETTINGS_FILE=.*arm-settings\.json$'
        # read back by the deployment run itself
        $run = Get-AzlArmRunSetting -Infrastructure (ConvertFrom-Yaml (Get-Content -LiteralPath $file -Raw) -Ordered) -SettingsFile $settings
        @($run.skipPreconditions) | Should -Be @('DnsAndTime', 'ArcMachineNaming', 'ArcMachinesConnected', 'OsConfigurationConverged', 'OsBuildConsistent')
        $run.preClusterVerificationReportDirectory | Should -Be 'kept'
        $page = Get-Content -LiteralPath (Join-Path $temp 'summary.md') -Raw
        $page | Should -Match 'a plan installs nothing'
        foreach ($n in 'ArcMachinesConnected', 'ArcMachineNaming', 'OsConfigurationConverged', 'OsBuildConsistent') { $page | Should -Match "\| ``$n`` \| \S" }
        $page | Should -Not -Match 'SbeValidatedWithSolution'
    }

    Context 'the OS configuration checks its input' {
        It 'passes a good file with a readable password, and says what it did not check and why' {
            Mock Test-AzlSecretReference -ModuleName AzlPipelineMachinePlan { [pscustomobject]@{ Resolvable = $true; Message = '' } }
            $dir = Join-Path (New-Folder) 'osconfig-plan'
            $r = Write-AzlPipelineOsConfigurationInputCheck -InfrastructureFile $script:Example -ReportDirectory $dir 3>$null
            $r.Problems | Should -BeNullOrEmpty
            $r.Passed | Should -BeTrue
            $page = Get-Content -LiteralPath (Join-Path $dir 'summary.md') -Raw
            $page | Should -Match '\*\*The machines were not checked\.\*\*'
            $page | Should -Match 'a plan installs nothing'
            $page | Should -Match 'The wipe list'
            Should -Invoke Test-AzlSecretReference -ModuleName AzlPipelineMachinePlan -Times 1 -Exactly
        }

        It 'fails when the password cannot be read' {
            Mock Test-AzlSecretReference -ModuleName AzlPipelineMachinePlan { [pscustomobject]@{ Resolvable = $false; Message = 'The secret is not there.' } }
            $dir = New-Folder
            $r = Write-AzlPipelineOsConfigurationInputCheck -InfrastructureFile $script:Example -ReportDirectory $dir 3>$null
            $r.Passed | Should -BeFalse
            $r.Problems | Should -Be @('identity.local_admin.password cannot be read: The secret is not there.')
            Get-Content -LiteralPath (Join-Path $dir 'summary.md') -Raw | Should -Match '\*\*failed\*\*'
        }

        It 'fails when the infrastructure file has an error' {
            Mock Test-AzlSecretReference -ModuleName AzlPipelineMachinePlan { throw 'not reached' }
            $r = Write-AzlPipelineOsConfigurationInputCheck -InfrastructureFile (New-DeploymentFile '  solution_version: 1') -ReportDirectory (New-Folder) 3>$null
            $r.Passed | Should -BeFalse
            $r.Problems[0] | Should -Match 'error\(s\)'
        }

        It 'the step writes to the folder the summary step reads, and fails the job on a problem' {
            $steps = @((Get-Workflow 'os-configuration.yml')['jobs']['plan']['steps'])
            $step = @($steps | Where-Object { [string]$_['run'] -match 'Write-AzlPipelineOsConfigurationInputCheck' })
            $step.Count | Should -Be 1
            [string]$step[0]['if'] | Should -Be ('${{ ' + $script:Guard + ' }}')
            [string]$step[0]['run'] | Should -Match '-ReportDirectory "\$env:RUNNER_TEMP/osconfig-plan"'
            [string]$step[0]['run'] | Should -Match 'if \(-not \$check\.Passed\) \{ exit 1 \}'
            $login = $steps | Where-Object { [string]$_['uses'] -match '^azure/login@' }
            [array]::IndexOf($steps, $login) | Should -BeLessThan ([array]::IndexOf($steps, $step[0])) -Because 'the password is read from Key Vault'
        }
    }
}

Describe 'The ZTP handoff reaches the stages that read the Arc machines' {
    It '<File>: every job that runs the script can fetch the artifact ztp-handoff and gives exactly one file as -HandoffFile' -ForEach @(
        @{ File = 'pre-cluster-verification.yml'; Jobs = @('verify', 'verify-with-changes') }
        @{ File = 'arm-deployment.yml'; Jobs = @('preconditions', 'validate', 'deploy') }
        @{ File = 'terraform-cluster-deployment.yml'; Jobs = @('plan', 'deploy') }
    ) {
        $doc = Get-Workflow $File
        $on = Get-On $doc
        $on['workflow_call']['inputs'].Contains('handoff_run_id') | Should -BeTrue
        $on['workflow_dispatch']['inputs'].Contains('handoff_run_id') | Should -BeTrue
        foreach ($job in $Jobs) {
            $steps = @($doc['jobs'][$job]['steps'])
            $fetch = @($steps | Where-Object { [string]$_['uses'] -match '^actions/download-artifact@' -and [string]$_['with']['name'] -eq 'ztp-handoff' })
            $fetch.Count | Should -Be 1 -Because "$File job $job"
            [string]$fetch[0]['if'] | Should -Match "inputs\.handoff_run_id != ''"
            [string]$fetch[0]['with']['run-id'] | Should -Be '${{ inputs.handoff_run_id }}'
            $point = @($steps | Where-Object { [string]$_['run'] -match 'HANDOFF_FILE=' })
            $point.Count | Should -Be 1 -Because "$File job $job"
            [string]$point[0]['run'] | Should -Match '\$files\.Count -ne 1' -Because '-HandoffFile takes one file'
            # the script step comes after it and passes the file
            $run = @($steps | Where-Object { [string]$_['run'] -match '\$p\.HandoffFile = \$env:HANDOFF_FILE' })
            $run.Count | Should -Be 1 -Because "$File job $job"
            [array]::IndexOf($steps, $point[0]) | Should -BeLessThan ([array]::IndexOf($steps, $run[0]))
        }
    }

    It 'ztp.yml publishes the handoff of its own run only: the file named after the nodes of the run' {
        $steps = @((Get-Workflow 'ztp.yml')['jobs']['execute']['steps'])
        $collect = @($steps | Where-Object { [string]$_['run'] -match 'ztp-handoff\.json' })
        $collect.Count | Should -Be 1
        [string]$collect[0]['run'] | Should -Match ([regex]::Escape("`$nodes -join '+'")) -Because 'azurelocal-ztp names the files of a run after its nodes joined with +'
        [string]$collect[0]['run'] | Should -Match 'Where-Object Name -EQ \$name' -Because 'the handoff of another run in the same folder is not published (a node in two handoff files stops the OS configuration)'
        [string]$collect[0]['run'] | Should -Match '\$files\.Count -ne 1'
        $upload = @($steps | Where-Object { [string]$_['uses'] -match '^actions/upload-artifact@' })
        [string]$upload[0]['with']['name'] | Should -Be 'ztp-handoff'
    }
}

Describe 'terraform-cluster-deployment.yml: what arm-deployment.yml does, with Terraform' {
    BeforeAll {
        $script:Arm = Get-Workflow 'arm-deployment.yml'
        $script:Tf = Get-Workflow 'terraform-cluster-deployment.yml'
        $script:TfText = [IO.File]::ReadAllText([IO.Path]::Combine($script:Workflows, 'terraform-cluster-deployment.yml'))
        $script:Phase5 = [IO.Path]::Combine($script:Repo, 'scripts', 'deploy', '04-cluster-deployment', 'phase-05-cluster-deployment')
        function Get-RunStep([string]$Job) { @($script:Tf['jobs'][$Job]['steps'] | Where-Object { [string]$_['run'] -match '& \$env:TERRAFORM_SCRIPT @p' }) }
    }

    It 'has the inputs of arm-deployment.yml, called and by hand, and shares its concurrency group' {
        foreach ($start in 'workflow_call', 'workflow_dispatch') { @((Get-On $script:Tf)[$start]['inputs'].Keys) | Should -Be @((Get-On $script:Arm)[$start]['inputs'].Keys) -Because $start }
        $script:Tf['concurrency']['group'] | Should -Be $script:Arm['concurrency']['group'] -Because 'one cluster deployment at a time, with either engine'
        $script:Tf['concurrency']['cancel-in-progress'] | Should -BeFalse
    }

    It 'job <Job> hands the verification result over and passes every file the script reads' -ForEach @(@{ Job = 'plan'; Mode = 'Plan' }, @{ Job = 'deploy'; Mode = 'Deploy' }) {
        $steps = @($script:Tf['jobs'][$Job]['steps'])
        $fetch = @($steps | Where-Object { [string]$_['uses'] -match '^actions/download-artifact@' -and [string]$_['with']['name'] -eq 'pre-cluster-verification' })
        $fetch.Count | Should -Be 1
        [string]$fetch[0]['with']['run-id'] | Should -Be '${{ inputs.pre_cluster_verification_run_id }}'
        @($steps | Where-Object { [string]$_['run'] -match 'preClusterVerificationReportDirectory' -and [string]$_['run'] -match 'ARM_SETTINGS_FILE=' }).Count | Should -Be 1
        $run = @(Get-RunStep $Job)
        $run.Count | Should -Be 1
        $text = [string]$run[0]['run']
        $text | Should -Match "Mode = '$Mode'"
        $text | Should -Match '\$p\.SettingsFile = \$env:ARM_SETTINGS_FILE'
        $text | Should -Match '\$p\.OsConfigurationReport = \$env:OS_REPORT'
        $text | Should -Match '\$p\.AcknowledgeKnownIssues = \$env:ACKNOWLEDGE'
        ($text -match '\$p\.Resume = \$true') | Should -Be ($Job -eq 'deploy')
        # every name it passes is a parameter of the script
        $parameters = (Get-Command ([IO.Path]::Combine($script:Phase5, 'Invoke-AzureLocalTerraformDeployment.ps1'))).Parameters.Keys
        foreach ($name in @([regex]::Matches($text, '\$p\.(\w+)') | ForEach-Object { $_.Groups[1].Value }) + 'InfrastructureFile', 'Mode', 'WorkDirectory') { $parameters | Should -Contain $name }
    }

    It 'renews both sign-ins during the deployment: Az PowerShell and the Terraform providers' {
        $run = @(Get-RunStep 'deploy')[0]
        foreach ($name in 'PIPELINE_OIDC_REQUEST', 'ARM_OIDC_REQUEST') {
            $run['env']["${name}_URL"] | Should -Be '${{ steps.oidc.outputs.url }}'
            $run['env']["${name}_TOKEN"] | Should -Be '${{ steps.oidc.outputs.token }}'
        }
        [string]$run['run'] | Should -Match 'Start-AzlPipelineSignInRefresh'
        $script:Tf['env']['ARM_USE_OIDC'] | Should -Be "`${{ vars.AZL_AUTH_METHOD == 'oidc' }}"
        $script:TfText | Should -Not -Match 'ARM_CLIENT_SECRET|secrets\.'
    }

    It 'deploys only in the approval environment of the ARM route, and never publishes the Terraform plan file' {
        $script:Tf['jobs']['deploy']['environment'] | Should -Be $script:Arm['jobs']['deploy']['environment']
        $script:Tf['jobs']['plan'].Contains('environment') | Should -BeFalse
        foreach ($job in 'plan', 'deploy') {
            $upload = @($script:Tf['jobs'][$job]['steps'] | Where-Object { [string]$_['uses'] -match '^actions/upload-artifact@' })
            $upload.Count | Should -Be 1
            @(([string]$upload[0]['with']['path']).Trim() -split '\r?\n' | ForEach-Object { ($_ -split '/')[-1] }) | Should -Be @('checks', 'summary.md', 'terraform.tfvars.json')
        }
    }
}
