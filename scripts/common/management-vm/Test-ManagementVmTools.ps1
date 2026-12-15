#Requires -Version 7.0
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'ToolkitPath', Justification = 'Read by the Test-* functions through the script scope.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', 'WslDistribution', Justification = 'Read by the Test-* functions through the script scope.')]
[CmdletBinding()]
param(
    [Parameter()]
    [ValidateNotNullOrEmpty()]
    [string]$ToolkitPath,

    [Parameter()]
    [ValidateNotNullOrEmpty()]
    [string]$WslDistribution = 'Ubuntu'
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

function Invoke-NativeQuery {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$FilePath,

        [Parameter(Mandatory)]
        [string[]]$ArgumentList
    )
    $output = & $FilePath @ArgumentList 2>$null
    if ($LASTEXITCODE -ne 0) {
        throw "$FilePath exited with code $LASTEXITCODE. Output: $($output -join "`n")"
    }
    return $output
}

function ConvertTo-ToolVersion {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$String
    )
    if ($String -match '(\d+(\.\d+)+)') {
        return [version]$Matches[1]
    }
    throw "Could not parse version from '$String'"
}

$script:Required = @{
    # These are the floors the toolkit is tested with.
    PowerShell = [version]'7.0.0'
    AzureCli = [version]'2.60.0'
    Bicep = 'Any version'
    Terraform = [version]'1.9.0'
    AnsibleCore = [version]'2.21.5'
    AnsibleCollections = @{
        'azure.azcollection' = '4.3.0'
        'microsoft.ad' = '1.12.1'
        'ansible.windows' = '3.9.2'
    }
    PowerShellModules = @{
        'Az.Accounts' = 'present'
        'Az.Resources' = 'present'
        'Az.KeyVault' = 'present'
        'powershell-yaml' = 'present'
        'Pester' = '5.9.1'
    }
    RsatFeatures = @(
        'RSAT-Clustering-PowerShell'
        'RSAT-AD-PowerShell'
        'RSAT-Hyper-V-Tools'
    )
}

# https://learn.microsoft.com/powershell/scripting/install/installing-powershell-on-windows
function Test-PowerShellVersion {
    [CmdletBinding()]
    param()
    $found = $PSVersionTable.PSVersion
    $status = 'Pass'
    $detail = "Running PowerShell $found"
    if ($found -lt $script:Required.PowerShell) {
        $status = 'Fail'
        $detail = "PowerShell $found is below required $($script:Required.PowerShell)"
    }
    return [PSCustomObject]@{
        Check = 'PowerShell 7'
        Required = $script:Required.PowerShell.ToString()
        Found = $found.ToString()
        Status = $status
        Detail = $detail
    }
}

# https://learn.microsoft.com/cli/azure/install-azure-cli-windows
# https://learn.microsoft.com/cli/azure/version
function Test-AzureCli {
    [CmdletBinding()]
    param()
    try {
        $output = Invoke-NativeQuery -FilePath 'az' -ArgumentList @('version', '--output', 'json')
        $json = ($output -join "`n") | ConvertFrom-Json
        $foundString = $json.'azure-cli'
        $found = ConvertTo-ToolVersion -String $foundString
        $status = if ($found -ge $script:Required.AzureCli) { 'Pass' } else { 'Fail' }
        $detail = "Azure CLI $found"
    }
    catch {
        $status = 'Missing'
        $detail = $_.Exception.Message
        $foundString = 'Not found'
    }
    return [PSCustomObject]@{
        Check = 'Azure CLI'
        Required = $script:Required.AzureCli.ToString()
        Found = $foundString
        Status = $status
        Detail = $detail
    }
}

# https://learn.microsoft.com/azure/azure-resource-manager/bicep/install
function Test-Bicep {
    [CmdletBinding()]
    param()
    try {
        $output = Invoke-NativeQuery -FilePath 'az' -ArgumentList @('bicep', 'version')
        $found = ConvertTo-ToolVersion -String ($output -join ' ')
        $status = 'Pass'
        $detail = "Bicep CLI $found"
    }
    catch {
        $status = 'Missing'
        $detail = $_.Exception.Message
        $found = 'Not found'
    }
    return [PSCustomObject]@{
        Check = 'Bicep CLI'
        Required = 'Any version'
        Found = if ($found -is [version]) { $found.ToString() } else { $found }
        Status = $status
        Detail = $detail
    }
}

