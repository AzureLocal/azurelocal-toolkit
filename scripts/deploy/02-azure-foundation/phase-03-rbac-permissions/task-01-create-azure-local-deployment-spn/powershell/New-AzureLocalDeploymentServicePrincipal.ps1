<#
.SYNOPSIS
    Creates the deployment service principal that azure.automation_identity of infrastructure.yml names, with a federated credential or a certificate, never a client secret.

.DESCRIPTION
    Phase 03 (RBAC and permissions), Task 01 (the identity that deploys). Azure Local deployment runs as a user or a service principal; there is no managed identity mode
    for it (Learn: Assign required permissions for Azure Local deployment). When azure.automation_identity.type is service_principal, this script creates the app
    registration of that display name, its service principal, and ONE credential, in this order of preference (Microsoft Cloud Adoption Framework, application access;
    Well-Architected SE:05; MCSB IM-3):

        FederatedCredential   preferred. A federated identity credential (OpenID Connect): the pipeline trades its own token for an Entra token, so there is no secret to keep.
                              Scope it to one repository and one branch or environment, and never share the identity across environments. Issuer, subject and audience must match,
                              character for character, what the token carries:
                                GitHub Actions, branch      issuer https://token.actions.githubusercontent.com   subject repo:<owner>/<repo>:ref:refs/heads/<branch>
                                GitHub Actions, environment issuer https://token.actions.githubusercontent.com   subject repo:<owner>/<repo>:environment:<environment>
                                (a branch subject and an environment subject are different values; one credential matches one subject)
                                GitLab (an external issuer in Entra)  issuer https://<your gitlab host>   subject project_path:<group>/<project>:ref_type:branch:ref:<branch>
                                                                      audience: the value of the aud claim your job's id_tokens block sets
                                The default audience Entra documents is api://AzureADTokenExchange.
        Certificate           the fallback. A self-signed certificate is created in the platform Key Vault and its public part is registered on the app registration. Key Vault
                              alone does NOT solve bootstrap: the machine that signs in still needs a safe way to obtain the private key (an exportable PFX it is allowed to read
                              once, imported into its certificate store as non-exportable, with Key Vault Secrets User on the certificate for whoever reads it). Plan that route
                              before you choose this one. Keep the validity short.
        Secret                refused. The script stops with exit 2; it never creates or stores a client secret.

    Identities by purpose. Use a separate identity for Arc registration (azure.arc_registration_identity) and for the Phase 06 post-deployment work; do not reuse this one,
    and do not share an identity across environments. This script creates the identity only; Set-DeploymentRoleAssignments.ps1 assigns its roles.

    Microsoft Entra directory permissions are separate from Azure RBAC. Resource group roles do not let anyone create an app registration or consent. Before it writes, the
    script reads (read only) and reports: whether the signed-in caller can create app registrations (the tenant setting, or a directory role that can), and whether the
    Azure Local resource provider service principal (application 1412d89f-b8a8-4111-b4fd-e82905cbd85d) exists in the tenant. Nothing is assumed: an answer the caller
    cannot read is reported as Unknown. -PrecheckOnly stops after that report.

    Idempotent. An app registration, service principal, federated credential or certificate that already exists is reported and left alone; a federated credential of the
    same name with another issuer, subject or audience is reported as a difference and not changed. -WhatIf changes nothing and prints the plan.

    The script reads Azure and Microsoft Entra ID and writes only with New-AzADApplication, New-AzADServicePrincipal, New-AzADAppFederatedCredential,
    Add-AzKeyVaultCertificate and New-AzADAppCredential, behind -WhatIf. It does not sign in: run Connect-AzAccount to azure.tenant_id first. You need permission to create
    app registrations (Application Developer or Application Administrator, or the tenant setting that lets users), and for the certificate route Key Vault Certificates
    Officer on the vault.

    Values come from infrastructure.yml (Import-AzlInfrastructure); a parameter of the same meaning overrides the file:
        azure.tenant_id                                                the tenant the sign-in must belong to
        azure.automation_identity.type, .name                          must be service_principal; the display name
        azure.automation_identity.federated_credential.name, issuer, subject, audience
        azure.automation_identity.certificate.key_vault, name, validity_months
        key_vaults[].name                                              the vault named by certificate.key_vault must be listed

    Exit codes: 0 the identity and its credential exist (created now, already there, or planned under -WhatIf), or the precheck ran; 1 an Azure call failed or a precondition
    failed (not signed in, wrong tenant, the caller cannot create app registrations, the vault was not found); 2 a value is missing or not usable, or a secret was asked for.

