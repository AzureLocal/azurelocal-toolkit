#Requires -Version 7.0
<#
.SYNOPSIS
    Measures how long the Azure sign-in of a pipeline job stays valid, with or without the renewal of AzlPipelineSignIn.psm1. Read only.

.DESCRIPTION
    Signs in nowhere itself: the job signs in first (the platform's OIDC step). Then, once every -ReadEverySeconds for -Minutes, it reads the
    signed-in subscription (GET /subscriptions/{id}, https://learn.microsoft.com/rest/api/resources/subscriptions/get) and notes whether the read
    worked and when the access token in use expires. It changes nothing in Azure.

    With -RenewEveryMinutes above 0 it starts the renewal (Start-AzlPipelineSignInRefresh) first, as the long steps of the deployment pipelines do:
    the run then shows whether a job that runs longer than an access token lasts keeps its sign-in. With 0 nothing is renewed: the run shows when
    a sign-in that is left alone stops working.

    The result is printed, and written as a Markdown table to -SummaryFile.

    Exit codes: 0 every read worked, or the renewal was off (the run is then a measurement, and a failed read is its result); 1 a read failed
    although the renewal was on; 2 nobody is signed in.

.PARAMETER Minutes
    How long to keep reading.

.PARAMETER RenewEveryMinutes
    Minutes between two renewals of the sign-in. 0: do not renew.

.PARAMETER ReadEverySeconds
    Seconds between two reads.

.PARAMETER SummaryFile
    The Markdown file the result is appended to.

.EXAMPLE
    ./scripts/common/pipeline/Test-AzlPipelineSignIn.ps1 -Minutes 200 -RenewEveryMinutes 30
#>
[CmdletBinding()]
param(
    [ValidateRange(1, 1440)][int]$Minutes = 5,
    [ValidateRange(0, 720)][int]$RenewEveryMinutes = 30,
    [ValidateRange(5, 3600)][int]$ReadEverySeconds = 60,
    [string]$SummaryFile = ''
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path $PSScriptRoot 'AzlPipelineSignIn.psm1') -Force

$context = Get-AzContext
if (-not $context -or -not $context.Subscription) { Write-Error 'Nobody is signed in to Azure. This script does not sign in: the job signs in first.' -ErrorAction Continue; exit 2 }
$subscription = [string]$context.Subscription.Id
$source = Get-AzlPipelineIdTokenSource
Write-Information -MessageData ("Signed in as a $($context.Account.Type). ID token source of this step: $(if ($source) { $source } else { 'none' }).") -InformationAction Continue
Write-Information -MessageData ("The runner gives ACTIONS_ID_TOKEN_REQUEST_URL to this run step directly: $([bool]$env:ACTIONS_ID_TOKEN_REQUEST_URL). Handed on by the workflow (PIPELINE_OIDC_REQUEST_URL): $([bool]$env:PIPELINE_OIDC_REQUEST_URL).") -InformationAction Continue

$renewing = $false
if ($RenewEveryMinutes -gt 0) { $renewing = Start-AzlPipelineSignInRefresh -IntervalMinutes $RenewEveryMinutes -CheckSeconds ([math]::Min(60, $ReadEverySeconds)) }

function Get-TokenExpiry {
    try { return ([datetimeoffset](Get-AzAccessToken -ResourceUrl 'https://management.azure.com/' -WarningAction SilentlyContinue -ErrorAction Stop).ExpiresOn).UtcDateTime }
    catch { return $null }
}

function Get-RequestTokenExpiry {
    # GitHub Actions: the request token of the job is a JSON Web Token, and its exp claim is the time until which the job may ask for a new ID token.
    # A renewal works until then. Only that time is read; the token is not written anywhere.
    $token = [string]$env:PIPELINE_OIDC_REQUEST_TOKEN
    if (-not $token) { $token = [string]$env:ACTIONS_ID_TOKEN_REQUEST_TOKEN }
    $parts = $token.Split('.')
    if ($parts.Count -ne 3) { return $null }
    try {
        $payload = $parts[1].Replace('-', '+').Replace('_', '/')
        switch ($payload.Length % 4) { 2 { $payload += '==' } 3 { $payload += '=' } }
        $claims = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($payload)) | ConvertFrom-Json
        if ($claims.PSObject.Properties['exp']) { return [datetimeoffset]::FromUnixTimeSeconds([long]$claims.exp).UtcDateTime }
        return $null
    }
    catch { return $null }
}

$start = [datetime]::UtcNow
$deadline = $start.AddMinutes($Minutes)
$requestExpiry = Get-RequestTokenExpiry
Write-Information -MessageData ("The job may ask for a new ID token until: $(if ($requestExpiry) { $requestExpiry.ToString('yyyy-MM-dd HH:mm:ss') + ' UTC, ' + [int]($requestExpiry - $start).TotalMinutes + ' minutes from now' } else { 'unknown (the request token carries no expiry this script can read)' }).") -InformationAction Continue
$reads = [System.Collections.Generic.List[object]]::new()
while ($true) {
    $now = [datetime]::UtcNow
    $ok = $false; $detail = ''
    try {
        $response = Invoke-AzRestMethod -Method GET -Path "/subscriptions/$subscription`?api-version=2022-12-01" -ErrorAction Stop
        $ok = ([int]$response.StatusCode -eq 200)
        $detail = "HTTP $([int]$response.StatusCode)"
    }
    catch { $detail = ($_.Exception.Message -split "`r?`n")[0] }
    $expiry = Get-TokenExpiry
    $reads.Add([pscustomobject]@{ At = $now; Minute = [math]::Round(($now - $start).TotalMinutes, 1); Ok = $ok; Detail = $detail; TokenExpires = $expiry })
    Write-Information -MessageData (("{0} UTC  minute {1,6}  read {2}  ({3})  access token expires {4}" -f $now.ToString('HH:mm:ss'), $reads[-1].Minute, $(if ($ok) { 'ok' } else { 'FAILED' }), $detail, $(if ($expiry) { $expiry.ToString('HH:mm:ss') + ' UTC' } else { 'unknown' }))) -InformationAction Continue
    # With the renewal on, one failed read is the answer: do not keep the runner busy for the rest of the time.
    if (-not $ok -and $RenewEveryMinutes -gt 0) { break }
    if ([datetime]::UtcNow -ge $deadline) { break }
    Start-Sleep -Seconds ([math]::Min($ReadEverySeconds, [math]::Max(1, [int]($deadline - [datetime]::UtcNow).TotalSeconds)))
}
$renewals = @(Get-AzlPipelineSignInRenewal)
if ($renewing) { Stop-AzlPipelineSignInRefresh }

$failed = @($reads | Where-Object { -not $_.Ok })
$firstFailure = $failed | Select-Object -First 1
$expiries = @($reads | Where-Object TokenExpires | ForEach-Object { $_.TokenExpires } | Sort-Object -Unique)
$lines = [System.Collections.Generic.List[string]]::new()
$lines.Add('## Azure sign-in check (read only)')
$lines.Add('')
$lines.Add('| What | Result |')
$lines.Add('| --- | --- |')
$lines.Add("| Ran for | $([math]::Round(([datetime]::UtcNow - $start).TotalMinutes, 1)) minutes (asked: $Minutes) |")
$lines.Add("| Renewal | $(if ($RenewEveryMinutes -gt 0) { "every $RenewEveryMinutes minutes" + $(if (-not $renewing) { ' (NOT started: no ID token source in the step)' }) } else { 'off (measurement of a sign-in left alone)' }) |")
$lines.Add("| ID token source | $(if ($source) { $source } else { 'none' }) |")
$lines.Add("| Reads of the subscription | $($reads.Count), failed: $($failed.Count) |")
$lines.Add("| First failed read | $(if ($firstFailure) { "minute $($firstFailure.Minute): $($firstFailure.Detail)" } else { 'none' }) |")
$lines.Add("| Sign-in renewed | $(@($renewals | Where-Object Status -EQ 'Renewed').Count) time(s), failed $(@($renewals | Where-Object Status -EQ 'Failed').Count) time(s) |")
$lines.Add("| The job may ask for a new ID token until | $(if ($requestExpiry) { $requestExpiry.ToString('yyyy-MM-dd HH:mm:ss') + ' UTC (' + [int]($requestExpiry - $start).TotalMinutes + ' minutes after the start of this step)' } else { 'unknown' }) |")
$lines.Add("| Access token expiry times seen | $(if ($expiries.Count) { ($expiries | ForEach-Object { $_.ToString('HH:mm:ss') }) -join ', ' } else { 'unknown' }) (UTC) |")
if ($SummaryFile) { Add-Content -LiteralPath $SummaryFile -Value $lines }
$lines | ForEach-Object { Write-Information -MessageData $_ -InformationAction Continue }

# A run that was long enough for a renewal and made none proves nothing: the reads succeed for an hour on the first sign-in alone.
$renewed = @($renewals | Where-Object Status -EQ 'Renewed').Count
$notRenewed = $RenewEveryMinutes -gt 0 -and $Minutes -gt $RenewEveryMinutes -and $renewed -eq 0
if ($notRenewed) { Write-Information -MessageData "FAILED: the renewal was on and the sign-in was never renewed." -InformationAction Continue }
if ($RenewEveryMinutes -gt 0 -and ($failed.Count -gt 0 -or $notRenewed)) { exit 1 }
exit 0
