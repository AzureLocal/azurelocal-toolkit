#Requires -Version 7.0
<#
.SYNOPSIS
    The scripts that run ON an Azure Local node for OS configuration: read its state, apply the changes the plan names,
    collect the last result, restart it.

.DESCRIPTION
    The node scripts are kept as text here, not as .ps1 files, because they don't run under PowerShell 7: Azure Arc Run
    Command (and a plain WinRM session) start Windows PowerShell 5.1 on the node, and an Azure Local node ships no pwsh. So
    they use 5.1 syntax only (no ternary, no ??, no &&). They are plain strings to this module, which is PowerShell 7.

    Each script takes the same two parameters:
      ParamsB64   base64 of a JSON object: what to read, or the actions to apply. Never a secret.
      SecretsB64  base64 of a JSON object with secrets (the local administrator's password). Sent as an Arc
                  protected parameter, so Azure never shows it back.
    Each writes its answer as one line, AZLRESULT:<base64 of gzip of JSON>. Arc Run Command keeps only the last 4 KB of
    output, and the compressed line is far smaller than the JSON, so a node with seven ports and six disks still fits.

    Get-AzlNodePayload     The script text for 'Read', 'Apply', 'Collect' or 'Restart'.
    The Read script changes nothing on the node. The Apply script changes only what its actions name, and each action checks
    the item again before it changes it.
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# DOMAINJOIN HOOK (feat/os-config-domain-join): the DomainJoin step's node scripts live in their own module.
Import-Module (Join-Path $PSScriptRoot 'AzlNodeDomainJoinPayload.psm1')

# The folder on the node where OS configuration keeps its state: last-apply.json, the guarded-change state and the domain-join marker. A payload takes
# another folder through its parameter stateDir (the guard engine through dir); this is the default every node script starts from. Not an infrastructure
# key: it is where the toolkit keeps its own files, not a choice about the deployment.
$script:NodeStateDirectory = 'C:\ProgramData\AzureLocal\osconfig'
# The folder on the node that holds the OEM's SBE package. Fixed by Microsoft: Learn (Azure Local, Solution Builder Extension updates, "Import and rediscover
# updates") tells the operator to copy the SBE files to C:\SBE. A payload takes another folder through its parameter sbeDir (used by tests).
$script:NodeSbeDirectory = 'C:\SBE'

# Shared by every payload: parameter decoding and the result line.
$script:Prologue = @'
param([string]$ParamsB64, [string]$SecretsB64)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
function Get-P($o, [string]$n, $d = $null) {
    if ($null -ne $o -and $o.PSObject.Properties[$n]) { $v = $o.PSObject.Properties[$n].Value; if ($null -ne $v) { return $v } }
    return $d
}
function ConvertFrom-B64Json([string]$s) {
    if ([string]::IsNullOrEmpty($s)) { return (New-Object psobject) }
    return ([Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($s)) | ConvertFrom-Json)
}
function Write-Result($o) {
    $json = ConvertTo-Json -InputObject $o -Depth 8 -Compress
    $bytes = [Text.Encoding]::UTF8.GetBytes($json)
    $ms = New-Object IO.MemoryStream
    $gz = New-Object IO.Compression.GZipStream($ms, [IO.Compression.CompressionMode]::Compress)
    $gz.Write($bytes, 0, $bytes.Length)
    $gz.Close()
    Write-Output ('AZLRESULT:' + [Convert]::ToBase64String($ms.ToArray()))
}
function Get-MacKey([string]$m) { return (($m -replace '[-:\.]', '')).ToLowerInvariant() }
$P = ConvertFrom-B64Json $ParamsB64
$S = ConvertFrom-B64Json $SecretsB64
$stateDir = [string](Get-P $P 'stateDir' '#AZL-CONST:StateDirectory')
'@

# Shared by the Read and the Apply script (put in place of #AZL-HOOK:StorageHelper): the disks a storage clear may touch, and whether the node belongs to a cluster.
$script:StorageHelper = @'
# Never wiped, whatever a list says: SAN LUNs, USB, virtual media, and the Spaces/Unknown bus types.
$skipBus = @('Fibre Channel', 'iSCSI', 'USB', 'File Backed Virtual', 'Spaces', 'Virtual', 'Unknown')
function Get-StorageDiskKey($d) {
    $sn = ([string]$d.SerialNumber).Trim()
    if ($sn) { return $sn }
    return ([string]$d.UniqueId).Trim()
}
# Why this node counts as a deployed cluster member (empty: it does not). The Azure Local OS always has the Cluster service INSTALLED (Failover Clustering is part of the
# image), so an installed or stopped ClusSvc, or an HKLM:\Cluster key with no cluster name, proves nothing. Evidence: a Running ClusSvc; HKLM:\Cluster that names a cluster;
# a storage pool owned by a cluster; a non-primordial (S2D) pool; cluster shared volumes under C:\ClusterStorage. Each reason says which one it is.
function Get-DeployedClusterEvidence {
    $why = @()
    $svc = Get-Service -Name ClusSvc -ErrorAction SilentlyContinue
    if ($svc -and [string]$svc.Status -eq 'Running') { $why += 'the Cluster service (ClusSvc) is running' }
    if (Test-Path -LiteralPath 'HKLM:\Cluster') {
        $key = Get-ItemProperty -LiteralPath 'HKLM:\Cluster' -ErrorAction SilentlyContinue
        $clusterName = ''
        if ($key -and $key.PSObject.Properties['ClusterName']) { $clusterName = ([string]$key.ClusterName).Trim() }
        if ($clusterName) { $why += ('HKLM:\Cluster names the cluster ''' + $clusterName + ''' (this node is a member)') }
    }
    $pools = @(Get-StoragePool -ErrorAction SilentlyContinue | Where-Object { -not $_.IsPrimordial })
    $clustered = @($pools | Where-Object { $_.IsClustered })
    if ($clustered.Count -gt 0) { $why += ('storage pool(s) owned by a cluster: ' + (($clustered | ForEach-Object { [string]$_.FriendlyName }) -join ', ')) }
    elseif ($pools.Count -gt 0) { $why += ('an S2D / Storage Spaces pool exists: ' + (($pools | ForEach-Object { [string]$_.FriendlyName }) -join ', ')) }
    if (Test-Path -LiteralPath 'C:\ClusterStorage') {
        $volumes = @(Get-ChildItem -LiteralPath 'C:\ClusterStorage' -ErrorAction SilentlyContinue)
        if ($volumes.Count -gt 0) { $why += ('C:\ClusterStorage holds ' + $volumes.Count + ' cluster shared volume(s)') }
    }
    return $why
}
# The local disks a clear may touch: members of a pool that is not primordial, and partitioned or offline disks. Boot, system and skipBus disks are left out.
function Get-StorageWipeCandidate {
    $list = New-Object System.Collections.ArrayList
    $seen = @{}
    $disks = @(Get-Disk -ErrorAction SilentlyContinue)
    $bootKeys = @{}
    foreach ($d in $disks) { if ($d.IsBoot -or $d.IsSystem) { $bootKeys[(Get-StorageDiskKey $d)] = $true } }
    foreach ($pool in @(Get-StoragePool -ErrorAction SilentlyContinue | Where-Object { -not $_.IsPrimordial })) {
        foreach ($pd in @(Get-PhysicalDisk -StoragePool $pool -ErrorAction SilentlyContinue)) {
            $key = Get-StorageDiskKey $pd
            if ($skipBus -contains [string]$pd.BusType) { continue }
            if ($key -and $bootKeys.ContainsKey($key)) { continue }
            if ($key -and $seen.ContainsKey($key)) { continue }
            if ($key) { $seen[$key] = $true }
            [void]$list.Add([pscustomobject]@{ n = $null; id = $key; sn = ([string]$pd.SerialNumber).Trim(); uid = ([string]$pd.UniqueId).Trim(); size = [int64]$pd.Size; model = ([string]$pd.Model).Trim(); bus = [string]$pd.BusType; ps = ''; why = ('member of pool ' + [string]$pool.FriendlyName) })
        }
    }
    foreach ($d in $disks) {
        if ($d.IsBoot -or $d.IsSystem) { continue }
        if ($skipBus -contains [string]$d.BusType) { continue }
        if ([string]$d.PartitionStyle -eq 'RAW' -and [string]$d.OperationalStatus -eq 'Online') { continue }
        $key = Get-StorageDiskKey $d
        if ($key -and $seen.ContainsKey($key)) { continue }
        if ($key) { $seen[$key] = $true }
        $model = ([string]$d.Model).Trim()
        if (-not $model) { $model = ([string]$d.FriendlyName).Trim() }
        [void]$list.Add([pscustomobject]@{ n = [int]$d.Number; id = $key; sn = ([string]$d.SerialNumber).Trim(); uid = ([string]$d.UniqueId).Trim(); size = [int64]$d.Size; model = $model; bus = [string]$d.BusType; ps = [string]$d.PartitionStyle; why = ('partition style ' + [string]$d.PartitionStyle + ', ' + [string]$d.OperationalStatus) })
    }
    return $list.ToArray()
}
'@

$script:ReadBody = @'
$Az = @{ err = @{}; nics = @(); remote = $null; time = $null; sbe = @(); sbeHeld = @(); drv = @(); adm = $null; stor = $null; san = $null; domainJoin = $null; reboot = $false }
function Invoke-Section([string]$name, [scriptblock]$sb) {
    try { & $sb } catch { $Az.err[$name] = $_.Exception.Message }
}
function Test-LinkLocal([string]$ip) { return $ip -like '169.254.*' }

$os = Get-CimInstance Win32_OperatingSystem
$ubr = ''
try { $ubr = [string](Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').UBR } catch { $ubr = '' }

# ---- ports, found by MAC
Invoke-Section 'nics' {
    $Az.nics = @(foreach ($a in @(Get-NetAdapter -Physical)) {
            $idx = $a.ifIndex
            $ips = @(Get-NetIPAddress -InterfaceIndex $idx -AddressFamily IPv4 -ErrorAction SilentlyContinue | ForEach-Object { '{0}/{1}/{2}' -f $_.IPAddress, $_.PrefixLength, $_.PrefixOrigin })
            $gw = @(Get-NetRoute -InterfaceIndex $idx -AddressFamily IPv4 -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue | ForEach-Object { [string]$_.NextHop })
            $ipif = Get-NetIPInterface -InterfaceIndex $idx -AddressFamily IPv4 -ErrorAction SilentlyContinue
            $dns = @(Get-DnsClientServerAddress -InterfaceIndex $idx -AddressFamily IPv4 -ErrorAction SilentlyContinue | ForEach-Object { $_.ServerAddresses })
            $pci = ''
            if ($a.PnPDeviceID -match '^(PCI\\VEN_[0-9A-Fa-f]{4}&DEV_[0-9A-Fa-f]{4})') { $pci = $Matches[1].ToUpperInvariant() }
            $vlan = $null
            # The management port, and (D62) the storage-only ports: a VLAN ID left on one of those is cleared before Network ATC.
            $iscsiMacs = @(Get-P $P 'iscsiMacs' @() | ForEach-Object { Get-MacKey ([string]$_) })
            $vlanMacs = @(@([string](Get-P $P 'mgmtMac' '')) + @(Get-P $P 'storageMacs' @()) + $iscsiMacs | ForEach-Object { Get-MacKey ([string]$_) })
            if ($vlanMacs -contains (Get-MacKey $a.MacAddress)) {
                $vp = Get-NetAdapterAdvancedProperty -Name $a.Name -RegistryKeyword 'VlanID' -ErrorAction SilentlyContinue
                if ($vp) { $vlan = [int](@($vp.RegistryValue)[0]) }
            }
            # An iSCSI port (Learn step 3): its frame size and its persistent /32 routes, as 'prefix|next hop'.
            $mtu = $null
            $routes = @()
            if ($iscsiMacs -contains (Get-MacKey $a.MacAddress)) {
                $jp = Get-NetAdapterAdvancedProperty -Name $a.Name -RegistryKeyword '*JumboPacket' -ErrorAction SilentlyContinue
                if ($jp) { $mtu = [int](@($jp.RegistryValue)[0]) }
                $routes = @(Get-NetRoute -InterfaceIndex $idx -AddressFamily IPv4 -PolicyStore PersistentStore -ErrorAction SilentlyContinue | Where-Object { [string]$_.DestinationPrefix -like '*/32' } | ForEach-Object { '{0}|{1}' -f $_.DestinationPrefix, $_.NextHop })
            }
            $dhcpState = ''
            if ($ipif) { $dhcpState = [string]$ipif.Dhcp }
            # IPv4 autoconfiguration (link-local 169.254 addresses) is separate from DHCP: 1 = on (the Windows default), 0 = off.
            $autoconf = 1
            try {
                $av = (Get-ItemProperty -Path ('HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces\' + $a.InterfaceGuid) -Name IPAutoconfigurationEnabled -ErrorAction Stop).IPAutoconfigurationEnabled
                if ($null -ne $av) { $autoconf = [int]$av }
            } catch { $autoconf = 1 }
            # Whether the adapter is real hardware, and where it sits on the PCI bus: the NicNames step refuses a virtual device, and reports a PCI location that differs from the file.
            $hwif = $true
            if ($a.PSObject.Properties['HardwareInterface']) { $hwif = [bool]$a.HardwareInterface }
            $loc = $null
            try {
                $hw = Get-NetAdapterHardwareInfo -Name $a.Name -ErrorAction Stop
                if ($hw) {
                    $b = $null; $dv = $null; $fn = $null
                    if ($hw.PSObject.Properties['Bus']) { $b = $hw.Bus } elseif ($hw.PSObject.Properties['BusNumber']) { $b = $hw.BusNumber }
                    if ($hw.PSObject.Properties['Device']) { $dv = $hw.Device } elseif ($hw.PSObject.Properties['DeviceNumber']) { $dv = $hw.DeviceNumber }
                    if ($hw.PSObject.Properties['Function']) { $fn = $hw.Function } elseif ($hw.PSObject.Properties['FunctionNumber']) { $fn = $hw.FunctionNumber }
                    if ($null -ne $b -and $null -ne $dv -and $null -ne $fn) { $loc = New-Object psobject -Property @{ bus = [int]$b; device = [int]$dv; function = [int]$fn } }
                }
            } catch { $loc = $null }
            [pscustomobject]@{ n = $a.Name; mac = (Get-MacKey $a.MacAddress); st = [string]$a.Status; pci = $pci; drv = [string]$a.DriverVersionString
                desc = [string]$a.InterfaceDescription; dhcp = $dhcpState; autoconf = $autoconf; ips = $ips; gw = $gw; dns = $dns; vlan = $vlan; mtu = $mtu; routes = $routes; hwif = $hwif; loc = $loc }
        })
}

# ---- remote management and ping
Invoke-Section 'remote' {
    $svc = Get-Service WinRM
    $listeners = @(Get-ChildItem WSMan:\localhost\Listener -ErrorAction SilentlyContinue).Count
    # A listener for every address (Address=*): one for the management address only is not reached when a node connects to its own name and tries another address (a link-local one).
    $allListener = @(Get-ChildItem WSMan:\localhost\Listener -ErrorAction SilentlyContinue | Where-Object { @($_.Keys) -contains 'Address=*' -and @($_.Keys) -contains 'Transport=HTTP' }).Count
    $deny = (Get-ItemProperty 'HKLM:\System\CurrentControlSet\Control\Terminal Server').fDenyTSConnections
    $rdpRules = @(Get-NetFirewallRule -DisplayGroup 'Remote Desktop' -ErrorAction SilentlyContinue | Where-Object { [string]$_.Enabled -eq 'True' }).Count
    $icmp4 = @(Get-NetFirewallRule -Name 'FPS-ICMP4-ERQ-In' -ErrorAction SilentlyContinue | Where-Object { [string]$_.Enabled -eq 'True' }).Count
    $icmp6 = @(Get-NetFirewallRule -Name 'FPS-ICMP6-ERQ-In' -ErrorAction SilentlyContinue | Where-Object { [string]$_.Enabled -eq 'True' }).Count
    $Az.remote = [pscustomobject]@{ winrm = [string]$svc.Status; winrmStart = [string]$svc.StartType; listeners = $listeners; allListener = $allListener; rdpDeny = [int]$deny; rdpRules = $rdpRules; icmp4 = $icmp4; icmp6 = $icmp6 }
}

# ---- time
Invoke-Section 'time' {
    $w = Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Services\W32Time\Parameters'
    $src = (& w32tm.exe /query /source 2>$null | Select-Object -First 1)
    $zone = ''
    try { $zone = [string](Get-TimeZone).Id } catch { $zone = '' }
    $Az.time = [pscustomobject]@{ type = [string](Get-P $w 'Type' ''); peers = [string](Get-P $w 'NtpServer' ''); src = [string]$src; zone = $zone }
}

# ---- the OEM's SBE package in C:\SBE
$sbeDir = [string](Get-P $P 'sbeDir' '#AZL-CONST:SbeDirectory')
Invoke-Section 'sbe' {
    $Az.sbe = @(foreach ($f in @(Get-P $P 'sbeFiles' @())) {
            $path = Join-Path $sbeDir $f.name
            $len = 0
            $ok = $false
            if (Test-Path -LiteralPath $path -PathType Leaf) {
                $len = (Get-Item -LiteralPath $path).Length
                if ($len -eq [int64]$f.size) { $ok = ((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -ieq [string]$f.sha256) }
            }
            [pscustomobject]@{ n = [string]$f.name; len = [int64]$len; ok = $ok }
        })
}

# ---- what C:\SBE holds, by file name only (read only, no content read, nothing removed). Asked for when the spec names no package: no SBE
# is configured, and files an earlier delivery left there are reported so the operator knows; the toolkit does not remove them.
Invoke-Section 'sbeHeld' {
    if (@(Get-P $P 'sbeFiles' @()).Count -eq 0 -and (Test-Path -LiteralPath $sbeDir -PathType Container)) {
        $Az.sbeHeld = @(Get-ChildItem -LiteralPath $sbeDir -File -ErrorAction Stop | Sort-Object Name | ForEach-Object { [string]$_.Name })
    }
}

# ---- network drivers the SBE carries, for the ports that exist here
Invoke-Section 'drivers' {
    $zipName = [string](Get-P $P 'sbeZip' '')
    $zipOk = $zipName -and @($Az.sbe | Where-Object { $_.n -eq $zipName -and $_.ok }).Count -gt 0
    if (-not $zipOk) { return }
    $wanted = @($Az.nics | ForEach-Object { $_.pci } | Where-Object { $_ } | Select-Object -Unique)
    $roots = @(Get-P $P 'driverPaths' @() | ForEach-Object { ([string]$_).Trim('/') })
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = [IO.Compression.ZipFile]::OpenRead((Join-Path $sbeDir $zipName))
    try {
        $found = @()
        foreach ($e in $zip.Entries) {
            $full = $e.FullName -replace '\\', '/'
            if ($full -notlike '*.inf') { continue }
            $inRoot = $false
            foreach ($r in $roots) { if ($full -like ($r + '/*')) { $inRoot = $true } }
            if (-not $inRoot) { continue }
            $sr = New-Object IO.StreamReader($e.Open())
            try { $text = $sr.ReadToEnd() } finally { $sr.Close() }
            $ids = @([regex]::Matches($text.ToUpperInvariant(), 'PCI\\VEN_[0-9A-F]{4}&DEV_[0-9A-F]{4}') | ForEach-Object { $_.Value } | Select-Object -Unique | Where-Object { $wanted -contains $_ })
            if ($ids.Count -eq 0) { continue }
            $ver = [regex]::Match($text, '(?im)^\s*DriverVer\s*=\s*[^,]+,\s*([\d.]+)').Groups[1].Value
            $found += [pscustomobject]@{ inf = (Split-Path $full -Leaf); ver = $ver; entry = $full; ids = $ids }
        }
        $Az.drv = $found
    }
    finally { $zip.Dispose() }
}

# ---- the deployment's local administrator
Invoke-Section 'admin' {
    $user = [string](Get-P $P 'adminUser' '')
    if (-not $user) { return }
    $u = Get-LocalUser -Name $user -ErrorAction SilentlyContinue
    $inAdmins = $false
    $pwOk = $null
    if ($u) {
        $members = @(& net.exe localgroup Administrators 2>$null)
        $inAdmins = [bool]@($members | Where-Object { $_ -ieq $user -or $_ -like ('*\' + $user) }).Count
        $pw = [string](Get-P $S 'adminPassword' '')
        if ($pw -and $u.Enabled) {
            try {
                Add-Type -AssemblyName System.DirectoryServices.AccountManagement
                $ctx = New-Object System.DirectoryServices.AccountManagement.PrincipalContext('Machine')
                $pwOk = [bool]$ctx.ValidateCredentials($user, $pw)
                $ctx.Dispose()
            }
            catch { $pwOk = $null }
        }
    }
    $Az.adm = [pscustomobject]@{ ex = [bool]$u; en = $(if ($u) { [bool]$u.Enabled } else { $false }); adm = $inAdmins; pw = $pwOk }
}

# ---- storage left over from an earlier deployment (counts, the disks a clear could touch with serial, size, model, bus and partition style, and whether the node belongs to a cluster; nothing is changed)
#AZL-HOOK:StorageHelper
Invoke-Section 'storage' {
    $pools = @(Get-StoragePool -ErrorAction SilentlyContinue | Where-Object { -not $_.IsPrimordial }).Count
    $vdisks = @(Get-VirtualDisk -ErrorAction SilentlyContinue).Count
    $dirty = @(Get-StorageWipeCandidate)
    $why = @(Get-DeployedClusterEvidence)
    $Az.stor = [pscustomobject]@{ pools = $pools; vdisks = $vdisks; dirty = $dirty; cluster = [pscustomobject]@{ deployed = ($why.Count -gt 0); why = $why } }
}

# ---- SAN. Always, read only: the Fibre Channel and iSCSI disks this node sees, so a SAN the file does not declare is found (disks: one entry per disk, so an unclaimed multipath shows as
# the same UniqueId on several disks). When the file declares a SAN (san): also MPIO, MSDSM, the FC ports, the iSCSI initiator, portals and sessions.
Invoke-Section 'san' {
    $declared = [bool](Get-P $P 'san' $false)
    $feature = ''
    $hw = @()
    $lb = ''
    $set = @{}
    $ports = @()
    $iqn = @()
    $paths = @{}
    $mpioRead = $false
    try { foreach ($d in @((Get-CimInstance -Namespace root/wmi -ClassName MPIO_DISK_INFO -ErrorAction Stop).DriveInfo)) { $paths[([string]$d.SerialNumber).Trim()] = [int]$d.NumberPaths }; $mpioRead = $true } catch { $paths = @{} }
    $avail = @()
    $mpdev = @()
    $mpdevRead = $false
    $disks = @(Get-Disk -ErrorAction SilentlyContinue | Where-Object { @('Fibre Channel', 'iSCSI') -contains [string]$_.BusType } | Select-Object -First 64 | ForEach-Object {
            $lun = $null
            if ([string]$_.Location -match 'L(\d+)\)?$') { $lun = [int]$Matches[1] }
            $serial = ([string]$_.SerialNumber).Trim()
            $count = 0
            if ($paths.ContainsKey($serial)) { $count = $paths[$serial] }
            [pscustomobject]@{ n = $_.Number; bus = [string]$_.BusType; gb = [math]::Round($_.Size / 1GB, 1); ps = [string]$_.PartitionStyle; sn = $serial; uid = ([string]$_.UniqueId).Trim(); lun = $lun; paths = $count; st = [string]$_.OperationalStatus }
        })
    $iscsiSvc = ''
    $iscsiClaim = ''
    $portals = @()
    $sessions = @()
    $intentAdapters = @()
    $intentsRead = $false
    $qos = @()
    if ($declared) {
        try { $feature = [string](Get-WindowsOptionalFeature -Online -FeatureName MultipathIO).State } catch { $feature = 'Unknown' }
        if (Get-Command Get-MSDSMSupportedHW -ErrorAction SilentlyContinue) {
            $hw = @(Get-MSDSMSupportedHW -ErrorAction SilentlyContinue | ForEach-Object { ('{0}|{1}' -f ([string]$_.VendorId).Trim(), ([string]$_.ProductId).Trim()) })
            $lb = [string](Get-MSDSMGlobalDefaultLoadBalancePolicy -ErrorAction SilentlyContinue)
            $m = Get-MPIOSetting -ErrorAction SilentlyContinue
            if ($m) { foreach ($prop in $m.PSObject.Properties) { if ($prop.Value -is [ValueType] -or $prop.Value -is [string]) { $set[$prop.Name] = [string]$prop.Value } } }
        }
        # What MPIO itself claims (mpclaim -s -d): Get-MPIOAvailableHW (IsMultipathed) and MPIO's own device list, HKLM\SYSTEM\CurrentControlSet\Control\MPDEV\MPIOSupportedDeviceList
        # (each entry is the vendor padded to 8 characters and the product padded to 16). A device in the MSDSM list but not in this one is not claimed.
        if (Get-Command Get-MPIOAvailableHW -ErrorAction SilentlyContinue) {
            try { $avail = @(Get-MPIOAvailableHW -ErrorAction Stop | ForEach-Object { [pscustomobject]@{ vendor = ([string]$_.VendorId).Trim(); product = ([string]$_.ProductId).Trim(); multipathed = [bool]$_.IsMultipathed } }) } catch { $avail = @() }
        }
        $mpdevKey = Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\MPDEV' -ErrorAction SilentlyContinue
        if ($mpdevKey) {
            $mpdevRead = $true
            if ($mpdevKey.PSObject.Properties['MPIOSupportedDeviceList']) {
                $mpdev = @($mpdevKey.MPIOSupportedDeviceList | ForEach-Object { $entry = [string]$_; if ($entry.Length -gt 8) { ('{0}|{1}' -f $entry.Substring(0, 8).Trim(), $entry.Substring(8).Trim()) } else { ('{0}|' -f $entry.Trim()) } })
            }
        }
        $ports = @(Get-InitiatorPort -ErrorAction SilentlyContinue | Where-Object { [string]$_.ConnectionType -eq 'Fibre Channel' } |
                ForEach-Object { [pscustomobject]@{ wwpn = (([string]$_.PortAddress) -replace '[:\-\s]', '').ToLowerInvariant(); up = [string]$_.OperationalStatus } })
        $iqn = @(Get-InitiatorPort -ErrorAction SilentlyContinue | Where-Object { [string]$_.ConnectionType -eq 'iSCSI' } | ForEach-Object { [string]$_.NodeAddress })
        if ((Get-P $P 'sanType' '') -eq 'iscsi') {
            $svc = Get-Service MSiSCSI -ErrorAction SilentlyContinue
            if ($svc) { $iscsiSvc = ('{0}/{1}' -f $svc.Status, $svc.StartType) }
            if (Get-Command Get-MSDSMAutomaticClaimSettings -ErrorAction SilentlyContinue) { $iscsiClaim = [string](Get-MSDSMAutomaticClaimSettings).iSCSI }
            # Learn step 3.1: the iSCSI ports stay outside Network ATC. The adapters of every intent, when the node answers (a node without Network ATC reads nothing).
            if (-not (Get-Command Get-NetIntent -ErrorAction SilentlyContinue)) { $intentsRead = $true }   # no Network ATC on this node: no adapter is in an intent
            else {
                try {
                    $intentAdapters = @(Get-NetIntent -ErrorAction Stop | ForEach-Object { ([string]$_.NetAdapterNameCsv) -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
                    $intentsRead = $true
                } catch { $intentAdapters = @() }
            }
            if (Get-Command Get-NetQosPolicy -ErrorAction SilentlyContinue) { $qos = @(Get-NetQosPolicy -ErrorAction SilentlyContinue | ForEach-Object { [string]$_.Name }) }
            if ($svc -and [string]$svc.Status -eq 'Running' -and (Get-Command Get-IscsiTargetPortal -ErrorAction SilentlyContinue)) {
                try { $portals = @(Get-IscsiTargetPortal -ErrorAction Stop | ForEach-Object { [pscustomobject]@{ addr = [string]$_.TargetPortalAddress; port = [int]$_.TargetPortalPortNumber; init = [string]$_.InitiatorPortalAddress } }) } catch { $portals = @() }
                try {
                    $sessions = @(Get-IscsiSession -ErrorAction Stop | ForEach-Object {
                            $sess = $_
                            $conn = $sess | Get-IscsiConnection -ErrorAction SilentlyContinue | Select-Object -First 1
                            if ($conn) { [pscustomobject]@{ iqn = [string]$sess.TargetNodeAddress; portal = [string]$conn.TargetAddress; init = [string]$conn.InitiatorAddress; persistent = [bool]$sess.IsPersistent; mpio = [bool]$sess.IsMultipathEnabled } }
                        })
                }
                catch { $sessions = @() }
            }
        }
    }
    $Az.san = [pscustomobject]@{ feature = $feature; hw = $hw; lb = $lb; set = $set; fc = $ports; iqn = $iqn; disks = $disks; iscsiSvc = $iscsiSvc; iscsiClaim = $iscsiClaim; portals = $portals; sessions = $sessions; intentAdapters = $intentAdapters; intentsRead = $intentsRead; qos = $qos; avail = $avail; mpdev = $mpdev; mpdevRead = $mpdevRead; mpioRead = $mpioRead }
}

#AZL-HOOK:DomainJoinRead
$rebootPending = [bool]((Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') -or
    (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired'))

# A section that came back with nothing says why, so a read that returns no data is never mistaken for a node that has none.
if (@($Az.nics).Count -eq 0 -and -not $Az.err.ContainsKey('nics')) { $Az.err['nics'] = 'Get-NetAdapter -Physical returned no adapter (not elevated, or the NetAdapter module is not available)' }
if ($null -eq $Az.remote -and -not $Az.err.ContainsKey('remote')) { $Az.err['remote'] = 'the remote management section returned no data' }
if ($null -eq $Az.time -and -not $Az.err.ContainsKey('time')) { $Az.err['time'] = 'the time section returned no data' }
if ($null -eq $Az.adm -and [string](Get-P $P 'adminUser' '') -and -not $Az.err.ContainsKey('admin')) { $Az.err['admin'] = 'the local administrator section returned no data' }
Write-Result ([pscustomobject]@{
        v = 1; host = $env:COMPUTERNAME; boot = $os.LastBootUpTime.ToUniversalTime().ToString('o'); os = ('{0}.{1}' -f $os.Version, $ubr); reboot = $rebootPending
        nics = $Az.nics; remote = $Az.remote; time = $Az.time; sbe = $Az.sbe; sbeHeld = $Az.sbeHeld; drv = $Az.drv; admin = $Az.adm; stor = $Az.stor; san = $Az.san; domainJoin = $Az.domainJoin; err = $Az.err
    })
'@

$script:ApplyBody = @'
#AZL-HOOK:StorageHelper
$sbeDir = [string](Get-P $P 'sbeDir' '#AZL-CONST:SbeDirectory')
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$results = New-Object System.Collections.ArrayList
$Az = @{ reboot = $false; restartRequired = $false }
function Add-Result([string]$id, [string]$status, [string]$detail) { [void]$results.Add([pscustomobject]@{ id = $id; status = $status; detail = $detail }) }
function Get-NicByMac([string]$mac) {
    return (Get-NetAdapter -Physical | Where-Object { (Get-MacKey $_.MacAddress) -eq (Get-MacKey $mac) } | Select-Object -First 1)
}

function Invoke-Action($a) {
    $id = [string](Get-P $a 'id' '')
    switch ([string](Get-P $a 'kind' '')) {
        'winrm' {
            Set-Service -Name WinRM -StartupType Automatic
            if ((Get-Service WinRM).Status -ne 'Running') { Start-Service WinRM }
            if (@(Get-ChildItem WSMan:\localhost\Listener -ErrorAction SilentlyContinue).Count -eq 0) { Enable-PSRemoting -Force -SkipNetworkProfileCheck | Out-Null }
            if (@(Get-ChildItem WSMan:\localhost\Listener -ErrorAction SilentlyContinue | Where-Object { @($_.Keys) -contains 'Address=*' -and @($_.Keys) -contains 'Transport=HTTP' }).Count -eq 0) {
                New-WSManInstance -ResourceURI winrm/config/Listener -SelectorSet @{ Address = '*'; Transport = 'HTTP' } -ValueSet @{} | Out-Null
            }
            return 'WinRM running, automatic, listening on every address'
        }
        'rdp' {
            Set-ItemProperty -Path 'HKLM:\System\CurrentControlSet\Control\Terminal Server' -Name fDenyTSConnections -Value 0
            Enable-NetFirewallRule -DisplayGroup 'Remote Desktop'
            return 'RDP allowed, firewall group enabled'
        }
        'icmp' {
            # The built-in File and Printer Sharing echo request rules of Windows Defender Firewall (IPv4 and IPv6): fixed rule names of the operating system.
            foreach ($n in 'FPS-ICMP4-ERQ-In', 'FPS-ICMP6-ERQ-In') { Enable-NetFirewallRule -Name $n -ErrorAction SilentlyContinue }
            return 'ICMP echo rules enabled'
        }
        'sbe-file' {
            New-Item -ItemType Directory -Force -Path $sbeDir | Out-Null
            $final = Join-Path $sbeDir ([string]$a.name)
            $tmp = $final + '.part'
            # node_pull: the node downloads the file from the address in infrastructure.yml (hardware.sbe.node_pull_url);
            # the toolkit never sends the file itself. A winrm_copy file never reaches this action.
            $url = [string](Get-P $a 'url' '')
            if (-not $url) { throw ('No download address for ' + $a.name + ' and it is not in ' + $sbeDir) }
            $need = [int64](Get-P $a 'size' 0)
            if ($need -gt 0) {
                $free = (Get-PSDrive -Name ($sbeDir.Substring(0, 1))).Free
                if ($free -lt ($need + 104857600)) { throw ('Only ' + [math]::Round($free / 1MB) + ' MB free on ' + $sbeDir.Substring(0, 2) + '; ' + $a.name + ' needs ' + [math]::Round($need / 1MB) + ' MB plus 100 MB') }
            }
            if (Test-Path $tmp) { Remove-Item $tmp -Force }
            if ($url.StartsWith('\\')) { Copy-Item -LiteralPath $url -Destination $tmp -Force }
            else { Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile $tmp }
            $hash = (Get-FileHash -LiteralPath $tmp -Algorithm SHA256).Hash
            if ($hash -ine [string]$a.sha256) { Remove-Item $tmp -Force; throw ('SHA-256 of ' + $a.name + ' is ' + $hash + ', expected ' + $a.sha256) }
            if (Test-Path $final) { Remove-Item $final -Force }
            Move-Item -LiteralPath $tmp -Destination $final
            return ($a.name + ' pulled from ' + $url + ' and SHA-256 verified')
        }
        'driver' {
            Add-Type -AssemblyName System.IO.Compression.FileSystem
            $zipPath = Join-Path $sbeDir ([string]$a.zip)
            # Nothing is left behind: unpack to a temporary folder, install with pnputil (the driver store keeps its own copy) and delete the folder
            # even when the install fails. A copy an earlier version left under C:\ProgramData\AzureLocal\drivers is removed too.
            $legacy = Join-Path 'C:\ProgramData\AzureLocal\drivers' ([string]$a.folder)
            if (Test-Path $legacy) { Remove-Item $legacy -Recurse -Force }
            $dir = Join-Path ([IO.Path]::GetTempPath()) ('azl-driver-' + [guid]::NewGuid().ToString('N'))
            New-Item -ItemType Directory -Force -Path $dir | Out-Null
            try {
                $entryDir = ([string]$a.entry -replace '\\', '/')
                $entryDir = $entryDir.Substring(0, $entryDir.LastIndexOf('/'))
                $zip = [IO.Compression.ZipFile]::OpenRead($zipPath)
                try {
                    foreach ($e in $zip.Entries) {
                        $full = $e.FullName -replace '\\', '/'
                        if (-not $e.Name -or -not $full.StartsWith($entryDir + '/')) { continue }
                        $out = [IO.Path]::GetFullPath((Join-Path $dir ($full.Substring($entryDir.Length + 1) -replace '/', '\')))
                        if (-not $out.StartsWith($dir, [StringComparison]::OrdinalIgnoreCase)) { throw ('Entry ' + $full + ' unpacks outside ' + $dir) }
                        New-Item -ItemType Directory -Force -Path (Split-Path $out) | Out-Null
                        [IO.Compression.ZipFileExtensions]::ExtractToFile($e, $out, $true)
                    }
                }
                finally { $zip.Dispose() }
                foreach ($cat in @(Get-ChildItem -LiteralPath $dir -Filter '*.cat' -Recurse)) {
                    $sig = Get-AuthenticodeSignature -LiteralPath $cat.FullName
                    if ([string]$sig.Status -ne 'Valid') { throw ($cat.Name + ' has signature ' + $sig.Status) }
                }
                $infPath = Join-Path $dir ([string]$a.inf)
                $out = & pnputil.exe /add-driver $infPath /install 2>&1
                $code = $LASTEXITCODE
                if ($code -notin 0, 259, 3010) { throw ('pnputil ' + $a.inf + ' exit ' + $code + ': ' + ($out -join ' ')) }
                if ($code -eq 3010) { $Az.restartRequired = $true }
                return ('driver ' + $a.inf + ' ' + $a.ver + ' installed (pnputil ' + $code + ')')
            }
            finally { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }
        }
        'nic-clean' {
            $nic = Get-NicByMac ([string]$a.mac)
            if (-not $nic) { throw ('No port with MAC ' + $a.mac) }
            Set-NetIPInterface -InterfaceIndex $nic.ifIndex -AddressFamily IPv4 -Dhcp Disabled
            Get-NetRoute -InterfaceIndex $nic.ifIndex -AddressFamily IPv4 -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue | Remove-NetRoute -Confirm:$false -ErrorAction SilentlyContinue
            # IPv4 autoconfiguration off too: DHCP off alone leaves Windows assigning a link-local (169.254) address to the port, and a node that tries it when it connects to its own name fails.
            Set-ItemProperty -Path ('HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces\' + $nic.InterfaceGuid) -Name IPAutoconfigurationEnabled -Value 0 -Type DWord
            Get-NetIPAddress -InterfaceIndex $nic.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue | Remove-NetIPAddress -Confirm:$false -ErrorAction SilentlyContinue
            return ($nic.Name + ': DHCP off, link-local autoconfiguration off, no address, no default route')
        }
        'nic-static' {
            $nic = Get-NicByMac ([string]$a.mac)
            if (-not $nic) { throw ('AdapterMissing: no port with MAC ' + $a.mac + ' (the adapter is BIOS-disabled or not present)') }
            $gateway = [string](Get-P $a 'gateway' '')
            $wantIp = [string]$a.ip
            $wantDns = @(Get-P $a 'dns' @() | ForEach-Object { [string]$_ })
            # A Disabled port is enabled. The management port must also have a link (up to 30 seconds) before its address is set: a port that is not cabled is
            # reported as NoCarrier, separately from a missing adapter. skipLinkCheck is for a standby port.
            if ([string]$nic.Status -eq 'Disabled') { Enable-NetAdapter -Name $nic.Name -Confirm:$false }
            if ([bool](Get-P $a 'management' $false) -and -not [bool](Get-P $a 'skipLinkCheck' $false)) {
                $up = $false
                for ($k = 0; $k -lt 15 -and -not $up; $k++) {
                    $nic = Get-NicByMac ([string]$a.mac)
                    if ($nic -and [string]$nic.Status -eq 'Up') { $up = $true } else { Start-Sleep -Seconds 2 }
                }
                if (-not $up) { throw ('NoCarrier: ' + $a.mac + ' has no link after 30 seconds (not cabled, or the switch port is down); skipLinkCheck is for a standby port') }
            }
            # Already configured only when everything matches: address, prefix, origin Manual, DHCP off, the default route in the PERSISTENT store, the name servers.
            $have = Get-NetIPAddress -InterfaceIndex $nic.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object { $_.IPAddress -eq $wantIp -and $_.PrefixOrigin -eq 'Manual' -and $_.PrefixLength -eq [int]$a.prefix }
            $ipif = Get-NetIPInterface -InterfaceIndex $nic.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue
            $dhcpOff = [bool]($ipif -and [string]$ipif.Dhcp -eq 'Disabled')
            $route = $null
            if ($gateway) { $route = Get-NetRoute -InterfaceIndex $nic.ifIndex -AddressFamily IPv4 -DestinationPrefix '0.0.0.0/0' -PolicyStore PersistentStore -ErrorAction SilentlyContinue | Where-Object { $_.NextHop -eq $gateway } }
            $dnsNow = @(Get-DnsClientServerAddress -InterfaceIndex $nic.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue | ForEach-Object { $_.ServerAddresses })
            $dnsOk = (@($wantDns | Where-Object { $dnsNow -notcontains $_ }).Count -eq 0)
            $routeOk = ($route -or -not $gateway)
            if ($have -and $dhcpOff -and $routeOk -and $dnsOk) { return ($nic.Name + ': already ' + $wantIp) }
            if ($have -and $dhcpOff -and $routeOk) {
                Set-DnsClientServerAddress -InterfaceIndex $nic.ifIndex -ServerAddresses $wantDns
                return ($nic.Name + ': DNS ' + ($wantDns -join ',') + ' set')
            }
            try {
                # DHCP off first (New-NetIPAddress on a DHCP-enabled port can fail), then the address and the default route in one call.
                Set-NetIPInterface -InterfaceIndex $nic.ifIndex -AddressFamily IPv4 -Dhcp Disabled
                Get-NetIPAddress -InterfaceIndex $nic.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue | Remove-NetIPAddress -Confirm:$false -ErrorAction SilentlyContinue
                Get-NetRoute -InterfaceIndex $nic.ifIndex -AddressFamily IPv4 -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue | Remove-NetRoute -Confirm:$false -ErrorAction SilentlyContinue
                if ($gateway) { New-NetIPAddress -InterfaceIndex $nic.ifIndex -IPAddress $wantIp -PrefixLength ([int]$a.prefix) -DefaultGateway $gateway | Out-Null }
                else { New-NetIPAddress -InterfaceIndex $nic.ifIndex -IPAddress $wantIp -PrefixLength ([int]$a.prefix) | Out-Null }
                if ($wantDns.Count) { Set-DnsClientServerAddress -InterfaceIndex $nic.ifIndex -ServerAddresses $wantDns }
            }
            catch {
                Set-NetIPInterface -InterfaceIndex $nic.ifIndex -AddressFamily IPv4 -Dhcp Enabled
                throw ('Static address failed, DHCP turned back on: ' + $_.Exception.Message)
            }
            return ($nic.Name + ': static ' + $wantIp + '/' + $a.prefix + $(if ($gateway) { ' gateway ' + $gateway } else { '' }))
        }
        'nic-dns' {
            $nic = Get-NicByMac ([string]$a.mac)
            if (-not $nic) { throw ('No port with MAC ' + $a.mac) }
            Set-DnsClientServerAddress -InterfaceIndex $nic.ifIndex -ServerAddresses @($a.servers)
            return ($nic.Name + ': DNS ' + (@($a.servers) -join ','))
        }
        'nic-disable' {
            $nic = Get-NicByMac ([string]$a.mac)
            if (-not $nic) { throw ('No port with MAC ' + $a.mac) }
            Disable-NetAdapter -Name $nic.Name -Confirm:$false
            return ($nic.Name + ': disabled')
        }
        'ntp' {
            # Fixed by Microsoft (Learn: Install the Azure Stack HCI operating system, Configure the operating system using SConfig; Windows Time service tools and
            # settings): the peer flag 0x8 sends the requests as an NTP client, /syncfromflags:manual takes the peers named here, and /reliable:no keeps this
            # machine from announcing itself as a reliable time source (that setting only matters on a domain controller).
            $peers = (@($a.servers) | ForEach-Object { $_ + ',0x8' }) -join ' '
            & w32tm.exe /config /manualpeerlist:"$peers" /syncfromflags:manual /reliable:no /update | Out-Null
            Restart-Service w32time
            Start-Sleep -Seconds 3
            & w32tm.exe /resync /force 2>&1 | Out-Null
            return ('time source ' + (@($a.servers) -join ','))
        }
        'timezone' {
            $zone = [string]$a.zone
            if ((Get-TimeZone).Id -ieq $zone) { return ('time zone already ' + $zone) }
            Set-TimeZone -Id $zone
            return ('time zone ' + $zone)
        }
        'hostname' {
            Rename-Computer -NewName ([string]$a.name) -Force
            $Az.reboot = $true
            return ('renamed to ' + $a.name + ' (restart needed)')
        }
        'admin' {
            $user = [string]$a.user
            if ($user -in 'Administrator', 'Guest') { throw ('Refusing built-in account ' + $user + ' as the deployment administrator') }
            $pw = [string](Get-P $S 'adminPassword' '')
            $secure = $null
            if ($pw) { $secure = ConvertTo-SecureString -String $pw -AsPlainText -Force }
            $u = Get-LocalUser -Name $user -ErrorAction SilentlyContinue
            if (-not $u) {
                if (-not $secure) { throw ('No password was given for the new account ' + $user) }
                New-LocalUser -Name $user -Password $secure -PasswordNeverExpires -Description 'Azure Local deployment administrator' | Out-Null
            }
            else {
                if ($a.setPassword -and $secure) { Set-LocalUser -Name $user -Password $secure }
                Set-LocalUser -Name $user -PasswordNeverExpires $true
                if (-not $u.Enabled) { Enable-LocalUser -Name $user }
            }
            $members = @(& net.exe localgroup Administrators 2>$null)
            if (-not @($members | Where-Object { $_ -ieq $user -or $_ -like ('*\' + $user) }).Count) { Add-LocalGroupMember -Group Administrators -Member $user }
            return ($user + ' present, enabled, in Administrators')
        }
        'mpio-feature' {
            try { $feature = [string](Get-WindowsOptionalFeature -Online -FeatureName MultipathIO).State }
            catch { throw "MultipathIO could not be read: $_" }
            if ($feature -eq 'Enabled') { return 'MultipathIO is present (Enabled); nothing installed' }
            throw "MPIO is '$feature' on this node. This toolkit does not install Windows features. Azure Local 2604 and later enables it by default; the node must be deployed or repaired from the Azure Local OS image (or the deployment must be run) so MPIO is present."
        }
        'msdsm-hw' {
            if ([string](Get-P $a 'mpclaim' '')) { & mpclaim.exe -n -i -d ([string]$a.mpclaim) | Out-Null }
            else { New-MSDSMSupportedHW -VendorId ([string]$a.vendor) -ProductId ([string]$a.product) | Out-Null }
            $Az.reboot = $true
            return ('MSDSM hardware ' + $a.vendor + ' ' + $a.product + ' registered (restart so MPIO claims the LUNs)')
        }
        'msdsm-hw-remove' {
            # Learn step 2.2 (Everpure): the generic wildcard entry goes, so MSDSM claims only the array's devices.
            $have = @(Get-MSDSMSupportedHW -ErrorAction SilentlyContinue | Where-Object { ([string]$_.VendorId).Trim() -eq [string]$a.vendor -and ([string]$_.ProductId).Trim() -eq [string]$a.product })
            if ($have.Count -gt 0) { Remove-MSDSMSupportedHW -VendorId ([string]$a.vendor) -ProductId ([string]$a.product) | Out-Null }
            $Az.reboot = $true
            return ('MSDSM generic entry ' + $a.vendor + ' ' + $a.product + ' removed (restart so MPIO applies it)')
        }
        'mpio-claim-restart' {
            # The vendor ID is registered, the MPIO settings are in place, and the paths are still separate disks: only a restart makes MPIO claim them.
            $Az.reboot = $true
            return 'restart so MPIO claims the LUN paths'
        }
        'mpio-claim' {
            # Proven on the lab: MSDSM already lists PURE FlashArray, and the paths still stayed separate disks. MPIO claims only what is in its own list; mpclaim -n -i -d puts it there
            # (-n: no restart now, the run restarts the node). The device is the vendor padded to 8 characters and the product padded to 16.
            $device = ('{0,-8}{1,-16}' -f ([string]$a.vendor), ([string]$a.product))
            $out = & mpclaim.exe -n -i -d $device 2>&1
            $listed = $false
            $mk = Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\MPDEV' -ErrorAction SilentlyContinue
            if ($mk -and $mk.PSObject.Properties['MPIOSupportedDeviceList']) { $listed = (@($mk.MPIOSupportedDeviceList | Where-Object { ([string]$_).TrimEnd() -eq $device.TrimEnd() }).Count -gt 0) }
            if (-not $listed) { throw ('mpclaim did not add ' + $device.TrimEnd() + ' to MPIOSupportedDeviceList: ' + ($out -join ' ')) }
            $Az.reboot = $true
            return ('MPIO claims ' + $device.TrimEnd() + ' (mpclaim -n -i -d; restart so the paths are claimed)')
        }
        'msdsm-lb' {
            Set-MSDSMGlobalDefaultLoadBalancePolicy -Policy ([string]$a.policy)
            return ('load balance policy ' + $a.policy)
        }
        'mpio-setting' {
            $map = @{ RetryCount = 'NewRetryCount'; RetryInterval = 'NewRetryInterval'; PathVerificationState = 'NewPathVerificationState'; PathVerificationPeriod = 'NewPathVerificationPeriod'
                PDORemovePeriod = 'NewPDORemovePeriod'; DiskTimeout = 'NewDiskTimeout'; PathRecoveryInterval = 'NewPathRecoveryInterval'; CustomPathRecovery = 'CustomPathRecovery' }
            $args2 = @{}
            foreach ($prop in $a.settings.PSObject.Properties) { if ($map.ContainsKey($prop.Name)) { $args2[$map[$prop.Name]] = $prop.Value } }
            Set-MPIOSetting @args2
            return ('MPIO settings ' + (($args2.Keys | Sort-Object | ForEach-Object { $_ + '=' + $args2[$_] }) -join ', '))
        }
        'iscsi-service' {
            # Fixed by Microsoft (Learn: Connect an external storage array to Azure Local, step 1.2): the iSCSI Initiator service is set to Automatic and started.
            Set-Service -Name MSiSCSI -StartupType Automatic
            Start-Service -Name MSiSCSI
            return 'MSiSCSI automatic and running'
        }
        'iscsi-claim' {
            # Fixed by Microsoft (Learn: Connect an external storage array to Azure Local, step 2.5): MSDSM claims iSCSI disks automatically (restart if LUNs are already visible).
            Enable-MSDSMAutomaticClaim -BusType iSCSI
            # Learn step 2.5: LUNs that are already visible are claimed only after a restart.
            if ([bool](Get-P $a 'restart' $false)) { $Az.reboot = $true; return 'MSDSM claims iSCSI disks automatically (restart so the visible LUNs are claimed)' }
            return 'MSDSM claims iSCSI disks automatically'
        }
        'iscsi-nic' {
            # Learn step 3.2: a static address on the iSCSI port, DHCP off, no default gateway. Other addresses of the port go (a link-local one stays).
            $nic = Get-NicByMac ([string]$a.mac)
            if (-not $nic) { throw ('AdapterMissing: no port with MAC ' + $a.mac) }
            if ([string]$nic.Status -eq 'Disabled') { Enable-NetAdapter -Name $nic.Name -Confirm:$false }
            Set-NetIPInterface -InterfaceIndex $nic.ifIndex -AddressFamily IPv4 -Dhcp Disabled
            Get-NetRoute -InterfaceIndex $nic.ifIndex -AddressFamily IPv4 -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue | Remove-NetRoute -Confirm:$false -ErrorAction SilentlyContinue
            $have = Get-NetIPAddress -InterfaceIndex $nic.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object { $_.IPAddress -eq [string]$a.ip -and $_.PrefixLength -eq [int]$a.prefix -and $_.PrefixOrigin -eq 'Manual' }
            if (-not $have) {
                Get-NetIPAddress -InterfaceIndex $nic.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object { $_.IPAddress -notlike '169.254.*' } | Remove-NetIPAddress -Confirm:$false -ErrorAction SilentlyContinue
                New-NetIPAddress -InterfaceIndex $nic.ifIndex -IPAddress ([string]$a.ip) -PrefixLength ([int]$a.prefix) | Out-Null
            }
            return ($nic.Name + ': static ' + $a.ip + '/' + $a.prefix + ', no gateway')
        }
        'iscsi-mtu' {
            # Learn step 3.3: the JumboPacket of the iSCSI port (the same frame size on the whole path).
            $nic = Get-NicByMac ([string]$a.mac)
            if (-not $nic) { throw ('AdapterMissing: no port with MAC ' + $a.mac) }
            Set-NetAdapterAdvancedProperty -Name $nic.Name -RegistryKeyword '*JumboPacket' -RegistryValue ([int]$a.mtu)
            return ($nic.Name + ': JumboPacket ' + $a.mtu)
        }
        'iscsi-vlan' {
            # Learn step 3.3: the VLAN of the iSCSI port, only when the file names one (0 is untagged).
            $nic = Get-NicByMac ([string]$a.mac)
            if (-not $nic) { throw ('AdapterMissing: no port with MAC ' + $a.mac) }
            Set-NetAdapterAdvancedProperty -Name $nic.Name -RegistryKeyword 'VlanID' -RegistryValue ([int]$a.vlan)
            return ($nic.Name + ': VLAN ' + $a.vlan)
        }
        'iscsi-route' {
            # Learn step 3.4: a persistent /32 route to the target portal on this iSCSI port.
            $nic = Get-NicByMac ([string]$a.mac)
            if (-not $nic) { throw ('AdapterMissing: no port with MAC ' + $a.mac) }
            $prefix = ([string]$a.portal) + '/32'
            $have = Get-NetRoute -InterfaceIndex $nic.ifIndex -AddressFamily IPv4 -DestinationPrefix $prefix -PolicyStore PersistentStore -ErrorAction SilentlyContinue | Where-Object { [string]$_.NextHop -eq [string]$a.nexthop }
            if ($have) { return ($nic.Name + ': route ' + $prefix + ' already there') }
            New-NetRoute -DestinationPrefix $prefix -InterfaceIndex $nic.ifIndex -NextHop ([string]$a.nexthop) -PolicyStore PersistentStore | Out-Null
            return ($nic.Name + ': route ' + $prefix + ' via ' + $a.nexthop)
        }
        'iscsi-qos' {
            # Learn step 3.5 (optional): the three QoS policies, exactly as Learn lists them. A policy that is there is left alone.
            $name = [string]$a.policy
            if (Get-NetQosPolicy -Name $name -ErrorAction SilentlyContinue) { return ('QoS policy ' + $name + ' already there') }
            switch ($name) {
                'iSCSI' { New-NetQosPolicy -Name $name -IPDstPortStart 3260 -IPDstPortEnd 3260 -IPProtocol TCP -PriorityValue8021Action ([int]$a.priority) | Out-Null }
                'CSV-LiveMigration' { New-NetQosPolicy -Name $name -Cluster -PriorityValue8021Action ([int]$a.priority) | Out-Null }
                'ClusterHeartbeat' { New-NetQosPolicy -Name $name -IPProtocol UDP -IPDstPortStart 3343 -IPDstPortEnd 3343 -PriorityValue8021Action ([int]$a.priority) | Out-Null }
                default { throw ('Unknown QoS policy ' + $name) }
            }
            return ('QoS policy ' + $name + ' priority ' + $a.priority)
        }
        'iscsi-portal' {
            # Learn step 5: discover the target portal from this initiator address.
            $args3 = @{ TargetPortalAddress = [string]$a.portal; InitiatorPortalAddress = [string]$a.initiator }
            if ([int](Get-P $a 'port' 3260) -ne 3260) { $args3['TargetPortalPortNumber'] = [int]$a.port }
            New-IscsiTargetPortal @args3 | Out-Null
            return ('iSCSI target portal ' + $a.portal + ' via ' + $a.initiator)
        }
        'iscsi-session' {
            # Learn step 5: connect with persistence and multipath. The session is made only when it is not there.
            $exists = $false
            foreach ($sess in @(Get-IscsiSession -ErrorAction SilentlyContinue)) {
                $conn = $sess | Get-IscsiConnection -ErrorAction SilentlyContinue | Select-Object -First 1
                if ($conn -and [string]$sess.TargetNodeAddress -eq [string]$a.iqn -and [string]$conn.TargetAddress -eq [string]$a.portal -and [string]$conn.InitiatorAddress -eq [string]$a.initiator) { $exists = $true }
            }
            if ($exists) { return ('iSCSI session ' + $a.iqn + ' via ' + $a.initiator + ' already connected') }
            # Fixed by Microsoft (Learn: Connect an external storage array to Azure Local, step 5): connect to each target "with persistence and multipath enabled".
            $args4 = @{ NodeAddress = [string]$a.iqn; TargetPortalAddress = [string]$a.portal; InitiatorPortalAddress = [string]$a.initiator; IsPersistent = $true; IsMultipathEnabled = $true }
            if ([int](Get-P $a 'port' 3260) -ne 3260) { $args4['TargetPortalPortNumber'] = [int]$a.port }
            Connect-IscsiTarget @args4 | Out-Null
            return ('iSCSI session ' + $a.iqn + ' ' + $a.portal + ' via ' + $a.initiator + ' connected (persistent, multipath)')
        }
        'storage-clear' {
            # Touches only the disks the action names (the serials the operator approved), and of those never a SAN LUN, USB or virtual media, a boot or a system
            # disk. A node that belongs to a cluster is refused unless the action carries the one-shot confirmation of this run.
            $approved = @{}
            foreach ($s in @(Get-P $a 'serials' @())) { if (([string]$s).Trim()) { $approved[([string]$s).Trim()] = $true } }
            if ($approved.Count -eq 0) { throw 'storage-clear refused: the action names no approved disk serial, so no disk is wiped.' }
            $why = @(Get-DeployedClusterEvidence)
            if ($why.Count -gt 0 -and -not [bool](Get-P $a 'confirmDeployedCluster' $false)) {
                throw ('storage-clear refused: this node belongs to a deployed cluster (' + ($why -join '; ') + '). Nothing was wiped. To wipe it anyway, run with -ConfirmWipeDeployedCluster (a one-shot flag of this run, never read from a file).')
            }
            Update-StorageProviderCache -ErrorAction SilentlyContinue
            $bootKeys = @{}
            foreach ($d in @(Get-Disk -ErrorAction SilentlyContinue)) { if ($d.IsBoot -or $d.IsSystem) { $bootKeys[(Get-StorageDiskKey $d)] = $true } }
            $mayTouch = { param($disk) $k = Get-StorageDiskKey $disk; return ($k -and $approved.ContainsKey($k) -and -not $bootKeys.ContainsKey($k) -and ($skipBus -notcontains [string]$disk.BusType)) }
            $leftPools = @()
            foreach ($pool in @(Get-StoragePool -ErrorAction SilentlyContinue | Where-Object { -not $_.IsPrimordial })) {
                $members = @(Get-PhysicalDisk -StoragePool $pool -ErrorAction SilentlyContinue)
                $outside = @($members | Where-Object { -not (& $mayTouch $_) })
                if ($members.Count -eq 0 -or $outside.Count -gt 0) { $leftPools += [string]$pool.FriendlyName; continue }
                $pool | Set-StoragePool -IsReadOnly $false -ErrorAction SilentlyContinue
                Get-VirtualDisk -StoragePool $pool -ErrorAction SilentlyContinue | Remove-VirtualDisk -Confirm:$false
                $pool | Remove-StoragePool -Confirm:$false
            }
            foreach ($pd in @(Get-PhysicalDisk -ErrorAction SilentlyContinue)) {
                if (& $mayTouch $pd) { $pd | Reset-PhysicalDisk -ErrorAction SilentlyContinue }
            }
            $cleared = @()
            foreach ($d in @(Get-Disk -ErrorAction SilentlyContinue)) {
                if ($d.IsBoot -or $d.IsSystem) { continue }
                if (-not (& $mayTouch $d)) { continue }
                if ($d.IsOffline) { Set-Disk -Number $d.Number -IsOffline $false -ErrorAction SilentlyContinue }
                if ($d.IsReadOnly) { Set-Disk -Number $d.Number -IsReadOnly $false -ErrorAction SilentlyContinue }
                if ([string]$d.PartitionStyle -ne 'RAW') { Clear-Disk -Number $d.Number -RemoveData -RemoveOEM -Confirm:$false; $cleared += $d.Number }
            }
            return ('storage cleared; disks reset: ' + ($cleared -join ',') + $(if ($leftPools.Count) { '; pool(s) left alone because they hold a disk that was not approved: ' + ($leftPools -join ', ') } else { '' }))
        }
        default { throw ('Unknown action ' + [string](Get-P $a 'kind' '')) }
    }
}

foreach ($a in @(Get-P $P 'actions' @())) {
    $id = [string](Get-P $a 'id' '')
    try { Add-Result $id 'changed' (Invoke-Action $a) }
    catch { Add-Result $id 'failed' $_.Exception.Message }
}

$answer = [pscustomobject]@{ v = 1; host = $env:COMPUTERNAME; finished = (Get-Date).ToUniversalTime().ToString('o'); reboot = $Az.reboot; restartRequired = [bool]$Az.restartRequired; results = @($results) }
New-Item -ItemType Directory -Force -Path $stateDir | Out-Null
ConvertTo-Json -InputObject $answer -Depth 6 -Compress | Set-Content -LiteralPath (Join-Path $stateDir 'last-apply.json') -Encoding UTF8
Write-Result $answer
'@

$script:CollectBody = @'
$file = Join-Path $stateDir 'last-apply.json'
if (-not (Test-Path -LiteralPath $file)) { Write-Result ([pscustomobject]@{ v = 1; host = $env:COMPUTERNAME; none = $true }); return }
Write-Result (Get-Content -LiteralPath $file -Raw | ConvertFrom-Json)
'@

$script:RestartBody = @'
& shutdown.exe /r /t 20 /d p:2:4 /c 'Azure Local OS configuration: restart to finish the changes'
Write-Result ([pscustomobject]@{ v = 1; host = $env:COMPUTERNAME; restartScheduled = $true })
'@

# Used by the OS configuration run on a machine installed from an ISO: what OS is this, before anything else touches it.
$script:PreflightBody = @'
$os = Get-CimInstance Win32_OperatingSystem
$cs = Get-CimInstance Win32_ComputerSystem
$ubr = ''
try { $ubr = [string](Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion').UBR } catch { $ubr = '' }
$agent = Test-Path -LiteralPath 'C:\Program Files\AzureConnectedMachineAgent\azcmagent.exe'
$hasArcInit = [bool](Get-Command Invoke-AzStackHciArcInitialization -ErrorAction SilentlyContinue)
Write-Result ([pscustomobject]@{ v = 1; host = $env:COMPUTERNAME; caption = [string]$os.Caption; build = [int]$os.BuildNumber; ubr = $ubr; productType = [int]$os.ProductType; sku = [int]$os.OperatingSystemSKU; domainJoined = [bool]$cs.PartOfDomain; arcAgent = $agent; arcInit = $hasArcInit })
'@

# Used by the address resolution after the first authenticated connection: who answers on this address. The computer name and every adapter MAC, read only.
$script:IdentityBody = @'
$macs = @()
try { $macs = @(Get-NetAdapter -IncludeHidden -ErrorAction Stop | ForEach-Object { [string]$_.MacAddress }) } catch { $macs = @() }
if (-not $macs) { try { $macs = @(Get-CimInstance Win32_NetworkAdapter -ErrorAction Stop | ForEach-Object { [string]$_.MACAddress }) } catch { $macs = @() } }
$macs = @($macs | Where-Object { $_ } | Sort-Object -Unique)
Write-Result ([pscustomobject]@{ v = 1; host = $env:COMPUTERNAME; macs = $macs })
'@

# Azure Arc registration of a machine installed from an ISO, with the ARM token the caller got from its own Azure sign-in (a Secret).
$script:ArcRegistrationBody = @'
$cmd = Get-Command Invoke-AzStackHciArcInitialization -ErrorAction SilentlyContinue
if (-not $cmd) { throw 'Invoke-AzStackHciArcInitialization is not on this machine. Install the Azure Stack HCI OS (23H2 or later) image from Azure; it ships the Arc initialization module.' }
$token = [string](Get-P $S 'armToken' '')
if (-not $token) { throw 'No ARM access token was passed.' }
$arguments = @{
    SubscriptionID = [string](Get-P $P 'subscriptionId' '')
    ResourceGroup  = [string](Get-P $P 'resourceGroup' '')
    TenantID       = [string](Get-P $P 'tenantId' '')
    Region         = [string](Get-P $P 'region' '')
    Cloud          = [string](Get-P $P 'cloud' 'AzureCloud')
    ArmAccessToken = $token
    AccountID      = [string](Get-P $P 'accountId' '')
}
$gateway = [string](Get-P $P 'arcGatewayId' '')
if ($gateway) { $arguments['ArcGatewayID'] = $gateway }
# The proxy server and its bypass list (Learn: Register Azure Local with Azure Arc, with a proxy or on the private path), and the solution version
# (without it the cmdlet asks which one to use). Each is passed only when the file gives it.
$proxy = [string](Get-P $P 'proxy' '')
if ($proxy) {
    $arguments['Proxy'] = $proxy
    $bypass = [string](Get-P $P 'proxyBypass' '')
    if ($bypass) { $arguments['ProxyBypass'] = $bypass }
}
$solutionVersion = [string](Get-P $P 'targetSolutionVersion' '')
if ($solutionVersion) { $arguments['TargetSolutionVersion'] = $solutionVersion }
$null = Invoke-AzStackHciArcInitialization @arguments
Write-Result ([pscustomobject]@{ v = 1; host = $env:COMPUTERNAME; registered = $true })
'@

function Get-AzlNodePayload {
    <#
    .SYNOPSIS
        The text of a node script: Read (changes nothing), Apply, Collect (the last Apply's result) or Restart; Preflight and ArcRegistration for the ISO path; Identity (computer name and adapter MACs, read only) for the address resolution; DomainJoinProbe, DomainJoinApply, DomainJoinRestart and DomainJoinResume for the DomainJoin step.
    .EXAMPLE
        Get-AzlNodePayload -Name Read
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][ValidateSet('Read', 'Apply', 'Collect', 'Restart', 'Preflight', 'Identity', 'ArcRegistration', 'DomainJoinProbe', 'DomainJoinApply', 'DomainJoinOuCheck', 'DomainJoinRestart', 'DomainJoinResume')][string]$Name)
    $body = switch ($Name) {
        'Read' { $script:ReadBody.Replace('#AZL-HOOK:DomainJoinRead', (Get-AzlDomainJoinReadSection)).Replace('#AZL-HOOK:StorageHelper', $script:StorageHelper) } # DOMAINJOIN HOOK
        'Apply' { $script:ApplyBody.Replace('#AZL-HOOK:StorageHelper', $script:StorageHelper) }
        'Collect' { $script:CollectBody }
        'Restart' { $script:RestartBody }
        'Preflight' { $script:PreflightBody }
        'Identity' { $script:IdentityBody }
        'ArcRegistration' { $script:ArcRegistrationBody }
        'DomainJoinProbe' { Get-AzlDomainJoinPayloadBody -Name Probe } # DOMAINJOIN HOOK: the four DomainJoin scripts
        'DomainJoinApply' { Get-AzlDomainJoinPayloadBody -Name Apply }
        'DomainJoinOuCheck' { Get-AzlDomainJoinPayloadBody -Name OuCheck }
        'DomainJoinRestart' { Get-AzlDomainJoinPayloadBody -Name Restart }
        'DomainJoinResume' { Get-AzlDomainJoinPayloadBody -Name Resume }
    }
    return (Set-AzlNodePayloadConstant -Text ($script:Prologue + [Environment]::NewLine + $body))
}

function Set-AzlNodePayloadConstant {
    # Puts the module's folders into the node script text in place of the #AZL-CONST: tokens (the node scripts are plain strings, so one definition serves them all).
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Changes text in memory only.')]
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Text)
    return $Text.Replace('#AZL-CONST:StateDirectory', $script:NodeStateDirectory).Replace('#AZL-CONST:SbeDirectory', $script:NodeSbeDirectory)
}

function Get-AzlNodeStateDirectory {
    <#
    .SYNOPSIS
        The default folder on a node where OS configuration keeps its state (a payload can be given another with its parameter stateDir).
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    return $script:NodeStateDirectory
}

function Get-AzlNodeSbeDirectory {
    <#
    .SYNOPSIS
        The folder on a node that holds the OEM's SBE package. Fixed by Microsoft: C:\SBE.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    return $script:NodeSbeDirectory
}

function Get-AzlNodePrologue {
    <#
    .SYNOPSIS
        The shared start of every node script: parameter decoding, Get-P, Write-Result, the state directory.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()
    return (Set-AzlNodePayloadConstant -Text $script:Prologue)
}

Export-ModuleMember -Function Get-AzlNodePayload, Get-AzlNodePrologue, Get-AzlNodeStateDirectory, Get-AzlNodeSbeDirectory
