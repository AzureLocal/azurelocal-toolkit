#Requires -Version 7.0
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
# New-AzlBreakGlassSecret (DC-071): generates the break-glass password into the vault only when asked, only when the secret does not exist,
# and never shows the value. The two Key Vault calls are mocked: no Azure, no vault and no sign-in is used.
# Run: Import-Module Pester -RequiredVersion 5.9.1; Invoke-Pester ./tests/secrets/BreakGlassSecret.Tests.ps1
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Pester scopes.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingConvertToSecureStringWithPlainText', '', Justification = 'Tests read back a made-up value.')]
param()

BeforeAll {
    $script:Repo = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..'))
    Import-Module ([IO.Path]::Combine($script:Repo, 'scripts', 'common', 'secrets', 'AzlBreakGlassSecret.psm1')) -Force
    function New-Infra([string]$Reference = 'keyvault://kv-iic-mgmt-01/bg-password') {
        [ordered]@{
            key_vaults = @([ordered]@{ name = 'kv-iic-mgmt-01' })
            identity   = [ordered]@{ active_directory = [ordered]@{ break_glass_account = [ordered]@{ username = 'adm-azl-bg-01'; password = $Reference } } }
        }
    }
    function Get-Thrown([scriptblock]$Block) { try { & $Block } catch { $_ } }
    function ConvertTo-Plain([securestring]$Secure) {
        $p = [Runtime.InteropServices.Marshal]::SecureStringToBSTR($Secure)
        try { [Runtime.InteropServices.Marshal]::PtrToStringBSTR($p) } finally { [Runtime.InteropServices.Marshal]::ZeroFreeBSTR($p) }
    }
}

Describe 'New-AzlRandomPassword' {
    It 'makes at least 32 characters by default and honours -Length' {
        (ConvertTo-Plain (New-AzlRandomPassword)).Length | Should -BeGreaterOrEqual 32
        (ConvertTo-Plain (New-AzlRandomPassword -Length 64)).Length | Should -Be 64
    }
    It 'refuses a length under 32' {
        { New-AzlRandomPassword -Length 31 } | Should -Throw
    }
    It 'holds an upper case letter, a lower case letter, a digit and a symbol, and no character the Azure CLI reads as syntax' {
        1..25 | ForEach-Object {
            $p = ConvertTo-Plain (New-AzlRandomPassword)
            $p | Should -Match '[A-Z]'
            $p | Should -Match '[a-z]'
            $p | Should -Match '[0-9]'
            $p | Should -Match '[!#*\-_+=?@.]'
            $p | Should -Not -Match '[&|<>^%"''`\\\s]'
        }
    }
    It 'does not repeat' {
        $set = 1..20 | ForEach-Object { ConvertTo-Plain (New-AzlRandomPassword) }
        @($set | Select-Object -Unique) | Should -HaveCount 20
    }
}

