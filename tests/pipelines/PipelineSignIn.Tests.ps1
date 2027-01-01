#Requires -Version 7.0
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }, powershell-yaml
# The Azure sign-in of a long pipeline job (scripts/common/pipeline/AzlPipelineSignIn.psm1): it asks the CI/CD platform for a new ID token and
# signs in again before the access token runs out. Az and the platform are mocked: no sign-in is made and no token is requested.
# Run: Import-Module Pester -RequiredVersion 5.9.1; Invoke-Pester ./tests/pipelines/PipelineSignIn.Tests.ps1
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Pester scopes.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'The action of a timer event runs outside the scope of the test; a global collects its calls.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Stub parameters mirror the Az cmdlets.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test helpers build in-memory fakes and temporary files.')]
param()

BeforeDiscovery {
    # The steps that wait long enough for an access token to run out: file, job and the script of the step.
    $script:LongSteps = @(
        @{ File = 'ztp.yml'; Job = 'execute'; Script = 'Invoke-ZtpEnvironment.ps1' }
        @{ File = 'os-configuration.yml'; Job = 'apply'; Script = 'Invoke-AzureLocalOsConfiguration.ps1' }
        @{ File = 'arm-deployment.yml'; Job = 'validate'; Script = 'Invoke-AzureLocalArmDeployment.ps1' }
        @{ File = 'arm-deployment.yml'; Job = 'deploy'; Script = 'Invoke-AzureLocalArmDeployment.ps1' }
        @{ File = 'post-deployment.yml'; Job = 'apply'; Script = 'Invoke-AzureLocalPostDeployment.ps1' }
    )
}

BeforeAll {
    $script:Repo = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..'))
    Import-Module powershell-yaml
    $script:ModulePath = [IO.Path]::Combine($script:Repo, 'scripts', 'common', 'pipeline', 'AzlPipelineSignIn.psm1')
    $script:Names = 'PIPELINE_OIDC_REQUEST_URL', 'PIPELINE_OIDC_REQUEST_TOKEN', 'ACTIONS_ID_TOKEN_REQUEST_URL', 'ACTIONS_ID_TOKEN_REQUEST_TOKEN', 'SYSTEM_OIDCREQUESTURI', 'SYSTEM_ACCESSTOKEN', 'AZURESUBSCRIPTION_SERVICE_CONNECTION_ID', 'GITLAB_CI', 'ARM_OIDC_TOKEN'
    $script:Saved = @{}
    foreach ($n in $script:Names) { $script:Saved[$n] = [Environment]::GetEnvironmentVariable($n) }
    function Clear-Platform { foreach ($n in $script:Names) { [Environment]::SetEnvironmentVariable($n, $null) } }
    # Az.Accounts is not loaded in the test: the module under test calls these by name, and a global stub is what it finds.
    function global:Get-AzContext { [CmdletBinding()] param() }
    function global:Connect-AzAccount { [CmdletBinding()] param([switch]$ServicePrincipal, [string]$ApplicationId, [string]$Tenant, [string]$FederatedToken, [string]$Subscription) }
    function New-Context([string]$Type = 'ServicePrincipal') {
        [pscustomobject]@{ Account = [pscustomobject]@{ Id = '11111111-1111-1111-1111-111111111111'; Type = $Type }; Tenant = [pscustomobject]@{ Id = '22222222-2222-2222-2222-222222222222' }; Subscription = [pscustomobject]@{ Id = '33333333-3333-3333-3333-333333333333' } }
    }
    function Get-Workflow([string]$Name) { ConvertFrom-Yaml ([IO.File]::ReadAllText([IO.Path]::Combine($script:Repo, 'pipelines', 'github-actions', $Name))) -Ordered }
}

AfterAll {
    foreach ($n in $script:Names) { [Environment]::SetEnvironmentVariable($n, $script:Saved[$n]) }
    Remove-Item Function:\Get-AzContext, Function:\Connect-AzAccount -ErrorAction SilentlyContinue
    Remove-Variable -Name AzlSignInCalls -Scope Global -ErrorAction SilentlyContinue
    Remove-Module AzlPipelineSignIn -ErrorAction SilentlyContinue
}

