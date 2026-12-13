<#
.SYNOPSIS
    Creates the Host (A) records of the nodes, and of the cluster name (CNO) when the DNS servers have no secure dynamic updates, on the primary
    server of the zone.

.DESCRIPTION
    Phase 01 (Active Directory), Task 03. Microsoft Learn (Custom Active Directory configuration for your Azure Local instance, Required DNS
    records): when the DNS servers of the management network do not support secure dynamic updates, a Host (A) record is needed before the
    deployment for each machine, the cluster name object (CNO) and the Cluster Aware Updating client access point (VCO). With secure dynamic
    updates the records are made when the machines join, so the script then creates only the node records (harmless when the join makes them too)
    and leaves the cluster record to the deployment unless -Force is given.

    The records are made on the primary server of the zone, not on any DNS server of the list: a domain controller that holds no copy of the
    zone fails Add-DnsServerResourceRecordA. The script asks the DNS servers of networking.management.dns_servers for the SOA record of the zone
    (identity.active_directory.domain_fqdn) and takes its primary server (-DnsServer names one when the SOA cannot be read).

    Records made, from the file:
        node A records     nodes[].name  ->  the management address of the node (the address of the port with the role management, else
                           nodes[].management.ip_address)
        cluster (CNO)      cluster.name  ->  networking.management.infrastructure_pool.start, only when secure dynamic updates are off
                           (identity.active_directory.dns_secure_dynamic_updates is false, or not set and a DNS server is not a domain
                           controller), or with -Force
        client access point (VCO)   -ClientAccessPointName and -ClientAccessPointAddress, only when both are given: the name is chosen when
                           Cluster Aware Updating is set up, so the file has no key for it

    Idempotent. A record that exists with the same address is reported as AlreadyExists. A record that exists with another address is
    reported as Failed and left alone: the script never changes or deletes a record. -WhatIf changes nothing. PTR records are not created.

    With scenario.identity local_identity the instance has no Active Directory zone: the script does nothing and exits 0.

    The script asks nothing and signs in nowhere. It uses the account that runs it, or -Credential (a CIM session to the primary server), and
    needs the DnsServer module (Remote Server Administration Tools) and the right to create records in the zone.

    Values come only from infrastructure.yml (read through Import-AzlInfrastructure):
        scenario.identity
        identity.active_directory.domain_fqdn, .domain_controllers, .dns_secure_dynamic_updates
        networking.management.dns_servers, networking.management.infrastructure_pool.start
        nodes[].name, nodes[].network_adapters[].roles and .ip_address, nodes[].management.ip_address
        cluster.name

    Exit codes: 0 the records exist (created now, already there, planned under -WhatIf) or none are needed; 1 the DNS server could not be
    reached, the module is missing or a record could not be created or differs; 2 a value in the file is missing or not usable.

.PARAMETER InfrastructureFile
    The master infrastructure.yml (schema 5). Only the keys above are read; the whole file is not validated here.

.PARAMETER Credential
    Optional. The account that creates the records (a CIM session to the primary server). Without it the account that runs the script is used.

.PARAMETER DnsServer
    Optional. The server that holds the primary copy of the zone, when the SOA record cannot be read. Without it the primary server of the SOA is used.

.PARAMETER ClientAccessPointName
    Optional. The name of the Cluster Aware Updating client access point (VCO). Needs ClientAccessPointAddress.

.PARAMETER ClientAccessPointAddress
    Optional. The IPv4 address of the client access point. Needs ClientAccessPointName.

.PARAMETER Force
    Create the cluster record even when the DNS servers support secure dynamic updates.

.PARAMETER LogPath
    Optional. Also append the progress lines to this file. Keep it out of the repository.

.EXAMPLE
    ./New-DnsNodeRecords.ps1 -InfrastructureFile ./infrastructure.yml -WhatIf

    Shows the records that would be created and on which server. Creates nothing.
#>
#Requires -Version 7.0
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][string]$InfrastructureFile,
    [pscredential]$Credential,
    [string]$DnsServer,
    [string]$ClientAccessPointName,
    [string]$ClientAccessPointAddress,
    [switch]$Force,
    [string]$LogPath
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$logFile = $LogPath

