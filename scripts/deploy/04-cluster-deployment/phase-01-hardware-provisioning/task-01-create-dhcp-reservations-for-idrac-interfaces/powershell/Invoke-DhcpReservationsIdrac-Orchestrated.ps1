#Requires -Version 7.0
<#
.SYNOPSIS
    Phase 01 (hardware provisioning), Task 01: creates the DHCP reservations of the iDRAC (out-of-band) interfaces from infrastructure.yml, or writes the request for the
    network team that owns the DHCP server.

.DESCRIPTION
    The page "Task 01: Create DHCP Reservations for iDRAC Interfaces" reserves, for each node, the planned iDRAC address for the iDRAC MAC address before the hardware is
    powered on, so each iDRAC gets the same address from its first start. This script does what the page's Windows DHCP Server tab and Customer-Managed DHCP tab say:

      Target Customer (default)  changes nothing on any server. Builds the table of the Customer-Managed DHCP tab (MAC address, planned IP, reservation name
                                 <hostname>-iDRAC, description "iDRAC for <hostname> (Service Tag: <service tag>)", DHCP scope) for the network team, and the checklist.
      Target WindowsDhcp         creates one reservation per node with the DhcpServer module (Get-DhcpServerv4Scope, Get-DhcpServerv4Reservation,
                                 Add-DhcpServerv4Reservation) on -DhcpServer, in the scope of networking.oob.subnet (its network address; -ScopeId overrides it).

    Idempotent. A reservation that already has this address and MAC is left alone. A reservation that conflicts (the MAC with another address, or the address for another
    MAC) is reported and left alone, exit code 1: the page's troubleshooting says to remove it by hand (Remove-DhcpServerv4Reservation) and add it again, and this script
    never deletes. -Plan and -WhatIf read the scope and its reservations and change nothing.

    Values come only from infrastructure.yml (read through Import-AzlInfrastructure):
        networking.oob.subnet, nodes[].name, nodes[].serial_number, nodes[].bmc.ip_address, nodes[].bmc.mac_address
    The iDRAC MAC address is a key of the file once hardware discovery (task 02) or you have written it. Before the hardware is on site, give it from the order
    documentation with -MacAddress; a MAC in the file is never replaced by it. The DHCP server is not a key of the file: ask the network team.

    The script asks nothing, signs in nowhere, and runs the DhcpServer cmdlets as the account that runs it (the page asks for a DHCP Administrator role member).

    NOT IMPLEMENTED, UNVERIFIED: the FortiGate DHCP tab of the page (FortiOS web UI and CLI). The FortiOS reserved-address syntax (the key of an entry, the fields) was not
    confirmed in Fortinet's reference for one FortiOS version, so no FortiOS command is written. Make that reservation by hand from the page.
    NEVER RUN LIVE: written from the Microsoft Learn reference of the DhcpServer module and tested with mocks only.

    Evidence: with -ReportDirectory, dhcp-reservations-idrac-evidence.json (per node: the values, the action, the detail) and, for Customer,
    dhcp-reservations-idrac-customer-request.md.

    Exit codes: 0 done, planned or handed off; 1 the DHCP server or its scope could not be used, or a reservation conflicts; 2 a value is missing or not usable (the file
    cannot be read, a node has no MAC address or iDRAC address, an address outside the subnet or used twice, WindowsDhcp without -DhcpServer).

.PARAMETER InfrastructureFile
    The master infrastructure.yml (schema 5). Only the keys above are read; the whole file is not validated here.
.PARAMETER Target
    Customer (default) or WindowsDhcp.
.PARAMETER DhcpServer
    With WindowsDhcp: the DHCP server (a name or an address).
.PARAMETER ScopeId
    With WindowsDhcp: the scope ID. Default: the network address of networking.oob.subnet.
.PARAMETER MacAddress
    Optional. A hashtable of node name to iDRAC MAC address, for a node whose file entry has none (@{ 'azl-n01' = '00:00:5E:00:53:11' }).
.PARAMETER ReportDirectory
    Optional. The folder for the evidence report and the customer request. It is created. Keep it out of the repository.
.PARAMETER Plan
    Same as -WhatIf: read the DHCP server, create nothing.
.PARAMETER LogPath
    Optional. Also append the progress lines to this file. Keep it out of the repository.

.EXAMPLE
    ./Invoke-DhcpReservationsIdrac-Orchestrated.ps1 -InfrastructureFile ./infrastructure.yml -ReportDirectory ./out

    Writes the request for the network team. Changes nothing.
.EXAMPLE
    ./Invoke-DhcpReservationsIdrac-Orchestrated.ps1 -InfrastructureFile ./infrastructure.yml -Target WindowsDhcp -DhcpServer dhcp.contoso.com -Plan

    Shows which reservations would be created. Creates nothing.

.LINK
    https://learn.microsoft.com/en-us/powershell/module/dhcpserver/add-dhcpserverv4reservation
.LINK
    https://learn.microsoft.com/en-us/powershell/module/dhcpserver/get-dhcpserverv4reservation
.LINK
    https://learn.microsoft.com/en-us/powershell/module/dhcpserver/get-dhcpserverv4scope
#>
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][string]$InfrastructureFile,
    [ValidateSet('Customer', 'WindowsDhcp')][string]$Target = 'Customer',
    [string]$DhcpServer,
    [string]$ScopeId,
    [hashtable]$MacAddress = @{},
    [string]$ReportDirectory,
    [switch]$Plan,
    [string]$LogPath
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module ([IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..', '..', '..', '..', 'common', 'dhcp', 'AzlDhcpReservation.psm1'))) -Force

$run = Invoke-AzlDhcpReservationTask -Kind Idrac -InfrastructureFile $InfrastructureFile -Target $Target -DhcpServer $DhcpServer -ScopeId $ScopeId -MacAddress $MacAddress `
    -ReportDirectory $ReportDirectory -Plan:$Plan -LogPath $LogPath -WhatIf:($Plan.IsPresent -or $WhatIfPreference)
$run.Results
exit $run.ExitCode
