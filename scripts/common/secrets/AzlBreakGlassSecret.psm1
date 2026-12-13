#Requires -Version 7.0
<#
.SYNOPSIS
    Generates the password of the break-glass account into the Key Vault, when the secret its reference names does not exist yet (DC-071).

.DESCRIPTION
    The password of identity.active_directory.break_glass_account.password is a keyvault:// reference. New-ADAccounts.ps1 reads it; until now
    someone had to put the secret there by hand. New-AzlBreakGlassSecret makes it, under these rules:

      * only with -GeneratePassword. Without the switch nothing is generated and nothing is called in Azure;
      * only when the secret does not exist. An existing secret (any version, enabled or disabled) is never overwritten: the function stops
        with an error that names the reference;
      * the reference must be a keyvault:// reference of a vault listed under key_vaults (the resolver's rule); env://, file:// and
        command:// references are not written;
      * the password is random (System.Security.Cryptography.RandomNumberGenerator), at least 32 characters, with an upper case letter, a
        lower case letter, a digit and a symbol, and none of the characters & | < > ^ % " ' ` \ that the Azure CLI and cmd.exe read as syntax;
      * the value is held in a SecureString and handed to Set-AzKeyVaultSecret. It is never printed, returned, logged or put in a message.
        The function returns the reference, the action and the length.

    -WhatIf stops before the secret is written. It still checks (read only) that the secret is not there yet.

    Access: the signed-in identity needs Key Vault Secrets Officer on the vault. Az.KeyVault is used (as the resolver does); the sign-in
    is Connect-AzAccount, made by the caller.

    Errors are exceptions whose Data holds AzlSecretError (category) and AzlExit (2 a wrong input, 1 a failed call).
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module ([IO.Path]::Combine($PSScriptRoot, 'AzlSecret.psm1'))
Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', 'infrastructure', 'AzlInfrastructure.psm1'))

$script:KeyVaultForm = '^keyvault://(?<vault>[A-Za-z][A-Za-z0-9-]{1,22}[A-Za-z0-9])/(?<secret>[A-Za-z0-9-]{1,127})\z'
$script:Upper = 'ABCDEFGHJKLMNPQRSTUVWXYZ'
$script:Lower = 'abcdefghijkmnopqrstuvwxyz'
$script:Digit = '23456789'
$script:Symbol = '!#*-_+=?@.'
$script:MinimumLength = 32

function Stop-AzlBreakGlass {
    [Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Throws an error; changes no system state.')]
    param([Parameter(Mandatory)][string]$Category, [Parameter(Mandatory)][string]$Message, [int]$Exit = 1)
    $e = [System.InvalidOperationException]::new($Message)
    $e.Data['AzlSecretError'] = $Category
    $e.Data['AzlExit'] = $Exit
    throw $e
}

function Get-AzlRandomIndex([int]$Count) { [System.Security.Cryptography.RandomNumberGenerator]::GetInt32($Count) }

function New-AzlRandomPassword {
    <#
    .SYNOPSIS
        A random password as a SecureString: at least 32 characters, with an upper case letter, a lower case letter, a digit and a symbol.
    .PARAMETER Length
        32 to 128. Default 40.
    #>
    [CmdletBinding()]
    [OutputType([securestring])]
    param([ValidateRange(32, 128)][int]$Length = 40)
    $all = $script:Upper + $script:Lower + $script:Digit + $script:Symbol
    $chars = [System.Collections.Generic.List[char]]::new()
    foreach ($class in $script:Upper, $script:Lower, $script:Digit, $script:Symbol) { $chars.Add($class[(Get-AzlRandomIndex $class.Length)]) }
    while ($chars.Count -lt $Length) { $chars.Add($all[(Get-AzlRandomIndex $all.Length)]) }
    for ($i = $chars.Count - 1; $i -gt 0; $i--) {
        $j = Get-AzlRandomIndex ($i + 1)
        $t = $chars[$i]; $chars[$i] = $chars[$j]; $chars[$j] = $t
    }
    $secure = [System.Security.SecureString]::new()
    foreach ($c in $chars) { $secure.AppendChar($c) }
    $secure.MakeReadOnly()
    return $secure
}

function Test-AzlKeyVaultSecretPresent {
    # $true when the vault holds a secret of that name (read only). An Az error is not turned into "absent".
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory)][string]$VaultName, [Parameter(Mandatory)][string]$Name)
    if (-not (Get-Command -Name Get-AzKeyVaultSecret -ErrorAction SilentlyContinue)) { Stop-AzlBreakGlass -Category NotConfigured -Message 'The Az.KeyVault module is not installed (Install-Module Az.KeyVault).' -Exit 2 }
    try { $item = Get-AzKeyVaultSecret -VaultName $VaultName -Name $Name -ErrorAction Stop }
    catch {
        $text = [string]$_.Exception.Message
        if ($text -match 'SecretNotFound|secret.{0,40}(was )?not found') { return $false }
        if ($text -match 'Forbidden|AccessDenied|not authorized|does not have|\b403\b') { Stop-AzlBreakGlass -Category AccessDenied -Message "Access to vault $VaultName was denied. The signed-in identity needs Key Vault Secrets Officer on it." }
        if ($text -match 'Connect-AzAccount|Unauthorized|AADSTS|no Azure context|\b401\b') { Stop-AzlBreakGlass -Category NotSignedIn -Message 'The Azure sign-in is missing or expired. Run Connect-AzAccount.' }
        Stop-AzlBreakGlass -Category KeyVaultError -Message "Key Vault returned an error for vault $VaultName (exception type $($_.Exception.GetType().Name))."
    }
    return [bool]$item
}

