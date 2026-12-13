#Requires -Version 7.0
<#
.SYNOPSIS
    Pre-cluster verification, category NETWORK (NW-): the file's network intents against the adapters the nodes really have, and the
    node side of the network (management, DNS, outbound path, proxy, drivers, leftovers).

.DESCRIPTION
    Harvested, not written from scratch: azl-toolkit 03-onprem-readiness phase-03-network-infrastructure task-04 Test-NetworkReadiness.ps1
    and task-03 firewall endpoint verification (outbound endpoints), 04-cluster-deployment phase-03-os-configuration task-03/04/05/06/09
    (static IP, DHCP, DNS, unused adapters) and the phase 03 verification (task-16, was task-13), the toolkit's stage 07 task 03
    (scripts/deploy/07-validation-handover) Test-NetworkConfiguration.ps1, and Microsoft Learn (azloc-2611) host-network-requirements and cloud-deployment-network-considerations.

    Real failure of the lab that is a check here: the RDMA operational check failed on a MANAGEMENT intent (NW-002): RDMA / Network
    Direct is only for the storage intent; asking for it on an intent whose adapters are not RDMA capable (or not operational) fails
    Network ATC's RDMA operational check after about 40 minutes.

    Contract with the engine: see AzlVerification.NodeCommon.psm1. Read only.
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'azure-local', 'AzlAzure.psm1'))
Import-Module ([IO.Path]::Combine($PSScriptRoot, 'AzlVerification.NodeCommon.psm1'))
# NW-005 calls Format-AzlEndpointNotTested; without this import the check fails with "not recognized" when the module is loaded on its own.
Import-Module ([IO.Path]::Combine($PSScriptRoot, 'AzlVerification.Endpoints.psm1'))

$script:Src = Get-AzlVerConstant Source
# A port that runs below 0.9 of the speed the file gives it (nodes[].network_adapters[].speed_gbps) is reported as a warning. Not a choice of a deployment:
# the Ethernet rates of IEEE 802.3 that sit next to each other differ by 20 percent or more (40 and 50, 25 and 10 Gb/s), so a port under 90 percent of its
# rate has come up at a lower rate, while the 10 percent left free takes the rounding of the measured speed to 0.1 Gbps.
$script:LinkSpeedToleranceFraction = 0.9

function ConvertTo-AzlVerMacKey {
    # A MAC address as 12 lower case hex digits, whatever separator the file or the node uses.
    param([AllowNull()][string]$Mac)
    (([string]$Mac) -replace '[^0-9A-Fa-f]', '').ToLowerInvariant()
}

function Format-AzlVerMac {
    param([AllowNull()][string]$Mac)
    $k = ConvertTo-AzlVerMacKey $Mac
    if ($k.Length -eq 12) { return (($k -split '(?<=\G.{2})(?!$)') -join ':').ToUpperInvariant() }
    return $k
}

function Get-AzlVerFilePort {
    <#
    .SYNOPSIS
        The ports of one node as the file spells them (nodes[].network_adapters[]): Name, Mac (normalised), Roles (lower case), Used (any role but unused),
        Slot, SpeedGbps, VlanId, Ip. Nothing here depends on how a vendor or an installer names a port.
    #>
    param($NodeInfo)
    if (-not $NodeInfo) { return @() }
    @(foreach ($a in @($NodeInfo.Adapters)) {
            $roles = @(ConvertTo-AzlVerList (Get-AzlProp $a 'roles' @()) | ForEach-Object { ([string]$_).ToLowerInvariant() })
            $vlan = Get-AzlProp $a 'vlan_id' $null
            [pscustomobject]@{
                Name = [string](Get-AzlProp $a 'name' ''); Mac = (ConvertTo-AzlVerMacKey ([string](Get-AzlProp $a 'mac_address' ''))); Roles = $roles
                Used = ($roles.Count -gt 0 -and 'unused' -notin $roles); Slot = [string](Get-AzlProp $a 'slot' ''); SpeedGbps = [double](Get-AzlProp $a 'speed_gbps' 0)
                VlanId = $(if ($null -ne $vlan -and "$vlan" -ne '') { [int]$vlan } else { $null }); Ip = [string](Get-AzlProp $a 'ip_address' '')
                VlanMode = ([string](Get-AzlProp $a 'vlan_mode' '')).ToLowerInvariant(); AllowedVlans = @(ConvertTo-AzlVerList (Get-AzlProp $a 'allowed_vlans' @()) | ForEach-Object { [int]$_ })
                SwitchName = [string](Get-AzlProp $a 'switch_port.switch' ''); SwitchPort = [string](Get-AzlProp $a 'switch_port.port' '')
                OsNameOverride = [string](Get-AzlProp $a 'os_name_override' '')
            }
        })
}

function Get-AzlVerOsReportMap {
    # node -> (MAC -> OS name) from the OS configuration report in the context, or $null when there is none.
    param([Parameter(Mandatory)]$Context)
    $report = Get-AzlProp $Context 'OsReport'
    if (-not $report) { return $null }
    $map = @{}
    foreach ($n in @(ConvertTo-AzlVerList (Get-AzlProp $report 'nodes' @()))) {
        $byMac = @{}
        foreach ($port in @(ConvertTo-AzlVerList (Get-AzlProp $n 'ports' @()))) {
            $mac = ConvertTo-AzlVerMacKey ([string](Get-AzlProp $port 'mac' ''))
            if ($mac) { $byMac[$mac] = [string](Get-AzlProp $port 'osName' '') }
        }
        $map[[string](Get-AzlProp $n 'name' '')] = $byMac
    }
    return $map
}

function Find-AzlVerNic {
    <#
    .SYNOPSIS
        The NIC of the node's snapshot that a port of the file is. With the node of the file (-Node) and a MAC in the file, by MAC: the file's name and the OS name
        are two different things and may differ per vendor, slot and node. Without a MAC in the file, by name (case insensitive), or $null.
    #>
    param($Nics, [string]$Name, $Node)
    if ($Node) {
        $port = @(Get-AzlVerFilePort $Node | Where-Object { $_.Name -ieq $Name -and $_.Mac }) | Select-Object -First 1
        if ($port) { return (@(ConvertTo-AzlVerList $Nics | Where-Object { (ConvertTo-AzlVerMacKey ([string](Get-AzlProp $_ 'mac' ''))) -eq $port.Mac }) | Select-Object -First 1) }
    }
    @(ConvertTo-AzlVerList $Nics | Where-Object { [string](Get-AzlProp $_ 'n' '') -ieq $Name }) | Select-Object -First 1
}
function ConvertFrom-AzlVerCidr {
    <# An IPv4 CIDR as Net, Last and Len (unsigned 64-bit arithmetic), or $null when it is not one. #>
    param([AllowNull()][string]$Cidr)
    if ([string]$Cidr -notmatch '^(\d{1,3}(?:\.\d{1,3}){3})/(\d{1,2})$') { return $null }
    $len = [int]$Matches[2]; $ip = $null
    if ($len -gt 32 -or -not [Net.IPAddress]::TryParse($Matches[1], [ref]$ip)) { return $null }
    $b = $ip.GetAddressBytes()
    $v = ([uint64]$b[0] -shl 24) + ([uint64]$b[1] -shl 16) + ([uint64]$b[2] -shl 8) + [uint64]$b[3]
    $size = [uint64][math]::Pow(2, 32 - $len)
    $net = $v - ($v % $size)
    [pscustomobject]@{ Net = $net; Last = $net + $size - 1; Len = $len; Text = $Cidr }
}

function ConvertTo-AzlVerIpNumber {
    param([AllowNull()][string]$Address)
    $ip = $null
    if (-not [Net.IPAddress]::TryParse([string]$Address, [ref]$ip) -or $ip.AddressFamily -ne 'InterNetwork') { return $null }
    $b = $ip.GetAddressBytes()
    ([uint64]$b[0] -shl 24) + ([uint64]$b[1] -shl 16) + ([uint64]$b[2] -shl 8) + [uint64]$b[3]
}

function Test-AzlVerIpInCidr {
    param([AllowNull()][string]$Address, [AllowNull()][string]$Cidr)
    $c = ConvertFrom-AzlVerCidr $Cidr; $n = ConvertTo-AzlVerIpNumber $Address
    if (-not $c -or $null -eq $n) { return $false }
    return ($n -ge $c.Net -and $n -le $c.Last)
}

function Test-AzlVerCidrOverlap {
    param([AllowNull()][string]$A, [AllowNull()][string]$B)
    $x = ConvertFrom-AzlVerCidr $A; $y = ConvertFrom-AzlVerCidr $B
    if (-not $x -or -not $y) { return $false }
    return ($x.Net -le $y.Last -and $y.Net -le $x.Last)
}

function Get-AzlVerVlanPlan {
    <#
    .SYNOPSIS
        The VLAN plan of the file, as the file spells it: networking.vlans[] (Name, Id, Subnet, Purpose), the storage networks (networking.storage.networks[] and
        networking.cluster_networks[]: Name, Adapter, VlanId, Subnet), the logical networks, the management network, and the compute VLAN ids (vlans[] and logical
        networks whose purpose is compute). The file is the authority; the gate cannot read the switches.
    #>
    param([Parameter(Mandatory)]$Context)
    $infra = Get-AzlVerInfra $Context
    $vlans = @(foreach ($v in (ConvertTo-AzlVerList (Get-AzlProp $infra 'networking.vlans' @()))) {
            $id = Get-AzlProp $v 'id' $null
            [pscustomobject]@{ Name = [string](Get-AzlProp $v 'name' ''); Id = $(if ($null -ne $id -and "$id" -ne '') { [int]$id } else { $null }); Subnet = [string](Get-AzlProp $v 'subnet' ''); Purpose = ([string](Get-AzlProp $v 'purpose' '')).ToLowerInvariant() }
        })
    $storage = @(foreach ($src in 'networking.storage.networks', 'networking.cluster_networks') {
            foreach ($s in (ConvertTo-AzlVerList (Get-AzlProp $infra $src @()))) {
                $id = Get-AzlProp $s 'vlan_id' $null
                [pscustomobject]@{ Name = [string](Get-AzlProp $s 'name' ''); Adapter = [string](Get-AzlProp $s 'adapter' ''); VlanId = $(if ($null -ne $id -and "$id" -ne '') { [int]$id } else { $null }); Subnet = [string](Get-AzlProp $s 'subnet' ''); From = $src }
            }
        })
    $logical = @(foreach ($l in (ConvertTo-AzlVerList (Get-AzlProp $infra 'networking.logical_networks' @()))) {
            $id = Get-AzlProp $l 'vlan_id' $null
            [pscustomobject]@{ Name = [string](Get-AzlProp $l 'name' ''); VlanId = $(if ($null -ne $id -and "$id" -ne '') { [int]$id } else { $null }); Prefix = [string](Get-AzlProp $l 'address_prefix' ''); Purpose = ([string](Get-AzlProp $l 'purpose' '')).ToLowerInvariant() }
        })
    $compute = @((@($vlans | Where-Object { $_.Purpose -eq 'compute' -and $null -ne $_.Id } | ForEach-Object { $_.Id }) + @($logical | Where-Object { $_.Purpose -eq 'compute' -and $_.VlanId -gt 0 } | ForEach-Object { $_.VlanId })) | Select-Object -Unique)
    $mv = Get-AzlProp $infra 'networking.management.vlan_id' $null
    [pscustomobject]@{
        Vlans = $vlans; Storage = $storage; Logical = $logical; ComputeVlans = $compute
        MgmtSubnet = [string](Get-AzlProp $infra 'networking.management.subnet' ''); MgmtHostVlan = $(if ($null -ne $mv -and "$mv" -ne '') { [int]$mv } else { $null })
        MgmtGateway = [string](Get-AzlProp $infra 'networking.management.gateway' '')
        DnsServers = @(ConvertTo-AzlVerList (Get-AzlProp $infra 'networking.management.dns_servers' @()) | ForEach-Object { [string]$_ })
        PoolStart = [string](Get-AzlProp $infra 'networking.management.infrastructure_pool.start' ''); PoolEnd = [string](Get-AzlProp $infra 'networking.management.infrastructure_pool.end' '')
        DomainControllers = @(ConvertTo-AzlVerList (Get-AzlProp $infra 'identity.active_directory.domain_controllers' @()) | ForEach-Object { [string]$_ })
    }
}

