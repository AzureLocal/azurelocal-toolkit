<#
.SYNOPSIS
    Phase 03, Task 04: tests from this management host that the BMC of every node and the outbound endpoints answer, with every address
    and name read from infrastructure.yml. Read only.

.DESCRIPTION
    Replaces the inline iDRAC accessibility test and the endpoint tests of the Task 04 page. Nothing in the script is a sample address.

    Tests, in order:
        BMC            for every nodes[].bmc.ip_address: TCP 443 (Failed when closed), TCP 22 (Warning when closed: SSH is not needed by the
                       toolkit), and an unauthenticated GET of /redfish/v1, the Redfish service root. Any HTTP answer, including 401, passes: it
                       shows the BMC web service is reachable. No login is used and nothing is sent to the BMC except that one GET.
        Azure          for every endpoint of the documented list of azure.location (AzlVerification.Endpoints.psm1, from Microsoft Learn): the
                       name resolves and the TCP port answers. A Required endpoint that fails is Failed; an Optional one is a Warning.
                       Only the Azure public cloud has a documented list (scenario.cloud public); for another cloud the script says so.
        Additional     every -AdditionalEndpoint (host or host:port, port 443 when left out): for example the endpoints your hardware vendor
                       lists. They are tested like the Azure endpoints and a failure is Failed.

    The tests run from the machine that runs the script, so run it from a host on the management network the nodes will use (or, where the
    site has no such host before the OS is installed, use Beacon on the node, the tool built for this check). The Microsoft Environment Checker
    is not run here.

    -WhatIf lists the tests and contacts nothing.

    Values come only from infrastructure.yml (read through Import-AzlInfrastructure):
        nodes[].name, nodes[].bmc.ip_address
        azure.location, scenario.cloud

    Exit codes: 0 no test failed (Warnings do not fail the run); 1 at least one test failed; 2 a value in the file is missing or not usable.

.PARAMETER InfrastructureFile
    The master infrastructure.yml (schema 5). Only the keys above are read; the whole file is not validated here.

.PARAMETER AdditionalEndpoint
    Optional. More endpoints to test, host or host:port (port 443 when left out).

.PARAMETER TimeoutSeconds
    Optional. How long the Redfish request waits. 5 to 120. Default 10.

.PARAMETER LogPath
    Optional. Also append the progress lines to this file. Keep it out of the repository.

.EXAMPLE
    ./Test-NetworkValidation.ps1 -InfrastructureFile ./infrastructure.yml -WhatIf

    Lists the tests that would run. Contacts nothing.
#>
#Requires -Version 7.0
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][string]$InfrastructureFile,
    [string[]]$AdditionalEndpoint,
    [ValidateRange(5, 120)][int]$TimeoutSeconds = 10,
    [string]$LogPath
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$logFile = $LogPath

$common = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..', '..', '..', '..', 'common'))
Import-Module ([IO.Path]::Combine($common, 'infrastructure', 'AzlInfrastructure.psm1')) -Force
Import-Module ([IO.Path]::Combine($common, 'arm-deployment', 'verification', 'AzlVerification.Endpoints.psm1')) -Force

function Write-Line([string]$Text) {
    Write-Information -MessageData $Text -InformationAction Continue
    if ($logFile) { Add-Content -LiteralPath $logFile -Value ('[{0:yyyy-MM-dd HH:mm:ss}] {1}' -f (Get-Date), $Text) -WhatIf:$false }
}
function Exit-InputProblem([string]$Message) { Write-Error $Message -ErrorAction Continue; exit 2 }
function Get-Field($Map, [string]$Key, $Default = $null) {
    if ($Map -is [System.Collections.IDictionary] -and $Map.Contains($Key) -and $null -ne $Map[$Key] -and "$($Map[$Key])" -ne '') { return $Map[$Key] }
    $Default
}
function Test-Ipv4([string]$Text) {
    $ip = $null
    [System.Net.IPAddress]::TryParse($Text, [ref]$ip) -and $ip.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork -and $Text -match '^\d{1,3}(\.\d{1,3}){3}$'
}

