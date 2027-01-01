#Requires -Version 7.0
<#
.SYNOPSIS
    The CI/CD infrastructure of automation / 01-cicd-infra (tasks 01 to 06) for GitHub, GitLab and Azure DevOps.

.DESCRIPTION
    Every task script in scripts/deploy/01-cicd-infra calls one function here, so the three platforms share one implementation. All inputs come from the devops, azure, key_vaults and landing_zone
    sections of infrastructure.yml (schema 5.5). No secret is a parameter: platform tokens come from the environment
    (GH_TOKEN, GITLAB_TOKEN, AZURE_DEVOPS_EXT_PAT) or from devops.api_token, a keyvault:// reference.

    ConvertTo-AzlCicdSetting      infrastructure.yml (as a hashtable) to the settings every task reads
    Get-AzlCicdSetting            Read, validate and convert an infrastructure.yml file
    Invoke-AzlCicdBootstrap        Task 01: app registration, service principal, federated credentials, roles, providers
    New-AzlCicdProject             Task 02: the repository or project, from the template
    Set-AzlCicdProjectSetting     Task 03: branch protection, approvals, merge and security settings
    New-AzlCicdEnvironment         Task 04: environments with approval gates
    Set-AzlCicdVariable            Task 05: ARM_* secrets and variables per environment, the runner label and approval environments the
                                   pipelines select (devops.pipelines), and the Azure DevOps service connection
    Get-AzlCicdPipelineInput       The runner label, agent pool and approval environments of the pipelines, each with its infrastructure key
    Export-AzlCicdPipelineSetting  Task 05 (D126): the pipeline values a platform reads only from a file (the Azure DevOps settings files, the schedule)
    Set-AzlGitLabPipelineSchedule  Task 05 (D126): the GitLab project schedule of the check for updates
    Invoke-AzlCicdRunnerDeployment Task 06: terraform init, validate, plan and, only with -Apply, apply of the cicd-infra environment

    Every function that changes something supports -WhatIf: it reads what exists and reports what it would do. Each is
    idempotent: it creates what is missing and leaves the rest. Native tools and REST calls go through Invoke-AzlNative and
    Invoke-AzlRest, which the tests replace.
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', 'secrets', 'AzlSecret.psm1'))

$script:Token = $null
$script:LogPath = ''

# The Terraform state names the pipelines and task 06 use when the file does not set them. Each is the default the master registry gives:
# devops.state.container (tfstate), devops.state.key (cicd-infra.tfstate, the CI/CD runners' state) and devops.state.azure_local_key
# (azure-local.tfstate, the state of the azure-local environment; schema 5.6.28). tests/pipelines/PipelineSettings.Tests.ps1 compares them
# with the registry.
$script:AzlStateContainerDefault = 'tfstate'
$script:AzlCicdStateKeyDefault = 'cicd-infra.tfstate'
$script:AzlAzureLocalStateKey = 'azure-local.tfstate'

# The defaults of the devops.pipelines keys task 05 turns into pipeline variables (schema 5.6.28), and of the deployment wait times the
# GitHub job timeouts are derived from. Each is the default the master registry gives; tests/pipelines/PipelineSettings.Tests.ps1 compares
# them with the registry.
$script:AzlPipelineDefault = [ordered]@{
    'devops.pipelines.infrastructure_file'          = 'config/infrastructure.yml'
    'devops.pipelines.handoff_path'                 = 'ztp-state'
    'devops.pipelines.ztp_repository'               = 'AzureLocal/azurelocal-ztp'
    'devops.pipelines.ztp_ref'                      = 'main'
    'devops.pipelines.tool_versions.terraform'      = '1.16.3'
    'devops.pipelines.tool_versions.python'         = '3.12'
    'devops.pipelines.tool_versions.ansible_core'   = '2.21.5'
    'devops.pipelines.tool_versions.ansible_lint'   = '26.10.1'
    'devops.pipelines.tool_versions.az_powershell'  = '16.3.0'
    'devops.pipelines.tool_versions.powershell_yaml' = '0.4.12'
    'devops.pipelines.tool_versions.az_keyvault'    = '6.6.1'
    'devops.pipelines.schedules.check_for_updates'  = '17 4 * * *'
    'deployment.validate_timeout_minutes'           = 90
    'deployment.deploy_timeout_minutes'             = 360
}
# The time a job gets on top of the wait of the ARM deployment script, for the preconditions, the report and the upload: the toolkit's own
# margin, not a setting of a deployment.
$script:AzlJobTimeoutMarginMinutes = 60

# ---------------------------------------------------------------------------------------------------------------------
# Plumbing
# ---------------------------------------------------------------------------------------------------------------------

function Write-AzlCicdLog {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Message, [ValidateSet('INFO', 'WARN', 'ERROR')][string]$Level = 'INFO')
    $line = '[{0}] [{1}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Level, $Message
    switch ($Level) {
        'WARN' { Write-Warning $Message }
        'ERROR' { Write-Host $line -ForegroundColor Red }
        default { Write-Host $line }
    }
    if ($script:LogPath) { Add-Content -LiteralPath $script:LogPath -Value $line }
}

function Initialize-AzlCicdLog {
    <# Sets the log file: LogPath, else logs/<TaskName>/<timestamp>.log in the repository. #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$TaskName, [string]$LogPath = '')
    if (-not $LogPath) {
        $LogPath = Join-Path (Join-Path (Join-Path $PSScriptRoot '../../..') 'logs') (Join-Path $TaskName ((Get-Date).ToString('yyyyMMdd-HHmmss') + '.log'))
    }
    $parent = Split-Path -Path $LogPath -Parent
    if ($parent -and -not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
    $script:LogPath = $LogPath
    return $LogPath
}

function Invoke-AzlNative {
    <#
    .SYNOPSIS
        Runs a native command and returns ExitCode and Output. Arguments are never logged, so a secret in one cannot leak.
        Throws on a non-zero exit unless -AllowFailure.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [string[]]$ArgumentList = @(),
        [string]$InputText,
        [switch]$AllowFailure,
        [string]$WorkingDirectory
    )
    $command = Get-Command -Name $FilePath -ErrorAction SilentlyContinue
    if (-not $command) { throw "'$FilePath' was not found in PATH." }
    if ($WorkingDirectory) { Push-Location -LiteralPath $WorkingDirectory }
    try {
        $global:LASTEXITCODE = 0
        $output = if ($PSBoundParameters.ContainsKey('InputText')) { $InputText | & $command.Source @ArgumentList 2>&1 } else { & $command.Source @ArgumentList 2>&1 }
        $code = $LASTEXITCODE
    }
    finally {
        if ($WorkingDirectory) { Pop-Location }
    }
    $text = (@($output) | ForEach-Object { "$_" }) -join "`n"
    if ($code -ne 0 -and -not $AllowFailure) {
        $shown = if ($text.Length -gt 600) { $text.Substring(0, 600) + '...' } else { $text }
        throw "$FilePath exited with code $code. $shown"
    }
    [pscustomobject]@{ ExitCode = $code; Output = $text.Trim() }
}

function Invoke-AzlRest {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('GET', 'POST', 'PUT', 'PATCH', 'DELETE')][string]$Method,
        [Parameter(Mandatory)][string]$Uri,
        [hashtable]$Headers = @{},
        [object]$Body,
        [switch]$AllowNotFound
    )
    $params = @{ Method = $Method; Uri = $Uri; Headers = $Headers; ErrorAction = 'Stop' }
    if ($null -ne $Body) {
        $params.Body = ($Body | ConvertTo-Json -Depth 12 -Compress)
        $params.ContentType = 'application/json'
    }
    try {
        return Invoke-RestMethod @params
    }
    catch {
        $status = if ($_.Exception.PSObject.Properties['Response'] -and $_.Exception.Response) { [int]$_.Exception.Response.StatusCode } else { 0 }
        if ($AllowNotFound -and $status -eq 404) { return $null }
        throw
    }
}

function Get-AzlValue {
    [CmdletBinding()]
    param([object]$Node, [Parameter(Mandatory)][string]$Path, [object]$Default = $null)
    $current = $Node
    foreach ($part in $Path.Split('.')) {
        if ($current -is [System.Collections.IDictionary] -and $current.Contains($part)) { $current = $current[$part] } else { return $Default }
    }
    if ($null -eq $current -or ($current -is [string] -and [string]::IsNullOrWhiteSpace($current))) { return $Default }
    return $current
}

function Get-AzlList {
    # Emits the items (nothing for null); callers wrap the call in @().
    param([object]$Value)
    if ($null -eq $Value) { return }
    if ($Value -is [string]) { return $Value }
    return $Value
}

function Get-AzlCicdSecretValue {
    <# Reads a secret reference through the toolkit's one secret resolver (any provider). The value is returned, never logged. #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Reference, [Parameter(Mandatory)][AllowNull()][System.Collections.IDictionary]$Infrastructure)
    return (Get-AzlSecretPlainText -Reference $Reference -Infrastructure $Infrastructure)
}

function Format-AzlResult {
    param([string]$Task, [string]$Action, [string]$Target, [ValidateSet('Created', 'Exists', 'Updated', 'Planned', 'Skipped', 'Done')][string]$Status, [string]$Detail = '')
    [pscustomobject]@{ Task = $Task; Action = $Action; Target = $Target; Status = $Status; Detail = $Detail }
}

# ---------------------------------------------------------------------------------------------------------------------
# Settings
# ---------------------------------------------------------------------------------------------------------------------

function ConvertTo-AzlCicdSetting {
    <#
    .SYNOPSIS
        Converts a loaded infrastructure.yml (a hashtable) to the settings that tasks 01 to 06 read, with defaults applied.
    .PARAMETER Infrastructure
        The file as a hashtable (Import-AzlInfrastructure).
    .PARAMETER Platform
        Overrides devops.platform.
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.Specialized.OrderedDictionary])]
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Infrastructure, [string]$Platform = '')

    $devops = Get-AzlValue $Infrastructure 'devops'
    if ($devops -isnot [System.Collections.IDictionary]) { throw 'The infrastructure file has no devops section. See config/variables/examples/infrastructure.example.yml.' }
    $platform = if ($Platform) { $Platform } else { [string](Get-AzlValue $devops 'platform') }
    if ($platform -notin @('github', 'gitlab', 'azure_devops')) { throw "devops.platform must be github, gitlab or azure_devops (got '$platform')." }

    $defaultUrl = @{ github = 'https://github.com'; gitlab = 'https://gitlab.com'; azure_devops = 'https://dev.azure.com' }[$platform]
    $url = ([string](Get-AzlValue $devops 'url' $defaultUrl)).TrimEnd('/')
    $organization = [string](Get-AzlValue $devops 'organization')
    $project = [string](Get-AzlValue $devops 'project')
    $scmUrl = switch ($platform) {
        'gitlab' { $url }
        default { if ($organization -and -not $url.EndsWith("/$organization")) { "$url/$organization" } else { $url } }
    }

    $subscriptions = @(Get-AzlList (Get-AzlValue $Infrastructure 'landing_zone.subscriptions') | ForEach-Object {
            if ($_ -is [System.Collections.IDictionary]) { [pscustomobject]@{ Name = [string]$_['name']; Id = [string]$_['id']; Role = [string]$_['role'] } }
        })
    $azureSubscription = [string](Get-AzlValue $Infrastructure 'azure.subscription_id')
    $devopsSubscriptionName = [string](Get-AzlValue $devops 'subscription')
    $devopsSubscription = $subscriptions | Where-Object { $_.Name -eq $devopsSubscriptionName -and $_.Id } | Select-Object -First 1
    if (-not $devopsSubscription) { $devopsSubscription = $subscriptions | Where-Object { $_.Role -eq 'devops' -and $_.Id } | Select-Object -First 1 }
    $devopsSubscriptionId = if ($devopsSubscription) { $devopsSubscription.Id } else { $azureSubscription }

    $roleSubscriptions = @(@($azureSubscription, $devopsSubscriptionId) + @($subscriptions | Where-Object { $_.Role -in @('azure_local', 'devops', 'management', 'connectivity') -and $_.Id } | ForEach-Object { $_.Id }) |
            Where-Object { $_ } | Select-Object -Unique)

    $keyVaults = @(Get-AzlList (Get-AzlValue $Infrastructure 'key_vaults') | ForEach-Object {
            if ($_ -is [System.Collections.IDictionary]) { [pscustomobject]@{ Name = [string]$_['name']; SubscriptionId = [string]$_['subscription_id']; ResourceGroup = [string]$_['resource_group'] } }
        })

    $environments = @(Get-AzlList (Get-AzlValue $devops 'environments') | ForEach-Object {
            if ($_ -is [System.Collections.IDictionary]) {
                [pscustomobject]@{
                    Name             = [string]$_['name']
                    ApprovalRequired = [bool](Get-AzlValue $_ 'approval_required' $false)
                    # Whether the file states approval_required at all. An environment a pipeline changes something through needs the key in so many words:
                    # true (it waits for its approvers) or false (unattended: its jobs run straight on). A missing key is refused by task 05.
                    ApprovalStated   = $_.Contains('approval_required') -and $null -ne $_['approval_required']
                    Approvers        = @(Get-AzlList (Get-AzlValue $_ 'approvers') | Where-Object { $_ })
                    WaitMinutes      = [int](Get-AzlValue $_ 'wait_minutes' 0)
                    Branch           = [string](Get-AzlValue $_ 'deployment_branch' 'main')
                }
            }
        })

    $runners = @(Get-AzlList (Get-AzlValue $devops 'runners') | ForEach-Object {
            if ($_ -is [System.Collections.IDictionary]) {
                $os = [string]$_['os_type']
                [pscustomobject]@{
                    Name               = [string]$_['name']
                    OsType             = $os
                    Purpose            = [string](Get-AzlValue $_ 'purpose' 'general')
                    Count              = [int](Get-AzlValue $_ 'count' 1)
                    ComputeType        = [string](Get-AzlValue $_ 'compute_type' 'vm')
                    Size               = [string](Get-AzlValue $_ 'size' $(if ($os -eq 'windows') { 'Standard_D4s_v5' } else { 'Standard_D2s_v5' }))
                    Labels             = @(Get-AzlList (Get-AzlValue $_ 'labels') | Where-Object { $_ })
                    RegistrationSecret = [string](Get-AzlValue $_ 'registration_secret')
                    Pool               = [string](Get-AzlValue $_ 'pool')
                    PrivateIps         = @(Get-AzlList (Get-AzlValue $_ 'private_ips') | Where-Object { $_ })
                    SubnetName         = [string](Get-AzlValue $_ 'subnet.name')
                    SubnetPrefix       = [string](Get-AzlValue $_ 'subnet.prefix')
                    DataDiskGb         = [int](Get-AzlValue $_ 'data_disk_gb' 0)
                }
            }
        })

    # devops.pipelines (schema 5.6.25): the runner label and the approval environment of each toolkit pipeline. Schema 5.6.27: on Azure DevOps the name of
    # the service connection task 05 creates and the name of the variable group it writes the sign-in values to.
    # Schema 5.6.28: the infrastructure file and handoff path the pipelines pass to the scripts, and the tool versions every pipeline installs.
    $pipelineEnvironments = Get-AzlValue $devops 'pipelines.environments' @{}
    $toolVersions = Get-AzlValue $devops 'pipelines.tool_versions' @{}
    $pipelines = [pscustomobject]@{
        RunnerLabel        = [string](Get-AzlValue $devops 'pipelines.runner_label')
        ServiceConnection  = [string](Get-AzlValue $devops 'pipelines.service_connection')
        VariableGroup      = [string](Get-AzlValue $devops 'pipelines.variable_group')
        InfrastructureFile = [string](Get-AzlValue $devops 'pipelines.infrastructure_file' $script:AzlPipelineDefault['devops.pipelines.infrastructure_file'])
        HandoffPath        = [string](Get-AzlValue $devops 'pipelines.handoff_path' $script:AzlPipelineDefault['devops.pipelines.handoff_path'])
        AnsibleRunnerLabel = [string](Get-AzlValue $devops 'pipelines.ansible_runner_label')
        ZtpRunnerLabel     = [string](Get-AzlValue $devops 'pipelines.ztp_runner_label')
        ZtpRepository      = [string](Get-AzlValue $devops 'pipelines.ztp_repository' $script:AzlPipelineDefault['devops.pipelines.ztp_repository'])
        ZtpRef             = [string](Get-AzlValue $devops 'pipelines.ztp_ref' $script:AzlPipelineDefault['devops.pipelines.ztp_ref'])
        ToolVersions       = [ordered]@{
            terraform       = [string](Get-AzlValue $toolVersions 'terraform' $script:AzlPipelineDefault['devops.pipelines.tool_versions.terraform'])
            python          = [string](Get-AzlValue $toolVersions 'python' $script:AzlPipelineDefault['devops.pipelines.tool_versions.python'])
            ansible_core    = [string](Get-AzlValue $toolVersions 'ansible_core' $script:AzlPipelineDefault['devops.pipelines.tool_versions.ansible_core'])
            ansible_lint    = [string](Get-AzlValue $toolVersions 'ansible_lint' $script:AzlPipelineDefault['devops.pipelines.tool_versions.ansible_lint'])
            az_powershell   = [string](Get-AzlValue $toolVersions 'az_powershell' $script:AzlPipelineDefault['devops.pipelines.tool_versions.az_powershell'])
            powershell_yaml = [string](Get-AzlValue $toolVersions 'powershell_yaml' $script:AzlPipelineDefault['devops.pipelines.tool_versions.powershell_yaml'])
            az_keyvault     = [string](Get-AzlValue $toolVersions 'az_keyvault' $script:AzlPipelineDefault['devops.pipelines.tool_versions.az_keyvault'])
        }
        Environments = [ordered]@{
            ztp                            = [string](Get-AzlValue $pipelineEnvironments 'ztp')
            os_configuration               = [string](Get-AzlValue $pipelineEnvironments 'os_configuration')
            os_configuration_clear_storage = [string](Get-AzlValue $pipelineEnvironments 'os_configuration_clear_storage')
            arm_deployment                 = [string](Get-AzlValue $pipelineEnvironments 'arm_deployment')
            cicd_infra                     = [string](Get-AzlValue $pipelineEnvironments 'cicd_infra')
            terraform_deployment           = [string](Get-AzlValue $pipelineEnvironments 'terraform_deployment')
            operations                = [string](Get-AzlValue $pipelineEnvironments 'operations')
        }
        # Schema 5.6.28: when the scheduled pipelines run. A platform reads a schedule only from the pipeline file (GitHub, Azure DevOps) or from the
        # project (GitLab), never from a variable, so task 05 reports the value to use instead of setting a variable.
        Schedules = [ordered]@{
            check_for_updates = [string](Get-AzlValue $devops 'pipelines.schedules.check_for_updates' $script:AzlPipelineDefault['devops.pipelines.schedules.check_for_updates'])
        }
    }
    $auth = Get-AzlValue $devops 'authentication' @{}
    [ordered]@{
        Platform             = $platform
        Url                  = $url
        Organization         = $organization
        Project              = $project
        ScmUrl               = $scmUrl
        Infrastructure       = $Infrastructure
        ApiTokenReference    = [string](Get-AzlValue $devops 'api_token')
        TenantId             = [string](Get-AzlValue $Infrastructure 'azure.tenant_id')
        Location             = [string](Get-AzlValue $Infrastructure 'azure.location')
        AzureSubscriptionId  = $azureSubscription
        AzureResourceGroup   = [string](Get-AzlValue $Infrastructure 'azure.resource_group')
        AppName              = [string](Get-AzlValue $Infrastructure 'azure.automation_identity.name' 'azurelocal-cicd')
        AppClientId          = [string](Get-AzlValue $Infrastructure 'azure.automation_identity.client_id')
        Subscriptions        = $subscriptions
        RoleSubscriptionIds  = $roleSubscriptions
        DevopsSubscriptionId = $devopsSubscriptionId
        DevopsResourceGroup  = [string](Get-AzlValue $devops 'resource_group')
        CreateResourceGroup  = [bool](Get-AzlValue $devops 'create_resource_group' $false)
        KeyVaults            = $keyVaults
        Tags                 = (Get-AzlValue $Infrastructure 'tags' @{})
        LandingNetworks      = @(Get-AzlList (Get-AzlValue $Infrastructure 'landing_zone.networks') | Where-Object { $_ -is [System.Collections.IDictionary] })
        Repository           = [pscustomobject]@{
            Name          = [string](Get-AzlValue $devops 'repository.name' $project)
            Template      = [string](Get-AzlValue $devops 'repository.template')
            Visibility    = [string](Get-AzlValue $devops 'repository.visibility' 'private')
            DefaultBranch = [string](Get-AzlValue $devops 'repository.default_branch' 'main')
        }
        Settings             = [pscustomobject]@{
            RequiredApprovals    = [int](Get-AzlValue $devops 'settings.required_approvals' 2)
            Reviewers            = [string](Get-AzlValue $devops 'settings.reviewers')
            SquashOnly           = [bool](Get-AzlValue $devops 'settings.squash_only' $true)
            SecretScanning       = [bool](Get-AzlValue $devops 'settings.secret_scanning' $true)
            ResolveConversations = [bool](Get-AzlValue $devops 'settings.resolve_conversations' $true)
            StatusChecks         = @(Get-AzlList (Get-AzlValue $devops 'settings.required_status_checks') | Where-Object { $_ })
        }
        Environments         = $environments
        Pipelines            = $pipelines
        Authentication       = [pscustomobject]@{
            Method                  = [string](Get-AzlValue $auth 'method' 'oidc')
            Roles                   = @(Get-AzlList (Get-AzlValue $auth 'roles' @('Contributor', 'User Access Administrator')) | Where-Object { $_ })
            GrantGraphRoleManagement = [bool](Get-AzlValue $auth 'grant_graph_role_management' $false)
            RegisterEncryptionAtHost = [bool](Get-AzlValue $auth 'register_encryption_at_host' $true)
        }
        Runners              = $runners
        RunnerNetwork        = (Get-AzlValue $devops 'runner_network' @{})
        RunnerAccess         = (Get-AzlValue $devops 'runner_access' @{})
        State                = (Get-AzlValue $devops 'state' @{})
    }
}