$common = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..', '..', '..', '..', 'common'))
Import-Module ([IO.Path]::Combine($common, 'infrastructure', 'AzlInfrastructure.psm1')) -Force

function Write-Line([string]$Text) {
    Write-Information -MessageData $Text -InformationAction Continue
    if ($logFile) { Add-Content -LiteralPath $logFile -Value ('[{0:yyyy-MM-dd HH:mm:ss}] {1}' -f (Get-Date), $Text) -WhatIf:$false }
}
function Exit-InputProblem([string]$Message) { Write-Error $Message -ErrorAction Continue; exit 2 }
function Exit-Failed([string]$Message) { Write-Error $Message -ErrorAction Continue; exit 1 }
function Get-Field($Map, [string]$Key, $Default = $null) {
    if ($Map -is [System.Collections.IDictionary] -and $Map.Contains($Key) -and $null -ne $Map[$Key] -and "$($Map[$Key])" -ne '') { return $Map[$Key] }
    $Default
}
function Test-Ipv4([string]$Text) {
    $ip = $null
    [System.Net.IPAddress]::TryParse($Text, [ref]$ip) -and $ip.AddressFamily -eq [System.Net.Sockets.AddressFamily]::InterNetwork -and $Text -match '^\d{1,3}(\.\d{1,3}){3}$'
}
function Test-RecordName([string]$Text) { $Text -match '^[A-Za-z0-9]([A-Za-z0-9-]{0,61}[A-Za-z0-9])?$' }

# ---- the values, from infrastructure.yml only
try { $infra = Import-AzlInfrastructure -Path $InfrastructureFile -SkipValidation }
catch { Exit-InputProblem "Cannot read the infrastructure file: $($_.Exception.Message)" }

if (([string](Get-AzlInfrastructureValue -Infrastructure $infra -Path 'scenario.identity')).Trim().ToLowerInvariant() -eq 'local_identity') {
    Write-Line 'scenario.identity is local_identity: the instance has no Active Directory zone, so there are no records to create here.'
    exit 0
}
$directory = Get-AzlInfrastructureValue -Infrastructure $infra -Path 'identity.active_directory'
$zone = ([string](Get-Field $directory 'domain_fqdn' '')).Trim().TrimEnd('.')
if (-not $zone) { Exit-InputProblem 'identity.active_directory.domain_fqdn is missing. It is the DNS zone the records are created in.' }
$rawDns = Get-AzlInfrastructureValue -Infrastructure $infra -Path 'networking.management.dns_servers'
$dnsServers = @(@($rawDns) | Where-Object { $_ } | ForEach-Object { ([string]$_).Trim() })
if ($dnsServers.Count -eq 0 -and -not $DnsServer) { Exit-InputProblem 'networking.management.dns_servers is empty. The DNS servers are asked for the primary server of the zone (or give -DnsServer).' }
foreach ($s in $dnsServers) { if (-not (Test-Ipv4 $s)) { Exit-InputProblem "networking.management.dns_servers has '$s', which is not an IPv4 address." } }

# secure dynamic updates: the key, else true when every DNS server is a domain controller
$domainControllers = @(@(Get-Field $directory 'domain_controllers' @()) | Where-Object { $_ } | ForEach-Object { ([string]$_).Trim() })
$secureText = [string](Get-Field $directory 'dns_secure_dynamic_updates' '')
$secureUpdates =
if ($secureText.Trim().ToLowerInvariant() -in 'true', 'false') { $secureText.Trim().ToLowerInvariant() -eq 'true' }
elseif ($secureText.Trim()) { Exit-InputProblem "identity.active_directory.dns_secure_dynamic_updates '$secureText' is not true or false." }
else { ($dnsServers.Count -gt 0) -and (@($dnsServers | Where-Object { $_ -notin $domainControllers }).Count -eq 0) }
$wantCluster = (-not $secureUpdates) -or $Force

