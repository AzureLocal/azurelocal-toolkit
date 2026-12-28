#Requires -Version 7.0
<#
.SYNOPSIS
    Turns IPv4 DHCP off on every physical adapter of each node and restarts the adapter, so no port keeps an address it gave itself.

.DESCRIPTION
    The standalone form of Part 4 Phase 03 Task 04. The full run (Invoke-AzureLocalOsConfiguration.ps1) does the same in its Network step.

    On every node at the same time, for each physical adapter:
      - the adapter that holds the node's management address is left alone, so the static address and this session stay;
      - the BMC USB adapter (Remote NDIS) is left alone;
      - a disabled adapter is left alone;
      - DHCP is turned off and the adapter is restarted. Without the restart the port keeps its 169.254 address.

    Run it after Task 03 (static management address). A node that has no adapter with its management address is not changed.
    Exit code 0: DHCP is off and no other adapter has an IPv4 address. 1: a node failed or a port still has one.

.PARAMETER InfrastructureFile
    The master infrastructure.yml. Each node's management address is read from it.

.PARAMETER Credential
    The nodes' local administrator. Default: identity.local_admin, the password read through its secret reference.

.PARAMETER Node
    Only these nodes.

.EXAMPLE
    ./Disable-DHCPOnAllAdapters.ps1 -InfrastructureFile ./infrastructure.yml -WhatIf
#>
[CmdletBinding(SupportsShouldProcess)]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingConvertToSecureStringWithPlainText', '', Justification = 'The password was just read through its secret reference and only ever lives in memory; WinRM needs a PSCredential.')]
param(
    [Parameter(Mandatory)][string]$InfrastructureFile,
    [pscredential]$Credential,
    [string[]]$Node
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$common = Join-Path $PSScriptRoot '..' '..' '..' '..' '..' 'common'
Import-Module (Join-Path $common 'infrastructure' 'AzlInfrastructure.psm1')
Import-Module (Join-Path $common 'secrets' 'AzlSecret.psm1')

$infra = Import-AzlInfrastructure -Path $InfrastructureFile
$nodes = @(Get-AzlInfrastructureNode -Infrastructure $infra | Where-Object { -not $Node -or $_.Name -in $Node })
if (-not $nodes.Count) { throw "No matching node in $InfrastructureFile." }
$addresses = @($nodes | ForEach-Object { [string]$_.ManagementIp })
if (@($addresses | Where-Object { -not $_ }).Count) { throw 'Every node needs a management address.' }

if (-not $PSCmdlet.ShouldProcess(($addresses -join ', '), 'Turn DHCP off and restart every adapter except management and BMC USB')) { return }

if (-not $Credential) {
    $admin = $infra['identity']['local_admin']
    $password = ConvertTo-SecureString -String (Get-AzlSecret -Reference $admin['password'] -Infrastructure $infra) -AsPlainText -Force
    $Credential = [pscredential]::new([string]$admin['username'], $password)
}

$failures = @()
$rows = Invoke-Command -ComputerName $addresses -Credential $Credential -Authentication Negotiate -ErrorAction SilentlyContinue -ErrorVariable failures -ArgumentList (, $addresses) -ScriptBlock {
    param([string[]]$ManagementAddress)
    $ErrorActionPreference = 'Stop'
    $management = @(Get-NetIPAddress -AddressFamily IPv4 | Where-Object { $_.IPAddress -in $ManagementAddress } | ForEach-Object InterfaceIndex)
    if (-not $management.Count) { throw "No adapter holds the management address; nothing was changed on $env:COMPUTERNAME." }
    $adapters = @(Get-NetAdapter -Physical |
            Where-Object { $_.InterfaceDescription -notlike '*NDIS*' -and $_.ifIndex -notin $management -and $_.Status -ne 'Disabled' })
    foreach ($adapter in $adapters) {
        Set-NetIPInterface -InterfaceIndex $adapter.ifIndex -AddressFamily IPv4 -Dhcp Disabled
        Restart-NetAdapter -Name $adapter.Name -Confirm:$false
    }
    Start-Sleep -Seconds 30
    foreach ($adapter in $adapters) {
        $interface = Get-NetIPInterface -InterfaceIndex $adapter.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue
        $ip = @(Get-NetIPAddress -InterfaceIndex $adapter.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue | ForEach-Object IPAddress)
        [pscustomobject]@{ Port = $adapter.Name; Dhcp = [string]$interface.Dhcp; IPv4 = $ip -join ',' }
    }
}

$rows | Sort-Object PSComputerName, Port | Format-Table PSComputerName, Port, Dhcp, IPv4 -AutoSize | Out-Host
foreach ($failure in $failures) { Write-Warning $failure.ToString() }
$left = @($rows | Where-Object { $_.IPv4 -or $_.Dhcp -eq 'Enabled' })
if ($failures.Count -or $left.Count) { exit 1 }
exit 0
