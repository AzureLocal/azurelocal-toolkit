#Requires -Version 7.0
param(
    [Parameter(Mandatory = $false)]
    [string] $ConfigB64
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

<#
Based on Microsoft Learn:
https://learn.microsoft.com/powershell/scripting/install/install-ubuntu
https://learn.microsoft.com/powershell/azure/install-azps-linux
https://learn.microsoft.com/cli/azure/install-azure-cli-linux
https://learn.microsoft.com/entra/identity/managed-identities-azure-resources/how-to-use-vm-token
https://learn.microsoft.com/rest/api/keyvault/secrets/get-secret/get-secret
https://learn.microsoft.com/azure/developer/terraform/install-configure
https://learn.microsoft.com/azure/developer/ansible/install-on-linux-vm

The GitHub steps follow GitHub's self-hosted runner documentation:
https://docs.github.com/actions/hosting-your-own-runners
There is no Microsoft Learn page for those steps.

The param block precedes executable statements so this file works both with
pwsh -File and when dot-sourced by tests.
#>

function ConvertFrom-RunnerConfig {
    <#
    .SYNOPSIS
    Decodes and validates runner configuration.
    .DESCRIPTION
    Rejects missing keys and malformed identifiers, versions, labels, or hashes.
    .NOTES
    Configuration supplies the managed identity described at
    https://learn.microsoft.com/entra/identity/managed-identities-azure-resources/how-to-use-vm-token
    #>
    param([Parameter(Mandatory)][string] $EncodedConfig)

    try {
        $json = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($EncodedConfig))
        $config = ConvertFrom-Json -InputObject $json -Depth 20
    }
    catch {
        throw 'ConfigB64 must contain a base64-encoded JSON object.'
    }
    finally {
        $json = $null
    }

    if ($config -isnot [pscustomobject]) {
        throw 'Runner configuration must be a JSON object.'
    }

    $required = @(
        'admin_username', 'federated_repository', 'key_vault_id',
        'managed_identity_client', 'registration_secret_name', 'runner_labels',
        'runner_version', 'runner_sha256', 'terraform_version',
        'ansible_core_version', 'azure_collection_version', 'az_module_version',
        'powershell_yaml_version'
    )
    foreach ($key in $required) {
        if ($config.PSObject.Properties.Name -notcontains $key -or $null -eq $config.$key) {
            throw "Missing required runner configuration key: $key"
        }
    }

    foreach ($key in $required | Where-Object { $_ -ne 'runner_labels' }) {
        if ($config.$key -isnot [string] -or [string]::IsNullOrWhiteSpace($config.$key)) {
            throw "Runner configuration key $key must be a nonempty string."
        }
    }

    if ($config.admin_username -cnotmatch '^[a-z_][a-z0-9_-]*[$]?$') {
        throw 'Invalid admin_username.'
    }
    if ($config.federated_repository -cnotmatch '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$') {
        throw 'Invalid federated_repository; expected owner/name.'
    }
    if ($config.key_vault_id -notmatch '^/subscriptions/[0-9a-f-]{36}/resourceGroups/[^/]+/providers/Microsoft\.KeyVault/vaults/[a-z0-9-]+$') {
        throw 'Invalid Key Vault ARM ID.'
    }
    $subscriptionId = ($config.key_vault_id -split '/')[2]
    $parsedGuid = [guid]::Empty
    if (-not [guid]::TryParse($subscriptionId, [ref] $parsedGuid) -or
        -not [guid]::TryParse($config.managed_identity_client, [ref] $parsedGuid)) {
        throw 'The subscription and managed identity client IDs must be GUIDs.'
    }
    if ($config.registration_secret_name -cnotmatch '^[A-Za-z0-9-]+$') {
        throw 'Invalid registration_secret_name.'
    }
    if ($config.runner_sha256 -cnotmatch '^[0-9a-fA-F]{64}$') {
        throw 'runner_sha256 must contain exactly 64 hexadecimal characters.'
    }

    foreach ($key in @(
        'runner_version', 'terraform_version', 'ansible_core_version',
        'azure_collection_version', 'az_module_version', 'powershell_yaml_version'
    )) {
        if ($config.$key -cnotmatch '^[0-9]+\.[0-9]+\.[0-9]+$') {
            throw "$key must have an x.y.z version."
        }
    }

    if ($config.runner_labels -isnot [array]) {
        throw 'runner_labels must be an array of strings.'
    }
    foreach ($label in $config.runner_labels) {
        if ($label -isnot [string] -or $label -cnotmatch '^[A-Za-z0-9._-]+$') {
            throw 'Each runner label must be a nonempty string without commas or spaces.'
        }
    }

    if ($config.PSObject.Properties.Name -notcontains 'runner_directory') {
        $config | Add-Member -NotePropertyName runner_directory -NotePropertyValue '/opt/azl-runner'
    }
    if ($config.runner_directory -isnot [string] -or
        $config.runner_directory -cnotmatch '^/[^\r\n]*$' -or
        $config.runner_directory -match '/\.\.(/|$)') {
        throw 'runner_directory must be an absolute Linux path.'
    }

    return $config
}