# ---- the values, from infrastructure.yml only
try { $infra = Import-AzlInfrastructure -Path $InfrastructureFile -SkipValidation }
catch { Exit-InputProblem "Cannot read the infrastructure file: $($_.Exception.Message)" }

$bmcs = [System.Collections.Generic.List[object]]::new()
$rawNodes = Get-AzlInfrastructureValue -Infrastructure $infra -Path 'nodes'
$index = -1
foreach ($node in @(@($rawNodes) | Where-Object { $_ -is [System.Collections.IDictionary] })) {
    $index++
    $name = ([string](Get-Field $node 'name' '')).Trim()
    if (-not $name) { Exit-InputProblem "nodes[$index].name is missing." }
    $address = ([string](Get-Field (Get-Field $node 'bmc') 'ip_address' '')).Trim()
    if (-not $address) { Write-Line "[skip]    $name has no bmc.ip_address: its BMC is not tested."; continue }
    if (-not (Test-Ipv4 $address)) { Exit-InputProblem "nodes[$index].bmc.ip_address '$address' is not an IPv4 address." }
    $bmcs.Add([pscustomobject]@{ Name = $name; Address = $address })
}

$cloud = ([string](Get-AzlInfrastructureValue -Infrastructure $infra -Path 'scenario.cloud')).Trim().ToLowerInvariant()
if (-not $cloud) { $cloud = 'public' }
$location = ([string](Get-AzlInfrastructureValue -Infrastructure $infra -Path 'azure.location')).Trim()
$endpoints = [System.Collections.Generic.List[object]]::new()
if ($cloud -eq 'public') {
    if (-not $location) { Exit-InputProblem 'azure.location is missing. It selects the regional endpoints that are tested.' }
    foreach ($e in @(Get-AzlEndpointSet -Location $location)) { $endpoints.Add([pscustomobject]@{ Group = 'Azure'; Host = $e.Host; Port = [int]$e.Port; Tier = $e.Tier; Note = $e.Group }) }
}
foreach ($extra in @($AdditionalEndpoint | Where-Object { $_ })) {
    if ($extra -notmatch '^(?<h>[A-Za-z0-9]([A-Za-z0-9.-]{0,251}[A-Za-z0-9])?)(:(?<p>\d{1,5}))?$') { Exit-InputProblem "-AdditionalEndpoint '$extra' is not host or host:port." }
    $port = if ($Matches['p']) { [int]$Matches['p'] } else { 443 }
    if ($port -lt 1 -or $port -gt 65535) { Exit-InputProblem "-AdditionalEndpoint '$extra' has a port outside 1 to 65535." }
    $endpoints.Add([pscustomobject]@{ Group = 'Additional'; Host = $Matches['h']; Port = $port; Tier = 'Required'; Note = 'given with -AdditionalEndpoint' })
}
if ($bmcs.Count -eq 0 -and $endpoints.Count -eq 0) { Exit-InputProblem 'There is nothing to test: no nodes[].bmc.ip_address and no endpoint list for this cloud. Give -AdditionalEndpoint or fill the BMC addresses.' }
if ($cloud -ne 'public') { Write-Line "scenario.cloud is ${cloud}: Microsoft documents the endpoint list for the Azure public cloud only, so no Azure endpoint is tested. Give your cloud's endpoints with -AdditionalEndpoint." }

# ---- -WhatIf: the plan, nothing is contacted
$planned = @($bmcs).Count * 3 + $endpoints.Count * 2
if (-not $PSCmdlet.ShouldProcess("$($bmcs.Count) BMC(s) and $($endpoints.Count) endpoint(s)", "Run $planned read only connectivity tests from this host")) {
    foreach ($b in $bmcs) { foreach ($t in 'TCP 443', 'TCP 22', 'Redfish service root') { [pscustomobject][ordered]@{ Group = 'BMC'; Target = "$($b.Name) $($b.Address)"; Test = $t; Result = 'WouldTest'; Detail = '' } } }
    foreach ($e in $endpoints) { foreach ($t in 'DNS', "TCP $($e.Port)") { [pscustomobject][ordered]@{ Group = $e.Group; Target = $e.Host; Test = $t; Result = 'WouldTest'; Detail = $e.Tier } } }
    Write-Line "$planned test(s) would run. Nothing was contacted."
    exit 0
}

