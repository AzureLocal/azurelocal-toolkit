#Requires -Version 5.1
<#
.SYNOPSIS
    Bootstrap for a Windows GitHub Actions runner deployed by Azure CLI or Azure PowerShell (not the Terraform module).

.DESCRIPTION
    The Windows twin of Install-PipelineRunner.ps1 (which is Linux-only), adapted from the cicd-runner Terraform module's
    bootstrap-windows.ps1.tftpl. Run by Azure Run Command (as SYSTEM) or signed in as an administrator; it starts in
    Windows PowerShell 5.1 and installs PowerShell 7 itself.

    Steps (each idempotent, skipped when its state file exists):

      1. Tooling: Git, PowerShell 7, Azure CLI, the Az modules, powershell-yaml, Pester, Bicep, Terraform.
      2. Runner registration, only when -Register is given: the GitHub Actions runner archive (pinned version, checksum),
         the registration credential read from Key Vault with the VM's user-assigned managed identity (IMDS token, then
         the Key Vault REST API; the value is held in memory only, never written to disk or the log), the PAT exchanged
         for a one-hour registration token, config.cmd --unattended --runasservice.

    Without -Register only the tooling is installed: deploy the VM first, create the vault secret and the repository
    decision later, then re-run with -Register. Safe to run again: it skips what is done.

    NO SECRET IS IN THIS FILE and none is written to disk. Log: <Base>\logs\bootstrap.log. State: <Base>\state.

.PARAMETER Base
    Root folder of the runner install. Default: azl-runner on the system drive.

.PARAMETER GitHubRepository
    With -Register: the repository (owner/name) or organization the runner registers with, from ScmUrl.

