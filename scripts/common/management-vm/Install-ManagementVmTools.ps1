#Requires -Version 7.0

<#
.SYNOPSIS
Prepares a Windows Server management VM to run automation routes.

.DESCRIPTION
Installs or verifies the required command-line tools, PowerShell modules, RSAT
features, WSL distribution, Ansible control node, and clones the automation
toolkit repository.

.PARAMETER ToolkitRepository
The Git URL to clone (public URL, no credential).

.PARAMETER ToolkitPath
The folder the toolkit is cloned to. Must be an absolute path.

.PARAMETER WslDistribution
The WSL distribution that holds the Ansible control node.
#>

[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory = $true)]
    [ValidateNotNullOrEmpty()]
    [string]$ToolkitRepository,

    [Parameter(Mandatory = $true)]
    [ValidateNotNullOrEmpty()]
    [string]$ToolkitPath,

    [Parameter()]
    [ValidateNotNullOrEmpty()]
    [string]$WslDistribution = 'Ubuntu'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Pinned releases this toolkit is tested with.
$script:Pins = @{
    AzureCli           = '2.60.0'
    Terraform          = '1.9.0'
    AnsibleCore        = '2.21.5'
    Pester             = '5.9.1'
    AzAccounts         = '0.0.0'   # Az.Accounts: current release is acceptable.
    AzResources        = '0.0.0'   # Az.Resources: current release is acceptable.
    AzKeyVault         = '0.0.0'   # Az.KeyVault: current release is acceptable.
    powershellYaml     = '0.0.0'   # powershell-yaml: current release is acceptable.
    Git                = '0.0.0'   # Any winget-installed Git is acceptable.
    AnsibleCollections = @{
        'azure.azcollection' = '4.3.0'
        'microsoft.ad'       = '1.12.1'
        'ansible.windows'    = '3.9.2'
    }
}

# PowerShell 7 install: https://learn.microsoft.com/powershell/scripting/install/installing-powershell-on-windows
# Azure PowerShell install: https://learn.microsoft.com/powershell/azure/install-azure-powershell
# Install-Module: https://learn.microsoft.com/powershell/module/powershellget/install-module
# winget: https://learn.microsoft.com/windows/package-manager/winget/install
# Azure CLI install on Windows: https://learn.microsoft.com/cli/azure/install-azure-cli-windows
# Bicep install: https://learn.microsoft.com/azure/azure-resource-manager/bicep/install
# Terraform on Azure: https://learn.microsoft.com/azure/developer/terraform/quickstart-configure
# RSAT on Windows Server: https://learn.microsoft.com/windows-server/administration/server-manager/install-or-uninstall-roles-role-services-or-features
# WSL install: https://learn.microsoft.com/windows/wsl/install
# Ansible on Windows through WSL: https://learn.microsoft.com/azure/developer/ansible/install-on-windows

function Invoke-NativeCommand {
    <#
    .SYNOPSIS
    Runs a native executable and throws if it returns a non-zero exit code.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$FilePath,

        [Parameter()]
        [string[]]$ArgumentList = @(),

        [switch]$IgnoreExitCode,

        [switch]$NoStderrMerge
    )

    if ($NoStderrMerge) {
        $output = & $FilePath @ArgumentList 2>$null
    } else {
        $output = & $FilePath @ArgumentList 2>&1
    }

    if (-not $IgnoreExitCode -and $LASTEXITCODE -ne 0) {
        throw "'$FilePath' exited with code $LASTEXITCODE. Output: $output"
    }

    return $output
}

function Update-EnvironmentPath {
    <#
    .SYNOPSIS
    Refreshes the current session PATH from Machine and User environment variables.
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param()

    $machinePath = [System.Environment]::GetEnvironmentVariable('Path', 'Machine')
    $userPath = [System.Environment]::GetEnvironmentVariable('Path', 'User')
    if ($PSCmdlet.ShouldProcess('process PATH', 'Refresh environment variable Path')) {
        $env:Path = ($machinePath, $userPath) -join ';'
    }
}