$rows = [System.Collections.Generic.List[object]]::new()
function Add-Row([string]$Group, [string]$Target, [string]$Test, [string]$Result, [string]$Detail = '') {
    $rows.Add([pscustomobject][ordered]@{ Group = $Group; Target = $Target; Test = $Test; Result = $Result; Detail = $Detail })
    $tag = switch ($Result) { 'Passed' { '[pass]    ' } 'Warning' { '[warn]    ' } default { '[FAIL]    ' } }
    Write-Line ("{0}{1}  {2}: {3}{4}" -f $tag, $Target, $Test, $Result, $(if ($Detail) { " ($Detail)" } else { '' }))
}
function Test-Port([string]$Target, [int]$Port) {
    try { [bool](Test-NetConnection -ComputerName $Target -Port $Port -WarningAction SilentlyContinue -ErrorAction Stop).TcpTestSucceeded }
    catch { $false }
}

# ---- the BMCs
foreach ($b in $bmcs) {
    $target = "$($b.Name) $($b.Address)"
    $https = Test-Port $b.Address 443
    Add-Row 'BMC' $target 'TCP 443' $(if ($https) { 'Passed' } else { 'Failed' }) $(if (-not $https) { 'the BMC web service is not reachable from this host; check the route and the firewall to the BMC network' })
    $ssh = Test-Port $b.Address 22
    Add-Row 'BMC' $target 'TCP 22' $(if ($ssh) { 'Passed' } else { 'Warning' }) $(if (-not $ssh) { 'SSH is closed; the toolkit does not need it' })
    if (-not $https) { Add-Row 'BMC' $target 'Redfish service root' 'Failed' 'not tested, port 443 does not answer'; continue }
    try {
        $response = Invoke-WebRequest -Uri "https://$($b.Address)/redfish/v1" -Method Get -SkipCertificateCheck -TimeoutSec $TimeoutSeconds -UseBasicParsing -ErrorAction Stop
        Add-Row 'BMC' $target 'Redfish service root' 'Passed' "HTTP $([int]$response.StatusCode)"
    }
    catch {
        $http = $_.Exception.PSObject.Properties['Response']
        if ($http -and $http.Value) { Add-Row 'BMC' $target 'Redfish service root' 'Passed' "HTTP $([int]$http.Value.StatusCode): the BMC answered" }
        else { Add-Row 'BMC' $target 'Redfish service root' 'Failed' $_.Exception.Message }
    }
}

# ---- the endpoints
foreach ($e in $endpoints) {
    $bad = if ($e.Tier -eq 'Optional') { 'Warning' } else { 'Failed' }
    $resolved = $false
    try { $resolved = [bool](@(Resolve-DnsName -Name $e.Host -ErrorAction Stop).Count) } catch { $resolved = $false }
    Add-Row $e.Group $e.Host 'DNS' $(if ($resolved) { 'Passed' } else { $bad }) $(if (-not $resolved) { "the name does not resolve ($($e.Tier))" })
    $open = $resolved -and (Test-Port $e.Host $e.Port)
    Add-Row $e.Group $e.Host "TCP $($e.Port)" $(if ($open) { 'Passed' } else { $bad }) $(if (-not $open) { $(if ($resolved) { "the port does not answer ($($e.Tier))" } else { 'not tested, the name does not resolve' }) })
}

$failed = @($rows | Where-Object Result -EQ 'Failed').Count
Write-Line "Summary: $(@($rows | Where-Object Result -EQ 'Passed').Count) passed, $(@($rows | Where-Object Result -EQ 'Warning').Count) warning(s), $failed failed."
$rows
if ($failed -gt 0) { exit 1 }
exit 0
