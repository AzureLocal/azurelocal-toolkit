#Requires -Version 7.0
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }, powershell-yaml
# Phase 03 (RBAC and permissions), task 01: New-AzureLocalDeploymentServicePrincipal.ps1 creates the deployment service principal with a federated credential
# or a certificate in the platform Key Vault, and refuses a client secret (DC-146). Every Az and Graph call is mocked: no Azure, no tenant, no sign-in.
# Run: Import-Module Pester -RequiredVersion 5.9.1; Invoke-Pester ./tests/azure-foundation/DeploymentServicePrincipal.Tests.ps1
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'A Pester mock body runs in the scope of the script under test; a global is how the test hands it the ids.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Pester scopes.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test helpers build in-memory fakes.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Stub parameters mirror the Az cmdlets.')]
param()

BeforeAll {
    $repo = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..'))
    $script:Script = [IO.Path]::Combine($repo, 'scripts', 'deploy', '02-azure-foundation', 'phase-03-rbac-permissions', 'task-01-create-azure-local-deployment-spn', 'powershell', 'New-AzureLocalDeploymentServicePrincipal.ps1')
    Import-Module powershell-yaml

    function Get-AzContext { [CmdletBinding()] param() }
    function Invoke-AzRestMethod { [CmdletBinding()] param([string]$Method, [string]$Uri) }
    function Get-AzADApplication { [CmdletBinding()] param([string]$DisplayName) }
    function New-AzADApplication { [CmdletBinding()] param([string]$DisplayName) }
    function Get-AzADServicePrincipal { [CmdletBinding()] param([string]$ApplicationId) }
    function New-AzADServicePrincipal { [CmdletBinding()] param([string]$ApplicationId) }
    function Get-AzADAppFederatedCredential { [CmdletBinding()] param([string]$ApplicationObjectId) }
    function New-AzADAppFederatedCredential { [CmdletBinding()] param([string]$ApplicationObjectId, [string]$Name, [string]$Issuer, [string]$Subject, [string[]]$Audience) }
    function Get-AzKeyVaultCertificate { [CmdletBinding()] param([string]$VaultName, [string]$Name) }
    function Add-AzKeyVaultCertificate { [CmdletBinding()] param([string]$VaultName, [string]$Name, $CertificatePolicy) }
    function New-AzKeyVaultCertificatePolicy { [CmdletBinding()] param([string]$SecretContentType, [string]$SubjectName, [string]$IssuerName, [string]$KeyType, [int]$KeySize, [int]$ValidityInMonths, [switch]$ReuseKeyOnRenewal) }
    function Get-AzADAppCredential { [CmdletBinding()] param([string]$ObjectId) }
    function New-AzADAppCredential { [CmdletBinding()] param([string]$ObjectId, [string]$CertValue, $StartDate, $EndDate) }

    $global:AzlSpTenant = [guid]::NewGuid().ToString()
    $global:AzlSpApp = [pscustomobject]@{ Id = [guid]::NewGuid().ToString(); AppId = [guid]::NewGuid().ToString(); DisplayName = 'sp-azl-deploy-01' }
    $global:AzlSpPrincipal = [guid]::NewGuid().ToString()
    $global:AzlSpIssuer = 'https://token.example.invalid'
    $global:AzlSpSubject = 'repo:org/repo:environment:prod'

    function New-InfraFile {
        param([hashtable]$Identity = @{}, [object]$Vaults = @(@{ name = 'kv-azl-mgmt-01' }))
        $i = [ordered]@{ type = 'service_principal'; name = 'sp-azl-deploy-01' }
        foreach ($k in $Identity.Keys) { if ($null -eq $Identity[$k]) { $i.Remove($k) } else { $i[$k] = $Identity[$k] } }
        $doc = [ordered]@{ azure = [ordered]@{ tenant_id = $global:AzlSpTenant; automation_identity = $i }; key_vaults = @($Vaults) }
        $file = Join-Path $TestDrive "infra-$([guid]::NewGuid().ToString('N').Substring(0, 6)).yml"
        Set-Content -LiteralPath $file -Value (ConvertTo-Yaml $doc)
        $file
    }
    function Get-FedArg { @{ CredentialType = 'FederatedCredential'; FederatedIssuer = $global:AzlSpIssuer; FederatedSubject = $global:AzlSpSubject; FederatedAudience = 'api://AzureADTokenExchange'; FederatedCredentialName = 'fic-azl-deploy' } }

    function Invoke-Sp([string]$File, [hashtable]$Arguments = @{}, [switch]$DryRun) {
        $global:LASTEXITCODE = $null
        $all = if ($DryRun) { & $script:Script -InfrastructureFile $File @Arguments -WhatIf 6>&1 3>&1 2>&1 } else { & $script:Script -InfrastructureFile $File @Arguments 6>&1 3>&1 2>&1 }
        $code = $LASTEXITCODE
        [pscustomobject]@{
            ExitCode = $code
            Result   = ($all | Where-Object { $_.PSObject.Properties['Credential'] -or $_.PSObject.Properties['CanCreateAppRegistrations'] } | Select-Object -First 1)
            Text     = (@($all | Where-Object { $_ -is [Management.Automation.InformationRecord] -or $_ -is [Management.Automation.WarningRecord] -or $_ -is [Management.Automation.ErrorRecord] } | ForEach-Object { "$_" }) -join "`n")
        }
    }
}