function ConvertTo-Version {
    <#
    .SYNOPSIS
    Extracts a System.Version from a string that contains dotted version numbers.
    #>
    [CmdletBinding()]
    param(
        [Parameter(ValueFromPipeline = $true)]
        [string]$InputString
    )

    process {
        if ([string]::IsNullOrWhiteSpace($InputString)) {
            return $null
        }

        $match = $InputString | Select-String -Pattern '(\d+(\.\d+)+)' |
            Select-Object -ExpandProperty Matches |
            Select-Object -First 1

        if (-not $match) {
            return $null
        }

        try {
            return [version]$match.Value
        }
        catch {
            return $null
        }
    }
}

function Get-InstalledToolVersion {
    <#
    .SYNOPSIS
    Returns the installed version of a supported command-line tool.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet('git', 'az', 'terraform', 'pwsh')]
        [string]$Command
    )

    switch ($Command) {
        'git' {
            $output = Invoke-NativeCommand -FilePath 'git' -ArgumentList @('--version')
            return ConvertTo-Version -InputString ($output | Out-String)
        }

        'az' {
            $output = Invoke-NativeCommand -FilePath 'az' -ArgumentList @('version', '--output', 'json') -NoStderrMerge
            $json = ($output | Out-String) | ConvertFrom-Json
            return ConvertTo-Version -InputString $json.'azure-cli'
        }

        'terraform' {
            $output = Invoke-NativeCommand -FilePath 'terraform' -ArgumentList @('version', '-json') -NoStderrMerge
            $json = ($output | Out-String) | ConvertFrom-Json
            return ConvertTo-Version -InputString $json.terraform_version
        }

        'pwsh' {
            $version = $PSVersionTable.PSVersion
            return [version]"$($version.Major).$($version.Minor).$($version.Patch)"
        }
    }

    return $null
}

function Get-BicepVersion {
    <#
    .SYNOPSIS
    Returns the installed Bicep CLI version from Azure CLI.
    #>
    [CmdletBinding()]
    param()

    if (-not (Get-Command 'az' -ErrorAction SilentlyContinue)) {
        return $null
    }

    $output = Invoke-NativeCommand -FilePath 'az' -ArgumentList @('bicep', 'version') -IgnoreExitCode
    return ConvertTo-Version -InputString ($output | Out-String)
}

function Get-WslDistribution {
    <#
    .SYNOPSIS
    Returns the list of registered WSL distributions.
    #>
    [CmdletBinding()]
    param()

    try {
        $output = Invoke-NativeCommand -FilePath 'wsl.exe' -ArgumentList @('--list', '--quiet') -IgnoreExitCode
        $exitCode = $LASTEXITCODE
    }
    catch {
        return @()
    }

    if ($exitCode -ne 0) {
        return @()
    }

    foreach ($line in $output) {
        $clean = ($line -replace "`0", '').Trim()
        if ($clean) {
            $clean
        }
    }
}

function Invoke-WslCommand {
    <#
    .SYNOPSIS
    Runs a shell command inside the specified WSL distribution.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Distribution,

        [Parameter(Mandatory = $true)]
        [string]$Command
    )

    return Invoke-NativeCommand -FilePath 'wsl.exe' -ArgumentList @(
        '--distribution', $Distribution, '--', 'bash', '-lc', $Command
    )
}

function Get-WslAnsibleCoreVersion {
    <#
    .SYNOPSIS
    Returns the ansible-core version installed in the WSL Ansible venv.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Distribution
    )

    $command = 'if [ -f ~/.venv-ansible/bin/ansible ]; then ~/.venv-ansible/bin/ansible --version | head -n 1; else echo ""; fi'
    $output = Invoke-WslCommand -Distribution $Distribution -Command $command
    return ConvertTo-Version -InputString ($output | Out-String)
}