function Assert-RunnerPrerequisite {
    <#
    .SYNOPSIS
    Checks the supported host and privileges.
    .DESCRIPTION
    Requires root, Ubuntu 24.04, and PowerShell 7 or newer.
    .NOTES
    https://learn.microsoft.com/powershell/scripting/install/install-ubuntu
    #>
    if (-not $IsLinux -or $PSVersionTable.PSVersion.Major -lt 7) {
        throw 'PowerShell 7 or newer on Linux is required.'
    }
    if ((& id -u) -ne '0') {
        throw 'Run this bootstrap as root (use sudo for an operator invocation).'
    }
    $release = Get-Content -Path '/etc/os-release' -Raw
    if ($release -notmatch '(?m)^ID="?ubuntu"?$' -or
        $release -notmatch '(?m)^VERSION_ID="?24\.04"?$') {
        throw 'Ubuntu 24.04 is required.'
    }
}

function Install-AzureCli {
    <#
    .SYNOPSIS
    Installs Azure CLI from Microsoft's Ubuntu apt repository.
    .DESCRIPTION
    Uses the Microsoft signing key and the host's Ubuntu release codename;
    skips installation when az is already available.
    .NOTES
    https://learn.microsoft.com/cli/azure/install-azure-cli-linux
    #>
    if (Get-Command az -ErrorAction SilentlyContinue) { return }

    & apt-get update
    if ($LASTEXITCODE -ne 0) { throw 'apt update failed.' }
    & apt-get install -y ca-certificates curl gnupg
    if ($LASTEXITCODE -ne 0) { throw 'Installing Azure CLI apt prerequisites failed.' }

    $release = Get-Content -Path '/etc/os-release' -Raw
    if ($release -notmatch '(?m)^VERSION_CODENAME="?([a-z]+)"?$') {
        throw 'Cannot determine the Ubuntu apt release codename.'
    }
    $codename = $Matches[1]
    $keyFile = Join-Path ([IO.Path]::GetTempPath()) ("azl-ms-key-{0}" -f [guid]::NewGuid().ToString('N'))
    try {
        New-Item -Path '/etc/apt/keyrings' -ItemType Directory -Force | Out-Null
        Invoke-WebRequest -Uri 'https://packages.microsoft.com/keys/microsoft.asc' -OutFile $keyFile
        & gpg --batch --yes --dearmor --output /etc/apt/keyrings/microsoft.gpg $keyFile
        if ($LASTEXITCODE -ne 0) { throw 'Importing the Microsoft apt signing key failed.' }
        & chmod 0644 /etc/apt/keyrings/microsoft.gpg
        if ($LASTEXITCODE -ne 0) { throw 'Setting the Microsoft apt key permissions failed.' }

        $source = @(
            'Types: deb'
            'URIs: https://packages.microsoft.com/repos/azure-cli/'
            "Suites: $codename"
            'Components: main'
            'Architectures: amd64'
            'Signed-By: /etc/apt/keyrings/microsoft.gpg'
        ) -join "`n"
        Set-Content -Path '/etc/apt/sources.list.d/azure-cli.sources' -Value $source
        & apt-get update
        if ($LASTEXITCODE -ne 0) { throw 'Updating the Azure CLI apt repository failed.' }
        & apt-get install -y azure-cli
        if ($LASTEXITCODE -ne 0) { throw 'Installing Azure CLI failed.' }
    }
    finally {
        Remove-Item -Path $keyFile -Force -ErrorAction SilentlyContinue
    }
}