# https://learn.microsoft.com/azure/developer/terraform/quickstart-configure
function Test-Terraform {
    [CmdletBinding()]
    param()
    try {
        $output = Invoke-NativeQuery -FilePath 'terraform' -ArgumentList @('version', '-json')
        $json = ($output -join "`n") | ConvertFrom-Json
        $foundString = $json.terraform_version
        $found = ConvertTo-ToolVersion -String $foundString
        $status = if ($found -ge $script:Required.Terraform) { 'Pass' } else { 'Fail' }
        $detail = "Terraform $found"
    }
    catch {
        $status = 'Missing'
        $detail = $_.Exception.Message
        $foundString = 'Not found'
    }
    return [PSCustomObject]@{
        Check = 'Terraform'
        Required = $script:Required.Terraform.ToString()
        Found = $foundString
        Status = $status
        Detail = $detail
    }
}

# https://learn.microsoft.com/azure/developer/ansible/install-on-windows
function Test-AnsibleControlNode {
    [CmdletBinding()]
    param()
    try {
        $output = Invoke-NativeQuery -FilePath 'wsl.exe' -ArgumentList @(
            '-d', $WslDistribution,
            '--', '/bin/bash', '-c', '~/.venv-ansible/bin/ansible --version'
        )
        $firstLine = ($output | Select-Object -First 1)
        $found = ConvertTo-ToolVersion -String $firstLine
        $status = if ($found -ge $script:Required.AnsibleCore) { 'Pass' } else { 'Fail' }
        $detail = "ansible-core $found"
    }
    catch {
        $status = 'Missing'
        $detail = $_.Exception.Message
        $found = 'Not found'
    }
    return [PSCustomObject]@{
        Check = 'Ansible control node (WSL)'
        Required = $script:Required.AnsibleCore.ToString()
        Found = if ($found -is [version]) { $found.ToString() } else { $found }
        Status = $status
        Detail = $detail
    }
}

# https://learn.microsoft.com/azure/developer/ansible/install-on-windows
function Test-AnsibleCollection {
    [CmdletBinding()]
    param()
    $collections = $script:Required.AnsibleCollections
    $results = @()
    try {
        $output = Invoke-NativeQuery -FilePath 'wsl.exe' -ArgumentList @(
            '-d', $WslDistribution,
            '--', '/bin/bash', '-c', '~/.venv-ansible/bin/ansible-galaxy collection list'
        )
        $outputString = $output -join "`n"
        foreach ($name in $collections.Keys) {
            $requiredVersion = $collections[$name]
            $pattern = '{0}\s+(\d+(\.\d+)+)' -f [regex]::Escape($name)
            if ($outputString -match $pattern) {
                $foundString = $Matches[1]
                $found = [version]$foundString
                $required = [version]$requiredVersion
                $status = if ($found -eq $required) { 'Pass' } else { 'Fail' }
                $detail = "$name $foundString"
            }
            else {
                $status = 'Missing'
                $foundString = 'Not found'
                $detail = "$name not listed"
            }
            $results += [PSCustomObject]@{
                Check = "Ansible collection $name"
                Required = $requiredVersion
                Found = $foundString
                Status = $status
                Detail = $detail
            }
        }
    }
    catch {
        foreach ($name in $collections.Keys) {
            $results += [PSCustomObject]@{
                Check = "Ansible collection $name"
                Required = $collections[$name]
                Found = 'Not found'
                Status = 'Missing'
                Detail = $_.Exception.Message
            }
        }
    }
    return $results
}

# https://learn.microsoft.com/powershell/azure/install-azure-powershell
function Test-AzPowerShellModule {
    [CmdletBinding()]
    param()
    $modules = $script:Required.PowerShellModules
    $results = @()
    foreach ($name in $modules.Keys) {
        $required = $modules[$name]
        try {
            $installed = Get-Module -Name $name -ListAvailable -ErrorAction Stop
            if (-not $installed) {
                throw "Module $name not found"
            }
            $highest = ($installed.Version | Sort-Object -Descending | Select-Object -First 1)
            if ($required -eq 'present') {
                $status = 'Pass'
                $detail = "$name $highest installed"
            }
            else {
                $requiredVersion = [version]$required
                $status = if ($highest -ge $requiredVersion) { 'Pass' } else { 'Fail' }
                $detail = "$name $highest"
            }
            $found = $highest.ToString()
        }
        catch {
            $status = 'Missing'
            $detail = $_.Exception.Message
            $found = 'Not found'
        }
        $results += [PSCustomObject]@{
            Check = "PowerShell module $name"
            Required = if ($required -eq 'present') { 'Installed' } else { $required }
            Found = $found
            Status = $status
            Detail = $detail
        }
    }
    return $results
}