function Get-WslAnsibleCollection {
    <#
    .SYNOPSIS
    Returns a hashtable of installed Ansible collections in the WSL Ansible venv.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Distribution
    )

    $command = 'if [ -f ~/.venv-ansible/bin/ansible-galaxy ]; then ~/.venv-ansible/bin/ansible-galaxy collection list 2>/dev/null; else echo ""; fi'
    $output = Invoke-WslCommand -Distribution $Distribution -Command $command

    $collections = @{}

    foreach ($line in $output) {
        if ($line -match '^(?<name>[\w.]+)\s+(?<version>\d+\.\d+\.\d+)$') {
            $collections[$matches['name']] = $matches['version']
        }
    }

    return $collections
}

function Assert-ManagementVmHost {
    <#
    .SYNOPSIS
    Verifies the script is running elevated on Windows Server.
    #>
    [CmdletBinding()]
    param()

    $os = Get-CimInstance -ClassName Win32_OperatingSystem

    if ($os.ProductType -eq 1) {
        throw 'This script must run on Windows Server.'
    }

    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [Security.Principal.WindowsPrincipal]::new($identity)

    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'This script must run in an elevated PowerShell session.'
    }
}

# Install-Module: https://learn.microsoft.com/powershell/module/powershellget/install-module
# Azure PowerShell install: https://learn.microsoft.com/powershell/azure/install-azure-powershell
function Install-PowerShellModule {
    <#
    .SYNOPSIS
    Installs the required PowerShell modules from the PSGallery.
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param()

    $modules = @{
        'Az.Accounts'     = $script:Pins.AzAccounts
        'Az.Resources'    = $script:Pins.AzResources
        'Az.KeyVault'     = $script:Pins.AzKeyVault
        'powershell-yaml' = $script:Pins.powershellYaml
        'Pester'          = $script:Pins.Pester
    }

    $results = [System.Collections.Generic.List[object]]::new()

    foreach ($module in $modules.GetEnumerator()) {
        $required = [version]$module.Value
        $existing = Get-Module -ListAvailable -Name $module.Key |
            Where-Object { $_.Version -ge $required } |
            Sort-Object -Property Version -Descending |
            Select-Object -First 1

        if ($existing) {
            $results.Add([PSCustomObject]@{
                Component = $module.Key
                Required  = $module.Value
                Found     = $existing.Version
                Status    = 'Present'
            })
            continue
        }

        if ($PSCmdlet.ShouldProcess($module.Key, 'Install-Module')) {
            Install-Module -Name $module.Key -MinimumVersion $required -Scope AllUsers -Repository PSGallery -Force

            $after = Get-Module -ListAvailable -Name $module.Key |
                Sort-Object -Property Version -Descending |
                Select-Object -First 1

            $results.Add([PSCustomObject]@{
                Component = $module.Key
                Required  = $module.Value
                Found     = $after.Version
                Status    = 'Installed'
            })
        }
        else {
            $results.Add([PSCustomObject]@{
                Component = $module.Key
                Required  = $module.Value
                Found     = 'Not installed'
                Status    = 'Changed'
            })
        }
    }

    return $results
}

