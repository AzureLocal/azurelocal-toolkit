#Requires -Version 7.0
<#
.SYNOPSIS
    Turns Remote Desktop on (or off) on the nodes of a deployed Azure Local instance with Enable-ASRemoteDesktop.

.DESCRIPTION
    For operations. Azure Local disables Remote Desktop when a deployment completes, and an update can disable it again.
    This script runs Microsoft's Enable-ASRemoteDesktop (or, with -Disable, Disable-ASRemoteDesktop) on every node over
    PowerShell remoting, then checks from this host whether TCP 3389 answers.

    Microsoft Learn, "Deploy Azure Local using the Azure portal", Enable RDP:
    https://learn.microsoft.com/azure/azure-local/deploy/deploy-via-portal?view=azloc-2611#post-deployment-tasks
    Learn recommends keeping Remote Desktop off when it is not needed.

    The commands exist only on a deployed instance. A node that does not have them is reported and not changed. The script
    writes no registry value and changes no firewall rule of its own.

    To have Azure turn Remote Desktop back on by itself, see New-RdpRemediationPolicy.ps1 in this folder.

    Exit codes: 0 every node ran the command; 1 a node could not be reached, has no such command or the command failed.

.PARAMETER InfrastructureFile
    The master infrastructure.yml. Each node's management address is read from it.

.PARAMETER Credential
    An account with local administrator rights on the nodes. Default: identity.local_admin, the password read through its
    secret reference (sign in with Connect-AzAccount first).

.PARAMETER Node
    Only these nodes.

.PARAMETER Disable
    Turn Remote Desktop off instead.

.EXAMPLE
    ./Set-AzlRemoteDesktop.ps1 -InfrastructureFile ./infrastructure.yml

.EXAMPLE
    ./Set-AzlRemoteDesktop.ps1 -InfrastructureFile ./infrastructure.yml -Disable -Node node-01
#>
[CmdletBinding(SupportsShouldProcess)]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingConvertToSecureStringWithPlainText', '', Justification = 'The password was just read through its secret reference and only ever lives in memory; WinRM needs a PSCredential.')]
param(
    [Parameter(Mandatory)][string]$InfrastructureFile,
    [pscredential]$Credential,
    [string[]]$Node,
    [switch]$Disable
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$common = Join-Path $PSScriptRoot '..' '..'
Import-Module (Join-Path $common 'infrastructure' 'AzlInfrastructure.psm1')
Import-Module (Join-Path $common 'secrets' 'AzlSecret.psm1')

$infra = Import-AzlInfrastructure -Path $InfrastructureFile
$nodes = @(Get-AzlInfrastructureNode -Infrastructure $infra | Where-Object { -not $Node -or $_.Name -in $Node })
if (-not $nodes.Count) { throw "No matching node in $InfrastructureFile." }
$addresses = @($nodes | ForEach-Object { [string]$_.ManagementIp })
if (@($addresses | Where-Object { -not $_ }).Count) { throw 'Every node needs a management address.' }

$command = if ($Disable) { 'Disable-ASRemoteDesktop' } else { 'Enable-ASRemoteDesktop' }
if (-not $PSCmdlet.ShouldProcess(($addresses -join ', '), "Run $command")) { return }

if (-not $Credential) {
    $admin = $infra['identity']['local_admin']
    $password = ConvertTo-SecureString -String (Get-AzlSecret -Reference $admin['password'] -Infrastructure $infra) -AsPlainText -Force
    $Credential = [pscredential]::new([string]$admin['username'], $password)
}

$failures = @()
$rows = @(Invoke-Command -ComputerName $addresses -Credential $Credential -Authentication Negotiate -ErrorAction SilentlyContinue -ErrorVariable failures -ArgumentList $command -ScriptBlock {
        param([string]$Command)
        $result = 'done'
        if (-not (Get-Command $Command -ErrorAction SilentlyContinue)) { $result = "$Command is not on this node" }
        else {
            try { & $Command -ErrorAction Stop | Out-Null }
            catch { $result = "failed: $($_.Exception.Message)" }
        }
        [pscustomobject]@{ Name = $env:COMPUTERNAME; Result = $result }
    })

$report = foreach ($row in $rows) {
    [pscustomobject]@{
        Node    = $row.Name
        Address = $row.PSComputerName
        Result  = $row.Result
        Port3389 = Test-NetConnection -ComputerName $row.PSComputerName -Port 3389 -InformationLevel Quiet -WarningAction SilentlyContinue
    }
}
$report | Sort-Object Node | Format-Table -AutoSize | Out-Host
foreach ($failure in $failures) { Write-Warning $failure.ToString() }
if ($failures.Count -or $rows.Count -ne $addresses.Count -or @($rows | Where-Object Result -NE 'done').Count) { exit 1 }
exit 0