Describe 'AzlPipelineSignIn.psm1' {
    BeforeEach {
        Clear-Platform
        Import-Module $script:ModulePath -Force
        $global:AzlSignInCalls = [System.Collections.Generic.List[object]]::new()
        Mock Get-AzContext -ModuleName AzlPipelineSignIn { New-Context }
        Mock Connect-AzAccount -ModuleName AzlPipelineSignIn { $global:AzlSignInCalls.Add([pscustomobject]@{ Application = $ApplicationId; Tenant = $Tenant; Token = $FederatedToken; Subscription = $Subscription; ServicePrincipal = [bool]$ServicePrincipal }) }
        Mock Invoke-RestMethod -ModuleName AzlPipelineSignIn { [pscustomobject]@{ value = 'id-token-from-github'; oidcToken = 'id-token-from-azure-devops' } }
    }
    AfterEach { Stop-AzlPipelineSignInRefresh -Quiet }

    Context 'which platform can issue a new ID token' {
        It 'finds none outside a pipeline' { Get-AzlPipelineIdTokenSource | Should -Be '' }
        It 'finds GitHub from the values the workflow hands to the step, and from the runner''s own names' {
            $env:PIPELINE_OIDC_REQUEST_URL = 'https://token.example/id?x=1'; $env:PIPELINE_OIDC_REQUEST_TOKEN = 'request-token'
            Get-AzlPipelineIdTokenSource | Should -Be 'GitHub'
            Clear-Platform
            $env:ACTIONS_ID_TOKEN_REQUEST_URL = 'https://token.example/id'; $env:ACTIONS_ID_TOKEN_REQUEST_TOKEN = 'request-token'
            Get-AzlPipelineIdTokenSource | Should -Be 'GitHub'
        }
        It 'finds Azure DevOps and GitLab from their variables' {
            $env:SYSTEM_OIDCREQUESTURI = 'https://dev.example/oidc'; $env:SYSTEM_ACCESSTOKEN = 'job-token'; $env:AZURESUBSCRIPTION_SERVICE_CONNECTION_ID = 'connection-id'
            Get-AzlPipelineIdTokenSource | Should -Be 'AzureDevOps'
            Clear-Platform
            $env:GITLAB_CI = 'true'; $env:ARM_OIDC_TOKEN = 'id-token-from-gitlab'
            Get-AzlPipelineIdTokenSource | Should -Be 'GitLab'
        }
        It 'needs both halves: a URL without its token is no source' {
            $env:PIPELINE_OIDC_REQUEST_URL = 'https://token.example/id'
            Get-AzlPipelineIdTokenSource | Should -Be ''
        }
    }

    Context 'Update-AzlPipelineSignIn' {
        It 'on GitHub asks the endpoint for the Entra audience and signs in again as the same application, tenant and subscription' {
            $env:PIPELINE_OIDC_REQUEST_URL = 'https://token.example/id?x=1'; $env:PIPELINE_OIDC_REQUEST_TOKEN = 'request-token'
            $r = Update-AzlPipelineSignIn -Force
            $r.Status | Should -Be 'Renewed'
            $r.Platform | Should -Be 'GitHub'
            Should -Invoke Invoke-RestMethod -ModuleName AzlPipelineSignIn -Times 1 -Exactly -ParameterFilter {
                $Method -eq 'Get' -and $Uri -eq 'https://token.example/id?x=1&audience=api%3A%2F%2FAzureADTokenExchange' -and $Headers['Authorization'] -eq 'Bearer request-token'
            }
            $global:AzlSignInCalls.Count | Should -Be 1
            $global:AzlSignInCalls[0].ServicePrincipal | Should -BeTrue
            $global:AzlSignInCalls[0].Application | Should -Be '11111111-1111-1111-1111-111111111111'
            $global:AzlSignInCalls[0].Tenant | Should -Be '22222222-2222-2222-2222-222222222222'
            $global:AzlSignInCalls[0].Subscription | Should -Be '33333333-3333-3333-3333-333333333333'
            $global:AzlSignInCalls[0].Token | Should -Be 'id-token-from-github'
        }

        It 'renews a federated sign-in, which Az.Accounts reports as ClientAssertion' {
            $env:ACTIONS_ID_TOKEN_REQUEST_URL = 'https://token.example/id'; $env:ACTIONS_ID_TOKEN_REQUEST_TOKEN = 'request-token'
            $global:AzlSignInType = 'ClientAssertion'
            Mock -ModuleName AzlPipelineSignIn Get-AzContext {
                [pscustomobject]@{ Account = [pscustomobject]@{ Type = $global:AzlSignInType; Id = '11111111-1111-1111-1111-111111111111' }; Tenant = [pscustomobject]@{ Id = '22222222-2222-2222-2222-222222222222' }; Subscription = [pscustomobject]@{ Id = '33333333-3333-3333-3333-333333333333' } }
            }
            (Update-AzlPipelineSignIn -Force).Status | Should -Be 'Renewed'
        }
        It 'adds the audience with ? when the endpoint has no query' {
            $env:ACTIONS_ID_TOKEN_REQUEST_URL = 'https://token.example/id'; $env:ACTIONS_ID_TOKEN_REQUEST_TOKEN = 'request-token'
            (Update-AzlPipelineSignIn -Force).Status | Should -Be 'Renewed'
            Should -Invoke Invoke-RestMethod -ModuleName AzlPipelineSignIn -Times 1 -Exactly -ParameterFilter { $Uri -eq 'https://token.example/id?audience=api%3A%2F%2FAzureADTokenExchange' }
        }

        It 'on GitLab signs in with the ID token of the job, and on Azure DevOps with the token of the service connection' {
            $env:GITLAB_CI = 'true'; $env:ARM_OIDC_TOKEN = 'id-token-from-gitlab'
            (Update-AzlPipelineSignIn -Force).Platform | Should -Be 'GitLab'
            $global:AzlSignInCalls[0].Token | Should -Be 'id-token-from-gitlab'
            Clear-Platform
            $env:SYSTEM_OIDCREQUESTURI = 'https://dev.example/oidc'; $env:SYSTEM_ACCESSTOKEN = 'job-token'; $env:AZURESUBSCRIPTION_SERVICE_CONNECTION_ID = 'connection-id'
            (Update-AzlPipelineSignIn -Force).Platform | Should -Be 'AzureDevOps'
            $global:AzlSignInCalls[1].Token | Should -Be 'id-token-from-azure-devops'
            Should -Invoke Invoke-RestMethod -ModuleName AzlPipelineSignIn -Times 1 -Exactly -ParameterFilter { $Method -eq 'Post' -and $Uri -eq 'https://dev.example/oidc?api-version=7.1&serviceConnectionId=connection-id' -and $Headers['Authorization'] -eq 'Bearer job-token' }
        }

        It 'does nothing before the interval has passed' {
            $env:PIPELINE_OIDC_REQUEST_URL = 'https://token.example/id'; $env:PIPELINE_OIDC_REQUEST_TOKEN = 'request-token'
            (Update-AzlPipelineSignIn -Force).Status | Should -Be 'Renewed'
            (Update-AzlPipelineSignIn -MinimumIntervalMinutes 30).Status | Should -Be 'NotDue'
            $global:AzlSignInCalls.Count | Should -Be 1
        }

        It 'does nothing outside a pipeline, and never replaces the sign-in of a person' {
            (Update-AzlPipelineSignIn -Force).Status | Should -Be 'NotAvailable'
            $env:PIPELINE_OIDC_REQUEST_URL = 'https://token.example/id'; $env:PIPELINE_OIDC_REQUEST_TOKEN = 'request-token'
            Mock Get-AzContext -ModuleName AzlPipelineSignIn { New-Context -Type 'User' }
            (Update-AzlPipelineSignIn -Force).Status | Should -Be 'NotAvailable'
            $global:AzlSignInCalls.Count | Should -Be 0
        }

        It 'reports a renewal that fails without throwing, keeps the sign-in and tries again sooner than the interval' {
            $env:PIPELINE_OIDC_REQUEST_URL = 'https://token.example/id'; $env:PIPELINE_OIDC_REQUEST_TOKEN = 'request-token'
            Mock Connect-AzAccount -ModuleName AzlPipelineSignIn { throw 'AADSTS700024: Client assertion is not within its valid time range.' }
            $r = Update-AzlPipelineSignIn -Force
            $r.Status | Should -Be 'Failed'
            $r.Message | Should -Match 'AADSTS700024'
            (Update-AzlPipelineSignIn -MinimumIntervalMinutes 30).Status | Should -Be 'NotDue'
            @(Get-AzlPipelineSignInRenewal | Where-Object Status -EQ 'Failed').Count | Should -Be 1
        }

        It 'never writes a token to the output' {
            $env:PIPELINE_OIDC_REQUEST_URL = 'https://token.example/id'; $env:PIPELINE_OIDC_REQUEST_TOKEN = 'request-token'
            $text = (Update-AzlPipelineSignIn -Force | Out-String)
            $text | Should -Not -Match 'id-token-from-github|request-token'
        }
    }

    Context 'Start-AzlPipelineSignInRefresh' {
        It 'returns false and sets no timer outside a pipeline' {
            Start-AzlPipelineSignInRefresh | Should -BeFalse
            Get-EventSubscriber -SourceIdentifier AzlPipelineSignInRefresh -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
        }

        It 'sets one timer in a pipeline, and Stop removes it' {
            $env:PIPELINE_OIDC_REQUEST_URL = 'https://token.example/id'; $env:PIPELINE_OIDC_REQUEST_TOKEN = 'request-token'
            Start-AzlPipelineSignInRefresh -IntervalMinutes 30 -CheckSeconds 3600 | Should -BeTrue
            Start-AzlPipelineSignInRefresh -IntervalMinutes 30 -CheckSeconds 3600 | Should -BeTrue   # a second call replaces the first timer
            @(Get-EventSubscriber -SourceIdentifier AzlPipelineSignInRefresh).Count | Should -Be 1
            $global:AzlSignInCalls.Count | Should -Be 0 -Because 'the step has just signed in: the first renewal is due after the interval'
            Stop-AzlPipelineSignInRefresh -Quiet
            Get-EventSubscriber -SourceIdentifier AzlPipelineSignInRefresh -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
        }
    }

    Context 'the module text' {
        It 'stores no secret and reads the identity from the Az context, not from a file' {
            $text = [IO.File]::ReadAllText($script:ModulePath)
            $text | Should -Match '(?m)^#Requires -Version 7\.0'
            $text | Should -Match 'Set-StrictMode -Version Latest'
            $text | Should -Not -Match 'ClientSecret|-Credential|ConvertTo-SecureString|Set-Content|Out-File|Add-Content'
            $text | Should -Match 'Connect-AzAccount'
            $text | Should -Match '-FederatedToken|FederatedToken = '
        }
    }
}