function Set-AzlKeyVaultSecretValue {
    # Writes the secret. Only New-AzlBreakGlassSecret calls it, after the checks. The message never holds the value.
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][string]$VaultName, [Parameter(Mandatory)][string]$Name, [Parameter(Mandatory)][securestring]$Value)
    if (-not $PSCmdlet.ShouldProcess("$VaultName/$Name", 'Set the secret')) { return }
    try { [void](Set-AzKeyVaultSecret -VaultName $VaultName -Name $Name -SecretValue $Value -ErrorAction Stop) }
    catch { Stop-AzlBreakGlass -Category KeyVaultError -Message "The secret $Name could not be written to vault $VaultName (exception type $($_.Exception.GetType().Name))." }
}

function New-AzlBreakGlassSecret {
    <#
    .SYNOPSIS
        Generates the break-glass password into the vault when the secret does not exist. Never overwrites, never shows the value.
    .PARAMETER Infrastructure
        The loaded infrastructure file (Import-AzlInfrastructure).
    .PARAMETER GeneratePassword
        Required. The explicit order to generate. Without it the function stops and does nothing.
    .PARAMETER Length
        32 to 128. Default 40.
    .OUTPUTS
        Reference, Vault, Secret, Action (Created, WouldCreate), Length. Never the value.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][System.Collections.IDictionary]$Infrastructure,
        [switch]$GeneratePassword,
        [ValidateRange(32, 128)][int]$Length = 40
    )
    $key = 'identity.active_directory.break_glass_account.password'
    $reference = [string](Get-AzlInfrastructureValue -Infrastructure $Infrastructure -Path $key)
    if (-not $reference.Trim()) { Stop-AzlBreakGlass -Category NotConfigured -Message "$key is empty. Set it to keyvault://<vault>/<secret> first." -Exit 2 }
    $reference = $reference.Trim()
    if (-not $GeneratePassword) {
        Stop-AzlBreakGlass -Category NotRequested -Message "Nothing was generated. Run again with -GeneratePassword to create the secret $reference when it does not exist." -Exit 2
    }
    $m = [regex]::Match($reference, $script:KeyVaultForm, [Text.RegularExpressions.RegexOptions]::IgnoreCase)
    if (-not $m.Success) { Stop-AzlBreakGlass -Category InvalidReference -Message "$key ($($reference.Length) characters) is not a keyvault://<vault>/<secret> reference. Only a Key Vault secret is generated here." -Exit 2 }
    $vault = $m.Groups['vault'].Value
    $secretName = $m.Groups['secret'].Value
    $listed = @(Get-AzlInfrastructureValue -Infrastructure $Infrastructure -Path 'key_vaults' | ForEach-Object { $_ } | Where-Object { $_ -is [System.Collections.IDictionary] -and $_.Contains('name') } | ForEach-Object { [string]$_['name'] })
    if ($vault -notin $listed) { Stop-AzlBreakGlass -Category VaultNotListed -Message "$reference names vault $vault, which is not listed under key_vaults in the infrastructure file. Add the vault there first." -Exit 2 }

    if (Test-AzlKeyVaultSecretPresent -VaultName $vault -Name $secretName) {
        Stop-AzlBreakGlass -Category SecretExists -Message "The secret $secretName already exists in vault $vault ($reference). It is never overwritten: rotate it on purpose, outside this script."
    }
    $action = 'WouldCreate'
    if ($PSCmdlet.ShouldProcess("$vault/$secretName", "Generate a $Length character random password for the break-glass account and store it as a new secret")) {
        $password = New-AzlRandomPassword -Length $Length
        Set-AzlKeyVaultSecretValue -VaultName $vault -Name $secretName -Value $password -Confirm:$false
        $password.Dispose()
        $action = 'Created'
    }
    [pscustomobject][ordered]@{ Reference = $reference; Vault = $vault; Secret = $secretName; Action = $action; Length = $Length }
}

Export-ModuleMember -Function New-AzlBreakGlassSecret, New-AzlRandomPassword, Test-AzlKeyVaultSecretPresent, Set-AzlKeyVaultSecretValue
