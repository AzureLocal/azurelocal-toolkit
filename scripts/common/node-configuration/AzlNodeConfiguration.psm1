#Requires -Version 7.0
<#
.SYNOPSIS
    Idempotent OS configuration of Azure Local nodes from infrastructure.yml (schema 5): read each node's state, change only
    what differs, report what it would change (plan) or what it did (-Execute).

.DESCRIPTION
    Get-AzlSbeBundle        The OEM's SBE package from hardware.sbe.bundle_path: the three files, the SHA-256 checked against
                            the OEM's manifest, and the SBE values the ARM deployment takes.
    Get-AzlNodeSpec         What one node should look like, from infrastructure.yml and the ZTP handoff.
    Get-AzlSbeDeliveryRoute winrm_copy or node_pull when the value says so, else '' (no SBE side-loading). Resolve-AzlSbeDeliveryRoute adds the default.
    Compare-AzlNodeState    The spec against a node's state (what the Read script returned): one item per thing, each Ok,
                            Change, Blocked, Info or Skipped. Pure; no node is touched.
    Invoke-AzlNodeConfiguration  The loop: read, compare, and with -Execute apply, restart if needed, read again.
    Format-AzlPlan          A plan as a table.

    Nothing runs on a node that the comparison didn't ask for: a node that matches its spec gets one Read and no Apply.
    Ports are found by MAC, never by name (the installed OS names them as it likes, for example Port0 to Port6; the file spells them its own way).
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$here = $PSScriptRoot
Import-Module (Join-Path (Join-Path $here '..') (Join-Path 'infrastructure' 'AzlInfrastructure.psm1'))
Import-Module (Join-Path (Join-Path $here '..') (Join-Path 'azure-local' 'AzlAzure.psm1'))
Import-Module (Join-Path $here 'AzlNodePayload.psm1')
Import-Module (Join-Path $here 'AzlNodeTransport.psm1')
Import-Module (Join-Path $here 'AzlGuardedChange.psm1')
Import-Module (Join-Path $here 'AzlDomainJoin.psm1') # DOMAINJOIN HOOK
# HOOK remoting-profiles: the RemoteManagement step is driven by the effective remote management profile (scripts/common/remoting).
Import-Module (Join-Path (Join-Path $here '..') (Join-Path 'remoting' 'AzlRemoteManagement.psm1'))

$script:ConfigRoot = [IO.Path]::GetFullPath([IO.Path]::Combine($here, '..', '..', '..', 'config'))
# The order the steps run in. Sbe is last on purpose: delivering a 900 MB package is the step most likely to fail (it needs a
# route to the node that the other steps do not), and it must not stop the others. Drivers install from the package, so they
# run in the pass after it has landed (or at once when the node already holds it). DomainJoin follows Network, Dns, Time, Hostname and
# UnusedAdapters and comes before LocalAdmin (design 4.10): the join needs the controllers reachable by name and the final computer name.
# NicNames (opt-in: it renames only the adapters whose port has os_name_override) comes after Drivers, which can re-create an adapter, and before Network.
$script:AllSteps = @('RemoteManagement', 'Drivers', 'NicNames', 'Network', 'Dns', 'Time', 'Hostname', 'UnusedAdapters', 'DomainJoin', 'LocalAdmin', 'Mpio', 'SanVerify', 'ClearStorage', 'Sbe')

function ConvertTo-MacKey([AllowNull()][object]$Mac) {
    if ($null -eq $Mac) { return '' }
    return (([string]$Mac) -replace '[-:\.\s]', '').ToLowerInvariant()
}

function Test-AzlVirtualNic {
    # True for a device that is not a physical network port: virtual, USB, Remote NDIS (the BMC's USB NIC), Wi-Fi, Bluetooth, teaming. The node says whether it has a hardware
    # interface; the description is the second witness. No vendor or brand is named here.
    param([Parameter(Mandatory)][object]$Nic)
    $hw = Get-AzlProp $Nic 'hwif' $true
    if ($hw -is [bool] -and -not $hw) { return $true }
    return ([string](Get-AzlProp $Nic 'desc' '') -match '(?i)remote ndis|rndis|\busb\b|virtual|vethernet|multiplexor|wi-?fi|bluetooth')
}

function ConvertTo-WwpnKey([AllowNull()][object]$Wwpn) {
    if ($null -eq $Wwpn) { return '' }
    return (([string]$Wwpn) -replace '[-:\s]', '').ToLowerInvariant()
}

function ConvertTo-List([AllowNull()][object]$Value) {
    if ($null -eq $Value) { return @() }
    if ($Value -is [System.Collections.IEnumerable] -and $Value -isnot [string] -and $Value -isnot [System.Collections.IDictionary]) { return @($Value) }
    return @($Value)
}

# ---------------------------------------------------------------------------------------------------------------------
# The OEM's SBE package
# ---------------------------------------------------------------------------------------------------------------------

function Get-AzlOemConfig {
    <#
    .SYNOPSIS
        config/oem/<vendor>.json: the discovery manifest URL and the folders inside the SBE zip that hold network drivers.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyString()][string]$Vendor, [string]$ConfigRoot = $script:ConfigRoot)
    # No vendor is assumed: hardware.vendor is a required key of the file, and it names the file in config/oem.
    if ([string]::IsNullOrWhiteSpace($Vendor)) { throw 'hardware.vendor is empty. It names the OEM definition (config/oem/<vendor>.json); set it in the infrastructure file.' }
    $path = Join-Path (Join-Path $ConfigRoot 'oem') "$($Vendor.Trim().ToLowerInvariant()).json"
    if (-not (Test-Path -LiteralPath $path)) {
        $known = @(Get-ChildItem -LiteralPath (Join-Path $ConfigRoot 'oem') -Filter '*.json' -ErrorAction SilentlyContinue | ForEach-Object BaseName)
        throw "No OEM definition $path. Known: $($known -join ', '). Copy config/oem/dell.json to add one."
    }
    Get-Content -LiteralPath $path -Raw | ConvertFrom-Json -Depth 10
}

function Read-AzlSbeManifestText {
    # Pure: the ApplicableUpdate of an SBE discovery manifest (XML text) whose UpdateName is $Name.
    param([Parameter(Mandatory)][string]$Text, [Parameter(Mandatory)][string]$Name)
    $settings = [System.Xml.XmlReaderSettings]::new()
    $settings.DtdProcessing = [System.Xml.DtdProcessing]::Prohibit
    $settings.XmlResolver = $null
    $xml = [xml]::new()
    $reader = [System.Xml.XmlReader]::Create([System.IO.StringReader]::new($Text), $settings)
    try { $xml.Load($reader) } finally { $reader.Dispose() }
    $root = $xml.SelectSingleNode('/SBEUpdatesManifest')
    if (-not $root) { throw 'Not an SBE discovery manifest (no SBEUpdatesManifest root).' }
    $created = $root.SelectSingleNode('ManifestInfo')?.Attributes['CreationDate']?.Value
    foreach ($node in $root.SelectNodes('ApplicableUpdate')) {
        $updateName = $node.SelectSingleNode('UpdateInfo/UpdateName')?.InnerText
        if ($updateName -ne $Name) { continue }
        return [pscustomobject]@{
            Version      = $node.Attributes['Version']?.Value
            Family       = $node.Attributes['Family']?.Value
            Publisher    = $node.SelectSingleNode('UpdateInfo/Publisher')?.InnerText
            PackageHash  = ([string]$node.SelectSingleNode('UpdateInfo/PackageHash')?.InnerText).Trim().ToUpperInvariant()
            CreationDate = $created
        }
    }
    return $null
}

function Get-AzlSbeBundle {
    <#
    .SYNOPSIS
        Finds the OEM's SBE files in a folder, checks the package against the OEM's published SHA-256, and returns what the
        node and the ARM deployment need.
    .DESCRIPTION
        The folder holds one SBE_*.zip, its <name>.xml and SBE_Discovery_*.xml, as downloaded. The expected hash comes from
        the OEM's discovery manifest when -ManifestUrl is given and reachable, else from the SBE_Discovery_*.xml in the
        folder. A mismatch throws. Nothing is written.
    .OUTPUTS
        Name, ZipName, Files (Name, Path, Size, Sha256), HashSource, Deployment (sbeVersion, sbeFamily, sbePublisher,
        sbeManifestSource, sbeManifestCreationDate).
    .EXAMPLE
        Get-AzlSbeBundle -Path 'D:\sbe\dell' -ManifestUrl 'https://aka.ms/AzureStackSBEUpdate/DellEMC'
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Path, [string]$ManifestUrl, [switch]$OfflineManifest, [string]$PackageName)
    if (-not (Test-Path -LiteralPath $Path -PathType Container)) { throw "SBE folder $Path doesn't exist (hardware.sbe.source_path or bundle_path)." }
    # A share can hold more than one package: -PackageName (SBE_<Vendor>_<Family>_<Version>) says which one the node gets.
    $zips = @(Get-ChildItem -LiteralPath $Path -File -Filter $(if ($PackageName) { "$PackageName.zip" } else { 'SBE_*.zip' }))
    if ($zips.Count -ne 1) { throw "Expected one SBE_*.zip in $Path, found $($zips.Count)." }
    $zip = $zips[0]
    $name = [IO.Path]::GetFileNameWithoutExtension($zip.Name)
    $xml = @(Get-ChildItem -LiteralPath $Path -File -Filter "$name.xml")
    $discovery = @(Get-ChildItem -LiteralPath $Path -File -Filter 'SBE_Discovery_*.xml')
    if (-not $xml -or -not $discovery) { throw "$Path needs $($zip.Name), $name.xml and an SBE_Discovery_*.xml file." }

    $entry = $null
    $source = ''
    if ($ManifestUrl -and -not $OfflineManifest) {
        try { $entry = Read-AzlSbeManifestText -Text ((Invoke-WebRequest -Uri $ManifestUrl -TimeoutSec 60).Content) -Name $name; if ($entry) { $source = $ManifestUrl } }
        catch { Write-Warning "Couldn't read $ManifestUrl ($($_.Exception.Message)); using the package's own $($discovery[0].Name)." }
    }
    if (-not $entry) {
        $entry = Read-AzlSbeManifestText -Text (Get-Content -LiteralPath $discovery[0].FullName -Raw) -Name $name
        $source = $discovery[0].Name
    }
    if (-not $entry) { throw "$name isn't listed in $source." }
    $actual = (Get-FileHash -LiteralPath $zip.FullName -Algorithm SHA256).Hash
    if ($actual -ne $entry.PackageHash) { throw "$($zip.Name) has SHA-256 $actual; $source says $($entry.PackageHash)." }

    $files = foreach ($f in @($zip, $xml[0], $discovery[0])) {
        [pscustomobject]@{ Name = $f.Name; Path = $f.FullName; Size = [int64]$f.Length; Sha256 = $(if ($f.FullName -eq $zip.FullName) { $actual } else { (Get-FileHash -LiteralPath $f.FullName -Algorithm SHA256).Hash }) }
    }
    [pscustomobject]@{
        Name       = $name
        ZipName    = $zip.Name
        Source     = $Path
        Files      = @($files)
        HashSource = $source
        Deployment = [ordered]@{
            sbeVersion              = [string]$entry.Version
            sbeFamily               = [string]$entry.Family
            sbePublisher            = [string]$entry.Publisher
            sbeManifestSource       = $(if ($source -like 'http*') { $source } elseif ($ManifestUrl) { $ManifestUrl } else { '' })
            sbeManifestCreationDate = [string]$entry.CreationDate
        }
    }
}

function Get-AzlSbeDeliveryRoute {
    <#
    .SYNOPSIS
        The route a delivery VALUE names: winrm_copy or node_pull, else '' (no SBE side-loading). Pure. The default for an unset value is Resolve-AzlSbeDeliveryRoute.
    .DESCRIPTION
        Microsoft: perform the driver and firmware step only if the hardware partner provides an SBE.
        This function maps one value only: unset, empty, none, skip or any other value is not a route here. The default (winrm_copy when a
        package path is set) is applied by Resolve-AzlSbeDeliveryRoute, which callers use for the infrastructure file.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][object]$Value)
    $route = ([string]$Value).Trim().ToLowerInvariant()
    if ($route -in 'winrm_copy', 'node_pull') { return $route }
    return ''
}

function Resolve-AzlSbeDeliveryRoute {
    <#
    .SYNOPSIS
        The route the OS configuration uses to put the SBE on the nodes: the value of hardware.sbe.delivery, else winrm_copy when an SBE package is configured. Pure.
    .DESCRIPTION
        The SBE side-load is the default whenever a package is configured (owner decision 2026-12-12, L-378, L-382). The Sbe step checks each node first
        and copies the package only when it is missing. Both routes stay available and are chosen by the variable hardware.sbe.delivery:
          winrm_copy  the toolkit copies the files over WinRM (the default).
          node_pull   each node downloads the files from hardware.sbe.node_pull_url.
          skip / none switch the side-load off; any other non-empty value is not a route and also means no delivery.
        Without a value, winrm_copy applies only when hardware.sbe has a package source (source_path or bundle_path) and hardware.sbe.requirement
        is not not_applicable; with no package nothing is delivered, as before.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][object]$Infrastructure)
    $raw = ([string](Get-AzlProp $Infrastructure 'hardware.sbe.delivery' '')).Trim()
    if ($raw) { return (Get-AzlSbeDeliveryRoute -Value $raw) }
    $source = ([string](Get-AzlProp $Infrastructure 'hardware.sbe.source_path' '')).Trim()
    if (-not $source) { $source = ([string](Get-AzlProp $Infrastructure 'hardware.sbe.bundle_path' '')).Trim() }
    $requirement = ([string](Get-AzlProp $Infrastructure 'hardware.sbe.requirement' '')).Trim().ToLowerInvariant()
    if ($source -and $requirement -ne 'not_applicable') { return 'winrm_copy' }
    return ''
}

