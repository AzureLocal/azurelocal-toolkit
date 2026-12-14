#Requires -Version 7.0
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }, powershell-yaml
# The pipelines of stages 05 and 06 and the handover (operational-foundations, testing-validation, handover) on GitHub Actions and GitLab CI, and the fixes of the
# Route gaps of docs/automation-coverage.md: Arc registration by the PowerShell script (no Ansible role that needs a client secret), the explicit approval inputs of
# playbook 02, every GitLab pipeline reachable from .gitlab-ci.yml, and the pre-cluster verification result passed as an artifact. Azure DevOps is not covered here
# (it is future scope). Nothing is run and nothing is sent anywhere.
# Run: Import-Module Pester -RequiredVersion 5.9.1; Invoke-Pester ./tests/pipelines/StageFivePipelines.Tests.ps1

[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Pester blocks.')]
param()

BeforeDiscovery {
    $script:Names = @('operational-foundations', 'testing-validation', 'handover')
    $script:Files = @(foreach ($n in $script:Names) {
            @{ Name = $n; Platform = 'GitHub'; File = "pipelines/github-actions/$n.yml" }
            @{ Name = $n; Platform = 'GitLab'; File = "pipelines/gitlab/stages/$n.yml" }
        })
}

BeforeAll {
    $script:Repo = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..'))
    Import-Module powershell-yaml
    function Get-Text([string]$File) { [IO.File]::ReadAllText([IO.Path]::Combine($script:Repo, $File)) }
    function Get-Yaml([string]$File) { ConvertFrom-Yaml (Get-Text $File) -Ordered }
    $script:ArcScript = 'scripts/deploy/04-cluster-deployment/phase-04-arc-registration/task-02-register-cluster-nodes-with-azure-arc/powershell/Invoke-ArcRegistration-Orchestrated.ps1'
}

Describe 'New pipelines: <Name> on <Platform>' -ForEach $script:Files {
    It 'parses as YAML and starts by hand only' {
        $doc = Get-Yaml $File
        if ($Platform -eq 'GitHub') {
            $on = if ($doc.Contains('on')) { $doc['on'] } else { $doc[$true] }
            $on.Contains('workflow_dispatch') | Should -BeTrue
            $on.Contains('push') | Should -BeFalse
            $on.Contains('pull_request') | Should -BeFalse
        }
        else {
            [string]@($doc['workflow']['rules'])[0]['if'] | Should -Be '$CI_PIPELINE_SOURCE =~ /^(web|api|parent_pipeline)$/'
        }
    }
    It 'holds no secret: no client secret, no password or token value, only the id-token permission for OIDC' {
        $text = Get-Text $File
        $text | Should -Not -Match '(?i)client_secret|clientSecret|ARM_CLIENT_SECRET|creds:'
        $text | Should -Not -Match '(?im)^\s*(password|secret|client-secret|token)\s*:\s*[^\s$<{]'
        $text | Should -Not -Match '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}'
        if ($Platform -eq 'GitHub') {
            $doc = Get-Yaml $File
            $doc['permissions']['id-token'] | Should -Be 'write'
            $doc['permissions']['contents'] | Should -Be 'read'
            @($doc['permissions'].Keys | Where-Object { $_ -notin 'id-token', 'contents', 'actions' }) | Should -BeNullOrEmpty
        }
        else { $text | Should -Match 'aud: api://AzureADTokenExchange' }
    }
    It 'plans first (-WhatIf for what changes), applies only behind the approval environment, refuses when it is not set, and publishes the evidence' {
        $text = Get-Text $File
        $text | Should -Match 'AZL_ENVIRONMENT_OPERATIONS'
        $text | Should -Match 'approval-environment-not-set'
        $text | Should -Match '\$p\.WhatIf = \$true'
        $text | Should -Match 'summary\.md'
        $doc = Get-Yaml $File
        if ($Platform -eq 'GitHub') {
            $doc['jobs']['apply']['needs'] | Should -Be 'plan'
            [string]$doc['jobs']['apply']['environment'] | Should -Match 'AZL_ENVIRONMENT_OPERATIONS'
            @($doc['jobs']['plan']['steps'] | Where-Object { $_['uses'] -like 'actions/upload-artifact@*' }).Count | Should -Be 1
            @($doc['jobs']['apply']['steps'] | Where-Object { $_['uses'] -like 'actions/upload-artifact@*' }).Count | Should -Be 1
        }
        else {
            @($doc["$Name-apply"]['needs']) | Should -Contain "$Name-plan"
            [string]$doc["$Name-apply"]['environment']['name'] | Should -Match 'AZL_ENVIRONMENT_OPERATIONS'
            @($doc["$Name-apply"]['rules'])[0]['when'] | Should -Be 'manual'
            @($doc["$Name-apply"]['rules'])[0]['allow_failure'] | Should -BeFalse
            $doc["$Name-plan"]['artifacts']['paths'] | Should -Not -BeNullOrEmpty
            $doc["$Name-apply"]['artifacts']['paths'] | Should -Not -BeNullOrEmpty
        }
    }
    It 'runs only scripts that exist and are not placeholders' {
        $text = Get-Text $File
        $paths = @([regex]::Matches($text, 'Script = "(scripts/[^"]+\.ps1)"') | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique)
        $paths.Count | Should -BeGreaterThan 0
        foreach ($p in $paths) {
            $full = [IO.Path]::Combine($script:Repo, $p)
            Test-Path -LiteralPath $full -PathType Leaf | Should -BeTrue -Because $p
            $p | Should -Not -Match 'scripts/deferred'
            [IO.File]::ReadAllText($full) | Should -Not -Match 'exit 3\b.*NOT IMPLEMENTED|NOT IMPLEMENTED.*exit 3\b'
        }
    }
    It 'GitLab: every pwsh block is a block scalar and holds no single quote (it sits inside single quotes)' -Skip:($Platform -ne 'GitLab') {
        $doc = Get-Yaml $File
        foreach ($k in "$Name-plan", "$Name-apply") {
            $s = [string]@($doc[$k]['script'])[0]
            $s | Should -Match "(?s)^pwsh -NoProfile -Command '.*'\s*$"
            ($s -replace "^pwsh -NoProfile -Command '", '' -replace "'\s*$", '') | Should -Not -Match "'"
        }
    }
}

Describe 'Handover: the customer transfer needs inputs and is never part of an unnamed run' {
    It '<Platform> declares the customer inputs and the task is OnlyWhenNamed' -ForEach @(@{ Platform = 'GitHub'; File = 'pipelines/github-actions/handover.yml' }, @{ Platform = 'GitLab'; File = 'pipelines/gitlab/stages/handover.yml' }) {
        $text = Get-Text $File
        $text | Should -Match 'OnlyWhenNamed = \$true'
        $text | Should -Match '(?i)customer_tenant_id'
        $text | Should -Match '(?i)customer_admin_upn'
    }
}

Describe 'Route gap 1 and 2: Arc registration by the script, explicit approval of playbook 02' {
    It '<Platform>: no pipeline runs playbook 03 (Arc registration runs the script, with plan and apply modes)' -ForEach @(@{ Platform = 'GitHub'; File = 'pipelines/github-actions/azure-local-deploy.yml' }, @{ Platform = 'GitLab'; File = 'pipelines/gitlab/stages/configure-onprem.yml' }) {
        $code = (Get-Text $File) -split "`r?`n" | Where-Object { $_.TrimStart() -notlike '#*' }
        ($code -join "`n") | Should -Not -Match 'playbooks/03-arc-registration'
        ($code -join "`n") | Should -Match ([regex]::Escape($script:ArcScript))
        ($code -join "`n") | Should -Match 'Mode \$mode'
    }
    It '<Platform>: playbook 02 gets the phase and the approval explicitly (plan, then apply with approved true)' -ForEach @(@{ Platform = 'GitHub'; File = 'pipelines/github-actions/azure-local-deploy.yml' }, @{ Platform = 'GitLab'; File = 'pipelines/gitlab/stages/configure-onprem.yml' }) {
        $text = Get-Text $File
        $text | Should -Match 'azurelocal_os_configuration_phase=plan'
        $text | Should -Match 'azurelocal_os_configuration_phase=apply'
        $text | Should -Match 'azurelocal_os_configuration_approved=true'
        (($text -split "`r?`n" | Where-Object { $_.TrimStart() -notlike '#*' }) -join "`n") | Should -Not -Match 'azurelocal_os_configuration_clear_storage|approved_bootstrap'
    }
    It 'playbook 03 takes no client secret: it asserts no spn_client_secret and refuses one (the arc-signin change: federated credential first, certificate second, never a secret)' {
        $playbook = Get-Text 'src/ansible/playbooks/03-arc-registration.yml'
        $playbook | Should -Not -Match 'spn_client_secret is defined'
        $playbook | Should -Match 'A client secret is refused'
    }
}

Describe 'Route gap 3: every GitLab pipeline is reachable from .gitlab-ci.yml' {
    It 'includes the launcher, which has a manual child-pipeline job for every other pipeline file' {
        (Get-Text 'pipelines/gitlab/.gitlab-ci.yml') | Should -Match 'stages/launcher\.yml'
        $launcher = Get-Yaml 'pipelines/gitlab/stages/launcher.yml'
        $targets = @($launcher.Keys | Where-Object { $_ -like 'launch-*' } | ForEach-Object { @($launcher[$_]['trigger']['include'])[0]['local'] })
        $root = [IO.Path]::Combine($script:Repo, 'pipelines', 'gitlab')
        $inChain = 'validate', 'deploy-foundation', 'configure-onprem', 'configure-operations', 'deploy-cicd-infra', 'launcher'
        $all = @(Get-ChildItem -LiteralPath $root -Recurse -Filter '*.yml' -File -Force | ForEach-Object { 'pipelines/gitlab/' + $_.FullName.Substring($root.Length + 1).Replace('\', '/') } |
                Where-Object { $_ -ne 'pipelines/gitlab/.gitlab-ci.yml' -and (([IO.Path]::GetFileNameWithoutExtension($_)) -notin $inChain) })
        foreach ($f in $all) { $targets | Should -Contain $f -Because "$f has no launcher job" }
        foreach ($t in $targets) { Test-Path -LiteralPath ([IO.Path]::Combine($script:Repo, $t)) | Should -BeTrue -Because $t }
    }
    It 'no launcher job runs by itself and the pipeline rules accept the child source' {
        $launcher = Get-Yaml 'pipelines/gitlab/stages/launcher.yml'
        $launcher['.pipeline-launcher']['when'] | Should -Be 'manual'
        $launcher['.pipeline-launcher']['allow_failure'] | Should -BeTrue
        foreach ($k in @($launcher.Keys | Where-Object { $_ -like 'launch-*' })) {
            $launcher[$k]['extends'] | Should -Be '.pipeline-launcher'
            $launcher[$k]['trigger']['forward']['pipeline_variables'] | Should -BeTrue
        }
        foreach ($f in Get-ChildItem -LiteralPath ([IO.Path]::Combine($script:Repo, 'pipelines', 'gitlab')) -Recurse -Filter '*.yml' -File -Force) {
            [IO.File]::ReadAllText($f.FullName) | Should -Not -Match '/\^\((schedule\|)?web\|api\)\$/' -Because "$($f.Name) must accept parent_pipeline"
        }
    }
}

Describe 'Route gap 4: the pre-cluster verification result reaches the ARM run as an artifact' {
    It 'GitHub downloads the pre-cluster-verification artifact of another run in every job and passes the folder by a settings file' {
        $text = Get-Text 'pipelines/github-actions/arm-deployment.yml'
        ([regex]::Matches($text, 'name: pre-cluster-verification\r?\n\s+path:')).Count | Should -Be 3
        ([regex]::Matches($text, 'run-id: \$\{\{ inputs\.pre_cluster_verification_run_id \}\}')).Count | Should -Be 3
        ([regex]::Matches($text, 'github-token: \$\{\{ github\.token \}\}')).Count | Should -BeGreaterOrEqual 3
        ([regex]::Matches($text, '\$p\.SettingsFile = \$env:ARM_SETTINGS_FILE')).Count | Should -Be 3
        $text | Should -Match 'preClusterVerificationReportDirectory'
    }
    It 'GitLab fetches the artifact of the gate job with the job token, opt in, and passes the folder by a settings file' {
        $text = Get-Text 'pipelines/gitlab/stages/arm-deployment.yml'
        $text | Should -Match "PRECLUSTER_FETCH: 'false'"
        $text | Should -Match 'jobs/artifacts/\$env:PRECLUSTER_REF/download\?job=pre-cluster-verify&job_token=\$env:CI_JOB_TOKEN'
        $text | Should -Match 'preClusterVerificationReportDirectory'
        $text | Should -Match '\$p\.SettingsFile'
        $text | Should -Not -Match 'CI_JOB_TOKEN.*Authorization|PRIVATE-TOKEN'
    }
    It 'the setting the pipelines pass is a real run setting of the ARM script' {
        (Get-Text 'scripts/common/arm-deployment/AzlArmDeploymentRun.psm1') | Should -Match 'preClusterVerificationReportDirectory'
    }
}