Describe 'The long steps of the GitHub workflows renew the sign-in' {
    It '<File> job <Job>: the step that runs <Script> is handed the ID token endpoint and starts the renewal first' -ForEach $script:LongSteps {
        $doc = Get-Workflow $File
        $steps = @($doc['jobs'][$Job]['steps'])
        $index = -1
        # the step is the one that runs the script: its run text or its name says so (some files name the script in an env value)
        for ($i = 0; $i -lt $steps.Count; $i++) { if ("$($steps[$i]['name'])`n$($steps[$i]['run'])" -match [regex]::Escape($Script) -and [string]$steps[$i]['run'] -match '(?m)^exit \$LASTEXITCODE') { $index = $i; break } }
        $index | Should -BeGreaterThan 0 -Because "$File job $Job runs $Script"
        $long = $steps[$index]
        $long['env']['PIPELINE_OIDC_REQUEST_URL'] | Should -Be '${{ steps.oidc.outputs.url }}'
        $long['env']['PIPELINE_OIDC_REQUEST_TOKEN'] | Should -Be '${{ steps.oidc.outputs.token }}'
        $lines = @(([string]$long['run']) -split "`r?`n")
        $lines[0] | Should -Be 'Import-Module ./scripts/common/pipeline/AzlPipelineSignIn.psm1' -Because 'the renewal starts before the long script'
        $lines[1] | Should -Be '$null = Start-AzlPipelineSignInRefresh'
        # the step before it reads the endpoint from the runner, masks the request token and hands both on
        $oidc = $steps | Where-Object { $_.Contains('id') -and $_['id'] -eq 'oidc' }
        $oidc | Should -Not -BeNullOrEmpty
        [array]::IndexOf($steps, $oidc) | Should -BeLessThan $index
        [string]$oidc['uses'] | Should -Match '^actions/github-script@v\d+$'
        [string]$oidc['with']['script'] | Should -Match 'core\.setSecret\(process\.env\.ACTIONS_ID_TOKEN_REQUEST_TOKEN\)'
        $doc['permissions']['id-token'] | Should -Be 'write'
    }

    It 'sign-in-check.yml only reads: it binds no environment and runs the read-only check script' {
        $doc = Get-Workflow 'sign-in-check.yml'
        foreach ($job in $doc['jobs'].Keys) { $doc['jobs'][$job].Contains('environment') | Should -BeFalse }
        $text = [IO.File]::ReadAllText([IO.Path]::Combine($script:Repo, 'pipelines', 'github-actions', 'sign-in-check.yml'))
        $text | Should -Match 'Test-AzlPipelineSignIn\.ps1'
        $check = [IO.File]::ReadAllText([IO.Path]::Combine($script:Repo, 'scripts', 'common', 'pipeline', 'Test-AzlPipelineSignIn.ps1'))
        $ast = [System.Management.Automation.Language.Parser]::ParseInput($check, [ref]$null, [ref]$null)
        $commands = @($ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.CommandAst] }, $true) | ForEach-Object { $_.GetCommandName() } | Where-Object { $_ } | Sort-Object -Unique)
        @($commands | Where-Object { $_ -match '^(New|Set|Remove|Update|Register|Unregister|Restart|Stop|Start|Invoke)-Az' -and $_ -notin 'Invoke-AzRestMethod', 'Start-AzlPipelineSignInRefresh', 'Stop-AzlPipelineSignInRefresh', 'Update-AzlPipelineSignIn' }) | Should -BeNullOrEmpty
        # every REST call of the check is a GET
        @([regex]::Matches($check, '-Method\s+(\w+)') | ForEach-Object { $_.Groups[1].Value } | Sort-Object -Unique) | Should -Be @('GET')
    }
}