function Install-AzModule {
    <#
    .SYNOPSIS
    Installs the pinned Az PowerShell module for all users.
    .DESCRIPTION
    Skips installation if the requested module version is available.
    .NOTES
    https://learn.microsoft.com/powershell/azure/install-azps-linux
    #>
    param([Parameter(Mandatory)] $Config)

    $installed = Get-Module -ListAvailable -Name Az |
        Where-Object { $_.Version.ToString() -eq $Config.az_module_version }
    if ($installed) { return }

    if (Get-Command Install-PSResource -ErrorAction SilentlyContinue) {
        Install-PSResource -Name Az -Version $Config.az_module_version -Scope AllUsers -TrustRepository -Quiet
    }
    else {
        Install-Module -Name Az -RequiredVersion $Config.az_module_version `
            -Scope AllUsers -Repository PSGallery -Force -AllowClobber
    }
}

function Install-PowerShellYaml {
    <#
    .SYNOPSIS
    Installs the pinned powershell-yaml module for all users.
    .DESCRIPTION
    Skips installation if the requested module version is available.
    .NOTES
    Uses the module installation approach described at
    https://learn.microsoft.com/powershell/azure/install-azps-linux
    #>
    param([Parameter(Mandatory)] $Config)

    $installed = Get-Module -ListAvailable -Name powershell-yaml |
        Where-Object { $_.Version.ToString() -eq $Config.powershell_yaml_version }
    if ($installed) { return }

    if (Get-Command Install-PSResource -ErrorAction SilentlyContinue) {
        Install-PSResource -Name powershell-yaml -Version $Config.powershell_yaml_version `
            -Scope AllUsers -TrustRepository -Quiet
    }
    else {
        Install-Module -Name powershell-yaml -RequiredVersion $Config.powershell_yaml_version `
            -Scope AllUsers -Repository PSGallery -Force
    }
}

function Install-Terraform {
    <#
    .SYNOPSIS
    Installs a checksum-verified, pinned Terraform binary.
    .DESCRIPTION
    Downloads the release archive and its SHA256SUMS file, verifies the archive,
    and installs Terraform to /usr/local/bin.
    .NOTES
    https://learn.microsoft.com/azure/developer/terraform/install-configure
    #>
    param([Parameter(Mandatory)] $Config)

    $destination = '/usr/local/bin/terraform'
    if (Test-Path -Path $destination) {
        $versionJson = & $destination version -json | ConvertFrom-Json
        if ($LASTEXITCODE -eq 0 -and
            $versionJson.terraform_version -eq $Config.terraform_version) {
            return
        }
    }

    $version = $Config.terraform_version
    $archiveName = "terraform_${version}_linux_amd64.zip"
    $baseUri = "https://releases.hashicorp.com/terraform/$version"
    $tempDirectory = Join-Path ([IO.Path]::GetTempPath()) ("azl-terraform-{0}" -f [guid]::NewGuid().ToString('N'))
    New-Item -Path $tempDirectory -ItemType Directory -ErrorAction Stop | Out-Null
    try {
        $archive = Join-Path $tempDirectory $archiveName
        $sums = Join-Path $tempDirectory "terraform_${version}_SHA256SUMS"
        Invoke-WebRequest -Uri "$baseUri/$archiveName" -OutFile $archive
        Invoke-WebRequest -Uri "$baseUri/terraform_${version}_SHA256SUMS" -OutFile $sums

        $escapedName = [regex]::Escape($archiveName)
        $sumText = Get-Content -Path $sums -Raw
        if ($sumText -notmatch "(?im)^([0-9a-f]{64})[ `t]+\*?$escapedName[ `t]*$") {
            throw 'Terraform archive checksum is absent from SHA256SUMS.'
        }
        $expectedHash = $Matches[1]
        $actualHash = (Get-FileHash -Path $archive -Algorithm SHA256).Hash
        if ($actualHash -ine $expectedHash) {
            throw 'Terraform archive checksum does not match SHA256SUMS.'
        }

        Expand-Archive -Path $archive -DestinationPath $tempDirectory -Force
        & install -m 0755 (Join-Path $tempDirectory 'terraform') $destination
        if ($LASTEXITCODE -ne 0) { throw 'Installing the Terraform binary failed.' }
    }
    finally {
        Remove-Item -Path $tempDirectory -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Install-AnsibleTooling {
    <#
    .SYNOPSIS
    Installs pinned Ansible tooling in a dedicated virtual environment.
    .DESCRIPTION
    Installs ansible-core and azure.azcollection only when their requested
    versions are not already present.
    .NOTES
    https://learn.microsoft.com/azure/developer/ansible/install-on-linux-vm
    #>
    param([Parameter(Mandatory)] $Config)

    $venv = '/opt/azl-runner/ansible-venv'
    $python = Join-Path $venv 'bin/python'
    $galaxy = Join-Path $venv 'bin/ansible-galaxy'
    $collectionPath = Join-Path $venv 'collections'

    if (-not (Test-Path -Path $python)) {
        & apt-get update
        if ($LASTEXITCODE -ne 0) { throw 'apt update for Ansible failed.' }
        & apt-get install -y python3-venv python3-pip
        if ($LASTEXITCODE -ne 0) { throw 'Installing Python venv prerequisites failed.' }
        New-Item -Path (Split-Path -Parent $venv) -ItemType Directory -Force | Out-Null
        & python3 -m venv $venv
        if ($LASTEXITCODE -ne 0) { throw 'Creating the Ansible virtual environment failed.' }
    }

    $packageDetails = & $python -m pip show ansible-core 2>$null
    if ($LASTEXITCODE -ne 0 -or
        ($packageDetails -join "`n") -notmatch "(?m)^Version: $([regex]::Escape($Config.ansible_core_version))$") {
        & $python -m pip install "ansible-core==$($Config.ansible_core_version)"
        if ($LASTEXITCODE -ne 0) { throw 'Installing ansible-core failed.' }
    }

    $collectionDetails = & $galaxy collection list azure.azcollection -p $collectionPath 2>$null
    if ($LASTEXITCODE -ne 0 -or
        ($collectionDetails -join "`n") -notmatch "(?m)^azure\.azcollection\s+$([regex]::Escape($Config.azure_collection_version))\s*$") {
        & $galaxy collection install "azure.azcollection:==$($Config.azure_collection_version)" `
            -p $collectionPath --force
        if ($LASTEXITCODE -ne 0) { throw 'Installing azure.azcollection failed.' }
    }
}

function Get-RegistrationCredential {
    <#
    .SYNOPSIS
    Retrieves the GitHub registration credential from Key Vault using the UAMI.
    .DESCRIPTION
    Requests a vault-scoped IMDS token for the configured client ID, then reads
    the configured secret through the Key Vault REST API.
    .NOTES
    https://learn.microsoft.com/entra/identity/managed-identities-azure-resources/how-to-use-vm-token
    https://learn.microsoft.com/rest/api/keyvault/secrets/get-secret/get-secret
    #>
    param([Parameter(Mandatory)] $Config)

    $accessToken = $null
    $headers = $null
    $response = $null
    try {
        $client = [uri]::EscapeDataString($Config.managed_identity_client)
        $resource = [uri]::EscapeDataString('https://vault.azure.net')
        $imdsUri = "http://169.254.169.254/metadata/identity/oauth2/token?api-version=2018-02-01&resource=$resource&client_id=$client"
        $identityResponse = Invoke-RestMethod -Method Get -Uri $imdsUri -Headers @{ Metadata = 'true' }
        $accessToken = [string] $identityResponse.access_token
        $identityResponse = $null
        if ([string]::IsNullOrWhiteSpace($accessToken)) {
            throw 'IMDS returned no managed identity access token.'
        }

        $vaultName = ($Config.key_vault_id -split '/')[-1]
        $secretName = [uri]::EscapeDataString($Config.registration_secret_name)
        $secretUri = "https://$vaultName.vault.azure.net/secrets/$secretName`?api-version=7.4"
        $headers = @{ Authorization = "Bearer $accessToken" }
        $response = Invoke-RestMethod -Method Get -Uri $secretUri -Headers $headers
        if ([string]::IsNullOrEmpty($response.value)) {
            throw 'Key Vault returned no registration credential.'
        }
        return (ConvertTo-SecureString -String ([string] $response.value) -AsPlainText -Force)
    }
    finally {
        if ($null -ne $headers) { $headers.Clear() }
        $response = $null
        $identityResponse = $null
        $accessToken = $null
    }
}