# https://learn.microsoft.com/windows-server/administration/server-manager/install-or-uninstall-roles-role-services-or-features
function Test-RsatFeature {
    [CmdletBinding()]
    param()
    $results = @()
    try {
        $features = Get-WindowsFeature -Name $script:Required.RsatFeatures -ErrorAction Stop
        foreach ($feature in $features) {
            if ($feature.Installed) {
                $status = 'Pass'
                $detail = "$($feature.Name) is installed"
            }
            else {
                $status = 'Fail'
                $detail = "$($feature.Name) is not installed"
            }
            $results += [PSCustomObject]@{
                Check = "RSAT feature $($feature.Name)"
                Required = 'Installed'
                Found = if ($feature.Installed) { 'Installed' } else { 'Not installed' }
                Status = $status
                Detail = $detail
            }
        }
    }
    catch {
        foreach ($name in $script:Required.RsatFeatures) {
            $results += [PSCustomObject]@{
                Check = "RSAT feature $name"
                Required = 'Installed'
                Found = 'Unknown'
                Status = 'Fail'
                Detail = $_.Exception.Message
            }
        }
    }
    return $results
}

# https://learn.microsoft.com/windows/wsl/install
function Test-WslDistribution {
    [CmdletBinding()]
    param()
    try {
        $output = Invoke-NativeQuery -FilePath 'wsl.exe' -ArgumentList @('--list', '--quiet')
        $distros = $output -replace "`0", '' | ForEach-Object { $_.Trim() } | Where-Object { $_ }
        if ($distros -contains $WslDistribution) {
            $status = 'Pass'
            $detail = "$WslDistribution is registered"
            $found = 'Registered'
        }
        else {
            $status = 'Missing'
            $detail = "$WslDistribution not found. Registered: $($distros -join ', ')"
            $found = 'Not registered'
        }
    }
    catch {
        $status = 'Missing'
        $detail = $_.Exception.Message
        $found = 'Error'
    }
    return [PSCustomObject]@{
        Check = "WSL distribution $WslDistribution"
        Required = 'Registered'
        Found = $found
        Status = $status
        Detail = $detail
    }
}

# https://learn.microsoft.com/devops/develop/git/install-sdk
function Test-GitOnPath {
    [CmdletBinding()]
    param()
    try {
        $output = Invoke-NativeQuery -FilePath 'git' -ArgumentList @('--version')
        $found = ConvertTo-ToolVersion -String ($output -join ' ')
        $status = 'Pass'
        $detail = "Git $found"
    }
    catch {
        $status = 'Missing'
        $detail = $_.Exception.Message
        $found = 'Not found'
    }
    return [PSCustomObject]@{
        Check = 'Git on PATH'
        Required = 'Installed'
        Found = if ($found -is [version]) { $found.ToString() } else { $found }
        Status = $status
        Detail = $detail
    }
}

# https://learn.microsoft.com/azure/developer/ansible/install-on-windows
function Test-ToolkitClone {
    [CmdletBinding()]
    param()
    if ([string]::IsNullOrWhiteSpace($ToolkitPath)) {
        return [PSCustomObject]@{
            Check = 'Toolkit clone'
            Required = 'ToolkitPath not provided'
            Found = 'Skipped'
            Status = 'Pass'
            Detail = 'ToolkitPath parameter was not specified; skipping clone validation.'
        }
    }
    try {
        $resolved = Resolve-Path -Path $ToolkitPath -ErrorAction Stop
        $gitPath = Join-Path -Path $resolved.Path -ChildPath '.git'
        if (Test-Path -Path $gitPath -PathType Container) {
            $status = 'Pass'
            $detail = "$resolved is a git repository"
            $found = 'Git repository'
        }
        else {
            $status = 'Fail'
            $detail = "$resolved exists but does not contain a .git folder"
            $found = 'Not a git repository'
        }
    }
    catch {
        $status = 'Fail'
        $detail = $_.Exception.Message
        $found = 'Invalid path'
    }
    return [PSCustomObject]@{
        Check = 'Toolkit clone'
        Required = 'Existing folder with .git'
        Found = $found
        Status = $status
        Detail = $detail
    }
}

function Test-ManagementVmTool {
    [CmdletBinding()]
    param()
    Write-Information -MessageData 'Starting management VM tools verification...'
    $results = @(
        Test-PowerShellVersion
        Test-AzureCli
        Test-Bicep
        Test-Terraform
        Test-AnsibleControlNode
        Test-AnsibleCollection
        Test-AzPowerShellModule
        Test-RsatFeature
        Test-WslDistribution
        Test-GitOnPath
        Test-ToolkitClone
    )
    $results | Format-Table -AutoSize | Out-Host
    return $results
}

if ($MyInvocation.InvocationName -ne '.') {
    $results = Test-ManagementVmTool
    $failed = $results | Where-Object { $_.Status -ne 'Pass' }
    if ($failed) {
        $summary = ($failed | ForEach-Object { "$($_.Check): $($_.Status) - $($_.Detail)" }) -join "`n"
        Write-Error -Message "Management VM tools verification failed:`n$summary" -ErrorAction Continue
        exit 1
    }
    exit 0
}