Describe 'New-AzlBreakGlassSecret' {
    BeforeEach {
        $script:Written = [System.Collections.Generic.List[object]]::new()
        $global:BreakGlassTestWritten = $script:Written
        Mock -ModuleName AzlBreakGlassSecret Test-AzlKeyVaultSecretPresent { $false }
        Mock -ModuleName AzlBreakGlassSecret Set-AzlKeyVaultSecretValue { $global:BreakGlassTestWritten.Add([pscustomobject]@{ Vault = $VaultName; Name = $Name; Plain = [pscredential]::new("x", $Value).GetNetworkCredential().Password }) }
    }

    It 'writes nothing and asks Azure nothing without -GeneratePassword (exit 2)' {
        $e = Get-Thrown { New-AzlBreakGlassSecret -Infrastructure (New-Infra) }
        $e.Exception.Data['AzlExit'] | Should -Be 2
        $e.Exception.Message | Should -Match 'GeneratePassword'
        Should -Invoke -ModuleName AzlBreakGlassSecret Test-AzlKeyVaultSecretPresent -Times 0 -Exactly
        Should -Invoke -ModuleName AzlBreakGlassSecret Set-AzlKeyVaultSecretValue -Times 0 -Exactly
    }

    It 'creates the secret when it does not exist, and returns no value' {
        $r = New-AzlBreakGlassSecret -Infrastructure (New-Infra) -GeneratePassword
        $r.Action | Should -Be 'Created'
        $r.Vault | Should -Be 'kv-iic-mgmt-01'
        $r.Secret | Should -Be 'bg-password'
        $script:Written | Should -HaveCount 1
        $script:Written[0].Plain.Length | Should -BeGreaterOrEqual 32
        ($r | ConvertTo-Json -Depth 4) | Should -Not -Match ([regex]::Escape($script:Written[0].Plain))
    }

    It 'never prints the value to any stream' {
        $all = New-AzlBreakGlassSecret -Infrastructure (New-Infra) -GeneratePassword *>&1 | Out-String
        $all | Should -Not -Match ([regex]::Escape($script:Written[0].Plain))
    }

    It 'refuses to overwrite an existing secret (exit 1) and names no value' {
        Mock -ModuleName AzlBreakGlassSecret Test-AzlKeyVaultSecretPresent { $true }
        $e = Get-Thrown { New-AzlBreakGlassSecret -Infrastructure (New-Infra) -GeneratePassword }
        $e.Exception.Data['AzlExit'] | Should -Be 1
        $e.Exception.Data['AzlSecretError'] | Should -Be 'SecretExists'
        $e.Exception.Message | Should -Match 'never overwritten'
        $script:Written | Should -HaveCount 0
    }

    It 'under -WhatIf checks the secret but writes nothing' {
        $r = New-AzlBreakGlassSecret -Infrastructure (New-Infra) -GeneratePassword -WhatIf
        $r.Action | Should -Be 'WouldCreate'
        Should -Invoke -ModuleName AzlBreakGlassSecret Test-AzlKeyVaultSecretPresent -Times 1 -Exactly
        Should -Invoke -ModuleName AzlBreakGlassSecret Set-AzlKeyVaultSecretValue -Times 0 -Exactly
    }

    It 'refuses a reference that is not keyvault:// (exit 2) without echoing it' {
        $e = Get-Thrown { New-AzlBreakGlassSecret -Infrastructure (New-Infra 'env://BG_PASSWORD') -GeneratePassword }
        $e.Exception.Data['AzlExit'] | Should -Be 2
        $e.Exception.Message | Should -Not -Match 'BG_PASSWORD'
    }

    It 'refuses a vault that is not listed under key_vaults (exit 2)' {
        $e = Get-Thrown { New-AzlBreakGlassSecret -Infrastructure (New-Infra 'keyvault://kv-other-01/bg-password') -GeneratePassword }
        $e.Exception.Data['AzlExit'] | Should -Be 2
        $e.Exception.Data['AzlSecretError'] | Should -Be 'VaultNotListed'
    }

    It 'refuses an empty reference (exit 2)' {
        $infra = New-Infra
        $infra.identity.active_directory.break_glass_account.password = ''
        $e = Get-Thrown { New-AzlBreakGlassSecret -Infrastructure $infra -GeneratePassword }
        $e.Exception.Data['AzlExit'] | Should -Be 2
    }

    It 'refuses a length under 32' {
        { New-AzlBreakGlassSecret -Infrastructure (New-Infra) -GeneratePassword -Length 16 } | Should -Throw
    }
}

AfterAll { Remove-Variable -Name BreakGlassTestWritten -Scope Global -ErrorAction SilentlyContinue }

Describe 'New-BreakGlassSecret.ps1' {
    BeforeAll {
        $script:Script = [IO.Path]::Combine($script:Repo, 'scripts', 'deploy', '03-onprem-readiness', 'phase-01-active-directory', 'task-04-service-admin-accounts', 'powershell', 'New-BreakGlassSecret.ps1')
    }
    It 'exits 2 without -GeneratePassword and never reaches Azure' {
        $f = Join-Path $TestDrive 'infra.yml'
        [IO.File]::WriteAllText($f, "key_vaults:`n  - name: kv-iic-mgmt-01`nidentity:`n  active_directory:`n    break_glass_account:`n      username: adm-azl-bg-01`n      password: keyvault://kv-iic-mgmt-01/bg-password`n")
        $out = & pwsh -NoProfile -File $script:Script -InfrastructureFile $f 2>&1 | Out-String
        $LASTEXITCODE | Should -Be 2
        $out | Should -Match 'GeneratePassword'
    }
    It 'has the standard lines and supports -WhatIf' {
        $text = Get-Content -LiteralPath $script:Script -Raw
        $text | Should -Match '(?m)^#Requires -Version 7\.0'
        $text | Should -Match 'Set-StrictMode -Version Latest'
        $text | Should -Match "\`$ErrorActionPreference = 'Stop'"
        $text | Should -Match 'SupportsShouldProcess'
    }
}