# the node records
$records = [System.Collections.Generic.List[object]]::new()
$rawNodes = Get-AzlInfrastructureValue -Infrastructure $infra -Path 'nodes'
$index = -1
foreach ($node in @(@($rawNodes) | Where-Object { $_ -is [System.Collections.IDictionary] })) {
    $index++
    $name = ([string](Get-Field $node 'name' '')).Trim()
    if (-not $name) { Exit-InputProblem "nodes[$index].name is missing." }
    if (-not (Test-RecordName $name)) { Exit-InputProblem "nodes[$index].name '$name' is not a valid host name." }
    $address = ''
    foreach ($adapter in @(@(Get-Field $node 'network_adapters' @()) | Where-Object { $_ -is [System.Collections.IDictionary] })) {
        $roles = @(@(Get-Field $adapter 'roles' @()) | ForEach-Object { ([string]$_).ToLowerInvariant() })
        if ('management' -in $roles -and (Get-Field $adapter 'ip_address')) { $address = ([string]$adapter['ip_address']).Trim(); break }
    }
    if (-not $address) { $address = ([string](Get-Field (Get-Field $node 'management') 'ip_address' '')).Trim() }
    if (-not $address) { Exit-InputProblem "nodes[$index] ($name) has no management address: set the ip_address of the port with the role management, or nodes[].management.ip_address." }
    if (-not (Test-Ipv4 $address)) { Exit-InputProblem "The management address '$address' of node '$name' is not an IPv4 address." }
    $records.Add([pscustomobject]@{ Name = $name; Address = $address; Kind = 'node' })
}
if ($records.Count -eq 0) { Exit-InputProblem 'nodes[] is empty. The machines whose records are created are listed there.' }

if ($wantCluster) {
    $clusterName = ([string](Get-AzlInfrastructureValue -Infrastructure $infra -Path 'cluster.name')).Trim()
    $clusterAddress = ([string](Get-AzlInfrastructureValue -Infrastructure $infra -Path 'networking.management.infrastructure_pool.start')).Trim()
    if (-not $clusterName) { Exit-InputProblem 'cluster.name is missing. It is the name of the cluster record (CNO).' }
    if (-not (Test-RecordName $clusterName)) { Exit-InputProblem "cluster.name '$clusterName' is not a valid host name." }
    if (-not $clusterAddress) { Exit-InputProblem 'networking.management.infrastructure_pool.start is missing. The cluster record points at the first infrastructure address.' }
    if (-not (Test-Ipv4 $clusterAddress)) { Exit-InputProblem "networking.management.infrastructure_pool.start '$clusterAddress' is not an IPv4 address." }
    $records.Add([pscustomobject]@{ Name = $clusterName; Address = $clusterAddress; Kind = 'cluster (CNO)' })
}
if ([bool]$ClientAccessPointName -xor [bool]$ClientAccessPointAddress) { Exit-InputProblem 'Give both -ClientAccessPointName and -ClientAccessPointAddress, or neither.' }
if ($ClientAccessPointName) {
    if (-not (Test-RecordName $ClientAccessPointName)) { Exit-InputProblem "-ClientAccessPointName '$ClientAccessPointName' is not a valid host name." }
    if (-not (Test-Ipv4 $ClientAccessPointAddress)) { Exit-InputProblem "-ClientAccessPointAddress '$ClientAccessPointAddress' is not an IPv4 address." }
    $records.Add([pscustomobject]@{ Name = $ClientAccessPointName; Address = $ClientAccessPointAddress; Kind = 'client access point (VCO)' })
}
if ($DnsServer -and $DnsServer -notmatch '^[A-Za-z0-9]([A-Za-z0-9.-]{0,251}[A-Za-z0-9])?$') { Exit-InputProblem "-DnsServer '$DnsServer' is not a host name or an address." }

if ($secureUpdates -and -not $Force) {
    Write-Line 'The DNS servers support secure dynamic updates: the cluster records are made when the machines join. Only the node records are created.'
}