function Get-AzlSbePullUrl {
    # Pure: the address a node pulls one SBE file from. Base is hardware.sbe.node_pull_url: an https:// (or http://) folder
    # address, or a UNC folder (\\server\share\sbe).
    param([Parameter(Mandatory)][string]$Base, [Parameter(Mandatory)][string]$Name)
    if ($Base.StartsWith('\\')) { return ($Base.TrimEnd('\') + '\' + $Name) }
    return ($Base.TrimEnd('/') + '/' + [Uri]::EscapeDataString($Name))
}

function Get-AzlSanVendor {
    <#
    .SYNOPSIS
        The MSDSM hardware IDs, load balance policy and MPIO settings for a SAN array, from config/san/msdsm-vendors.json
        (Microsoft Learn: Connect an external storage array to Azure Local, step 2). $null for a vendor not in the table.
    #>
    [CmdletBinding()]
    param([string]$Vendor, [string]$Model, [string]$ConfigRoot = $script:ConfigRoot)
    $table = Get-Content -LiteralPath (Join-Path (Join-Path $ConfigRoot 'san') 'msdsm-vendors.json') -Raw | ConvertFrom-Json -Depth 10
    foreach ($v in $table.vendors) {
        if ($Vendor -notmatch "(?i)^($($v.match))") { continue }
        if ($v.model -and $Model -notmatch "(?i)($($v.model))") { continue }
        $removeGeneric = [bool]($v.PSObject.Properties['removeGenericEntry'] -and $v.removeGenericEntry)
        return [pscustomobject]@{ Hardware = @($v.hardware); MpioSettings = $v.mpioSettings; LoadBalancePolicy = [string]$table.loadBalancePolicy; RemoveGenericEntry = $removeGeneric }
    }
    return $null
}

function Get-AzlSanDuplicate {
    <#
    .SYNOPSIS
        The SAN LUNs the node sees more than once: Fibre Channel or iSCSI disks that share a UniqueId (or, for the disks left over, a SerialNumber). That is what an
        unclaimed multipath looks like: MPIO has not claimed the paths, so each path is its own offline disk (a Pure LUN with four FC paths is four disks), and
        Azure's Test-Cluster then fails with 'two disks that cannot be distinguished'. Pure; reads only the node's report (san.disks).
    .OUTPUTS
        One object per LUN seen more than once: Key (the id), KeyKind (UniqueId or SerialNumber), Serial, UniqueId, Bus, Numbers (the disk numbers), Count.
    #>
    [CmdletBinding()]
    param([AllowNull()][AllowEmptyCollection()][object[]]$Disk = @())
    $all = @($Disk | Where-Object { $_ })
    $out = [System.Collections.Generic.List[object]]::new()
    $taken = [System.Collections.Generic.HashSet[int]]::new()
    foreach ($kind in 'UniqueId', 'SerialNumber') {
        $name = if ($kind -eq 'UniqueId') { 'uid' } else { 'sn' }
        $pool = @($all | Where-Object { -not $taken.Contains([int](Get-AzlProp $_ 'n' -1)) -and ([string](Get-AzlProp $_ $name '')).Trim() })
        foreach ($g in @($pool | Group-Object -Property { ([string](Get-AzlProp $_ $name '')).Trim().ToLowerInvariant() } | Where-Object { $_.Count -gt 1 })) {
            foreach ($d in $g.Group) { [void]$taken.Add([int](Get-AzlProp $d 'n' -1)) }
            $first = $g.Group[0]
            $out.Add([pscustomobject]@{ Key = ([string](Get-AzlProp $first $name '')).Trim(); KeyKind = $kind; Serial = [string](Get-AzlProp $first 'sn' ''); UniqueId = [string](Get-AzlProp $first 'uid' ''); Bus = [string](Get-AzlProp $first 'bus' ''); Numbers = @($g.Group | ForEach-Object { Get-AzlProp $_ 'n' }); Count = $g.Count })
        }
    }
    return $out.ToArray()
}

function Test-AzlSanDeclared {
    <#
    .SYNOPSIS
        Whether the infrastructure file tells the solution there is a SAN: scenario.storage_architecture san or hybrid, or a storage.san block. storage.san.type says fibre_channel or iscsi.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][AllowNull()][object]$Infrastructure)
    $architecture = [string](Get-AzlProp $Infrastructure 'scenario.storage_architecture' 's2d')
    return [bool]($architecture -in 'san', 'hybrid' -or (Get-AzlProp $Infrastructure 'storage.san'))
}

function Format-AzlSanDuplicate {
    # The evidence for LUNs seen more than once, on one line: how many disks for how many LUNs, then each LUN with its id and the disk numbers (at most four LUNs).
    param([AllowNull()][AllowEmptyCollection()][object[]]$Duplicate = @(), [int]$DiskCount = 0)
    $dups = @($Duplicate | Where-Object { $_ })
    if (-not $dups.Count) { return '' }
    $parts = foreach ($d in ($dups | Select-Object -First 4)) { "$($d.KeyKind) $($d.Key) is $($d.Count) separate disks (#$(@($d.Numbers) -join ', #'), BusType $($d.Bus))" }
    $text = "$DiskCount FC/iSCSI disk(s) report only $(@($dups).Count) LUN(s) that repeat: $($parts -join '; ')"
    if ($dups.Count -gt 4) { $text += "; and $($dups.Count - 4) more LUN(s)" }
    return $text
}

# ---------------------------------------------------------------------------------------------------------------------
# The spec: what one node should be
# ---------------------------------------------------------------------------------------------------------------------

function Get-AzlNodeSpec {
    <#
    .SYNOPSIS
        What one node should look like, from infrastructure.yml (schema 5) and, when given, the ZTP handoff.
    .DESCRIPTION
        Ports come from nodes[].network_adapters (or the one management port made from nodes[].management). The management
        port is the one Get-AzlManagementAdapter names, and it is found on the node by its MAC.
        The handoff adds the Arc machine's resource ID, the installed build and managementAddressVerified.
    .PARAMETER SbeShare
        What the SBE source (hardware.sbe.source_path, else bundle_path) holds, read without hashing (Get-AzlSbeShareInfo), for the Sbe step to report when nothing is side-loaded:
        the package is available on the share but not delivered (the switch hardware.sbe.delivery is off). Optional; nothing is read from a node for it.
    .PARAMETER SbeBundle
        The result of Get-AzlSbeBundle. Without it, or when the resolved hardware.sbe.delivery route is empty (skip, none, or no package path),
        the spec carries no SBE and the SBE and driver steps are reported as not configured.
    .EXAMPLE
        Get-AzlNodeSpec -Infrastructure $infra -Node $infra.nodes[0] -Handoff (Read-AzlHandoff ./ztp-handoff.json)
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Infrastructure,
        [Parameter(Mandatory)][System.Collections.IDictionary]$Node,
        [object]$Handoff,
        [object]$SbeBundle,
        [object]$SbeShare,
        [string]$ConfigRoot = $script:ConfigRoot,
        # HOOK remoting-profiles: the effective profile (Resolve-AzlRemotingProfile). Without it the RemoteManagement step is the plain one.
        [object]$RemotingProfile,
        [string]$CurrentAddress = ''
    )
    $name = [string]$Node['name']
    $arcName = Get-AzlArcMachineName -Node $Node
    $handoffNode = Get-AzlHandoffNode -Handoff $Handoff -Name $name -ArcMachineName $arcName
    $mgmt = Get-AzlManagementAdapter -Infrastructure $Infrastructure -Node $Node
    if (-not $mgmt) { throw "Node $name has no single management port (role management with an address). Check nodes[].network_adapters." }
    if (-not $mgmt.MacAddress) { throw "Node $name's management port has no mac_address. Ports are found by MAC, so it is required." }
    $modeLabel = (Get-AzlManagementMode -Infrastructure $Infrastructure -Node $Node).Label

    # D62: which file ports carry storage traffic (an intent of networking.intents with traffic storage names them, or the port's roles say storage), and which also
    # carry management traffic. A storage-only port must have no VLAN ID on the NIC before the deployment (Network ATC applies the storage VLANs; Azure Validate
    # StorageAdapterReadiness fails otherwise). A port that also carries management keeps its VLAN: Learn says every management adapter has the same management VLAN.
    $storageIntentPorts = @{}; $managementIntentPorts = @{}
    foreach ($intent in @(ConvertTo-List (Get-AzlProp $Infrastructure 'networking.intents'))) {
        $traffic = @(ConvertTo-List (Get-AzlProp $intent 'traffic') | ForEach-Object { ([string]$_).ToLowerInvariant() })
        foreach ($adapterName in @(ConvertTo-List (Get-AzlProp $intent 'adapters') | ForEach-Object { ([string]$_).ToLowerInvariant() })) {
            if ('storage' -in $traffic) { $storageIntentPorts[$adapterName] = $true }
            if ('management' -in $traffic) { $managementIntentPorts[$adapterName] = $true }
        }
    }
    $ports = foreach ($p in @(Get-AzlNodeNetworkAdapter -Infrastructure $Infrastructure -Node $Node)) {
        $roles = @(ConvertTo-List $p['roles'] | ForEach-Object { [string]$_ })
        $isMgmt = (ConvertTo-MacKey $p['mac_address']) -eq (ConvertTo-MacKey $mgmt.MacAddress)
        $portKey = ([string]$p['name']).ToLowerInvariant()
        $carriesManagement = $isMgmt -or $managementIntentPorts.ContainsKey($portKey) -or ($roles -contains 'management')
        [pscustomobject]@{
            Name         = [string]$p['name']
            Mac          = ConvertTo-MacKey $p['mac_address']
            Roles        = $roles
            IpAssignment = [string]$p['ip_assignment']
            IpAddress    = $(if ($p.Contains('ip_address')) { [string]$p['ip_address'] } else { $null })
            PrefixLength = $(if ($p.Contains('prefix_length')) { [int]$p['prefix_length'] } elseif ($isMgmt) { $mgmt.PrefixLength } else { $null })
            Gateway      = $(if ($isMgmt) { $mgmt.Gateway } else { $null })
            VlanId       = $(if ($p.Contains('vlan_id') -and $null -ne $p['vlan_id'] -and "$($p['vlan_id'])" -ne '') { [int]$p['vlan_id'] } else { $null })
            VlanMode     = $(if ($p.Contains('vlan_mode')) { [string]$p['vlan_mode'] } else { '' })
            IsManagement = $isMgmt
            # D62: a storage port that carries no management traffic; the OS configuration clears a VLAN ID left on it before the deployment.
            StorageOnly  = ((-not $carriesManagement) -and ($storageIntentPorts.ContainsKey($portKey) -or ($roles -contains 'storage')))
            # Opt-in rename (NicNames): the name the user wants the OS adapter to have. Empty means the adapter keeps whatever name the OS gave it.
            OsNameOverride = $(if ($p.Contains('os_name_override') -and "$($p['os_name_override'])" -ne '') { [string]$p['os_name_override'] } else { '' })
            # What the file says about where the adapter is (informational; the adapter is found by MAC).
            PciLocation  = $(if ($p.Contains('pci_location') -and $p['pci_location'] -is [System.Collections.IDictionary]) { [pscustomobject]@{ Bus = $p['pci_location']['bus']; Device = $p['pci_location']['device']; Function = $p['pci_location']['function'] } } else { $null })
        }
    }

    $local = Get-AzlProp $Infrastructure 'identity.local_admin'
    $architecture = [string](Get-AzlProp $Infrastructure 'scenario.storage_architecture' 's2d')
    # The file tells the solution there is a SAN: scenario.storage_architecture san or hybrid, or a storage.san block. storage.san.type says fibre_channel or iscsi and, with
    # the array vendor and model, is all the host-side work (the Mpio step) needs; the WWPNs, targets and LUN ids are for zoning, masking and the san design.
    $sanBlock = Get-AzlProp $Infrastructure 'storage.san'
    $san = $null
    if ($architecture -in 'san', 'hybrid' -or $sanBlock) {
        $array = Get-AzlProp $Infrastructure 'storage.san.array'
        $vendor = [string](Get-AzlProp $array 'vendor' '')
        $model = [string](Get-AzlProp $array 'model' '')
        $sanType = ([string](Get-AzlProp $Infrastructure 'storage.san.type' '')).Trim().ToLowerInvariant()
        if ($sanType -notin 'fibre_channel', 'iscsi') { $sanType = '' }
        $wwpns = @(foreach ($hba in ConvertTo-List (Get-AzlProp $Node 'san.hbas')) { foreach ($port in ConvertTo-List (Get-AzlProp $hba 'ports')) { ConvertTo-WwpnKey (Get-AzlProp $port 'wwpn') } })
        $targets = @(foreach ($t in ConvertTo-List (Get-AzlProp $Infrastructure 'storage.san.iscsi.targets')) {
                [pscustomobject]@{ Iqn = [string](Get-AzlProp $t 'iqn' ''); Fabric = ([string](Get-AzlProp $t 'fabric' '')).Trim().ToUpperInvariant(); Portals = @(ConvertTo-List (Get-AzlProp $t 'portals') | ForEach-Object { [string]$_ }) }
            })
        $initiators = @(foreach ($p in $ports) {
                foreach ($role in $p.Roles) { if ($role -in 'iscsi:a', 'iscsi:b') { [pscustomobject]@{ Name = $p.Name; Role = $role; Fabric = $role.Substring(6).ToUpperInvariant(); Ip = [string]$p.IpAddress; Mac = [string]$p.Mac; Prefix = $p.PrefixLength; VlanId = $p.VlanId; VlanMode = [string]$p.VlanMode } } }
            })
        # The iSCSI network of the file (Learn step 3): the networks of the two paths (VLAN, subnet, next hop), the frame size and the optional QoS. A key that is not in the file leaves that setting alone.
        $iscsiNetworks = @(foreach ($net in ConvertTo-List (Get-AzlProp $Infrastructure 'storage.san.iscsi.networks')) {
                [pscustomobject]@{ Fabric = ([string](Get-AzlProp $net 'fabric' '')).Trim().ToUpperInvariant(); VlanId = $(if ($null -ne (Get-AzlProp $net 'vlan_id')) { [int](Get-AzlProp $net 'vlan_id') } else { $null }); Subnet = [string](Get-AzlProp $net 'subnet' ''); NextHop = [string](Get-AzlProp $net 'next_hop' '') }
            })
        $jumboValue = Get-AzlProp $Infrastructure 'storage.san.iscsi.jumbo_packet'
        $qosBlock = Get-AzlProp $Infrastructure 'storage.san.iscsi.qos'
        # The Azure Local release of the deployment (the second part of the solution version, 12.2610.1004.50 is 2610): deployment.solution_version, else the ZTP handoff, else provisioning.os_version
        # when that is a solution version. 0 when none gives one. From 2610 a SAN-only iSCSI design is configured by the deployment, so the OS configuration must not enable iSCSI before it.
        $solutionVersion = ''
        foreach ($candidate in @([string](Get-AzlProp $Infrastructure 'deployment.solution_version' ''), $(if ($Handoff) { [string]$Handoff.VsrVersion } else { '' }), [string](Get-AzlProp $Infrastructure 'provisioning.os_version' ''))) {
            if ($candidate -match '^\d+\.\d{4}\.\d+\.\d+$') { $solutionVersion = $candidate; break }
        }
        $releaseTrain = if ($solutionVersion -match '^\d+\.(\d{4})\.') { [int]$Matches[1] } else { 0 }
        $san = [pscustomobject]@{
            Architecture = $architecture
            DeclaredBy   = $(if ($architecture -in 'san', 'hybrid') { "scenario.storage_architecture $architecture" } else { 'storage.san' })
            Type         = $sanType
            Vendor       = $vendor
            Model        = $model
            Msdsm        = $(if ($vendor) { Get-AzlSanVendor -Vendor $vendor -Model $model -ConfigRoot $ConfigRoot } else { $null })
            ExpectedWwpn = $wwpns
            InitiatorIqn = [string](Get-AzlProp $Node 'san.initiator_iqn' '')
            IscsiTargets = $targets
            IscsiChap    = [bool](Get-AzlProp $Infrastructure 'storage.san.iscsi.chap.enabled' $false)
            IscsiPorts   = $initiators
            IscsiNetworks = $iscsiNetworks
            IscsiJumbo   = $(if ($null -ne $jumboValue -and "$jumboValue" -ne '') { [int]$jumboValue } else { $null })
            IscsiQos     = [pscustomobject]@{ Enabled = [bool](Get-AzlProp $qosBlock 'enabled' $false); Priority = [int](Get-AzlProp $qosBlock 'priority' 4) }
            SolutionVersion = $solutionVersion
            ReleaseTrain = $releaseTrain
            InfraLunId   =[string](Get-AzlProp $Infrastructure 'storage.san.infra_volume_lun_id' '')
            PerfLunId    = [string](Get-AzlProp $Infrastructure 'storage.san.performance_history_lun_id' '')
            CheckLuns    = ($architecture -eq 'san')
        }
    }

    # The SBE is side-loaded when the resolved route is winrm_copy or node_pull: hardware.sbe.delivery, else winrm_copy when a package path is set
    # (Resolve-AzlSbeDeliveryRoute). none, skip, no package path (or anything else) means no SBE is configured, and then the spec carries no package at all,
    # so the node is never asked to hash, read or open C:\SBE.
    $sbeDelivery = Resolve-AzlSbeDeliveryRoute -Infrastructure $Infrastructure
    $sbe = $null
    if ($SbeBundle -and $sbeDelivery) {
        $oem = Get-AzlOemConfig -Vendor ([string](Get-AzlProp $Infrastructure 'hardware.vendor' '')) -ConfigRoot $ConfigRoot
        $bundleDeployment = Get-AzlProp $SbeBundle 'Deployment' $null
        $sbe = [pscustomobject]@{ Name = $SbeBundle.Name; ZipName = $SbeBundle.ZipName; Dir = (Get-AzlNodeSbeDirectory); Files = @($SbeBundle.Files); DriverPaths = @($oem.sbe.driverPaths)
            Delivery = $sbeDelivery; PullUrl = [string](Get-AzlProp $Infrastructure 'hardware.sbe.node_pull_url' '')
            Source = [string](Get-AzlProp $SbeBundle 'Source' ''); Family = [string](Get-AzlProp $bundleDeployment 'sbeFamily' ''); Version = [string](Get-AzlProp $bundleDeployment 'sbeVersion' ''); Publisher = [string](Get-AzlProp $bundleDeployment 'sbePublisher' '') }
    }

    [pscustomobject]@{
        Name           = $name
        ArcMachineName = $arcName
        ArcResourceId  = [string](Get-AzlProp $handoffNode 'arcMachineResourceId' '')
        Hostname       = $name
        DomainFqdn     = $(if ([string](Get-AzlProp $Infrastructure 'scenario.identity' '') -eq 'active_directory') { [string](Get-AzlProp $Infrastructure 'identity.active_directory.domain_fqdn' '') } else { '' })
        Management     = [pscustomobject]@{ Mac = ConvertTo-MacKey $mgmt.MacAddress; Name = $mgmt.Name; Ip = $mgmt.IpAddress; Prefix = $mgmt.PrefixLength; Gateway = $mgmt.Gateway; Dns = @($mgmt.DnsServers); Vlan = $mgmt.VlanId; Mode = $mgmt.IpAssignment; ModeLabel = $modeLabel }
        Ports          = @($ports)
        Ntp            = @(ConvertTo-List (Get-AzlProp $Infrastructure 'networking.ntp_servers') | ForEach-Object { [string]$_ })
        # The Windows time zone ID of the site (site.time_zone). Empty: the step leaves the node's zone alone.
        TimeZone       = [string](Get-AzlProp $Infrastructure 'site.time_zone' '')
        LocalAdmin     = $(if ($local) { [pscustomobject]@{ Username = [string](Get-AzlProp $local 'username' ''); PasswordRef = [string](Get-AzlProp $local 'password' '') } } else { $null })
        Sbe            = $sbe
        SbeDelivery    = $sbeDelivery # '' unless a person asked for winrm_copy or node_pull
        SbeShare       = $SbeShare # the package on the share, when nothing is delivered: reported as information only
        DomainJoin    = (Get-AzlDomainJoinSpec -Infrastructure $Infrastructure) # DOMAINJOIN HOOK
        San            = $san
        Architecture   = $architecture
        Handoff        = [pscustomobject]@{
            Present                   = [bool]$handoffNode
            ManagementAddressVerified = $(if ($handoffNode) { [bool](Get-AzlProp $handoffNode 'managementAddressVerified' $false) } else { $null })
            Reason                    = [string](Get-AzlProp $handoffNode 'managementAddressReason' '')
            ManagementMode            = [string](Get-AzlProp $handoffNode 'managementMode.mode' '')
            InstalledBuild            = $(if ($Handoff) { $Handoff.VsrVersion } else { '' })
        }
        ExpectedBuild  = [string](Get-AzlProp $Infrastructure 'provisioning.os_version' '')
        # HOOK remoting-profiles
        Remoting       = $(if ($RemotingProfile) { New-AzlRemotingNodeSpec -RemotingProfile $RemotingProfile -Name $name -ManagementIp ([string]$mgmt.IpAddress) -DnsNames @($name, $($domain = [string](Get-AzlProp $Infrastructure 'identity.active_directory.domain_fqdn' ''); if ($domain) { "$name.$domain" })) -CurrentAddress $CurrentAddress } else { $null })
    }
}

function Get-AzlNodeReadParameter {
    # What the Read script needs to know about the spec; never a secret.
    param([Parameter(Mandatory)][object]$Spec)
    # san: the file declares a SAN, so the node reads MPIO, MSDSM, the FC ports and the iSCSI initiator. Whatever the file says, the node always reports the FC and iSCSI disks
    # it sees (sanDisks, read only), so a SAN the file does not declare is found.
    $p = @{ mgmtMac = $Spec.Management.Mac; san = [bool]$Spec.San; sanDisks = $true; sanType = $(if ($Spec.San) { $Spec.San.Type } else { '' }) }
    # D62: the node also reads the VlanID advanced property of the storage-only ports, so a VLAN ID left on one is found and cleared before Network ATC.
    $storageMacs = @($Spec.Ports | Where-Object { $_.PSObject.Properties['StorageOnly'] -and $_.StorageOnly -and $_.Mac } | ForEach-Object { [string]$_.Mac })
    if ($storageMacs.Count) { $p.storageMacs = $storageMacs }
    # The iSCSI ports (Learn step 3): the node also reads their frame size, VLAN and persistent routes, and which Network ATC intents and QoS policies exist.
    if ($Spec.San -and $Spec.San.Type -eq 'iscsi') {
        $iscsiMacs = @($Spec.San.IscsiPorts | Where-Object { $_.Mac } | ForEach-Object { [string]$_.Mac })
        if ($iscsiMacs.Count) { $p.iscsiMacs = $iscsiMacs }
    }
    if ($Spec.Sbe) {
        $p.sbeDir = $Spec.Sbe.Dir
        $p.sbeZip = $Spec.Sbe.ZipName
        $p.driverPaths = @($Spec.Sbe.DriverPaths)
        $p.sbeFiles = @($Spec.Sbe.Files | ForEach-Object { @{ name = $_.Name; size = $_.Size; sha256 = $_.Sha256 } })
    }
    if ($Spec.LocalAdmin -and $Spec.LocalAdmin.Username) { $p.adminUser = $Spec.LocalAdmin.Username }
    $djParameter = Get-AzlDomainJoinReadParameter -Spec $Spec # DOMAINJOIN HOOK: the domain membership is read with the rest
    if ($djParameter) { $p.domainJoin = $djParameter }
    return $p
}

# ---------------------------------------------------------------------------------------------------------------------
# The comparison
# ---------------------------------------------------------------------------------------------------------------------

function New-AzlPlanItem {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Builds an in-memory plan item; changes no system state.')]
    param(
        [string]$Node, [string]$Step, [string]$Item, [string]$Current, [string]$Desired,
        [ValidateSet('Ok', 'Change', 'Blocked', 'Info', 'Skipped')][string]$Action,
        [string]$Note = '', [hashtable]$Apply
    )
    [pscustomobject]@{ Node = $Node; Step = $Step; Item = $Item; Current = $Current; Desired = $Desired; Action = $Action; Note = $Note; Apply = $Apply }
}

function Get-DhcpStatePeer([string]$Peers) {
    @($Peers -split '\s+' | Where-Object { $_ } | ForEach-Object { ($_ -replace ',0x[0-9a-fA-F]+$', '').ToLowerInvariant() } | Sort-Object -Unique)
}

function Test-VersionLess([string]$Have, [string]$Want) {
    $a = $null; $b = $null
    if ([version]::TryParse($Have, [ref]$a) -and [version]::TryParse($Want, [ref]$b)) { return $a -lt $b }
    return $Have -ne $Want
}

function ConvertTo-AzlWipeDisk {
    # One entry of the Read's stor.dirty as the wipe list shows it. A node that answers with the old 'number:bus:style' text has no serial, so its entry has no id
    # and can't be wiped.
    param([AllowNull()][object]$Entry)
    if ($Entry -is [string]) {
        $p = @($Entry -split ':', 3)
        return [pscustomobject]@{ number = $(if ($p[0] -match '^\d+$') { [int]$p[0] } else { $null }); id = ''; serial = ''; uniqueId = ''; sizeBytes = [int64]0; sizeGb = 0; model = ''; bus = $(if ($p.Count -gt 1) { $p[1] } else { '' }); partitionStyle = $(if ($p.Count -gt 2) { $p[2] } else { '' }); reason = 'reported without a serial number' }
    }
    $size = [int64](Get-AzlProp $Entry 'size' 0)
    $number = Get-AzlProp $Entry 'n'
    [pscustomobject]@{
        number         = $(if ($null -ne $number) { [int]$number } else { $null })
        id             = [string](Get-AzlProp $Entry 'id' '')
        serial         = [string](Get-AzlProp $Entry 'sn' '')
        uniqueId       = [string](Get-AzlProp $Entry 'uid' '')
        sizeBytes      = $size
        sizeGb         = [math]::Round($size / 1GB, 1)
        model          = [string](Get-AzlProp $Entry 'model' '')
        bus            = [string](Get-AzlProp $Entry 'bus' '')
        partitionStyle = [string](Get-AzlProp $Entry 'ps' '')
        reason         = [string](Get-AzlProp $Entry 'why' '')
    }
}

