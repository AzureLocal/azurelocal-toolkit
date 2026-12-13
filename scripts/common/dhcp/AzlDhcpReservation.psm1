#Requires -Version 7.0
<#
.SYNOPSIS
    The shared logic of the two DHCP reservation tasks of Part 4, phase 01: task 01 (the iDRAC interfaces) and task 03 (the management NICs).

.DESCRIPTION
    Both task pages of the Implementation guide create one DHCP reservation per node from values of infrastructure.yml: a name, the planned IPv4 address, the MAC
    address (the client ID) and a description. Only the source of the values differs. This module holds what is the same:

      Get-AzlDhcpReservationRow   builds the rows (one per node) from the loaded file, and says what is wrong with a row (no MAC, no address, an address outside the
                                  subnet of the network, an address or a MAC used twice).
      ConvertTo-AzlDhcpClientId   a MAC address in the notation of the Windows DHCP Server cmdlets (AA-BB-CC-DD-EE-FF, hyphens).
      Get-AzlDhcpScopeId          the scope ID (the network address) of a CIDR subnet.
      Invoke-AzlDhcpReservation   creates the reservations on a Windows DHCP Server with the DhcpServer module (Get-DhcpServerv4Scope, Get-DhcpServerv4Reservation,
                                  Add-DhcpServerv4Reservation). Never removes or changes a reservation: a reservation that exists with the same address and MAC is left
                                  alone, one that conflicts is reported (the page's troubleshooting says to remove it by hand, then add it again).
      Get-AzlDhcpCustomerRequest  the table the page tells you to send to a customer network team that owns the DHCP server (Customer-managed DHCP tab).
      Invoke-AzlDhcpReservationTask  the whole task: read the file, build the rows, hand off or create, write the evidence report, return the exit code.

    Not here: the FortiGate tab of the pages (FortiOS CLI). It is not implemented because the FortiOS reserved-address syntax was not confirmed against Fortinet's
    own reference for a given FortiOS version (the key of an entry and the fields differ between releases). It is listed as unverified in the scripts.

    Never run live: written from the Microsoft Learn reference of the DhcpServer module and tested with mocks only.

    Seams for tests (Pester mocks them with -ModuleName AzlDhcpReservation): Test-AzlDhcpServerModule, Get-AzlDhcpScopeRecord, Get-AzlDhcpReservationRecord,
    Add-AzlDhcpReservationRecord.

.LINK
    https://learn.microsoft.com/en-us/powershell/module/dhcpserver/add-dhcpserverv4reservation
.LINK
    https://learn.microsoft.com/en-us/powershell/module/dhcpserver/get-dhcpserverv4reservation
.LINK
    https://learn.microsoft.com/en-us/powershell/module/dhcpserver/get-dhcpserverv4scope
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module ([IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', 'infrastructure', 'AzlInfrastructure.psm1')))

function ConvertTo-AzlDhcpClientId {
    <#
    .SYNOPSIS
        A MAC address as the client ID of the Windows DHCP Server cmdlets: six hex pairs, hyphens (AA-BB-CC-DD-EE-FF). $null when the text is not a MAC address.
    .EXAMPLE
        ConvertTo-AzlDhcpClientId '00:00:5E:00:53:01'
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][AllowEmptyString()][string]$MacAddress)
    if ([string]::IsNullOrWhiteSpace($MacAddress)) { return $null }
    $hex = $MacAddress.Trim() -replace '[:\-\.\s]', ''
    if ($hex -notmatch '^[0-9A-Fa-f]{12}$') { return $null }
    return ((0..5 | ForEach-Object { $hex.Substring(2 * $_, 2) }) -join '-').ToUpperInvariant()
}

function ConvertTo-AzlDhcpAddressNumber([string]$Address) {
    $bytes = [System.Net.IPAddress]::Parse($Address).GetAddressBytes()
    [uint64]$bytes[0] * 16777216 + [uint64]$bytes[1] * 65536 + [uint64]$bytes[2] * 256 + [uint64]$bytes[3]
}

function Get-AzlDhcpScopeId {
    <#
    .SYNOPSIS
        The scope ID of a DHCP scope for a CIDR subnet: its network address (192.0.2.0/25 gives 192.0.2.0). $null when the text is not an IPv4 CIDR.
    .EXAMPLE
        Get-AzlDhcpScopeId -Cidr '192.0.2.0/25'
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][AllowEmptyString()][string]$Cidr)
    if ($Cidr -notmatch '^((25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)\.){3}(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)/([0-9]|[12][0-9]|3[0-2])$') { return $null }
    $address, $bits = $Cidr.Split('/')
    $size = [uint64]1 -shl (32 - [int]$bits)
    $value = ConvertTo-AzlDhcpAddressNumber $address
    $network = $value - ($value % $size)
    (3, 2, 1, 0 | ForEach-Object { [string](($network -shr (8 * $_)) -band 0xFF) }) -join '.'
}