# ---- preconditions (read only)
foreach ($cmd in 'Resolve-DnsName', 'Get-DnsServerResourceRecord', 'Add-DnsServerResourceRecordA', 'New-CimSession') {
    if (-not (Get-Command -Name $cmd -ErrorAction SilentlyContinue)) { Exit-Failed "$cmd was not found. Install the DnsServer module (Remote Server Administration Tools) or run the script on a DNS server." }
}

# ---- the primary server of the zone, from the SOA record
$primary = $DnsServer
if (-not $primary) {
    $reason = ''
    foreach ($server in $dnsServers) {
        try {
            $soa = @(Resolve-DnsName -Name $zone -Type SOA -Server $server -DnsOnly -ErrorAction Stop | Where-Object { $_.PSObject.Properties['PrimaryServer'] -and $_.PrimaryServer }) | Select-Object -First 1
            if ($soa) { $primary = ([string]$soa.PrimaryServer).Trim().TrimEnd('.'); break }
            $reason = "$server returned no SOA record for $zone"
        }
        catch { $reason = "$server : $($_.Exception.Message)" }
    }
    if (-not $primary) { Exit-Failed "The primary server of the zone $zone could not be found from the DNS servers of the file ($reason). Give it with -DnsServer." }
}
Write-Line "Zone $zone, primary server $primary."

$rows = [System.Collections.Generic.List[object]]::new()
function Add-Row([string]$Record, [string]$Action, [string]$Detail = '') {
    $rows.Add([pscustomobject][ordered]@{ Record = $Record; Action = $Action; Detail = $Detail })
    $tag = switch ($Action) { 'Failed' { '[failed]  ' } 'AlreadyExists' { '[exists]  ' } 'WouldCreate' { '[plan]    ' } default { '[created] ' } }
    Write-Line ("{0}{1}{2}" -f $tag, $Record, $(if ($Detail) { " ($Detail)" } else { '' }))
}

$session = $null
try {
    $sessionArgs = @{ ComputerName = $primary; ErrorAction = 'Stop' }
    if ($Credential) { $sessionArgs.Credential = $Credential }
    try { $session = New-CimSession @sessionArgs }
    catch { Exit-Failed "The primary server $primary could not be reached: $($_.Exception.Message)" }
    if (Get-Command -Name Get-DnsServerZone -ErrorAction SilentlyContinue) {
        try { $null = Get-DnsServerZone -CimSession $session -Name $zone -ErrorAction Stop }
        catch { Exit-Failed "$primary holds no copy of the zone ${zone}: $($_.Exception.Message)" }
    }
    foreach ($record in $records) {
        $label = "$($record.Name).$zone -> $($record.Address) ($($record.Kind))"
        try {
            $existing = @(Get-DnsServerResourceRecord -CimSession $session -ZoneName $zone -Name $record.Name -RRType A -ErrorAction SilentlyContinue)
            if ($existing.Count -gt 0) {
                $found = @($existing | ForEach-Object { [string]$_.RecordData.IPv4Address })
                if ($record.Address -in $found) { Add-Row $label 'AlreadyExists' }
                else { Add-Row $label 'Failed' "A record with another address exists ($($found -join ', ')); it is left alone. Correct it by hand if it is wrong." }
            }
            elseif ($PSCmdlet.ShouldProcess("zone $zone on $primary", "Create the A record $($record.Name) -> $($record.Address)")) {
                Add-DnsServerResourceRecordA -CimSession $session -ZoneName $zone -Name $record.Name -IPv4Address $record.Address -ErrorAction Stop | Out-Null
                Add-Row $label 'Created'
            }
            else { Add-Row $label 'WouldCreate' }
        }
        catch { Add-Row $label 'Failed' $_.Exception.Message }
    }
}
finally { if ($session) { Remove-CimSession -CimSession $session -ErrorAction SilentlyContinue } }

$failed = @($rows | Where-Object Action -EQ 'Failed').Count
Write-Line "Summary: $(@($rows | Where-Object Action -EQ 'Created').Count) created, $(@($rows | Where-Object Action -EQ 'AlreadyExists').Count) already existed, $(@($rows | Where-Object Action -EQ 'WouldCreate').Count) planned, $failed failed."
$rows
if ($failed -gt 0) { exit 1 }
exit 0