function Format-AzlWipeDisk {
    # One disk of the wipe list on one line: number, bus, size, serial, model and partition style.
    param([Parameter(Mandatory)][object]$Disk)
    $number = Get-AzlProp $Disk 'number'
    $size = [double](Get-AzlProp $Disk 'sizeGb' 0)
    $id = [string](Get-AzlProp $Disk 'id' '')
    $model = [string](Get-AzlProp $Disk 'model' '')
    $parts = @($(if ($null -ne $number) { "#$number" } else { 'pool disk' }), [string](Get-AzlProp $Disk 'bus' ''), $(if ($size -gt 0) { "$size GB" } else { '' }), $(if ($id) { "serial $id" } else { 'no serial' }), $(if ($model) { "model '$model'" } else { '' }), [string](Get-AzlProp $Disk 'partitionStyle' ''))
    return (@($parts | Where-Object { $_ }) -join ' ')
}

function Get-AzlNodeWipeItem {
    <#
    .SYNOPSIS
        The disks a plan would wipe on one node, with the evidence the wipe list and the event show: number, serial, id (the name the approval uses), unique id,
        size, model, bus, partition style and why the disk is on the list. Empty when the plan has no ClearStorage change.
    .PARAMETER Plan
        The plan of Compare-AzlNodeState.
    .PARAMETER State
        The node's last Read (its stor.dirty).
    #>
    [CmdletBinding()]
    param([AllowEmptyCollection()][object[]]$Plan = @(), [Parameter(Mandatory)][AllowNull()][object]$State)
    if (-not @($Plan | Where-Object { $_.Step -eq 'ClearStorage' -and $_.Action -eq 'Change' }).Count) { return @() }
    @(Get-AzlProp $State 'stor.dirty' @() | Where-Object { $_ } | ForEach-Object { ConvertTo-AzlWipeDisk -Entry $_ })
}