.PARAMETER InfrastructureFile
    The master infrastructure.yml (schema 5). Only the keys above are read.

.PARAMETER CredentialType
    FederatedCredential (preferred) or Certificate. Secret is accepted only to be refused with a clear message.

.PARAMETER FederatedIssuer
    Federated credential only. The OpenID Connect issuer URL of the token (https, no trailing slash). Overrides azure.automation_identity.federated_credential.issuer.

.PARAMETER FederatedSubject
    Federated credential only. The subject claim the token must carry, matched exactly (see the forms for GitHub and GitLab above). Overrides ...federated_credential.subject.

.PARAMETER FederatedAudience
    Federated credential only. The audience (aud) claim the token must carry. Overrides ...federated_credential.audience.

.PARAMETER FederatedCredentialName
    Federated credential only. The name of the credential on the app registration. Overrides ...federated_credential.name.

.PARAMETER KeyVaultName
    Certificate only. The platform Key Vault that holds the certificate. Overrides azure.automation_identity.certificate.key_vault.

.PARAMETER CertificateName
    Certificate only. The certificate name in the vault. Overrides azure.automation_identity.certificate.name.

.PARAMETER PrecheckOnly
    Report the directory precheck (read only) and stop.

.PARAMETER LogPath
    Optional. Also append the progress lines to this file. Keep it out of the repository.

.EXAMPLE
    ./New-AzureLocalDeploymentServicePrincipal.ps1 -InfrastructureFile ./infrastructure.yml -CredentialType FederatedCredential -FederatedIssuer https://token.actions.githubusercontent.com -FederatedSubject 'repo:<owner>/<repo>:environment:<environment>' -FederatedAudience api://AzureADTokenExchange -FederatedCredentialName <name> -WhatIf

    Shows what would be created for a GitHub Actions environment, and creates nothing.

.EXAMPLE
    ./New-AzureLocalDeploymentServicePrincipal.ps1 -InfrastructureFile ./infrastructure.yml -CredentialType Certificate

    Creates the app registration, the service principal and a certificate in the platform Key Vault (names from the file). Run it again: everything is reported as existing.