function Test-AzlDhcpAddressInSubnet([string]$Address, [string]$Cidr) {
    $scope = Get-AzlDhcpScopeId -Cidr $Cidr
    if (-not $scope) { return $false }
    $size = [uint64]1 -shl (32 - [int]$Cidr.Split('/')[1])
    $first = ConvertTo-AzlDhcpAddressNumber $scope
    $value = ConvertTo-AzlDhcpAddressNumber $Address
    return ($value -ge $first -and $value -lt ($first + $size))
}

function Get-AzlDhcpReservationRow {
    <#
    .SYNOPSIS
        One reservation row per node of the infrastructure file, for the iDRAC interfaces (Kind Idrac) or the management NICs (Kind Management).
    .DESCRIPTION
        Idrac:      address nodes[].bmc.ip_address, MAC nodes[].bmc.mac_address, subnet networking.oob.subnet, name <hostname>-iDRAC,
                    description "iDRAC for <hostname> (Service Tag: <nodes[].serial_number>)".
        Management: address and MAC of the management port (Get-AzlManagementAdapter: nodes[].network_adapters[] with the management role, else
                    nodes[].management), subnet networking.management.subnet, name <hostname>-mgmt, description "Mgmt NIC for <hostname> (Service Tag: ...)".
        -MacAddress supplies a MAC for a node name when the file has none (before the hardware is on site the MAC comes from the order documentation); it does not
        override a MAC the file has. Each row has Problems: what stops the row from being used. Reads the loaded file only.
    .PARAMETER Infrastructure
        The file as read by Import-AzlInfrastructure.
    .PARAMETER Kind
        Idrac or Management.
    .PARAMETER MacAddress
        Optional. A hashtable of node name to MAC address.
    .EXAMPLE
        Get-AzlDhcpReservationRow -Infrastructure $infra -Kind Idrac
    #>
    [CmdletBinding()]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Infrastructure,
        [Parameter(Mandatory)][ValidateSet('Idrac', 'Management')][string]$Kind,
        [System.Collections.IDictionary]$MacAddress = @{}
    )
    $subnetPath = if ($Kind -eq 'Idrac') { 'networking.oob.subnet' } else { 'networking.management.subnet' }
    $subnet = [string](Get-AzlInfrastructureValue -Infrastructure $Infrastructure -Path $subnetPath)
    $rows = [System.Collections.Generic.List[object]]::new()
    foreach ($entry in @(Get-AzlInfrastructureNode -Infrastructure $Infrastructure)) {
        $node = $entry.Node
        $serial = if ($node['serial_number']) { [string]$node['serial_number'] } else { '' }
        $mac = $null; $address = ''
        if ($Kind -eq 'Idrac') {
            $bmc = $node['bmc']
            if ($bmc -is [System.Collections.IDictionary]) {
                $address = if ($bmc['ip_address']) { [string]$bmc['ip_address'] } else { '' }
                $mac = if ($bmc['mac_address']) { [string]$bmc['mac_address'] } else { $null }
            }
            $name = "$($entry.Name)-iDRAC"
            $description = "iDRAC for $($entry.Name) (Service Tag: $serial)"
        }
        else {
            $port = Get-AzlManagementAdapter -Infrastructure $Infrastructure -Node $node
            if ($port) { $address = [string]$port.IpAddress; $mac = $port.MacAddress }
            elseif ($node['management'] -is [System.Collections.IDictionary]) {
                $address = if ($node['management']['ip_address']) { [string]$node['management']['ip_address'] } else { '' }
                $mac = if ($node['management']['mac_address']) { [string]$node['management']['mac_address'] } else { $null }
            }
            $name = "$($entry.Name)-mgmt"
            $description = "Mgmt NIC for $($entry.Name) (Service Tag: $serial)"
        }
        $macSource = 'infrastructure.yml'
        if (-not $mac -and $MacAddress -and $MacAddress.Contains($entry.Name)) { $mac = [string]$MacAddress[$entry.Name]; $macSource = '-MacAddress' }
        $clientId = ConvertTo-AzlDhcpClientId $mac
        $problems = [System.Collections.Generic.List[string]]::new()
        if (-not $mac) { $problems.Add('no MAC address (the file has none and -MacAddress gives none)') }
        elseif (-not $clientId) { $problems.Add("the MAC address '$mac' is not six hex pairs") }
        if (-not $address) { $problems.Add('no planned IPv4 address in the file') }
        elseif ($address -notmatch '^((25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)\.){3}(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)$') { $problems.Add("the address '$address' is not an IPv4 address") }
        elseif ($subnet -and (Get-AzlDhcpScopeId -Cidr $subnet) -and -not (Test-AzlDhcpAddressInSubnet -Address $address -Cidr $subnet)) { $problems.Add("the address $address is outside $subnetPath ($subnet)") }
        if (-not (Get-AzlDhcpScopeId -Cidr $subnet)) { $problems.Add("$subnetPath is not set or is not an IPv4 CIDR (it is the DHCP scope)") }
        $rows.Add([pscustomobject]@{
                Node = $entry.Name; Name = $name; IPAddress = $address; MacAddress = $(if ($clientId) { $clientId.Replace('-', ':') } else { [string]$mac })
                ClientId = $clientId; MacSource = $(if ($mac) { $macSource } else { '' }); Description = $description; ServiceTag = $serial
                Subnet = $subnet; ScopeId = (Get-AzlDhcpScopeId -Cidr $subnet); Problems = [string[]]@($problems)
            })
    }
    # an address or a MAC used by two nodes cannot be reserved twice
    foreach ($group in @($rows | Where-Object { $_.IPAddress } | Group-Object IPAddress | Where-Object Count -GT 1)) { foreach ($r in $group.Group) { $r.Problems = [string[]]@($r.Problems + "the address $($r.IPAddress) is used by $($group.Count) nodes") } }
    foreach ($group in @($rows | Where-Object { $_.ClientId } | Group-Object ClientId | Where-Object Count -GT 1)) { foreach ($r in $group.Group) { $r.Problems = [string[]]@($r.Problems + "the MAC address $($r.MacAddress) is used by $($group.Count) nodes") } }
    return @($rows)
}