function Get-AzlCicdSetting {
    <#
    .SYNOPSIS
        Reads infrastructure.yml, validates it (Test-AzlInfrastructure) and returns the CI/CD settings.
    .PARAMETER InfrastructureFile
        The infrastructure file. There is no default path: the caller says which file.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$InfrastructureFile, [string]$Platform = '')
    $modulePath = Join-Path $PSScriptRoot '../infrastructure/AzlInfrastructure.psm1'
    Import-Module $modulePath -Force
    # A file that asks for a client secret is refused first, before validation, before anything is read from Key Vault or created.
    $raw = Import-AzlInfrastructure -Path $InfrastructureFile -SkipValidation
    Assert-AzlCicdNoClientSecret -Infrastructure $raw
    $infra = Import-AzlInfrastructure -Path $InfrastructureFile
    return ConvertTo-AzlCicdSetting -Infrastructure $infra -Platform $Platform
}

function Assert-AzlCicdNoClientSecret {
    <#
    .SYNOPSIS
        Throws when infrastructure.yml asks for a client secret. The toolkit signs in with a federated credential (OIDC) only; it never creates, stores or reads a client secret.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Infrastructure)
    $auth = Get-AzlValue $Infrastructure 'devops.authentication' @{}
    $method = [string](Get-AzlValue $auth 'method')
    $hasSecretKey = ($auth -is [System.Collections.IDictionary]) -and $auth.Contains('client_secret')
    if ($method -eq 'client_secret' -or $hasSecretKey) {
        throw 'devops.authentication.method client_secret and the key devops.authentication.client_secret are not supported. The toolkit uses no client secret: set devops.authentication.method to oidc (a federated credential) and remove devops.authentication.client_secret.'
    }
    if ($method -and $method -ne 'oidc') {
        throw "devops.authentication.method '$method' is not supported. The only method is oidc (a federated credential, no secret)."
    }
}

function Resolve-AzlCicdInput {
    <#
    .SYNOPSIS
        The settings for a task script: read from the infrastructure file the caller names.
    .PARAMETER InfrastructureFile
        The infrastructure file (schema 5). There is no default path, no environment variable and no fallback.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$InfrastructureFile, [string]$Platform = '')
    Write-AzlCicdLog "Reading $InfrastructureFile"
    return Get-AzlCicdSetting -InfrastructureFile $InfrastructureFile -Platform $Platform
}

function Resolve-AzlCicdToken {
    <# The platform token: the environment first, then devops.api_token. Null means the CLI's own sign-in is used. #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Settings)
    $names = @{ github = @('GH_TOKEN', 'GITHUB_TOKEN'); gitlab = @('GITLAB_TOKEN', 'GITLAB_PRIVATE_TOKEN'); azure_devops = @('AZURE_DEVOPS_EXT_PAT') }[$Settings.Platform]
    foreach ($name in $names) {
        $value = [Environment]::GetEnvironmentVariable($name)
        if ($value) { return $value }
    }
    if ($Settings.ApiTokenReference) {
        $value = Get-AzlCicdSecretValue -Reference $Settings.ApiTokenReference -Infrastructure $Settings.Infrastructure
        if (-not $value) { throw "The secret $($Settings.ApiTokenReference) is empty." }
        return $value
    }
    if ($Settings.Platform -eq 'gitlab') { throw 'GitLab needs a token: set GITLAB_TOKEN, or devops.api_token to a keyvault:// reference.' }
    return $null
}

# ---------------------------------------------------------------------------------------------------------------------
# Platform calls
# ---------------------------------------------------------------------------------------------------------------------

function Invoke-AzlGitHub {
    # gh reads GH_TOKEN from the environment, which Use-AzlCicdSession sets for the duration of a task.
    [CmdletBinding()]
    param([Parameter(Mandatory)][string[]]$ArgumentList, [string]$InputText, [switch]$AllowFailure)
    $params = @{ FilePath = 'gh'; ArgumentList = $ArgumentList; AllowFailure = $AllowFailure }
    if ($PSBoundParameters.ContainsKey('InputText')) { $params.InputText = $InputText }
    return Invoke-AzlNative @params
}

function Invoke-AzlGitLab {
    [CmdletBinding()]
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Settings, [Parameter(Mandatory)][string]$Method, [Parameter(Mandatory)][string]$Path, [object]$Body, [switch]$AllowNotFound)
    $params = @{ Method = $Method; Uri = "$($Settings.Url)/api/v4/$Path"; Headers = @{ 'PRIVATE-TOKEN' = $script:Token }; AllowNotFound = $AllowNotFound }
    if ($null -ne $Body) { $params.Body = $Body }
    return Invoke-AzlRest @params
}

function Get-AzlAdoHeader {
    if ($script:Token) {
        $pair = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes(":$($script:Token)"))
        return @{ Authorization = "Basic $pair" }
    }
    # 499b84ac-... is the Azure DevOps resource; the signed-in az account is enough.
    $access = Invoke-AzlNative -FilePath az -ArgumentList @('account', 'get-access-token', '--resource', '499b84ac-1321-427f-aa17-267ca6975798', '--query', 'accessToken', '-o', 'tsv')
    return @{ Authorization = "Bearer $($access.Output)" }
}

function Invoke-AzlAdo {
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Method, [Parameter(Mandatory)][string]$Uri, [object]$Body, [switch]$AllowNotFound)
    $params = @{ Method = $Method; Uri = $Uri; Headers = (Get-AzlAdoHeader); AllowNotFound = $AllowNotFound }
    if ($null -ne $Body) { $params.Body = $Body }
    return Invoke-AzlRest @params
}

function Use-AzlCicdSession {
    <# Resolves the platform token and, for the CLIs, exports it to this process only. Call Close-AzlCicdSession in a finally. #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Settings)
    $script:Token = Resolve-AzlCicdToken -Settings $Settings
    $script:SavedEnv = @{ GH_TOKEN = $env:GH_TOKEN; AZURE_DEVOPS_EXT_PAT = $env:AZURE_DEVOPS_EXT_PAT }
    if ($script:Token) {
        if ($Settings.Platform -eq 'github') { $env:GH_TOKEN = $script:Token }
        if ($Settings.Platform -eq 'azure_devops') { $env:AZURE_DEVOPS_EXT_PAT = $script:Token }
    }
}

function Close-AzlCicdSession {
    [CmdletBinding()]
    param()
    if ($script:SavedEnv) {
        $env:GH_TOKEN = $script:SavedEnv.GH_TOKEN
        $env:AZURE_DEVOPS_EXT_PAT = $script:SavedEnv.AZURE_DEVOPS_EXT_PAT
    }
    $script:Token = $null
}

# ---------------------------------------------------------------------------------------------------------------------
# Task 01: bootstrap
# ---------------------------------------------------------------------------------------------------------------------

function Get-AzlAdoOrganizationId {
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Settings)
    $data = Invoke-AzlAdo -Method GET -Uri "$($Settings.ScmUrl)/_apis/connectionData?api-version=7.1-preview"
    return [string]$data.instanceId
}

function Get-AzlFederatedCredentialPlan {
    <# The federated credentials the platform needs: name, issuer, subject. #>
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Settings)
    $repo = $Settings.Repository.Name
    $branch = $Settings.Repository.DefaultBranch
    switch ($Settings.Platform) {
        'github' {
            $issuer = 'https://token.actions.githubusercontent.com'
            $prefix = "repo:$($Settings.Organization)/$repo"
            @([pscustomobject]@{ Name = "github-branch-$branch"; Issuer = $issuer; Subject = "${prefix}:ref:refs/heads/$branch" },
                [pscustomobject]@{ Name = 'github-pull-request'; Issuer = $issuer; Subject = "${prefix}:pull_request" }) +
            @($Settings.Environments | ForEach-Object { [pscustomobject]@{ Name = "github-env-$($_.Name)"; Issuer = $issuer; Subject = "${prefix}:environment:$($_.Name)" } })
        }
        'gitlab' {
            @([pscustomobject]@{ Name = "gitlab-branch-$branch"; Issuer = $Settings.Url; Subject = "project_path:$($Settings.Organization)/${repo}:ref_type:branch:ref:$branch" })
        }
        'azure_devops' {
            $orgId = Get-AzlAdoOrganizationId -Settings $Settings
            $orgName = ($Settings.ScmUrl -split '/')[-1]
            $connection = Get-AzlCicdPipelineName -Settings $Settings -Name ServiceConnection
            @([pscustomobject]@{ Name = 'azuredevops-service-connection'; Issuer = "https://vstoken.dev.azure.com/$orgId"; Subject = "sc://$orgName/$($Settings.Project)/$connection" })
        }
    }
}

function Get-AzlCicdPipelineName {
    <#
    .SYNOPSIS
        Azure DevOps: the name of the service connection (devops.pipelines.service_connection) or of the variable group (devops.pipelines.variable_group).
        Task 05 creates both with these names and the Azure DevOps pipelines read them from variables/pipeline-settings.yml, so there is no default name: a missing key stops.
    #>
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Settings, [Parameter(Mandatory)][ValidateSet('ServiceConnection', 'VariableGroup')][string]$Name)
    $key = if ($Name -eq 'ServiceConnection') { 'devops.pipelines.service_connection' } else { 'devops.pipelines.variable_group' }
    $value = [string]$Settings.Pipelines.$Name
    if (-not $value) { throw "$key is not set. On Azure DevOps task 05 creates the $(if ($Name -eq 'ServiceConnection') { 'service connection' } else { 'variable group' }) with this name and the pipelines read it from pipelines/azure-devops/variables/pipeline-settings.yml; there is no default name." }
    return $value
}

function Invoke-AzlCicdBootstrap {
    <#
    .SYNOPSIS
        Task 01. Creates the app registration and service principal, its federated credentials (OIDC) or a client secret
        (stored only in Key Vault), the role assignments, and the provider and feature registrations.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Settings)
    $task = '01-bootstrap'
    $results = [System.Collections.Generic.List[object]]::new()
    Use-AzlCicdSession -Settings $Settings
    try {
        $appName = $Settings.AppName

        # App registration
        $found = Invoke-AzlNative -FilePath az -ArgumentList @('ad', 'app', 'list', '--display-name', $appName, '--query', '[].appId', '-o', 'json')
        $appIds = @($found.Output | ConvertFrom-Json)
        if ($appIds.Count -gt 1) { throw "More than one app registration is named '$appName'. Remove the extra ones, or set azure.automation_identity.client_id." }
        $appId = if ($Settings.AppClientId) { $Settings.AppClientId } elseif ($appIds.Count -eq 1) { [string]$appIds[0] } else { '' }
        if ($appId) {
            $results.Add((Format-AzlResult $task 'App registration' $appName 'Exists' $appId))
        }
        elseif ($PSCmdlet.ShouldProcess($appName, 'Create the app registration')) {
            $appId = (Invoke-AzlNative -FilePath az -ArgumentList @('ad', 'app', 'create', '--display-name', $appName, '--query', 'appId', '-o', 'tsv')).Output
            $results.Add((Format-AzlResult $task 'App registration' $appName 'Created' $appId))
        }
        else {
            $results.Add((Format-AzlResult $task 'App registration' $appName 'Planned'))
        }

        # Service principal
        $spObjectId = ''
        if ($appId) {
            $sp = Invoke-AzlNative -FilePath az -ArgumentList @('ad', 'sp', 'show', '--id', $appId, '--query', 'id', '-o', 'tsv') -AllowFailure
            if ($sp.ExitCode -eq 0 -and $sp.Output) {
                $spObjectId = $sp.Output
                $results.Add((Format-AzlResult $task 'Service principal' $appName 'Exists' $spObjectId))
            }
            elseif ($PSCmdlet.ShouldProcess($appName, 'Create the service principal')) {
                $spObjectId = (Invoke-AzlNative -FilePath az -ArgumentList @('ad', 'sp', 'create', '--id', $appId, '--query', 'id', '-o', 'tsv')).Output
                $results.Add((Format-AzlResult $task 'Service principal' $appName 'Created' $spObjectId))
            }
            else {
                $results.Add((Format-AzlResult $task 'Service principal' $appName 'Planned'))
            }
        }

        # Sign-in: federated credentials only (no client secret)
        if ($Settings.Authentication.Method -eq 'oidc') {
            $existing = @()
            if ($appId) {
                $list = Invoke-AzlNative -FilePath az -ArgumentList @('ad', 'app', 'federated-credential', 'list', '--id', $appId, '--query', '[].name', '-o', 'json')
                $existing = @($list.Output | ConvertFrom-Json)
            }
            foreach ($credential in @(Get-AzlFederatedCredentialPlan -Settings $Settings)) {
                if ($credential.Name -in $existing) {
                    $results.Add((Format-AzlResult $task 'Federated credential' $credential.Name 'Exists' $credential.Subject))
                }
                elseif ($appId -and $PSCmdlet.ShouldProcess($credential.Name, "Create the federated credential for $($credential.Subject)")) {
                    $file = Join-Path ([IO.Path]::GetTempPath()) ("azl-fic-{0}.json" -f [guid]::NewGuid())
                    try {
                        [ordered]@{ name = $credential.Name; issuer = $credential.Issuer; subject = $credential.Subject; audiences = @('api://AzureADTokenExchange') } |
                            ConvertTo-Json | Set-Content -LiteralPath $file -Encoding utf8
                        Invoke-AzlNative -FilePath az -ArgumentList @('ad', 'app', 'federated-credential', 'create', '--id', $appId, '--parameters', $file) | Out-Null
                    }
                    finally { Remove-Item -LiteralPath $file -Force -ErrorAction SilentlyContinue }
                    $results.Add((Format-AzlResult $task 'Federated credential' $credential.Name 'Created' $credential.Subject))
                }
                else {
                    $results.Add((Format-AzlResult $task 'Federated credential' $credential.Name 'Planned' $credential.Subject))
                }
            }
        }

        # Roles and registrations on each subscription
        foreach ($subscriptionId in $Settings.RoleSubscriptionIds) {
            $scope = "/subscriptions/$subscriptionId"
            $assigned = @()
            if ($spObjectId) {
                $list = Invoke-AzlNative -FilePath az -ArgumentList @('role', 'assignment', 'list', '--assignee', $spObjectId, '--scope', $scope, '--query', '[].roleDefinitionName', '-o', 'json')
                $assigned = @($list.Output | ConvertFrom-Json)
            }
            foreach ($role in $Settings.Authentication.Roles) {
                if ($role -in $assigned) {
                    $results.Add((Format-AzlResult $task 'Role assignment' "$role on $scope" 'Exists'))
                }
                elseif ($spObjectId -and $PSCmdlet.ShouldProcess("$role on $scope", 'Assign the role to the service principal')) {
                    Invoke-AzlNative -FilePath az -ArgumentList @('role', 'assignment', 'create', '--assignee-object-id', $spObjectId, '--assignee-principal-type', 'ServicePrincipal', '--role', $role, '--scope', $scope, '--output', 'none') | Out-Null
                    $results.Add((Format-AzlResult $task 'Role assignment' "$role on $scope" 'Created'))
                }
                else {
                    $results.Add((Format-AzlResult $task 'Role assignment' "$role on $scope" 'Planned'))
                }
            }
            if ($Settings.Authentication.RegisterEncryptionAtHost) {
                $state = Invoke-AzlNative -FilePath az -ArgumentList @('feature', 'show', '--namespace', 'Microsoft.Compute', '--name', 'EncryptionAtHost', '--subscription', $subscriptionId, '--query', 'properties.state', '-o', 'tsv') -AllowFailure
                if ($state.Output -eq 'Registered') {
                    $results.Add((Format-AzlResult $task 'Feature' "Microsoft.Compute/EncryptionAtHost in $subscriptionId" 'Exists'))
                }
                elseif ($PSCmdlet.ShouldProcess("Microsoft.Compute and EncryptionAtHost in $subscriptionId", 'Register the provider and the feature')) {
                    Invoke-AzlNative -FilePath az -ArgumentList @('provider', 'register', '--namespace', 'Microsoft.Compute', '--subscription', $subscriptionId) | Out-Null
                    Invoke-AzlNative -FilePath az -ArgumentList @('feature', 'register', '--namespace', 'Microsoft.Compute', '--name', 'EncryptionAtHost', '--subscription', $subscriptionId, '--output', 'none') | Out-Null
                    $results.Add((Format-AzlResult $task 'Feature' "Microsoft.Compute/EncryptionAtHost in $subscriptionId" 'Created' 'Registering. It can take a few minutes.'))
                }
                else {
                    $results.Add((Format-AzlResult $task 'Feature' "Microsoft.Compute/EncryptionAtHost in $subscriptionId" 'Planned'))
                }
            }
        }

        # Optional, high privilege
        if ($Settings.Authentication.GrantGraphRoleManagement) {
            if ($appId -and $PSCmdlet.ShouldProcess($appName, 'Add RoleManagement.ReadWrite.Directory and grant admin consent')) {
                Invoke-AzlNative -FilePath az -ArgumentList @('ad', 'app', 'permission', 'add', '--id', $appId, '--api', '00000003-0000-0000-c000-000000000000', '--api-permissions', '9e3f62cf-ca93-4989-b6ce-bf83c28f9fe8=Role') | Out-Null
                Invoke-AzlNative -FilePath az -ArgumentList @('ad', 'app', 'permission', 'admin-consent', '--id', $appId) | Out-Null
                $results.Add((Format-AzlResult $task 'Graph permission' 'RoleManagement.ReadWrite.Directory' 'Done'))
            }
            else {
                $results.Add((Format-AzlResult $task 'Graph permission' 'RoleManagement.ReadWrite.Directory' 'Planned'))
            }
        }
        if ($appId) { Write-AzlCicdLog "Set azure.automation_identity.client_id to $appId in infrastructure.yml (task 05 reads it). It is an identifier, not a secret." }
    }
    finally { Close-AzlCicdSession }
    return $results.ToArray()
}