function Compare-AzlNodeState {
    <#
    .SYNOPSIS
        Compares a node's spec with its state and returns one plan item per thing checked.
    .DESCRIPTION
        Pure. Actions: Ok (matches), Change (will be changed; Apply holds the node action), Blocked (wrong, and this tool
        can't or shouldn't fix it), Info (worth knowing), Skipped (waits for an earlier step or isn't relevant).
        -Step limits the comparison. -ClearStorage lets leftover storage be a Change instead of a Blocked item.
    .EXAMPLE
        Compare-AzlNodeState -Spec $spec -State $state | Where-Object Action -eq Change
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Spec,
        [Parameter(Mandatory)][object]$State,
        [string[]]$Step = $script:AllSteps,
        [switch]$ClearStorage,
        # A node that belongs to a cluster is wiped only when this run says so (never from a file).
        [switch]$ConfirmWipeDeployedCluster,
        # The disks (serial, else unique id) the caller approved for this node. When given, a leftover disk that is not in it blocks the wipe. Not given: no approval is being checked.
        [AllowEmptyCollection()][string[]]$ApprovedWipeId
    )
    $n = $Spec.Name
    # JSON turns an empty array into null; drop the nulls so an empty list counts as empty.
    $nics = @(Get-AzlProp $State 'nics' @() | ForEach-Object {
            $copy = $_.PSObject.Copy()
            foreach ($list in 'ips', 'gw', 'dns') { $copy.$list = @($copy.$list | Where-Object { $_ }) }
            $copy
        })
    $items =[System.Collections.Generic.List[object]]::new()
    $add = { param($i) $items.Add($i) }

    # ---- remote management, ping
    if ('RemoteManagement' -in $Step) {
        # HOOK remoting-profiles: with a profile and its state, the profile-driven comparison replaces the plain one.
        $profileSpec = Get-AzlProp $Spec 'Remoting'
        $profileState = Get-AzlProp $State 'remoting'
        $r = Get-AzlProp $State 'remote'
        if ($profileSpec -and $profileState) { foreach ($i in @(Compare-AzlRemotingState -Spec $profileSpec -State $profileState)) { & $add $i } }
        elseif (-not $r) { & $add (New-AzlPlanItem $n 'RemoteManagement' 'state' 'unreadable' 'readable' Info (Get-AzlProp $State 'err.remote' '')) }
        else {
            # allListener: listeners for every address (Address=*). A state read by an older toolkit does not say, and is not changed for it.
            $allListener = Get-AzlProp $r 'allListener' $null
            $ok = $r.winrm -eq 'Running' -and $r.winrmStart -eq 'Automatic' -and $r.listeners -gt 0 -and ($null -eq $allListener -or [int]$allListener -gt 0)
            & $add (New-AzlPlanItem $n 'RemoteManagement' 'WinRM' "$($r.winrm)/$($r.winrmStart), $($r.listeners) listener(s)$(if ($null -ne $allListener) { ", $allListener for every address" })" 'Running/Automatic with a listener for every address' $(if ($ok) { 'Ok' } else { 'Change' }) '' $(if (-not $ok) { @{ id = 'RemoteManagement/WinRM'; kind = 'winrm' } }))
            $ok = $r.rdpDeny -eq 0 -and $r.rdpRules -gt 0
            & $add (New-AzlPlanItem $n 'RemoteManagement' 'RDP' "deny=$($r.rdpDeny), $($r.rdpRules) rule(s)" 'allowed, firewall group on' $(if ($ok) { 'Ok' } else { 'Change' }) '' $(if (-not $ok) { @{ id = 'RemoteManagement/RDP'; kind = 'rdp' } }))
            $ok = $r.icmp4 -gt 0 -and $r.icmp6 -gt 0
            & $add (New-AzlPlanItem $n 'RemoteManagement' 'ICMP' "v4=$($r.icmp4) v6=$($r.icmp6)" 'echo rules on' $(if ($ok) { 'Ok' } else { 'Change' }) '' $(if (-not $ok) { @{ id = 'RemoteManagement/ICMP'; kind = 'icmp' } }))
        }
    }

    # ---- the SBE package in C:\SBE. OPT-IN ONLY: it is side-loaded when a person set hardware.sbe.delivery to winrm_copy or node_pull,
    # never by default. Worked out here (the drivers need to know whether the package is on the node) but listed last, where the step runs.
    # With no SBE requested the step does nothing on the node: no copy, no pull, no read of the package, no removal; it is Skipped.
    $sbeReady = $false
    $sbeItems = [System.Collections.Generic.List[object]]::new()
    $sbeRoute = Get-AzlSbeDeliveryRoute -Value (Get-AzlProp $Spec 'Sbe.Delivery')
    if ($Spec.Sbe -and $sbeRoute) {
        $sbeState = @(Get-AzlProp $State 'sbe' @())
        $missing = 0
        $delivery = $sbeRoute
        foreach ($f in $Spec.Sbe.Files) {
            $have = $sbeState | Where-Object { $_.n -eq $f.Name } | Select-Object -First 1
            $ok = $have -and $have.ok
            if (-not $ok) { $missing++ }
            if ('Sbe' -in $Step) {
                $current = if (-not $have -or $have.len -eq 0) { 'absent' } elseif (-not $have.ok) { "$($have.len) bytes, hash differs" } else { 'present, hash matches' }
                $path = "$($Spec.Sbe.Dir)\$($f.Name)"
                $wanted = 'present, SHA-256 matches'
                if ($ok) { $sbeItems.Add((New-AzlPlanItem $n 'Sbe' $path $current $wanted Ok)); continue }
                switch ($delivery) {
                    'node_pull' {
                        if (-not $Spec.Sbe.PullUrl) { $sbeItems.Add((New-AzlPlanItem $n 'Sbe' $path $current $wanted Blocked 'hardware.sbe.delivery is node_pull but hardware.sbe.node_pull_url is empty.')) }
                        else {
                            $url = Get-AzlSbePullUrl -Base $Spec.Sbe.PullUrl -Name $f.Name
                            $sbeItems.Add((New-AzlPlanItem $n 'Sbe' $path $current $wanted Change "node_pull (requested): the node downloads it from $url and checks the SHA-256." @{ id = "Sbe/$($f.Name)"; kind = 'sbe-file'; route = 'node_pull'; name = $f.Name; sha256 = $f.Sha256; size = $f.Size; url = $url }))
                        }
                    }
                    'winrm_copy' { $sbeItems.Add((New-AzlPlanItem $n 'Sbe' $path $current $wanted Change "winrm_copy (requested): copied over WinRM from the host running this script (it must reach the node on TCP 5985), read from $(if ($Spec.Sbe.Source) { $Spec.Sbe.Source } else { 'the SBE source' }), then the SHA-256 is checked on the node." @{ id = "Sbe/$($f.Name)"; kind = 'sbe-file'; route = 'winrm_copy'; name = $f.Name; sha256 = $f.Sha256; localPath = $f.Path; size = $f.Size })) }
                }
            }
        }
        $sbeReady = ($missing -eq 0)
    }
    elseif ('Sbe' -in $Step) {
        $asked = Get-AzlSbeDeliveryRoute -Value (Get-AzlProp $Spec 'SbeDelivery')
        if ($asked) {
            # A person asked for the SBE, so a missing package is a problem they must hear about, not something to skip quietly.
            $sbeItems.Add((New-AzlPlanItem $n 'Sbe' 'package' 'no package loaded' 'hardware.sbe.bundle_path' Blocked "hardware.sbe.delivery is $asked (SBE side-loading was requested) but no SBE package was loaded: set hardware.sbe.bundle_path to the folder with the OEM's SBE files."))
        }
        else {
            $sbeItems.Add((New-AzlPlanItem $n 'Sbe' 'package' 'not requested' 'hardware.sbe.delivery winrm_copy or node_pull' Skipped 'no SBE side-loading requested'))
            # The package is a requirement even when the build does not side-load it: when a source is configured the step says what is on the share, as information.
            $share = Get-AzlProp $Spec 'SbeShare' $null
            if ($share) {
                if ([bool](Get-AzlProp $share 'Available' $false)) {
                    $sbeItems.Add((New-AzlPlanItem $n 'Sbe' ([string]$share.ZipName) 'available on the share' 'not side-loaded (switch off)' Info "package available on the share, not side-loaded (switch off): $($share.PackageName) (family $($share.Family), version $($share.Version)) at $($share.Path). side-loading is off (hardware.sbe.delivery is skip or none); set winrm_copy (the default when a package path is set) or node_pull to side-load it during the build. The same files are what the first cluster update imports (Add-SolutionUpdate)."))
                }
                else {
                    $sbeItems.Add((New-AzlPlanItem $n 'Sbe' 'package' 'source configured, package not usable from this host' 'package available on the share' Info "SBE source $($share.Path) is configured but the package is not available from this host: $($share.Reason). Nothing is side-loaded (switch off). The pre-cluster verification (SB-002 to SB-004) is the check that blocks on it."))
                }
            }            # Files an earlier delivery left in C:\SBE are only named (the Read lists the folder, read only). Removing them is a separate, explicit operator action.
            $held = @(Get-AzlProp $State 'sbeHeld' @() | Where-Object { $_ } | ForEach-Object { [string]$_ })
            if ($held.Count) { $sbeItems.Add((New-AzlPlanItem $n 'Sbe' (Get-AzlNodeSbeDirectory) ($held -join ', ') 'left as it is' Info "$(Get-AzlNodeSbeDirectory) holds SBE files that this run did not request: $($held -join ', '); it does not remove them")) }
        }
    }

    # ---- OEM network drivers (they come from the SBE; with no SBE configured the step is Skipped)
    if ('Drivers' -in $Step -and -not $Spec.Sbe) { & $add (New-AzlPlanItem $n 'Drivers' 'network drivers' 'not applicable' 'SBE versions' Skipped 'no SBE configured') }
    if ('Drivers' -in $Step -and $Spec.Sbe) {
        if (-not $sbeReady) { & $add (New-AzlPlanItem $n 'Drivers' 'network drivers' 'unknown' 'SBE versions' Skipped 'Decided after the SBE is on the node.') }
        else {
            $drv = @(Get-AzlProp $State 'drv' @())
            $planned = @{}
            foreach ($nic in $nics) {
                if (-not $nic.pci) { continue }
                $match = @($drv | Where-Object { @($_.ids) -contains $nic.pci }) | Sort-Object { $v = $null; if ([version]::TryParse($_.ver, [ref]$v)) { $v } else { [version]'0.0' } } -Descending | Select-Object -First 1
                if (-not $match) {
                    if ($nic.pci) { & $add (New-AzlPlanItem $n 'Drivers' $nic.n $nic.drv "none in the SBE for $($nic.pci)" Info 'The inbox driver stays.') }
                    continue
                }
                if ($nic.drv -eq $match.ver) { & $add (New-AzlPlanItem $n 'Drivers' $nic.n $nic.drv $match.ver Ok); continue }
                if (-not (Test-VersionLess $nic.drv $match.ver)) { & $add (New-AzlPlanItem $n 'Drivers' $nic.n $nic.drv $match.ver Info 'Newer than the SBE; left alone.'); continue }
                if ($planned.ContainsKey($match.inf)) { & $add (New-AzlPlanItem $n 'Drivers' $nic.n $nic.drv $match.ver Change "Same driver as $($planned[$match.inf])."); continue }
                $planned[$match.inf] = $nic.n
                $folder = ($match.entry -replace '[\\/]', '_') -replace '[^A-Za-z0-9_.-]', ''
                & $add (New-AzlPlanItem $n 'Drivers' $nic.n $nic.drv $match.ver Change "$($match.inf). Restart required: pnputil 3010 after the install; the run restarts the node once, at the end of the apply." @{ id = "Drivers/$($match.inf)"; kind = 'driver'; zip = $Spec.Sbe.ZipName; entry = $match.entry; inf = $match.inf; ver = $match.ver; folder = "$($Spec.Sbe.Name)_$folder" })
            }
        }
    }

    # ---- adapter names. OPT-IN: only a port with os_name_override is renamed, and the adapter is found by its MAC, never by its current name. A node whose file sets no
    # override gets no item here at all (the step is "not applicable"): the adapters keep the names the OS gave them, and the deployment uses those names (found by MAC).
    # What is never renamed: an adapter the file does not list, a port without an override, a virtual / USB / Remote NDIS device, two adapters that report one MAC, and
    # an adapter whose wanted name another adapter (that this run does not rename) already has. The management adapter is renamed last, as a guarded change.
    if ('NicNames' -in $Step) {
        $wantRename = @($Spec.Ports | Where-Object { $_.OsNameOverride })
        $sameName = @($wantRename | Group-Object { $_.OsNameOverride.ToLowerInvariant() } | Where-Object Count -gt 1 | ForEach-Object { $_.Name })
        $renamePlan = [System.Collections.Generic.List[object]]::new()
        foreach ($p in $wantRename) {
            $want = $p.OsNameOverride
            $label = "$($p.Name) ($($p.Mac))"
            $found = @($nics | Where-Object { $_.mac -eq $p.Mac })
            if ($want.ToLowerInvariant() -in $sameName) { $renamePlan.Add(@{ Mgmt = $p.IsManagement; Item = (New-AzlPlanItem $n 'NicNames' $label '' $want Blocked "More than one port of this node has the os_name_override '$want'. An adapter name is unique on a machine: fix nodes[].network_adapters[].os_name_override.") }); continue }
            if ($found.Count -eq 0) { $renamePlan.Add(@{ Mgmt = $p.IsManagement; Item = (New-AzlPlanItem $n 'NicNames' $label 'not found' $want Info "No adapter on the node has MAC $($p.Mac); the adapter is found by MAC, so nothing is renamed.") }); continue }
            if ($found.Count -gt 1) { $renamePlan.Add(@{ Mgmt = $p.IsManagement; Item = (New-AzlPlanItem $n 'NicNames' $label ((@($found) | ForEach-Object { $_.n }) -join ', ') $want Blocked "$($found.Count) adapters report MAC $($p.Mac) ($((@($found) | ForEach-Object { $_.n }) -join ', ')); an adapter is found by its MAC, so none is renamed. Fix the MAC in the file or the duplicate on the node.") }); continue }
            $nic = $found[0]
            if (Test-AzlVirtualNic -Nic $nic) { $renamePlan.Add(@{ Mgmt = $p.IsManagement; Item = (New-AzlPlanItem $n 'NicNames' $label $nic.n $want Blocked "'$($nic.n)' ($($nic.desc)) is a virtual, USB or Remote NDIS device, not a physical port; it is never renamed. Check the MAC in the file.") }); continue }
            if ($nic.n -ceq $want) { $renamePlan.Add(@{ Mgmt = $p.IsManagement; Item = (New-AzlPlanItem $n 'NicNames' $label $nic.n $want Ok) }); continue }
            if ($nic.n -ieq $want) { $renamePlan.Add(@{ Mgmt = $p.IsManagement; Item = (New-AzlPlanItem $n 'NicNames' $label $nic.n $want Ok 'Differs only in letter case; Windows treats adapter names without regard to case, so it is left as it is.') }); continue }
            $holder = @($nics | Where-Object { $_.n -ieq $want -and $_.mac -ne $p.Mac }) | Select-Object -First 1
            $holderMoves = $false
            if ($holder) { $holderPort = @($wantRename | Where-Object { $_.Mac -eq $holder.mac }) | Select-Object -First 1; $holderMoves = [bool]($holderPort -and $holderPort.OsNameOverride -ine $holder.n) }
            if ($holder -and -not $holderMoves) {
                $renamePlan.Add(@{ Mgmt = $p.IsManagement; Item = (New-AzlPlanItem $n 'NicNames' $label $nic.n $want Blocked "The name '$want' is already used by the adapter with MAC $($holder.mac), which this run does not rename. Choose another os_name_override, or rename that adapter (give its port an os_name_override).") }); continue
            }
            $note = if ($holder) { "The name '$want' is held by the adapter with MAC $($holder.mac), which is renamed in the same change; this one goes through a temporary name." } elseif ($p.IsManagement) { 'The management adapter: renamed last, in a guarded change (the address stays on the adapter).' } else { '' }
            $renamePlan.Add(@{ Mgmt = $p.IsManagement; Item = (New-AzlPlanItem $n 'NicNames' $label $nic.n $want Change $note @{ id = "NicNames/$($nic.mac)"; kind = 'nic-rename'; mac = $nic.mac; name = $want; from = $nic.n; managementAdapter = [bool]$p.IsManagement }) })
        }
        foreach ($r in @($renamePlan | Sort-Object -Stable { [bool]$_.Mgmt })) { & $add $r.Item }
        # The file's PCI location, when it has one, is compared with the node's own hardware information: only a difference is reported, and nothing is changed by it.
        foreach ($p in @($Spec.Ports | Where-Object { $_.PciLocation })) {
            $nic = @($nics | Where-Object { $_.mac -eq $p.Mac }) | Select-Object -First 1
            $loc = if ($nic) { Get-AzlProp $nic 'loc' $null } else { $null }
            if (-not $loc -or $null -eq (Get-AzlProp $loc 'bus' $null)) { continue }
            $same = ("$($p.PciLocation.Bus)" -eq "$($loc.bus)") -and ("$($p.PciLocation.Device)" -eq "$($loc.device)") -and ("$($p.PciLocation.Function)" -eq "$($loc.function)")
            if (-not $same) { & $add (New-AzlPlanItem $n 'NicNames' "$($p.Name) PCI location" "bus $($loc.bus) device $($loc.device) function $($loc.function)" "bus $($p.PciLocation.Bus) device $($p.PciLocation.Device) function $($p.PciLocation.Function)" Info "The adapter with MAC $($p.Mac) sits at a different PCI location than the file says (an adapter moved to another slot, or the file is out of date). It is still found by MAC; nothing is changed.") }
        }
    }

    # ---- ports: DHCP off where the file says none, the management address, the other static ports
    if ('Network' -in $Step) {
        $mgmt = $Spec.Management
        $known = @{}
        foreach ($p in $Spec.Ports) { if ($p.Mac) { $known[$p.Mac] = $p } }
        $gatewayHolders = [System.Collections.Generic.List[string]]::new()
        # The management port first: its static address (Modes B and C) is applied before any other port loses DHCP and its
        # gateway, so a node reached over Arc through another port (Mode C: the provisioning port) keeps a way out.
        foreach ($nic in @($nics | Sort-Object -Stable { $_.mac -ne $mgmt.Mac })) {
            $port = $known[$nic.mac]
            $routable = @($nic.ips | Where-Object { $_ -notlike '169.254.*' })
            $hasGw = @($nic.gw).Count -gt 0
            $label = "$($nic.n) ($($nic.mac))"
            if (-not $port) {
                if ($hasGw) { $gatewayHolders.Add($nic.n); & $add (New-AzlPlanItem $n 'Network' $label "gateway $(@($nic.gw) -join ',')" 'not in the file' Blocked 'A port the file doesn''t list holds a default gateway. List it in nodes[].network_adapters with ip_assignment none.') }
                elseif ($routable.Count) { & $add (New-AzlPlanItem $n 'Network' $label ($routable -join ',') 'not in the file' Info 'A port the file doesn''t list has an address; left alone.') }
                continue
            }
            if ($port.IsManagement) {
                $want = "$($mgmt.Ip)/$($mgmt.Prefix)"
                if ($mgmt.Mode -eq 'static') {
                    $addressOk = @($nic.ips | Where-Object { $_ -eq "$want/Manual" }).Count -gt 0
                    $gwOk = @($nic.gw) -contains $mgmt.Gateway
                    $ok = $addressOk -and $gwOk -and $nic.dhcp -eq 'Disabled'
                    $current = "$(@($routable) -join ',') gw $(@($nic.gw) -join ',') dhcp $($nic.dhcp)"
                    $note = if ($ok) { '' } elseif ($Spec.Handoff.Present -and $Spec.Handoff.ManagementAddressVerified -eq $false) { "ZTP didn't verify it: $($Spec.Handoff.Reason)" } else { "$($mgmt.ModeLabel): set by MAC (Microsoft's OS install resets every port to DHCP)." }
                    & $add (New-AzlPlanItem $n 'Network' "management $label" $current "static $want gw $($mgmt.Gateway)" $(if ($ok) { 'Ok' } else { 'Change' }) $note $(if (-not $ok) { $mi = @{ id = "Network/$($nic.mac)"; kind = 'nic-static'; management = $true; mac = $nic.mac; ip = $mgmt.Ip; prefix = $mgmt.Prefix; gateway = $mgmt.Gateway; dns = @($mgmt.Dns) }; if (@($nics | Where-Object { $_.mac -ne $nic.mac -and @($_.ips | Where-Object { $_ -like "$($mgmt.Ip)/*" }).Count }).Count) { $mi.move = $true }; $mi }))
                }
                else {
                    # Never changed: dhcp_reservation (Mode A) keeps DHCP and is verified; dhcp and preconfigured are left alone.
                    $current = if ($routable.Count) { "$(@($routable) -join ',') dhcp $($nic.dhcp)" } else { "no address, dhcp $($nic.dhcp)" }
                    switch ($mgmt.Mode) {
                        'dhcp_reservation' {
                            $has = if ($mgmt.Ip) { @($nic.ips | Where-Object { $_ -like "$($mgmt.Ip)/*" }).Count -gt 0 } else { $routable.Count -gt 0 }
                            $note = if (-not $has -and $mgmt.Ip) { "Mode A (Reserved): expected the reserved $($mgmt.Ip) from DHCP; check the reservation for MAC $($nic.mac)." }
                            elseif (-not $has) { "Mode A (Reserved): no DHCP address; check that the DHCP server answers and holds the reservation for MAC $($nic.mac)." }
                            elseif (-not $mgmt.Ip) { 'Mode A (Reserved): has a DHCP address; the file gives no ip_address, so the reserved address can''t be compared.' }
                            elseif ($nic.dhcp -eq 'Disabled') { 'Mode A (Reserved): the address is there, but DHCP is off on the port; the reservation no longer applies. Left as it is.' }
                            else { '' }
                            & $add (New-AzlPlanItem $n 'Network' "management $label" $current "dhcp_reservation$(if ($mgmt.Ip) { " ($($mgmt.Ip))" })" $(if ($has) { 'Ok' } else { 'Info' }) $note)
                        }
                        'dhcp' { & $add (New-AzlPlanItem $n 'Network' "management $label" $current 'dhcp' $(if ($routable.Count) { 'Ok' } else { 'Info' }) 'Left as it is: dhcp without a reservation, so the address can change. Use dhcp_reservation (Mode A) or static.') }
                        default { & $add (New-AzlPlanItem $n 'Network' "management $label" $current $mgmt.Mode Ok 'Left as it is.') }
                    }
                }
                if ($mgmt.Vlan -gt 0 -and $nic.vlan -ne $mgmt.Vlan) {
                    if ($null -ne $nic.vlan) { & $add (New-AzlPlanItem $n 'Network' "management VLAN" "$($nic.vlan)" "$($mgmt.Vlan)" Change 'Its own guarded change (one VLAN mutation per change): the link goes down for a moment.' @{ id = "Network/vlan/$($nic.mac)"; kind = 'nic-vlan'; mac = $nic.mac; vlan = $mgmt.Vlan }) }
                    else { & $add (New-AzlPlanItem $n 'Network' "management VLAN" "$($nic.vlan)" "$($mgmt.Vlan)" Info 'The node does not report a VLAN id for this port (the driver may not expose one). Set the VLAN on the switch port or the host by another means.') }
                }
                if ($hasGw -or $mgmt.Mode -eq 'static') { $gatewayHolders.Add($nic.n) }
                continue
            }
            # D62: a VLAN ID left on a storage-only port (the VlanID advanced property) is cleared to 0 before Network ATC, as its own guarded change:
            # Network ATC applies the storage VLANs itself, and Azure Validate StorageAdapterReadiness fails on a storage adapter that carries one.
            # A node of a deployed cluster is left alone (Network ATC owns the storage VLANs then), and so is one that does not say whether it is.
            if ($port.PSObject.Properties['StorageOnly'] -and $port.StorageOnly -and $null -ne $nic.vlan -and "$($nic.vlan)" -ne '' -and "$($nic.vlan)" -ne '0') {
                $clusterEvidence = Get-AzlProp (Get-AzlProp $State 'stor') 'cluster'
                $deployedCluster = [bool](Get-AzlProp $clusterEvidence 'deployed' $false)
                $vlanItem = "storage VLAN $label"
                if ($null -eq $clusterEvidence) { & $add (New-AzlPlanItem $n 'Network' $vlanItem "VLAN $($nic.vlan) on the NIC" 'no VLAN on the NIC (0)' Blocked 'A storage adapter carries a VLAN ID, but the node did not report whether it belongs to a cluster, so it is not cleared. Read the node again with the current toolkit, or clear it by hand: Set-NetAdapterAdvancedProperty -Name <adapter> -RegistryKeyword VlanID -RegistryValue 0; Restart-NetAdapter -Name <adapter>.') }
                elseif ($deployedCluster) { & $add (New-AzlPlanItem $n 'Network' $vlanItem "VLAN $($nic.vlan) on the NIC" 'left alone' Info "The node belongs to a deployed cluster ($((@(Get-AzlProp $clusterEvidence 'why' @()) | ForEach-Object { [string]$_ }) -join '; ')): Network ATC owns the storage VLANs, so the VLAN ID is not touched.") }
                else { & $add (New-AzlPlanItem $n 'Network' $vlanItem "VLAN $($nic.vlan) on the NIC" 'no VLAN on the NIC (0)' Change 'A storage adapter must carry no VLAN ID before the deployment: Network ATC applies the storage VLANs (networking.storage), and Azure Validate StorageAdapterReadiness fails otherwise. Its own guarded change (one VLAN mutation per change): the storage link goes down for a moment.' @{ id = "Network/vlan/$($nic.mac)"; kind = 'nic-vlan'; mac = $nic.mac; vlan = 0; storage = $true }) }
            }
            switch ($port.IpAssignment) {
                'none' {
                    # Link-local (169.254) autoconfiguration is on by default even with DHCP off; a state without the field (an older read) is not changed for it.
                    $autoconf = Get-AzlProp $nic 'autoconf' $null
                    $linkLocal = @($nic.ips | Where-Object { $_ -like '169.254.*' }).Count -gt 0
                    $dirty = $nic.dhcp -eq 'Enabled' -or $routable.Count -gt 0 -or $hasGw -or $linkLocal -or ($null -ne $autoconf -and [int]$autoconf -ne 0)
                    $current = "dhcp $($nic.dhcp), $(if ($null -ne $autoconf) { "link-local autoconfiguration $(if ([int]$autoconf -eq 0) { 'off' } else { 'on' }), " })$(if ($routable.Count) { $routable -join ',' } else { 'no address' }), $(if ($hasGw) { 'gateway' } else { 'no gateway' })"
                    & $add (New-AzlPlanItem $n 'Network' $label $current 'dhcp off, link-local autoconfiguration off, no address, no gateway' $(if ($dirty) { 'Change' } else { 'Ok' }) '' $(if ($dirty) { @{ id = "Network/$($nic.mac)"; kind = 'nic-clean'; mac = $nic.mac } }))
                }
                'static' {
                    $want = "$($port.IpAddress)/$($port.PrefixLength)"
                    $ok = @($nic.ips | Where-Object { $_ -eq "$want/Manual" }).Count -gt 0 -and -not $hasGw
                    & $add (New-AzlPlanItem $n 'Network' $label (@($routable) -join ',') "static $want, no gateway" $(if ($ok) { 'Ok' } else { 'Change' }) '' $(if (-not $ok) { @{ id = "Network/$($nic.mac)"; kind = 'nic-static'; mac = $nic.mac; ip = $port.IpAddress; prefix = $port.PrefixLength } }))
                }
                default {
                    if ($hasGw) { $gatewayHolders.Add($nic.n); & $add (New-AzlPlanItem $n 'Network' $label "gateway $(@($nic.gw) -join ',')" 'no gateway' Blocked "ip_assignment $($port.IpAssignment) holds a second default gateway; validation fails with more than one.") }
                    else { & $add (New-AzlPlanItem $n 'Network' $label (@($routable) -join ',') $port.IpAssignment Ok 'Left as it is.') }
                }
            }
        }
        $wantNic = $nics | Where-Object { $_.mac -eq $mgmt.Mac } | Select-Object -First 1
        if (-not $wantNic) { & $add (New-AzlPlanItem $n 'Network' "management MAC $($mgmt.Mac)" 'no port has it' 'one port' Blocked 'No adapter on the node has the management MAC from the file.') }
    }

    # ---- DNS on the management port
    if ('Dns' -in $Step -and $Spec.Management.Mode -eq 'static' -and @($Spec.Management.Dns).Count) {
        $nic = $nics | Where-Object { $_.mac -eq $Spec.Management.Mac } | Select-Object -First 1
        if ($nic) {
            $ok = (@($nic.dns) -join ',') -eq (@($Spec.Management.Dns) -join ',')
            & $add (New-AzlPlanItem $n 'Dns' $nic.n (@($nic.dns) -join ',') (@($Spec.Management.Dns) -join ',') $(if ($ok) { 'Ok' } else { 'Change' }) 'DNS servers can''t change after deployment.' $(if (-not $ok) { @{ id = 'Dns/management'; kind = 'nic-dns'; mac = $nic.mac; servers = @($Spec.Management.Dns) } }))
        }
    }

    # ---- time
    if ('Time' -in $Step -and @($Spec.Ntp).Count) {
        $t = Get-AzlProp $State 'time'
        if ($t) {
            $have = Get-DhcpStatePeer ([string]$t.peers)
            $want = @($Spec.Ntp | ForEach-Object { $_.ToLowerInvariant() } | Sort-Object -Unique)
            $ok = ($t.type -like 'NTP*') -and (($have -join ',') -eq ($want -join ','))
            $note = if ($ok -and $t.src -match 'Local CMOS|Free-running') { "Configured, but the source is still '$($t.src)'." } else { '' }
            & $add (New-AzlPlanItem $n 'Time' 'NTP peers' "$($t.type): $($have -join ',') (source $($t.src))" ($want -join ',') $(if ($ok) { 'Ok' } else { 'Change' }) $note $(if (-not $ok) { @{ id = 'Time/ntp'; kind = 'ntp'; servers = @($Spec.Ntp) } }))
        }
    }

    # ---- time zone (Learn: the Configurator app sets the time zone together with the time server and the host name)
    if ('Time' -in $Step -and $Spec.TimeZone) {
        $t = Get-AzlProp $State 'time'
        if ($t) {
            $have = [string](Get-AzlProp $t 'zone' '')
            $ok = $have -ieq $Spec.TimeZone
            & $add (New-AzlPlanItem $n 'Time' 'time zone' $(if ($have) { $have } else { 'unknown' }) $Spec.TimeZone $(if ($ok) { 'Ok' } else { 'Change' }) '' $(if (-not $ok) { @{ id = 'Time/zone'; kind = 'timezone'; zone = $Spec.TimeZone } }))
        }
    }

    # ---- host name
    if ('Hostname' -in $Step) {
        $host_ = [string](Get-AzlProp $State 'host' '')
        $ok = $host_ -ieq $Spec.Hostname
        & $add (New-AzlPlanItem $n 'Hostname' 'computer name' $host_ $Spec.Hostname $(if ($ok) { 'Ok' } else { 'Change' }) $(if (-not $ok) { 'Needs a restart.' } else { '' }) $(if (-not $ok) { @{ id = 'Hostname/name'; kind = 'hostname'; name = $Spec.Hostname } }))
    }

    # ---- ports the file marks unused
    if ('UnusedAdapters' -in $Step) {
        foreach ($p in $Spec.Ports | Where-Object { @($_.Roles).Count -eq 1 -and $_.Roles[0] -eq 'unused' }) {
            $nic = $nics | Where-Object { $_.mac -eq $p.Mac } | Select-Object -First 1
            if (-not $nic) { & $add (New-AzlPlanItem $n 'UnusedAdapters' $p.Name 'not found' 'disabled' Info "No port with MAC $($p.Mac)."); continue }
            if ($nic.mac -eq $Spec.Management.Mac -or @($nic.gw).Count -gt 0) { & $add (New-AzlPlanItem $n 'UnusedAdapters' "$($nic.n) ($($nic.mac))" $nic.st 'Disabled' Blocked $(if ($nic.mac -eq $Spec.Management.Mac) { 'The file marks the management port unused. A node can''t be managed over a disabled port: fix network_adapters roles in the file.' } else { 'This port holds a default gateway (the route the node, and its Arc agent, reach Azure through). It is not disabled.' })); continue }
            $ok = $nic.st -eq 'Disabled'
            & $add (New-AzlPlanItem $n 'UnusedAdapters' "$($nic.n) ($($nic.mac))" $nic.st 'Disabled' $(if ($ok) { 'Ok' } else { 'Change' }) '' $(if (-not $ok) { @{ id = "UnusedAdapters/$($nic.mac)"; kind = 'nic-disable'; mac = $nic.mac } }))
        }
    }

    # ---- DOMAINJOIN HOOK (feat/os-config-domain-join): the domain join, after the steps it depends on and before LocalAdmin (design 4.10).
    if ('DomainJoin' -in $Step) { foreach ($i in @(Get-AzlDomainJoinPlanItem -Spec $Spec -State $State -Step $Step -Prior $items.ToArray())) { & $add $i } }

    # ---- the deployment's local administrator
    if ('LocalAdmin' -in $Step -and $Spec.LocalAdmin -and $Spec.LocalAdmin.Username) {
        $user = $Spec.LocalAdmin.Username
        if ($user -in 'Administrator', 'Guest') { & $add (New-AzlPlanItem $n 'LocalAdmin' $user 'built-in account' 'a named account' Blocked 'The deployment can''t use the built-in Administrator. Set identity.local_admin.username to another name.') }
        else {
            $a = Get-AzlProp $State 'admin'
            if (-not $a) { & $add (New-AzlPlanItem $n 'LocalAdmin' $user 'unreadable' 'present' Info (Get-AzlProp $State 'err.admin' '')) }
            else {
                $problems = @()
                if (-not $a.ex) { $problems += 'missing' } else {
                    if (-not $a.en) { $problems += 'disabled' }
                    if (-not $a.adm) { $problems += 'not in Administrators' }
                    if ($a.pw -eq $false) { $problems += 'password differs' }
                }
                $current = if ($problems) { $problems -join ', ' } elseif ($null -eq $a.pw) { 'present (password not checked)' } else { 'present, password valid' }
                & $add (New-AzlPlanItem $n 'LocalAdmin' $user $current 'present, enabled, in Administrators, password from Key Vault' $(if ($problems) { 'Change' } else { 'Ok' }) '' $(if ($problems) { @{ id = 'LocalAdmin/user'; kind = 'admin'; user = $user; setPassword = ($a.pw -eq $false -or -not $a.ex) } }))
            }
        }
    }

    # ---- SAN: MPIO, MSDSM, iSCSI. The file declares a SAN with scenario.storage_architecture san or hybrid, or a storage.san block; storage.san.type (fibre_channel or iscsi) selects the steps.
    # Microsoft Learn, Connect an external storage array to Azure Local: step 1 (MPIO, MSiSCSI, initiator ids), step 2 (vendor in MSDSM, load balance policy, MPIO timers, iSCSI auto-claim),
    # step 5 (iSCSI portals and sessions), step 7 (each LUN once, by UniqueId).
    $sanState = Get-AzlProp $State 'san'
    $sanDisks = @(Get-AzlProp $sanState 'disks' @() | Where-Object { $_ })
    $sanDuplicate = @(Get-AzlSanDuplicate -Disk $sanDisks)
    if ('Mpio' -in $Step -and $Spec.San) {
        if ($Spec.San.DeclaredBy -eq 'storage.san') { & $add (New-AzlPlanItem $n 'Mpio' 'SAN declared by' 'storage.san block' 'scenario.storage_architecture hybrid or san' Info "The file has a storage.san block but scenario.storage_architecture is $($Spec.Architecture): the block is taken as a SAN and the host-side work is done. Set scenario.storage_architecture to hybrid (S2D plus the SAN) or san.") }
        if (-not $Spec.San.Type) { & $add (New-AzlPlanItem $n 'Mpio' 'SAN type' 'not set' 'fibre_channel or iscsi' Blocked "The file declares a SAN ($($Spec.San.DeclaredBy)) but not whether it is Fibre Channel or iSCSI. Set storage.san.type: it selects the host-side steps (FC: MSDSM hardware ID, policy, MPIO settings, WWPNs; iSCSI: also the MSiSCSI service, auto-claim, portals and sessions).") }
        if (-not $sanState) { & $add (New-AzlPlanItem $n 'Mpio' 'state' 'unreadable' 'readable' Info (Get-AzlProp $State 'err.san' '')) }
        else {
            $featureOn = [string]$sanState.feature -eq 'Enabled'
            & $add (New-AzlPlanItem $n 'Mpio' 'MultipathIO feature' $sanState.feature 'Enabled' $(if ($featureOn) { 'Ok' } else { 'Blocked' }) $(if (-not $featureOn) { "This toolkit does not install Windows features; Azure Local 2604 and later enable Multipath I/O by default (Learn: https://learn.microsoft.com/azure/azure-local/deploy/enable-external-storage, step 1.1); the node's OS image or the Microsoft deployment must provide it." } else { '' }))
            if (-not $featureOn) { & $add (New-AzlPlanItem $n 'Mpio' 'MSDSM' 'unknown' 'registered' Skipped 'Checked once Multipath I/O is enabled on the node.') }
            elseif (-not $Spec.San.Vendor) { & $add (New-AzlPlanItem $n 'Mpio' 'MSDSM vendor' 'not in the file' 'storage.san.array.vendor and model' Blocked 'MPIO claims the array''s LUNs only when its vendor and product ID are registered with MSDSM, and the file does not name the array. Set storage.san.array.vendor and storage.san.array.model (Learn: enable-external-storage, step 2.2); the target WWPNs are not needed for this.') }
            elseif ($Spec.San.Msdsm) {
                foreach ($hw in $Spec.San.Msdsm.Hardware) {
                    $key = "$($hw.vendorId)|$($hw.productId)"
                    $have = @($sanState.hw | Where-Object { $_ -ieq $key }).Count -gt 0
                    $apply = @{ id = "Mpio/hw-$($hw.productId)"; kind = 'msdsm-hw'; vendor = $hw.vendorId; product = $hw.productId }
                    if ($hw.PSObject.Properties['mpclaim']) { $apply.mpclaim = $hw.mpclaim }
                    & $add (New-AzlPlanItem $n 'Mpio' "MSDSM $key" $(if ($have) { 'registered' } else { 'absent' }) 'registered' $(if ($have) { 'Ok' } else { 'Change' }) $(if (-not $have) { 'Needs a restart before MPIO claims the LUNs.' } else { '' }) $(if (-not $have) { $apply }))
                }
                # Registering the hardware ID with MSDSM is NOT enough (proven in a lab: Azure Local already ships PURE|FlashArray registered in MSDSM, yet eight FC disks, two LUNs
                # over four paths, stayed separate). MPIO claims a device only when it is in its own list, HKLM\SYSTEM\CurrentControlSet\Control\MPDEV\MPIOSupportedDeviceList, which
                # `mpclaim -n -i -d "<vendor padded to 8><product padded to 16>"` writes; Get-MPIOAvailableHW shows IsMultipathed False before it. A restart makes MPIO use it.
                if ($sanState.PSObject.Properties['mpdev'] -and [bool](Get-AzlProp $sanState 'mpdevRead' $true)) {
                    $availHw = @(Get-AzlProp $sanState 'avail' @() | Where-Object { $_ })
                    foreach ($hw in $Spec.San.Msdsm.Hardware) {
                        $key = "$($hw.vendorId)|$($hw.productId)"
                        $inList = @($sanState.mpdev | Where-Object { $_ -ieq $key }).Count -gt 0
                        $seenHw = @($availHw | Where-Object { "$($_.vendor)|$($_.product)" -ieq $key }) | Select-Object -First 1
                        $multipathed = [bool]($seenHw -and [bool](Get-AzlProp $seenHw 'multipathed' $false))
                        $claimed = $inList -or $multipathed
                        $current = if ($claimed) { 'claimed by MPIO' } else { "not in MPIOSupportedDeviceList$(if ($seenHw) { '; Get-MPIOAvailableHW: IsMultipathed False' } else { '; not listed by Get-MPIOAvailableHW (no LUN presented yet)' })" }
                        & $add (New-AzlPlanItem $n 'Mpio' "MPIO claims $key" $current 'in MPIOSupportedDeviceList' $(if ($claimed) { 'Ok' } else { 'Change' }) $(if (-not $claimed) { 'mpclaim -n -i -d adds the device to MPIO''s list; the node restarts so MPIO claims the paths.' } else { '' }) $(if (-not $claimed) { @{ id = "Mpio/claim-$($hw.productId)"; kind = 'mpio-claim'; vendor = $hw.vendorId; product = $hw.productId } }))
                    }
                }
                # Learn step 2.2, Everpure (Pure): the generic wildcard entry is removed so MSDSM does not claim devices that are not the array's.
                if ($Spec.San.Msdsm.RemoveGenericEntry) {
                    $generic = @($sanState.hw | Where-Object { $_ -ieq 'Vendor*|Product*' }).Count -gt 0
                    & $add (New-AzlPlanItem $n 'Mpio' 'MSDSM generic entry Vendor*|Product*' $(if ($generic) { 'present' } else { 'removed' }) 'removed' $(if ($generic) { 'Change' } else { 'Ok' }) $(if ($generic) { 'Learn step 2.2 for this array: Remove-MSDSMSupportedHW -VendorId ''Vendor*'' -ProductId ''Product*''. Needs a restart.' } else { '' }) $(if ($generic) { @{ id = 'Mpio/hw-generic'; kind = 'msdsm-hw-remove'; vendor = 'Vendor*'; product = 'Product*' } }))
                }
                $lbWant = $Spec.San.Msdsm.LoadBalancePolicy
                $lbOk = [string]$sanState.lb -ieq $lbWant
                & $add (New-AzlPlanItem $n 'Mpio' 'load balance policy' $sanState.lb $lbWant $(if ($lbOk) { 'Ok' } else { 'Change' }) '' $(if (-not $lbOk) { @{ id = 'Mpio/lb'; kind = 'msdsm-lb'; policy = $lbWant } }))
                $candidates = @{ RetryCount = @('RetryCount'); CustomPathRecovery = @('UseCustomPathRecoveryTime', 'CustomPathRecovery'); PathRecoveryInterval = @('CustomPathRecoveryTime', 'PathRecoveryInterval'); DiskTimeout = @('DiskTimeoutValue', 'DiskTimeout'); PDORemovePeriod = @('PDORemovePeriod'); PathVerificationState = @('PathVerificationState') }
                $differ = [ordered]@{}
                foreach ($prop in $Spec.San.Msdsm.MpioSettings.PSObject.Properties) {
                    $names = $candidates[$prop.Name]
                    $current = $null
                    foreach ($c in $names) { if ($sanState.set.PSObject.Properties[$c]) { $current = [string]$sanState.set.PSObject.Properties[$c].Value; break } }
                    if ($null -eq $current) { & $add (New-AzlPlanItem $n 'Mpio' "MPIO $($prop.Name)" 'not readable' ([string]$prop.Value) Info 'The node didn''t report this MPIO setting.'); continue }
                    if ($current -ine [string]$prop.Value) { $differ[$prop.Name] = $prop.Value; & $add (New-AzlPlanItem $n 'Mpio' "MPIO $($prop.Name)" $current ([string]$prop.Value) Change $(if ($differ.Count -gt 1) { 'Set together with the other MPIO settings.' })) }
                    else { & $add (New-AzlPlanItem $n 'Mpio' "MPIO $($prop.Name)" $current ([string]$prop.Value) Ok) }
                }
                if ($differ.Count) {
                    $first = $items | Where-Object { $_.Step -eq 'Mpio' -and $_.Action -eq 'Change' -and $_.Item -like 'MPIO *' } | Select-Object -First 1
                    $first.Apply = @{ id = 'Mpio/settings'; kind = 'mpio-setting'; settings = $differ }
                }
            }
            else { & $add (New-AzlPlanItem $n 'Mpio' 'MSDSM vendor' "$($Spec.San.Vendor) $($Spec.San.Model)" 'a row in config/san/msdsm-vendors.json' Info 'No MSDSM hardware ID is known for this array; add it to config/san/msdsm-vendors.json (Learn: enable-external-storage, step 2).') }
            # Microsoft Learn, Install the Azure Local operating system for disaggregated deployments, Connect to SAN: starting with Azure Local 2610 the deployment configures iSCSI, and the
            # machines must not have it enabled by hand before the deployment; for earlier releases the steps are done by hand. That is the SAN-only design (storage_architecture san). A hybrid
            # design attaches the SAN after the deployment (Learn: Connect an external storage array to Azure Local); Learn says nothing against iSCSI sessions before it, so that is left as it was.
            $iscsiByDeployment = ($Spec.San.Type -eq 'iscsi' -and $Spec.San.Architecture -eq 'san' -and $Spec.San.ReleaseTrain -ge 2610)
            $iscsiReleaseUnknown = ($Spec.San.Type -eq 'iscsi' -and $Spec.San.Architecture -eq 'san' -and $Spec.San.ReleaseTrain -eq 0)
            if ($iscsiByDeployment) {
                & $add (New-AzlPlanItem $n 'Mpio' 'iSCSI before the deployment' 'not enabled here' 'left to the deployment' Skipped "Azure Local $($Spec.San.ReleaseTrain) (solution $($Spec.San.SolutionVersion)): the deployment configures iSCSI for a SAN-only design (template create-cluster-san-iscsi), and Microsoft Learn says not to enable iSCSI on the machines before it. The MSiSCSI service, MSDSM auto-claim for iSCSI, target portals and sessions are not made. storage.san.iscsi and nodes[].san.initiator_iqn go to the deployment through the ARM parameters.")
            }
            elseif ($iscsiReleaseUnknown) {
                & $add (New-AzlPlanItem $n 'Mpio' 'iSCSI before the deployment' 'Azure Local release unknown' 'known release' Blocked "A SAN-only iSCSI design: Microsoft Learn says to enable iSCSI by hand before the deployment up to the release before 2610, and not to from 2610 (the deployment does it). The release is not known, so iSCSI is not touched. Set deployment.solution_version (for example 12.2611.1004.9) or give the ZTP handoff.")
            }
            elseif ($Spec.San.Type -eq 'iscsi') {
                $svcOk = [string]$sanState.iscsiSvc -eq 'Running/Automatic'
                & $add (New-AzlPlanItem $n 'Mpio' 'MSiSCSI service' $sanState.iscsiSvc 'Running/Automatic' $(if ($svcOk) { 'Ok' } else { 'Change' }) '' $(if (-not $svcOk) { @{ id = 'Mpio/iscsi-service'; kind = 'iscsi-service' } }))
                $claimOk = [string]$sanState.iscsiClaim -eq 'True'
                & $add (New-AzlPlanItem $n 'Mpio' 'iSCSI auto-claim' $sanState.iscsiClaim 'True' $(if ($claimOk) { 'Ok' } else { 'Change' }) 'Restart the node if LUNs are already visible.' $(if (-not $claimOk) { @{ id = 'Mpio/iscsi-claim'; kind = 'iscsi-claim'; restart = ($sanDisks.Count -gt 0) } }))
                # Learn step 3: the iSCSI ports are dedicated physical ports OUTSIDE Network ATC, each with a static address and no default gateway; the frame size and the VLAN when the file says
                # (storage.san.iscsi.jumbo_packet, the port's or the network's vlan_id); a persistent /32 route to every target portal of the port's path; QoS only when the file asks (storage.san.iscsi.qos).
                $intentAdapters = @(Get-AzlProp $sanState 'intentAdapters' @() | Where-Object { $_ })
                $intentsRead = [bool](Get-AzlProp $sanState 'intentsRead' $false)
                foreach ($ini in @($Spec.San.IscsiPorts)) {
                    $label = "iSCSI port $($ini.Name) ($($ini.Role))"
                    $net = @($Spec.San.IscsiNetworks | Where-Object { $_.Fabric -eq $ini.Fabric }) | Select-Object -First 1
                    $nic = @($nics | Where-Object { $_.mac -eq $ini.Mac }) | Select-Object -First 1
                    if (-not $nic) { & $add (New-AzlPlanItem $n 'Mpio' $label 'no port has the MAC' "a port with MAC $($ini.Mac)" Blocked 'No adapter on the node has the MAC of this iSCSI port in the file.'); continue }
                    if (-not $intentsRead) { & $add (New-AzlPlanItem $n 'Mpio' "$label outside Network ATC" 'the intents could not be read' 'outside every intent' Blocked 'Get-NetIntent did not answer, so it is not known whether this port is in a Network ATC intent; the port is not changed. Read the node again.'); continue }
                    if ($intentsRead -and @($intentAdapters | Where-Object { $_ -ieq [string]$nic.n }).Count) { & $add (New-AzlPlanItem $n 'Mpio' "$label outside Network ATC" "in a Network ATC intent ($($nic.n))" 'outside every intent' Blocked 'Learn step 3.1: keep the iSCSI NICs outside Network ATC and configure them by hand. Remove the adapter from its intent (Remove-NetIntent, or Set-NetIntent without it) yourself: the toolkit does not change a Network ATC intent of a deployed instance.'); continue }
                    $prefix = $(if ($null -ne $ini.Prefix) { [int]$ini.Prefix } elseif ($net -and $net.Subnet -match '/(\d+)$') { [int]$Matches[1] } else { $null })
                    if (-not $ini.Ip -or $null -eq $prefix) { & $add (New-AzlPlanItem $n 'Mpio' "$label address" 'not in the file' 'ip_address and prefix_length' Info "The port has no address or no prefix in the file (nodes[].network_adapters ip_address and prefix_length; the prefix may come from storage.san.iscsi.networks[].subnet), so its address is left as it is."); continue }
                    $want = "$($ini.Ip)/$prefix"
                    $addressOk = (@($nic.ips | Where-Object { $_ -eq "$want/Manual" }).Count -gt 0) -and -not @($nic.gw).Count
                    & $add (New-AzlPlanItem $n 'Mpio' "$label address" (@($nic.ips) -join ',') "static $want, no gateway" $(if ($addressOk) { 'Ok' } else { 'Change' }) 'Learn step 3.2: a static address on the storage subnet, no default gateway.' $(if (-not $addressOk) { @{ id = "Mpio/iscsi-nic-$($ini.Mac)"; kind = 'iscsi-nic'; mac = $ini.Mac; ip = $ini.Ip; prefix = $prefix } }))
                    if ($null -ne $Spec.San.IscsiJumbo) {
                        $mtuHave = $(if ($null -ne (Get-AzlProp $nic 'mtu')) { [string]$nic.mtu } else { '' })
                        if (-not $mtuHave) { & $add (New-AzlPlanItem $n 'Mpio' "$label frame size" 'not readable' ([string]$Spec.San.IscsiJumbo) Info 'The driver did not report the JumboPacket property; set it by hand (Learn step 3.3).') }
                        else { & $add (New-AzlPlanItem $n 'Mpio' "$label frame size (JumboPacket)" $mtuHave ([string]$Spec.San.IscsiJumbo) $(if ($mtuHave -eq [string]$Spec.San.IscsiJumbo) { 'Ok' } else { 'Change' }) 'Learn step 3.3: the same frame size on the whole iSCSI path. The adapter restarts for a moment.' $(if ($mtuHave -ne [string]$Spec.San.IscsiJumbo) { @{ id = "Mpio/iscsi-mtu-$($ini.Mac)"; kind = 'iscsi-mtu'; mac = $ini.Mac; mtu = [int]$Spec.San.IscsiJumbo } })) }
                    }
                    $vlanWant = $null
                    if ($ini.VlanMode -eq 'access') { $vlanWant = 0 } elseif ($null -ne $ini.VlanId) { $vlanWant = [int]$ini.VlanId } elseif ($net -and $null -ne $net.VlanId) { $vlanWant = [int]$net.VlanId }
                    if ($null -ne $vlanWant) {
                        if ($null -eq (Get-AzlProp $nic 'vlan')) { & $add (New-AzlPlanItem $n 'Mpio' "$label VLAN" 'not readable' ([string]$vlanWant) Info 'The driver did not report a VLAN ID for this port; set it by hand (Learn step 3.3) when the switch port is a trunk.') }
                        else { & $add (New-AzlPlanItem $n 'Mpio' "$label VLAN" ([string]$nic.vlan) ([string]$vlanWant) $(if ([int]$nic.vlan -eq $vlanWant) { 'Ok' } else { 'Change' }) 'Learn step 3.3: the host tags the VLAN only when the switch port is a trunk (0 means untagged). The link goes down for a moment.' $(if ([int]$nic.vlan -ne $vlanWant) { @{ id = "Mpio/iscsi-vlan-$($ini.Mac)"; kind = 'iscsi-vlan'; mac = $ini.Mac; vlan = $vlanWant } })) }
                    }
                    # Learn step 3.4: a persistent /32 route for every target portal of this port's path, next hop the router of that iSCSI network (storage.san.iscsi.networks[].next_hop); the template of Microsoft sends each portal to itself when the file names none.
                    $routesHave = @(Get-AzlProp $nic 'routes' @() | Where-Object { $_ })
                    foreach ($t in @($Spec.San.IscsiTargets | Where-Object { $_.Iqn })) {
                        if ($t.Fabric -and $ini.Fabric -ne $t.Fabric) { continue }
                        foreach ($rawPortal in $t.Portals) {
                            $portalIp = ($rawPortal -split ':', 2)[0]
                            $hop = $(if ($net -and $net.NextHop) { $net.NextHop } else { $portalIp })
                            $routeOk = @($routesHave | Where-Object { [string]$_ -eq "$portalIp/32|$hop" }).Count -gt 0
                            & $add (New-AzlPlanItem $n 'Mpio' "$label route $portalIp/32" $(if ($routeOk) { "via $hop" } else { 'absent' }) "persistent route via $hop" $(if ($routeOk) { 'Ok' } else { 'Change' }) '' $(if (-not $routeOk) { @{ id = "Mpio/iscsi-route-$($ini.Mac)-$portalIp"; kind = 'iscsi-route'; mac = $ini.Mac; portal = $portalIp; nexthop = $hop } }))
                        }
                    }
                }
                # Learn step 3.5, optional and only when iSCSI shares Ethernet infrastructure with other traffic: the three QoS policies. Opt-in with storage.san.iscsi.qos.enabled (default false).
                if ($Spec.San.IscsiQos.Enabled) {
                    $qosHave = @(Get-AzlProp $sanState 'qos' @() | Where-Object { $_ })
                    foreach ($policy in @('iSCSI', 'CSV-LiveMigration', 'ClusterHeartbeat')) {
                        $priority = switch ($policy) { 'iSCSI' { [int]$Spec.San.IscsiQos.Priority } 'CSV-LiveMigration' { 3 } default { 7 } }
                        $has = @($qosHave | Where-Object { $_ -ieq $policy }).Count -gt 0
                        & $add (New-AzlPlanItem $n 'Mpio' "QoS policy $policy" $(if ($has) { 'present' } else { 'absent' }) "priority $priority" $(if ($has) { 'Ok' } else { 'Change' }) 'Learn step 3.5 (storage.san.iscsi.qos.enabled).' $(if (-not $has) { @{ id = "Mpio/iscsi-qos-$policy"; kind = 'iscsi-qos'; policy = $policy; priority = $priority } }))
                    }
                }
                # Learn step 5: a target portal and a persistent, multipath session from every iSCSI initiator port to every portal of every target (fabric A with iscsi:a, B with iscsi:b).
                $targets = @($Spec.San.IscsiTargets | Where-Object { $_.Iqn })
                if (-not $targets.Count) { & $add (New-AzlPlanItem $n 'Mpio' 'iSCSI targets' 'none in the file' 'storage.san.iscsi.targets' Info 'Portals and sessions are not made: list the array''s targets (iqn and portals) in storage.san.iscsi.targets and the OS configuration connects the node (Learn step 5).') }
                elseif (-not @($Spec.San.IscsiPorts).Count) { & $add (New-AzlPlanItem $n 'Mpio' 'iSCSI initiator ports' 'none in the file' 'a port with role iscsi:a or iscsi:b' Info 'Portals and sessions are not made: the node''s iSCSI ports (nodes[].network_adapters with role iscsi:a / iscsi:b and their addresses) say where each session starts.') }
                else {
                    $portalsHave = @(Get-AzlProp $sanState 'portals' @() | Where-Object { $_ })
                    $sessionsHave = @(Get-AzlProp $sanState 'sessions' @() | Where-Object { $_ })
                    foreach ($t in $targets) {
                        foreach ($rawPortal in $t.Portals) {
                            $ip, $tcp = $rawPortal -split ':', 2
                            $tcpPort = if ($tcp) { [int]$tcp } else { 3260 }
                            foreach ($ini in $Spec.San.IscsiPorts) {
                                if ($t.Fabric -and $ini.Fabric -ne $t.Fabric) { continue }
                                if (-not $ini.Ip) { & $add (New-AzlPlanItem $n 'Mpio' "iSCSI port $($ini.Name)" 'no address in the file' 'an ip_address' Info "No session is made from $($ini.Name) (role $($ini.Role)) to $rawPortal because the port has no address in the file."); continue }
                                $havePortal = @($portalsHave | Where-Object { [string]$_.addr -eq $ip -and [string]$_.init -eq $ini.Ip }).Count -gt 0
                                & $add (New-AzlPlanItem $n 'Mpio' "iSCSI portal $ip via $($ini.Ip)" $(if ($havePortal) { 'registered' } else { 'absent' }) 'registered' $(if ($havePortal) { 'Ok' } else { 'Change' }) '' $(if (-not $havePortal) { @{ id = "Mpio/iscsi-portal-$ip-$($ini.Ip)"; kind = 'iscsi-portal'; portal = $ip; port = $tcpPort; initiator = $ini.Ip } }))
                                if ($Spec.San.IscsiChap) { continue }
                                $session = @($sessionsHave | Where-Object { [string]$_.iqn -ieq $t.Iqn -and [string]$_.portal -eq $ip -and [string]$_.init -eq $ini.Ip }) | Select-Object -First 1
                                if ($session -and [bool](Get-AzlProp $session 'persistent' $false) -and [bool](Get-AzlProp $session 'mpio' $false)) { & $add (New-AzlPlanItem $n 'Mpio' "iSCSI session $($t.Iqn) $ip via $($ini.Ip)" 'connected, persistent, multipath' 'connected, persistent, multipath' Ok) }
                                elseif ($session) { & $add (New-AzlPlanItem $n 'Mpio' "iSCSI session $($t.Iqn) $ip via $($ini.Ip)" 'connected, not persistent or not multipath' 'connected, persistent, multipath' Info 'Disconnect the session (Disconnect-IscsiTarget) so it is made again with persistence and multipath; the OS configuration does not drop a live session.') }
                                else { & $add (New-AzlPlanItem $n 'Mpio' "iSCSI session $($t.Iqn) $ip via $($ini.Ip)" 'absent' 'connected, persistent, multipath' Change '' @{ id = "Mpio/iscsi-session-$($t.Iqn)-$ip-$($ini.Ip)"; kind = 'iscsi-session'; iqn = $t.Iqn; portal = $ip; port = $tcpPort; initiator = $ini.Ip }) }
                            }
                        }
                    }
                    if ($Spec.San.IscsiChap) { & $add (New-AzlPlanItem $n 'Mpio' 'iSCSI sessions' 'CHAP is enabled in the file' 'sessions made' Info 'The portals are made. CHAP sessions need the secret from Key Vault and are not made by this step: connect them with Connect-IscsiTarget -AuthenticationType ONEWAYCHAP.') }
                }
            }
            # Learn step 6: a restart applies the MPIO changes. When the vendor ID is registered, nothing else is waiting for a restart and the LUN paths are still separate disks, the node restarts once so MPIO claims them.
            if ($featureOn -and $Spec.San.Msdsm) {
                $restartComing = @($items | Where-Object { $_.Step -eq 'Mpio' -and $_.Action -eq 'Change' -and $_.Apply -and $_.Apply.kind -in 'msdsm-hw', 'mpio-claim', 'msdsm-hw-remove', 'iscsi-claim' }).Count -gt 0
                if ($sanDuplicate.Count -and $restartComing) { & $add (New-AzlPlanItem $n 'Mpio' 'MPIO claims the LUN paths' (Format-AzlSanDuplicate -Duplicate $sanDuplicate -DiskCount $sanDisks.Count) 'each LUN seen once' Info 'The restart that follows the changes above lets MPIO claim the paths.') }
                elseif ($sanDuplicate.Count) { & $add (New-AzlPlanItem $n 'Mpio' 'MPIO claims the LUN paths' (Format-AzlSanDuplicate -Duplicate $sanDuplicate -DiskCount $sanDisks.Count) 'each LUN seen once' Change 'MPIO is set up but the paths are still separate disks (the claim happens at a restart). The node restarts once so MPIO claims them.' @{ id = 'Mpio/claim-restart'; kind = 'mpio-claim-restart' }) }
                elseif ($sanDisks.Count) { & $add (New-AzlPlanItem $n 'Mpio' 'MPIO claims the LUN paths' "$($sanDisks.Count) LUN(s), each seen once" 'each LUN seen once' Ok) }
            }
        }
    }

    # ---- SAN: what the node sees (read only; nothing here changes the node). With a SAN declared: the initiator ports, each LUN once, the infrastructure LUNs. Without one: a finding when the node sees SAN LUNs anyway.
    if ('SanVerify' -in $Step -and $sanState -and $Spec.San) {
        if ($Spec.San.Type -ne 'iscsi') {
            $found = @($sanState.fc | Where-Object { $_ } | ForEach-Object { $_.wwpn })
            $expected = @($Spec.San.ExpectedWwpn)
            if (-not $expected.Count) { & $add (New-AzlPlanItem $n 'SanVerify' 'FC initiator ports' ($found -join ', ') 'nodes[].san.hbas' Info 'The file lists no WWPN for this node. Give these to the fabric administrator for zoning, and record them in nodes[].san.') }
            else {
                foreach ($w in $expected) {
                    $seen = $found -contains $w
                    & $add (New-AzlPlanItem $n 'SanVerify' "WWPN $w" $(if ($seen) { 'seen' } else { 'not seen' }) 'seen' $(if ($seen) { 'Ok' } else { 'Blocked' }) $(if (-not $seen) { 'No FC initiator port reports this WWPN: HBA driver missing, the port is down, or the file is wrong.' } else { '' }))
                }
                foreach ($w in $found | Where-Object { $_ -notin $expected }) { & $add (New-AzlPlanItem $n 'SanVerify' "WWPN $w" 'seen' 'not in the file' Info 'Add it to nodes[].san.hbas[].ports.') }
            }
        }
        else {
            $iqn = @(Get-AzlProp $sanState 'iqn' @() | Where-Object { $_ })
            if (-not $Spec.San.InitiatorIqn) { & $add (New-AzlPlanItem $n 'SanVerify' 'iSCSI initiator IQN' ($iqn -join ', ') 'nodes[].san.initiator_iqn' Info 'The file lists no initiator IQN for this node. Give it to the storage administrator for LUN masking (Learn step 1.4), and record it in nodes[].san.initiator_iqn.') }
            elseif (@($iqn | Where-Object { $_ -ieq $Spec.San.InitiatorIqn }).Count) { & $add (New-AzlPlanItem $n 'SanVerify' 'iSCSI initiator IQN' $Spec.San.InitiatorIqn $Spec.San.InitiatorIqn Ok) }
            else { & $add (New-AzlPlanItem $n 'SanVerify' 'iSCSI initiator IQN' ($iqn -join ', ') $Spec.San.InitiatorIqn Info 'The node''s initiator name differs from nodes[].san.initiator_iqn; LUN masking on the array uses the name the node reports.') }
        }
        # Learn step 7: every LUN once (compare by UniqueId). A LUN seen more than once is MPIO that has not claimed the paths; Azure's Test-Cluster then fails ('two disks that cannot be distinguished').
        if ($sanDuplicate.Count) {
            $claimComing = @($items | Where-Object { $_.Step -eq 'Mpio' -and $_.Action -eq 'Change' }).Count -gt 0
            & $add (New-AzlPlanItem $n 'SanVerify' 'each LUN seen once (by UniqueId)' (Format-AzlSanDuplicate -Duplicate $sanDuplicate -DiskCount $sanDisks.Count) 'each LUN once, claimed by MPIO' $(if ($claimComing) { 'Info' } else { 'Blocked' }) $(if ($claimComing) { 'The Mpio step changes MPIO above and restarts the node; the next read checks again.' } else { 'MPIO has not claimed the paths: the array must be in MPIO''s own list (mpclaim -n -i -d "<vendor><product>"; Get-MPIOAvailableHW shows IsMultipathed False and mpclaim -s -d lists no MPIO disk for it), and the node must restart after that so MPIO claims the paths.' }))
        }
        elseif ($sanDisks.Count) { & $add (New-AzlPlanItem $n 'SanVerify' 'each LUN seen once (by UniqueId)' "$($sanDisks.Count) LUN(s), each once" 'each LUN once' Ok) }
        # mpclaim -s -d (MPIO_DISK_INFO) must list each LUN seen once: a disk with no MPIO path is a LUN MPIO does not manage.
        if (-not $sanDuplicate.Count -and $sanDisks.Count -and [bool](Get-AzlProp $sanState 'mpioRead' $false)) {
            $notListed = @($sanDisks | Where-Object { [int](Get-AzlProp $_ 'paths' 0) -lt 1 })
            if ($notListed.Count) {
                $pending = @($items | Where-Object { $_.Step -eq 'Mpio' -and $_.Action -eq 'Change' }).Count -gt 0
                & $add (New-AzlPlanItem $n 'SanVerify' 'mpclaim -s -d lists every LUN' "$($notListed.Count) of $($sanDisks.Count) disk(s) have no MPIO path: #$(@($notListed | ForEach-Object { $_.n }) -join ', #')" 'every LUN is an MPIO disk with 2 or more paths' $(if ($pending) { 'Info' } else { 'Blocked' }) 'MPIO does not manage these disks: add the array to MPIO''s list (mpclaim -n -i -d) and restart the node.')
            }
            else { & $add (New-AzlPlanItem $n 'SanVerify' 'mpclaim -s -d lists every LUN' "$($sanDisks.Count) MPIO disk(s), $(@($sanDisks | ForEach-Object { [int](Get-AzlProp $_ 'paths' 0) } | Sort-Object -Unique) -join '/') path(s) each" 'every LUN is an MPIO disk' Ok) }
        }
        elseif ($Spec.San.Architecture -eq 'hybrid') { & $add (New-AzlPlanItem $n 'SanVerify' 'SAN LUNs' 'none visible yet' 'visible after zoning and LUN masking' Info 'Expected before the Azure Local deployment: the array''s LUNs appear once the fabric is zoned and the LUNs are mapped to this node.') }
        # Microsoft Learn: for FC, the HBA WWNs are not zoned until after the Azure Local deployment, so the LUNs are not seen during it.
        $fcSeen = @($sanDisks | Where-Object { [string](Get-AzlProp $_ 'bus' '') -eq 'Fibre Channel' })
        if ($Spec.San.Type -eq 'fibre_channel' -and $Spec.San.Architecture -eq 'hybrid' -and $fcSeen.Count -and -not [bool](Get-AzlProp $State 'stor.cluster.deployed' $false)) {
            & $add (New-AzlPlanItem $n 'SanVerify' 'Important: to avoid deployment confusion for FC LUNs, don''t zone in FC HBA WWNs until after the Azure Local deployment' "$($fcSeen.Count) Fibre Channel disk(s) are visible before the deployment: $(@($fcSeen | Select-Object -First 8 | ForEach-Object { "#$($_.n) serial $($_.sn) UniqueId $($_.uid)" }) -join '; ')" 'no FC LUN visible until the deployment is done' Info 'Microsoft Learn, Connect an external storage array to Azure Local, Fibre Channel prerequisites. Unzone the HBA WWNs (or unmap the LUNs from this node) until the deployment has finished, then zone and run the OS configuration again.')
        }
        if ($Spec.San.CheckLuns) {
            $disks = $sanDisks
            foreach ($lun in @(@{ Name = 'infrastructure volume'; Id = $Spec.San.InfraLunId; MinGb = 250 }, @{ Name = 'performance history volume'; Id = $Spec.San.PerfLunId; MinGb = 20 })) {
                if (-not $lun.Id) { continue }
                $disk = $disks | Where-Object { [string]$_.lun -eq $lun.Id -or $_.sn -ieq $lun.Id -or $_.uid -ieq $lun.Id } | Select-Object -First 1
                if (-not $disk) { & $add (New-AzlPlanItem $n 'SanVerify' "$($lun.Name) (LUN $($lun.Id))" 'not visible' "visible, RAW, >= $($lun.MinGb) GB" Blocked 'Zone this node''s WWPNs to the array and present the LUN to it (FC zoning and LUN masking are done on the fabric and the array, not here).'); continue }
                $bad = @()
                if ($disk.gb -lt $lun.MinGb) { $bad += "$($disk.gb) GB < $($lun.MinGb) GB" }
                if ($disk.ps -ne 'RAW') { $bad += "partition style $($disk.ps), must stay RAW until the deployment" }
                $note = "UniqueId $($disk.uid), serial $($disk.sn), $($disk.paths) path(s)"
                if ($disk.paths -lt 2) { $note += '; fewer than 2 MPIO paths' }
                & $add (New-AzlPlanItem $n 'SanVerify' "$($lun.Name) (LUN $($lun.Id))" "disk $($disk.n) $($disk.gb) GB $($disk.ps)" "RAW, >= $($lun.MinGb) GB" $(if ($bad) { 'Blocked' } else { 'Ok' }) $(if ($bad) { ($bad -join '; ') + '. ' + $note } else { $note }))
            }
        }
    }
    elseif ('SanVerify' -in $Step -and $Spec.San -and -not $sanState) { & $add (New-AzlPlanItem $n 'SanVerify' 'SAN state' 'unreadable' 'readable' Info (Get-AzlProp $State 'err.san' '')) }
    elseif ('SanVerify' -in $Step -and -not $Spec.San -and $sanDisks.Count) {
        # No SAN in the file, yet the node sees Fibre Channel or iSCSI disks (read only). A LUN seen more than once is multipath that nothing claimed: that is the failure that stops Azure's Test-Cluster.
        $finding = 'SAN LUNs are visible but the file declares no SAN (storage.san / scenario.storage_architecture)'
        $evidence = "$($sanDisks.Count) FC/iSCSI disk(s): $(@($sanDisks | Select-Object -First 8 | ForEach-Object { "#$($_.n) $($_.bus) serial $($_.sn) UniqueId $($_.uid) $($_.gb) GB $($_.st)" }) -join '; ')"
        if ($sanDuplicate.Count) { $evidence = (Format-AzlSanDuplicate -Duplicate $sanDuplicate -DiskCount $sanDisks.Count) + ". MPIO has not claimed the paths. " + $evidence }
        $fix = 'Declare the SAN in the file: scenario.storage_architecture hybrid (S2D plus the SAN) or san, and storage.san.type fibre_channel or iscsi with storage.san.array vendor and model. The OS configuration then registers the array with MSDSM and restarts the node so MPIO claims the paths. If no SAN is meant for this cluster, unzone or unmap these LUNs from the node.'
        & $add (New-AzlPlanItem $n 'SanVerify' $finding $evidence 'declare the SAN in the file, or remove the LUNs from this node' $(if ($sanDuplicate.Count) { 'Blocked' } else { 'Info' }) $fix)
    }

    # ---- storage left over from an earlier deployment
    if ('ClearStorage' -in $Step) {
        $s = Get-AzlProp $State 'stor'
        if ($s) {
            $dirtyDisks = @(Get-AzlProp $s 'dirty' @() | Where-Object { $_ } | ForEach-Object { ConvertTo-AzlWipeDisk -Entry $_ })
            $dirty = [int]$s.pools -gt 0 -or [int]$s.vdisks -gt 0 -or $dirtyDisks.Count -gt 0
            $current = if ($dirty) { "$($s.pools) pool(s), $($s.vdisks) virtual disk(s), disks: $(@($dirtyDisks | ForEach-Object { Format-AzlWipeDisk -Disk $_ }) -join '; ')" } else { 'clean' }
            if (-not $dirty) { & $add (New-AzlPlanItem $n 'ClearStorage' 'local storage' $current 'clean' Ok) }
            elseif ($ClearStorage) {
                # Three things must hold before a wipe is a Change: the node says whether it belongs to a cluster (and, if it does, this run was told to wipe it anyway),
                # every disk can be named, and, when the caller approved a list, every disk is on it. Otherwise it is Blocked, with the reason.
                $cluster = Get-AzlProp $s 'cluster'
                $deployed = [bool](Get-AzlProp $cluster 'deployed' $false)
                $why = (@(Get-AzlProp $cluster 'why' @()) | ForEach-Object { [string]$_ }) -join '; '
                $ids = @($dirtyDisks | Where-Object { $_.id } | ForEach-Object { $_.id })
                $nameless = @($dirtyDisks | Where-Object { -not $_.id })
                $unapproved = @(if ($PSBoundParameters.ContainsKey('ApprovedWipeId')) { $ids | Where-Object { $_ -notin @($ApprovedWipeId) } })
                $reason = ''
                if ($null -eq $cluster) { $reason = 'The node did not report whether it belongs to a cluster, so nothing is wiped. Read the node again with the current toolkit.' }
                elseif ($deployed -and -not $ConfirmWipeDeployedCluster) { $reason = "REFUSED: this node belongs to a deployed cluster ($why). Nothing is wiped. To wipe it anyway, run with -ConfirmWipeDeployedCluster: a one-shot flag of that run, never read from a file or from os_configuration.clear_storage." }
                elseif ($nameless.Count) { $reason = "$($nameless.Count) leftover disk(s) report neither a serial number nor a unique id, so they can't be named in the wipe list and are not wiped." }
                elseif ($unapproved.Count) { $reason = "Not on the approved wipe list: $($unapproved -join ', '). Nothing is wiped; plan again and approve the new list." }
                if ($reason) { & $add (New-AzlPlanItem $n 'ClearStorage' 'local storage' $current 'clean' Blocked $reason) }
                else {
                    $note = 'DESTROYS the data on these local disks. SAN LUNs, USB and boot disks are never touched.'
                    if ($deployed) { $note = "DEPLOYED CLUSTER ($why): wiped because -ConfirmWipeDeployedCluster was given for this run. $note" }
                    & $add (New-AzlPlanItem $n 'ClearStorage' 'local storage' $current 'clean' Change $note @{ id = 'ClearStorage/local'; kind = 'storage-clear'; serials = @($ids); confirmDeployedCluster = ($deployed -and $ConfirmWipeDeployedCluster.IsPresent) })
                }
            }
            else { & $add (New-AzlPlanItem $n 'ClearStorage' 'local storage' $current 'clean' $(if ($Spec.Architecture -eq 'san') { 'Info' } else { 'Blocked' }) 'Left over from an earlier deployment; Validate rejects disks that are not clean. Run with -ClearStorage to wipe them (destroys data).') }
        }
    }

    # ---- the SBE package, last (see $script:AllSteps)
    foreach ($i in $sbeItems) { & $add $i }

    # ---- build
    $installed = $Spec.Handoff.InstalledBuild
    if ($installed -and $Spec.ExpectedBuild -and $Spec.ExpectedBuild -notin 'latest', 'latest-preview' -and $installed -ne $Spec.ExpectedBuild) {
        & $add (New-AzlPlanItem $n 'Build' 'installed OS build' $installed $Spec.ExpectedBuild Info 'The handoff reports a different build than provisioning.os_version.')
    }
    return $items.ToArray()
}

function Format-AzlPlan {
    <#
    .SYNOPSIS
        A plan (from Compare-AzlNodeState) as a table, with a count line.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][AllowEmptyCollection()][object[]]$Plan)
    $Plan | Format-Table Node, Step, Item, Current, Desired, Action, Note -Wrap -AutoSize | Out-String -Width 220
}