# winget: https://learn.microsoft.com/windows/package-manager/winget/install
function Install-WingetPackage {
    <#
    .SYNOPSIS
    Installs or upgrades a winget package only when the associated command is missing or too old.
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$PackageId,

        [Parameter(Mandatory = $true)]
        [string]$MinimumVersion
    )

    if (-not (Get-Command 'winget' -ErrorAction SilentlyContinue)) {
        throw "winget is not available on this system. See https://learn.microsoft.com/windows/package-manager/winget/install"
    }

    $commandName = switch ($PackageId) {
        'Microsoft.AzureCLI' { 'az' }
        'Hashicorp.Terraform' { 'terraform' }
        'Git.Git' { 'git' }
        default { $null }
    }

    $required = [version]$MinimumVersion
    $current = $null

    if ($commandName -and (Get-Command $commandName -ErrorAction SilentlyContinue)) {
        $current = Get-InstalledToolVersion -Command $commandName
    }

    if ($current -and $current -ge $required) {
        return [PSCustomObject]@{
            Component = $PackageId
            Required  = $MinimumVersion
            Found     = $current
            Status    = 'Present'
        }
    }

    if ($PSCmdlet.ShouldProcess($PackageId, 'winget install')) {
        Invoke-NativeCommand -FilePath 'winget' -ArgumentList @(
            'install', '--exact', '--id', $PackageId, '--silent',
            '--accept-package-agreements', '--accept-source-agreements'
        ) | Out-Null

        Update-EnvironmentPath -Confirm:$false

        $after = $null
        if ($commandName) {
            if (Get-Command $commandName -ErrorAction SilentlyContinue) {
                $after = Get-InstalledToolVersion -Command $commandName
            }

            if (-not $after -or $after -lt $required) {
                throw "Installation of $PackageId completed but version verification failed (found: $after, required: $required)."
            }
        }

        return [PSCustomObject]@{
            Component = $PackageId
            Required  = $MinimumVersion
            Found     = $after
            Status    = 'Installed'
        }
    }

    return [PSCustomObject]@{
        Component = $PackageId
        Required  = $MinimumVersion
        Found     = $current
        Status    = 'Changed'
    }
}

# Azure CLI install on Windows: https://learn.microsoft.com/cli/azure/install-azure-cli-windows
function Install-AzureCli {
    <#
    .SYNOPSIS
    Ensures Azure CLI is installed at or above the pinned version.
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param()

    return Install-WingetPackage -PackageId 'Microsoft.AzureCLI' -MinimumVersion $script:Pins.AzureCli
}

# Bicep install: https://learn.microsoft.com/azure/azure-resource-manager/bicep/install
function Install-Bicep {
    <#
    .SYNOPSIS
    Ensures the Bicep CLI is installed through Azure CLI.
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param()

    $current = Get-BicepVersion

    if ($current) {
        return [PSCustomObject]@{
            Component = 'Bicep CLI'
            Required  = 'Installed'
            Found     = $current
            Status    = 'Present'
        }
    }

    if ($PSCmdlet.ShouldProcess('Bicep CLI', 'az bicep install')) {
        Invoke-NativeCommand -FilePath 'az' -ArgumentList @('bicep', 'install') | Out-Null

        $after = Get-BicepVersion

        if (-not $after) {
            throw 'Bicep CLI installation verification failed.'
        }

        return [PSCustomObject]@{
            Component = 'Bicep CLI'
            Required  = 'Installed'
            Found     = $after
            Status    = 'Installed'
        }
    }

    return [PSCustomObject]@{
        Component = 'Bicep CLI'
        Required  = 'Installed'
        Found     = 'Not installed'
        Status    = 'Changed'
    }
}

# Terraform on Azure: https://learn.microsoft.com/azure/developer/terraform/quickstart-configure
function Install-Terraform {
    <#
    .SYNOPSIS
    Ensures Terraform is installed at or above the pinned version.
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param()

    return Install-WingetPackage -PackageId 'Hashicorp.Terraform' -MinimumVersion $script:Pins.Terraform
}

