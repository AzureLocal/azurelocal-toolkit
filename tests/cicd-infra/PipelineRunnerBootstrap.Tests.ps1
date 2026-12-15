#Requires -Version 7.0

BeforeAll {
    $script:bootstrapPath = Join-Path $PSScriptRoot '../../scripts/common/pipeline-runner/Install-PipelineRunner.ps1'
    . $script:bootstrapPath

    $script:testClientId = '00000000-0000-0000-0000-000000000001'
    $script:testRepository = 'example-owner/example-repository'
    $script:testVaultId = '/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-example/providers/Microsoft.KeyVault/vaults/kv-example'
    $script:testToken = 'test-token-value-not-real'

    function New-TestConfig {
        return [ordered]@{
            admin_username           = 'runneruser'
            federated_repository     = $script:testRepository
            key_vault_id             = $script:testVaultId
            managed_identity_client  = $script:testClientId
            registration_secret_name = 'runner-registration'
            runner_labels            = @('self-hosted', 'linux')
            runner_version           = '2.329.0'
            runner_sha256            = ('a' * 64)
            terraform_version        = '1.17.2'
            ansible_core_version     = '2.18.6'
            azure_collection_version = '3.8.0'
            az_module_version        = '14.0.0'
            powershell_yaml_version  = '0.4.12'
            runner_directory         = '/opt/azl-runner-test'
        }
    }

    function ConvertTo-TestConfigB64 {
        param([Parameter(Mandatory)] $Config)
        $json = ConvertTo-Json -InputObject $Config -Depth 10 -Compress
        return [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($json))
    }
}

Describe 'Pipeline runner configuration validation' {
    It 'accepts a valid configuration and returns the parsed object' {
        $encoded = ConvertTo-TestConfigB64 (New-TestConfig)

        $result = ConvertFrom-RunnerConfig -EncodedConfig $encoded

        $result.federated_repository | Should -Be $script:testRepository
        $result.runner_labels.Count | Should -Be 2
        $result.runner_directory | Should -Be '/opt/azl-runner-test'
    }

    It 'rejects a runner_sha256 that is not 64 hexadecimal characters' {
        $config = New-TestConfig
        $config.runner_sha256 = 'not-a-sha256'

        { ConvertFrom-RunnerConfig -EncodedConfig (ConvertTo-TestConfigB64 $config) } |
            Should -Throw '*runner_sha256*'
    }

    It 'rejects a repository that is not owner/name' {
        $config = New-TestConfig
        $config.federated_repository = 'not-a-repository-path'

        { ConvertFrom-RunnerConfig -EncodedConfig (ConvertTo-TestConfigB64 $config) } |
            Should -Throw '*federated_repository*'
    }

    It 'rejects a missing required key' {
        $config = New-TestConfig
        $config.Remove('registration_secret_name')

        { ConvertFrom-RunnerConfig -EncodedConfig (ConvertTo-TestConfigB64 $config) } |
            Should -Throw '*registration_secret_name*'
    }

    It 'rejects a terraform_version that is not x.y.z' {
        $config = New-TestConfig
        $config.terraform_version = '1.17'

        { ConvertFrom-RunnerConfig -EncodedConfig (ConvertTo-TestConfigB64 $config) } |
            Should -Throw '*terraform_version*'
    }
}

Describe 'Managed identity and GitHub API calls' {
    BeforeEach {
        $script:lastRestCall = $null
        Mock Invoke-RestMethod {
            param($Method, $Uri, $Headers)
            if ($Uri -like '*metadata/identity/oauth2/token*') {
                return @{ access_token = 'mock-imds-access-token' }
            }
            if ($Uri -like 'https://*.vault.azure.net/secrets/*') {
                return @{ value = $script:testToken }
            }
            if ($Uri -like 'https://api.github.com/repos/*/registration-token') {
                $script:lastRestCall = @{ Method = [string] $Method; Uri = [string] $Uri; Accept = [string] $Headers['Accept']; ApiVersion = [string] $Headers['X-GitHub-Api-Version'] }
                return @{ token = $script:testToken }
            }
            throw 'Unexpected mocked REST request.'
        }
    }

    It 'requests an IMDS token with the configured managed identity client_id' {
        $null = Get-RegistrationCredential -Config (New-TestConfig)

        Should -Invoke Invoke-RestMethod -Times 1 -Exactly -ParameterFilter {
            $Uri -like '*metadata/identity/oauth2/token*' -and
            $Uri -like "*client_id=$script:testClientId*" -and
            $Headers.Metadata -eq 'true'
        }
    }

    It 'returns the Key Vault credential as a SecureString' {
        $credential = Get-RegistrationCredential -Config (New-TestConfig)

        $credential | Should -BeOfType [securestring]
    }

    It 'posts to the repository registration-token endpoint' {
        $credential = ConvertTo-SecureString -String $script:testToken -AsPlainText -Force

        $token = Get-GitHubRunnerRegistrationToken `
            -Repository $script:testRepository -Credential $credential

        $token | Should -BeOfType [securestring]
        $script:lastRestCall | Should -Not -BeNullOrEmpty
        $script:lastRestCall.Method | Should -Be 'Post'
        $script:lastRestCall.Uri | Should -Be 'https://api.github.com/repos/example-owner/example-repository/actions/runners/registration-token'
        $script:lastRestCall.Accept | Should -Be 'application/vnd.github+json'
        $script:lastRestCall.ApiVersion | Should -Be '2022-11-28'
    }
}

Describe 'Archive verification' {
    It 'rejects a GitHub runner archive whose SHA-256 does not match' {
        $config = New-TestConfig
        Mock Invoke-WebRequest {
            param($Uri, $OutFile)
            [IO.File]::WriteAllText($OutFile, 'mock archive')
        }
        Mock Get-FileHash { return @{ Hash = ('b' * 64) } }
        Mock Test-Path { return $false } -ParameterFilter {
            $Path -like '*.runner' -or $Path -like '*config.sh'
        }

        { Install-GitHubRunnerAgent -Config $config } | Should -Throw '*SHA-256*'
        Should -Invoke Invoke-WebRequest -Times 1 -Exactly
        Should -Invoke Get-FileHash -Times 1 -Exactly
    }

    It 'rejects a Terraform archive whose hash differs from SHA256SUMS' {
        $config = New-TestConfig
        Mock Test-Path { return $false } -ParameterFilter {
            $Path -eq '/usr/local/bin/terraform'
        }
        Mock Invoke-WebRequest {
            param($Uri, $OutFile)
            if ($Uri -like '*SHA256SUMS') {
                $line = ('{0}  terraform_{1}_linux_amd64.zip' -f ('a' * 64), $config.terraform_version)
                [IO.File]::WriteAllText($OutFile, "$line`n")
            }
            else {
                [IO.File]::WriteAllText($OutFile, 'mock zip')
            }
        }
        Mock Get-FileHash { return @{ Hash = ('b' * 64) } }

        { Install-Terraform -Config $config } | Should -Throw '*checksum*'
        Should -Invoke Invoke-WebRequest -Times 2 -Exactly
        Should -Invoke Get-FileHash -Times 1 -Exactly
    }
}