# ---------------------------------------------------------------------------------------------------------------------
# The loop
# ---------------------------------------------------------------------------------------------------------------------

function Wait-AzlNodeRestart {
    param([object]$Transport, [string]$Node, [string]$PreviousBoot, [hashtable]$ReadParameters, [hashtable]$Secrets, [int]$TimeoutMinutes = 30)
    $deadline = (Get-Date).AddMinutes($TimeoutMinutes)
    Send-AzlTransportHeartbeat -Transport $Transport -Action Begin -Text "$Node to come back after a restart"
    try {
        Start-Sleep -Seconds 30
        while ((Get-Date) -lt $deadline) {
            try {
                $state = Invoke-AzlNodeScript -Transport $Transport -Node $Node -Script (Get-AzlNodePayload -Name Read) -Parameters $ReadParameters -Secrets $Secrets -TimeoutSeconds 90 -Tries 1 -Kind Read
                if ($state.boot -ne $PreviousBoot) { return $state }
            }
            catch { Write-Verbose "$Node isn't back yet: $($_.Exception.Message)" }
            Send-AzlTransportHeartbeat -Transport $Transport -Action Tick -Text "$Node to come back after a restart" -Phase 'restart'
            Start-Sleep -Seconds 20
        }
    }
    finally { Send-AzlTransportHeartbeat -Transport $Transport -Action End }
    throw "$Node didn't come back with a new boot time within $TimeoutMinutes minutes."
}

