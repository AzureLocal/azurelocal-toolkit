<#
.SYNOPSIS
    Generates the password of the break-glass account into the Key Vault, when the secret its reference names does not exist yet.

.DESCRIPTION
    Phase 01 (Active Directory), Task 04, before New-ADAccounts.ps1 creates the break-glass account (DC-071). The password of
    identity.active_directory.break_glass_account.password is a keyvault:// reference. This script makes the secret behind it:

      * only with -GeneratePassword (without it nothing is generated and nothing is called in Azure);
      * only when the secret does not exist: an existing secret is never overwritten (exit 1);
      * 32 or more random characters (default 40), made with a cryptographic random generator;
      * the value is never printed, logged, returned or put in a message.

    -WhatIf checks that the secret is absent (read only) and stops before it is written.

    Needs the Az.KeyVault module and a sign-in (Connect-AzAccount) with Key Vault Secrets Officer on the vault. The script signs in nowhere.
    Values come only from infrastructure.yml (Import-AzlInfrastructure): key_vaults[].name and
    identity.active_directory.break_glass_account.password.

    Exit codes: 0 the secret was created (or would be, under -WhatIf); 1 the secret exists, or Key Vault could not be reached or written;
    2 an input is wrong (no -GeneratePassword, a reference that is not keyvault://, a vault that is not listed).

.PARAMETER InfrastructureFile
    The master infrastructure.yml (schema 5).

.PARAMETER GeneratePassword
    Required to generate. The explicit order.

.PARAMETER Length
    32 to 128 characters. Default 40.

.EXAMPLE
    ./New-BreakGlassSecret.ps1 -InfrastructureFile ./infrastructure.yml -GeneratePassword -WhatIf
#>
#Requires -Version 7.0
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][string]$InfrastructureFile,
    [switch]$GeneratePassword,
    [ValidateRange(32, 128)][int]$Length = 40
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$common = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..', '..', '..', '..', 'common'))
Import-Module ([IO.Path]::Combine($common, 'infrastructure', 'AzlInfrastructure.psm1')) -Force
Import-Module ([IO.Path]::Combine($common, 'secrets', 'AzlBreakGlassSecret.psm1')) -Force

try { $infra = Import-AzlInfrastructure -Path $InfrastructureFile -SkipValidation }
catch { Write-Error "Cannot read the infrastructure file: $($_.Exception.Message)" -ErrorAction Continue; exit 2 }

try { $result = New-AzlBreakGlassSecret -Infrastructure $infra -GeneratePassword:$GeneratePassword -Length $Length -WhatIf:$WhatIfPreference }
catch {
    $code = if ($_.Exception.Data.Contains('AzlExit')) { [int]$_.Exception.Data['AzlExit'] } else { 1 }
    Write-Error $_.Exception.Message -ErrorAction Continue
    exit $code
}
Write-Information ("[{0}] {1} ({2} characters; the value is not shown)" -f $result.Action, $result.Reference, $result.Length) -InformationAction Continue
$result
exit 0