function Get-AzlVerMgmtVlan {
    <# The vlans[] entry the management subnet belongs to: Entries (all that equal or contain it) so the caller can say none or more than one. #>
    param([Parameter(Mandatory)]$Plan)
    $m = ConvertFrom-AzlVerCidr $Plan.MgmtSubnet
    if (-not $m) { return @() }
    @($Plan.Vlans | Where-Object { $c = ConvertFrom-AzlVerCidr $_.Subnet; $c -and $m.Net -ge $c.Net -and $m.Last -le $c.Last })
}

function Get-AzlVerPortSwitchExpectation {
    <#
    .SYNOPSIS
        What the file says the switch port of one adapter must be: Mode (access, trunk or not stated), the VLAN ids it must carry and where each comes from.
        Host tag = what the NIC itself must tag (0 for an access port).
    #>
    param([Parameter(Mandatory)]$Port, [Parameter(Mandatory)]$Plan, $MgmtVlanId)
    $own = $Port.VlanId
    $hostTag = switch ($Port.VlanMode) { 'access' { 0 } default { if ($null -ne $own) { [int]$own } else { 0 } } }
    $vlansNeeded = [System.Collections.Generic.List[int]]::new()
    $why = [System.Collections.Generic.List[string]]::new()
    if ($null -ne $own -and [int]$own -gt 0) { $vlansNeeded.Add([int]$own); $why.Add("port vlan_id $own") }
    if ('management' -in $Port.Roles -and $null -ne $MgmtVlanId -and [int]$MgmtVlanId -notin $vlansNeeded) { $vlansNeeded.Add([int]$MgmtVlanId); $why.Add("management VLAN $MgmtVlanId") }
    foreach ($s in @($Plan.Storage | Where-Object { $_.Adapter -ieq $Port.Name -and $null -ne $_.VlanId })) { if ([int]$s.VlanId -notin $vlansNeeded) { $vlansNeeded.Add([int]$s.VlanId); $why.Add("storage network $($s.Name) VLAN $($s.VlanId)") } }
    if ('compute' -in $Port.Roles -and -not @($Port.AllowedVlans).Count) { foreach ($c in $Plan.ComputeVlans) { if ([int]$c -notin $vlansNeeded) { $vlansNeeded.Add([int]$c); $why.Add("compute VLAN $c") } } }
    foreach ($a in $Port.AllowedVlans) { if ([int]$a -notin $vlansNeeded) { $vlansNeeded.Add([int]$a); $why.Add("allowed_vlans $a") } }
    $mode = if ($Port.VlanMode -eq 'access') { 'access' } elseif ($Port.VlanMode -eq 'tagged' -or $vlansNeeded.Count -gt 1 -or $hostTag -gt 0) { 'trunk' } else { 'not stated (untagged)' }
    [pscustomobject]@{ Mode = $mode; Vlans = @($vlansNeeded | Sort-Object); HostTag = $hostTag; Why = $why.ToArray() }
}

function Get-AzlVerificationSwitchPortChecklist {
    <#
    .SYNOPSIS
        The switch port checklist: for every adapter of the file with switch_port data, the switch, the port, the node and file port, the mode and the VLANs the
        file expects on it. The gate cannot read a switch; this is what a person verifies there. Part of report.json (switchPortChecklist) and summary.md.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)]$Context)
    $plan = Get-AzlVerVlanPlan $Context
    $mgmt = @(Get-AzlVerMgmtVlan $plan)
    $mgmtId = if ($mgmt.Count -eq 1) { $mgmt[0].Id } else { $null }
    foreach ($n in (Get-AzlVerNodeList $Context)) {
        foreach ($p in @(Get-AzlVerFilePort $n | Where-Object { $_.Used -and $_.SwitchName })) {
            $e = Get-AzlVerPortSwitchExpectation -Port $p -Plan $plan -MgmtVlanId $mgmtId
            [pscustomobject]@{ switch = $p.SwitchName; port = $p.SwitchPort; node = $n.Name; filePort = $p.Name; mac = (Format-AzlVerMac $p.Mac); roles = ($p.Roles -join '+'); expectedMode = $e.Mode; expectedVlans = @($e.Vlans); hostTag = $e.HostTag; source = ($e.Why -join '; ') }
        }
    }
}

function Get-AzlVerIntentAdapter {
    param($Intent)
    @($Intent | ForEach-Object { $_.Adapters } | ForEach-Object { $_ })
}