# ---------------------------------------------------------------------------------------------------------------------
# Task 02: the project
# ---------------------------------------------------------------------------------------------------------------------

function New-AzlCicdProject {
    <# Task 02. Creates the repository or project from the template, private. #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Settings)
    $task = '02-create-project'
    $results = [System.Collections.Generic.List[object]]::new()
    $repo = $Settings.Repository
    Use-AzlCicdSession -Settings $Settings
    try {
        switch ($Settings.Platform) {
            'github' {
                $slug = "$($Settings.Organization)/$($repo.Name)"
                $view = Invoke-AzlGitHub -ArgumentList @('repo', 'view', $slug, '--json', 'name') -AllowFailure
                if ($view.ExitCode -eq 0) {
                    $results.Add((Format-AzlResult $task 'Repository' $slug 'Exists'))
                }
                elseif ($PSCmdlet.ShouldProcess($slug, "Create the $($repo.Visibility) repository$(if ($repo.Template) { " from template $($repo.Template)" })")) {
                    $arguments = @('repo', 'create', $slug, "--$($repo.Visibility)")
                    if ($repo.Template) { $arguments += @('--template', $repo.Template) } else { $arguments += @('--add-readme') }
                    Invoke-AzlGitHub -ArgumentList $arguments | Out-Null
                    $results.Add((Format-AzlResult $task 'Repository' $slug 'Created'))
                }
                else { $results.Add((Format-AzlResult $task 'Repository' $slug 'Planned')) }
            }
            'gitlab' {
                $path = "$($Settings.Organization)/$($repo.Name)"
                $encoded = [uri]::EscapeDataString($path)
                $project = Invoke-AzlGitLab -Settings $Settings -Method GET -Path "projects/$encoded" -AllowNotFound
                if ($project) {
                    $results.Add((Format-AzlResult $task 'Project' $path 'Exists' "id $($project.id)"))
                }
                elseif ($PSCmdlet.ShouldProcess($path, "Create the $($repo.Visibility) project$(if ($repo.Template) { " from template $($repo.Template)" })")) {
                    $namespaces = @(Invoke-AzlGitLab -Settings $Settings -Method GET -Path "namespaces?search=$([uri]::EscapeDataString($Settings.Organization))")
                    $namespace = $namespaces | Where-Object { $_.full_path -eq $Settings.Organization } | Select-Object -First 1
                    if (-not $namespace) { throw "The GitLab group or namespace '$($Settings.Organization)' was not found (devops.organization)." }
                    $body = [ordered]@{ name = $repo.Name; path = $repo.Name; namespace_id = $namespace.id; visibility = $repo.Visibility; default_branch = $repo.DefaultBranch }
                    if ($repo.Template) {
                        $template = if ($repo.Template -match '^\d+$') { [int]$repo.Template } else { (Invoke-AzlGitLab -Settings $Settings -Method GET -Path "projects/$([uri]::EscapeDataString($repo.Template))").id }
                        $body.template_project_id = $template
                        $body.use_custom_template = $true
                    }
                    else { $body.initialize_with_readme = $true }
                    $created = Invoke-AzlGitLab -Settings $Settings -Method POST -Path 'projects' -Body $body
                    $results.Add((Format-AzlResult $task 'Project' $path 'Created' "id $($created.id)"))
                }
                else { $results.Add((Format-AzlResult $task 'Project' $path 'Planned')) }
            }
            'azure_devops' {
                $org = $Settings.ScmUrl
                $project = Invoke-AzlAdo -Method GET -Uri "$org/_apis/projects/$([uri]::EscapeDataString($Settings.Project))?api-version=7.1" -AllowNotFound
                if ($project) {
                    $results.Add((Format-AzlResult $task 'Project' $Settings.Project 'Exists'))
                }
                elseif ($PSCmdlet.ShouldProcess($Settings.Project, 'Create the private Azure DevOps project')) {
                    $process = (Invoke-AzlAdo -Method GET -Uri "$org/_apis/process/processes?api-version=7.1").value | Where-Object { $_.name -eq 'Agile' } | Select-Object -First 1
                    $body = @{ name = $Settings.Project; visibility = 'private'; capabilities = @{ versioncontrol = @{ sourceControlType = 'Git' }; processTemplate = @{ templateTypeId = $process.id } } }
                    Invoke-AzlAdo -Method POST -Uri "$org/_apis/projects?api-version=7.1" -Body $body | Out-Null
                    $results.Add((Format-AzlResult $task 'Project' $Settings.Project 'Created' 'Project creation completes in the background.'))
                }
                else { $results.Add((Format-AzlResult $task 'Project' $Settings.Project 'Planned')) }

                if ($repo.Template) {
                    $repos = Invoke-AzlAdo -Method GET -Uri "$org/$([uri]::EscapeDataString($Settings.Project))/_apis/git/repositories?api-version=7.1" -AllowNotFound
                    $target = if ($repos) { @($repos.value) | Where-Object { $_.name -eq $repo.Name } | Select-Object -First 1 } else { $null }
                    $hasContent = $target -and $target.PSObject.Properties['size'] -and [int64]$target.size -gt 0
                    if ($hasContent) {
                        $results.Add((Format-AzlResult $task 'Template import' $repo.Name 'Exists' 'The repository already has content.'))
                    }
                    elseif ($target -and $PSCmdlet.ShouldProcess($repo.Name, "Import $($repo.Template)")) {
                        $body = @{ parameters = @{ gitSource = @{ url = $repo.Template } } }
                        Invoke-AzlAdo -Method POST -Uri "$org/$([uri]::EscapeDataString($Settings.Project))/_apis/git/repositories/$($target.id)/importRequests?api-version=7.1" -Body $body | Out-Null
                        $results.Add((Format-AzlResult $task 'Template import' $repo.Name 'Created' 'Import runs in the background.'))
                    }
                    else { $results.Add((Format-AzlResult $task 'Template import' $repo.Name 'Planned')) }
                }
            }
        }
    }
    finally { Close-AzlCicdSession }
    return $results.ToArray()
}

# ---------------------------------------------------------------------------------------------------------------------
# Task 03: project settings
# ---------------------------------------------------------------------------------------------------------------------

function Set-AzlCicdProjectSetting {
    <# Task 03. Branch protection, approvals, merge rules and security settings. Safe to run again: it applies the same state. #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Settings)
    $task = '03-configure-project'
    $results = [System.Collections.Generic.List[object]]::new()
    $s = $Settings.Settings
    $branch = $Settings.Repository.DefaultBranch
    Use-AzlCicdSession -Settings $Settings
    try {
        switch ($Settings.Platform) {
            'github' {
                $slug = "$($Settings.Organization)/$($Settings.Repository.Name)"
                $protection = [ordered]@{
                    required_status_checks          = $(if ($s.StatusChecks.Count -gt 0) { [ordered]@{ strict = $true; contexts = @($s.StatusChecks) } } else { $null })
                    enforce_admins                  = $true
                    required_pull_request_reviews   = [ordered]@{ dismiss_stale_reviews = $true; require_code_owner_reviews = $false; required_approving_review_count = $s.RequiredApprovals }
                    restrictions                    = $null
                    required_conversation_resolution = $s.ResolveConversations
                    allow_force_pushes              = $false
                    allow_deletions                 = $false
                }
                if ($PSCmdlet.ShouldProcess("$slug/$branch", 'Set branch protection')) {
                    Invoke-AzlGitHub -ArgumentList @('api', '-X', 'PUT', "repos/$slug/branches/$branch/protection", '--input', '-') -InputText ($protection | ConvertTo-Json -Depth 8) | Out-Null
                    $results.Add((Format-AzlResult $task 'Branch protection' "$slug/$branch" 'Updated' "approvals $($s.RequiredApprovals)"))
                }
                else { $results.Add((Format-AzlResult $task 'Branch protection' "$slug/$branch" 'Planned' "approvals $($s.RequiredApprovals)")) }

                $repoSettings = [ordered]@{
                    allow_squash_merge     = $true
                    allow_merge_commit     = -not $s.SquashOnly
                    allow_rebase_merge     = -not $s.SquashOnly
                    delete_branch_on_merge = $true
                }
                if ($s.SecretScanning) {
                    $repoSettings.security_and_analysis = [ordered]@{ secret_scanning = @{ status = 'enabled' }; secret_scanning_push_protection = @{ status = 'enabled' } }
                }
                if ($PSCmdlet.ShouldProcess($slug, 'Set merge options and secret scanning')) {
                    Invoke-AzlGitHub -ArgumentList @('api', '-X', 'PATCH', "repos/$slug", '--input', '-') -InputText ($repoSettings | ConvertTo-Json -Depth 8) | Out-Null
                    $results.Add((Format-AzlResult $task 'Repository settings' $slug 'Updated' "squash only: $($s.SquashOnly); secret scanning: $($s.SecretScanning)"))
                }
                else { $results.Add((Format-AzlResult $task 'Repository settings' $slug 'Planned')) }
                if ($s.Reviewers) {
                    $results.Add((Format-AzlResult $task 'Reviewers' $s.Reviewers 'Skipped' 'Add a CODEOWNERS file naming the team (* @team); GitHub assigns reviewers from it.'))
                }
            }
            'gitlab' {
                $encoded = [uri]::EscapeDataString("$($Settings.Organization)/$($Settings.Repository.Name)")
                $project = Invoke-AzlGitLab -Settings $Settings -Method GET -Path "projects/$encoded"
                $id = $project.id
                $update = [ordered]@{
                    merge_method                                     = 'rebase_merge'
                    squash_option                                    = $(if ($s.SquashOnly) { 'always' } else { 'default_off' })
                    only_allow_merge_if_pipeline_succeeds            = $true
                    only_allow_merge_if_all_discussions_are_resolved = $s.ResolveConversations
                    remove_source_branch_after_merge                 = $true
                }
                if ($PSCmdlet.ShouldProcess("project $id", 'Set merge options')) {
                    Invoke-AzlGitLab -Settings $Settings -Method PUT -Path "projects/$id" -Body $update | Out-Null
                    $results.Add((Format-AzlResult $task 'Merge options' "project $id" 'Updated'))
                }
                else { $results.Add((Format-AzlResult $task 'Merge options' "project $id" 'Planned')) }

                $protectedBody = [ordered]@{ name = $branch; push_access_level = 0; merge_access_level = 30; allow_force_push = $false }
                $current = Invoke-AzlGitLab -Settings $Settings -Method GET -Path "projects/$id/protected_branches/$([uri]::EscapeDataString($branch))" -AllowNotFound
                if ($PSCmdlet.ShouldProcess("$branch of project $id", 'Protect the branch: no direct push, merge by developers and maintainers')) {
                    if ($current) { Invoke-AzlGitLab -Settings $Settings -Method DELETE -Path "projects/$id/protected_branches/$([uri]::EscapeDataString($branch))" | Out-Null }
                    Invoke-AzlGitLab -Settings $Settings -Method POST -Path "projects/$id/protected_branches" -Body $protectedBody | Out-Null
                    $results.Add((Format-AzlResult $task 'Protected branch' $branch $(if ($current) { 'Updated' } else { 'Created' })))
                }
                else { $results.Add((Format-AzlResult $task 'Protected branch' $branch 'Planned')) }

                $rules = @(Invoke-AzlGitLab -Settings $Settings -Method GET -Path "projects/$id/approval_rules")
                $rule = $rules | Where-Object { $_.name -eq 'CI/CD' } | Select-Object -First 1
                $ruleBody = [ordered]@{ name = 'CI/CD'; approvals_required = $s.RequiredApprovals }
                if ($s.Reviewers) {
                    $group = Invoke-AzlGitLab -Settings $Settings -Method GET -Path "groups/$([uri]::EscapeDataString($s.Reviewers))" -AllowNotFound
                    if ($group) { $ruleBody.group_ids = @($group.id) } else { Write-AzlCicdLog "The GitLab group '$($s.Reviewers)' was not found; the approval rule has no approver group." -Level WARN }
                }
                if ($PSCmdlet.ShouldProcess("project $id", "Set the approval rule CI/CD to $($s.RequiredApprovals)")) {
                    if ($rule) { Invoke-AzlGitLab -Settings $Settings -Method PUT -Path "projects/$id/approval_rules/$($rule.id)" -Body $ruleBody | Out-Null }
                    else { Invoke-AzlGitLab -Settings $Settings -Method POST -Path "projects/$id/approval_rules" -Body $ruleBody | Out-Null }
                    $results.Add((Format-AzlResult $task 'Approval rule' 'CI/CD' $(if ($rule) { 'Updated' } else { 'Created' }) "approvals $($s.RequiredApprovals)"))
                }
                else { $results.Add((Format-AzlResult $task 'Approval rule' 'CI/CD' 'Planned')) }

                if ($s.SecretScanning) {
                    $pushRule = [ordered]@{ prevent_secrets = $true; deny_delete_tag = $true; member_check = $true; commit_committer_check = $true; reject_unsigned_commits = $true; max_file_size = 1 }
                    if ($PSCmdlet.ShouldProcess("project $id", 'Set push rules')) {
                        $existingRule = Invoke-AzlGitLab -Settings $Settings -Method GET -Path "projects/$id/push_rule" -AllowNotFound
                        try {
                            Invoke-AzlGitLab -Settings $Settings -Method $(if ($existingRule) { 'PUT' } else { 'POST' }) -Path "projects/$id/push_rule" -Body $pushRule | Out-Null
                            $results.Add((Format-AzlResult $task 'Push rules' "project $id" $(if ($existingRule) { 'Updated' } else { 'Created' })))
                        }
                        catch {
                            Write-AzlCicdLog 'GitLab refused the push rules (they need GitLab Premium). Continuing.' -Level WARN
                            $results.Add((Format-AzlResult $task 'Push rules' "project $id" 'Skipped' 'Needs GitLab Premium.'))
                        }
                    }
                    else { $results.Add((Format-AzlResult $task 'Push rules' "project $id" 'Planned')) }
                }
            }
            'azure_devops' {
                $org = $Settings.ScmUrl
                $projectPath = [uri]::EscapeDataString($Settings.Project)
                $repoInfo = Invoke-AzlAdo -Method GET -Uri "$org/$projectPath/_apis/git/repositories/$([uri]::EscapeDataString($Settings.Repository.Name))?api-version=7.1"
                $scope = @(@{ repositoryId = $repoInfo.id; refName = "refs/heads/$branch"; matchKind = 'Exact' })
                $existing = @((Invoke-AzlAdo -Method GET -Uri "$org/$projectPath/_apis/policy/configurations?repositoryId=$($repoInfo.id)&refName=refs/heads/$branch&api-version=7.1").value)
                $policies = @(
                    @{ Name = 'Minimum reviewers'; Type = 'fa4e907d-c16b-4a4c-9dfa-4906e5d171dd'; Settings = @{ minimumApproverCount = $s.RequiredApprovals; creatorVoteCounts = $false; allowDownvotes = $false; resetOnSourcePush = $true; requireVoteOnLastIteration = $false; blockLastPusherVote = $true } }
                    @{ Name = 'Comment resolution'; Type = 'c6a1889d-b943-4856-b76f-9e46bb6b0df2'; Settings = @{}; Enabled = $s.ResolveConversations }
                    @{ Name = 'Merge strategy'; Type = 'fa4e907d-c16b-4a4c-9dfa-4916e5d171ab'; Settings = @{ allowSquash = $true; allowNoFastForward = (-not $s.SquashOnly); allowRebase = (-not $s.SquashOnly); allowRebaseMerge = (-not $s.SquashOnly) } }
                    @{ Name = 'Linked work items'; Type = '40e92b44-2fe1-4dd6-b3d8-74a9c21d0c6e'; Settings = @{} }
                )
                foreach ($policy in $policies) {
                    $enabled = if ($policy.ContainsKey('Enabled')) { [bool]$policy.Enabled } else { $true }
                    $body = [ordered]@{ isEnabled = $enabled; isBlocking = $true; type = @{ id = $policy.Type }; settings = ($policy.Settings + @{ scope = $scope }) }
                    $current = $existing | Where-Object { $_.type.id -eq $policy.Type } | Select-Object -First 1
                    if ($PSCmdlet.ShouldProcess("$($Settings.Repository.Name)/$branch", "Set the $($policy.Name) policy")) {
                        if ($current) { Invoke-AzlAdo -Method PUT -Uri "$org/$projectPath/_apis/policy/configurations/$($current.id)?api-version=7.1" -Body $body | Out-Null }
                        else { Invoke-AzlAdo -Method POST -Uri "$org/$projectPath/_apis/policy/configurations?api-version=7.1" -Body $body | Out-Null }
                        $results.Add((Format-AzlResult $task $policy.Name "$($Settings.Repository.Name)/$branch" $(if ($current) { 'Updated' } else { 'Created' })))
                    }
                    else { $results.Add((Format-AzlResult $task $policy.Name "$($Settings.Repository.Name)/$branch" 'Planned')) }
                }
                if ($s.Reviewers) {
                    $reviewerId = Resolve-AzlAdoIdentity -Settings $Settings -Name $s.Reviewers
                    $type = 'fd2167ab-b0be-447a-8ec8-39368250530e'
                    $body = [ordered]@{ isEnabled = $true; isBlocking = $true; type = @{ id = $type }; settings = @{ requiredReviewerIds = @($reviewerId); filenamePatterns = @('*'); addedFilesOnly = $false; message = 'Required reviewers for the deployment repository'; scope = $scope } }
                    $current = $existing | Where-Object { $_.type.id -eq $type } | Select-Object -First 1
                    if ($PSCmdlet.ShouldProcess($s.Reviewers, 'Set the automatic reviewers policy')) {
                        if ($current) { Invoke-AzlAdo -Method PUT -Uri "$org/$projectPath/_apis/policy/configurations/$($current.id)?api-version=7.1" -Body $body | Out-Null }
                        else { Invoke-AzlAdo -Method POST -Uri "$org/$projectPath/_apis/policy/configurations?api-version=7.1" -Body $body | Out-Null }
                        $results.Add((Format-AzlResult $task 'Automatic reviewers' $s.Reviewers $(if ($current) { 'Updated' } else { 'Created' })))
                    }
                    else { $results.Add((Format-AzlResult $task 'Automatic reviewers' $s.Reviewers 'Planned')) }
                }
                if ($s.SecretScanning) {
                    $results.Add((Format-AzlResult $task 'Secret scanning' $Settings.Project 'Skipped' 'Turn on GitHub Advanced Security for Azure DevOps in the project settings; there is no policy to set here.'))
                }
            }
        }
    }
    finally { Close-AzlCicdSession }
    return $results.ToArray()
}