Describe 'New-AzureLocalDeploymentServicePrincipal.ps1' {
    AfterAll { Remove-Variable -Name AzlSpTenant, AzlSpApp, AzlSpPrincipal, AzlSpIssuer, AzlSpSubject, AzlSpSeen, AzlSpCert -Scope Global -ErrorAction SilentlyContinue }
    BeforeEach {
        Mock Get-AzContext { [pscustomobject]@{ Tenant = [pscustomobject]@{ Id = $global:AzlSpTenant } } }
        # Graph: the tenant lets users register applications; the resource provider exists.
        Mock Invoke-AzRestMethod { [pscustomobject]@{ StatusCode = 200; Content = '{"defaultUserRolePermissions":{"allowedToCreateApps":true},"value":[]}' } }
        Mock Get-AzADServicePrincipal { if ($ApplicationId -eq '1412d89f-b8a8-4111-b4fd-e82905cbd85d') { [pscustomobject]@{ Id = 'rp' } } else { @() } }
        Mock Get-AzADApplication { @() }
        Mock New-AzADApplication { $global:AzlSpApp }
        Mock New-AzADServicePrincipal { [pscustomobject]@{ Id = $global:AzlSpPrincipal } }
        Mock Get-AzADAppFederatedCredential { @() }
        Mock New-AzADAppFederatedCredential { [pscustomobject]@{ Name = $Name } }
        Mock Get-AzKeyVaultCertificate { $null }
        Mock New-AzKeyVaultCertificatePolicy { [pscustomobject]@{ Policy = $true } }
        Mock Add-AzKeyVaultCertificate { }
        Mock Get-AzADAppCredential { @() }
        Mock New-AzADAppCredential { }
    }

    Context 'refusing a client secret' {
        It 'exits 2 before any Azure call' {
            $r = Invoke-Sp (New-InfraFile) @{ CredentialType = 'Secret' }
            $r.ExitCode | Should -Be 2
            $r.Text | Should -Match 'client secret is refused'
            Should -Invoke New-AzADApplication -Times 0 -Exactly
        }
        It 'warns that a client_secret in the file is ignored' {
            (Invoke-Sp (New-InfraFile @{ client_secret = 'env://X' }) (Get-FedArg)).Text | Should -Match 'never creates or stores a secret'
        }
    }

    Context 'the federated credential route' {
        It 'creates the app registration, its service principal and the credential with explicit issuer, subject and audience' {
            $r = Invoke-Sp (New-InfraFile) (Get-FedArg)
            $r.ExitCode | Should -Be 0 -Because $r.Text
            $r.Result.Application | Should -Be 'Created'
            $r.Result.Credential | Should -Be 'Created'
            $r.Result.ClientId | Should -Be $global:AzlSpApp.AppId
            Should -Invoke New-AzADAppFederatedCredential -Times 1 -Exactly -ParameterFilter { $Issuer -eq $global:AzlSpIssuer -and $Subject -eq $global:AzlSpSubject -and $Audience -contains 'api://AzureADTokenExchange' -and $Name -eq 'fic-azl-deploy' }
        }
        It 'reads issuer, subject, audience and name from the file when no parameter is given' {
            $file = New-InfraFile @{ federated_credential = @{ name = 'fic-file'; issuer = $global:AzlSpIssuer; subject = $global:AzlSpSubject; audience = 'api://AzureADTokenExchange' } }
            (Invoke-Sp $file @{ CredentialType = 'FederatedCredential' }).ExitCode | Should -Be 0
            Should -Invoke New-AzADAppFederatedCredential -Times 1 -Exactly -ParameterFilter { $Name -eq 'fic-file' }
        }
        It 'is idempotent: an existing app, principal and credential are reported and nothing is created' {
            Mock Get-AzADApplication { $global:AzlSpApp }
            Mock Get-AzADServicePrincipal { [pscustomobject]@{ Id = $global:AzlSpPrincipal } }
            Mock Get-AzADAppFederatedCredential { [pscustomobject]@{ Name = 'fic-azl-deploy'; Issuer = $global:AzlSpIssuer; Subject = $global:AzlSpSubject; Audience = @('api://AzureADTokenExchange') } }
            $r = Invoke-Sp (New-InfraFile) (Get-FedArg)
            $r.ExitCode | Should -Be 0
            $r.Result.Application | Should -Be 'AlreadyExists'
            $r.Result.Credential | Should -Be 'AlreadyExists'
            Should -Invoke New-AzADApplication -Times 0 -Exactly
            Should -Invoke New-AzADServicePrincipal -Times 0 -Exactly
            Should -Invoke New-AzADAppFederatedCredential -Times 0 -Exactly
        }
        It 'reports a credential that differs (another subject) and does not change it' {
            Mock Get-AzADApplication { $global:AzlSpApp }
            Mock Get-AzADServicePrincipal { [pscustomobject]@{ Id = $global:AzlSpPrincipal } }
            Mock Get-AzADAppFederatedCredential { [pscustomobject]@{ Name = 'fic-azl-deploy'; Issuer = $global:AzlSpIssuer; Subject = 'repo:org/repo:ref:refs/heads/main'; Audience = @('api://AzureADTokenExchange') } }
            $r = Invoke-Sp (New-InfraFile) (Get-FedArg)
            $r.Text | Should -Match 'differs from the request'
            Should -Invoke New-AzADAppFederatedCredential -Times 0 -Exactly
        }
        It '-WhatIf prints the plan and creates nothing' {
            $r = Invoke-Sp (New-InfraFile) (Get-FedArg) -DryRun
            $r.ExitCode | Should -Be 0
            $r.Result.Credential | Should -Be 'WouldCreate'
            Should -Invoke New-AzADApplication -Times 0 -Exactly
            Should -Invoke New-AzADAppFederatedCredential -Times 0 -Exactly
        }
        It 'refuses a missing issuer, a wildcard subject and a non-https issuer (exit 2)' {
            $a = Get-FedArg; $a.Remove('FederatedIssuer')
            (Invoke-Sp (New-InfraFile) $a).ExitCode | Should -Be 2
            $a = Get-FedArg; $a.FederatedSubject = 'repo:org/*'
            (Invoke-Sp (New-InfraFile) $a).ExitCode | Should -Be 2
            $a = Get-FedArg; $a.FederatedIssuer = 'http://token.example.invalid'
            (Invoke-Sp (New-InfraFile) $a).ExitCode | Should -Be 2
        }
    }

    Context 'the certificate route' {
        BeforeEach {
            $certObject = [pscustomobject]@{ Thumbprint = 'AABBCC'; Certificate = ([pscustomobject]@{ NotBefore = [datetime]'2026-01-01'; NotAfter = [datetime]'2027-01-01' } | Add-Member -MemberType ScriptMethod -Name GetRawCertData -Value { [byte[]](1..40) } -PassThru) }
            
            $global:AzlSpCert = $certObject
        }
        It 'creates the certificate in the platform vault, registers the public part, and says the private key still needs a safe route' {
            Mock Get-AzKeyVaultCertificate { if ($global:AzlSpSeen) { $global:AzlSpCert } else { $global:AzlSpSeen = $true; $null } }
            $global:AzlSpSeen = $false
            $r = Invoke-Sp (New-InfraFile @{ certificate = @{ key_vault = 'kv-azl-mgmt-01'; name = 'cert-azl-deploy' } }) @{ CredentialType = 'Certificate' }
            $r.ExitCode | Should -Be 0 -Because $r.Text
            Should -Invoke Add-AzKeyVaultCertificate -Times 1 -Exactly -ParameterFilter { $VaultName -eq 'kv-azl-mgmt-01' -and $Name -eq 'cert-azl-deploy' }
            Should -Invoke New-AzADAppCredential -Times 1 -Exactly
            $r.Text | Should -Match 'still needs a safe way to obtain it'
        }
        It 'is idempotent: an existing registered certificate creates nothing' {
            Mock Get-AzKeyVaultCertificate { $global:AzlSpCert }
            Mock Get-AzADApplication { $global:AzlSpApp }
            Mock Get-AzADServicePrincipal { [pscustomobject]@{ Id = $global:AzlSpPrincipal } }
            Mock Get-AzADAppCredential { [pscustomobject]@{ CustomKeyIdentifier = 'AABBCC' } }
            $r = Invoke-Sp (New-InfraFile) @{ CredentialType = 'Certificate'; KeyVaultName = 'kv-azl-mgmt-01'; CertificateName = 'cert-azl-deploy' }
            $r.ExitCode | Should -Be 0 -Because $r.Text
            $r.Result.Credential | Should -Be 'AlreadyExists'
            Should -Invoke Add-AzKeyVaultCertificate -Times 0 -Exactly
            Should -Invoke New-AzADAppCredential -Times 0 -Exactly
        }
        It 'refuses a vault that key_vaults does not list, and a missing certificate name (exit 2)' {
            (Invoke-Sp (New-InfraFile) @{ CredentialType = 'Certificate'; KeyVaultName = 'kv-other-01'; CertificateName = 'c1' }).ExitCode | Should -Be 2
            (Invoke-Sp (New-InfraFile) @{ CredentialType = 'Certificate'; KeyVaultName = 'kv-azl-mgmt-01' }).ExitCode | Should -Be 2
        }
        It '-WhatIf creates nothing' {
            $r = Invoke-Sp (New-InfraFile) @{ CredentialType = 'Certificate'; KeyVaultName = 'kv-azl-mgmt-01'; CertificateName = 'cert-azl-deploy' } -DryRun
            $r.ExitCode | Should -Be 0
            Should -Invoke Add-AzKeyVaultCertificate -Times 0 -Exactly
            Should -Invoke New-AzADApplication -Times 0 -Exactly
        }
    }

    Context 'the directory precheck (read only)' {
        It 'reports that the caller can create app registrations and that the resource provider exists' {
            $r = Invoke-Sp (New-InfraFile) @{ PrecheckOnly = $true }
            $r.ExitCode | Should -Be 0
            $r.Result.CanCreateAppRegistrations | Should -Be 'Yes'
            $r.Result.HciResourceProvider | Should -Be 'Exists'
            Should -Invoke New-AzADApplication -Times 0 -Exactly
        }
        It 'stops with exit 1 when the caller cannot create app registrations' {
            Mock Invoke-AzRestMethod { [pscustomobject]@{ StatusCode = 200; Content = '{"defaultUserRolePermissions":{"allowedToCreateApps":false},"value":[{"displayName":"Reports Reader"}]}' } }
            $r = Invoke-Sp (New-InfraFile) (Get-FedArg)
            $r.ExitCode | Should -Be 1
            $r.Text | Should -Match 'cannot create app registrations'
            Should -Invoke New-AzADApplication -Times 0 -Exactly
        }
        It 'accepts a directory role that can create them' {
            Mock Invoke-AzRestMethod { [pscustomobject]@{ StatusCode = 200; Content = '{"defaultUserRolePermissions":{"allowedToCreateApps":false},"value":[{"displayName":"Application Developer"}]}' } }
            (Invoke-Sp (New-InfraFile) @{ PrecheckOnly = $true }).Result.CanCreateAppRegistrations | Should -Be 'Yes'
        }
        It 'reports Unknown, and does not assume, when the directory cannot be read' {
            Mock Invoke-AzRestMethod { [pscustomobject]@{ StatusCode = 403; Content = '' } }
            $r = Invoke-Sp (New-InfraFile) (Get-FedArg)
            $r.Text | Should -Match 'Caller can create app registrations: Unknown'
            $r.ExitCode | Should -Be 0
        }
        It 'reports a missing resource provider service principal' {
            Mock Get-AzADServicePrincipal { @() }
            (Invoke-Sp (New-InfraFile) @{ PrecheckOnly = $true }).Result.HciResourceProvider | Should -Be 'Missing'
        }
    }

    Context 'input problems and preconditions' {
        It 'a managed identity entry is refused (exit 2)' { (Invoke-Sp (New-InfraFile @{ type = 'managed_identity' }) (Get-FedArg)).ExitCode | Should -Be 2 }
        It 'no credential type is refused (exit 2)' { (Invoke-Sp (New-InfraFile) @{}).ExitCode | Should -Be 2 }
        It 'not signed in, and the wrong tenant (exit 1)' {
            Mock Get-AzContext { $null }
            (Invoke-Sp (New-InfraFile) (Get-FedArg)).ExitCode | Should -Be 1
            Mock Get-AzContext { [pscustomobject]@{ Tenant = [pscustomobject]@{ Id = [guid]::NewGuid().ToString() } } }
            (Invoke-Sp (New-InfraFile) (Get-FedArg)).ExitCode | Should -Be 1
        }
        It 'two app registrations of the same name stop the run (exit 1)' {
            Mock Get-AzADApplication { @($global:AzlSpApp, $global:AzlSpApp) }
            (Invoke-Sp (New-InfraFile) (Get-FedArg)).ExitCode | Should -Be 1
        }
    }
}
