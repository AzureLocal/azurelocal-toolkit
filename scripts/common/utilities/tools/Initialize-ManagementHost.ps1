<#
.SYNOPSIS
    Checks, and with -Install prepares, the management host the Part 3 scripts run from: PowerShell 7, the PowerShell modules and the toolkit.

.DESCRIPTION
    The planning page "Tool Prerequisites" lists what the management host needs. This script checks every item and reports it, one row each.
    With -Install it installs what is missing from the PowerShell Gallery (Install-Module), and nothing else. Without -Install it changes
    nothing. -WhatIf shows what -Install would install.

    Checked:
        PowerShell 7.0 or later         (the script itself needs it; a Windows PowerShell 5.1 host cannot start it)
        Az.Accounts, Az.KeyVault, Az.Resources     sign-in, Key Vault secrets, Azure resources
        powershell-yaml                 reads infrastructure.yml
        AsHciADArtifactsPreCreationTool Microsoft's Active Directory preparation (Part 3, Phase 01, Task 01)
        ActiveDirectory, DnsServer      the Remote Server Administration Tools modules of Part 3 Phase 01. They are Windows features, not
                                        gallery modules: the script checks them and names the command that installs them, and never installs them
        the toolkit                     the infrastructure reader of this repository loads (scripts/common/infrastructure/AzlInfrastructure.psm1)

    A version set in the file is the minimum a gallery module must have: devops.pipelines.tool_versions.powershell_yaml and az_keyvault
    (-InfrastructureFile is optional; without it any installed version passes). A module with an older version is reported TooOld and, with
    -Install, replaced by the newer one from the gallery.

    The script asks nothing and signs in nowhere. -Install needs access to the gallery (-Repository) and, for -Scope AllUsers, an elevated
    session. Under Run Command as SYSTEM use -Scope AllUsers, because CurrentUser is the profile of SYSTEM.

    Exit codes: 0 every item is in place (installed now, or planned under -WhatIf with -Install); 1 an item is missing or too old (check
    mode), or an install failed; 2 the file cannot be read or a version in it is not usable.

.PARAMETER InfrastructureFile
    Optional. The master infrastructure.yml. Only devops.pipelines.tool_versions.powershell_yaml and .az_keyvault are read.

.PARAMETER Install
    Install the missing or too old gallery modules. Without it the script only checks.

.PARAMETER Scope
    Where -Install puts the modules: CurrentUser (default) or AllUsers (needs an elevated session).

.PARAMETER Repository
    The PowerShell repository -Install reads from. Default: PSGallery.

.PARAMETER LogPath
    Optional. Also append the progress lines to this file. Keep it out of the repository.

.EXAMPLE
    ./Initialize-ManagementHost.ps1

    Checks the host and lists what is missing. Installs nothing.

.EXAMPLE
    ./Initialize-ManagementHost.ps1 -InfrastructureFile ./infrastructure.yml -Install -WhatIf

    Shows which modules would be installed, and installs nothing.
