#Requires -Version 7.0
<#
.SYNOPSIS
    Phase 01 (hardware provisioning), Task 03: creates the DHCP reservations of the in-band management NICs from infrastructure.yml, or writes the request for the network
    team that owns the DHCP server.

.DESCRIPTION
    The page "Task 03: Create DHCP Reservations for Management NICs" reserves, for each node, the planned management address for the MAC address of the management port
    (found by hardware discovery, task 02), so a node has a known address the first time its operating system starts. The page calls the task optional but strongly
    recommended; the address is made static later, in the OS configuration. This script does what the page's Windows DHCP Server tab and Customer-Managed DHCP tab say:

      Target Customer (default)  changes nothing on any server. Builds the table of the Customer-Managed DHCP tab (MAC address, planned IP, reservation name
                                 <hostname>-mgmt, description "Mgmt NIC for <hostname> (Service Tag: <service tag>)", DHCP scope) for the network team, and the checklist.
      Target WindowsDhcp         creates one reservation per node with the DhcpServer module (Get-DhcpServerv4Scope, Get-DhcpServerv4Reservation,
                                 Add-DhcpServerv4Reservation) on -DhcpServer, in the scope of networking.management.subnet (its network address; -ScopeId overrides it).

    Idempotent. A reservation that already has this address and MAC is left alone. A reservation that conflicts (the MAC with another address, or the address for another
    MAC) is reported and left alone, exit code 1: the page's troubleshooting says to remove it by hand (Remove-DhcpServerv4Reservation) and add it again, and this script
    never deletes. -Plan and -WhatIf read the scope and its reservations and change nothing.

    Values come only from infrastructure.yml (read through Import-AzlInfrastructure):
        networking.management.subnet, nodes[].name, nodes[].serial_number
        the management port of each node: nodes[].network_adapters[] (the port with the management role: mac_address, ip_address), else nodes[].management
        (mac_address, ip_address). Get-AzlManagementAdapter reads it, as the other scripts do.
    A node whose management MAC is not in the file yet (task 02 not run) can be given with -MacAddress; a MAC in the file is never replaced by it. The DHCP server is not a
    key of the file: ask the network team.

    The script asks nothing, signs in nowhere, and runs the DhcpServer cmdlets as the account that runs it (the page asks for a DHCP Administrator role member).

    NOT IMPLEMENTED, UNVERIFIED: the FortiGate DHCP tab of the page (FortiOS web UI and CLI). The FortiOS reserved-address syntax (the key of an entry, the fields) was not
    confirmed in Fortinet's reference for one FortiOS version, so no FortiOS command is written. Make that reservation by hand from the page.
    NEVER RUN LIVE: written from the Microsoft Learn reference of the DhcpServer module and tested with mocks only.

    Evidence: with -ReportDirectory, dhcp-reservations-management-evidence.json (per node: the values, the action, the detail) and, for Customer,
    dhcp-reservations-management-customer-request.md.

    Exit codes: 0 done, planned or handed off; 1 the DHCP server or its scope could not be used, or a reservation conflicts; 2 a value is missing or not usable (the file
    cannot be read, a node has no management MAC address or address, an address outside the subnet or used twice, WindowsDhcp without -DhcpServer).

.PARAMETER InfrastructureFile
    The master infrastructure.yml (schema 5). Only the keys above are read; the whole file is not validated here.
.PARAMETER Target
    Customer (default) or WindowsDhcp.
.PARAMETER DhcpServer
    With WindowsDhcp: the DHCP server (a name or an address).
.PARAMETER ScopeId
    With WindowsDhcp: the scope ID. Default: the network address of networking.management.subnet.
.PARAMETER MacAddress
    Optional. A hashtable of node name to management MAC address, for a node whose file entry has none (@{ 'azl-n01' = '00:00:5E:00:53:01' }).
.PARAMETER ReportDirectory
    Optional. The folder for the evidence report and the customer request. It is created. Keep it out of the repository.
.PARAMETER Plan
    Same as -WhatIf: read the DHCP server, create nothing.
.PARAMETER LogPath
    Optional. Also append the progress lines to this file. Keep it out of the repository.

.EXAMPLE
    ./Invoke-DhcpReservationsMgmt-Orchestrated.ps1 -InfrastructureFile ./infrastructure.yml -ReportDirectory ./out

    Writes the request for the network team. Changes nothing.
.EXAMPLE
    ./Invoke-DhcpReservationsMgmt-Orchestrated.ps1 -InfrastructureFile ./infrastructure.yml -Target WindowsDhcp -DhcpServer dhcp.contoso.com -Plan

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

$run = Invoke-AzlDhcpReservationTask -Kind Management -InfrastructureFile $InfrastructureFile -Target $Target -DhcpServer $DhcpServer -ScopeId $ScopeId -MacAddress $MacAddress `
    -ReportDirectory $ReportDirectory -Plan:$Plan -LogPath $LogPath -WhatIf:($Plan.IsPresent -or $WhatIfPreference)
$run.Results
exit $run.ExitCode