# The calls of the DhcpServer module, and the check that it is there, are the seams of the tests.
function Test-AzlDhcpServerModule { [bool](Get-Command -Name Get-DhcpServerv4Scope -ErrorAction SilentlyContinue) }
function Get-AzlDhcpScopeRecord([string]$DhcpServer, [string]$ScopeId) { Get-DhcpServerv4Scope -ComputerName $DhcpServer -ScopeId $ScopeId -ErrorAction Stop }
function Get-AzlDhcpReservationRecord([string]$DhcpServer, [string]$ScopeId) { Get-DhcpServerv4Reservation -ComputerName $DhcpServer -ScopeId $ScopeId -ErrorAction Stop }
function Add-AzlDhcpReservationRecord {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'The caller, Invoke-AzlDhcpReservation, asks ShouldProcess.')]
    param([string]$DhcpServer, [string]$ScopeId, [object]$Row)
    $null = Add-DhcpServerv4Reservation -ComputerName $DhcpServer -ScopeId $ScopeId -IPAddress $Row.IPAddress -ClientId $Row.ClientId -Name $Row.Name -Description $Row.Description -ErrorAction Stop
}

function Invoke-AzlDhcpReservation {
    <#
    .SYNOPSIS
        Creates the reservations of the rows on a Windows DHCP Server. Idempotent; never removes or changes a reservation.
    .DESCRIPTION
        Checks that the scope exists (Get-DhcpServerv4Scope), reads its reservations once (Get-DhcpServerv4Reservation), then for each row:
          AlreadyExists   a reservation with this client ID and this address exists
          Conflict        the client ID is reserved with another address, or the address is reserved for another client ID: nothing is changed
          Created         Add-DhcpServerv4Reservation ran (WouldCreate with -WhatIf)
        Throws when the DhcpServer module is missing or the scope does not exist. Runs as the account that runs the script: the page asks for a DHCP
        Administrator role member.
    .PARAMETER Row
        Rows of Get-AzlDhcpReservationRow without problems.
    .PARAMETER DhcpServer
        The DHCP server (-ComputerName of the cmdlets).
    .PARAMETER ScopeId
        The scope ID the reservations go in.
    .EXAMPLE
        Invoke-AzlDhcpReservation -Row $rows -DhcpServer 'dhcp.contoso.com' -ScopeId 192.0.2.0 -WhatIf
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][object[]]$Row,
        [Parameter(Mandatory)][string]$DhcpServer,
        [Parameter(Mandatory)][string]$ScopeId
    )
    if (-not (Test-AzlDhcpServerModule)) {
        throw 'The DhcpServer module is not installed (Install-WindowsFeature RSAT-DHCP, or run the script on the DHCP server).'
    }
    try { $null = Get-AzlDhcpScopeRecord -DhcpServer $DhcpServer -ScopeId $ScopeId }
    catch { throw "Scope $ScopeId was not found on $DhcpServer (Get-DhcpServerv4Scope): $($_.Exception.Message)" }
    $existing = @(Get-AzlDhcpReservationRecord -DhcpServer $DhcpServer -ScopeId $ScopeId)
    foreach ($r in $Row) {
        $result = [ordered]@{ Node = $r.Node; Name = $r.Name; IPAddress = $r.IPAddress; MacAddress = $r.MacAddress; Action = ''; Detail = '' }
        $sameClient = @($existing | Where-Object { (ConvertTo-AzlDhcpClientId ([string]$_.ClientId)) -eq $r.ClientId })
        $sameAddress = @($existing | Where-Object { [string]$_.IPAddress -eq $r.IPAddress })
        if ($sameClient.Count -gt 0 -and [string]$sameClient[0].IPAddress -eq $r.IPAddress) { $result.Action = 'AlreadyExists'; $result.Detail = "reservation '$($sameClient[0].Name)' already has this address and client ID" }
        elseif ($sameClient.Count -gt 0) { $result.Action = 'Conflict'; $result.Detail = "the client ID is reserved with $($sameClient[0].IPAddress), not $($r.IPAddress); remove it by hand (Remove-DhcpServerv4Reservation) if it is wrong" }
        elseif ($sameAddress.Count -gt 0) { $result.Action = 'Conflict'; $result.Detail = "the address is reserved for client ID $($sameAddress[0].ClientId); remove it by hand (Remove-DhcpServerv4Reservation) if it is wrong" }
        elseif ($PSCmdlet.ShouldProcess("$($r.Name) ($($r.IPAddress), $($r.ClientId)) in scope $ScopeId on $DhcpServer", 'Add the DHCP reservation')) {
            Add-AzlDhcpReservationRecord -DhcpServer $DhcpServer -ScopeId $ScopeId -Row $r
            $result.Action = 'Created'
        }
        else { $result.Action = 'WouldCreate' }
        [pscustomobject]$result
    }
}