# ---------------------------------------------------------------------------------------------------------------------
# Task 04: environments
# ---------------------------------------------------------------------------------------------------------------------

function Resolve-AzlAdoIdentity {
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Settings, [Parameter(Mandatory)][string]$Name)
    $orgName = ($Settings.ScmUrl -split '/')[-1]
    $uri = "https://vssps.dev.azure.com/$orgName/_apis/identities?searchFilter=General&filterValue=$([uri]::EscapeDataString($Name))&queryMembership=None&api-version=7.1-preview.1"
    $found = @((Invoke-AzlAdo -Method GET -Uri $uri).value)
    if ($found.Count -eq 0) { throw "No Azure DevOps user or group matches '$Name'." }
    return [string]$found[0].id
}

function New-AzlCicdEnvironment {
    <# Task 04. Creates each environment, with its approval gate and the branch it deploys from. #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Settings)
    $task = '04-create-environments'
    $results = [System.Collections.Generic.List[object]]::new()
    if ($Settings.Environments.Count -eq 0) { Write-AzlCicdLog 'devops.environments is empty, so no environment is created.' -Level WARN; return @() }
    Use-AzlCicdSession -Settings $Settings
    try {
        foreach ($environment in $Settings.Environments) {
            $name = $environment.Name
            switch ($Settings.Platform) {
                'github' {
                    $slug = "$($Settings.Organization)/$($Settings.Repository.Name)"
                    $body = [ordered]@{ wait_timer = $environment.WaitMinutes; deployment_branch_policy = [ordered]@{ protected_branches = $false; custom_branch_policies = $true } }
                    if ($environment.ApprovalRequired -and $environment.Approvers.Count -gt 0) {
                        $reviewers = foreach ($approver in $environment.Approvers) {
                            if ($approver -match '^([^/]+)/([^/]+)$') {
                                $team = (Invoke-AzlGitHub -ArgumentList @('api', "orgs/$($Matches[1])/teams/$($Matches[2])")).Output | ConvertFrom-Json
                                [ordered]@{ type = 'Team'; id = $team.id }
                            }
                            else {
                                $user = (Invoke-AzlGitHub -ArgumentList @('api', "users/$approver")).Output | ConvertFrom-Json
                                [ordered]@{ type = 'User'; id = $user.id }
                            }
                        }
                        $body.reviewers = @($reviewers)
                    }
                    $present = Invoke-AzlGitHub -ArgumentList @('api', "repos/$slug/environments/$name", '--silent') -AllowFailure
                    if ($PSCmdlet.ShouldProcess("$slug environment $name", 'Create or update the environment')) {
                        Invoke-AzlGitHub -ArgumentList @('api', '-X', 'PUT', "repos/$slug/environments/$name", '--input', '-') -InputText ($body | ConvertTo-Json -Depth 8) | Out-Null
                        $policies = (Invoke-AzlGitHub -ArgumentList @('api', "repos/$slug/environments/$name/deployment-branch-policies")).Output | ConvertFrom-Json
                        if (-not (@($policies.branch_policies) | Where-Object { $_.name -eq $environment.Branch })) {
                            Invoke-AzlGitHub -ArgumentList @('api', '-X', 'POST', "repos/$slug/environments/$name/deployment-branch-policies", '--input', '-') -InputText (@{ name = $environment.Branch; type = 'branch' } | ConvertTo-Json) | Out-Null
                        }
                        $results.Add((Format-AzlResult $task 'Environment' $name $(if ($present.ExitCode -eq 0) { 'Updated' } else { 'Created' }) "approval: $($environment.ApprovalRequired); branch: $($environment.Branch)"))
                    }
                    else { $results.Add((Format-AzlResult $task 'Environment' $name 'Planned')) }
                }
                'gitlab' {
                    $encoded = [uri]::EscapeDataString("$($Settings.Organization)/$($Settings.Repository.Name)")
                    $id = (Invoke-AzlGitLab -Settings $Settings -Method GET -Path "projects/$encoded").id
                    $found = @(Invoke-AzlGitLab -Settings $Settings -Method GET -Path "projects/$id/environments?name=$([uri]::EscapeDataString($name))") | Where-Object { $_.name -eq $name }
                    if ($found) { $results.Add((Format-AzlResult $task 'Environment' $name 'Exists')) }
                    elseif ($PSCmdlet.ShouldProcess("project $id environment $name", 'Create the environment')) {
                        Invoke-AzlGitLab -Settings $Settings -Method POST -Path "projects/$id/environments" -Body @{ name = $name } | Out-Null
                        $results.Add((Format-AzlResult $task 'Environment' $name 'Created'))
                    }
                    else { $results.Add((Format-AzlResult $task 'Environment' $name 'Planned')) }

                    if ($environment.ApprovalRequired) {
                        $protected = Invoke-AzlGitLab -Settings $Settings -Method GET -Path "projects/$id/protected_environments/$([uri]::EscapeDataString($name))" -AllowNotFound
                        if ($protected) { $results.Add((Format-AzlResult $task 'Protected environment' $name 'Exists')) }
                        elseif ($PSCmdlet.ShouldProcess("environment $name", 'Protect the environment with an approval')) {
                            $rules = foreach ($approver in $environment.Approvers) {
                                $user = @(Invoke-AzlGitLab -Settings $Settings -Method GET -Path "users?username=$([uri]::EscapeDataString($approver))") | Select-Object -First 1
                                if ($user) { [ordered]@{ user_id = $user.id; required_approvals = 1 } }
                                else {
                                    $group = Invoke-AzlGitLab -Settings $Settings -Method GET -Path "groups/$([uri]::EscapeDataString($approver))" -AllowNotFound
                                    if ($group) { [ordered]@{ group_id = $group.id; required_approvals = 1 } } else { Write-AzlCicdLog "No GitLab user or group '$approver'." -Level WARN }
                                }
                            }
                            $body = [ordered]@{ name = $name; deploy_access_levels = @(@{ access_level = 40 }) }
                            if (@($rules).Count -gt 0) { $body.approval_rules = @($rules) } else { $body.required_approval_count = 1 }
                            try {
                                Invoke-AzlGitLab -Settings $Settings -Method POST -Path "projects/$id/protected_environments" -Body $body | Out-Null
                                $results.Add((Format-AzlResult $task 'Protected environment' $name 'Created'))
                            }
                            catch {
                                Write-AzlCicdLog "GitLab refused the approval on '$name' (approvals on protected environments need GitLab Premium)." -Level WARN
                                $results.Add((Format-AzlResult $task 'Protected environment' $name 'Skipped' 'Needs GitLab Premium.'))
                            }
                        }
                        else { $results.Add((Format-AzlResult $task 'Protected environment' $name 'Planned')) }
                    }
                }
                'azure_devops' {
                    $base = "$($Settings.ScmUrl)/$([uri]::EscapeDataString($Settings.Project))/_apis"
                    $found = @((Invoke-AzlAdo -Method GET -Uri "$base/distributedtask/environments?name=$([uri]::EscapeDataString($name))&api-version=7.1").value) | Where-Object { $_.name -eq $name } | Select-Object -First 1
                    $environmentId = if ($found) { $found.id } else { $null }
                    if ($found) { $results.Add((Format-AzlResult $task 'Environment' $name 'Exists')) }
                    elseif ($PSCmdlet.ShouldProcess("environment $name", 'Create the environment')) {
                        $environmentId = (Invoke-AzlAdo -Method POST -Uri "$base/distributedtask/environments?api-version=7.1" -Body @{ name = $name }).id
                        $results.Add((Format-AzlResult $task 'Environment' $name 'Created'))
                    }
                    else { $results.Add((Format-AzlResult $task 'Environment' $name 'Planned')) }

                    if ($environmentId) {
                        $checks = @((Invoke-AzlAdo -Method GET -Uri "$base/pipelines/checks/configurations?resourceType=environment&resourceId=$environmentId&`$expand=settings&api-version=7.1-preview.1").value)
                        $resource = @{ type = 'environment'; id = [string]$environmentId; name = $name }
                        if ($environment.ApprovalRequired) {
                            if ($checks | Where-Object { $_.type.name -eq 'Approval' }) { $results.Add((Format-AzlResult $task 'Approval check' $name 'Exists')) }
                            elseif ($PSCmdlet.ShouldProcess("environment $name", 'Add the approval check')) {
                                $approverIds = foreach ($approver in $environment.Approvers) { @{ id = (Resolve-AzlAdoIdentity -Settings $Settings -Name $approver) } }
                                $body = [ordered]@{ type = @{ id = '8C6F20A7-A545-4486-9777-F762FAFE0D4D'; name = 'Approval' }; settings = @{ approvers = @($approverIds); executionOrder = 1; minRequiredApprovers = 1; requesterCannotBeApprover = $false }; resource = $resource; timeout = 4320 }
                                Invoke-AzlAdo -Method POST -Uri "$base/pipelines/checks/configurations?api-version=7.1-preview.1" -Body $body | Out-Null
                                $results.Add((Format-AzlResult $task 'Approval check' $name 'Created' '72 hour timeout'))
                            }
                            else { $results.Add((Format-AzlResult $task 'Approval check' $name 'Planned')) }
                        }
                        if ($checks | Where-Object { $_.type.name -eq 'Task Check' -and $_.settings.displayName -eq 'Branch control' }) {
                            $results.Add((Format-AzlResult $task 'Branch control' $name 'Exists'))
                        }
                        elseif ($PSCmdlet.ShouldProcess("environment $name", "Allow deployments from refs/heads/$($environment.Branch) only")) {
                            $body = [ordered]@{
                                type     = @{ id = 'fe1de3ee-a436-41b4-bb20-f6eb4cb879a7'; name = 'Task Check' }
                                settings = @{ definitionRef = @{ id = '86b05a0c-73e6-4f7d-b3cf-e38f3b39a75b'; name = 'evaluatebranchProtection'; version = '0.0.1' }; displayName = 'Branch control'; inputs = @{ allowedBranches = "refs/heads/$($environment.Branch)"; ensureProtectionOfBranch = 'false'; allowUnknownStatusBranch = 'false' } }
                                resource = $resource
                                timeout  = 1440
                            }
                            Invoke-AzlAdo -Method POST -Uri "$base/pipelines/checks/configurations?api-version=7.1-preview.1" -Body $body | Out-Null
                            $results.Add((Format-AzlResult $task 'Branch control' $name 'Created' "refs/heads/$($environment.Branch)"))
                        }
                        else { $results.Add((Format-AzlResult $task 'Branch control' $name 'Planned')) }
                    }
                }
            }
        }
    }
    finally { Close-AzlCicdSession }
    return $results.ToArray()
}

# ---------------------------------------------------------------------------------------------------------------------
# Task 05: variables
# ---------------------------------------------------------------------------------------------------------------------

function Get-AzlCicdVariablePlan {
    <#
    The sign-in and state variables for one environment: name, value, secret. The tenant, subscription and client IDs are identifiers, not secrets: they are plain variables, so the pipelines read them as
    vars.ARM_* (GitHub), $ARM_* (GitLab) or $(ARM_*) (Azure DevOps), the names Terraform and the toolkit's pipelines use.
    #>
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Settings, [string]$ClientId)
    $plan = [System.Collections.Generic.List[object]]::new()
    $plan.Add([pscustomobject]@{ Name = 'ARM_TENANT_ID'; Value = $Settings.TenantId; Secret = $false; Sensitive = $false })
    $plan.Add([pscustomobject]@{ Name = 'ARM_SUBSCRIPTION_ID'; Value = $Settings.AzureSubscriptionId; Secret = $false; Sensitive = $false })
    $plan.Add([pscustomobject]@{ Name = 'ARM_CLIENT_ID'; Value = $ClientId; Secret = $false; Sensitive = $false })
    if ($Settings.Authentication.Method -eq 'oidc') {
        $plan.Add([pscustomobject]@{ Name = 'ARM_USE_OIDC'; Value = 'true'; Secret = $false; Sensitive = $false })
    }
    $state = $Settings.State
    foreach ($pair in @(@('TF_BACKEND_RG', 'resource_group'), @('TF_BACKEND_SA', 'storage_account'))) {
        $value = [string](Get-AzlValue $state $pair[1])
        if ($value) { $plan.Add([pscustomobject]@{ Name = $pair[0]; Value = $value; Secret = $false; Sensitive = $false }) }
    }
    # With a state storage account the pipelines also need the container and the state file of the azure-local environment (the four
    # TF_BACKEND_* variables the Azure DevOps, GitHub and GitLab pipelines pass to terraform init): devops.state.container and
    # devops.state.azure_local_key (schema 5.6.28).
    if ([string](Get-AzlValue $state 'storage_account')) {
        $plan.Add([pscustomobject]@{ Name = 'TF_BACKEND_CONTAINER'; Value = [string](Get-AzlValue $state 'container' $script:AzlStateContainerDefault); Secret = $false; Sensitive = $false })
        $plan.Add([pscustomobject]@{ Name = 'TF_BACKEND_KEY'; Value = [string](Get-AzlValue $state 'azure_local_key' $script:AzlAzureLocalStateKey); Secret = $false; Sensitive = $false })
    }
    return $plan.ToArray()
}