# RSAT on Windows Server: https://learn.microsoft.com/windows-server/administration/server-manager/install-or-uninstall-roles-role-services-or-features
function Install-Rsat {
    <#
    .SYNOPSIS
    Installs the required RSAT management tools on Windows Server.
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param()

    Import-Module ServerManager -ErrorAction Stop

    $features = @(
        'RSAT-Clustering-PowerShell'
        'RSAT-AD-PowerShell'
        'RSAT-Hyper-V-Tools'
    )

    $results = [System.Collections.Generic.List[object]]::new()

    foreach ($name in $features) {
        $feature = Get-WindowsFeature -Name $name

        if ($feature.Installed) {
            $results.Add([PSCustomObject]@{
                Component = $name
                Required  = 'Installed'
                Found     = 'Installed'
                Status    = 'Present'
            })
            continue
        }

        if ($PSCmdlet.ShouldProcess($name, 'Install-WindowsFeature')) {
            $installed = Install-WindowsFeature -Name $name -IncludeManagementTools

            if (-not $installed.Success) {
                throw "Install-WindowsFeature for $name reported failure."
            }

            $results.Add([PSCustomObject]@{
                Component = $name
                Required  = 'Installed'
                Found     = 'Installed'
                Status    = 'Installed'
            })
        }
        else {
            $results.Add([PSCustomObject]@{
                Component = $name
                Required  = 'Installed'
                Found     = 'Not installed'
                Status    = 'Changed'
            })
        }
    }

    return $results
}

# WSL install: https://learn.microsoft.com/windows/wsl/install
function Install-WslDistribution {
    <#
    .SYNOPSIS
    Installs the requested WSL distribution if it is not already registered.
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Distribution
    )

    $installed = Get-WslDistribution
    $found = $installed | Where-Object { $_ -eq $Distribution } | Select-Object -First 1

    if ($found) {
        return [PSCustomObject]@{
            Component = "WSL distribution $Distribution"
            Required  = 'Registered'
            Found     = $found
            Status    = 'Present'
        }
    }

    if ($PSCmdlet.ShouldProcess($Distribution, 'wsl --install')) {
        Invoke-NativeCommand -FilePath 'wsl.exe' -ArgumentList @(
            '--install', '--distribution', $Distribution, '--no-launch'
        ) | Out-Null

        Write-Information "WSL distribution '$Distribution' was installed. A system restart may be required before it can be used."

        return [PSCustomObject]@{
            Component = "WSL distribution $Distribution"
            Required  = 'Registered'
            Found     = 'Installed (restart may be required)'
            Status    = 'Installed'
        }
    }

    return [PSCustomObject]@{
        Component = "WSL distribution $Distribution"
        Required  = 'Registered'
        Found     = 'Not registered'
        Status    = 'Changed'
    }
}

# Ansible on Windows through WSL: https://learn.microsoft.com/azure/developer/ansible/install-on-windows
function Install-AnsibleInWsl {
    <#
    .SYNOPSIS
    Deploys the Ansible control node inside the specified WSL distribution.
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Distribution
    )

    $coreRequired = [version]$script:Pins.AnsibleCore
    $coreCurrent = Get-WslAnsibleCoreVersion -Distribution $Distribution

    $collectionsCurrent = Get-WslAnsibleCollection -Distribution $Distribution
    $needsInstall = $false

    if (-not $coreCurrent -or $coreCurrent -lt $coreRequired) {
        $needsInstall = $true
    }

    foreach ($collection in $script:Pins.AnsibleCollections.GetEnumerator()) {
        $found = $collectionsCurrent[$collection.Key]

        if (-not $found -or ([version]$found -lt [version]$collection.Value)) {
            $needsInstall = $true
        }
    }

    if (-not $needsInstall) {
        return [PSCustomObject]@{
            Component = 'Ansible control node'
            Required  = $script:Pins.AnsibleCore
            Found     = $coreCurrent
            Status    = 'Present'
        }
    }

    $collectionArgs = foreach ($collection in $script:Pins.AnsibleCollections.GetEnumerator()) {
        "'$($collection.Key):==$($collection.Value)'"
    }

    $bashCommands = @(
        'set -e'
        'if [ ! -d ~/.venv-ansible ]; then python3 -m venv ~/.venv-ansible; fi'
        "~/.venv-ansible/bin/pip install 'ansible-core==$($script:Pins.AnsibleCore)'"
        "~/.venv-ansible/bin/ansible-galaxy collection install $([string]::Join(' ', $collectionArgs))"
    )

    $bash = [string]::Join('; ', $bashCommands)

    $target = "Ansible control node in WSL distribution $Distribution"

    if ($PSCmdlet.ShouldProcess($target, 'Install')) {
        Invoke-WslCommand -Distribution $Distribution -Command $bash

        $coreAfter = Get-WslAnsibleCoreVersion -Distribution $Distribution

        if (-not $coreAfter -or $coreAfter -lt $coreRequired) {
            throw "Ansible installation verification failed (found: $coreAfter, required: $coreRequired)."
        }

        return [PSCustomObject]@{
            Component = 'Ansible control node'
            Required  = $script:Pins.AnsibleCore
            Found     = $coreAfter
            Status    = 'Installed'
        }
    }

    return [PSCustomObject]@{
        Component = 'Ansible control node'
        Required  = $script:Pins.AnsibleCore
        Found     = $coreCurrent
        Status    = 'Changed'
    }
}