function Get-AzlDhcpCustomerRequest {
    <#
    .SYNOPSIS
        The request for the customer network team of the page's Customer-Managed DHCP tab, as Markdown: one table with the MAC, the planned IP, the reservation name,
        the description and the DHCP scope of every node, and the checklist of the page.
    .PARAMETER Row
        Rows of Get-AzlDhcpReservationRow.
    .PARAMETER Title
        The heading of the request.
    .EXAMPLE
        Get-AzlDhcpCustomerRequest -Row $rows -Title 'iDRAC DHCP reservations'
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][object[]]$Row, [Parameter(Mandatory)][string]$Title)
    $text = [System.Text.StringBuilder]::new()
    $null = $text.AppendLine("# $Title").AppendLine()
    $null = $text.AppendLine('Please create these DHCP reservations. Confirm when they exist, and which scope and VLAN they are in.').AppendLine()
    $null = $text.AppendLine('| Node | MAC address | Planned IP | Reservation name | Description | DHCP scope |').AppendLine('| --- | --- | --- | --- | --- | --- |')
    foreach ($r in $Row) { $null = $text.AppendLine("| $($r.Node) | $($r.MacAddress) | $($r.IPAddress) | $($r.Name) | $($r.Description) | $($r.Subnet) |") }
    $null = $text.AppendLine().AppendLine('When they are made, check:').AppendLine()
    foreach ($line in 'every node has one reservation', 'the IP addresses match the table', 'the MAC addresses match the table', 'the names follow the convention <hostname>-iDRAC or <hostname>-mgmt') { $null = $text.AppendLine("- [ ] $line") }
    return $text.ToString()
}

