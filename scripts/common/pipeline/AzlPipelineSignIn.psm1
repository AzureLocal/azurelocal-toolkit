#Requires -Version 7.0
<#
.SYNOPSIS
    Keeps the Azure sign-in of a pipeline job valid for as long as the job runs.

.DESCRIPTION
    Why. A pipeline job signs in to Azure once, with a federated credential (OIDC): the CI/CD platform issues a short-lived ID token and Microsoft
    Entra ID exchanges it for an access token. The access token lasts about one hour, and the ID token it was exchanged for is expired by then, so
    the sign-in cannot renew itself (the azure/login action: "the access token ... is expected to have an expiration of 1 hour by default",
    https://github.com/Azure/login#readme; the error is AADSTS700024, https://learn.microsoft.com/azure/devops/pipelines/release/troubleshoot-workload-identity).
    A cluster deployment waits between 2.5 and 3 hours in one job (https://learn.microsoft.com/azure/azure-local/deploy/deployment-azure-resource-manager-template),
    and zero touch provisioning waits as long.

    What this module does. It asks the platform for a new ID token and signs in again with it, in the PowerShell process of the job step, before
    the access token runs out. The identity, the tenant and the subscription are the ones already signed in (Get-AzContext); nothing is read from
    a file and no secret is stored. Sign-in with a federated token: Connect-AzAccount -ServicePrincipal -FederatedToken
    (https://learn.microsoft.com/powershell/module/az.accounts/connect-azaccount).

    Where the new ID token comes from:
      GitHub Actions   the ID token endpoint of the job (https://docs.github.com/en/actions/reference/security/oidc#methods-for-requesting-the-oidc-token).
                       The runner gives the endpoint and its token to actions, not to run steps, so the workflow passes them to the step as
                       PIPELINE_OIDC_REQUEST_URL and PIPELINE_OIDC_REQUEST_TOKEN (the names ACTIONS_ID_TOKEN_REQUEST_URL and _TOKEN are read too).
      GitLab CI        ARM_OIDC_TOKEN, the job's ID token (id_tokens), which is valid until the job times out
                       (https://docs.gitlab.com/ci/secrets/id_token_authentication/). Written from the documentation; not run on GitLab yet.
      Azure DevOps     the OIDC request URI of the service connection (SYSTEM_OIDCREQUESTURI, AZURESUBSCRIPTION_SERVICE_CONNECTION_ID,
                       SYSTEM_ACCESSTOKEN; https://learn.microsoft.com/azure/devops/pipelines/release/troubleshoot-workload-identity).
                       Written from the documentation; not run on Azure DevOps yet.

    How a job uses it. Start-AzlPipelineSignInRefresh once, before the long script; it sets a timer in this process. PowerShell runs the timer's
    action between the statements of the running script (while it sleeps between two reads, for example), so the script is not changed and
    nothing runs at the same time as an Azure call. Where no platform token source is found (a person at a jump server) it does nothing.

    A renewal that fails is a warning, never an error: the current sign-in may still be valid, and the next check tries again.
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$script:Audience = 'api://AzureADTokenExchange'
$script:LastSignIn = [datetime]::MinValue
$script:Renewals = [System.Collections.Generic.List[object]]::new()
$script:Timer = $null
$script:WarnedNotAvailable = $false
$script:Subscription = $null
$script:MinimumIntervalMinutes = 4
$script:SourceIdentifier = 'AzlPipelineSignInRefresh'

function Write-AzlPipelineSignInLine {
    # The console, directly: the action of a timer event has no pipeline that reaches the job log.
    param([string]$Text)
    [Console]::Out.WriteLine("[azure sign-in] $([datetime]::UtcNow.ToString('HH:mm:ss')) UTC  $Text")
}

function Get-AzlPipelineIdTokenSource {
    <#
    .SYNOPSIS
        The platform that can issue a new ID token for this job: GitHub, GitLab, AzureDevOps, or an empty string when none is found.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    if (($env:PIPELINE_OIDC_REQUEST_URL -and $env:PIPELINE_OIDC_REQUEST_TOKEN) -or ($env:ACTIONS_ID_TOKEN_REQUEST_URL -and $env:ACTIONS_ID_TOKEN_REQUEST_TOKEN)) { return 'GitHub' }
    if ($env:SYSTEM_OIDCREQUESTURI -and $env:SYSTEM_ACCESSTOKEN -and $env:AZURESUBSCRIPTION_SERVICE_CONNECTION_ID) { return 'AzureDevOps' }
    if ($env:GITLAB_CI -and $env:ARM_OIDC_TOKEN) { return 'GitLab' }
    return ''
}

function Get-AzlPipelineIdToken {
    <#
    .SYNOPSIS
        A new ID token of the job for the audience api://AzureADTokenExchange, from the platform the job runs on.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][ValidateSet('GitHub', 'GitLab', 'AzureDevOps')][string]$Source)
    switch ($Source) {
        'GitHub' {
            $url = if ($env:PIPELINE_OIDC_REQUEST_URL) { $env:PIPELINE_OIDC_REQUEST_URL } else { $env:ACTIONS_ID_TOKEN_REQUEST_URL }
            $bearer = if ($env:PIPELINE_OIDC_REQUEST_TOKEN) { $env:PIPELINE_OIDC_REQUEST_TOKEN } else { $env:ACTIONS_ID_TOKEN_REQUEST_TOKEN }
            $separator = if ($url.Contains('?')) { '&' } else { '?' }
            $response = Invoke-RestMethod -Method Get -Uri ($url + $separator + 'audience=' + [uri]::EscapeDataString($script:Audience)) -Headers @{ Authorization = "Bearer $bearer"; Accept = 'application/json' }
            return [string]$response.value
        }
        'GitLab' { return [string]$env:ARM_OIDC_TOKEN }
        'AzureDevOps' {
            $uri = '{0}?api-version=7.1&serviceConnectionId={1}' -f $env:SYSTEM_OIDCREQUESTURI, $env:AZURESUBSCRIPTION_SERVICE_CONNECTION_ID
            $response = Invoke-RestMethod -Method Post -Uri $uri -Headers @{ Authorization = "Bearer $env:SYSTEM_ACCESSTOKEN" } -ContentType 'application/json' -Body '{}'
            return [string]$response.oidcToken
        }
    }
}

function Update-AzlPipelineSignIn {
    <#
    .SYNOPSIS
        Signs in to Azure again with a new ID token of the job, when the last sign-in of this process is older than the interval.

    .DESCRIPTION
        The application, tenant and subscription are those of the current Az context, which must be a service principal: a person's sign-in is
        never replaced. Status of the result: Renewed, NotDue (the interval has not passed), NotAvailable (no platform token source, or no
        service principal context) or Failed (with the message; the current sign-in is left as it is).

    .PARAMETER MinimumIntervalMinutes
        Do nothing when this process signed in less than this many minutes ago. Default 4: Az asks for the next access token at a time of its own,
        with the ID token it was given last, and a platform ID token lasts only minutes.

    .PARAMETER Force
        Sign in again now.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Changes only the Azure sign-in and a timer of this process; it changes no system.')]
    [CmdletBinding()]
    param([ValidateRange(0, 1440)][int]$MinimumIntervalMinutes = 4, [switch]$Force)
    $now = [datetime]::UtcNow
    $result = { param($status, $platform, $message) [pscustomobject]@{ Status = $status; Platform = $platform; Message = $message; At = $now } }
    if (-not $Force -and ($now - $script:LastSignIn).TotalMinutes -lt $MinimumIntervalMinutes) { return (& $result 'NotDue' '' '') }
    $source = Get-AzlPipelineIdTokenSource
    if (-not $source) { return (& $result 'NotAvailable' '' 'No CI/CD platform ID token source in this process.') }
    try {
        $context = Get-AzContext
        # A sign-in with a federated token (azure/login, and this renewal) shows as ClientAssertion in Az.Accounts, not as ServicePrincipal.
        if (-not $context -or -not $context.Account -or [string]$context.Account.Type -notin 'ServicePrincipal', 'ClientAssertion') {
            return (& $result 'NotAvailable' $source 'The Az context is not a service principal, so it is left as it is.')
        }
        $application = [string]$context.Account.Id
        $tenant = [string]$context.Tenant.Id
        $subscription = if ($script:Subscription) { $script:Subscription } elseif ($context.Subscription) { [string]$context.Subscription.Id } else { '' }
        $idToken = Get-AzlPipelineIdToken -Source $source
        if (-not $idToken) { throw "The $source ID token endpoint returned no token." }
        $connect = @{ ServicePrincipal = $true; ApplicationId = $application; Tenant = $tenant; FederatedToken = $idToken; WarningAction = 'SilentlyContinue'; ErrorAction = 'Stop' }
        if ($subscription) { $connect['Subscription'] = $subscription }
        Connect-AzAccount @connect | Out-Null
        $script:LastSignIn = $now
        $script:Renewals.Add([pscustomobject]@{ At = $now; Status = 'Renewed' })
        # The life of the ID token (never the token) goes to the log: the interval has to stay inside it.
        $life = ''
        try {
            $part = @($idToken.Split('.'))
            if ($part.Count -eq 3) {
                $body = $part[1].Replace('-', '+').Replace('_', '/')
                $claims = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($body.PadRight($body.Length + (4 - $body.Length % 4) % 4, '='))) | ConvertFrom-Json
                $life = " The ID token lasts $([math]::Round(($claims.exp - $claims.iat) / 60)) minutes."
            }
        }
        catch { $life = '' }
        Write-AzlPipelineSignInLine "renewed on $source (number $(@($script:Renewals | Where-Object Status -EQ 'Renewed').Count) in this step).$life"
        return (& $result 'Renewed' $source '')
    }
    catch {
        # Tried now: the next check waits a fifth of the interval, not the whole of it.
        $script:LastSignIn = $now.AddMinutes( - [math]::Floor($MinimumIntervalMinutes * 0.8))
        $script:Renewals.Add([pscustomobject]@{ At = $now; Status = 'Failed' })
        Write-AzlPipelineSignInLine "WARNING: the renewal on $source failed: $($_.Exception.Message) The current sign-in is kept; the next check tries again."
        return (& $result 'Failed' $source $_.Exception.Message)
    }
}

function Start-AzlPipelineSignInRefresh {
    <#
    .SYNOPSIS
        From now on, this PowerShell process signs in to Azure again every -IntervalMinutes, until Stop-AzlPipelineSignInRefresh or the end of the process.

    .DESCRIPTION
        Call it once in a job step, after the platform's sign-in step and before the long script. It takes the moment of the call as the time of
        the last sign-in. Where no platform ID token source is found it says so and does nothing, so the same step works at a jump server.

    .PARAMETER IntervalMinutes
        Minutes between two sign-ins. Default 4, which is inside the life of a platform ID token.

    .PARAMETER CheckSeconds
        How often the timer looks whether a sign-in is due. Default 60.

    .OUTPUTS
        $true when the timer runs, $false when there is nothing to renew.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Changes only the Azure sign-in and a timer of this process; it changes no system.')]
    [CmdletBinding()]
    [OutputType([bool])]
    param([ValidateRange(1, 1440)][int]$IntervalMinutes = 4, [ValidateRange(1, 3600)][int]$CheckSeconds = 60)
    Stop-AzlPipelineSignInRefresh -Quiet
    $source = Get-AzlPipelineIdTokenSource
    if (-not $source) {
        Write-AzlPipelineSignInLine 'no CI/CD platform ID token source in this step: the sign-in is not renewed (this is normal outside a pipeline).'
        return $false
    }
    $script:MinimumIntervalMinutes = $IntervalMinutes
    $script:LastSignIn = [datetime]::UtcNow
    $script:Renewals.Clear()
    $script:WarnedNotAvailable = $false
    try { $context = Get-AzContext; if ($context -and $context.Subscription) { $script:Subscription = [string]$context.Subscription.Id } } catch { $script:Subscription = $null }
    $timer = [System.Timers.Timer]::new($CheckSeconds * 1000)
    $timer.AutoReset = $true
    $module = $ExecutionContext.SessionState.Module
    $null = Register-ObjectEvent -InputObject $timer -EventName Elapsed -SourceIdentifier $script:SourceIdentifier -MessageData $module -Action {
        try {
            & $Event.MessageData {
                $due = Update-AzlPipelineSignIn -MinimumIntervalMinutes $script:MinimumIntervalMinutes
                # Never silent: a renewal that cannot be made is written once, so that a long step does not look renewed when it is not.
                if ($due.Status -eq 'NotAvailable' -and -not $script:WarnedNotAvailable) { $script:WarnedNotAvailable = $true; Write-AzlPipelineSignInLine "WARNING: the sign-in is NOT renewed: $($due.Message)" }
            }
        }
        catch { [Console]::Out.WriteLine("[azure sign-in] WARNING: $($_.Exception.Message)") }
    }
    $timer.Start()
    $script:Timer = $timer
    Write-AzlPipelineSignInLine "the sign-in of this step is renewed every $IntervalMinutes minutes on $source."
    return $true
}

function Stop-AzlPipelineSignInRefresh {
    <#
    .SYNOPSIS
        Stops the timer of Start-AzlPipelineSignInRefresh and says how often the sign-in was renewed.
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Changes only the Azure sign-in and a timer of this process; it changes no system.')]
    [CmdletBinding()]
    param([switch]$Quiet)
    if ($script:Timer) {
        $script:Timer.Stop()
        Unregister-Event -SourceIdentifier $script:SourceIdentifier -ErrorAction SilentlyContinue
        Remove-Job -Name $script:SourceIdentifier -Force -ErrorAction SilentlyContinue
        $script:Timer.Dispose()
        $script:Timer = $null
        if (-not $Quiet) {
            $renewed = @($script:Renewals | Where-Object Status -EQ 'Renewed').Count
            $failed = @($script:Renewals | Where-Object Status -EQ 'Failed').Count
            Write-AzlPipelineSignInLine "stopped. Renewed $renewed time(s), failed $failed time(s)."
        }
    }
}

function Get-AzlPipelineSignInRenewal {
    <#
    .SYNOPSIS
        The renewals this process made since Start-AzlPipelineSignInRefresh: At (UTC) and Status (Renewed or Failed).
    #>
    [CmdletBinding()]
    param()
    return @($script:Renewals)
}

Export-ModuleMember -Function Get-AzlPipelineIdTokenSource, Update-AzlPipelineSignIn, Start-AzlPipelineSignInRefresh, Stop-AzlPipelineSignInRefresh, Get-AzlPipelineSignInRenewal