function Send-AzlSbePackage {
    <#
    .SYNOPSIS
        Delivers the SBE files the plan marked Change to one node, by the route of hardware.sbe.delivery (default winrm_copy when a package path is set; the plan marks nothing Change without a route). Never throws: a
        failure comes back as a result with Status 'failed', so the other steps of the run are not stopped by it.
    .DESCRIPTION
        node_pull   one Apply call; the node downloads each file from the address in the action and checks its SHA-256.
        winrm_copy  Chunked copy over a WinRM session (the transport, or -SbeTransport when the nodes are otherwise reached over
                    Arc): 4 MiB per call (60 s each), written at an offset of a .part file, resumed from the last verified chunk
                    boundary, the small files first, a progress event every 5 percent; the SHA-256 of the whole file is checked
                    on the node before the .part file takes its name (Send-AzlFileChunked).
    .OUTPUTS
        One object per file: Name, Id, Status (changed or failed), Detail.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Spec,
        [Parameter(Mandatory)][object]$Transport,
        [object]$SbeTransport,
        [Parameter(Mandatory)][object[]]$Item,
        [hashtable]$Secrets = @{}
    )
    $node = $Spec.Name
    $out = [System.Collections.Generic.List[object]]::new()
    # Which SBE went to which node: every detail names the package (family, version), where it was read from and the node, so the report and the events carry it.
    $sbeInfo = Get-AzlProp $Spec 'Sbe' $null
    $pkg = $(if ($sbeInfo) { "SBE package $(Get-AzlProp $sbeInfo 'Name' '')$(if (Get-AzlProp $sbeInfo 'Family' '') { " (family $(Get-AzlProp $sbeInfo 'Family' ''), version $(Get-AzlProp $sbeInfo 'Version' ''))" })$(if (Get-AzlProp $sbeInfo 'Source' '') { " from $(Get-AzlProp $sbeInfo 'Source' '')" })" } else { 'SBE package' })
    $new = { param($a, $status, $detail) [pscustomobject]@{ Name = [string]$a.name; Id = [string]$a.id; Status = $status; Detail = $detail } }
    $pull = @($Item | ForEach-Object { $_.Apply } | Where-Object { $_.route -eq 'node_pull' })
    if ($pull.Count) {
        try {
            $actions = @($pull | ForEach-Object { $_.Clone() })
            $result = Invoke-AzlNodeScript -Transport $Transport -Node $node -Script (Get-AzlNodePayload -Name Apply) -Parameters @{ actions = $actions; sbeDir = $Spec.Sbe.Dir } -Secrets $Secrets -TimeoutSeconds 3600
            foreach ($a in $pull) {
                $r = @($result.results | Where-Object { $_.id -eq $a.id }) | Select-Object -First 1
                if ($r) { $out.Add((& $new $a $r.status "$($r.detail) [$pkg to $node]")) } else { $out.Add((& $new $a 'failed' 'The node reported no result for this file.')) }
            }
        }
        catch { foreach ($a in $pull) { $out.Add((& $new $a 'failed' "node_pull failed: $($_.Exception.Message)")) } }
    }

    # The small files first (the xml before the 900 MB zip): a failure of the big one leaves the others delivered.
    $copy = @($Item | ForEach-Object { $_.Apply } | Where-Object { $_.route -eq 'winrm_copy' } | Sort-Object { [long](Get-AzlProp $_ 'size' 0) })
    if ($copy.Count) {
        $via = if ($SbeTransport) { $SbeTransport } elseif ($Transport.Kind -eq 'WinRM') { $Transport } else { $null }
        $stop = $null
        if (-not $via) { $stop = "winrm_copy needs a WinRM path to $node, and the nodes are reached through $($Transport.Kind). Run this script with -Credential (the nodes' local administrator) from a host that reaches $node on TCP 5985, or set hardware.sbe.delivery to node_pull." }
        foreach ($a in $copy) {
            if ($stop) { $out.Add((& $new $a 'failed' $stop)); continue }
            try {
                $null = Send-AzlNodeFile -Transport $via -Node $node -LocalPath $a.localPath -RemotePath ("$($Spec.Sbe.Dir.TrimEnd('\'))\$($a.name)") -Sha256 $a.sha256
                $out.Add((& $new $a 'changed' "$($a.name) copied over WinRM and SHA-256 verified ($($a.sha256)) [$pkg to $node]"))
            }
            catch {
                $stop = "winrm_copy failed: $($_.Exception.Message)"
                $out.Add((& $new $a 'failed' $stop))
            }
        }
    }
    return $out.ToArray()
}