# Git: https://learn.microsoft.com/devops/develop/git/install-sdk (the toolkit is cloned with Git, installed by Install-WingetPackage)
function Sync-ToolkitRepository {
    <#
    .SYNOPSIS
    Clones or refreshes the automation toolkit repository.
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Repository,

        [Parameter(Mandatory = $true)]
        [string]$Path
    )

    if (Test-Path -Path $Path -PathType Container) {
        $gitDir = Join-Path -Path $Path -ChildPath '.git'

        if (-not (Test-Path -Path $gitDir -PathType Container)) {
            throw "ToolkitPath '$Path' exists but is not a git repository."
        }

        if ($PSCmdlet.ShouldProcess($Path, 'git pull --ff-only')) {
            Invoke-NativeCommand -FilePath 'git' -ArgumentList @('-C', $Path, 'pull', '--ff-only') | Out-Null

            return [PSCustomObject]@{
                Component = 'Toolkit repository'
                Required  = 'Cloned/updated'
                Found     = $Path
                Status    = 'Changed'
            }
        }

        return [PSCustomObject]@{
            Component = 'Toolkit repository'
            Required  = 'Cloned/updated'
            Found     = $Path
            Status    = 'Present'
        }
    }

    if ($PSCmdlet.ShouldProcess($Path, 'git clone')) {
        Invoke-NativeCommand -FilePath 'git' -ArgumentList @('clone', $Repository, $Path) | Out-Null

        return [PSCustomObject]@{
            Component = 'Toolkit repository'
            Required  = 'Cloned'
            Found     = $Path
            Status    = 'Changed'
        }
    }

    return [PSCustomObject]@{
        Component = 'Toolkit repository'
        Required  = 'Cloned'
        Found     = 'Not present'
        Status    = 'Changed'
    }
}

if ($MyInvocation.InvocationName -ne '.') {
    if (-not [System.IO.Path]::IsPathRooted($ToolkitPath)) {
        throw 'ToolkitPath must be an absolute path.'
    }

    Assert-ManagementVmHost

    $summary = [System.Collections.Generic.List[object]]::new()

    $summary.AddRange([array](Install-PowerShellModule))
    $summary.Add((Install-WingetPackage -PackageId 'Git.Git' -MinimumVersion $script:Pins.Git))
    $summary.Add((Install-AzureCli))
    $summary.Add((Install-Bicep))
    $summary.Add((Install-Terraform))
    $summary.AddRange([array](Install-Rsat))
    $summary.Add((Install-WslDistribution -Distribution $WslDistribution))
    $summary.Add((Install-AnsibleInWsl -Distribution $WslDistribution))
    $summary.Add((Sync-ToolkitRepository -Repository $ToolkitRepository -Path $ToolkitPath))

    $summary | Format-Table -AutoSize | Out-Host

    return $summary
}