function Get-GitHubRunnerRegistrationToken {
    <#
    .SYNOPSIS
    Exchanges the Key Vault credential for a GitHub runner registration token.
    .DESCRIPTION
    Calls the repository registration-token endpoint and returns a SecureString.
    .NOTES
    https://docs.github.com/actions/hosting-your-own-runners
    There is no Microsoft Learn page for GitHub runner registration.
    #>
    param(
        [Parameter(Mandatory)][string] $Repository,
        [Parameter(Mandatory)][securestring] $Credential
    )

    $plainCredential = $null
    $headers = $null
    $response = $null
    try {
        # NetworkCredential converts a SecureString on every platform (SecureStringToBSTR is Windows-oriented).
        $plainCredential = [System.Net.NetworkCredential]::new('', $Credential).Password
        $headers = @{
            Authorization = "Bearer $plainCredential"
            Accept = 'application/vnd.github+json'
            'X-GitHub-Api-Version' = '2022-11-28'
        }
        $uri = "https://api.github.com/repos/$Repository/actions/runners/registration-token"
        $response = Invoke-RestMethod -Method Post -Uri $uri -Headers $headers
        if ([string]::IsNullOrEmpty($response.token)) {
            throw 'GitHub returned no runner registration token.'
        }
        return (ConvertTo-SecureString -String ([string] $response.token) -AsPlainText -Force)
    }
    finally {
        if ($null -ne $headers) { $headers.Clear() }
        $response = $null
        $plainCredential = $null
    }
}