.PARAMETER ScmUrl
    With -Register: the full https URL of the repository or organization (https://github.com/<owner>/<name>).

.PARAMETER Labels
    Comma-separated runner labels. Default: azl,windows.

.PARAMETER VaultName
    With -Register: the Key Vault holding the registration credential.

.PARAMETER SecretName
    With -Register: the name of the vault secret holding a GitHub PAT (or GitHub App token) with the runner registration scope.

.PARAMETER IdentityClientId
    The client ID of the VM's user-assigned managed identity (required when the VM carries more than one identity).

.PARAMETER RunnerVersion
    The pinned GitHub Actions runner release, for example 2.329.0. Required with -Register.

.PARAMETER RunnerSha256
    The SHA-256 of actions-runner-win-x64-<version>.zip. Required with -Register; the bootstrap refuses to run without it.

.PARAMETER AzPsVersion
    Optional pin of the Az PowerShell module version. Default: latest.

.PARAMETER TerraformVersion
    Optional pin of the Terraform version. Default: 1.7.2.

.PARAMETER Register
    Register the runner with GitHub. Without it only the tooling is installed.

.EXAMPLE
    .\Install-PipelineRunnerWindows.ps1
    Installs the tooling only.

.EXAMPLE
    .\Install-PipelineRunnerWindows.ps1 -Register -ScmUrl https://github.com/owner/repo -VaultName kv-iic-mgmt-01 -SecretName github-runner-registration-credential -IdentityClientId 00000000-0000-0000-0000-000000000000 -RunnerVersion 2.329.0 -RunnerSha256 <hash>
    Installs the tooling (if missing) and registers the runner.

.NOTES
    Exit codes: 0 done (or already done); 1 a step failed (the log says which); 2 bad input. Author: Azure Local Cloud.
#>
[CmdletBinding()]
param(
    [string]$Base = (Join-Path $env:SystemDrive 'azl-runner'),
    [string]$GitHubRepository = '',
    [string]$ScmUrl = '',
    [string]$Labels = 'azl,windows',
    [string]$VaultName = '',
    [string]$SecretName = 'github-runner-registration-credential',
    [string]$IdentityClientId = '',
    [string]$RunnerVersion = '',
    [string]$RunnerSha256 = '',
    [string]$AzPsVersion = '',
    [string]$TerraformVersion = '1.7.2',
    [switch]$Register
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$State = Join-Path $Base 'state'
$Logs = Join-Path $Base 'logs'
foreach ($d in @($Base, $State, $Logs, (Join-Path $Base 'work'), (Join-Path $Base 'downloads'))) {
    if (-not (Test-Path -LiteralPath $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
}
Start-Transcript -Path (Join-Path $Logs 'bootstrap.log') -Append | Out-Null

function Write-Step([string]$Message) { Write-Host ("[{0:u}] {1}" -f (Get-Date), $Message) }

function Get-Download([string]$Url, [string]$Path, [string]$Sha256 = '') {
    Invoke-WebRequest -UseBasicParsing -Uri $Url -OutFile $Path
    if ($Sha256) {
        $actual = (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash
        if ($actual -ne $Sha256.ToUpper()) { throw "Checksum mismatch for $Url" }
    }
}

function Add-MachinePath([string]$Directory) {
    $current = [Environment]::GetEnvironmentVariable('Path', 'Machine')
    if (($current -split ';') -notcontains $Directory) {
        [Environment]::SetEnvironmentVariable('Path', ($current.TrimEnd(';') + ';' + $Directory), 'Machine')
    }
    if (($env:Path -split ';') -notcontains $Directory) { $env:Path = $env:Path + ';' + $Directory }
}

function Get-LatestGitHubAsset([string]$Repository, [string]$Pattern) {
    $release = Invoke-RestMethod -UseBasicParsing -Uri "https://api.github.com/repos/$Repository/releases/latest" -Headers @{ 'User-Agent' = 'azl-runner-bootstrap' }
    $asset = $release.assets | Where-Object { $_.name -match $Pattern } | Select-Object -First 1
    if (-not $asset) { throw "No asset matching $Pattern in $Repository" }
    return $asset.browser_download_url
}

try {
    if ($Register) {
        if (-not $ScmUrl) { throw '-Register needs -ScmUrl (https://github.com/<owner>/<name> or the organization URL).' }
        if (-not $VaultName) { throw '-Register needs -VaultName.' }
        if (-not $RunnerVersion -or -not $RunnerSha256) { throw '-Register needs -RunnerVersion and -RunnerSha256 (the pinned release and its checksum).' }
    }

    # ---- 1. Tooling
    if (-not (Test-Path (Join-Path $State 'tooling.done'))) {
        $dl = Join-Path $Base 'downloads'

        Write-Step 'Installing Git'
        $gitUrl = Get-LatestGitHubAsset 'git-for-windows/git' '^Git-.*-64-bit\.exe$'
        Get-Download $gitUrl (Join-Path $dl 'git.exe')
        Start-Process -FilePath (Join-Path $dl 'git.exe') -ArgumentList '/VERYSILENT', '/NORESTART', '/SUPPRESSMSGBOXES' -Wait
        Add-MachinePath 'C:\Program Files\Git\cmd'

        Write-Step 'Installing PowerShell 7'
        $pwshUrl = Get-LatestGitHubAsset 'PowerShell/PowerShell' '^PowerShell-7\.[0-9.]+-win-x64\.msi$'
        Get-Download $pwshUrl (Join-Path $dl 'pwsh.msi')
        Start-Process -FilePath msiexec.exe -ArgumentList '/i', (Join-Path $dl 'pwsh.msi'), '/qn', '/norestart', 'ADD_PATH=1', 'REGISTER_MANIFEST=1' -Wait
        Add-MachinePath 'C:\Program Files\PowerShell\7'

        Write-Step 'Installing Azure CLI'
        Get-Download 'https://aka.ms/installazurecliwindowsx64' (Join-Path $dl 'azure-cli.msi')
        Start-Process -FilePath msiexec.exe -ArgumentList '/i', (Join-Path $dl 'azure-cli.msi'), '/qn', '/norestart' -Wait
        Add-MachinePath 'C:\Program Files\Microsoft SDKs\Azure\CLI2\wbin'

        Write-Step 'Installing the Az modules, powershell-yaml and Pester in PowerShell 7'
        $azVersionArg = ''
        if ($AzPsVersion) { $azVersionArg = "-Version '$AzPsVersion'" }
        $pwsh = 'C:\Program Files\PowerShell\7\pwsh.exe'
        & $pwsh -NoProfile -NonInteractive -Command "Set-PSResourceRepository -Name PSGallery -Trusted; Install-PSResource -Name Az $azVersionArg -Scope AllUsers -TrustRepository; Install-PSResource -Name powershell-yaml -Scope AllUsers -TrustRepository; Install-PSResource -Name Pester -Scope AllUsers -TrustRepository"
        if ($LASTEXITCODE -ne 0) { throw 'Installing the PowerShell modules failed' }

        Write-Step 'Installing Bicep'
        $bicepDir = 'C:\Program Files\Bicep'
        New-Item -ItemType Directory -Path $bicepDir -Force | Out-Null
        Get-Download 'https://github.com/Azure/bicep/releases/latest/download/bicep-win-x64.exe' (Join-Path $bicepDir 'bicep.exe')
        Add-MachinePath $bicepDir
        [Environment]::SetEnvironmentVariable('AZURE_BICEP_USE_BINARY_FROM_PATH', 'true', 'Machine')

        Write-Step "Installing Terraform $TerraformVersion"
        $tfDir = 'C:\Program Files\Terraform'
        New-Item -ItemType Directory -Path $tfDir -Force | Out-Null
        # The archive is checked against the SHA256SUMS file HashiCorp publishes with the release (https://developer.hashicorp.com/terraform/install).
        $tfBase = "https://releases.hashicorp.com/terraform/$TerraformVersion"
        $tfArchive = "terraform_$($TerraformVersion)_windows_amd64.zip"
        $tfSums = Join-Path $dl 'terraform_SHA256SUMS'
        Get-Download "$tfBase/terraform_$($TerraformVersion)_SHA256SUMS" $tfSums
        $tfLine = Get-Content -LiteralPath $tfSums | Where-Object { $_ -match "^[0-9a-f]{64}\s+\*?$([regex]::Escape($tfArchive))$" } | Select-Object -First 1
        if (-not $tfLine) { throw "SHA256SUMS of Terraform $TerraformVersion has no line for $tfArchive" }
        Get-Download "$tfBase/$tfArchive" (Join-Path $dl 'terraform.zip') $tfLine.Substring(0, 64)
        Expand-Archive -LiteralPath (Join-Path $dl 'terraform.zip') -DestinationPath $tfDir -Force
        Add-MachinePath $tfDir

        New-Item -ItemType File -Path (Join-Path $State 'tooling.done') -Force | Out-Null
    } else {
        Write-Step 'Tooling already installed'
    }

    # ---- 2. Registration
    if (-not $Register) { Write-Step 'Done (tooling only; re-run with -Register when the repository and the vault secret exist)'; exit 0 }
    if (Test-Path (Join-Path $State 'registered')) { Write-Step 'Runner already registered'; exit 0 }

    Write-Step "Reading the registration credential from Key Vault $VaultName"
    $tokenUri = 'http://169.254.169.254/metadata/identity/oauth2/token?api-version=2018-02-01&resource=https%3A%2F%2Fvault.azure.net' + $(if ($IdentityClientId) { '&client_id=' + $IdentityClientId } else { '' })
    $accessToken = (Invoke-RestMethod -UseBasicParsing -Headers @{ Metadata = 'true' } -Uri $tokenUri).access_token
    if (-not $accessToken) { throw 'No managed identity token' }
    $secretUri = "https://$VaultName.vault.azure.net/secrets/$($SecretName)?api-version=7.4"
    $secret = (Invoke-RestMethod -UseBasicParsing -Headers @{ Authorization = "Bearer $accessToken" } -Uri $secretUri).value
    if (-not $secret) { throw 'The registration secret is empty' }

    $labelList = @($Labels -split ',' | Where-Object { $_ })

    Write-Step "Downloading the GitHub Actions runner $RunnerVersion"
    $runnerDir = Join-Path $Base 'actions-runner'
    if (-not (Test-Path $runnerDir)) {
        New-Item -ItemType Directory -Path $runnerDir -Force | Out-Null
        $zip = Join-Path $Base 'downloads\actions-runner.zip'
        Get-Download "https://github.com/actions/runner/releases/download/v$RunnerVersion/actions-runner-win-x64-$RunnerVersion.zip" $zip $RunnerSha256
        Expand-Archive -LiteralPath $zip -DestinationPath $runnerDir -Force
    }

    Write-Step 'Exchanging the PAT for a registration token'
    $uri = [Uri]$ScmUrl
    $segments = @($uri.AbsolutePath.Trim('/') -split '/')
    $api = if ($uri.Host -eq 'github.com') { 'https://api.github.com' } else { "https://$($uri.Host)/api/v3" }
    $scope = if ($segments.Count -ge 2) { "repos/$($segments[0])/$($segments[1])" } else { "orgs/$($segments[0])" }
    $registration = (Invoke-RestMethod -UseBasicParsing -Method Post -Uri "$api/$scope/actions/runners/registration-token" -Headers @{ Authorization = "Bearer $secret"; Accept = 'application/vnd.github+json'; 'User-Agent' = 'azl-runner-bootstrap' }).token
    if (-not $registration) { throw 'No GitHub registration token' }

    Write-Step 'Registering the runner as a service'
    $arguments = @('--unattended', '--replace', '--url', $ScmUrl, '--token', $registration, '--name', $env:COMPUTERNAME,
        '--labels', ($labelList -join ','), '--work', (Join-Path $Base 'work'), '--runasservice')
    Push-Location $runnerDir
    try { & .\config.cmd @arguments; if ($LASTEXITCODE -ne 0) { throw 'config.cmd failed' } } finally { Pop-Location }
    New-Item -ItemType File -Path (Join-Path $State 'registered') -Force | Out-Null
    Write-Step 'Runner registered'
    exit 0
} catch {
    Write-Step ("FAILED: " + $_.Exception.Message)
    exit 1
} finally {
    Stop-Transcript | Out-Null
}