function Confirm-AzlUnknownGuardOutcome {
    <#
    .SYNOPSIS
        A guarded change that ended Unknown (its status could not be read) is not lost: ONE Read of the node (timeout 90 s) is compared with the plan. When none of the
        group's plan items is still to do or blocked, the change is in place on the node.
    .DESCRIPTION
        Only once the node's own confirm window for the change has ended (the node has then committed or rolled back, so what a Read shows is final), and not for a change
        that was never staged. The Read is the same one a pass starts with; nothing is written to the node. Observed, Reason, State (the Read), Plan, Remaining.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Transport, [Parameter(Mandatory)][object]$Spec, [Parameter(Mandatory)][object]$Outcome, [Parameter(Mandatory)][object[]]$Todo,
        [Parameter(Mandatory)][hashtable]$CompareArgument, [hashtable]$ReadParameter = @{}, [hashtable]$Secret = @{}, [Parameter(Mandatory)][object]$GuardContext
    )
    $no = { param($why, $read) [pscustomobject]@{ Observed = $false; Reason = $why; State = $read; Plan = @(); Remaining = @() } }
    if (-not (Get-AzlProp $Outcome 'Staged' $true)) { return (& $no 'the change was not staged (another change was in progress on the node)' $null) }
    $settled = Get-AzlProp $Outcome 'SettledAfterUtc' $null
    if ($settled -and (& $GuardContext.Clock.Now) -lt ([datetime]$settled)) { return (& $no "the node's confirm window for this change has not ended yet (it ends $(([datetime]$settled).ToUniversalTime().ToString('HH:mm:ss')) UTC), so what a Read shows is not final" $null) }
    try { $read = Invoke-AzlNodeScript -Transport $Transport -Node $Spec.Name -Script (Get-AzlNodePayload -Name Read) -Parameters $ReadParameter -Secrets $Secret -TimeoutSeconds 90 -Tries 1 -Kind Read }
    catch { return (& $no "the node could not be read: $($_.Exception.Message)" $null) }
    try { $plan = @(Compare-AzlNodeState @CompareArgument -State $read) }
    catch { return (& $no "the Read could not be compared with the plan: $($_.Exception.Message)" $read) }
    $ids = @($Todo | ForEach-Object { [string]$_.Apply.id })
    $keys = @($Todo | ForEach-Object { "$($_.Step)|$($_.Item)" })
    $remaining = @($plan | Where-Object {
            $_.Action -in 'Change', 'Blocked' -and (([string](Get-AzlProp (Get-AzlProp $_ 'Apply' $null) 'id' '') -in $ids) -or ("$($_.Step)|$($_.Item)" -in $keys))
        })
    if ($remaining.Count) { return (& $no "still to do on the node: $((@($remaining | ForEach-Object { "$($_.Step) $($_.Item)" })) -join '; ')" $read) }
    [pscustomobject]@{ Observed = $true; Reason = ''; State = $read; Plan = $plan; Remaining = @() }
}

function Get-AzlSbeNotDeliveredReason {
    <#
    .SYNOPSIS
        Why the SBE package is not (completely) on a node, in one sentence, from the node's result of Invoke-AzlNodeConfiguration. Pure.
    .DESCRIPTION
        An Sbe change entry means the delivery was tried: 'attempted and failed: <the real error>'. No entry means it never started, and the sentence says what stopped the run:
        'not attempted: run stopped at guarded change <id> (<state>)', the error the run ended with, or that the run ended before the step (or no SBE is requested).
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][object]$Result, [string]$Delivery = '')
    $sbeChanges = @(Get-AzlProp $Result 'Changes' @() | Where-Object { $_ -and [string]$_.Id -like 'Sbe/*' })
    if ($sbeChanges.Count) {
        $failed = @($sbeChanges | Where-Object { $_.Status -eq 'failed' })
        if ($failed.Count) { return "attempted and failed: $((@($failed | ForEach-Object { [string]$_.Detail } | Where-Object { $_ } | Select-Object -Unique)) -join '; ')" }
        return 'attempted: the files were delivered but the last Read of the node still does not show the package complete'
    }
    if ($PSBoundParameters.ContainsKey('Delivery') -and -not (Get-AzlSbeDeliveryRoute -Value $Delivery)) { return 'not requested: no SBE side-loading requested (hardware.sbe.delivery is not winrm_copy or node_pull)' }
    $stop = @(Get-AzlProp $Result 'Guard' @() | Where-Object { $_ -and $_.State -notin 'Committed', 'ObservedCommitted' }) | Select-Object -Last 1
    if ($stop) { return "not attempted: run stopped at guarded change $($stop.ChangeId) ($($stop.State))" }
    $err = [string](Get-AzlProp $Result 'Error' '')
    if ($err) { return "not attempted: the run ended with an error: $err" }
    $blocked = @(Get-AzlProp $Result 'Plan' @() | Where-Object { $_.Step -eq 'Sbe' -and $_.Action -eq 'Blocked' } | Select-Object -First 1)
    if ($blocked.Count) { return "not attempted: blocked: $($blocked[0].Note)" }
    return 'not attempted: the run ended before the SBE step'
}

function Invoke-AzlGuardStep {
    # One guarded change on one node, and the change records it leaves behind. An outcome Unknown is checked once with a Read (-Reconcile: CompareArgument, ReadParameter, Secret;
    # State comes back in it): the group's items in place on the node make it ObservedCommitted.
    param($Transport, $Spec, $State, [string]$Group, [object[]]$Todo, [int]$Pass, $GuardContext, $Changes, [switch]$NoRestart, [hashtable]$Reconcile)
    $outcome = Invoke-AzlGuardedChange -Transport $Transport -Node $Spec.Name -Group $Group -Item @($Todo | ForEach-Object { $_.Apply }) -Spec $Spec -State $State -Setting $GuardContext.Setting -Clock $GuardContext.Clock -Event $GuardContext.Event -PortProbe $GuardContext.PortProbe -NoRestart:$NoRestart -Breaker $GuardContext.Breaker
    if ($outcome.State -eq 'Unknown' -and $Reconcile) {
        $seen = Confirm-AzlUnknownGuardOutcome -Transport $Transport -Spec $Spec -Outcome $outcome -Todo $Todo -CompareArgument $Reconcile.CompareArgument -ReadParameter $Reconcile.ReadParameter -Secret $Reconcile.Secret -GuardContext $GuardContext
        if ($seen.Observed) {
            $ids = (@($Todo | ForEach-Object { [string]$_.Apply.id })) -join ', '
            $outcome.Reason = "The node's status for change $($outcome.ChangeId) could not be read ($($outcome.Reason)), but a Read of the node shows its items in place ($ids). Taken as committed; the Read at the end of the run decides."
            $outcome.State = 'ObservedCommitted'
            $outcome.NextAction = ''
            $Reconcile.State = $seen.State
            Send-AzlGuardEvent -Context $GuardContext.Event -Node $Spec.Name -State 'ObservedCommitted' -Step 'Network' -Transport $Transport.Kind -Level Warning -Evidence $outcome.Reason -Data @{ changeId = $outcome.ChangeId; group = $Group; items = $ids }
        }
        else { $outcome.Reason = "$($outcome.Reason) A Read of the node did not settle it: $($seen.Reason)." }
    }
    $status = switch ($outcome.State) { 'Committed' { 'changed' } 'ObservedCommitted' { 'changed' } 'Unknown' { 'unknown' } default { 'failed' } }
    foreach ($i in $Todo) { $Changes.Add([pscustomobject]@{ Node = $Spec.Name; Pass = $Pass; Id = [string]$i.Apply.id; Status = $status; Detail = "$($outcome.State): $($outcome.Reason)" }) }
    $Changes.Add([pscustomobject]@{ Node = $Spec.Name; Pass = $Pass; Id = "NetworkChange/$Group/$($outcome.ChangeId)"; Status = $status; Detail = "$($outcome.State): $($outcome.Reason) $($outcome.NextAction)".Trim() })
    return $outcome
}
function ConvertTo-AzlDomainJoinEventContext {
    # The guard event context (an object) as the hashtable AzlDomainJoin.psm1 takes; $null without a feed path.
    param([AllowNull()][object]$EventContext)
    if (-not $EventContext -or -not $EventContext.PSObject.Properties['Path'] -or -not $EventContext.Path) { return $null }
    $h = @{ Path = [string]$EventContext.Path }
    foreach ($k in 'Method', 'SchemaVersion', 'PayloadVersion', 'Phase') { if ($EventContext.PSObject.Properties[$k] -and [string]$EventContext.$k) { $h[$k] = [string]$EventContext.$k } }
    return $h
}