# The variables the toolkit's pipelines read (pipelines/github-actions, pipelines/gitlab, pipelines/azure-devops) and the infrastructure key
# each one is set from. Name is the repository variable (GitHub), the project CI/CD variable (GitLab) or the variable of the variable group
# (Azure DevOps); Role names it in the output of task 05. AzureDevOps says how Azure DevOps takes it (D126: no run parameter carries a deployment
# value): Settings (a variable of pipelines/azure-devops/variables/pipeline-settings.yml, because the pool, the service connection, the variable group and the
# file paths are read when the pipeline is compiled, before any library variable exists), Template (an approval environment: a variable of
# pipelines/azure-devops/variables/approval-environments.yml, bound when the pipeline is compiled so that whoever queues a run cannot choose it; both files
# are written by Export-AzlCicdPipelineSetting / Set-CicdVariables.ps1 and committed in a pull request)
# or Group (task 05 writes it to the variable group, and a task input or a script reads it as $(name)). These names are the contract with the
# pipeline files; tests/pipelines/PipelineSettings.Tests.ps1 and
# tests/variables/PipelineValues.Tests.ps1 check both sides.
$script:AzlPipelineVariable = @(
    [pscustomobject]@{ Name = 'AZL_RUNNER_LABEL'; Role = 'runner label'; Key = 'devops.pipelines.runner_label'; Platforms = @('github', 'gitlab'); AzureDevOps = '' }
    # Schema 5.6.28: GitHub selects a self-hosted runner by its OS label too (runs-on: [self-hosted, <os>, <label>]).
    [pscustomobject]@{ Name = 'AZL_RUNNER_OS'; Role = 'runner OS label'; Key = 'devops.runners[].os_type'; Platforms = @('github'); AzureDevOps = '' }
    # The runner of the OS configuration when it runs through Ansible (input with_ansible of os-configuration.yml and deploy-cluster.yml). Set only when
    # devops.pipelines.ansible_runner_label is in the file; without it the general runner does it.
    [pscustomobject]@{ Name = 'AZL_ANSIBLE_RUNNER_LABEL'; Role = 'Ansible runner label'; Key = 'devops.pipelines.ansible_runner_label'; Platforms = @('github'); AzureDevOps = '' }
    [pscustomobject]@{ Name = 'AZL_ANSIBLE_RUNNER_OS'; Role = 'Ansible runner OS label'; Key = 'devops.runners[].os_type'; Platforms = @('github'); AzureDevOps = '' }
    # Zero touch provisioning (pipelines/github-actions/ztp.yml): its own Windows runner, its approval environment and the azurelocal-ztp
    # code it checks out. Set only when devops.pipelines.environments.ztp or ztp_runner_label is in the file.
    [pscustomobject]@{ Name = 'AZL_ENVIRONMENT_ZTP'; Role = 'ZTP reinstall approval environment'; Key = 'devops.pipelines.environments.ztp'; Platforms = @('github'); AzureDevOps = '' }
    [pscustomobject]@{ Name = 'AZL_ZTP_RUNNER_LABEL'; Role = 'ZTP runner label'; Key = 'devops.pipelines.ztp_runner_label'; Platforms = @('github'); AzureDevOps = '' }
    [pscustomobject]@{ Name = 'AZL_ZTP_RUNNER_OS'; Role = 'ZTP runner OS label'; Key = 'devops.runners[].os_type'; Platforms = @('github'); AzureDevOps = '' }
    [pscustomobject]@{ Name = 'AZL_ZTP_REPOSITORY'; Role = 'azurelocal-ztp repository'; Key = 'devops.pipelines.ztp_repository'; Platforms = @('github'); AzureDevOps = '' }
    [pscustomobject]@{ Name = 'AZL_ZTP_REF'; Role = 'azurelocal-ztp branch, tag or commit'; Key = 'devops.pipelines.ztp_ref'; Platforms = @('github'); AzureDevOps = '' }
    [pscustomobject]@{ Name = 'AZL_ENVIRONMENT_OS_CONFIGURATION'; Role = 'OS configuration approval environment'; Key = 'devops.pipelines.environments.os_configuration'; Platforms = @('github', 'gitlab', 'azure_devops'); AzureDevOps = 'Template' }
    [pscustomobject]@{ Name = 'AZL_ENVIRONMENT_OS_CONFIGURATION_CLEAR_STORAGE'; Role = 'storage wipe approval environment'; Key = 'devops.pipelines.environments.os_configuration_clear_storage'; Platforms = @('github', 'gitlab', 'azure_devops'); AzureDevOps = 'Template' }
    [pscustomobject]@{ Name = 'AZL_ENVIRONMENT_ARM_DEPLOYMENT'; Role = 'ARM deployment approval environment'; Key = 'devops.pipelines.environments.arm_deployment'; Platforms = @('github', 'gitlab', 'azure_devops'); AzureDevOps = 'Template' }
    [pscustomobject]@{ Name = 'AZL_ENVIRONMENT_CICD_INFRA'; Role = 'CI/CD infrastructure approval environment'; Key = 'devops.pipelines.environments.cicd_infra'; Platforms = @('github', 'gitlab', 'azure_devops'); AzureDevOps = 'Template' }
    [pscustomobject]@{ Name = 'AZL_ENVIRONMENT_TERRAFORM_DEPLOYMENT'; Role = 'Terraform deployment approval environment'; Key = 'devops.pipelines.environments.terraform_deployment'; Platforms = @('github', 'gitlab', 'azure_devops'); AzureDevOps = 'Template' }
    # Schema 5.6.28: the one environment of every day 2 job that changes the cluster (update, node maintenance, changing operations, storage performance test).
    [pscustomobject]@{ Name = 'AZL_ENVIRONMENT_OPERATIONS'; Role = 'day 2 operations approval environment'; Key = 'devops.pipelines.environments.operations'; Platforms = @('github', 'gitlab', 'azure_devops'); AzureDevOps = 'Template' }
    # Azure DevOps only (schema 5.6.27): the agent pool, and the names of the service connection and the variable group that task 05 creates. GitHub
    # and GitLab select the runner by its label and sign in with the repository's or project's own variables. D126: on Azure DevOps these are variables
    # of pipelines/azure-devops/variables/pipeline-settings.yml (Settings), which Export-AzlCicdPipelineSetting writes from the file: the pool, a service
    # connection and a variable group are read when the pipeline is compiled, before any library variable exists.
    [pscustomobject]@{ Name = 'AZL_AGENT_POOL'; Role = 'agent pool'; Key = 'devops.runners[].pool'; Platforms = @('azure_devops'); AzureDevOps = 'Settings' }
    [pscustomobject]@{ Name = 'AZL_SERVICE_CONNECTION'; Role = 'service connection'; Key = 'devops.pipelines.service_connection'; Platforms = @('azure_devops'); AzureDevOps = 'Settings' }
    [pscustomobject]@{ Name = 'AZL_VARIABLE_GROUP'; Role = 'variable group'; Key = 'devops.pipelines.variable_group'; Platforms = @('azure_devops'); AzureDevOps = 'Settings' }
    # Schema 5.6.28: the infrastructure file and the ZTP handoff path the pipelines pass to the scripts (Azure DevOps: variables of pipeline-settings.yml).
    [pscustomobject]@{ Name = 'AZL_INFRASTRUCTURE_FILE'; Role = 'infrastructure file'; Key = 'devops.pipelines.infrastructure_file'; Platforms = @('github', 'gitlab', 'azure_devops'); AzureDevOps = 'Settings' }
    [pscustomobject]@{ Name = 'AZL_HANDOFF_PATH'; Role = 'handoff path'; Key = 'devops.pipelines.handoff_path'; Platforms = @('github', 'gitlab', 'azure_devops'); AzureDevOps = 'Settings' }
    # The sign-in method every pipeline follows (oidc).
    [pscustomobject]@{ Name = 'AZL_AUTH_METHOD'; Role = 'sign-in method'; Key = 'devops.authentication.method'; Platforms = @('github', 'gitlab', 'azure_devops'); AzureDevOps = 'Group' }
    # Azure DevOps has no predefined variable with the default branch of the repository (GitHub: github.event.repository.default_branch;
    # GitLab: CI_DEFAULT_BRANCH).
    [pscustomobject]@{ Name = 'AZL_DEFAULT_BRANCH'; Role = 'default branch'; Key = 'devops.repository.default_branch'; Platforms = @('azure_devops'); AzureDevOps = 'Group' }
    # The tool versions every pipeline installs.
    [pscustomobject]@{ Name = 'AZL_TERRAFORM_VERSION'; Role = 'Terraform version'; Key = 'devops.pipelines.tool_versions.terraform'; Platforms = @('github', 'gitlab', 'azure_devops'); AzureDevOps = 'Group' }
    [pscustomobject]@{ Name = 'AZL_PYTHON_VERSION'; Role = 'Python version'; Key = 'devops.pipelines.tool_versions.python'; Platforms = @('github', 'gitlab', 'azure_devops'); AzureDevOps = 'Group' }
    [pscustomobject]@{ Name = 'AZL_ANSIBLE_CORE_VERSION'; Role = 'ansible-core version'; Key = 'devops.pipelines.tool_versions.ansible_core'; Platforms = @('github', 'gitlab', 'azure_devops'); AzureDevOps = 'Group' }
    [pscustomobject]@{ Name = 'AZL_ANSIBLE_LINT_VERSION'; Role = 'ansible-lint version'; Key = 'devops.pipelines.tool_versions.ansible_lint'; Platforms = @('github', 'gitlab', 'azure_devops'); AzureDevOps = 'Group' }
    [pscustomobject]@{ Name = 'AZL_AZ_POWERSHELL_VERSION'; Role = 'Az PowerShell version'; Key = 'devops.pipelines.tool_versions.az_powershell'; Platforms = @('github', 'gitlab', 'azure_devops'); AzureDevOps = 'Group' }
    [pscustomobject]@{ Name = 'AZL_POWERSHELL_YAML_VERSION'; Role = 'powershell-yaml version'; Key = 'devops.pipelines.tool_versions.powershell_yaml'; Platforms = @('github', 'gitlab', 'azure_devops'); AzureDevOps = 'Group' }
    [pscustomobject]@{ Name = 'AZL_AZ_KEYVAULT_VERSION'; Role = 'Az.KeyVault version'; Key = 'devops.pipelines.tool_versions.az_keyvault'; Platforms = @('github', 'gitlab', 'azure_devops'); AzureDevOps = 'Group' }
    # GitHub reads a job timeout from a variable (fromJSON(vars.X)); it is the wait of the script plus the toolkit's margin. Azure DevOps
    # and GitLab read a job timeout before any variable exists, so their files hold a fixed upper bound and the script's wait is the limit.
    [pscustomobject]@{ Name = 'AZL_VALIDATE_JOB_TIMEOUT_MINUTES'; Role = 'Validate job timeout'; Key = 'deployment.validate_timeout_minutes'; Platforms = @('github'); AzureDevOps = '' }
    [pscustomobject]@{ Name = 'AZL_DEPLOY_JOB_TIMEOUT_MINUTES'; Role = 'Deploy job timeout'; Key = 'deployment.deploy_timeout_minutes'; Platforms = @('github'); AzureDevOps = '' }
    # The public key of the Linux runners (task 06 reads AZL_RUNNER_SSH_PUBLIC_KEY). A public key, not a secret.
    [pscustomobject]@{ Name = 'AZL_RUNNER_SSH_PUBLIC_KEY'; Role = 'runner SSH public key'; Key = 'devops.runners[].admin_ssh_public_key'; Platforms = @('github', 'gitlab', 'azure_devops'); AzureDevOps = 'Group' }
)

# The variable groups task 05 writes the sign-in values to on Azure DevOps: the repository group <variable_group>, which every pipeline reads (D126, as
# GitHub and GitLab read the repository or project values), and one per entry of devops.environments[], named <variable_group>-<environment>.
function Get-AzlCicdVariableGroupName {
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Settings)
    $base = Get-AzlCicdPipelineName -Settings $Settings -Name VariableGroup
    $scopes = @($Settings.Environments | ForEach-Object { $_.Name } | Where-Object { $_ })
    return @($base) + @($scopes | ForEach-Object { "$base-$_" })
}

function Get-AzlCicdPipelineInput {
    <#
    .SYNOPSIS
        Every value the pipelines select or read, each with the infrastructure key it comes from.
    .DESCRIPTION
        Reads devops.pipelines (runner_label, environments.*, infrastructure_file, handoff_path, tool_versions.*), devops.authentication.method,
        devops.repository.default_branch, deployment.validate_timeout_minutes and deploy_timeout_minutes, and the general runner
        (devops.runners[]: os_type, pool, admin_ssh_public_key), and checks them against what the other tasks create: runner_label must be one
        of the labels of the general (Linux) runner, and every environment must be an entry of devops.environments[] that states approval_required:
        true (the jobs wait for the approvers), or false in so many words (an unattended run: the jobs of that environment start at once, and
        the task warns). An entry without the key is refused, so nobody gets an unattended deployment by leaving a line out. A key with a
        registry default gives its default. Returns nothing for a key that is not set and has no default.
        GitHub and GitLab take the values as variables (Name). Azure DevOps takes the same names as compile-time variables of
        pipelines/azure-devops/variables/pipeline-settings.yml (Settings: the pool, the service connection, the variable group and the file paths) and of
        approval-environments.yml (Template: the approval environments), which Export-AzlCicdPipelineSetting writes, or from the variable group (Group).
        A value that is a secret reference (keyvault://, env://, file://, command://; only devops.runners[].admin_ssh_public_key may be one)
        is returned as it is, with Reference true: Set-AzlCicdVariable resolves it when it sets the variable.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Settings)
    $found = [System.Collections.Generic.List[object]]::new()
    $general = @($Settings.Runners | Where-Object { $_.OsType -eq 'linux' -and $_.Purpose -eq 'general' }) | Select-Object -First 1
    $pipelines = $Settings.Pipelines
    $ztpRunner = @($Settings.Runners | Where-Object { $_.Purpose -eq 'ztp' }) | Select-Object -First 1
    $ansibleRunner = @($Settings.Runners | Where-Object { $pipelines.AnsibleRunnerLabel -and $pipelines.AnsibleRunnerLabel -in @($_.Labels) }) | Select-Object -First 1
    foreach ($variable in $script:AzlPipelineVariable) {
        if ($Settings.Platform -notin $variable.Platforms) { continue }
        $role = $variable.Key -replace '^devops\.pipelines\.(environments\.)?', ''
        # The service connection and the variable group have no default name on Azure DevOps: a missing key stops here (Get-AzlCicdPipelineName).
        if ($role -eq 'service_connection') { $found.Add([pscustomobject]@{ Name = $variable.Name; Role = $variable.Role; Key = $variable.Key; Value = (Get-AzlCicdPipelineName -Settings $Settings -Name ServiceConnection); AzureDevOps = $variable.AzureDevOps; Reference = $false }); continue }
        # D126: the pipelines read the repository group <variable_group> (Get-AzlCicdVariableGroupName lists it first).
        if ($role -eq 'variable_group') { $found.Add([pscustomobject]@{ Name = $variable.Name; Role = $variable.Role; Key = $variable.Key; Value = (Get-AzlCicdPipelineName -Settings $Settings -Name VariableGroup); AzureDevOps = $variable.AzureDevOps; Reference = $false }); continue }
        if ($variable.Key -eq 'devops.runners[].pool') {
            if (-not $general -or -not $general.Pool) { throw 'devops.runners[].pool is not set for the general (Linux) runner. The Azure DevOps pipelines take it as their agent pool.' }
            $found.Add([pscustomobject]@{ Name = $variable.Name; Role = $variable.Role; Key = $variable.Key; Value = [string]$general.Pool; AzureDevOps = $variable.AzureDevOps; Reference = $false })
            continue
        }
        $value = switch ($variable.Key) {
            'devops.pipelines.runner_label' { $pipelines.RunnerLabel }
            'devops.runners[].os_type' { if ($variable.Name -eq 'AZL_ANSIBLE_RUNNER_OS') { if ($ansibleRunner) { $ansibleRunner.OsType } } elseif ($variable.Name -eq 'AZL_ZTP_RUNNER_OS') { if ($pipelines.ZtpRunnerLabel -and $ztpRunner) { $ztpRunner.OsType } } elseif ($general) { $general.OsType } }
            'devops.pipelines.infrastructure_file' { $pipelines.InfrastructureFile }
            'devops.pipelines.handoff_path' { $pipelines.HandoffPath }
            'devops.pipelines.ansible_runner_label' { $pipelines.AnsibleRunnerLabel }
            'devops.pipelines.ztp_runner_label' { $pipelines.ZtpRunnerLabel }
            'devops.pipelines.ztp_repository' { if ($pipelines.ZtpRunnerLabel) { $pipelines.ZtpRepository } }
            'devops.pipelines.ztp_ref' { if ($pipelines.ZtpRunnerLabel) { $pipelines.ZtpRef } }
            'devops.authentication.method' { $Settings.Authentication.Method }
            'devops.repository.default_branch' { $Settings.Repository.DefaultBranch }
            { $_ -in 'deployment.validate_timeout_minutes', 'deployment.deploy_timeout_minutes' } {
                [string]([int](Get-AzlValue $Settings.Infrastructure $variable.Key $script:AzlPipelineDefault[$variable.Key]) + $script:AzlJobTimeoutMarginMinutes)
            }
            'devops.runners[].admin_ssh_public_key' {
                # Read from the file as written: the general Linux runner (purpose general is the default).
                $raw = @(Get-AzlList (Get-AzlValue $Settings.Infrastructure 'devops.runners') | Where-Object { $_ -is [System.Collections.IDictionary] -and [string]$_['os_type'] -eq 'linux' -and [string](Get-AzlValue $_ 'purpose' 'general') -eq 'general' }) | Select-Object -First 1
                if ($raw) { [string](Get-AzlValue $raw 'admin_ssh_public_key') }
            }
            default {
                if ($variable.Key -like 'devops.pipelines.tool_versions.*') { $pipelines.ToolVersions[($variable.Key -replace '^devops\.pipelines\.tool_versions\.', '')] }
                else { $pipelines.Environments[$role] }
            }
        }
        if (-not $value) { continue }
        if ($variable.Key -eq 'devops.pipelines.runner_label') {
            if (-not $general -or $value -notin @($general.Labels)) { throw "devops.pipelines.runner_label '$value' is not an entry of devops.runners[].labels of the general (Linux) runner. The runner registers with its labels; a label it does not have never matches a job." }
        }
        elseif ($variable.Key -eq 'devops.pipelines.ansible_runner_label') {
            if (-not $ansibleRunner -or $ansibleRunner.OsType -ne 'linux') { throw "devops.pipelines.ansible_runner_label '$value' is not an entry of devops.runners[].labels of a runner with os_type linux. Ansible does not run on Windows." }
        }
        elseif ($variable.Key -eq 'devops.pipelines.ztp_runner_label') {
            if (-not $ztpRunner -or $value -notin @($ztpRunner.Labels)) { throw "devops.pipelines.ztp_runner_label '$value' is not an entry of devops.runners[].labels of the ztp runner (purpose ztp)." }
        }
        elseif ($variable.Key -like 'devops.pipelines.environments.*') {
            $environment = $Settings.Environments | Where-Object { $_.Name -eq $value } | Select-Object -First 1
            if (-not $environment) { throw "$($variable.Key) '$value' is not the name of an entry of devops.environments[]." }
            if (-not $environment.ApprovalRequired) {
                # Unattended is a choice, never a default: the file must say approval_required: false. Then the jobs of this environment run without waiting.
                if (-not $environment.ApprovalStated) { throw "$($variable.Key) '$value' is an environment without approval_required. Set approval_required: true with approvers (the jobs wait for them), or approval_required: false to say that the jobs of this environment run unattended." }
                Write-AzlCicdLog "$($variable.Key) '$value' has approval_required: false. Its jobs do not wait for a person: starting the run is the only approval (unattended)." -Level WARN
            }
        }
        $reference = [string]$value -match '^(keyvault|env|file|command)://'
        if ($reference -and $variable.Key -ne 'devops.runners[].admin_ssh_public_key') { throw "$($variable.Key) is a secret reference; it must be a value." }
        $found.Add([pscustomobject]@{ Name = $variable.Name; Role = $variable.Role; Key = $variable.Key; Value = [string]$value; AzureDevOps = $variable.AzureDevOps; Reference = $reference })
    }
    return $found.ToArray()
}

function Resolve-AzlCicdPipelineValue {
    <# The value task 05 sets for one pipeline input: the value itself, or the text a reference resolves to (the runner's public key). #>
    param([Parameter(Mandatory)][object]$PipelineInput, [Parameter(Mandatory)][System.Collections.IDictionary]$Settings)
    if (-not $PipelineInput.Reference) { return [string]$PipelineInput.Value }
    return ([string](Get-AzlCicdSecretValue -Reference $PipelineInput.Value -Infrastructure $Settings.Infrastructure)).Trim()
}