#>
#Requires -Version 7.0
[CmdletBinding(SupportsShouldProcess)]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingPlainTextForPassword', 'CredentialType', Justification = 'A choice of credential kind (FederatedCredential or Certificate), not a password.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingPlainTextForPassword', 'FederatedCredentialName', Justification = 'The name of a federated credential, not a password.')]
param(
    [Parameter(Mandatory)][string]$InfrastructureFile,
    [ValidateSet('FederatedCredential', 'Certificate', 'Secret')][string]$CredentialType,
    [string]$FederatedIssuer,
    [string]$FederatedSubject,
    [string]$FederatedAudience,
    [string]$FederatedCredentialName,
    [string]$KeyVaultName,
    [string]$CertificateName,
    [switch]$PrecheckOnly,
    [string]$LogPath
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$logFile = $LogPath

Import-Module ([IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..', '..', '..', '..', 'common', 'infrastructure', 'AzlInfrastructure.psm1'))) -Force

$Guid = '^[0-9A-Fa-f]{8}-([0-9A-Fa-f]{4}-){3}[0-9A-Fa-f]{12}$'
# Application (client) ID of the Azure Local resource provider's service principal. A Microsoft-published constant, the same in every tenant (Azure Verified Module Microsoft.AzureStackHCI/clusters).
$HciResourceProviderAppId = '1412d89f-b8a8-4111-b4fd-e82905cbd85d'
# Entra directory roles that can create app registrations (Microsoft Learn: Microsoft Entra built-in roles).
$AppCreatorRoles = @('Global Administrator', 'Application Administrator', 'Application Developer', 'Cloud Application Administrator')

function Write-Line([string]$Text) {
    Write-Information -MessageData $Text -InformationAction Continue
    if ($logFile) { Add-Content -LiteralPath $logFile -Value ('[{0:yyyy-MM-dd HH:mm:ss}] {1}' -f (Get-Date), $Text) -WhatIf:$false }
}
function Exit-InputProblem([string]$Message) { Write-Error $Message -ErrorAction Continue; exit 2 }
function Exit-Failed([string]$Message) { Write-Error $Message -ErrorAction Continue; exit 1 }

# A secret is refused before anything is read.
if ($CredentialType -eq 'Secret') { Exit-InputProblem 'A client secret is refused. Use -CredentialType FederatedCredential (preferred, no secret to keep) or Certificate (kept in the platform Key Vault).' }
if (-not $PrecheckOnly -and -not $CredentialType) { Exit-InputProblem 'Choose -CredentialType FederatedCredential (preferred) or Certificate.' }

try { $infra = Import-AzlInfrastructure -Path $InfrastructureFile -SkipValidation }
catch { Exit-InputProblem "Cannot read the infrastructure file: $($_.Exception.Message)" }

$tenantId = ([string](Get-AzlInfrastructureValue -Infrastructure $infra -Path 'azure.tenant_id')).Trim()
$identity = Get-AzlInfrastructureValue -Infrastructure $infra -Path 'azure.automation_identity'
$rawVaults = Get-AzlInfrastructureValue -Infrastructure $infra -Path 'key_vaults'
$vaults = @(@($rawVaults) | Where-Object { $_ -is [System.Collections.IDictionary] })

function Get-Field($Map, [string]$Key) {
    if ($Map -is [System.Collections.IDictionary] -and $Map.Contains($Key) -and $null -ne $Map[$Key]) { return ([string]$Map[$Key]).Trim() }
    ''
}
function Get-First([string]$Parameter, [string]$FromFile) { if ($Parameter) { $Parameter.Trim() } else { $FromFile } }

if ($tenantId -notmatch $Guid) { Exit-InputProblem 'azure.tenant_id is missing or is not a GUID. It is the tenant the sign-in must belong to.' }
if ($identity -isnot [System.Collections.IDictionary]) { Exit-InputProblem 'azure.automation_identity is missing. Give it type service_principal and a name.' }
$type = Get-Field $identity 'type'
if ($type -eq 'managed_identity') { Exit-InputProblem 'azure.automation_identity.type is managed_identity. This script creates a service principal; use New-AutomationManagedIdentity.ps1 for a managed identity.' }
if ($type -ne 'service_principal') { Exit-InputProblem "azure.automation_identity.type '$type' is missing or is not service_principal." }
$name = Get-Field $identity 'name'
if (-not $name) { Exit-InputProblem 'azure.automation_identity.name is missing. It is the display name of the app registration.' }
if ($name -notmatch '^[A-Za-z0-9][A-Za-z0-9 ._-]{2,119}$') { Exit-InputProblem "azure.automation_identity.name '$name' is not a usable display name (3 to 120 letters, digits, space, dot, hyphen and underscore; starts with a letter or digit)." }
if (Get-Field $identity 'client_secret') { Write-Warning 'azure.automation_identity.client_secret is set. This script never creates or stores a secret and ignores it; prefer removing it once the federated credential or certificate is in use.' }

# ---- the credential values
$fed = Get-AzlInfrastructureValue -Infrastructure $infra -Path 'azure.automation_identity.federated_credential'
$cert = Get-AzlInfrastructureValue -Infrastructure $infra -Path 'azure.automation_identity.certificate'
if ($CredentialType -eq 'FederatedCredential') {
    $issuer = (Get-First $FederatedIssuer (Get-Field $fed 'issuer')).TrimEnd('/')
    $subject = Get-First $FederatedSubject (Get-Field $fed 'subject')
    $audience = Get-First $FederatedAudience (Get-Field $fed 'audience')
    $credName = Get-First $FederatedCredentialName (Get-Field $fed 'name')
    foreach ($pair in @(@('issuer (-FederatedIssuer)', $issuer), @('subject (-FederatedSubject)', $subject), @('audience (-FederatedAudience)', $audience), @('name (-FederatedCredentialName)', $credName))) {
        if (-not $pair[1]) { Exit-InputProblem "The federated credential $($pair[0]) is missing: give it as a parameter or in azure.automation_identity.federated_credential." }
    }
    if ($issuer -notmatch '^https://[^\s/]+(/\S*)?$') { Exit-InputProblem "The federated issuer '$issuer' is not an https URL." }
    if ($subject -match '[\*\s]') { Exit-InputProblem 'The federated subject holds a wildcard or a space. Entra matches it exactly: give the one repository and the one branch or environment.' }
    if ($credName -notmatch '^[A-Za-z0-9][A-Za-z0-9_-]{2,119}$') { Exit-InputProblem "The federated credential name '$credName' is not usable (3 to 120 letters, digits, hyphens and underscores)." }
}
elseif ($CredentialType -eq 'Certificate') {
    $vaultName = Get-First $KeyVaultName (Get-Field $cert 'key_vault')
    $certName = Get-First $CertificateName (Get-Field $cert 'name')
    $validity = if (Get-Field $cert 'validity_months') { [int](Get-Field $cert 'validity_months') } else { 12 }
    if (-not $vaultName) { Exit-InputProblem 'The platform Key Vault is missing: give -KeyVaultName or azure.automation_identity.certificate.key_vault.' }
    if (-not $certName) { Exit-InputProblem 'The certificate name is missing: give -CertificateName or azure.automation_identity.certificate.name.' }
    if ($vaultName -notmatch '^[A-Za-z][A-Za-z0-9-]{1,22}[A-Za-z0-9]$') { Exit-InputProblem "The Key Vault name '$vaultName' is not valid." }
    if ($certName -notmatch '^[A-Za-z0-9-]{1,127}$') { Exit-InputProblem "The certificate name '$certName' is not valid (letters, digits and hyphens)." }
    if ($validity -lt 1 -or $validity -gt 24) { Exit-InputProblem 'azure.automation_identity.certificate.validity_months must be 1 to 24.' }
    if ($vaults.Count -gt 0 -and -not @($vaults | Where-Object { (Get-Field $_ 'name') -ieq $vaultName })) { Exit-InputProblem "The Key Vault '$vaultName' is not listed in key_vaults of the file." }
}

# ---- preconditions (read only)
foreach ($cmd in 'Get-AzContext', 'Get-AzADApplication', 'Get-AzADServicePrincipal', 'Invoke-AzRestMethod') {
    if (-not (Get-Command -Name $cmd -ErrorAction SilentlyContinue)) { Exit-Failed "$cmd was not found. Install the Az.Accounts and Az.Resources modules: Install-Module Az.Accounts, Az.Resources -Scope CurrentUser." }
}
$context = Get-AzContext
if (-not $context) { Exit-Failed 'Not signed in to Azure. Run Connect-AzAccount -Tenant <azure.tenant_id>.' }
if ([string]$context.Tenant.Id -ne $tenantId) { Exit-Failed "Signed in to tenant $($context.Tenant.Id), but azure.tenant_id is $tenantId. Sign in to the right tenant." }

# ---- directory precheck (read only, nothing is assumed)
function Get-GraphJson([string]$Path) {
    $r = Invoke-AzRestMethod -Method GET -Uri "https://graph.microsoft.com/v1.0/$Path"
    if ([int]$r.StatusCode -lt 200 -or [int]$r.StatusCode -ge 300) { throw "Graph $Path returned HTTP $($r.StatusCode)." }
    $r.Content | ConvertFrom-Json
}
$canCreate = 'Unknown'; $canCreateWhy = ''
try {
    $policy = Get-GraphJson 'policies/authorizationPolicy'
    $allowed = $policy.defaultUserRolePermissions.allowedToCreateApps
    if ($allowed -eq $true) { $canCreate = 'Yes'; $canCreateWhy = 'the tenant lets users register applications' }
    else {
        $held = @((Get-GraphJson 'me/transitiveMemberOf/microsoft.graph.directoryRole').value | ForEach-Object { [string]$_.displayName })
        $match = @($held | Where-Object { $_ -in $AppCreatorRoles })
        if ($match) { $canCreate = 'Yes'; $canCreateWhy = "the caller holds $($match -join ', ')" }
        else { $canCreate = 'No'; $canCreateWhy = 'the tenant does not let users register applications and the caller holds none of: ' + ($AppCreatorRoles -join ', ') }
    }
}
catch { $canCreateWhy = "the caller cannot read the directory settings ($($_.Exception.Message))" }
Write-Line "[precheck] Caller can create app registrations: $canCreate ($canCreateWhy)."

$rpState = 'Unknown'
try {
    $rp = @(Get-AzADServicePrincipal -ApplicationId $HciResourceProviderAppId -ErrorAction Stop | Where-Object { $_ })
    $rpState = if ($rp.Count -gt 0) { 'Exists' } else { 'Missing' }
}
catch { $rpState = 'Unknown' }
Write-Line "[precheck] Azure Local resource provider service principal ($HciResourceProviderAppId) in the tenant: $rpState.$(if ($rpState -eq 'Missing') { ' Register the Microsoft.AzureStackHCI resource provider (a tenant administrator or Owner of a subscription) so it is created.' })"

if ($PrecheckOnly) {
    [pscustomobject]@{ CanCreateAppRegistrations = $canCreate; HciResourceProvider = $rpState }
    exit 0
}
if ($canCreate -eq 'No') { Exit-Failed "The caller cannot create app registrations: $canCreateWhy. Ask a tenant administrator for Application Developer, or have the app registration created for you." }
foreach ($cmd in 'New-AzADApplication', 'New-AzADServicePrincipal') {
    if (-not (Get-Command -Name $cmd -ErrorAction SilentlyContinue)) { Exit-Failed "$cmd was not found. Install the Az.Resources module." }
}
$needed = if ($CredentialType -eq 'FederatedCredential') { @('Get-AzADAppFederatedCredential', 'New-AzADAppFederatedCredential') } else { @('Get-AzKeyVaultCertificate', 'Add-AzKeyVaultCertificate', 'New-AzKeyVaultCertificatePolicy', 'Get-AzADAppCredential', 'New-AzADAppCredential') }
foreach ($cmd in $needed) { if (-not (Get-Command -Name $cmd -ErrorAction SilentlyContinue)) { Exit-Failed "$cmd was not found. Install the Az.Resources$(if ($CredentialType -eq 'Certificate') { ' and Az.KeyVault' }) module." } }

$row = [ordered]@{ Name = $name; CredentialType = $CredentialType; Application = ''; ServicePrincipal = ''; Credential = ''; ClientId = ''; ObjectId = ''; Thumbprint = ''; Detail = '' }
Write-Line "Deployment service principal '$name' ($CredentialType)"
try {
    # ---- the app registration and its service principal
    $apps = @(Get-AzADApplication -DisplayName $name -ErrorAction Stop | Where-Object { $_ -and [string]$_.DisplayName -ceq $name })
    if ($apps.Count -gt 1) { Exit-Failed "$($apps.Count) app registrations have the display name '$name', so the one to use is not known. Remove or rename the extras." }
    $app = $null
    if ($apps.Count -eq 1) { $app = $apps[0]; $row.Application = 'AlreadyExists'; Write-Line "[exists]  app registration '$name', nothing changed." }
    elseif ($PSCmdlet.ShouldProcess("app registration '$name'", 'Create')) {
        $app = New-AzADApplication -DisplayName $name -ErrorAction Stop; $row.Application = 'Created'; Write-Line "[created] app registration '$name'."
    }
    else { $row.Application = 'WouldCreate'; Write-Line "[plan]    app registration '$name' would be created." }

    $sp = $null
    if ($app) {
        $row.ClientId = [string]$app.AppId
        $sp = @(Get-AzADServicePrincipal -ApplicationId ([string]$app.AppId) -ErrorAction Stop | Where-Object { $_ }) | Select-Object -First 1
    }
    if ($sp) { $row.ServicePrincipal = 'AlreadyExists'; $row.ObjectId = [string]$sp.Id; Write-Line '[exists]  service principal, nothing changed.' }
    elseif ($app -and $PSCmdlet.ShouldProcess("service principal of '$name'", 'Create')) {
        $sp = New-AzADServicePrincipal -ApplicationId ([string]$app.AppId) -ErrorAction Stop; $row.ServicePrincipal = 'Created'; $row.ObjectId = [string]$sp.Id; Write-Line '[created] service principal.'
    }
    else { $row.ServicePrincipal = 'WouldCreate'; Write-Line '[plan]    service principal would be created.' }

    # ---- the credential
    if ($CredentialType -eq 'FederatedCredential') {
        $existing = @()
        if ($app) { $existing = @(Get-AzADAppFederatedCredential -ApplicationObjectId ([string]$app.Id) -ErrorAction Stop | Where-Object { $_ -and ([string]$_.Name -ceq $credName -or ([string]$_.Subject -ceq $subject -and ([string]$_.Issuer).TrimEnd('/') -ceq $issuer)) }) }
        if ($existing.Count -gt 0) {
            $f = $existing[0]
            $row.Credential = 'AlreadyExists'
            $sameAud = @($f.Audience) -ccontains $audience
            if ([string]$f.Name -cne $credName -or [string]$f.Subject -cne $subject -or ([string]$f.Issuer).TrimEnd('/') -cne $issuer -or -not $sameAud) {
                $row.Detail = "A federated credential '$($f.Name)' exists but differs from the request (issuer, subject, audience or name); left unchanged. Change it in Entra if it is wrong."
                Write-Warning "${name}: $($row.Detail)"
            }
            else { Write-Line "[exists]  federated credential '$credName', nothing changed." }
        }
        elseif ($app -and $PSCmdlet.ShouldProcess("federated credential '$credName' on '$name'", "Create (issuer $issuer)")) {
            $null = New-AzADAppFederatedCredential -ApplicationObjectId ([string]$app.Id) -Name $credName -Issuer $issuer -Subject $subject -Audience @($audience) -ErrorAction Stop
            $row.Credential = 'Created'; Write-Line "[created] federated credential '$credName'."
        }
        else { $row.Credential = 'WouldCreate'; Write-Line "[plan]    federated credential '$credName' would be created." }
    }
    else {
        $kvCert = $null
        try { $kvCert = Get-AzKeyVaultCertificate -VaultName $vaultName -Name $certName -ErrorAction Stop }
        catch { if ($_.Exception.Message -notmatch '(?i)NotFound|not found|does not exist|\b404\b') { throw } }
        if (-not $kvCert -and $PSCmdlet.ShouldProcess("certificate '$certName' in vault '$vaultName'", "Create (self-signed, $validity months)")) {
            $policy = New-AzKeyVaultCertificatePolicy -SecretContentType 'application/x-pkcs12' -SubjectName "CN=$certName" -IssuerName 'Self' -KeyType 'RSA' -KeySize 2048 -ValidityInMonths $validity -ReuseKeyOnRenewal -ErrorAction Stop
            $null = Add-AzKeyVaultCertificate -VaultName $vaultName -Name $certName -CertificatePolicy $policy -ErrorAction Stop
            for ($i = 0; $i -lt 30 -and -not $kvCert; $i++) {
                $c = Get-AzKeyVaultCertificate -VaultName $vaultName -Name $certName -ErrorAction Stop
                if ($c -and $c.Certificate) { $kvCert = $c } else { Start-Sleep -Seconds 2 }
            }
            if (-not $kvCert) { throw "The certificate '$certName' did not become ready in vault '$vaultName'." }
            $row.Credential = 'Created'; Write-Line "[created] certificate '$certName' in vault '$vaultName'."
        }
        elseif ($kvCert) { $row.Credential = 'AlreadyExists'; Write-Line "[exists]  certificate '$certName' in vault '$vaultName'." }
        else { $row.Credential = 'WouldCreate'; Write-Line "[plan]    certificate '$certName' would be created in vault '$vaultName'." }

        if ($kvCert) {
            $row.Thumbprint = ([string]$kvCert.Thumbprint).ToUpperInvariant()
            $registered = @()
            if ($app) {
                $registered = @(Get-AzADAppCredential -ObjectId ([string]$app.Id) -ErrorAction Stop | Where-Object {
                        $k = $_.CustomKeyIdentifier
                        $hex = if ($k -is [byte[]]) { [BitConverter]::ToString($k).Replace('-', '') } else { ([string]$k) }
                        $hex -and ($hex.ToUpperInvariant() -eq $row.Thumbprint)
                    })
            }
            if ($registered.Count -gt 0) { Write-Line '[exists]  the certificate is already registered on the app registration.' }
            elseif ($app -and $PSCmdlet.ShouldProcess("app registration '$name'", 'Register the public certificate')) {
                $raw = [Convert]::ToBase64String($kvCert.Certificate.GetRawCertData())
                $null = New-AzADAppCredential -ObjectId ([string]$app.Id) -CertValue $raw -StartDate $kvCert.Certificate.NotBefore -EndDate $kvCert.Certificate.NotAfter -ErrorAction Stop
                Write-Line '[created] public certificate registered on the app registration.'
            }
            else { Write-Line '[plan]    the public certificate would be registered on the app registration.' }
        }
        Write-Line 'The private key stays in the vault. The machine that signs in still needs a safe way to obtain it (see the help); record its thumbprint in azure.automation_identity.certificate_thumbprint.'
    }
}
catch {
    $row.Detail = $_.Exception.Message
    $row.Credential = 'Failed'
    Write-Warning "${name}: $($row.Detail)"
}

if ($row.ClientId) { Write-Line "Client id: $($row.ClientId). Record it in azure.automation_identity.client_id; the principal's object id ($($row.ObjectId)) goes in azure.automation_identity.object_id for Set-DeploymentRoleAssignments.ps1." }
[pscustomobject]$row
if ($row.Credential -eq 'Failed') { exit 1 }
exit 0