function Invoke-AzlNodeConfiguration {
    <#
    .SYNOPSIS
        Reads a node, compares it with its spec and, with -Execute, changes only what differs, until it matches.
    .DESCRIPTION
        Plan (no -Execute): one Read, the comparison, nothing changed. Execute: Read, compare, Apply the Change items of every
        step except Sbe, restart once if an action asked (and not -NoRestart), deliver the SBE package last (by
        hardware.sbe.delivery), Read again, repeat up to -MaxPasses (a step can wait for an earlier one: the drivers wait for
        the SBE), and finish with the comparison of a last Read. A node that matches its spec gets one Read and no Apply. A
        package that can't be delivered is reported (Sbe step not done) and does not stop the other steps.
    .PARAMETER SbeTransport
        A WinRM transport used only to copy the SBE package (hardware.sbe.delivery winrm_copy) when the nodes are otherwise
        reached over Arc Run Command. Default: -Transport when that is WinRM.
    .PARAMETER SecretResolver
        Scriptblock that turns a secret reference into its value. Default: Get-AzlSecret with -Infrastructure (the loaded infrastructure file, needed by the secret resolver for key_vaults and the secrets section).
    .PARAMETER EventContext
        The event context of New-AzlGuardEventContext (Path of the event feed file, Sink, SchemaVersion, PayloadVersion, Method, Phase): where the guarded
        change and the DomainJoin step (DomainJoinPlanned, DomainJoinApplying, DomainJoined, DomainJoinFailed, NodeRestarting, NodeReconnected) write
        their events. Without a Path nothing is written to a file.
    .OUTPUTS
        One object per node: Node, Transport, Plan (the final comparison), Changes (what the Apply calls did), Blocked,
        Restarted, Converged, State (the last Read), Passes.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object]$Spec,
        [Parameter(Mandatory)][object]$Transport,
        [object]$SbeTransport,
        [switch]$Execute,
        [string[]]$Step = $script:AllSteps,
        [switch]$ClearStorage,
        # One-shot, per run, never from a file: wipe leftover storage on a node that belongs to a deployed cluster.
        [switch]$ConfirmWipeDeployedCluster,
        # The disks (serial, else unique id) approved for this node. When given, a leftover disk that is not in it blocks the wipe.
        [AllowEmptyCollection()][string[]]$ApprovedWipeId,
        [switch]$NoRestart,
        [int]$MaxPasses = 6,
        [scriptblock]$SecretResolver, [System.Collections.IDictionary]$Infrastructure,
        [hashtable]$DomainJoinLatch, # DOMAINJOIN HOOK: shared by the nodes of one run; tripped by the first rejected join credential
        [scriptblock]$LdapQuery, # DOMAINJOIN HOOK: test seam of the host-side LDAP lookup of the computer object (default: System.DirectoryServices)
        [hashtable]$GuardSetting,
        [object]$Clock,
        [object]$EventContext,
        [scriptblock]$PortProbe
    )
    if (-not $SecretResolver) { $SecretResolver = New-AzlSecretResolver -Infrastructure $Infrastructure }
    $node = $Spec.Name
    $readParameters = Get-AzlNodeReadParameter -Spec $Spec
    $secrets = @{}
    if ($Spec.LocalAdmin -and $Spec.LocalAdmin.PasswordRef -and 'LocalAdmin' -in $Step -and $Spec.LocalAdmin.Username -notin 'Administrator', 'Guest') {
        try { $secrets.adminPassword = [string](& $SecretResolver $Spec.LocalAdmin.PasswordRef) }
        catch {
            if ($Execute) { throw "Can't read the local administrator's password ($($Spec.LocalAdmin.PasswordRef)): $($_.Exception.Message)" }
            Write-Warning "$node`: can't read the local administrator's password, so it isn't checked in this plan: $($_.Exception.Message)"
        }
    }
    $passes = [System.Collections.Generic.List[object]]::new()
    $changes = [System.Collections.Generic.List[object]]::new()
    $guardOutcomes = [System.Collections.Generic.List[object]]::new()
    $halted = $false
    # A driver install that returns pnputil 3010 needs a restart. It is recorded, the node is restarted ONCE per run at the very end of the apply (after every other step), and a driver
    # that was installed is not installed again while the old version is still read (the new binding loads at the restart).
    $restartRequired = $false; $restartRecorded = $false; $applyFailed = $false; $driverInstalled = @{}; $vlanTried = @{}
    $guardClock = if ($Clock) { $Clock } else { New-AzlGuardClock }
    # The context is the object of New-AzlGuardEventContext; a hashtable (Path, Method, SchemaVersion, PayloadVersion, Phase) is turned into one.
    if ($EventContext -is [System.Collections.IDictionary]) {
        $h = $EventContext
        $EventContext = New-AzlGuardEventContext -Path $(if ($h.Contains('Path')) { [string]$h['Path'] } else { '' }) -SchemaVersion $(if ($h.Contains('SchemaVersion')) { [string]$h['SchemaVersion'] } else { '' }) -Method $(if ($h.Contains('Method')) { [string]$h['Method'] } else { '' }) -Phase $(if ($h.Contains('Phase')) { [string]$h['Phase'] } else { '' })
    }
    $guardEvent = if ($EventContext) { $EventContext } else { New-AzlGuardEventContext }
    # The DomainJoin step takes its event context as a hashtable: the same path, method, phase and versions as the guard events.
    $djEvent = ConvertTo-AzlDomainJoinEventContext -EventContext $guardEvent
    $guardSetting = Get-AzlGuardSetting -Setting $GuardSetting
    # Breaker: set when a status call of this run timed out (Invoke-AzlGuardedChange); the reads that come after (the catch read, the final read) are then short.
    $guardBreaker = @{ StatusTimedOut = $false }
    $guardContext = [pscustomobject]@{ Setting = $guardSetting; Clock = $guardClock; Event = $guardEvent; PortProbe = $PortProbe; Breaker = $guardBreaker }
    # A sign of life every 60 seconds while this host waits for the node (NodeWaiting), whatever the wait is: a call, a restart, a guarded change.
    $heartbeat = New-AzlWaitHeartbeat -EventContext $guardEvent -Node $node -Transport $Transport.Kind -Clock $guardClock
    Set-AzlTransportHeartbeat -Transport $Transport -Heartbeat $heartbeat -Confirm:$false
    if ($SbeTransport) { Set-AzlTransportHeartbeat -Transport $SbeTransport -Heartbeat $heartbeat -Confirm:$false }
    # Run commands left over from an earlier run (stuck in Creating or Unknown) are removed before this node is touched; nothing else is.
    # Only with -Execute: a plan only reads, so it deletes nothing in Azure either.
    if ($Execute) { $null = Remove-AzlStaleRunCommand -Transport $Transport -Node $node -OlderThanMinutes ([int]$guardSetting.staleRunCommandMinutes) -Clock $guardClock -Event $guardEvent }
    $restarted = $false
    $sbeTried = @{}
    $state = $null
    $plan = @()
    # DOMAINJOIN HOOK: the join is tried once per run (a wrong password must not be sent twice); its pass does not count against -MaxPasses.
    $djDone = @{}; $djFailure = $null; $djMoved = $false; $limit = $MaxPasses; $ouChecked = $false; $ouCheck = $null; $ldapCheck = $null
    # The storage wipe is tried once per run, like the join: whatever the node shows afterwards, it is never wiped a second time in this run.
    $storageDone = $false
    # The restart that lets MPIO claim the LUN paths is tried once per run: if the paths are still separate disks after it, the item is Blocked (not a second restart).
    $mpioClaimTried = $false
    # The result of the node so far (the final one, or the partial one that rides on an error). Converged needs no pending change, nothing blocked, no error, and every
    # guarded change committed: an unfinished guard (Unknown) is never converged.
    $buildResult = {
        param([string]$Err, [bool]$Indeterminate)
        $blocked = @($plan | Where-Object Action -eq 'Blocked')
        $pending = @($plan | Where-Object { $_.Action -eq 'Change' })
        $unfinished = @($guardOutcomes | Where-Object { $_.State -notin 'Committed', 'ObservedCommitted' })
        [pscustomobject]@{
            Node      = $node
            Transport = $Transport.Kind
            Plan      = $plan
            Changes   = $changes.ToArray()
            Blocked   = $blocked
            Restarted = $restarted
            RestartRequired = $restartRequired
            Converged = ($pending.Count -eq 0 -and $blocked.Count -eq 0 -and -not $Err -and $unfinished.Count -eq 0)
            State     = $state
            Passes    = $passes.ToArray()
            Executed  = [bool]$Execute
            Guard     = $guardOutcomes.ToArray()
            LastGuard = $lastGuard
            StatusTimedOut = [bool]$guardBreaker.StatusTimedOut
            Events    = @($guardEvent.Sink)
            Address   = $(try { if (Test-AzlTransportMember -Transport $Transport -Name 'GetAddress') { [string](& $Transport.GetAddress $Transport $node) } else { '' } } catch { '' })
            DomainJoin = $(try { Get-AzlDomainJoinSummary -Spec $Spec -State $state -Change $changes.ToArray() } catch { $null }) # DOMAINJOIN HOOK
            Error     = $Err
            Indeterminate = $Indeterminate
        }
    }
    $compareArgs = @{ Spec = $Spec; Step = $Step; ClearStorage = $ClearStorage; ConfirmWipeDeployedCluster = $ConfirmWipeDeployedCluster }
    if ($PSBoundParameters.ContainsKey('ApprovedWipeId')) { $compareArgs.ApprovedWipeId = @($ApprovedWipeId) }
    if (-not $DomainJoinLatch) { $DomainJoinLatch = @{ Tripped = $false; Reason = '' } } # a wrong password is never sent twice in a run
    $lastGuard = $null
    try {
    for ($pass = 1; $pass -le $limit + 1; $pass++) {
        & $heartbeat.SetPhase $heartbeat "Read (pass $pass)"
        $state = Invoke-AzlNodeScript -Transport $Transport -Node $node -Script (Get-AzlNodePayload -Name Read) -Parameters $readParameters -Secrets $secrets -TimeoutSeconds 90 -Kind Read
        # HOOK remoting-profiles: the step reads its own state (rules, listeners, certificates) and compares it with the profile.
        $remoting = Get-AzlProp $Spec 'Remoting'
        if ($remoting -and 'RemoteManagement' -in $Step) { $state | Add-Member -NotePropertyName remoting -NotePropertyValue (Read-AzlRemotingState -Spec $remoting -Transport $Transport) -Force }
        # DOMAINJOIN HOOK: the dedicated OU (exists, Group Policy inheritance blocked, enforced links) is read from the node with the join credential; asked again until it could be read.
        if ('DomainJoin' -in $Step -and $Spec.DomainJoin.Applicable -and (Get-AzlProp $state 'domainJoin')) {
            if (-not $ouChecked) { $null = Add-AzlDomainJoinOuCheck -Spec $Spec -Transport $Transport -State $state -SecretResolver $SecretResolver -Execute:$Execute -Latch $DomainJoinLatch; $ouCheck = Get-AzlProp $state 'domainJoin.ou'; $ouChecked = [bool](Get-AzlProp $ouCheck 'checked' $false) -or [bool](Get-AzlProp $ouCheck 'authFailed' $false) }
            elseif ($ouCheck) { Add-Member -InputObject $state.domainJoin -NotePropertyName ou -NotePropertyValue $ouCheck -Force }
            # A member whose node has no distinguished name yet (Group Policy stores it after a refresh): the computer object is looked up in Active Directory over LDAP
            # from this host, read only, with the join credential (one attempt per node in this call, and the run-wide latch applies). The node's own answer wins when it has one.
            $ldapAnswer = Add-AzlDomainJoinLdapCheck -Spec $Spec -State $state -SecretResolver $SecretResolver -Latch $DomainJoinLatch -LdapQuery $LdapQuery -Cached $ldapCheck
            if ($ldapAnswer) { $ldapCheck = $ldapAnswer }
        }
        $plan = @(Compare-AzlNodeState @compareArgs -State $state)
        if ($pass -eq 1 -and 'DomainJoin' -in $Step) { Send-AzlDomainJoinPlanEvent -EventContext $djEvent -Node $node -Plan $plan -Transport $Transport.Kind } # DOMAINJOIN HOOK
        if ($djDone.Count) { $plan = @(Merge-AzlDomainJoinOutcome -Plan $plan -Failure $djFailure -Moved:$djMoved) } # DOMAINJOIN HOOK
        $todo = @($plan | Where-Object { $_.Action -eq 'Change' -and $_.Apply })
        $todo = @($todo | Where-Object { $_.Apply.kind -notlike 'domain-*' -or -not $djDone.ContainsKey([string]$_.Apply.kind) }) # DOMAINJOIN HOOK: each kind once per run
        $todo = @($todo | Where-Object { $_.Apply.kind -ne 'storage-clear' -or -not $storageDone }) # the wipe: once per run
        if ($mpioClaimTried) {
            # Checked first: the todo list drops the item before its Apply is cleared.
            $todo = @($todo | Where-Object { $_.Apply.kind -ne 'mpio-claim-restart' })
            foreach ($mpioItem in @($plan | Where-Object { $_.Action -eq 'Change' -and $_.Apply -and $_.Apply.kind -eq 'mpio-claim-restart' })) {
                $mpioItem.Action = 'Blocked'; $mpioItem.Apply = $null
                $mpioItem.Note = 'The node restarted once for this and the LUN paths are still separate disks. Check that the array''s vendor and product ID (padded to 8 and 16 characters) are in MPIOSupportedDeviceList (Get-MPIOAvailableHW IsMultipathed, mpclaim -s -d) and in Get-MSDSMSupportedHW; a second restart is not tried in this run.'
            }
        }
        $todo = @($todo | Where-Object { $_.Apply.kind -ne 'nic-vlan' -or -not $vlanTried.ContainsKey([string]$_.Apply.id) }) # D62: each VLAN change once per run
        $todo = @($todo | Where-Object { $_.Apply.kind -ne 'driver' -or -not $driverInstalled.ContainsKey([string]$_.Apply.id) }) # a driver installed in this run waits for the restart, it is not installed again
        # A package file the toolkit already delivered once and that is still wrong is not delivered again: the failure stays
        # in the report (the Sbe step is not done) and the other steps carry on.
        $todo = @($todo | Where-Object { $_.Apply.kind -ne 'sbe-file' -or -not $sbeTried.ContainsKey([string]$_.Apply.name) })
        # HOOK remoting-profiles: the RemoteManagement changes are one guarded change, applied before everything else.
        $remotingTodo = @($todo | Where-Object { $_.Apply.kind -eq 'remoting' })
        $todo = @($todo | Where-Object { $_.Apply.kind -ne 'remoting' })
        $passes.Add([pscustomobject]@{ Pass = $pass; Changes = $todo.Count + $remotingTodo.Count })
        if (-not $Execute -or ($todo.Count + $remotingTodo.Count) -eq 0 -or $pass -gt $limit) { break }
        if ($remotingTodo.Count) {
            $applied = Invoke-AzlRemotingApply -Spec $remoting -Transport $Transport -Item $remotingTodo -State (Get-AzlProp $state 'remoting') -Secrets (Get-AzlRemotingSecret -Spec $remoting -SecretResolver $SecretResolver -Infrastructure $Infrastructure)
            foreach ($c in $applied.Changes) { $changes.Add([pscustomobject]@{ Node = $node; Pass = $pass; Id = $c.Id; Status = $c.Status; Detail = $c.Detail }) }
            if ($applied.Status -ne 'committed') { break }
            if ($applied.TransportChanged) { continue }
        }

        # DOMAINJOIN HOOK (feat/os-config-domain-join): the domain join runs before the other steps' changes (design 4.10) and has its own restart,
        # reconnect and verification (AzlDomainJoin.psm1). The pass then starts again with a fresh Read.
        $djTodo = @($todo | Where-Object { $_.Apply.kind -like 'domain-*' })
        if ($djTodo.Count) {
            $stopRun = $false
            # Not a closure (a closure loses this module's private Wait-AzlNodeRestart); the values travel in -WaitContext.
            $waitBlock = { param($PreviousBoot, $W) Wait-AzlNodeRestart -Transport $W.Transport -Node $W.Node -PreviousBoot $PreviousBoot -ReadParameters $W.ReadParameters -Secrets $W.Secrets }
            $waitContext = @{ Transport = $Transport; Node = $node; ReadParameters = $readParameters; Secrets = $secrets }
            foreach ($djItem in $djTodo) {
                $djDone[[string]$djItem.Apply.kind] = $true
                $dj = Invoke-AzlDomainJoinStep -Spec $Spec -Transport $Transport -State $state -Item $djItem -SecretResolver $SecretResolver -NoRestart:$NoRestart -WaitForRestart $waitBlock -WaitContext $waitContext -EventContext $djEvent -Latch $DomainJoinLatch -LdapQuery $LdapQuery
                foreach ($c in $dj.Changes) { $changes.Add([pscustomobject]@{ Node = $node; Pass = $pass; Id = $c.Id; Status = $c.Status; Detail = $c.Detail }) }
                if ($dj.Restarted) { $restarted = $true; $state = $dj.State }
                if ($dj.Moved) { $djMoved = $true }
                if ($dj.Ldap) { $ldapCheck = $dj.Ldap }
                if ($dj.Failed) {
                    $djFailure = $dj
                    $plan = @(Merge-AzlDomainJoinOutcome -Plan $plan -Failure $djFailure)
                    # The node joined and restarted; only the OU could not be verified. The other steps do not depend on that answer: they go on (the DomainJoin item stays
                    # Blocked in the plan, so the node is not converged). Any other failure stops the node here, as before.
                    if (-not $dj.Unverified) { $stopRun = $true; break }
                }
            }
            if ($stopRun) { break }
            $limit++
            continue
        }

        # The management address (and, separately, the VLAN) is a guarded change by itself: the node applies, checks and rolls back on its own, and
        # nothing else is touched until the orchestrator has confirmed it through a new session. Then the next pass reads the node again.
        $parts = Split-AzlGuardedAction -Todo $todo
        if (@($parts.Management).Count -or @($parts.Vlan).Count) {
            $group = if (@($parts.Management).Count) { 'Management' } else { 'Vlan' }
            # One VLAN mutation per guarded change (the guard refuses more): the management VLAN, or one storage-only port's VLAN ID cleared (D62). Each VLAN item is
            # tried once in a run, and its pass does not count against -MaxPasses, so two storage ports do not use up the passes of the other steps.
            $groupTodo = if ($group -eq 'Vlan') { @(@($parts.Vlan)[0]) } else { @($parts.Management) }
            if ($group -eq 'Vlan') { $vlanTried[[string]$groupTodo[0].Apply.id] = $true; $limit++ }
            & $heartbeat.SetPhase $heartbeat "Guarded change $group"
            $reconcile = @{ CompareArgument = $compareArgs; ReadParameter = $readParameters; Secret = $secrets; State = $null }
            $outcome = Invoke-AzlGuardStep -Transport $Transport -Spec $Spec -State $state -Group $group -Todo $groupTodo -Pass $pass -GuardContext $guardContext -Changes $changes -NoRestart:$NoRestart -Reconcile $reconcile
            $guardOutcomes.Add($outcome)
            if ($reconcile.State) { $state = $reconcile.State }
            if ($outcome.State -notin 'Committed', 'ObservedCommitted') { $halted = $true; break }
            continue
        }

        & $heartbeat.SetPhase $heartbeat "Apply (pass $pass)"
        # Inline: every step that cannot cut the node off, in one Apply call. The SBE package is not part of it: it is delivered last (below), by hardware.sbe.delivery.
        $actions = @(@($parts.Inline) | ForEach-Object { $_.Apply.Clone() })
        $failed = @()
        if ($actions.Count) {
            # Marked before the call: a call that fails, times out or ends in Unknown has still possibly wiped, so it is not sent again.
            if (@($actions | Where-Object { $_.kind -eq 'storage-clear' }).Count) { $storageDone = $true }
            if (@($actions | Where-Object { $_.kind -eq 'mpio-claim-restart' }).Count) { $mpioClaimTried = $true }
            # 300 s; 900 s when the call wipes storage.
            $applySeconds = if (@($actions | Where-Object { $_.kind -eq 'storage-clear' }).Count) { 900 } else { 300 }
            try { $result = Invoke-AzlNodeScript -Transport $Transport -Node $node -Script (Get-AzlNodePayload -Name Apply) -Parameters @{ actions = $actions; sbeDir = $(if ($Spec.Sbe) { $Spec.Sbe.Dir } else { Get-AzlNodeSbeDirectory }) } -Secrets $secrets -TimeoutSeconds $applySeconds -Kind Apply }
            catch {
                # The run ended in state Unknown after every retry: we don't know what happened. Read the node again and decide from that.
                if ($_.Exception.Data['AzlState'] -ne 'Unknown') { throw }
                $changes.Add([pscustomobject]@{ Node = $node; Pass = $pass; Id = 'apply'; Status = 'unknown'; Detail = $_.Exception.Message })
                continue
            }
            foreach ($r in @($result.results)) {
                $changes.Add([pscustomobject]@{ Node = $node; Pass = $pass; Id = $r.id; Status = $r.status; Detail = $r.detail })
                if ([string]$r.id -like 'Drivers/*' -and $r.status -eq 'changed') { $driverInstalled[[string]$r.id] = $true }
            }
            if ([bool](Get-AzlProp $result 'restartRequired' $false)) {
                $restartRequired = $true
                if (-not $restartRecorded) {
                    $restartRecorded = $true
                    $why = (@($result.results | Where-Object { $_.status -eq 'changed' -and [string]$_.detail -match 'pnputil 3010' } | ForEach-Object { $_.detail }) -join '; ')
                    $changes.Add([pscustomobject]@{ Node = $node; Pass = $pass; Id = 'Drivers/restart'; Status = 'restart-required'; Detail = "restart required$(if ($why) { " ($why)" }): $(if ($NoRestart) { 'NOT done (restart is switched off); restart the node, then run again' } else { 'the node is restarted once, at the end of the apply, after every other step' })." })
                }
            }
            $failed = @($result.results | Where-Object { $_.status -eq 'failed' })
            if ($failed) { $applyFailed = $true; $plan = @(Compare-AzlNodeState @compareArgs -State $state); break }
            if ($result.reboot -and -not $NoRestart) {
                # The node goes away on purpose: a restart that ends in state Unknown is not a failure, the wait below checks the boot time.
                try { $null = Invoke-AzlNodeScript -Transport $Transport -Node $node -Script (Get-AzlNodePayload -Name Restart) -TimeoutSeconds 60 -Tries 1 -Kind Restart }
                catch { if ($_.Exception.Data['AzlState'] -ne 'Unknown') { throw } }
                $state = Wait-AzlNodeRestart -Transport $Transport -Node $node -PreviousBoot $state.boot -ReadParameters $readParameters -Secrets $secrets
                $restarted = $true
            }
        }

        # Services (remote management rules, time, DNS): one guarded change. Then the computer name, its own change with a restart. DHCP off on the other
        # ports and disabled adapters come last, and only while the management port has a default gateway.
        $nextPass = $false
        foreach ($group in 'Services', 'Hostname', 'Network') {
            $items = @($parts.$group)
            if (-not $items.Count) { continue }
            if ($group -eq 'Network' -and $nextPass) { break }
            if ($group -eq 'Network') {
                $gate = Test-AzlGuardNetworkPrecondition -Spec $Spec -State $state -Transport $Transport -Node $node
                if (-not $gate.Ok) {
                    foreach ($i in $items) { $changes.Add([pscustomobject]@{ Node = $node; Pass = $pass; Id = $i.Apply.id; Status = 'blocked'; Detail = $gate.Reason }) }
                    Send-AzlGuardEvent -Context $guardContext.Event -Node $node -State 'NodeBlocked' -Step 'Network' -Transport $Transport.Kind -Level Warning -Evidence $gate.Reason -NextAction 'Fix the management port (address and default gateway) and run again.'
                    $halted = $true
                    break
                }
            }
            & $heartbeat.SetPhase $heartbeat "Guarded change $group"
            $reconcile = @{ CompareArgument = $compareArgs; ReadParameter = $readParameters; Secret = $secrets; State = $null }
            $outcome = Invoke-AzlGuardStep -Transport $Transport -Spec $Spec -State $state -Group $group -Todo $items -Pass $pass -GuardContext $guardContext -Changes $changes -NoRestart:$NoRestart -Reconcile $reconcile
            $guardOutcomes.Add($outcome)
            if ($reconcile.State) { $state = $reconcile.State }
            if ($outcome.State -notin 'Committed', 'ObservedCommitted') { $halted = $true; break }
            if ($group -eq 'Hostname' -and $outcome.Restarted) { $restarted = $true }
            if ($group -in 'Services', 'Hostname') { $nextPass = $true }
            if ($group -eq 'Hostname') { break }
        }
        if ($halted) { break }
        if ($nextPass) { continue }

        # The SBE package goes last: every other step (and every guarded change) of this pass is done, and the node has been read again after it.
        $sbeTodo = @($parts.Sbe)
        if ($sbeTodo.Count) {
            foreach ($r in @(Send-AzlSbePackage -Spec $Spec -Transport $Transport -SbeTransport $SbeTransport -Item $sbeTodo -Secrets $secrets)) {
                $sbeTried[[string]$r.Name] = $true
                $changes.Add([pscustomobject]@{ Node = $node; Pass = $pass; Id = $r.Id; Status = $r.Status; Detail = $r.Detail })
            }
        }
    }
    }
    catch {
        # A call that ends the run (a timeout, a transport error) must not lose what was already done: the result so far travels with the error, and the caller writes the report from it.
        $indeterminate = ($_.Exception.Data['AzlState'] -eq 'Indeterminate')
        # The most needed report is the one of a run that went wrong: the node's last guarded change (read only) rides on the partial result too.
        $caught = $_
        try { $lastGuard = Get-AzlLastGuardedChange -Transport $Transport -Node $node -Breaker $guardBreaker; $caught.Exception.Data['AzlLastGuard'] = $lastGuard } catch { $null = $_ }
        $caught.Exception.Data['AzlPartial'] = (& $buildResult $caught.Exception.Message $indeterminate)
        throw $caught
    }
    # The restart a driver install asked for (pnputil 3010), once, after every other step; the node is read again after it and the plan is made from that read.
    if ($Execute -and $restartRequired -and -not $NoRestart -and -not $halted -and -not $applyFailed -and $state) {
        try {
            & $heartbeat.SetPhase $heartbeat 'Restart (driver install, pnputil 3010)'
            try { $null = Invoke-AzlNodeScript -Transport $Transport -Node $node -Script (Get-AzlNodePayload -Name Restart) -TimeoutSeconds 60 -Tries 1 -Kind Restart }
            catch { if ($_.Exception.Data['AzlState'] -ne 'Unknown') { throw } }
            $state = Wait-AzlNodeRestart -Transport $Transport -Node $node -PreviousBoot $state.boot -ReadParameters $readParameters -Secrets $secrets
            $restarted = $true
            $changes.Add([pscustomobject]@{ Node = $node; Pass = $passes.Count; Id = 'Drivers/restarted'; Status = 'restarted'; Detail = 'restarted once, at the end of the apply, for the driver install (pnputil 3010); the node came back with a new boot time.' })
            $plan = @(Compare-AzlNodeState @compareArgs -State $state)
        }
        catch {
            $caught = $_
            $caught.Exception.Data['AzlPartial'] = (& $buildResult $caught.Exception.Message $false)
            throw $caught
        }
    }
    # Plan and Apply both end by reading the newest guarded change on the node (read only: no write, no acknowledgement token).
    & $heartbeat.SetPhase $heartbeat 'guarded change status'
    $lastGuard = Get-AzlLastGuardedChange -Transport $Transport -Node $node -LogLines 20 -Breaker $guardBreaker
    return (& $buildResult '' $false)
}

Export-ModuleMember -Function Get-AzlOemConfig, Get-AzlSbeBundle, Get-AzlSbeDeliveryRoute, Resolve-AzlSbeDeliveryRoute, Get-AzlSbePullUrl, Send-AzlSbePackage, Get-AzlSbeNotDeliveredReason, Get-AzlSanVendor, Get-AzlSanDuplicate, Test-AzlSanDeclared, Format-AzlSanDuplicate, Get-AzlNodeSpec, Get-AzlNodeReadParameter, Compare-AzlNodeState, Get-AzlNodeWipeItem, Format-AzlWipeDisk, Format-AzlPlan, Invoke-AzlNodeConfiguration