#>
#Requires -Version 7.0
[CmdletBinding(SupportsShouldProcess)]
param(
    [string]$InfrastructureFile,
    [switch]$Install,
    [ValidateSet('CurrentUser', 'AllUsers')][string]$Scope = 'CurrentUser',
    [string]$Repository = 'PSGallery',
    [string]$LogPath
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$logFile = $LogPath

$toolkitRoot = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..', '..', '..'))
$reader = [IO.Path]::Combine($toolkitRoot, 'scripts', 'common', 'infrastructure', 'AzlInfrastructure.psm1')

function Write-Line([string]$Text) {
    Write-Information -MessageData $Text -InformationAction Continue
    if ($logFile) { Add-Content -LiteralPath $logFile -Value ('[{0:yyyy-MM-dd HH:mm:ss}] {1}' -f (Get-Date), $Text) -WhatIf:$false }
}
function Exit-InputProblem([string]$Message) { Write-Error $Message -ErrorAction Continue; exit 2 }

# ---- the minimum versions, from infrastructure.yml when a file is given
$minimum = @{}
if ($InfrastructureFile) {
    if (-not (Test-Path -LiteralPath $InfrastructureFile -PathType Leaf)) { Exit-InputProblem "Cannot read the infrastructure file '$InfrastructureFile'." }
    try {
        Import-Module $reader -Force
        $infra = Import-AzlInfrastructure -Path $InfrastructureFile -SkipValidation
    }
    catch { Exit-InputProblem "Cannot read the infrastructure file: $($_.Exception.Message)" }
    foreach ($pair in @(@('powershell-yaml', 'devops.pipelines.tool_versions.powershell_yaml'), @('Az.KeyVault', 'devops.pipelines.tool_versions.az_keyvault'))) {
        $text = ([string](Get-AzlInfrastructureValue -Infrastructure $infra -Path $pair[1])).Trim()
        if (-not $text) { continue }
        $parsed = $null
        if (-not [version]::TryParse($text, [ref]$parsed)) { Exit-InputProblem "$($pair[1]) '$text' is not a version." }
        $minimum[$pair[0]] = $parsed
    }
}

$rows = [System.Collections.Generic.List[object]]::new()
function Add-Row([string]$Item, [string]$Kind, [string]$Status, [string]$Found = '', [string]$Detail = '') {
    $rows.Add([pscustomobject][ordered]@{ Item = $Item; Kind = $Kind; Status = $Status; Found = $Found; Detail = $Detail })
    $tag = switch ($Status) { 'Ok' { '[ok]      ' } 'Installed' { '[install] ' } 'WouldInstall' { '[plan]    ' } default { '[missing] ' } }
    Write-Line ("{0}{1}{2}" -f $tag, $Item, $(if ($Detail) { " ($Detail)" } else { '' }))
}

# ---- PowerShell 7
$psVersion = $PSVersionTable.PSVersion
Add-Row 'PowerShell 7' 'runtime' 'Ok' $psVersion.ToString() 'PowerShell 7.0 or later'

# ---- gallery modules
$galleryModules = @('Az.Accounts', 'Az.KeyVault', 'Az.Resources', 'powershell-yaml', 'AsHciADArtifactsPreCreationTool')
foreach ($name in $galleryModules) {
    $found = @(Get-Module -ListAvailable -Name $name | Sort-Object Version -Descending)
    $best = if ($found.Count -gt 0) { $found[0].Version } else { $null }
    $need = if ($minimum.ContainsKey($name)) { $minimum[$name] } else { $null }
    $state = if (-not $best) { 'Missing' } elseif ($need -and $best -lt $need) { 'TooOld' } else { 'Ok' }
    if ($state -eq 'Ok') { Add-Row $name 'module' 'Ok' $best.ToString(); continue }
    $why = if ($state -eq 'Missing') { 'not installed' } else { "version $best is older than the $need the file asks for" }
    if (-not $Install) { Add-Row $name 'module' $state $(if ($best) { $best.ToString() } else { '' }) "$why. Install-Module -Name $name -Repository $Repository -Scope $Scope$(if ($need) { " -MinimumVersion $need" })"; continue }
    if ($PSCmdlet.ShouldProcess("$name (repository $Repository, scope $Scope)", 'Install the module')) {
        try {
            $args2 = @{ Name = $name; Repository = $Repository; Scope = $Scope; Force = $true; AllowClobber = $true; ErrorAction = 'Stop' }
            if ($need) { $args2.MinimumVersion = $need }
            Install-Module @args2
            Add-Row $name 'module' 'Installed' '' $why
        }
        catch { Add-Row $name 'module' 'Failed' $(if ($best) { $best.ToString() } else { '' }) "$why; the install failed: $($_.Exception.Message)" }
    }
    else { Add-Row $name 'module' 'WouldInstall' $(if ($best) { $best.ToString() } else { '' }) $why }
}

# ---- Remote Server Administration Tools modules: checked, never installed here
$rsat = @(
    @{ Name = 'ActiveDirectory'; Feature = 'RSAT-AD-PowerShell' }
    @{ Name = 'DnsServer'; Feature = 'RSAT-DNS-Server' }
)
foreach ($m in $rsat) {
    $found = @(Get-Module -ListAvailable -Name $m.Name)
    if ($found.Count -gt 0) { Add-Row $m.Name 'rsat' 'Ok' ($found | Sort-Object Version -Descending | Select-Object -First 1).Version.ToString(); continue }
    Add-Row $m.Name 'rsat' 'Missing' '' "not installed. On Windows Server: Install-WindowsFeature $($m.Feature). On Windows 11: add the matching RSAT capability (Get-WindowsCapability -Online -Name 'Rsat.*'). Or run the Part 3 scripts on a domain controller."
}

# ---- the toolkit
try {
    if (-not (Test-Path -LiteralPath $reader -PathType Leaf)) { throw "scripts/common/infrastructure/AzlInfrastructure.psm1 was not found under $toolkitRoot" }
    Import-Module $reader -Force
    Add-Row 'the toolkit' 'toolkit' 'Ok' $toolkitRoot 'the infrastructure reader loads'
}
catch { Add-Row 'the toolkit' 'toolkit' 'Missing' '' "does not load: $($_.Exception.Message). Clone or update the toolkit repository and run the script from it." }

$bad = @($rows | Where-Object { $_.Status -in 'Missing', 'TooOld', 'Failed' }).Count
Write-Line "Summary: $(@($rows | Where-Object Status -EQ 'Ok').Count) in place, $(@($rows | Where-Object Status -EQ 'Installed').Count) installed, $(@($rows | Where-Object Status -EQ 'WouldInstall').Count) planned, $bad missing or failed."
$rows
if ($bad -gt 0) { exit 1 }
exit 0