function Get-AzlVerificationCheckDefinition {
    <#
    .SYNOPSIS
        The check definitions of the NETWORK category (NW-001 to NW-016).
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'The per node script blocks take the one signature (Name, Data, NodeInfo) whether a check needs all three or not.')]
    [CmdletBinding()]
    param()
    $defs = [System.Collections.Generic.List[object]]::new()
    $hasIntents = { param($Context) if (@(Get-AzlVerIntent $Context).Count) { $true } else { $false } }

    $defs.Add((New-AzlVerDefinition -Id 'NW-001' -Category network -Title 'Intents against adapters: every adapter of every intent exists under the same name on every node, link up, at least two per intent' `
                -Source "$($script:Src.HostNet); $($script:Src.NetPlan) (Decision 6, 7); azl-toolkit phase-03-os-configuration task-03 network step of Set-AzureLocalNodeConfiguration.ps1 / task-16 (was task-13) Task0304_StaticIP" -Run {
                param($Context)
                $intents = @(Get-AzlVerIntent $Context)
                if (-not $intents.Count) { return New-AzlVerResult Failed 'networking.intents is empty: the deployment needs at least one network intent.' 'Define the intents in infrastructure.yml (networking.intents).' }
                $nodeCount = @(Get-AzlVerNodeList $Context).Count
                # File-only findings first, once.
                foreach ($i in $intents) {
                    $count = @($i.Adapters).Count
                    if ($count -eq 0) { New-AzlVerResult Failed "Intent $($i.Name) has no adapter." "Add adapters to networking.intents[$($i.Name)].adapters." -Evidence "intent=$($i.Name)" }
                    elseif ($count -lt 2 -and 'storage' -in $i.Traffic -and $nodeCount -gt 1) { New-AzlVerResult Warning "The storage intent $($i.Name) has one adapter: no fault tolerance (Learn: at least two ports per intent recommended; a storage intent needs at least two for the multi-node storage networks)." "Add a second adapter to networking.intents[$($i.Name)].adapters." -Evidence "adapters=$($i.Adapters -join ',')" }
                    elseif ($count -lt 2) { New-AzlVerResult Warning "Intent $($i.Name) has one adapter (Learn recommends at least two for resiliency)." "Add a second adapter to networking.intents[$($i.Name)].adapters unless this is a deliberate single-port design." -Evidence "adapters=$($i.Adapters -join ',')" }
                }
                $all = @(Get-AzlVerIntentAdapter $intents)
                $dup = @($all | Group-Object | Where-Object { $_.Count -gt 1 } | ForEach-Object { $_.Name })
                if ($dup) { New-AzlVerResult Failed "Adapter(s) $(Join-AzlVerList $dup) are in more than one intent." 'Each adapter belongs to exactly one intent: fix networking.intents[].adapters.' -Evidence ($dup -join ',') }
                Invoke-AzlVerPerNode -Context $Context -Section 'GetAdapters' -Body {
                    param($Name, $D, $N)
                    $nics = @(ConvertTo-AzlVerList (Get-AzlProp $D 'nics' @()))
                    $problems = @()
                    foreach ($i in $intents) {
                        foreach ($a in $i.Adapters) {
                            $nic = Find-AzlVerNic $nics $a $N
                            if (-not $nic) { $problems += "adapter '$a' of intent $($i.Name) does not exist (the node has: $(Join-AzlVerList @($nics | ForEach-Object { $_.n })))" }
                            elseif ([string]$nic.st -ne 'Up') { $problems += "adapter '$a' of intent $($i.Name) is $($nic.st), not Up" }
                        }
                    }
                    if ($problems) { New-AzlVerResult Failed "${Name}: $($problems -join '; '). Network ATC takes the adapter names from the deployment, so they must exist and be identical on every node." 'Fix networking.intents[].adapters (it names ports of nodes[].network_adapters[].name, which the tools find on the node by MAC), correct the MAC of the port in the file, and connect the cables of the adapters that are not Up. To give the adapters a name of your choice, set os_name_override on the port and run the OS configuration NicNames step (opt-in).' -Node $Name -Evidence ($problems -join ' | ') }
                    else { New-AzlVerResult Passed "$Name has all $($all.Count) intent adapters, each Up." -Node $Name -Evidence "adapters=$($all -join ',')" }
                }
            }))

    $defs.Add((New-AzlVerDefinition -Id 'NW-002' -Category network -Title 'RDMA (Network Direct) only on the storage intent, on adapters that are RDMA capable; never required on management or compute' `
                -Source "$($script:Src.NetPlan) (Decision 6: Network Direct); $($script:Src.HostNet); lab failure: RDMA operational check failed on a management intent" -Applies $hasIntents -Run {
                param($Context)
                $intents = @(Get-AzlVerIntent $Context)
                Invoke-AzlVerPerNode -Context $Context -Section 'GetAdapters' -Body {
                    param($Name, $D, $N)
                    $nics = @(ConvertTo-AzlVerList (Get-AzlProp $D 'nics' @()))
                    $failed = @(); $warned = @(); $ok = 0
                    foreach ($i in $intents) {
                        $isStorage = ('storage' -in $i.Traffic)
                        $wantRdma = Test-AzlVerNetworkDirect $i
                        foreach ($a in $i.Adapters) {
                            $nic = Find-AzlVerNic $nics $a $N
                            if (-not $nic) { continue }   # NW-001 reports it
                            $capable = [bool](Get-AzlProp $nic 'rdmaCapable' $false)
                            $enabled = [bool](Get-AzlProp $nic 'rdmaEnabled' $false)
                            $op = Get-AzlProp $nic 'rdmaOp' $null
                            if ($isStorage) {
                                if ($wantRdma -and -not $capable) { $failed += "storage intent $($i.Name): '$a' ($($nic.desc)) is not RDMA capable (Get-NetAdapterRdma shows none) but Network Direct is on" }
                                elseif (-not $wantRdma) { $warned += "storage intent $($i.Name): Network Direct is off, so storage traffic runs without RDMA (supported but slower)" }
                                else { $ok++ }
                            }
                            else {
                                if ($wantRdma -and -not $capable) { $failed += "intent $($i.Name) ($($i.Traffic -join '+')): Network Direct is Enabled but '$a' ($($nic.desc)) is not RDMA capable, so Network ATC's RDMA operational check fails" }
                                elseif ($wantRdma) { $warned += "intent $($i.Name) ($($i.Traffic -join '+')): RDMA is not needed for $($i.Traffic -join '+') traffic; only the storage intent uses it" }
                                elseif ($enabled -and $op -eq $false) { $warned += "'$a' of intent $($i.Name): RDMA is enabled on the adapter but not operational; set Network Direct to Disabled for this intent so the operational check is not asked" }
                                else { $ok++ }
                            }
                        }
                    }
                    $fix = 'In infrastructure.yml set networking.intents[<management or compute intent>].overrides.adapter.network_direct: false (RDMA belongs to the storage intent only); on the node: Disable-NetAdapterRdma -Name <adapter> for an adapter that is RDMA capable but not needed.'
                    if ($failed) { New-AzlVerResult Failed "${Name}: $($failed -join '; ')." $fix -Node $Name -Evidence ($failed -join ' | ') }
                    elseif ($warned) { New-AzlVerResult Warning "${Name}: $($warned -join '; ')." $fix -Node $Name -Evidence ($warned -join ' | ') }
                    else { New-AzlVerResult Passed "$Name's intents match RDMA: storage adapters are RDMA capable, management and compute ask for none." -Node $Name }
                }
            }))

    $defs.Add((New-AzlVerDefinition -Id 'NW-003' -Category network -Title 'Link speed: at least 10 Gbps for compute and storage, the adapters of an intent run at one speed on every node' `
                -Source "$($script:Src.HostNet); $($script:Src.NetPlan) (Decision 6)" -Applies $hasIntents -Run {
                param($Context)
                $intents = @(Get-AzlVerIntent $Context)
                $min = [double](Get-AzlVerSetting $Context 'verificationMinLinkGbps')
                $seen = @{}
                Invoke-AzlVerPerNode -Context $Context -Section 'GetAdapters' -Body {
                    param($Name, $D, $N)
                    $nics = @(ConvertTo-AzlVerList (Get-AzlProp $D 'nics' @()))
                    $problems = @(); $warnings = @(); $shown = @()
                    foreach ($i in $intents) {
                        $speeds = @()
                        foreach ($a in $i.Adapters) {
                            $nic = Find-AzlVerNic $nics $a $N
                            if (-not $nic) { continue }
                            $g = [math]::Round([double](Get-AzlProp $nic 'speed' 0) / 1e9, 1)
                            $speeds += $g; $shown += "$a=${g}G"
                            if (-not $seen.ContainsKey($a)) { $seen[$a] = @{} }
                            $seen[$a][$Name] = $g
                            $needs10 = ('storage' -in $i.Traffic) -or ('compute' -in $i.Traffic)
                            if ($needs10 -and $g -lt $min) { $problems += "'$a' of intent $($i.Name) runs at ${g} Gbps (Learn: at least $min Gbps for compute and storage)" }
                            elseif (-not $needs10 -and $g -lt 1) { $warnings += "'$a' of intent $($i.Name) runs at ${g} Gbps" }
                        }
                        if (@($speeds | Select-Object -Unique).Count -gt 1) { $problems += "the adapters of intent $($i.Name) run at different speeds ($($speeds -join ', ') Gbps); Learn: adapters in an intent must be symmetric" }
                    }
                    if ($problems) { New-AzlVerResult Failed "${Name}: $($problems -join '; ')." 'Use adapters of the same speed in an intent, at least 10 Gbps for compute and storage; check cables, transceivers and switch ports (Get-NetAdapter | ft Name, LinkSpeed).' -Node $Name -Evidence ($shown -join ',') }
                    elseif ($warnings) { New-AzlVerResult Warning "${Name}: $($warnings -join '; ')." 'Check the cable and the switch port.' -Node $Name -Evidence ($shown -join ',') }
                    else { New-AzlVerResult Passed "$Name's intent adapters run at $($shown -join ', ')." -Node $Name -Evidence ($shown -join ',') }
                }
                foreach ($a in $seen.Keys) { if (@($seen[$a].Values | Select-Object -Unique).Count -gt 1) { New-AzlVerResult Warning "Adapter '$a' runs at different speeds on the nodes: $((@($seen[$a].GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)G" })) -join ', ')." 'Use the same adapter model and speed on every node.' -Evidence $a } }
            }))

    $defs.Add((New-AzlVerDefinition -Id 'NW-004' -Category network -Title 'Management network: the management adapter has the file''s address, a static IP and the default gateway, and the gateway and DNS servers answer' `
                -Source "$($script:Src.NetPlan) (Node and cluster IP assignment, DNS server and Management IP pool considerations); azl-toolkit phase-03-os-configuration task-03/04 and task-16 (was task-13) Task0304_StaticIP" -Run {
                param($Context)
                $infra = Get-AzlVerInfra $Context
                $gateway = [string](Get-AzlProp $infra 'networking.management.gateway' '')
                Invoke-AzlVerPerNode -Context $Context -Section 'GetAdapters' -Body {
                    param($Name, $D, $N)
                    $mgmtIp = [string]$N.ManagementIp
                    $nics = @(ConvertTo-AzlVerList (Get-AzlProp $D 'nics' @()))
                    $problems = @(); $warnings = @()
                    $owner = $null
                    if ($mgmtIp) { $owner = @($nics | Where-Object { $mgmtIp -in @(ConvertTo-AzlVerList (Get-AzlProp $_ 'ips' @())) }) | Select-Object -First 1 }
                    if (-not $mgmtIp) { $problems += 'the file has no management address for this node' }
                    elseif (-not $owner) { $problems += "no adapter holds the management address $mgmtIp of the file (the node has: $(Join-AzlVerList @($nics | ForEach-Object { "$($_.n)=$(@($_.ips) -join '/')" }))" }
                    else {
                        if ([string](Get-AzlProp $owner 'dhcp' '') -eq 'Enabled') { $problems += "DHCP is enabled on '$($owner.n)' (Learn: static addresses for the management network)" }
                        $gw = @(ConvertTo-AzlVerList (Get-AzlProp $owner 'gw' @()))
                        if ($gateway -and $gw.Count -and $gateway -notin $gw) { $problems += "the default gateway of '$($owner.n)' is $($gw -join ', '), the file says $gateway" }
                        elseif ($gateway -and -not $gw.Count) { $problems += "'$($owner.n)' has no default gateway" }
                        if (@($owner.ips).Count -gt 1) { $problems += "'$($owner.n)' has more than one IPv4 address ($(@($owner.ips) -join ', ')); the network validator fails an adapter with two addresses" }
                    }
                    $probes = Get-AzlVerNodeData -Context $Context -Node $Name -Section 'GetProbes'
                    if ($probes.Ok) {
                        $dns = @(ConvertTo-AzlVerList (Get-AzlProp $probes.Data 'tcp' @()) | Where-Object { $_.p -eq 53 })
                        $down = @($dns | Where-Object { -not $_.ok })
                        if ($dns.Count -and $down.Count -eq $dns.Count) { $problems += "no DNS server answers on TCP 53 ($(Join-AzlVerList @($down | ForEach-Object { $_.h })))" }
                        elseif ($down.Count) { $warnings += "DNS server(s) $(Join-AzlVerList @($down | ForEach-Object { $_.h })) do not answer on TCP 53" }
                        $gwp = @(ConvertTo-AzlVerList (Get-AzlProp $probes.Data 'ping' @()) | Where-Object { $_.a -eq $gateway })
                        if ($gwp.Count -and -not $gwp[0].ok) { $warnings += "the default gateway $gateway does not answer ping (the Environment Checker tests ICMP from the management range to the gateway)" }
                    }
                    if ($problems) { New-AzlVerResult Failed "${Name}: $($problems -join '; ')." 'Fix the management adapter with the OS configuration (StaticIp, Dhcp and Dns steps) or the addresses in the file; open DNS (53) and ICMP from the management subnet.' -Node $Name -Evidence ($problems -join ' | ') }
                    elseif ($warnings) { New-AzlVerResult Warning "${Name}: $($warnings -join '; ')." 'Allow ICMP echo on the gateway and TCP 53 to the DNS servers for the management subnet.' -Node $Name -Evidence ($warnings -join ' | ') }
                    else { New-AzlVerResult Passed "$Name holds $mgmtIp on '$($owner.n)' (static, gateway $gateway) and reaches DNS and the gateway." -Node $Name -Evidence "ip=$mgmtIp" }
                }
            }))

    $defs.Add((New-AzlVerDefinition -Id 'NW-005' -Category network -Title 'Nodes reach the documented outbound endpoints (443, and 80 for revocation lists), directly or through the proxy' `
                -Source "$($script:Src.Firewall) (consolidated endpoint list of the region); $($script:Src.EnvChecker) (connectivity validator, RD-002, covers them again); AzlVerification.Endpoints.psm1" `
                -Applies { param($Context) if ([string](Get-AzlProp (Get-AzlVerInfra $Context) 'scenario.connectivity' 'connected') -ne 'connected') { $false } elseif ([string](Get-AzlProp (Get-AzlVerInfra $Context) 'scenario.cloud' 'public') -ne 'public') { 'The documented endpoint lists are for the Azure public cloud; this design uses another cloud (the lists for it are on the Learn firewall page).' } else { $true } } -Run {
                param($Context)
                $set = @(Get-AzlVerEndpointList $Context)
                $location = [string](Get-AzlProp (Get-AzlVerInfra $Context) 'azure.location' '')
                Invoke-AzlVerPerNode -Context $Context -Section 'GetProbes' -Body {
                    param($Name, $D, $N)
                    $web = @(ConvertTo-AzlVerList (Get-AzlProp $D 'https' @()))
                    $tcp = @(ConvertTo-AzlVerList (Get-AzlProp $D 'tcp' @()))
                    $result = foreach ($e in $set) {
                        $row = if ($e.Port -eq 443) { $web | Where-Object { [string]$_.u -eq "https://$($e.Host)" } | Select-Object -First 1 } else { $tcp | Where-Object { [string]$_.h -eq $e.Host -and [int]$_.p -eq $e.Port } | Select-Object -First 1 }
                        [pscustomobject]@{ Host = $e.Host; Port = $e.Port; Tier = $e.Tier; Row = $row }
                    }
                    $missing = @($result | Where-Object { -not $_.Row })
                    if ($missing.Count -eq $result.Count) { return New-AzlVerResult Skipped "$Name returned no endpoint probe." 'Run the verification again; if it persists, run Invoke-AzStackHciConnectivityValidation on the node (RD-002).' -Node $Name }
                    if ($missing.Count) { return New-AzlVerResult Skipped "$Name did not probe $($missing.Count) of $($result.Count) documented endpoint(s) ($(Join-AzlVerList @($missing | Select-Object -First 5 | ForEach-Object { $_.Host }))), so they were not verified." 'Run the verification again.' -Node $Name }
                    $bad = @($result | Where-Object { -not [bool]$_.Row.ok })
                    $badRequired = @($bad | Where-Object { $_.Tier -ne 'Optional' })
                    $shown = { param($list) Join-AzlVerList @($list | ForEach-Object { "$($_.Host):$($_.Port) ($($why = [string](Get-AzlProp $_.Row 'err' ''); if ($why) { $why } else { 'no answer' }))" }) }
                    $note = Format-AzlEndpointNotTested -Location $location
                    $fix = 'Open the endpoints on the firewall or proxy (Learn: Firewall requirements for Azure Local, the consolidated endpoint list of the region); a name that does not resolve needs DNS forwarding to a resolver that answers external names. TLS inspection is not supported.'
                    if ($badRequired.Count) { New-AzlVerResult Failed "$Name cannot reach $($badRequired.Count) of $($result.Count) documented endpoints: $(& $shown $badRequired). $note" $fix -Node $Name -Evidence "failed=$($badRequired.Count) of $($result.Count)" }
                    elseif ($bad.Count) { New-AzlVerResult Warning "$Name cannot reach the optional documented endpoint(s) $(& $shown $bad) (revocation lists, previous URLs and alternatives are optional in the list). $note" $fix -Node $Name }
                    else { New-AzlVerResult Passed "$Name reaches all $($result.Count) documented endpoints. $note" -Node $Name -Evidence "endpoints=$($result.Count)" }
                }
            }))
    $defs.Add((New-AzlVerDefinition -Id 'NW-006' -Category network -Title 'Proxy: the node''s proxy settings follow the file (none for a direct path; the file''s proxy for a proxy path; no PAC, no credentials)' `
                -Source "$($script:Src.NetPlan) (Proxy requirements); $($script:Src.Firewall)" -Run {
                param($Context)
                $infra = Get-AzlVerInfra $Context
                $path = [string](Get-AzlProp $infra 'scenario.outbound_path' 'direct')
                $url = [string](Get-AzlProp $infra 'networking.outbound.proxy.url' '')
                $wantProxy = $path -in 'proxy', 'proxy_arc_gateway'
                if ($wantProxy -and -not $url) { New-AzlVerResult Failed "scenario.outbound_path is $path but networking.outbound.proxy.url is empty." 'Set networking.outbound.proxy.url (for example http://proxy.example.test:3128).' }
                if ($url -match '(?i)\.pac(\?|$)' -or $url -match '@') { New-AzlVerResult Failed 'The proxy URL is a PAC file or carries credentials. Learn: PAC files and authenticated proxies are not supported.' 'Use a plain http://host:port proxy without credentials.' }
                Invoke-AzlVerPerNode -Context $Context -Section 'GetAdapters' -Body {
                    param($Name, $D, $N)
                    $p = Get-AzlProp $D 'proxy' $null
                    $winhttp = [string](Get-AzlProp $p 'winhttp' '')
                    $direct = ($winhttp -match '(?i)Direct access \(no proxy server\)') -or (-not $winhttp)
                    $envp = (@([string](Get-AzlProp $p 'envHttps' ''), [string](Get-AzlProp $p 'envHttp' '')) | Where-Object { $_ }) -join ','
                    $ie = [string](Get-AzlProp $p 'wininet' '')
                    if (-not $wantProxy) {
                        if (-not $direct -or $envp -or $ie) { New-AzlVerResult Warning "$Name has a proxy set ($(@(if (-not $direct) { 'WinHTTP' }; if ($envp) { 'environment' }; if ($ie) { 'WinINET' }) -join ', ')) but the file's outbound path is $path." 'Clear it if the path is direct: netsh winhttp reset proxy (and remove HTTP(S)_PROXY), or set scenario.outbound_path to proxy.' -Node $Name -Evidence "winhttp=$($winhttp -replace '\s+', ' ') env=$envp wininet=$ie" }
                        else { New-AzlVerResult Passed "$Name uses no proxy, as the direct outbound path says." -Node $Name }
                    }
                    elseif ($url) {
                        $host_ = ([uri]$url).Authority
                        if ($winhttp -notmatch [regex]::Escape($host_)) { New-AzlVerResult Failed "$Name's WinHTTP proxy is not the file's ($url)." "On the node: netsh winhttp set proxy proxy-server=`"$host_`" bypass-list=`"<local>`" (or the OS configuration Proxy step)." -Node $Name -Evidence ($winhttp -replace '\s+', ' ') }
                        else { New-AzlVerResult Passed "$Name's WinHTTP proxy is the file's ($host_)." -Node $Name }
                    }
                }
            }))

    $defs.Add((New-AzlVerDefinition -Id 'NW-007' -Category network -Title 'Cluster service does not exclude adapters (ClusSvc exclusion registry values)' `
                -Source "$($script:Src.HostNet); lab finding (ClusSvc\Parameters Exclude* values)" -Blocking $false -Run {
                param($Context)
                Invoke-AzlVerPerNode -Context $Context -Section 'GetAdapters' -Body {
                    param($Name, $D, $N)
                    $ex = Get-AzlProp $D 'clusSvc' $null
                    $values = @()
                    if ($ex -is [System.Collections.IDictionary]) { $values = @($ex.GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)" }) }
                    elseif ($ex) { $values = @($ex.PSObject.Properties | ForEach-Object { "$($_.Name)=$($_.Value)" }) }
                    if ($values.Count) { New-AzlVerResult Warning "$Name has cluster service adapter exclusions ($($values -join '; ')). An excluded adapter is not used for a cluster network; if it is an intent adapter the storage or management network is missing from the cluster." 'If an intent adapter is excluded, remove the value: Remove-ItemProperty -Path HKLM:\SYSTEM\CurrentControlSet\Services\ClusSvc\Parameters -Name <ValueName> (then restart the node); keep it only for adapters outside the intents (for example the BMC USB NIC).' -Node $Name -Evidence ($values -join '; ') }
                    else { New-AzlVerResult Passed "$Name excludes no adapter from the cluster service." -Node $Name }
                }
            }))

    $defs.Add((New-AzlVerDefinition -Id 'NW-008' -Category network -Title 'Remote NDIS device (BMC USB NIC) is noted and kept out of the way of the management network' `
                -Source "azl-toolkit phase-03-os-configuration task-04 Disable-DHCPOnAllAdapters.ps1 (removed) (Remote NDIS keeps DHCP); lab finding" -Blocking $false -Run {
                param($Context)
                Invoke-AzlVerPerNode -Context $Context -Section 'GetAdapters' -Body {
                    param($Name, $D, $N)
                    $r = @(ConvertTo-AzlVerList (Get-AzlProp $D 'remoteNdis' @()))
                    $excluded = $false
                    $ex = Get-AzlProp $D 'clusSvc' $null
                    if ($ex) { $excluded = ("$(if ($ex -is [System.Collections.IDictionary]) { ($ex.Values -join ';') } else { ($ex.PSObject.Properties | ForEach-Object { $_.Value }) -join ';' })" -match 'Remote NDIS') }
                    if (-not $r.Count) { return New-AzlVerResult Passed "$Name has no Remote NDIS device." -Node $Name }
                    $up = @($r | Where-Object { $_.st -eq 'Up' })
                    if ($up.Count -and -not $excluded) { New-AzlVerResult Warning "$Name has $($up.Count) Remote NDIS device(s) Up ($(Join-AzlVerList @($up | ForEach-Object { $_.n }))), usually the BMC (iDRAC) pass-through NIC with a link-local address. It must not be taken as a management or cluster adapter." 'Leave DHCP on it (the OS configuration does), keep it out of every intent, and if cluster validation complains exclude it: Set-ItemProperty HKLM:\SYSTEM\CurrentControlSet\Services\ClusSvc\Parameters -Name ExcludeAdaptersByDescription -Value "Remote NDIS Compatible Device"; or disable it in the iDRAC (OS to iDRAC Pass-through).' -Node $Name -Evidence (($up | ForEach-Object { "$($_.n):$($_.desc)" }) -join ',') }
                    else { New-AzlVerResult Passed "$Name has a Remote NDIS device ($(Join-AzlVerList @($r | ForEach-Object { "$($_.n) $($_.st)" }))); it is $(if ($excluded) { 'excluded from the cluster service' } else { 'not Up' })." -Node $Name }
                }
            }))

    $defs.Add((New-AzlVerDefinition -Id 'NW-009' -Category network -Title 'Intent adapters use the OEM driver, not the inbox Microsoft driver' `
                -Source "$($script:Src.NetPlan) (Decision 6); $($script:Src.Install)" -Applies $hasIntents -Run {
                param($Context)
                $intents = @(Get-AzlVerIntent $Context)
                Invoke-AzlVerPerNode -Context $Context -Section 'GetAdapters' -Body {
                    param($Name, $D, $N)
                    $nics = @(ConvertTo-AzlVerList (Get-AzlProp $D 'nics' @()))
                    $inbox = @()
                    foreach ($i in $intents) { foreach ($a in $i.Adapters) { $nic = Find-AzlVerNic $nics $a $N; if ($nic -and [string](Get-AzlProp $nic 'drvProv' '') -match '^Microsoft') { $inbox += "$a ($($nic.desc), driver $($nic.drvVer))" } } }
                    if ($inbox) { New-AzlVerResult Failed "$Name uses the inbox Microsoft driver on: $($inbox -join '; '). Learn: install the latest OEM driver before configuring networking; important capabilities may not surface with the inbox driver." 'Install the OEM driver (pnputil /add-driver <inf> /install, or the OS configuration Drivers step from an SBE), then restart.' -Node $Name -Evidence ($inbox -join '; ') }
                    else { New-AzlVerResult Passed "$Name's intent adapters use vendor drivers." -Node $Name }
                }
            }))

    $defs.Add((New-AzlVerDefinition -Id 'NW-010' -Category network -Title 'No Network ATC intent and no stray virtual switch left from an earlier attempt' `
                -Source "config/known-issues/arm-deployment.json (vmswitch-not-bound); $($script:Src.NetPlan)" -Applies $hasIntents -Run {
                param($Context)
                $intents = @(Get-AzlVerIntent $Context)
                $mine = @(Get-AzlVerIntentAdapter $intents)
                Invoke-AzlVerPerNode -Context $Context -Section 'GetAdapters' -Body {
                    param($Name, $D, $N)
                    $vms = Get-AzlProp $D 'vms' $null
                    $atc = @(ConvertTo-AzlVerList (Get-AzlProp $vms 'intents' @()))
                    $switches = @(ConvertTo-AzlVerList (Get-AzlProp $vms 'switches' @()))
                    if ($atc.Count) { return New-AzlVerResult Failed "$Name already has Network ATC intent(s): $($atc -join ', '). The deployment creates the intents; existing ones conflict (an earlier deployment, or manual intents)." 'On a machine that is being redeployed: Get-NetIntent | Remove-NetIntent' -Node $Name -Evidence ($atc -join ',') }
                    $nics = @(ConvertTo-AzlVerList (Get-AzlProp $D 'nics' @()))
                    $uses = @($switches | Where-Object { $sw = $_; @($nics | Where-Object { $mine -contains $_.n -and (@($sw.uplinks) -contains $_.desc) }).Count })
                    if ($uses.Count) { return New-AzlVerResult Warning "$Name has virtual switch(es) $(Join-AzlVerList @($uses | ForEach-Object { $_.n })) on intent adapters. A switch left by a failed validation makes the next one fail ('not bound to the management virtual switch'); a switch pre-created for a DHCP management setup is fine." 'If it is a leftover: Remove-VMSwitch -Name <name> -Force; Restart-Service DeviceManagementService.' -Node $Name -Evidence (($uses | ForEach-Object { $_.n }) -join ',') }
                    New-AzlVerResult Passed "$Name has no Network ATC intent and no virtual switch on the intent adapters." -Node $Name
                }
            }))

    $defs.Add((New-AzlVerDefinition -Id 'NW-011' -Category network -Title 'Unused adapters that are disconnected are disabled' `
                -Source "azl-toolkit phase-03-os-configuration task-09 Disable-UnusedAdapters.ps1 (removed) / task-16 (was task-13) Task09_Adapters" -Blocking $false -Run {
                param($Context)
                $mine = @(Get-AzlVerIntentAdapter @(Get-AzlVerIntent $Context))
                Invoke-AzlVerPerNode -Context $Context -Section 'GetAdapters' -Body {
                    param($Name, $D, $N)
                    $nics = @(ConvertTo-AzlVerList (Get-AzlProp $D 'nics' @()))
                    $still = @($nics | Where-Object { [string]$_.st -eq 'Disconnected' -and [string](Get-AzlProp $_ 'admin' 'Up') -eq 'Up' -and $_.n -notin $mine })
                    if ($still.Count) { New-AzlVerResult Warning "$Name has $($still.Count) disconnected adapter(s) that are still enabled: $(Join-AzlVerList @($still | ForEach-Object { $_.n })). Network ATC and the cluster can pick up an unused port." ('Disable-NetAdapter -Name ' + (($still | ForEach-Object { "'$($_.n)'" }) -join ',') + ' -Confirm:$false (or the OS configuration DisableAdapters step)') -Node $Name -Evidence (($still | ForEach-Object { $_.n }) -join ',') }
                    else { New-AzlVerResult Passed "$Name has no disconnected adapter left enabled." -Node $Name }
                }
            }))

    $defs.Add((New-AzlVerDefinition -Id 'NW-012' -Category network -Title 'Jumbo frames only for storage, the same MTU setting for an adapter on all nodes' `
                -Source "$($script:Src.NetPlan) (Decision 6: Jumbo Packets)" -Blocking $false -Applies $hasIntents -Run {
                param($Context)
                $intents = @(Get-AzlVerIntent $Context)
                $mtus = @{}
                Invoke-AzlVerPerNode -Context $Context -Section 'GetAdapters' -Body {
                    param($Name, $D, $N)
                    $nics = @(ConvertTo-AzlVerList (Get-AzlProp $D 'nics' @()))
                    $warn = @()
                    foreach ($i in $intents) {
                        foreach ($a in $i.Adapters) {
                            $nic = Find-AzlVerNic $nics $a $N
                            if (-not $nic) { continue }
                            $j = [string](Get-AzlProp $nic 'jumbo' '')
                            if (-not $mtus.ContainsKey($a)) { $mtus[$a] = @{} }
                            $mtus[$a][$Name] = $j
                            if ($j -match '^\d+$' -and [int]$j -gt 1514 -and 'storage' -notin $i.Traffic) { $warn += "'$a' of intent $($i.Name) has jumbo packets ($j) but carries no storage traffic" }
                        }
                    }
                    if ($warn) { New-AzlVerResult Warning "${Name}: $($warn -join '; ')." 'Jumbo frames are for the storage intent (the switch ports must match); leave the default elsewhere.' -Node $Name -Evidence ($warn -join ' | ') }
                    else { New-AzlVerResult Passed "$Name has jumbo frames only where storage traffic runs." -Node $Name }
                }
                foreach ($a in $mtus.Keys) { if (@($mtus[$a].Values | Select-Object -Unique).Count -gt 1) { New-AzlVerResult Warning "Adapter '$a' has different jumbo packet values on the nodes: $((@($mtus[$a].GetEnumerator() | ForEach-Object { "$($_.Key)=$($_.Value)" })) -join ', ')." 'Set the same value on every node (Network ATC applies one per intent).' -Evidence $a } }
            }))

    $defs.Add((New-AzlVerDefinition -Id 'NW-013' -Category network -Title 'Physical ports against the file, per node: every used port of the file is a real NIC (found by MAC), Up, at speed, not virtual, with one OS name on every node; intents and storage networks point at them' `
                -Source "$($script:Src.HostNet); $($script:Src.NetPlan) (Decision 6, 7); the file: nodes[].network_adapters, networking.intents[].adapters, networking.cluster_networks[]" -Run {
                param($Context)
                $infra = Get-AzlVerInfra $Context
                $intents = @(Get-AzlVerIntent $Context)
                $min = [double](Get-AzlVerSetting $Context 'verificationMinLinkGbps')
                $arch = Get-AzlVerArchitecture $Context
                $clusterNets = @(foreach ($src in 'networking.storage.networks', 'networking.cluster_networks') { ConvertTo-AzlVerList (Get-AzlProp $infra $src @()) })
                $mgmtVlan = Get-AzlProp $infra 'networking.management.vlan_id' $null
                $reportMap = Get-AzlVerOsReportMap $Context
                $osNames = @{}
                # File only: no adapter in two intents (the same adapter name may appear once in the file's intents).
                $dup = @(Get-AzlVerIntentAdapter $intents | Group-Object { $_.ToLowerInvariant() } | Where-Object { $_.Count -gt 1 } | ForEach-Object { $_.Group[0] })
                if ($dup.Count) { New-AzlVerResult Failed "Adapter(s) $(Join-AzlVerList $dup) are in more than one intent of the file." 'Each adapter belongs to exactly one intent: fix networking.intents[].adapters.' -Evidence ($dup -join ',') }
                Invoke-AzlVerPerNode -Context $Context -Section 'GetAdapters' -Body {
                    param($Name, $D, $N)
                    $nics = @(ConvertTo-AzlVerList (Get-AzlProp $D 'nics' @()))
                    $ndis = @(ConvertTo-AzlVerList (Get-AzlProp $D 'remoteNdis' @()) | ForEach-Object { [string](Get-AzlProp $_ 'n' '') } | Where-Object { $_ })
                    $ports = @(Get-AzlVerFilePort $N)
                    if (-not $ports.Count) { return New-AzlVerResult Skipped "The file lists no network_adapters for $Name, so its ports cannot be compared with the node." 'Fill nodes[].network_adapters (name, mac_address, roles) in the file.' -Node $Name }
                    $failed = [System.Collections.Generic.List[string]]::new(); $unread = [System.Collections.Generic.List[string]]::new(); $warn = [System.Collections.Generic.List[string]]::new()
                    $byName = @{}; foreach ($p in $ports) { $byName[$p.Name.ToLowerInvariant()] = $p }
                    $inIntent = @{}   # lower file name -> intent
                    foreach ($i in $intents) { foreach ($a in $i.Adapters) { $inIntent[$a.ToLowerInvariant()] = $i } }
                    $rows = [System.Collections.Generic.List[string]]::new()
                    $resolved = @{}
                    foreach ($p in @($ports | Where-Object Used)) {
                        if (-not $p.Mac) { $unread.Add("file port '$($p.Name)' has no mac_address, so it cannot be matched to a NIC of $Name"); $rows.Add("file '$($p.Name)' | MAC (none in the file) | OS name ? | link ? | roles $($p.Roles -join '+')"); continue }
                        $nic = Find-AzlVerNic $nics $p.Name $N
                        if (-not $nic) {
                            $failed.Add("file port '$($p.Name)' (MAC $(Format-AzlVerMac $p.Mac)) is not on the node: no physical NIC has that MAC (the node has $(Join-AzlVerList @($nics | ForEach-Object { "$($_.n)=$(Format-AzlVerMac (Get-AzlProp $_ 'mac' ''))" })))")
                            $rows.Add("file '$($p.Name)' | MAC $(Format-AzlVerMac $p.Mac) | NOT ON THE NODE | roles $($p.Roles -join '+')"); continue
                        }
                        $resolved[$p.Name] = $nic
                        $os = [string]$nic.n
                        # The user's explicit name (opt-in rename): the node must already have it, or the deployment would send a name the adapter does not have.
                        if ($p.OsNameOverride -and $os -cne $p.OsNameOverride) { $failed.Add("file port '$($p.Name)' has os_name_override '$($p.OsNameOverride)', but the node calls the adapter '$os'; run the OS configuration with the NicNames step (it renames the adapter, opt-in) or remove os_name_override") }
                        if (-not $osNames.ContainsKey($p.Name.ToLowerInvariant())) { $osNames[$p.Name.ToLowerInvariant()] = @{ File = $p.Name; Nodes = @{} } }
                        $osNames[$p.Name.ToLowerInvariant()].Nodes[$Name] = $os
                        if ([string]$nic.desc -match '(?i)remote ndis|rndis|\busb\b|virtual|vethernet|multiplexor|wi-?fi|bluetooth' -or $os -in $ndis) { $failed.Add("file port '$($p.Name)' resolves to '$os' ($($nic.desc)), which is a virtual, USB or Remote NDIS device, not a physical port") }
                        if ($reportMap) {
                            if ($reportMap.ContainsKey($Name) -and $reportMap[$Name].ContainsKey($p.Mac)) {
                                if ([string]$reportMap[$Name][$p.Mac] -cne $os) { $failed.Add("file port '$($p.Name)': the node calls the NIC '$os' but the OS configuration report says '$($reportMap[$Name][$p.Mac])' (the deployment uses the report's name; run the OS configuration again or read the node again)") }
                            }
                            elseif ($reportMap.ContainsKey($Name) -and $reportMap[$Name].Count -gt 0) { $unread.Add("the OS configuration report has no port with MAC $(Format-AzlVerMac $p.Mac) for $Name, so the name the deployment will use was not compared") }
                            # A report that lists no ports for the node (the OS configuration report does not write them) is not a reason to skip: the ports are read from the node.
                        }
                        $mine = $inIntent[$p.Name.ToLowerInvariant()]
                        $g = [math]::Round([double](Get-AzlProp $nic 'speed' 0) / 1e9, 1)
                        $up = ([string]$nic.st -eq 'Up')
                        if (-not $up) {
                            $why = "file port '$($p.Name)' ('$os') is $($nic.st), not Up$(if ($mine) { " (it is in intent $($mine.Name))" })"
                            if ($mine) { $failed.Add($why) } else { $warn.Add($why) }
                        }
                        if ($up -and $mine) {
                            $need = if (('storage' -in $mine.Traffic) -or ('compute' -in $mine.Traffic)) { $min } else { 1 }
                            if ($g -lt $need) { $failed.Add("file port '$($p.Name)' ('$os') runs at $g Gbps; intent $($mine.Name) ($($mine.Traffic -join '+')) needs at least $need Gbps") }
                        }
                        if ($up -and $p.SpeedGbps -gt 0 -and $g -gt 0 -and $g -lt ($p.SpeedGbps * $script:LinkSpeedToleranceFraction)) { $warn.Add("file port '$($p.Name)' ('$os') runs at $g Gbps, the file says $($p.SpeedGbps) Gbps") }
                        $vlan = Get-AzlProp $nic 'vlan' $null
                        $rows.Add("file '$($p.Name)' | MAC $(Format-AzlVerMac $p.Mac) | OS '$os' | $($nic.st) | ${g}G | roles $($p.Roles -join '+') | intent $(if ($mine) { $mine.Name } else { '-' })$(if ($null -ne $vlan -and "$vlan" -ne '') { " | VLAN $vlan" })")
                    }
                    # The NICs are read from the node by MAC. The OS configuration report only adds a comparison of the names; without it the check still passes or fails on what the node says.
                    $noReportNote = if (-not $reportMap) { "`nNo OS configuration report was given, so the names the deployment will use were not compared with the node (the NICs above were read from the node)." } else { '' }
                    # Speed of the ports of one intent is one speed.
                    foreach ($i in $intents) {
                        $sp = @($i.Adapters | Where-Object { $resolved.ContainsKey($_) -or ($byName.ContainsKey($_.ToLowerInvariant()) -and $resolved.ContainsKey($byName[$_.ToLowerInvariant()].Name)) } | ForEach-Object { $key = if ($resolved.ContainsKey($_)) { $_ } else { $byName[$_.ToLowerInvariant()].Name }; [math]::Round([double](Get-AzlProp $resolved[$key] 'speed' 0) / 1e9, 1) })
                        if (@($sp | Select-Object -Unique).Count -gt 1) { $failed.Add("the ports of intent $($i.Name) run at different speeds ($($sp -join ', ') Gbps); adapters in an intent must be symmetric") }
                    }
                    # Intents point at ports of this node, and the roles agree.
                    foreach ($i in $intents) {
                        foreach ($a in $i.Adapters) {
                            if (-not $byName.ContainsKey($a.ToLowerInvariant())) { $failed.Add("intent $($i.Name) names '$a', which the file does not list for $Name"); continue }
                            $p = $byName[$a.ToLowerInvariant()]
                            if (-not $p.Used) { $failed.Add("intent $($i.Name) uses '$a', but the file marks that port unused"); continue }
                            $lacking = @($i.Traffic | Where-Object { $_ -in 'management', 'compute', 'storage' -and $_ -notin $p.Roles })
                            if ($lacking.Count) { $failed.Add("port '$a' is in intent $($i.Name) (traffic $($i.Traffic -join '+')) but the file gives it the roles $($p.Roles -join '+'), without $($lacking -join '+')") }
                        }
                    }
                    foreach ($p in @($ports | Where-Object Used)) {
                        foreach ($r in @($p.Roles | Where-Object { $_ -in 'management', 'compute', 'storage' })) {
                            $carrier = $inIntent[$p.Name.ToLowerInvariant()]
                            if (-not $carrier -or $r -notin $carrier.Traffic) { $failed.Add("port '$($p.Name)' has the role $r in the file but is in no intent that carries $r") }
                        }
                    }
                    # Storage networks (networking.cluster_networks): on ports of this node; in the storage intent unless the design keeps them on standalone SAN ports.
                    foreach ($cn in $clusterNets) {
                        $a = [string](Get-AzlProp $cn 'adapter' '')
                        if (-not $a) { continue }
                        $cnName = [string](Get-AzlProp $cn 'name' $a)
                        if (-not $byName.ContainsKey($a.ToLowerInvariant())) { $failed.Add("storage network '$cnName' names the adapter '$a', which the file does not list for $Name"); continue }
                        $p = $byName[$a.ToLowerInvariant()]
                        $carrier = $inIntent[$a.ToLowerInvariant()]
                        $storageIntent = @($intents | Where-Object { 'storage' -in $_.Traffic })
                        if ($arch -ne 'san' -and $storageIntent.Count -and (-not $carrier -or 'storage' -notin $carrier.Traffic)) { $failed.Add("storage network '$cnName' is on '$a', which is not a port of the storage intent") }
                        $fv = Get-AzlProp $cn 'vlan_id' $null
                        if ($null -ne $fv -and $null -ne $p.VlanId -and [int]$fv -ne [int]$p.VlanId) { $failed.Add("storage network '$cnName' says VLAN $fv, the file's port '$a' says VLAN $($p.VlanId)") }
                        if ($resolved.ContainsKey($p.Name)) {
                            $live = Get-AzlProp $resolved[$p.Name] 'vlan' $null
                            if ($null -ne $fv -and $null -ne $live -and "$live" -ne '' -and [int]$live -ne 0 -and [int]$live -ne [int]$fv) { $warn.Add("storage network '$cnName': the node's '$($resolved[$p.Name].n)' carries VLAN $live now, the file says $fv (the deployment sets it)") }
                        }
                    }
                    # The management port holds the management address of the file.
                    if ($N.ManagementIp) {
                        $holder = @($nics | Where-Object { $N.ManagementIp -in @(ConvertTo-AzlVerList (Get-AzlProp $_ 'ips' @())) }) | Select-Object -First 1
                        $mgmtPort = @($ports | Where-Object { $_.Used -and 'management' -in $_.Roles -and $_.Ip -eq $N.ManagementIp }) | Select-Object -First 1
                        if (-not $holder) { $failed.Add("no NIC of $Name holds the management address $($N.ManagementIp) of the file") }
                        elseif ($mgmtPort -and $mgmtPort.Mac -and (ConvertTo-AzlVerMacKey (Get-AzlProp $holder 'mac' '')) -ne $mgmtPort.Mac) { $failed.Add("the management address $($N.ManagementIp) is on '$($holder.n)', but the file puts it on port '$($mgmtPort.Name)' (MAC $(Format-AzlVerMac $mgmtPort.Mac))") }
                        if ($mgmtPort -and $resolved.ContainsKey($mgmtPort.Name) -and $null -ne $mgmtVlan -and "$mgmtVlan" -ne '' -and [int]$mgmtVlan -ne 0) {
                            $live = Get-AzlProp $resolved[$mgmtPort.Name] 'vlan' $null
                            if ($null -ne $live -and "$live" -ne '' -and [int]$live -ne [int]$mgmtVlan) { $warn.Add("the management port '$($resolved[$mgmtPort.Name].n)' carries VLAN $live, the file says $mgmtVlan") }
                        }
                    }
                    $table = $rows -join "`n"
                    $fixPorts = 'Compare the file with the node: Get-NetAdapter -Physical | ft Name, MacAddress, Status, LinkSpeed. Fix nodes[].network_adapters[].mac_address and the names in networking.intents[].adapters, replug or enable the port, and run the OS configuration so the names agree (it finds ports by MAC).'
                    if ($failed.Count) { New-AzlVerResult Failed "${Name}: $($failed -join '; ').`n$table" $fixPorts -Node $Name -Evidence ($failed -join ' | ') }
                    elseif ($unread.Count) { New-AzlVerResult Skipped "${Name}: not everything could be compared: $($unread -join '; ').`n$table" 'Give every used port its mac_address in the file (and, to compare the names the deployment will use, the OS configuration report, -OsConfigurationReport), then run the verification again.' -Node $Name }
                    elseif ($warn.Count) { New-AzlVerResult Warning "${Name}: $($warn -join '; ').`n$table$noReportNote" $fixPorts -Node $Name -Evidence ($warn -join ' | ') }
                    else { New-AzlVerResult Passed "$Name's $(@($resolved.Keys).Count) used port(s) are the file's, by MAC:`n$table$noReportNote" -Node $Name -Evidence "ports=$(@($resolved.Keys).Count)" }
                }
                # Across the nodes: the same file port is the same OS adapter name everywhere (Network ATC takes the names from the deployment).
                foreach ($k in $osNames.Keys) {
                    $entry = $osNames[$k]
                    if (@($entry.Nodes.Values | Select-Object -Unique).Count -gt 1) {
                        New-AzlVerResult Failed "File port '$($entry.File)' is $((@($entry.Nodes.GetEnumerator() | Sort-Object Name | ForEach-Object { "'$($_.Value)' on $($_.Key)" })) -join ', '). Network ATC needs the same adapter name on every node." 'Two ways out. (1) Install the nodes consistently so the OS names this adapter the same on every node (same BIOS/NIC settings and the same install method), then run the OS configuration again to take a new report. (2) Set nodes[].network_adapters[].os_name_override for this port (the same value on every node) and run the OS configuration NicNames step: it finds each adapter by MAC and renames it (opt-in, a guarded change). If the MAC in the file is wrong, fix it.' -Evidence "port=$($entry.File)"
                    }
                }
            }))

    $defs.Add((New-AzlVerDefinition -Id 'NW-014' -Category network -Title 'Storage adapters are bare: no VLAN ID on the NIC, no manual or DHCP IPv4 address, no default gateway, no duplicate adapter names on the node' `
                -Source "$($script:Src.HostNet); Azure ARM Validate step AzureLocal_Network_Test_StorageAdapterReadiness (lab failure: 'Adapter has the following VLANID configured: [ 712 ]')" -Applies $hasIntents -Run {
                param($Context)
                $intents = @(Get-AzlVerIntent $Context)
                $storage = @($intents | Where-Object { 'storage' -in $_.Traffic })
                if (-not $storage.Count) { return New-AzlVerResult NotApplicable 'The file has no storage intent, so there are no storage adapters to check.' }
                Invoke-AzlVerPerNode -Context $Context -Section 'GetAdapters' -Body {
                    param($Name, $D, $N)
                    $nics = @(ConvertTo-AzlVerList (Get-AzlProp $D 'nics' @()))
                    $problems = [System.Collections.Generic.List[string]]::new(); $fix = [System.Collections.Generic.List[string]]::new(); $rows = [System.Collections.Generic.List[string]]::new(); $unread = [System.Collections.Generic.List[string]]::new()
                    $dupNames = @($nics | Group-Object { ([string](Get-AzlProp $_ 'n' '')).ToLowerInvariant() } | Where-Object { $_.Count -gt 1 } | ForEach-Object { $_.Group[0].n })
                    if ($dupNames.Count) { $problems.Add("$(Join-AzlVerList $dupNames) exist(s) more than once on the node: there must not be multiple storage adapters with the same name"); $fix.Add('Give every adapter a unique name: Rename-NetAdapter -Name <old> -NewName <new> (the OS configuration run names ports by MAC).') }
                    foreach ($i in $storage) {
                        foreach ($a in $i.Adapters) {
                            $nic = Find-AzlVerNic $nics $a $N
                            if (-not $nic) { $unread.Add("storage adapter '$a' of intent $($i.Name) is not on the node (NW-013 reports it)"); continue }
                            $os = [string]$nic.n
                            $tags = @(foreach ($k in 'vlan', 'vlanAdv') { $x = Get-AzlProp $nic $k $null; if ($null -ne $x -and "$x" -ne '' -and "$x" -ne '0') { "$k=$x" } })
                            $ips = @(ConvertTo-AzlVerList (Get-AzlProp $nic 'ips' @()))
                            $gw = @(ConvertTo-AzlVerList (Get-AzlProp $nic 'gw' @()))
                            $dhcp = [string](Get-AzlProp $nic 'dhcp' '')
                            if ($tags.Count) { $problems.Add("'$os' (file '$a') has a VLAN ID configured on the NIC ($($tags -join ', ')); a storage adapter must have none"); $fix.Add("Set-NetAdapterAdvancedProperty -Name '$os' -RegistryKeyword VlanID -RegistryValue 0; Restart-NetAdapter -Name '$os'"); $fix.Add('Or run the OS configuration Network step again: it clears a VLAN ID left on a storage-only port before the deployment (a guarded change)') }
                            if ($ips.Count) { $problems.Add("'$os' (file '$a') has the IPv4 address $($ips -join ', ') ($(if ($dhcp -eq 'Enabled') { 'DHCP' } else { 'manual' })); a storage adapter must have none (APIPA 169.254 is fine)"); $fix.Add("Remove-NetIPAddress -InterfaceAlias '$os' -AddressFamily IPv4 -Confirm:`$false; Set-NetIPInterface -InterfaceAlias '$os' -Dhcp Disabled") }
                            elseif ($dhcp -eq 'Enabled') { $problems.Add("'$os' (file '$a') has DHCP enabled; a storage adapter must have no DHCP address"); $fix.Add("Set-NetIPInterface -InterfaceAlias '$os' -Dhcp Disabled") }
                            if ($gw.Count) { $problems.Add("'$os' (file '$a') has the default gateway $($gw -join ', '); a storage adapter must have none"); $fix.Add("Remove-NetRoute -InterfaceAlias '$os' -DestinationPrefix 0.0.0.0/0 -Confirm:`$false") }
                            $rows.Add("file '$a' | MAC $(Format-AzlVerMac (Get-AzlProp $nic 'mac' '')) | OS '$os' | intent $($i.Name) | VLAN $(if ($tags.Count) { $tags -join ',' } else { 'none' }) | IPv4 $(if ($ips.Count) { $ips -join ',' } else { 'none' }) | gateway $(if ($gw.Count) { $gw -join ',' } else { 'none' })")
                        }
                    }
                    $note = "The file's vlan_id and vlan_mode on a node adapter are switch port metadata, not a NIC setting: Network ATC applies the storage VLANs itself (networking.storage.networks[].vlan_id), so the NIC must not carry one before the deployment."
                    $table = $rows -join "`n"
                    if ($problems.Count) { New-AzlVerResult Failed "${Name}: $($problems -join '; '). The Azure Validate step 'Storage adapter readiness' fails on this. $note`n$table" (($fix | Select-Object -Unique) -join '; ') -Node $Name -Evidence ($problems -join ' | ') }
                    elseif ($unread.Count) { New-AzlVerResult Skipped "${Name}: $($unread -join '; '), so its storage adapters were not all read. $note`n$table" 'Fix NW-013 first, then run the verification again.' -Node $Name }
                    else { New-AzlVerResult Passed "$Name's $($rows.Count) storage adapter(s) are bare: no VLAN ID, no manual or DHCP address, no gateway, no duplicate names. $note`n$table" -Node $Name }
                }
            }))

    $defs.Add((New-AzlVerDefinition -Id 'NW-015' -Category network -Title 'The VLAN plan of the file: unique VLANs and subnets, management and storage VLANs consistent with the ports, compute VLANs allowed on the compute ports, addresses inside the management subnet' `
                -Source "$($script:Src.NetPlan) (VLAN and subnet planning, Decision 6, 7); $($script:Src.HostNet); the file: networking.vlans[], networking.management, networking.storage.networks[], nodes[].network_adapters[].vlan_id, vlan_mode, allowed_vlans (the lab VLAN inventory is the human source, the file the authority)" -Run {
                param($Context)
                $plan = Get-AzlVerVlanPlan $Context
                if (-not $plan.Vlans.Count) { return New-AzlVerResult Skipped 'The file has no networking.vlans[], so the VLAN plan cannot be verified.' 'List every VLAN of the design in networking.vlans[] (name, id, subnet, purpose), or accept this skip.' }
                $failed = [System.Collections.Generic.List[string]]::new(); $warn = [System.Collections.Generic.List[string]]::new()
                # Duplicates and overlaps.
                foreach ($g in @($plan.Vlans | Where-Object { $null -ne $_.Id } | Group-Object Id | Where-Object { $_.Count -gt 1 })) { $failed.Add("VLAN id $($g.Name) is used by more than one vlans[] entry ($(Join-AzlVerList @($g.Group | ForEach-Object { $_.Name })))") }
                foreach ($g in @($plan.Vlans | Where-Object { $_.Name } | Group-Object { $_.Name.ToLowerInvariant() } | Where-Object { $_.Count -gt 1 })) { $failed.Add("the VLAN name '$($g.Group[0].Name)' is used more than once in vlans[]") }
                foreach ($g in @($plan.Vlans | Where-Object { $_.Subnet } | Group-Object Subnet | Where-Object { $_.Count -gt 1 })) { $failed.Add("the subnet $($g.Name) is used by more than one vlans[] entry ($(Join-AzlVerList @($g.Group | ForEach-Object { $_.Name })))") }
                $withSubnet = @($plan.Vlans | Where-Object { ConvertFrom-AzlVerCidr $_.Subnet })
                for ($x = 0; $x -lt $withSubnet.Count; $x++) { for ($y = $x + 1; $y -lt $withSubnet.Count; $y++) { if ($withSubnet[$x].Subnet -ne $withSubnet[$y].Subnet -and (Test-AzlVerCidrOverlap $withSubnet[$x].Subnet $withSubnet[$y].Subnet)) { $failed.Add("the subnets of '$($withSubnet[$x].Name)' ($($withSubnet[$x].Subnet)) and '$($withSubnet[$y].Name)' ($($withSubnet[$y].Subnet)) overlap") } } }
                # The management network belongs to exactly one VLAN of the plan.
                $mgmtEntries = @(Get-AzlVerMgmtVlan $plan)
                $mgmtId = $null
                if (-not $plan.MgmtSubnet) { $failed.Add('networking.management.subnet is empty, so the management VLAN cannot be found in the plan') }
                elseif ($mgmtEntries.Count -eq 0) { $failed.Add("the management subnet $($plan.MgmtSubnet) is in no vlans[] entry") }
                elseif ($mgmtEntries.Count -gt 1) { $failed.Add("the management subnet $($plan.MgmtSubnet) belongs to more than one vlans[] entry ($(Join-AzlVerList @($mgmtEntries | ForEach-Object { $_.Name })))") }
                else { $mgmtId = $mgmtEntries[0].Id }
                # What the management ports say, against that VLAN.
                $mgmtHostTags = @{}
                foreach ($n in (Get-AzlVerNodeList $Context)) {
                    foreach ($p in @(Get-AzlVerFilePort $n | Where-Object { $_.Used -and 'management' -in $_.Roles })) {
                        $e = Get-AzlVerPortSwitchExpectation -Port $p -Plan $plan -MgmtVlanId $mgmtId
                        $mgmtHostTags["$($n.Name)/$($p.Name)"] = $e.HostTag
                        if ($null -ne $mgmtId -and $null -ne $p.VlanId -and [int]$p.VlanId -gt 0 -and [int]$p.VlanId -ne [int]$mgmtId) { $failed.Add("management port '$($p.Name)' of $($n.Name) says VLAN $($p.VlanId) ($(if ($p.VlanMode) { $p.VlanMode } else { 'mode not stated' })), the management VLAN of the plan is $mgmtId") }
                        if ($null -ne $mgmtId -and $p.VlanMode -eq 'tagged' -and ($null -eq $p.VlanId -or [int]$p.VlanId -ne [int]$mgmtId)) { $failed.Add("management port '$($p.Name)' of $($n.Name) is tagged but its vlan_id is $(if ($null -eq $p.VlanId) { 'empty' } else { $p.VlanId }), not the management VLAN $mgmtId") }
                    }
                }
                if ($null -ne $plan.MgmtHostVlan -and $mgmtHostTags.Count) {
                    $tags = @($mgmtHostTags.Values | Select-Object -Unique)
                    if ($tags.Count -gt 1) { $failed.Add("the management ports disagree on what the host tags ($(Join-AzlVerList $tags))") }
                    elseif ([int]$tags[0] -ne [int]$plan.MgmtHostVlan) { $failed.Add("networking.management.vlan_id is $($plan.MgmtHostVlan), but the management ports' vlan_mode and vlan_id mean the host tags $($tags[0]) (access = untagged = 0)") }
                }
                # Storage networks: in the plan, distinct, not the management VLAN, purpose storage.
                foreach ($s in $plan.Storage) {
                    if ($null -eq $s.VlanId) { $failed.Add("storage network '$($s.Name)' has no vlan_id"); continue }
                    $entry = @($plan.Vlans | Where-Object { $_.Id -eq $s.VlanId }) | Select-Object -First 1
                    if (-not $entry) { $failed.Add("storage network '$($s.Name)' uses VLAN $($s.VlanId), which is not in vlans[]") }
                    elseif ($entry.Purpose -and $entry.Purpose -ne 'storage') { $failed.Add("storage network '$($s.Name)' uses VLAN $($s.VlanId) ('$($entry.Name)'), whose purpose in the plan is $($entry.Purpose)") }
                    if ($null -ne $mgmtId -and [int]$s.VlanId -eq [int]$mgmtId) { $failed.Add("storage network '$($s.Name)' uses the management VLAN $mgmtId") }
                }
                foreach ($g in @($plan.Storage | Where-Object { $null -ne $_.VlanId } | Group-Object VlanId | Where-Object { $_.Count -gt 1 })) { $failed.Add("VLAN $($g.Name) is used by more than one storage network ($(Join-AzlVerList @($g.Group | ForEach-Object { $_.Name })))") }
                # Addresses inside the management subnet (the nodes, the gateway and the infrastructure pool); DNS and domain controllers may be routed.
                if ($plan.MgmtSubnet) {
                    foreach ($n in (Get-AzlVerNodeList $Context)) { if ($n.ManagementIp -and -not (Test-AzlVerIpInCidr $n.ManagementIp $plan.MgmtSubnet)) { $failed.Add("the management address $($n.ManagementIp) of $($n.Name) is outside the management subnet $($plan.MgmtSubnet)") } }
                    if ($plan.MgmtGateway -and -not (Test-AzlVerIpInCidr $plan.MgmtGateway $plan.MgmtSubnet)) { $failed.Add("the gateway $($plan.MgmtGateway) is outside the management subnet $($plan.MgmtSubnet)") }
                    foreach ($a in $plan.PoolStart, $plan.PoolEnd) { if ($a -and -not (Test-AzlVerIpInCidr $a $plan.MgmtSubnet)) { $failed.Add("the infrastructure pool address $a is outside the management subnet $($plan.MgmtSubnet)") } }
                    $routed = @(@($plan.DnsServers) + @($plan.DomainControllers) | Where-Object { $_ -and (ConvertTo-AzlVerIpNumber $_) -and -not (Test-AzlVerIpInCidr $_ $plan.MgmtSubnet) } | Select-Object -Unique)
                    if ($routed.Count) { $warn.Add("DNS or domain controller address(es) $(Join-AzlVerList $routed) are outside the management subnet $($plan.MgmtSubnet): fine when routed, but they must be reachable through the gateway") }
                }
                # Compute VLANs against the compute ports: the file must say what the port allows.
                $computeReport = [System.Collections.Generic.List[object]]::new()
                if ($plan.ComputeVlans.Count) {
                    foreach ($n in (Get-AzlVerNodeList $Context)) {
                        foreach ($p in @(Get-AzlVerFilePort $n | Where-Object { $_.Used -and 'compute' -in $_.Roles })) {
                            if ($p.VlanMode -eq 'access') {
                                $extra = @($plan.ComputeVlans | Where-Object { $null -eq $p.VlanId -or [int]$_ -ne [int]$p.VlanId })
                                if ($extra.Count) { $failed.Add("compute port '$($p.Name)' of $($n.Name) is an access port (VLAN $(if ($null -eq $p.VlanId) { 'none' } else { $p.VlanId })), but the compute VLAN(s) $($extra -join ', ') must reach it") }
                            }
                            elseif (-not @($p.AllowedVlans).Count) { $computeReport.Add("$($n.Name)/$($p.Name)") }
                            else {
                                $missing = @($plan.ComputeVlans | Where-Object { [int]$_ -notin @($p.AllowedVlans) -and ($null -eq $p.VlanId -or [int]$_ -ne [int]$p.VlanId) })
                                if ($missing.Count) { $failed.Add("compute port '$($p.Name)' of $($n.Name) does not allow the compute VLAN(s) $($missing -join ', ') (allowed_vlans: $(@($p.AllowedVlans) -join ', '))") }
                            }
                        }
                    }
                }
                $summary = "VLANs in the plan: $(Join-AzlVerList @($plan.Vlans | ForEach-Object { "$($_.Name)=$($_.Id)" })); management VLAN $(if ($null -ne $mgmtId) { $mgmtId } else { '?' }); storage networks $(Join-AzlVerList @($plan.Storage | ForEach-Object { "$($_.Name)=$($_.VlanId)" })); compute VLANs $(if ($plan.ComputeVlans.Count) { $plan.ComputeVlans -join ', ' } else { 'none' })"
                if ($failed.Count) { New-AzlVerResult Failed "The VLAN plan has $($failed.Count) problem(s): $($failed -join '; '). $summary" 'Fix networking.vlans[], networking.management, networking.storage.networks[] and the ports (vlan_id, vlan_mode, allowed_vlans) of the file; the file is the authority and the switch configuration must follow it (see the switch port checklist).' -Evidence ($failed -join ' | ') }
                if ($computeReport.Count) { New-AzlVerResult Skipped "The compute ports $(Join-AzlVerList @($computeReport | Select-Object -First 8)) are tagged but the file lists no allowed VLANs: add nodes[].network_adapters[].allowed_vlans (the compute VLAN(s) $($plan.ComputeVlans -join ', ')), or accept the skip. $summary" 'Add allowed_vlans to every compute port in the file, or accept the skip with -AcceptSkipped NW-015.' }
                if ($warn.Count) { New-AzlVerResult Warning "$($warn -join '; '). $summary" 'Confirm the routing of the DNS and domain controller addresses.' -Evidence ($warn -join ' | ') }
                if (-not $failed.Count -and -not $computeReport.Count -and -not $warn.Count) { New-AzlVerResult Passed "The VLAN plan is consistent: unique ids, names and subnets, no overlap, the management subnet in one VLAN, storage VLANs distinct and not management, the compute VLAN(s) allowed on the compute ports, the addresses inside the management subnet. $summary" -Evidence $summary }
                # Per node: the NIC VLAN of the management ports is what the file says the host tags.
                Invoke-AzlVerPerNode -Context $Context -Section 'GetAdapters' -Body {
                    param($Name, $D, $N)
                    $nics = @(ConvertTo-AzlVerList (Get-AzlProp $D 'nics' @()))
                    $bad = @(); $okRows = @()
                    foreach ($p in @(Get-AzlVerFilePort $N | Where-Object { $_.Used -and 'management' -in $_.Roles })) {
                        $nic = Find-AzlVerNic $nics $p.Name $N
                        if (-not $nic) { continue }
                        $want = (Get-AzlVerPortSwitchExpectation -Port $p -Plan $plan -MgmtVlanId $mgmtId).HostTag
                        $live = Get-AzlProp $nic 'vlan' $null
                        if ($null -eq $live -or "$live" -eq '') { continue }
                        if ([int]$live -ne [int]$want) { $bad += "management port '$($p.Name)' ('$($nic.n)') carries VLAN $live on the NIC, the file says the host tags $want$(if ($want -eq 0) { ' (access, untagged)' })" } else { $okRows += "'$($nic.n)'=$live" }
                    }
                    if ($bad.Count) { New-AzlVerResult Failed "${Name}: $($bad -join '; ')." 'Set the NIC VLAN to what the file says (Set-NetAdapterAdvancedProperty -Name <adapter> -RegistryKeyword VlanID -RegistryValue <id or 0>; Restart-NetAdapter), or fix vlan_mode and vlan_id in the file.' -Node $Name -Evidence ($bad -join ' | ') }
                    elseif ($okRows.Count) { New-AzlVerResult Passed "$Name's management NIC VLAN matches the file ($($okRows -join ', '))." -Node $Name }
                }
            }))

    $defs.Add((New-AzlVerDefinition -Id 'NW-016' -Category network -Title 'Switch port checklist: what the file expects on each switch port (the gate cannot read a switch)' `
                -Source "$($script:Src.NetPlan); the file: nodes[].network_adapters[].switch_port, vlan_id, vlan_mode, allowed_vlans, networking.vlans[]" -Blocking $false -Run {
                param($Context)
                $rows = @(Get-AzlVerificationSwitchPortChecklist -Context $Context)
                if (-not $rows.Count) { return New-AzlVerResult NotApplicable 'The file has no switch_port data on any used adapter, so there is no switch port checklist.' }
                foreach ($r in $rows) {
                    New-AzlVerResult NotApplicable "switch trunk/access config is not readable from here; verify against $($r.switch) $($r.port): expected $($r.expectedMode), VLANs [$(@($r.expectedVlans) -join ', ')]$(if ($r.hostTag -gt 0) { ", the host tags $($r.hostTag)" } else { ', the host sends untagged frames' }) ($($r.node), file port '$($r.filePort)', MAC $($r.mac), roles $($r.roles); $($r.source))." -Node $r.node
                }
            }))
    return $defs.ToArray()
}

function Get-AzlVerificationAdapterDefault {
    <#
    .SYNOPSIS
        The real, read only adapter members of the NETWORK checks: Remote.Invoke and the Node.* members they read (one remote call
        per node, cached in the Context). The engine merges them with the other categories' members; tests replace any of them.
    #>
    [CmdletBinding()]
    param([pscredential]$Credential, [hashtable]$Address = @{}, [switch]$UseSsl, [string]$Authentication = 'Default')
    @{
        Remote = @{ Invoke = (New-AzlVerRemoteDefault -Credential $Credential -Address $Address -UseSsl:$UseSsl -Authentication $Authentication) }
        Node   = (New-AzlVerNodeAdapterDefault)
    }
}

Export-ModuleMember -Function Get-AzlVerificationCheckDefinition, Get-AzlVerificationAdapterDefault, Get-AzlVerificationSwitchPortChecklist