function Set-AzlCicdVariable {
    <#
    Task 05. ARM_* and TF_BACKEND_* values per environment and for the repository; every value the pipelines select or read
    (Get-AzlCicdPipelineInput); for Azure DevOps also the workload identity service connection.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Settings, [string]$ClientId = '')
    $task = '05-configure-variables'
    $results = [System.Collections.Generic.List[object]]::new()
    # Read and checked first, so a label or an environment the other tasks do not make stops the task before it changes anything.
    $pipelineInputs = @(Get-AzlCicdPipelineInput -Settings $Settings)
    if (-not $ClientId) { $ClientId = $Settings.AppClientId }
    if (-not $ClientId) {
        $found = Invoke-AzlNative -FilePath az -ArgumentList @('ad', 'app', 'list', '--display-name', $Settings.AppName, '--query', '[].appId', '-o', 'json')
        $ids = @($found.Output | ConvertFrom-Json)
        if ($ids.Count -ne 1) { throw "Could not find exactly one app registration named '$($Settings.AppName)'. Run task 01, or set azure.automation_identity.client_id." }
        $ClientId = [string]$ids[0]
    }
    $environmentScopes = @($Settings.Environments | ForEach-Object { $_.Name } | Where-Object { $_ })
    # Every platform: the repository (or project) gets the values too, so a job with no environment (validate, plan, preconditions) reads
    # them; a job in an environment reads that environment's values. Azure DevOps: the repository group <variable_group>, which the pipelines
    # read (D126), and one variable group per environment.
    $scopes = @('') + $environmentScopes
    Use-AzlCicdSession -Settings $Settings
    try {
        $variables = Get-AzlCicdVariablePlan -Settings $Settings -ClientId $ClientId
        foreach ($scope in $scopes) {
            $label = if ($scope) { $scope } else { 'repository' }
            foreach ($variable in $variables) {
                if ($null -eq $variable.Value) { $results.Add((Format-AzlResult $task 'Variable' "$($variable.Name) ($label)" 'Planned' 'Value is read from Key Vault when applied.')); continue }
                switch ($Settings.Platform) {
                    'github' {
                        $slug = "$($Settings.Organization)/$($Settings.Repository.Name)"
                        $arguments = @('secret', 'set', $variable.Name, '--repo', $slug)
                        if ($scope) { $arguments += @('--env', $scope) }
                        if ($variable.Secret) {
                            if ($PSCmdlet.ShouldProcess("$($variable.Name) ($label)", 'Set the secret')) {
                                # The client secret goes through stdin so it is never on a command line.
                                if ($variable.Sensitive) { Invoke-AzlGitHub -ArgumentList $arguments -InputText ([string]$variable.Value) | Out-Null }
                                else { Invoke-AzlGitHub -ArgumentList ($arguments + @('--body', [string]$variable.Value)) | Out-Null }
                                $results.Add((Format-AzlResult $task 'Secret' "$($variable.Name) ($label)" 'Updated'))
                            }
                            else { $results.Add((Format-AzlResult $task 'Secret' "$($variable.Name) ($label)" 'Planned')) }
                        }
                        else {
                            $arguments = @('variable', 'set', $variable.Name, '--repo', $slug, '--body', [string]$variable.Value)
                            if ($scope) { $arguments += @('--env', $scope) }
                            if ($PSCmdlet.ShouldProcess("$($variable.Name) ($label)", 'Set the variable')) {
                                Invoke-AzlGitHub -ArgumentList $arguments | Out-Null
                                $results.Add((Format-AzlResult $task 'Variable' "$($variable.Name) ($label)" 'Updated'))
                            }
                            else { $results.Add((Format-AzlResult $task 'Variable' "$($variable.Name) ($label)" 'Planned')) }
                        }
                    }
                    'gitlab' {
                        $encoded = [uri]::EscapeDataString("$($Settings.Organization)/$($Settings.Repository.Name)")
                        $id = (Invoke-AzlGitLab -Settings $Settings -Method GET -Path "projects/$encoded").id
                        $environmentScope = if ($scope) { $scope } else { '*' }
                        $query = "filter[environment_scope]=$([uri]::EscapeDataString($environmentScope))"
                        $current = Invoke-AzlGitLab -Settings $Settings -Method GET -Path "projects/$id/variables/$($variable.Name)?$query" -AllowNotFound
                        $body = [ordered]@{ key = $variable.Name; value = [string]$variable.Value; masked = $variable.Secret; environment_scope = $environmentScope; protected = $false }
                        if ($PSCmdlet.ShouldProcess("$($variable.Name) ($label)", 'Set the CI/CD variable')) {
                            if ($current) { Invoke-AzlGitLab -Settings $Settings -Method PUT -Path "projects/$id/variables/$($variable.Name)?$query" -Body $body | Out-Null }
                            else { Invoke-AzlGitLab -Settings $Settings -Method POST -Path "projects/$id/variables" -Body $body | Out-Null }
                            $results.Add((Format-AzlResult $task 'Variable' "$($variable.Name) ($label)" $(if ($current) { 'Updated' } else { 'Created' }) $(if ($variable.Secret) { 'masked' } else { '' })))
                        }
                        else { $results.Add((Format-AzlResult $task 'Variable' "$($variable.Name) ($label)" 'Planned')) }
                    }
                    'azure_devops' { }
                }
            }
            if ($Settings.Platform -eq 'azure_devops') {
                $base = "$($Settings.ScmUrl)/$([uri]::EscapeDataString($Settings.Project))/_apis"
                # devops.pipelines.variable_group (schema 5.6.27), one group per environment: <name>-<environment>, or <name> without environments.
                $groupBase = Get-AzlCicdPipelineName -Settings $Settings -Name VariableGroup
                $groupName = if ($scope) { "$groupBase-$scope" } else { $groupBase }
                $projectInfo = Invoke-AzlAdo -Method GET -Uri "$($Settings.ScmUrl)/_apis/projects/$([uri]::EscapeDataString($Settings.Project))?api-version=7.1"
                $groupInputs = @($pipelineInputs | Where-Object { $_.AzureDevOps -eq 'Group' })
                if ($PSCmdlet.ShouldProcess($groupName, 'Create or update the variable group')) {
                    $values = [ordered]@{}
                    foreach ($variable in $variables) {
                        if ($null -ne $variable.Value) { $values[$variable.Name] = @{ value = [string]$variable.Value; isSecret = $variable.Secret } }
                    }
                    # Schema 5.6.28: the values the Azure DevOps pipelines read as $(name) (tool versions, sign-in method, default branch, public key).
                    foreach ($groupInput in $groupInputs) { $values[$groupInput.Name] = @{ value = (Resolve-AzlCicdPipelineValue -PipelineInput $groupInput -Settings $Settings); isSecret = $false } }
                    $body = [ordered]@{ name = $groupName; type = 'Vsts'; variables = $values; variableGroupProjectReferences = @(@{ name = $groupName; projectReference = @{ id = $projectInfo.id; name = $Settings.Project } }) }
                    $current = @((Invoke-AzlAdo -Method GET -Uri "$base/distributedtask/variablegroups?groupName=$([uri]::EscapeDataString($groupName))&api-version=7.1").value) | Where-Object { $_.name -eq $groupName } | Select-Object -First 1
                    if ($current) { Invoke-AzlAdo -Method PUT -Uri "$base/distributedtask/variablegroups/$($current.id)?api-version=7.1" -Body $body | Out-Null }
                    else { Invoke-AzlAdo -Method POST -Uri "$base/distributedtask/variablegroups?api-version=7.1" -Body $body | Out-Null }
                    $results.Add((Format-AzlResult $task 'Variable group' $groupName $(if ($current) { 'Updated' } else { 'Created' }) (@($groupInputs | ForEach-Object { "$($_.Name) from $($_.Key)" }) -join '; ')))
                }
                else { $results.Add((Format-AzlResult $task 'Variable group' $groupName 'Planned' (@($groupInputs | ForEach-Object { "$($_.Name) from $($_.Key)" }) -join '; '))) }
            }
        }

        # The values the pipelines select or read (devops.pipelines and the keys in Get-AzlCicdPipelineInput). GitHub and GitLab: set for the
        # whole repository, never for one environment, because runs-on, the environment name and a job timeout are read before any environment
        # applies. Azure DevOps: the Settings and Template values are named for Set-CicdVariables.ps1; the Group values went to the variable groups above.
        foreach ($pipelineInput in $pipelineInputs) {
            $target = "$($pipelineInput.Name) (repository)"
            $detail = if ($pipelineInput.Reference) { "$($pipelineInput.Key) (read from its reference when set)" } else { "$($pipelineInput.Key) = $($pipelineInput.Value)" }
            switch ($Settings.Platform) {
                'github' {
                    $slug = "$($Settings.Organization)/$($Settings.Repository.Name)"
                    if ($PSCmdlet.ShouldProcess($target, 'Set the variable')) {
                        Invoke-AzlGitHub -ArgumentList @('variable', 'set', $pipelineInput.Name, '--repo', $slug, '--body', (Resolve-AzlCicdPipelineValue -PipelineInput $pipelineInput -Settings $Settings)) | Out-Null
                        $results.Add((Format-AzlResult $task 'Pipeline variable' $target 'Updated' $detail))
                    }
                    else { $results.Add((Format-AzlResult $task 'Pipeline variable' $target 'Planned' $detail)) }
                }
                'gitlab' {
                    $encoded = [uri]::EscapeDataString("$($Settings.Organization)/$($Settings.Repository.Name)")
                    $id = (Invoke-AzlGitLab -Settings $Settings -Method GET -Path "projects/$encoded").id
                    $query = "filter[environment_scope]=$([uri]::EscapeDataString('*'))"
                    $current = Invoke-AzlGitLab -Settings $Settings -Method GET -Path "projects/$id/variables/$($pipelineInput.Name)?$query" -AllowNotFound
                    if ($PSCmdlet.ShouldProcess($target, 'Set the CI/CD variable')) {
                        $body = [ordered]@{ key = $pipelineInput.Name; value = (Resolve-AzlCicdPipelineValue -PipelineInput $pipelineInput -Settings $Settings); masked = $false; environment_scope = '*'; protected = $false }
                        if ($current) { Invoke-AzlGitLab -Settings $Settings -Method PUT -Path "projects/$id/variables/$($pipelineInput.Name)?$query" -Body $body | Out-Null }
                        else { Invoke-AzlGitLab -Settings $Settings -Method POST -Path "projects/$id/variables" -Body $body | Out-Null }
                        $results.Add((Format-AzlResult $task 'Pipeline variable' $target $(if ($current) { 'Updated' } else { 'Created' }) $detail))
                    }
                    else { $results.Add((Format-AzlResult $task 'Pipeline variable' $target 'Planned' $detail)) }
                }
                'azure_devops' {
                    # Azure DevOps reads the pool, the service connection, the variable group and the approval environment when the pipeline is
                    # compiled, before any library variable exists. D126: the pipelines read them from two YAML files of the repository,
                    # variables/pipeline-settings.yml (Settings) and variables/approval-environments.yml (Template), which Export-AzlCicdPipelineSetting
                    # writes from the file after this function (Set-CicdVariables.ps1 runs both). This function changes the platform; the row names the file.
                    $file = switch ($pipelineInput.AzureDevOps) { 'Settings' { 'pipeline-settings.yml' } 'Template' { 'approval-environments.yml' } default { '' } }
                    if ($file) { $results.Add((Format-AzlResult $task 'Pipeline settings file' $pipelineInput.Key 'Skipped' "Set-CicdVariables.ps1 writes '$($pipelineInput.Value)' as $($pipelineInput.Name) into pipelines/azure-devops/variables/$file; commit it in a pull request. It is bound when the pipeline is compiled, never a run parameter.")) }
                }
            }
        }

        # devops.pipelines.schedules.check_for_updates (schema 5.6.28; D126: the same schedule on every platform). GitHub and Azure DevOps read a schedule
        # only from the pipeline file: Set-CicdVariables.ps1 writes the cron line. GitLab keeps it in the project: this task creates or updates it.
        $checkSchedule = if ($Settings.Contains('Pipelines') -and $Settings.Pipelines -and $Settings.Pipelines.PSObject.Properties['Schedules']) { [string]$Settings.Pipelines.Schedules['check_for_updates'] } else { '' }
        if ($Settings.Platform -eq 'gitlab') { $results.Add((Set-AzlGitLabPipelineSchedule -Settings $Settings -Cron $checkSchedule -WhatIf:$WhatIfPreference)) }
        elseif ($checkSchedule) {
            $where = if ($Settings.Platform -eq 'github') { '.github/workflows/day2-check-updates.yml (on.schedule)' } else { 'pipelines/azure-devops/day2-check-updates.yml (schedules)' }
            $results.Add((Format-AzlResult $task 'Pipeline schedule' 'devops.pipelines.schedules.check_for_updates' 'Skipped' "Set-CicdVariables.ps1 writes '$checkSchedule' (UTC) into the cron line of $where; commit it in a pull request."))
        }

        if ($Settings.Platform -eq 'azure_devops' -and $Settings.Authentication.Method -eq 'oidc') {
            # devops.pipelines.service_connection (schema 5.6.27): the name the Azure DevOps pipelines read from variables/pipeline-settings.yml.
            $connection = Get-AzlCicdPipelineName -Settings $Settings -Name ServiceConnection
            $base = "$($Settings.ScmUrl)/$([uri]::EscapeDataString($Settings.Project))/_apis"
            $existing = @((Invoke-AzlAdo -Method GET -Uri "$base/serviceendpoint/endpoints?endpointNames=$([uri]::EscapeDataString($connection))&api-version=7.1").value) | Select-Object -First 1
            if ($existing) { $results.Add((Format-AzlResult $task 'Service connection' $connection 'Exists')) }
            elseif ($PSCmdlet.ShouldProcess($connection, 'Create the workload identity federation service connection')) {
                $projectInfo = Invoke-AzlAdo -Method GET -Uri "$($Settings.ScmUrl)/_apis/projects/$([uri]::EscapeDataString($Settings.Project))?api-version=7.1"
                $subscriptionName = (Invoke-AzlNative -FilePath az -ArgumentList @('account', 'show', '--subscription', $Settings.AzureSubscriptionId, '--query', 'name', '-o', 'tsv')).Output
                $body = [ordered]@{
                    name                             = $connection
                    type                             = 'azurerm'
                    url                              = 'https://management.azure.com/'
                    isShared                         = $false
                    authorization                    = @{ scheme = 'WorkloadIdentityFederation'; parameters = @{ tenantid = $Settings.TenantId; serviceprincipalid = $ClientId } }
                    data                             = @{ environment = 'AzureCloud'; scopeLevel = 'Subscription'; subscriptionId = $Settings.AzureSubscriptionId; subscriptionName = $subscriptionName; creationMode = 'Manual' }
                    serviceEndpointProjectReferences = @(@{ projectReference = @{ id = $projectInfo.id; name = $Settings.Project }; name = $connection })
                }
                Invoke-AzlAdo -Method POST -Uri "$($Settings.ScmUrl)/_apis/serviceendpoint/endpoints?api-version=7.1" -Body $body | Out-Null
                $results.Add((Format-AzlResult $task 'Service connection' $connection 'Created' 'Workload identity federation: no secret.'))
            }
            else { $results.Add((Format-AzlResult $task 'Service connection' $connection 'Planned')) }
        }
    }
    finally { Close-AzlCicdSession }
    return $results.ToArray()
}

# ---------------------------------------------------------------------------------------------------------------------
# Task 05 (D126): the values a platform reads only from the repository or the project, and the schedule of the check for updates
# ---------------------------------------------------------------------------------------------------------------------

# The description that identifies the GitLab pipeline schedule of the check for updates, so a second run of task 05 updates it instead of adding one.
$script:AzlCheckForUpdatesScheduleDescription = 'Azure Local day 2: check for updates (devops.pipelines.schedules.check_for_updates)'

function Test-AzlCronExpression {
    # A five-field cron expression (minute hour day month weekday), the form GitHub, GitLab and Azure DevOps all read: each field is *, a number in
    # its range, a range a-b, a step x/n, or a list of those; the month and the weekday may also be names (JAN to DEC, SUN to SAT).
    param([string]$Cron)
    $fields = @(([string]$Cron).Trim() -split '\s+' | Where-Object { $_ })
    if ($fields.Count -ne 5) { return $false }
    $ranges = @(@(0, 59), @(0, 23), @(1, 31), @(1, 12), @(0, 7))
    $names = @(@(), @(), @(), @('JAN', 'FEB', 'MAR', 'APR', 'MAY', 'JUN', 'JUL', 'AUG', 'SEP', 'OCT', 'NOV', 'DEC'), @('SUN', 'MON', 'TUE', 'WED', 'THU', 'FRI', 'SAT'))
    for ($i = 0; $i -lt 5; $i++) {
        foreach ($item in ($fields[$i] -split ',')) {
            if ($item -notmatch '^(\*|[0-9A-Za-z]+(-[0-9A-Za-z]+)?)(/([0-9]+))?$') { return $false }
            if ($Matches[4] -and [int]$Matches[4] -lt 1) { return $false }
            if ($Matches[1] -eq '*') { continue }
            foreach ($bound in ($Matches[1] -split '-')) {
                if ($bound -match '^[0-9]+$') { if ([int]$bound -lt $ranges[$i][0] -or [int]$bound -gt $ranges[$i][1]) { return $false } }
                elseif ($names[$i] -notcontains $bound.ToUpperInvariant()) { return $false }
            }
        }
    }
    return $true
}