Describe 'Bootstrap orchestration' {
    BeforeEach {
        $script:callOrder = [System.Collections.Generic.List[string]]::new()
        Mock Assert-RunnerPrerequisite { $script:callOrder.Add('prerequisites') }
        Mock Install-AzureCli { $script:callOrder.Add('azure-cli') }
        Mock Install-AzModule { $script:callOrder.Add('az') }
        Mock Install-PowerShellYaml { $script:callOrder.Add('yaml') }
        Mock Install-Terraform { $script:callOrder.Add('terraform') }
        Mock Install-AnsibleTooling { $script:callOrder.Add('ansible') }
        Mock Install-GitHubRunnerAgent { $script:callOrder.Add('agent') }
        Mock Get-RegistrationCredential {
            $script:callOrder.Add('credential')
            return (ConvertTo-SecureString -String $script:testToken -AsPlainText -Force)
        }
        Mock Get-GitHubRunnerRegistrationToken {
            $script:callOrder.Add('registration-token')
            return (ConvertTo-SecureString -String $script:testToken -AsPlainText -Force)
        }
        Mock Register-GitHubRunner { $script:callOrder.Add('register') }
        Mock Install-GitHubRunnerService { $script:callOrder.Add('service') }
    }

    It 'runs prerequisites, tooling, agent, registration, and service in order' {
        Mock Test-Path { return $false } -ParameterFilter { $Path -like '*.runner' }
        $encoded = ConvertTo-TestConfigB64 (New-TestConfig)

        Invoke-PipelineRunnerBootstrap -ConfigB64 $encoded

        ($script:callOrder -join ',') | Should -Be (
            'prerequisites,azure-cli,az,yaml,terraform,ansible,agent,' +
            'credential,registration-token,register,service'
        )
        Should -Invoke Register-GitHubRunner -Times 1 -Exactly
        Should -Invoke Install-GitHubRunnerService -Times 1 -Exactly
    }

    It 'skips registration when the agent .runner file already exists' {
        Mock Test-Path { return $true } -ParameterFilter { $Path -like '*.runner' }
        $encoded = ConvertTo-TestConfigB64 (New-TestConfig)

        Invoke-PipelineRunnerBootstrap -ConfigB64 $encoded

        Should -Not -Invoke Register-GitHubRunner
        Should -Not -Invoke Get-RegistrationCredential
        Should -Not -Invoke Get-GitHubRunnerRegistrationToken
        Should -Invoke Install-GitHubRunnerService -Times 1 -Exactly
    }

    It 'never writes a credential or registration token with file-content commands' {
        Mock Test-Path { return $false } -ParameterFilter { $Path -like '*.runner' }
        Mock Set-Content {}
        Mock Out-File {}
        Mock Add-Content {}
        $encoded = ConvertTo-TestConfigB64 (New-TestConfig)

        Invoke-PipelineRunnerBootstrap -ConfigB64 $encoded

        Should -Not -Invoke Set-Content
        Should -Not -Invoke Out-File
        Should -Not -Invoke Add-Content
        Should -Invoke Get-RegistrationCredential -Times 1 -Exactly
        Should -Invoke Get-GitHubRunnerRegistrationToken -Times 1 -Exactly
    }
}

Describe 'Bootstrap script declarations' {
    It 'requires PowerShell 7, enables strict mode and terminating errors, and cites Microsoft Learn' {
        $content = Get-Content -Path $script:bootstrapPath -Raw

        $content | Should -Match '(?m)^#Requires -Version 7\.0\r?$'
        $content | Should -Match '(?m)^Set-StrictMode -Version Latest\r?$'
        $content | Should -Match "(?m)^\`$ErrorActionPreference = 'Stop'\r?$"
        $content | Should -Match 'https://learn\.microsoft\.com/'
    }
}
