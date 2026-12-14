#Requires -Version 7.0
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }, powershell-yaml

<#
.SYNOPSIS
    Pester 5 tests for ZTP hand-off and sign-in documentation consistency.
.DESCRIPTION
    These tests verify that CI/CD pipeline YAML files and documentation
    correctly reference the ZTP hand-off artifacts and maintain a consistent
    statement about certificate sign-in not being implemented.
#>

[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Pester blocks.')]
param()

BeforeAll {
    $script:Repo = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..'))
    Import-Module powershell-yaml
    function Get-Text([string]$File) { [IO.File]::ReadAllText([IO.Path]::Combine($script:Repo, $File)) }
    function Get-Yaml([string]$File) { ConvertFrom-Yaml (Get-Text $File) -Ordered }
}

Describe 'ZTP hand-off reaches the OS configuration pipeline as an artifact' {

    It 'GitHub OS configuration workflow references the ztp-handoff artifact and token' {
        $text = Get-Text 'pipelines/github-actions/os-configuration.yml'

        ([regex]::Matches($text, [regex]::Escape('name: ztp-handoff'))).Count | Should -BeGreaterOrEqual 2
        ([regex]::Matches($text, [regex]::Escape('run-id: ${{ inputs.handoff_run_id }}'))).Count | Should -BeGreaterOrEqual 2
        $text | Should -Match ([regex]::Escape('github-token: ${{ github.token }}'))
    }

    It 'GitLab OS configuration job variables define the default hand-off behaviour' {
        $doc = Get-Yaml 'pipelines/gitlab/os-configuration.gitlab-ci.yml'

        $doc['variables']['HANDOFF_FETCH'] | Should -Be 'false'
        $doc['variables']['HANDOFF_JOB'] | Should -Be 'execute'
        $doc['variables']['HANDOFF_REF'] | Should -Be '$CI_DEFAULT_BRANCH'
    }

    It 'GitLab OS configuration plan and apply jobs download and consume the artifact safely' {
        $doc = Get-Yaml 'pipelines/gitlab/os-configuration.gitlab-ci.yml'

        foreach ($job in @('os-configuration-plan', 'os-configuration-apply')) {
            $scriptText = (@($doc[$job]['script']) -join "`n")

            $scriptText | Should -Match ([regex]::Escape('$ref = [uri]::EscapeDataString($env:HANDOFF_REF)'))
            $scriptText | Should -Match 'jobs/artifacts/\$ref/download\?job=\$env:HANDOFF_JOB&job_token=\$env:CI_JOB_TOKEN'
            $scriptText | Should -Match ([regex]::Escape('$p.HandoffPath = $folders[0]'))
            $scriptText | Should -Not -Match 'PRIVATE-TOKEN'

            $handoffPathIndex = $scriptText.IndexOf('AZL_HANDOFF_PATH')
            $fetchIndex = $scriptText.IndexOf('HANDOFF_FETCH -eq')

            $handoffPathIndex | Should -BeGreaterThan -1
            $fetchIndex | Should -BeGreaterThan -1
            $handoffPathIndex | Should -BeLessThan $fetchIndex
        }
    }

    It 'GitLab OS configuration file references the documented GitLab artifacts URL' {
        $text = Get-Text 'pipelines/gitlab/os-configuration.gitlab-ci.yml'
        $text | Should -Match 'https://docs\.gitlab\.com/api/job_artifacts/'
    }

    It 'pipelines/README.md documents the ZTP hand-off section' {
        $text = Get-Text 'pipelines/README.md'
        $text | Should -Match '(?m)^## ZTP hand-off'

        $section = [regex]::Match($text, '(?ms)^## ZTP hand-off[^\r\n]*\r?\n(.*?)(?=\r?\n## |\z)').Groups[1].Value

        $section | Should -Match 'ztp-handoff'
        $section | Should -Match 'actions/upload-artifact'
        $section | Should -Match 'handoff_run_id'
        $section | Should -Match 'HANDOFF_FETCH'
        $section | Should -Match 'ztp-state'
        $section | Should -Match 'artifacts:'
        $section | Should -Match 'azurelocal-ztp'
        $section | Should -Match 'ZTP repository'
    }
}

Describe 'Sign-in documentation is one consistent statement (DC-211, DC-245)' {

    It 'pipelines/README.md does not reference a client_secret column or legacy route' {
        $text = Get-Text 'pipelines/README.md'
        $text | Should -Not -Match 'the `client_secret` column'
        $text | Should -Not -Match 'legacy route'
    }

    It 'docs/access-and-connectivity.md does not reference a legacy route' {
        $text = Get-Text 'docs/access-and-connectivity.md'
        $text | Should -Not -Match 'still carry a legacy'
    }

    It 'pipelines/README.md Certificate sign-in design section lists the documented gaps and references' {
        $text = Get-Text 'pipelines/README.md'
        $text | Should -Match '(?m)^## Certificate sign-in design'

        $section = [regex]::Match($text, '(?ms)^## Certificate sign-in design[^\r\n]*\r?\n(.*?)(?=\r?\n## |\z)').Groups[1].Value

        $section | Should -Match 'not implemented'
        $section | Should -Match 'Key Vault'
        $section | Should -Match ([regex]::Escape('az login --service-principal'))
        $section | Should -Match 'azure/login'
        $section | Should -Match 'Connect-AzAccount'
        $section | Should -Match 'Gap'
        $section | Should -Match 'https://learn.microsoft.com/entra/identity-platform/certificate-credentials'
        $section | Should -Match 'https://learn.microsoft.com/azure/key-vault/certificates/about-certificates'
    }

    It 'Docs file <File> never promises certificate-in-Key-Vault sign-in as working' -ForEach @(
        @{ File = 'docs/access-and-connectivity.md' }
        @{ File = 'docs/cicd-infra-deployment.md' }
        @{ File = 'docs/cicd-infra-audit.md' }
        @{ File = 'pipelines/README.md' }
    ) {
        $text = Get-Text $File
        $paragraphs = $text -split '(?s)\r?\n\s*\r?\n'

        foreach ($paragraph in $paragraphs) {
            if ($paragraph -match 'certificate in Key Vault') {
                ($paragraph -match 'not implemented' -or
                 $paragraph -match 'Certificate sign-in design') | Should -BeTrue
            }
        }
    }

    It 'No GitHub or GitLab pipeline file contains a client secret reference' {
        $files = Get-ChildItem -Path @(
            [IO.Path]::Combine($script:Repo, 'pipelines/github-actions')
            [IO.Path]::Combine($script:Repo, 'pipelines/gitlab')
        ) -Recurse -Filter '*.yml' -File

        foreach ($file in $files) {
            $content = [IO.File]::ReadAllText($file.FullName)
            $content | Should -Not -Match '(?i)client_secret|ARM_CLIENT_SECRET|clientSecret'
        }
    }
}

Describe 'The earlier route gaps stay closed (DC-209, DC-210, DC-215)' {

    It 'GitHub azure-local-deploy.yml no longer references playbook 03 and includes phase variables' {
        $text = Get-Text 'pipelines/github-actions/azure-local-deploy.yml'
        $nonCommentLines = ($text -split '\r?\n' | Where-Object { $_.TrimStart() -notmatch '^#' })

        ($nonCommentLines | Where-Object { $_ -match 'playbooks/03-arc-registration' }).Count | Should -Be 0
        $text | Should -Match 'azurelocal_os_configuration_phase=plan'
        $text | Should -Match 'azurelocal_os_configuration_phase=apply'
        $text | Should -Match 'azurelocal_os_configuration_approved=true'
    }

    It 'GitLab configure-onprem.yml no longer references playbook 03 and includes phase variables' {
        $text = Get-Text 'pipelines/gitlab/stages/configure-onprem.yml'
        $nonCommentLines = ($text -split '\r?\n' | Where-Object { $_.TrimStart() -notmatch '^#' })

        ($nonCommentLines | Where-Object { $_ -match 'playbooks/03-arc-registration' }).Count | Should -Be 0
        $text | Should -Match 'azurelocal_os_configuration_phase=plan'
        $text | Should -Match 'azurelocal_os_configuration_phase=apply'
        $text | Should -Match 'azurelocal_os_configuration_approved=true'
    }

    It 'GitHub and GitLab ARM deployment stages wire pre-cluster verification artifacts' {
        $gh = Get-Text 'pipelines/github-actions/arm-deployment.yml'
        $gh | Should -Match 'pre_cluster_verification_run_id'
        $gh | Should -Match 'name: pre-cluster-verification'

        $gl = Get-Text 'pipelines/gitlab/stages/arm-deployment.yml'
        $gl | Should -Match 'job=pre-cluster-verify'
    }
}