function Set-AzlGitLabPipelineSchedule {
    <#
    .SYNOPSIS
        GitLab: creates or updates the project pipeline schedule of the check for updates from devops.pipelines.schedules.check_for_updates, on the
        default branch (devops.repository.default_branch), in UTC. GitLab keeps a schedule in the project, never in a file, so task 05 sets it like a
        variable. A scheduled run takes UPDATECHECK_SOURCE azure, the default of pipelines/gitlab/stages/day2-check-updates.yml. An empty value means no
        schedule: an existing one is deactivated (never deleted, so its history stays), and none is created.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Settings, [AllowEmptyString()][string]$Cron = '')
    $task = '05-configure-variables'
    if ($Cron -and -not (Test-AzlCronExpression $Cron)) { throw "devops.pipelines.schedules.check_for_updates '$Cron' is not a five-field cron expression." }
    $branch = [string]$Settings.Repository.DefaultBranch
    $detail = if ($Cron) { "cron '$Cron' (UTC) on the branch $branch" } else { 'the key is empty: no schedule' }
    $encoded = [uri]::EscapeDataString("$($Settings.Organization)/$($Settings.Repository.Name)")
    $id = (Invoke-AzlGitLab -Settings $Settings -Method GET -Path "projects/$encoded").id
    # Every page of the schedules (per_page is a page size, not a limit), until the one of the check for updates is found.
    $existing = $null
    for ($page = 1; $page -le 50 -and -not $existing; $page++) {
        $batch = @(Invoke-AzlGitLab -Settings $Settings -Method GET -Path "projects/$id/pipeline_schedules?per_page=100&page=$page" | Where-Object { $_ })
        $existing = $batch | Where-Object { $_.PSObject.Properties['description'] -and [string]$_.description -eq $script:AzlCheckForUpdatesScheduleDescription } | Select-Object -First 1
        if ($batch.Count -lt 100) { break }
    }
    if (-not $Cron -and -not $existing) { return (Format-AzlResult $task 'Pipeline schedule' 'devops.pipelines.schedules.check_for_updates' 'Skipped' $detail) }
    if (-not $PSCmdlet.ShouldProcess($script:AzlCheckForUpdatesScheduleDescription, 'Create, update or deactivate the GitLab pipeline schedule')) {
        return (Format-AzlResult $task 'Pipeline schedule' 'devops.pipelines.schedules.check_for_updates' 'Planned' $detail)
    }
    if (-not $Cron) {
        Invoke-AzlGitLab -Settings $Settings -Method PUT -Path "projects/$id/pipeline_schedules/$($existing.id)" -Body ([ordered]@{ active = $false }) | Out-Null
        return (Format-AzlResult $task 'Pipeline schedule' 'devops.pipelines.schedules.check_for_updates' 'Updated' 'the key is empty: the schedule is deactivated')
    }
    $body = [ordered]@{ description = $script:AzlCheckForUpdatesScheduleDescription; ref = $branch; cron = $Cron; cron_timezone = 'UTC'; active = $true }
    if ($existing) {
        Invoke-AzlGitLab -Settings $Settings -Method PUT -Path "projects/$id/pipeline_schedules/$($existing.id)" -Body $body | Out-Null
        return (Format-AzlResult $task 'Pipeline schedule' 'devops.pipelines.schedules.check_for_updates' 'Updated' $detail)
    }
    Invoke-AzlGitLab -Settings $Settings -Method POST -Path "projects/$id/pipeline_schedules" -Body $body | Out-Null
    return (Format-AzlResult $task 'Pipeline schedule' 'devops.pipelines.schedules.check_for_updates' 'Created' $detail)
}

function ConvertTo-AzlYamlQuoted {
    # A YAML single-quoted scalar: the value as it is, a quote doubled.
    param([AllowEmptyString()][string]$Value)
    return "'" + $Value.Replace("'", "''") + "'"
}

function Write-AzlTextFile {
    # Writes text as UTF-8 without a byte order mark; Updated, Exists (no change) or Planned (-WhatIf at the caller).
    param([Parameter(Mandatory)][string]$Path, [Parameter(Mandatory)][string]$Text, [Parameter(Mandatory)][string]$Before, [bool]$Apply)
    if ($Text -ceq $Before) { return 'Exists' }
    if (-not $Apply) { return 'Planned' }
    [IO.File]::WriteAllText($Path, $Text, [Text.UTF8Encoding]::new($false))
    return 'Updated'
}

function Export-AzlCicdPipelineSetting {
    <#
    .SYNOPSIS
        D126. Writes into the repository the pipeline values a platform reads only from a file, each from its key of infrastructure.yml.
    .DESCRIPTION
        GitHub and GitLab read every deployment value from variables that Set-AzlCicdVariable sets. A schedule, and on Azure DevOps the pool, the
        service connection, the variable group and the approval environments, are read before any variable exists, so they are written here:
          azure_devops  pipelines/azure-devops/variables/pipeline-settings.yml   AZL_AGENT_POOL, AZL_SERVICE_CONNECTION, AZL_VARIABLE_GROUP (and its
                                                                                 `- group:` entry), AZL_INFRASTRUCTURE_FILE, AZL_HANDOFF_PATH
                        pipelines/azure-devops/variables/approval-environments.yml   AZL_ENVIRONMENT_* (devops.pipelines.environments.*; empty when not set,
                                                                                 so the pipeline refuses the stage that changes something)
                        pipelines/azure-devops/day2-check-updates.yml          the cron line (devops.pipelines.schedules.check_for_updates) and the branch
                                                                                 of the schedule (devops.repository.default_branch)
          github        <GitHubWorkflowDirectory>/day2-check-updates.yml       the cron line (default .github/workflows when the workflow is there, else
                                                                                 pipelines/github-actions)
          gitlab        nothing: the schedule is a project setting, which Set-AzlCicdVariable creates (Set-AzlGitLabPipelineSchedule)
        The values come from Get-AzlCicdPipelineInput, the table task 05 uses, so a key that is not valid (an environment without approval, no pool)
        stops it before it writes anything. Commit the result in a pull request. -WhatIf lists the files it would change.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Settings,
        [Parameter(Mandatory)][string]$RepositoryRoot,
        [string]$GitHubWorkflowDirectory = ''
    )
    $task = '05-configure-variables'
    $results = [System.Collections.Generic.List[object]]::new()
    if (-not (Test-Path -LiteralPath $RepositoryRoot -PathType Container)) { throw "RepositoryRoot '$RepositoryRoot' is not a folder." }
    $inputs = @(Get-AzlCicdPipelineInput -Settings $Settings)
    $cron = if ($Settings.Contains('Pipelines') -and $Settings.Pipelines -and $Settings.Pipelines.PSObject.Properties['Schedules']) { [string]$Settings.Pipelines.Schedules['check_for_updates'] } else { '' }
    # An empty value means no schedule (the registry allows it): the cron line is left as it is and the row says to remove the schedule block.
    if ($cron -and -not (Test-AzlCronExpression $cron)) { throw "devops.pipelines.schedules.check_for_updates '$cron' is not a five-field cron expression." }
    $apply = $PSCmdlet.ShouldProcess($RepositoryRoot, 'Write the pipeline settings files')

    $setCron = {
        param([string]$Path, [string]$Pattern, [string]$Branch)
        if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw "The pipeline file '$Path' is not there." }
        if (-not $cron) { return 'Skipped' }
        $before = [IO.File]::ReadAllText($Path)
        if (-not [regex]::IsMatch($before, $Pattern)) { throw "'$Path' has no cron line of the check for updates to write." }
        $text = [regex]::Replace($before, $Pattern, { param($m) $m.Groups[1].Value + (ConvertTo-AzlYamlQuoted $cron) })
        if ($Branch) {
            $branchPattern = '(?m)^(    branches:\r?\n      include:\r?\n        - )\S+'
            if (-not [regex]::IsMatch($text, $branchPattern)) { throw "'$Path' has no branch of the schedule to write." }
            $text = [regex]::Replace($text, $branchPattern, { param($m) $m.Groups[1].Value + $Branch })
        }
        Write-AzlTextFile -Path $Path -Text $text -Before $before -Apply $apply
    }

    switch ($Settings.Platform) {
        'azure_devops' {
            $variables = [IO.Path]::Combine($RepositoryRoot, 'pipelines', 'azure-devops', 'variables')
            foreach ($file in @(@{ Name = 'pipeline-settings.yml'; Kind = 'Settings' }, @{ Name = 'approval-environments.yml'; Kind = 'Template' })) {
                $path = [IO.Path]::Combine($variables, $file.Name)
                if (-not (Test-Path -LiteralPath $path -PathType Leaf)) { throw "The Azure DevOps settings file '$path' is not there. Copy pipelines/azure-devops with its variables folder first." }
                $before = [IO.File]::ReadAllText($path)
                $text = $before
                $names = @($script:AzlPipelineVariable | Where-Object { $_.AzureDevOps -eq $file.Kind -and $_.Platforms -contains 'azure_devops' } | ForEach-Object Name)
                foreach ($name in $names) {
                    $value = [string](@($inputs | Where-Object Name -EQ $name) | Select-Object -First 1 | ForEach-Object Value)
                    $pattern = "(?m)^(  - name: $([regex]::Escape($name))\r?\n    value: )[^\r\n]*"
                    if (-not [regex]::IsMatch($text, $pattern)) { throw "'$path' has no entry $name to write." }
                    $text = [regex]::Replace($text, $pattern, { param($m) $m.Groups[1].Value + (ConvertTo-AzlYamlQuoted $value) })
                }
                if ($file.Kind -eq 'Settings') {
                    # The variable group as a `- group:` entry of the template: a group name read at compile time, from the same file as the pool.
                    $group = [string](@($inputs | Where-Object Name -EQ 'AZL_VARIABLE_GROUP') | Select-Object -First 1 | ForEach-Object Value)
                    $nl = if ($text.Contains("`r`n")) { "`r`n" } else { "`n" }
                    $text = [regex]::Replace($text, '(?m)^  - group: .*(\r?\n)?', '')
                    if (-not $text.EndsWith($nl)) { $text += $nl }
                    $text += "  - group: $(ConvertTo-AzlYamlQuoted $group)$nl"
                }
                $status = Write-AzlTextFile -Path $path -Text $text -Before $before -Apply $apply
                $results.Add((Format-AzlResult $task 'Pipeline settings file' "pipelines/azure-devops/variables/$($file.Name)" $status (($names | ForEach-Object { "$_ = '$(@($inputs | Where-Object Name -EQ $_) | Select-Object -First 1 | ForEach-Object Value)'" }) -join '; ')))
            }
            $branch = [string]$Settings.Repository.DefaultBranch
            if ($branch -notmatch '^[\w./-]+$') { throw "devops.repository.default_branch '$branch' is not a branch name." }
            $path = [IO.Path]::Combine($RepositoryRoot, 'pipelines', 'azure-devops', 'day2-check-updates.yml')
            $status = & $setCron $path "(?m)^(  - cron: )'[^']*'" $branch
            $results.Add((Format-AzlResult $task 'Pipeline schedule' 'pipelines/azure-devops/day2-check-updates.yml' $status $(if ($cron) { "cron '$cron' (UTC) on the branch $branch" } else { 'devops.pipelines.schedules.check_for_updates is empty (no schedule): remove the schedules block of the file in a pull request' })))
        }
        'github' {
            if (-not $GitHubWorkflowDirectory) {
                $GitHubWorkflowDirectory = if (Test-Path -LiteralPath ([IO.Path]::Combine($RepositoryRoot, '.github', 'workflows', 'day2-check-updates.yml'))) { '.github/workflows' } else { 'pipelines/github-actions' }
            }
            $relative = "$($GitHubWorkflowDirectory.TrimEnd('/', '\'))/day2-check-updates.yml"
            $path = [IO.Path]::Combine($RepositoryRoot, $relative)
            $status = & $setCron $path "(?m)^(    - cron: )'[^']*'" ''
            $results.Add((Format-AzlResult $task 'Pipeline schedule' $relative $status $(if ($cron) { "cron '$cron' (UTC); GitHub runs a schedule on the default branch" } else { 'devops.pipelines.schedules.check_for_updates is empty (no schedule): remove the on.schedule block of the file in a pull request' })))
        }
        default {
            $results.Add((Format-AzlResult $task 'Pipeline schedule' 'devops.pipelines.schedules.check_for_updates' 'Skipped' 'GitLab keeps the schedule in the project: Set-CicdVariables.ps1 (task 05) creates it. No file is written.'))
        }
    }
    return $results.ToArray()
}

# ---------------------------------------------------------------------------------------------------------------------
# Task 06: runners (Terraform)
# ---------------------------------------------------------------------------------------------------------------------

function Get-AzlVaultResourceId {
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Settings, [Parameter(Mandatory)][string]$Name)
    $vault = $Settings.KeyVaults | Where-Object { $_.Name -eq $Name } | Select-Object -First 1
    if (-not $vault) { throw "Key Vault '$Name' is not listed in key_vaults." }
    return "/subscriptions/$($vault.SubscriptionId)/resourceGroups/$($vault.ResourceGroup)/providers/Microsoft.KeyVault/vaults/$($vault.Name)"
}

function Get-AzlRunnerKeyDefault {
    <#
    .SYNOPSIS
        The default the master registry gives a key of infrastructure.yml (devops.runners[].admin_username, ...), read from the schema
        generated from the registry (config/variables/schema/infrastructure.schema.json). $null when the key has none.
    #>
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Get-Variable -Scope Script -Name AzlRunnerSchema -ErrorAction SilentlyContinue) -or $null -eq $script:AzlRunnerSchema) {
        $schemaPath = [IO.Path]::Combine($PSScriptRoot, '..', '..', '..', 'config', 'variables', 'schema', 'infrastructure.schema.json')
        $script:AzlRunnerSchema = Get-Content -LiteralPath $schemaPath -Raw | ConvertFrom-Json -AsHashtable
    }
    $node = $script:AzlRunnerSchema
    foreach ($segment in $Path.Split('.')) {
        $name = $segment -replace '\[\]$', ''
        if ($node -isnot [System.Collections.IDictionary] -or -not $node.Contains('properties') -or -not $node['properties'].Contains($name)) { return $null }
        $node = $node['properties'][$name]
        if ($segment.EndsWith('[]')) { $node = $node['items'] }
    }
    if ($node -is [System.Collections.IDictionary] -and $node.Contains('default')) { return $node['default'] }
    return $null
}

function Get-AzlRunnerSetting {
    # A key of one devops.runners[] entry (or of another object), or the registry default of the key when the file leaves it out.
    param([object]$Node, [Parameter(Mandatory)][string]$Field, [Parameter(Mandatory)][string]$Key)
    $value = Get-AzlValue $Node $Field
    if ($null -ne $value) { return $value }
    return (Get-AzlRunnerKeyDefault -Path $Key)
}

function Get-AzlKeyVaultSecretName {
    # The secret of a keyvault://<vault>/<secret> reference that must be in the vault $Vault; '' when the reference is empty.
    param([string]$Reference, [string]$Vault, [string]$Key)
    if (-not $Reference) { return '' }
    if ($Reference -notmatch '^keyvault://([^/]+)/(.+)$') { throw "$Key '$Reference' is not a keyvault:// reference." }
    if ($Matches[1] -ne $Vault) { throw "$Key names the vault '$($Matches[1])'; it must be the vault of the registration secret ('$Vault')." }
    return $Matches[2]
}

function ConvertTo-AzlRunnerPool {
    # One runner pool of the cicd-infra environment (linux_runner or ztp_runner) from a devops.runners[] entry and its keys.
    param([Parameter(Mandatory)][object]$Runner, [Parameter(Mandatory)][System.Collections.IDictionary]$Settings, [switch]$Ztp)
    $node = @(Get-AzlList (Get-AzlValue $Settings.Infrastructure 'devops.runners')) | Where-Object { $_ -is [System.Collections.IDictionary] -and [string]$_['name'] -eq $Runner.Name } | Select-Object -First 1
    $k = 'devops.runners[]'
    foreach ($required in 'nsg_name', 'managed_identity_name') {
        if (-not (Get-AzlValue $node $required)) { throw "devops.runners[].$required is not set for the runner '$($Runner.Name)'. Task 06 needs it." }
    }
    $pool = [ordered]@{
        enabled              = $true
        os_type              = $Runner.OsType
        purpose              = $Runner.Purpose
        name_prefix          = $Runner.Name
        count                = $Runner.Count
        compute_type         = $Runner.ComputeType
        vm_size              = $Runner.Size
        private_ip_addresses = @($Runner.PrivateIps)
        extra_labels         = @($Runner.Labels)
        nsg_name             = [string](Get-AzlValue $node 'nsg_name')
        identity_name        = [string](Get-AzlValue $node 'managed_identity_name')
        admin_username       = [string](Get-AzlRunnerSetting $node 'admin_username' "$k.admin_username")
        os_disk_type         = [string](Get-AzlRunnerSetting $node 'os_disk_type' "$k.os_disk_type")
        os_disk_caching      = [string](Get-AzlRunnerSetting $node 'os_disk_caching' "$k.os_disk_caching")
        data_disk_caching    = [string](Get-AzlRunnerSetting $node 'data_disk_caching' "$k.data_disk_caching")
        encryption_at_host   = [bool](Get-AzlRunnerSetting $node 'encryption_at_host' "$k.encryption_at_host")
        zones                = @(Get-AzlList (Get-AzlValue $node 'zones') | ForEach-Object { [string]$_ })
    }
    if ($Ztp) { $pool.data_disk_size_gb = $Runner.DataDiskGb }
    # Not set: the Terraform module takes the size and the image of the OS (default_os_disk_size_gb, default_images).
    if ($null -ne (Get-AzlValue $node 'os_disk_size_gb')) { $pool.os_disk_size_gb = [int](Get-AzlValue $node 'os_disk_size_gb') }
    $image = Get-AzlValue $node 'image'
    if ($image -is [System.Collections.IDictionary]) {
        $pool.image = [ordered]@{
            publisher = [string](Get-AzlValue $image 'publisher'); offer = [string](Get-AzlValue $image 'offer'); sku = [string](Get-AzlValue $image 'sku')
            version   = [string](Get-AzlRunnerSetting $image 'version' "$k.image.version")
        }
    }
    return $pool
}