function Invoke-AzlDhcpReservationTask {
    <#
    .SYNOPSIS
        The whole of one DHCP reservation task: read the file, build the rows, then (by -Target) write the hand-off for the network team or create the reservations on a
        Windows DHCP Server, and write the evidence report. Returns the exit code and the rows; the scripts exit with the code.
    .DESCRIPTION
        Target Customer (default): changes nothing on any server. Writes the request for the network team (Markdown) to -ReportDirectory when it is given, and shows it.
        Target WindowsDhcp: creates the reservations with the DhcpServer module on -DhcpServer, in -ScopeId (default: the network address of the subnet of the file).
        -Plan or -WhatIf: reads the scope and its reservations and says what would be created; creates nothing.
        Evidence: <ReportDirectory>/<task>-evidence.json (what was planned and done per node; no secret is in it).
        Exit codes: 0 done (created, already there, planned, or handed off); 1 the DHCP server, its scope or a reservation conflict stopped the run; 2 a value is
        missing or not usable (the file cannot be read, a node has no MAC address or address, WindowsDhcp without -DhcpServer).
    .EXAMPLE
        Invoke-AzlDhcpReservationTask -Kind Idrac -InfrastructureFile ./infrastructure.yml -Target WindowsDhcp -DhcpServer dhcp.contoso.com -Plan
    #>
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'LogPath is read by the nested Write-DhcpLine.')]
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([pscustomobject])]
    param(
        [Parameter(Mandatory)][ValidateSet('Idrac', 'Management')][string]$Kind,
        [Parameter(Mandatory)][string]$InfrastructureFile,
        [ValidateSet('Customer', 'WindowsDhcp')][string]$Target = 'Customer',
        [string]$DhcpServer,
        [string]$ScopeId,
        [System.Collections.IDictionary]$MacAddress = @{},
        [string]$ReportDirectory,
        [switch]$Plan,
        [string]$LogPath
    )
    $task = if ($Kind -eq 'Idrac') { 'dhcp-reservations-idrac' } else { 'dhcp-reservations-management' }
    $started = [datetime]::UtcNow
    $dry = ($Plan.IsPresent -or $WhatIfPreference)
    function Write-DhcpLine([string]$Text) {
        Write-Information -MessageData $Text -InformationAction Continue
        if ($LogPath) { Add-Content -LiteralPath $LogPath -Value ('[{0:yyyy-MM-dd HH:mm:ss}] {1}' -f (Get-Date), $Text) -WhatIf:$false }
    }
    function Complete-DhcpRun([int]$Code, [string]$Why, [object[]]$Rows, [object[]]$Results, [string]$Scope) {
        if ($ReportDirectory) {
            $null = New-Item -ItemType Directory -Force -Path $ReportDirectory -WhatIf:$false
            $evidence = [ordered]@{
                schemaVersion = 1; task = $task; kind = $Kind; target = $Target; mode = $(if ($dry) { 'Plan' } else { 'Apply' })
                dhcpServer = $DhcpServer; scopeId = $Scope; startedUtc = $started.ToString('o', [cultureinfo]::InvariantCulture)
                finishedUtc = [datetime]::UtcNow.ToString('o', [cultureinfo]::InvariantCulture); exitCode = $Code; result = $Why
                nodes = @($Rows | ForEach-Object {
                        $row = $_
                        $done = @($Results | Where-Object { $_.Node -eq $row.Node })
                        [ordered]@{ node = $row.Node; name = $row.Name; ipAddress = $row.IPAddress; macAddress = $row.MacAddress; macSource = $row.MacSource; description = $row.Description
                            problems = @($row.Problems); action = $(if ($done) { $done[0].Action } else { '' }); detail = $(if ($done) { $done[0].Detail } else { '' }) }
                    })
            }
            [IO.File]::WriteAllText([IO.Path]::Combine($ReportDirectory, "$task-evidence.json"), (ConvertTo-Json -InputObject $evidence -Depth 6), [Text.UTF8Encoding]::new($false))
        }
        Write-DhcpLine "Result: $Why (exit code $Code)."
        [pscustomobject]@{ ExitCode = $Code; Why = $Why; Rows = @($Rows); Results = @($Results) }
    }

    try { $infra = Import-AzlInfrastructure -Path $InfrastructureFile -SkipValidation }
    catch { Write-Error "Cannot read the infrastructure file: $($_.Exception.Message)" -ErrorAction Continue; return (Complete-DhcpRun 2 'the infrastructure file cannot be read' @() @() '') }
    $rows = @(Get-AzlDhcpReservationRow -Infrastructure $infra -Kind $Kind -MacAddress $MacAddress)
    if ($rows.Count -eq 0) { Write-DhcpLine 'The file lists no nodes: nothing to do.'; return (Complete-DhcpRun 0 'no nodes in the file: nothing to do' @() @() '') }
    $bad = @($rows | Where-Object { $_.Problems.Count -gt 0 })
    foreach ($r in $bad) { Write-Error "$($r.Node): $($r.Problems -join '; ')" -ErrorAction Continue }
    if ($bad.Count -gt 0) { return (Complete-DhcpRun 2 "$($bad.Count) node(s) have values that cannot be reserved" $rows @() '') }
    $scope = if ($ScopeId) { $ScopeId } else { [string]$rows[0].ScopeId }
    $kindText = if ($Kind -eq 'Idrac') { 'iDRAC' } else { 'management NIC' }
    Write-DhcpLine "DHCP reservations of the $kindText of $($rows.Count) node(s), target $Target, scope $scope$(if ($dry) { ' (plan: nothing is created)' })."
    foreach ($r in $rows) { Write-DhcpLine ('  {0}: {1} {2}{3}' -f $r.Name, $r.IPAddress, $r.MacAddress, $(if ($r.MacSource -eq '-MacAddress') { ' (MAC from -MacAddress)' } else { '' })) }

    if ($Target -eq 'Customer') {
        $request = Get-AzlDhcpCustomerRequest -Row $rows -Title "DHCP reservations for the $kindText interfaces"
        if ($ReportDirectory) {
            $null = New-Item -ItemType Directory -Force -Path $ReportDirectory -WhatIf:$false
            [IO.File]::WriteAllText([IO.Path]::Combine($ReportDirectory, "$task-customer-request.md"), $request, [Text.UTF8Encoding]::new($false))
        }
        Write-DhcpLine $request
        $handed = @($rows | ForEach-Object { [pscustomobject]@{ Node = $_.Node; Action = 'HandedOff'; Detail = 'in the request for the network team' } })
        return (Complete-DhcpRun 0 'the request for the network team is written; nothing was changed on any server' $rows $handed $scope)
    }
    if (-not $DhcpServer) { Write-Error '-DhcpServer is required with -Target WindowsDhcp (the DHCP server is not a key of infrastructure.yml; ask the network team).' -ErrorAction Continue; return (Complete-DhcpRun 2 'no DHCP server given' $rows @() $scope) }
    try { $done = @(Invoke-AzlDhcpReservation -Row $rows -DhcpServer $DhcpServer -ScopeId $scope -WhatIf:$dry) }
    catch { Write-Error $_.Exception.Message -ErrorAction Continue; return (Complete-DhcpRun 1 "the DHCP server could not be used: $($_.Exception.Message)" $rows @() $scope) }
    foreach ($d in $done) { Write-DhcpLine ('  [{0}] {1}: {2}' -f $d.Action, $d.Name, $d.Detail) }
    $conflicts = @($done | Where-Object Action -EQ 'Conflict')
    if ($conflicts.Count -gt 0) { return (Complete-DhcpRun 1 "$($conflicts.Count) reservation(s) conflict with an existing one; nothing was changed for them" $rows $done $scope) }
    return (Complete-DhcpRun 0 "$(@($done | Where-Object Action -In 'Created', 'WouldCreate').Count) to create or created, $(@($done | Where-Object Action -EQ 'AlreadyExists').Count) already there" $rows $done $scope)
}

Export-ModuleMember -Function ConvertTo-AzlDhcpClientId, Get-AzlDhcpScopeId, Get-AzlDhcpReservationRow, Invoke-AzlDhcpReservation, Get-AzlDhcpCustomerRequest, Invoke-AzlDhcpReservationTask