function Install-GitHubRunnerAgent {
    <#
    .SYNOPSIS
    Downloads and installs the checksum-verified GitHub runner archive.
    .DESCRIPTION
    Skips an existing runner installation, verifies SHA-256 before extraction,
    and removes the downloaded archive even on failure.
    .NOTES
    https://docs.github.com/actions/hosting-your-own-runners
    There is no Microsoft Learn page for GitHub runner installation.
    #>
    param([Parameter(Mandatory)] $Config)

    $directory = $Config.runner_directory
    if ((Test-Path -Path (Join-Path $directory '.runner')) -or
        (Test-Path -Path (Join-Path $directory 'config.sh'))) {
        return
    }

    $version = $Config.runner_version
    $archiveName = "actions-runner-linux-x64-$version.tar.gz"
    $uri = "https://github.com/actions/runner/releases/download/v$version/$archiveName"
    $tempDirectory = Join-Path ([IO.Path]::GetTempPath()) ("azl-runner-{0}" -f [guid]::NewGuid().ToString('N'))
    New-Item -Path $tempDirectory -ItemType Directory -ErrorAction Stop | Out-Null
    try {
        $archive = Join-Path $tempDirectory $archiveName
        Invoke-WebRequest -Uri $uri -OutFile $archive
        $actualHash = (Get-FileHash -Path $archive -Algorithm SHA256).Hash
        if ($actualHash -ine $Config.runner_sha256) {
            throw 'GitHub runner archive SHA-256 does not match runner_sha256.'
        }

        New-Item -Path $directory -ItemType Directory -Force | Out-Null
        & tar -xzf $archive -C $directory
        if ($LASTEXITCODE -ne 0) { throw 'Extracting the GitHub runner failed.' }
        & chown -R "$($Config.admin_username):" $directory
        if ($LASTEXITCODE -ne 0) { throw 'Setting runner directory ownership failed.' }
    }
    finally {
        Remove-Item -Path $tempDirectory -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Register-GitHubRunner {
    <#
    .SYNOPSIS
    Configures the GitHub runner under the designated Linux account.
    .DESCRIPTION
    Passes the short-lived token only to config.sh, suppresses its output,
    and throws without including command arguments on failure.
    .NOTES
    https://docs.github.com/actions/hosting-your-own-runners
    There is no Microsoft Learn page for GitHub runner registration.
    #>
    param(
        [Parameter(Mandatory)] $Config,
        [Parameter(Mandatory)][securestring] $RegistrationToken
    )

    if (Test-Path -Path (Join-Path $Config.runner_directory '.runner')) { return }

    $plainToken = $null
    $originalLocation = Get-Location
    try {
        $plainToken = [System.Net.NetworkCredential]::new('', $RegistrationToken).Password
        $runnerName = (& hostname).Trim()
        if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($runnerName)) {
            throw 'Determining the runner name failed.'
        }

        Set-Location -Path $Config.runner_directory
        & runuser -u $Config.admin_username -- ./config.sh `
            --unattended `
            --url "https://github.com/$($Config.federated_repository)" `
            --token $plainToken `
            --name $runnerName `
            --labels ($Config.runner_labels -join ',') `
            --work _work `
            --replace *> /dev/null
        if ($LASTEXITCODE -ne 0) {
            throw 'GitHub runner registration failed.'
        }
    }
    finally {
        Set-Location -Path $originalLocation
        $plainToken = $null
    }
}

function Install-GitHubRunnerService {
    <#
    .SYNOPSIS
    Installs and starts the GitHub runner systemd service.
    .DESCRIPTION
    Skips service installation when it is already installed; starting an
    already-running service is safe.
    .NOTES
    https://docs.github.com/actions/hosting-your-own-runners
    There is no Microsoft Learn page for GitHub runner services.
    #>
    param([Parameter(Mandatory)] $Config)

    if (-not (Test-Path -Path (Join-Path $Config.runner_directory '.runner'))) {
        throw 'The GitHub runner must be configured before installing its service.'
    }

    $originalLocation = Get-Location
    try {
        Set-Location -Path $Config.runner_directory
        & ./svc.sh status *> /dev/null
        if ($LASTEXITCODE -ne 0) {
            & ./svc.sh install $Config.admin_username *> /dev/null
            if ($LASTEXITCODE -ne 0) { throw 'Installing the GitHub runner service failed.' }
        }
        & ./svc.sh start *> /dev/null
        if ($LASTEXITCODE -ne 0) { throw 'Starting the GitHub runner service failed.' }
    }
    finally {
        Set-Location -Path $originalLocation
    }
}

function Invoke-PipelineRunnerBootstrap {
    <#
    .SYNOPSIS
    Bootstraps tooling and the self-hosted repository runner.
    .DESCRIPTION
    Validates the host, installs tooling and the agent, obtains registration
    credentials only when needed, and ensures the service is started.
    .NOTES
    https://learn.microsoft.com/entra/identity/managed-identities-azure-resources/how-to-use-vm-token
    GitHub steps: https://docs.github.com/actions/hosting-your-own-runners
    #>
    param([Parameter(Mandatory)][string] $ConfigB64)

    $config = ConvertFrom-RunnerConfig -EncodedConfig $ConfigB64
    $registrationCredential = $null
    $registrationToken = $null
    try {
        Write-Information 'Checking runner prerequisites.'
        Assert-RunnerPrerequisite

        Write-Information 'Installing pinned runner tooling.'
        Install-AzureCli
        Install-AzModule -Config $config
        Install-PowerShellYaml -Config $config
        Install-Terraform -Config $config
        Install-AnsibleTooling -Config $config

        Write-Information 'Ensuring the GitHub runner agent is installed.'
        Install-GitHubRunnerAgent -Config $config

        if (-not (Test-Path -Path (Join-Path $config.runner_directory '.runner'))) {
            Write-Information 'Registering the GitHub runner.'
            $registrationCredential = Get-RegistrationCredential -Config $config
            $registrationToken = Get-GitHubRunnerRegistrationToken `
                -Repository $config.federated_repository -Credential $registrationCredential
            $registrationCredential = $null
            Register-GitHubRunner -Config $config -RegistrationToken $registrationToken
        }

        Write-Information 'Ensuring the GitHub runner service is started.'
        Install-GitHubRunnerService -Config $config
    }
    finally {
        $registrationCredential = $null
        $registrationToken = $null
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    Invoke-PipelineRunnerBootstrap -ConfigB64 $ConfigB64
}