function ConvertTo-AzlRunnerTerraformVariable {
    <#
    .SYNOPSIS
        Maps devops.runners, runner_network and runner_access to the variables of src/terraform/environments/cicd-infra.
        Holds names and IDs only: no secret. A key the file leaves out takes its registry default (Get-AzlRunnerKeyDefault), so the
        Terraform variables carry no default of a deployment.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Settings, [string]$AdminSshPublicKey = '')
    $runners = @($Settings.Runners)
    if ($runners.Count -eq 0) { throw 'devops.runners is empty. Describe the runners in infrastructure.yml, or pass -VarFile.' }
    $linux = @($runners | Where-Object { $_.OsType -eq 'linux' })
    $ztp = @($runners | Where-Object { $_.Purpose -eq 'ztp' })
    if ($linux.Count -gt 1 -or $ztp.Count -gt 1 -or @($runners | Where-Object { $_.OsType -eq 'windows' -and $_.Purpose -ne 'ztp' }).Count -gt 0) {
        throw 'Task 06 deploys one Linux general pool and at most one Windows ztp runner. Use src/terraform/modules/cicd-runner directly for more.'
    }
    if (-not $Settings.DevopsResourceGroup) { throw 'devops.resource_group is not set.' }
    $net = $Settings.RunnerNetwork
    $access = $Settings.RunnerAccess

    $secretRefs = @($runners | ForEach-Object { $_.RegistrationSecret } | Where-Object { $_ } | Select-Object -Unique)
    if ($secretRefs.Count -eq 0) { throw 'A runner needs registration_secret.' }
    $parsed = @($secretRefs | ForEach-Object {
            if ($_ -notmatch '^keyvault://([^/]+)/(.+)$') { throw "registration_secret '$_' is not a keyvault:// reference." }
            [pscustomobject]@{ Vault = $Matches[1]; Secret = $Matches[2]; Reference = $_ }
        })
    $vaults = @($parsed.Vault | Select-Object -Unique)
    if ($vaults.Count -gt 1) { throw "All runners must read their registration secret from one vault (found: $($vaults -join ', '))." }
    $secretOf = { param($r) if ($r.RegistrationSecret) { ($r.RegistrationSecret -replace '^keyvault://[^/]+/', '') } else { $parsed[0].Secret } }

    $subscriptionId = $Settings.AzureSubscriptionId
    $resourceGroups = @(Get-AzlList (Get-AzlValue $access 'resource_groups' @($Settings.AzureResourceGroup)) | Where-Object { $_ })
    [string[]]$scopes = @($resourceGroups | ForEach-Object { "/subscriptions/$subscriptionId/resourceGroups/$_" })
    $readerNames = @(Get-AzlList (Get-AzlValue $access 'key_vaults' @($Settings.KeyVaults | ForEach-Object { $_.Name })) | Where-Object { $_ -and $_ -ne $vaults[0] })

    $hub = Get-AzlValue $net 'hub_peering' @{}
    $hp = 'devops.runner_network.hub_peering'
    $hubEnabled = [bool](Get-AzlRunnerSetting $hub 'enabled' "$hp.enabled")
    $useRemoteGateways = [bool](Get-AzlRunnerSetting $hub 'use_remote_gateways' "$hp.use_remote_gateways")
    $createHubSide = [bool](Get-AzlRunnerSetting $hub 'create_hub_side' "$hp.create_hub_side")
    $hubId = [string](Get-AzlValue $hub 'hub_vnet_id')
    $hubSubscriptionId = $null
    # The peering options are those of the hub network (landing_zone.networks[]); with only hub_vnet_id the hub side allows gateway transit when the spoke uses it.
    $network = $Settings.LandingNetworks | Where-Object { $_['name'] -eq (Get-AzlValue $hub 'hub_network') } | Select-Object -First 1
    $allowForwarded = [bool](Get-AzlRunnerSetting $network 'allow_forwarded_traffic' 'landing_zone.networks[].allow_forwarded_traffic')
    $allowTransit = if ($network) { [bool](Get-AzlRunnerSetting $network 'allow_gateway_transit' 'landing_zone.networks[].allow_gateway_transit') } else { $useRemoteGateways }
    if ($hubEnabled -and -not $hubId) {
        if (-not $network) { throw 'hub_peering is enabled, but neither hub_vnet_id nor a hub_network from landing_zone.networks resolves.' }
        $hubSubscription = $Settings.Subscriptions | Where-Object { $_.Name -eq $network['subscription'] } | Select-Object -First 1
        if (-not $hubSubscription -or -not $hubSubscription.Id) { throw "The subscription '$($network['subscription'])' of the hub network has no id in landing_zone.subscriptions." }
        $hubId = "/subscriptions/$($hubSubscription.Id)/resourceGroups/$($network['resource_group'])/providers/Microsoft.Network/virtualNetworks/$($network['name'])"
    }
    if ($hubId -match '^/subscriptions/([^/]+)/') { $hubSubscriptionId = $Matches[1] }
    $spokeName = [string](Get-AzlValue $hub 'spoke_name')
    $hubName = [string](Get-AzlValue $hub 'hub_name')
    if ($hubEnabled -and (-not $spokeName -or ($createHubSide -and -not $hubName))) { throw 'hub_peering is enabled: devops.runner_network.hub_peering.spoke_name (and hub_name when create_hub_side is true) are needed.' }

    $ra = 'devops.runner_access'
    [string[]]$rbacScopes = if ([bool](Get-AzlRunnerSetting $access 'rbac_administrator' "$ra.rbac_administrator")) { $scopes } else { @() }
    [string[]]$arcScopes = if ([bool](Get-AzlRunnerSetting $access 'arc_run_command' "$ra.arc_run_command")) { $scopes } else { @() }
    $extraRoles = [ordered]@{}
    foreach ($a in @(Get-AzlList (Get-AzlValue $access 'additional_role_assignments'))) {
        if ($a -isnot [System.Collections.IDictionary]) { continue }
        $name = [string](Get-AzlValue $a 'name')
        if (-not $name -or $extraRoles.Contains($name)) { throw "devops.runner_access.additional_role_assignments[]: every entry needs a name of its own ('$name')." }
        $extraRoles[$name] = [ordered]@{ scope = [string](Get-AzlValue $a 'scope'); role_definition_name = [string](Get-AzlValue $a 'role_definition_name') }
    }
    $rn = 'devops.runner_network'
    $variables = [ordered]@{
        tenant_id             = $Settings.TenantId
        subscription_id       = $Settings.DevopsSubscriptionId
        location              = $Settings.Location
        resource_group_name   = $Settings.DevopsResourceGroup
        create_resource_group = $Settings.CreateResourceGroup
        tags                  = $Settings.Tags
        platform              = $Settings.Platform
        scm_url               = $Settings.ScmUrl
        registration_secret   = [ordered]@{
            key_vault_id   = Get-AzlVaultResourceId -Settings $Settings -Name $vaults[0]
            key_vault_name = $vaults[0]
            secret_name    = if ($linux.Count -gt 0) { & $secretOf $linux[0] } else { $parsed[0].Secret }
            ztp_secret_name = if ($ztp.Count -gt 0) { & $secretOf $ztp[0] } else { '' }
        }
        vnet_name             = [string](Get-AzlValue $net 'vnet_name')
        vnet_address_space    = @(Get-AzlList (Get-AzlValue $net 'address_space'))
        dns_servers           = @(Get-AzlList (Get-AzlValue $net 'dns_servers'))
        reachable_cidrs       = @(Get-AzlList (Get-AzlValue $net 'reachable_cidrs'))
        reachable_tcp_ports   = @(Get-AzlList (Get-AzlRunnerSetting $net 'reachable_tcp_ports' "$rn.reachable_tcp_ports") | ForEach-Object { [string]$_ })
        allow_internet_https  = [bool](Get-AzlRunnerSetting $net 'allow_internet_https' "$rn.allow_internet_https")
        allow_internet_http   = [bool](Get-AzlRunnerSetting $net 'allow_internet_http' "$rn.allow_internet_http")
        allow_icmp            = [bool](Get-AzlRunnerSetting $net 'allow_icmp' "$rn.allow_icmp")
        bmc_cidrs             = @(Get-AzlList (Get-AzlValue $net 'bmc_cidrs'))
        admin_source_cidrs    = @(Get-AzlList (Get-AzlValue $net 'admin_source_cidrs'))
        hub_peering           = [ordered]@{
            enabled                 = $hubEnabled
            hub_vnet_id             = $hubId
            use_remote_gateways     = $useRemoteGateways
            create_hub_side         = $createHubSide
            spoke_name              = $spokeName
            hub_name                = $hubName
            allow_forwarded_traffic = $allowForwarded
            allow_gateway_transit   = $allowTransit
        }
        contributor_scopes    = $scopes
        rbac_administrator_scopes = $rbacScopes
        rbac_administrator_delegable_role_ids = @(Get-AzlList (Get-AzlValue $access 'rbac_delegable_role_ids'))
        arc_machine_scopes    = $arcScopes
        key_vault_reader_ids  = @($readerNames | ForEach-Object { Get-AzlVaultResourceId -Settings $Settings -Name $_ })
        additional_role_assignments = $extraRoles
        admin_ssh_public_key  = $AdminSshPublicKey
    }
    if ($hubSubscriptionId) { $variables.hub_subscription_id = $hubSubscriptionId }
    if ($Settings.Platform -eq 'github') {
        if ($linux.Count -gt 0 -and $linux[0].Pool) { $variables.github_runner_group = $linux[0].Pool }
        if ($ztp.Count -gt 0 -and $ztp[0].Pool) { $variables.github_ztp_runner_group = $ztp[0].Pool }
    }
    if ($Settings.Platform -eq 'azure_devops') {
        # There is no default pool: the agents join the pool the file names, and the Azure DevOps pipelines take the same name.
        if ($linux.Count -gt 0 -and -not $linux[0].Pool) { throw 'devops.runners[].pool is not set for the Linux runner. Azure DevOps needs the agent pool (there is no default pool).' }
        if ($ztp.Count -gt 0 -and -not $ztp[0].Pool) { throw 'devops.runners[].pool is not set for the ztp runner. Azure DevOps needs its own agent pool (there is no default pool).' }
        if ($linux.Count -gt 0) { $variables.azure_devops_pool = $linux[0].Pool }
        if ($ztp.Count -gt 0) { $variables.azure_devops_ztp_pool = $ztp[0].Pool }
    }

    if ($linux.Count -gt 0) {
        $l = $linux[0]
        $variables.linux_runner = ConvertTo-AzlRunnerPool -Runner $l -Settings $Settings
        $variables.linux_subnet = [ordered]@{ name = $l.SubnetName; address_prefix = $l.SubnetPrefix }
    }
    else { $variables.linux_runner = [ordered]@{ enabled = $false } }
    if ($ztp.Count -gt 0) {
        $z = $ztp[0]
        $variables.ztp_runner = ConvertTo-AzlRunnerPool -Runner $z -Settings $Settings -Ztp
        $variables.ztp_subnet = [ordered]@{ name = $z.SubnetName; address_prefix = $z.SubnetPrefix }
        $zNode = @(Get-AzlList (Get-AzlValue $Settings.Infrastructure 'devops.runners')) | Where-Object { $_ -is [System.Collections.IDictionary] -and [string]$_['name'] -eq $z.Name } | Select-Object -First 1
        # Written only when the file names the secret (an empty name keeps the password in the state only).
        $adminSecret = Get-AzlKeyVaultSecretName -Reference ([string](Get-AzlValue $zNode 'windows_admin_password_secret')) -Vault $vaults[0] -Key 'devops.runners[].windows_admin_password_secret'
        if ($adminSecret) { $variables.windows_admin_password_secret_name = $adminSecret }
    }
    else { $variables.ztp_runner = [ordered]@{ enabled = $false } }
    return $variables
}

function Get-AzlTerraformBackendArgument {
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Settings)
    $state = $Settings.State
    $account = [string](Get-AzlValue $state 'storage_account')
    if (-not $account) { throw 'devops.state.storage_account is not set. Set it, pass -BackendConfigFile, or use -BackendFalse.' }
    $pairs = [ordered]@{
        resource_group_name  = [string](Get-AzlValue $state 'resource_group')
        storage_account_name = $account
        container_name       = [string](Get-AzlValue $state 'container' $script:AzlStateContainerDefault)
        key                  = [string](Get-AzlValue $state 'key' $script:AzlCicdStateKeyDefault)
        use_azuread_auth     = 'true'
    }
    if (Get-AzlValue $state 'subscription_id') { $pairs.subscription_id = [string](Get-AzlValue $state 'subscription_id') }
    return @($pairs.GetEnumerator() | ForEach-Object { "-backend-config=$($_.Key)=$($_.Value)" })
}

function Invoke-AzlCicdRunnerDeployment {
    <#
    .SYNOPSIS
        Task 06. terraform init, validate and plan for src/terraform/environments/cicd-infra; apply only with -Apply.
    .DESCRIPTION
        Without -Apply nothing in Azure changes. The plan is saved to a file and applied from that file, so what you
        reviewed is what runs. -VarFile uses a prepared terraform.tfvars (kept outside the repository) instead of
        building the variables from infrastructure.yml.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [System.Collections.IDictionary]$Settings,
        [string]$TerraformDirectory,
        [string]$VarFile = '',
        [string]$BackendConfigFile = '',
        [switch]$BackendFalse,
        [string]$WorkingDirectory = '',
        [string]$AdminSshPublicKeyPath = '',
        [switch]$NoLock,
        [string]$PlanFile = '',
        [switch]$Apply
    )
    $task = '06-deploy-runners'
    $results = [System.Collections.Generic.List[object]]::new()
    if (-not $TerraformDirectory) { $TerraformDirectory = Join-Path $PSScriptRoot '../../../src/terraform/environments/cicd-infra' }
    $TerraformDirectory = (Resolve-Path -LiteralPath $TerraformDirectory).Path
    if (-not $WorkingDirectory) { $WorkingDirectory = Join-Path ([IO.Path]::GetTempPath()) 'azl-cicd-infra' }
    if (-not (Test-Path -LiteralPath $WorkingDirectory)) { New-Item -ItemType Directory -Path $WorkingDirectory -Force | Out-Null }

    $init = @('init', '-input=false', '-no-color')
    if ($BackendFalse) { $init += '-backend=false' }
    elseif ($BackendConfigFile) { $init += "-backend-config=$((Resolve-Path -LiteralPath $BackendConfigFile).Path)" }
    else {
        if (-not $Settings) { throw 'Pass -BackendConfigFile, -BackendFalse, or -Settings with devops.state.' }
        $init += Get-AzlTerraformBackendArgument -Settings $Settings
    }

    # Apply a plan that was made and reviewed earlier (the approval job of a pipeline): no new plan is made.
    if ($PlanFile) {
        if (-not $Apply) { throw '-PlanFile applies a saved plan, so it needs -Apply.' }
        $PlanFile = (Resolve-Path -LiteralPath $PlanFile).Path
        $savedLock = Join-Path (Split-Path -Path $PlanFile -Parent) '.terraform.lock.hcl'
        # The plan was made with these provider versions; init must select the same ones.
        if (Test-Path -LiteralPath $savedLock) { Copy-Item -LiteralPath $savedLock -Destination (Join-Path $TerraformDirectory '.terraform.lock.hcl') -Force }
        Invoke-AzlNative -FilePath terraform -ArgumentList $init -WorkingDirectory $TerraformDirectory | Out-Null
        $results.Add((Format-AzlResult $task 'terraform init' $TerraformDirectory 'Done'))
        if ($PSCmdlet.ShouldProcess($PlanFile, 'terraform apply the saved plan: create the runners in Azure')) {
            Invoke-AzlNative -FilePath terraform -ArgumentList @('apply', '-input=false', '-no-color', $PlanFile) -WorkingDirectory $TerraformDirectory | Out-Null
            $results.Add((Format-AzlResult $task 'terraform apply' $PlanFile 'Done'))
        }
        else { $results.Add((Format-AzlResult $task 'terraform apply' $PlanFile 'Planned')) }
        return $results.ToArray()
    }

    if ($VarFile) {
        $VarFile = (Resolve-Path -LiteralPath $VarFile).Path
    }
    else {
        if (-not $Settings) { throw 'Pass -Settings (from infrastructure.yml) or -VarFile.' }
        $publicKey = ''
        if ($AdminSshPublicKeyPath) { $publicKey = (Get-Content -LiteralPath $AdminSshPublicKeyPath -Raw).Trim() }
        elseif ($env:AZL_RUNNER_SSH_PUBLIC_KEY) { $publicKey = $env:AZL_RUNNER_SSH_PUBLIC_KEY.Trim() }
        $variables = ConvertTo-AzlRunnerTerraformVariable -Settings $Settings -AdminSshPublicKey $publicKey
        if (@($Settings.Runners | Where-Object { $_.OsType -eq 'linux' }).Count -gt 0 -and -not $publicKey) {
            throw 'A Linux runner needs an SSH public key: pass -AdminSshPublicKeyPath or set AZL_RUNNER_SSH_PUBLIC_KEY (a public key, not a secret).'
        }
        $VarFile = Join-Path $WorkingDirectory 'cicd-infra.auto.tfvars.json'
        if ($PSCmdlet.ShouldProcess($VarFile, 'Write the Terraform variables (names and IDs, no secret)')) {
            $variables | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $VarFile -Encoding utf8
        }
        $results.Add((Format-AzlResult $task 'Terraform variables' $VarFile 'Done' 'Names and IDs only.'))
    }

    Invoke-AzlNative -FilePath terraform -ArgumentList $init -WorkingDirectory $TerraformDirectory | Out-Null
    $results.Add((Format-AzlResult $task 'terraform init' $TerraformDirectory 'Done'))

    Invoke-AzlNative -FilePath terraform -ArgumentList @('validate', '-no-color') -WorkingDirectory $TerraformDirectory | Out-Null
    $results.Add((Format-AzlResult $task 'terraform validate' $TerraformDirectory 'Done'))

    $planFile = Join-Path $WorkingDirectory 'cicd-infra.tfplan'
    $plan = @('plan', '-input=false', '-no-color', "-var-file=$VarFile", "-out=$planFile")
    if ($NoLock) { $plan += '-lock=false' }
    $planned = Invoke-AzlNative -FilePath terraform -ArgumentList $plan -WorkingDirectory $TerraformDirectory
    # Keep the provider lock file with the plan: the apply must select the same provider versions.
    $lock = Join-Path $TerraformDirectory '.terraform.lock.hcl'
    if (Test-Path -LiteralPath $lock) { Copy-Item -LiteralPath $lock -Destination (Join-Path $WorkingDirectory '.terraform.lock.hcl') -Force }
    $summary = ($planned.Output -split "`n" | Where-Object { $_ -match '^(Plan:|No changes\.)' } | Select-Object -Last 1)
    $results.Add((Format-AzlResult $task 'terraform plan' $planFile 'Done' $(if ($summary) { $summary } else { 'See the plan output.' })))

    if (-not $Apply) {
        $results.Add((Format-AzlResult $task 'terraform apply' $planFile 'Skipped' 'Plan only. Review it, then run again with -Apply.'))
    }
    elseif ($PSCmdlet.ShouldProcess($planFile, 'terraform apply: create the runners in Azure')) {
        Invoke-AzlNative -FilePath terraform -ArgumentList @('apply', '-input=false', '-no-color', $planFile) -WorkingDirectory $TerraformDirectory | Out-Null
        $results.Add((Format-AzlResult $task 'terraform apply' $planFile 'Done'))
    }
    else {
        $results.Add((Format-AzlResult $task 'terraform apply' $planFile 'Planned'))
    }
    return $results.ToArray()
}

Export-ModuleMember -Function ConvertTo-AzlCicdSetting, Get-AzlCicdPipelineInput, Get-AzlCicdSetting, Resolve-AzlCicdInput, Initialize-AzlCicdLog, Write-AzlCicdLog,
Invoke-AzlCicdBootstrap, New-AzlCicdProject, Set-AzlCicdProjectSetting, New-AzlCicdEnvironment, Set-AzlCicdVariable,
Invoke-AzlCicdRunnerDeployment, ConvertTo-AzlRunnerTerraformVariable, Get-AzlFederatedCredentialPlan, Invoke-AzlNative, Invoke-AzlRest,
Export-AzlCicdPipelineSetting, Set-AzlGitLabPipelineSchedule
