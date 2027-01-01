<#
.SYNOPSIS
    Assigns a documented set of Azure roles to one named principal (a service principal, a user or a group) at the scope that fits the set.

.DESCRIPTION
    Phase 03 (RBAC and permissions), Task 02 (assign RBAC roles). Set-EntraGroupRoleAssignments.ps1 assigns roles to groups only. This script assigns the roles of the
    Azure Local deployment to a principal by name or object id, and so can pre-create the assignments before a deployment. It passes the principal type (User, Group or
    ServicePrincipal) on every assignment (Learn: Understand Azure role assignments), so an assignment to a principal that Entra has not replicated yet does not fail.

    WHO CAN RUN IT. The identity that RUNS this script needs Role Based Access Control Administrator or User Access Administrator (or Owner) at the scope. The roles
    listed below do not grant Microsoft.Authorization/roleAssignments/write, so the deploying identity cannot assign them to itself. A caller without that right gets an
    AuthorizationFailed result per role.

    Role sets (-RoleSet). The default list is below, with the source of each role; azure.role_sets.<set> in infrastructure.yml replaces a list. List only what the
    identity needs.
        Deployment             resource group    Azure Stack HCI Administrator, Reader, Key Vault Data Access Administrator, Key Vault Secrets Officer, Key Vault Contributor,
                                                 Storage Account Contributor.            Source: Learn, Assign required permissions for Azure Local deployment.
        DeploymentSubscription subscription      Contributor, User Access Administrator. Source: Learn, Review deployment prerequisites and Deploy Azure Local via ARM
                                                 template (the template creates and assigns the resource permissions itself, so the deployer needs roleAssignments/write).
        ArcRegistration        resource group    Azure Connected Machine Onboarding, Azure Connected Machine Resource Administrator (cd570a14-e51a-42ad-bac8-bafd67325302).
                                                 Source: Learn, Assign required permissions for Azure Local deployment (Arc registration). For the identity that registers the machines
                                                 (Invoke-AzStackHciArcInitialization -ArmAccessToken); with simplified provisioning (ZTP) the deployment identity does not need it.
        ArbDeployment          subscription      Contributor, Reader, Azure Connected Machine Onboarding, Azure Connected Machine Resource Administrator, Key Vault Secrets Officer,
                                                 User Access Administrator. Source: Azure Verified Module Microsoft.AzureStackHCI/clusters README (the Arc Resource Bridge
                                                 deployment service principal, arbDeploymentAppId). Give the principal with -PrincipalObjectId.
        HciResourceProvider    resource group    Azure Connected Machine Resource Manager (f5819b54-e033-4d82-ac66-4fec3cbf3f4c). Source: the same README. The principal is the
                                                 Azure Local resource provider service principal, looked up by application 1412d89f-b8a8-4111-b4fd-e82905cbd85d.

        ZtpKeyVault            Key Vault         Role Based Access Control Administrator on the vault of provisioning.simplified.admin.password.
                                                 SIMPLIFIED PROVISIONING (ZTP) ONLY: with any other scenario.os_install the script assigns nothing.
                                                 ZTP gives every machine that role on the vault, limited to Key Vault Secrets User, so the identity
                                                 that runs it must be able to assign it. The assignment carries a condition: only that role, only to a
                                                 service principal, never to the identity itself. The vault's subscription and resource group come
                                                 from key_vaults[]. Source: Learn, Simplified machine provisioning.
                                                 https://learn.microsoft.com/azure/azure-local/deploy/simplified-machine-provisioning

        ZtpKeyVaultGroup       resource group    Contributor on the resource group of that vault. SIMPLIFIED PROVISIONING (ZTP) ONLY. The ZTP template runs a nested
                                                 deployment in the vault's resource group, which needs Microsoft.Resources/deployments/write there. Needed when the vault is
                                                 not in the cluster resource group. Source: azurelocal-ztp prerequisites, Roles.

        TerraformState         storage account   Storage Blob Data Contributor on the account of devops.state, for the identity that runs Terraform.
                                                 Source: Learn, Store Terraform state in Azure Storage. The account, resource group and subscription come
                                                 from devops.state (subscription_id, else azure.subscription_id). No azure.role_sets override.
                                                 https://learn.microsoft.com/azure/developer/terraform/store-state-in-azure-storage

    Least privilege. Use separate identities for the Arc registration and for the Phase 06 post-deployment work, and never share an identity across environments. The
    scope is the narrowest that works: the resource group of the instance (azure.subscription_id, azure.resource_group), or the subscription only for the sets that name it.
    -Scope overrides it; give the narrowest.

    Idempotent. A role the principal already holds at the scope is reported as AlreadyAssigned; one held at a broader scope as HeldAtBroaderScope (nothing is added); an
    "already exists" answer from Azure, such as the leftover AzureStackHCIDeviceManagementRole assignment of an earlier portal attempt on the same resource group, is
    reported as AlreadyAssigned and does not fail the run. For the deployment sets the script also lists any leftover Azure Stack HCI Device Management Role assignment
    on the scope: if the ARM deployment later fails with "Role assignment already exists", delete that assignment and deploy again. The script never removes anything.
    -WhatIf changes nothing and prints the plan.

    The script reads Azure and Microsoft Entra ID and writes only with New-AzRoleAssignment, behind -WhatIf. It does not sign in: run Connect-AzAccount to azure.tenant_id
    first.

    Values come from infrastructure.yml (Import-AzlInfrastructure); a parameter of the same meaning overrides the file:
        azure.tenant_id                                  the tenant the sign-in must belong to
        azure.subscription_id, azure.resource_group      the scope
        azure.role_sets.<set>                            the roles (optional; the default is above)
        azure.automation_identity.object_id              the principal of Deployment and DeploymentSubscription (a service principal)
        azure.arc_registration_identity.object_id, .principal_type   the principal of ArcRegistration

    Exit codes: 0 every role is assigned (now, already, at a broader scope, or planned under -WhatIf); 1 an Azure call failed or a precondition failed (not signed in, wrong
    tenant, a principal or role was not found, an assignment failed); 2 a value is missing or not usable.

.PARAMETER InfrastructureFile
    The master infrastructure.yml (schema 5). Only the keys above are read.

.PARAMETER RoleSet
    Deployment, DeploymentSubscription, ArcRegistration, ArbDeployment, HciResourceProvider, ZtpKeyVault, ZtpKeyVaultGroup or TerraformState.

.PARAMETER PrincipalObjectId
    The object id (GUID) of the principal. Not a secret. Overrides the object id of the file. Not used by HciResourceProvider.

.PARAMETER PrincipalType
    User, Group or ServicePrincipal. Passed on the assignment. Required with -PrincipalObjectId or -PrincipalName unless the file gives it.

.PARAMETER PrincipalName
    The principal by name instead of by id: the display name of a service principal or group, or the user principal name of a user. Must match exactly one principal.

.PARAMETER Scope
    Optional. Overrides the scope of the set: a subscription or resource group scope (/subscriptions/<id>[/resourceGroups/<name>]).

.PARAMETER LogPath
    Optional. Also append the progress lines to this file. Keep it out of the repository.

.EXAMPLE
    ./Set-DeploymentRoleAssignments.ps1 -InfrastructureFile ./infrastructure.yml -RoleSet Deployment -WhatIf

    Prints the plan for the deployment identity of the file at the resource group of the instance, and assigns nothing.

.EXAMPLE
    Connect-AzAccount -Tenant <tenant-id>
    ./Set-DeploymentRoleAssignments.ps1 -InfrastructureFile ./infrastructure.yml -RoleSet ArcRegistration -PrincipalName <display name> -PrincipalType ServicePrincipal

    Assigns the two Arc roles. Run it again: every role is AlreadyAssigned.
#>
#Requires -Version 7.0
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][string]$InfrastructureFile,
    [Parameter(Mandatory)][ValidateSet('Deployment', 'DeploymentSubscription', 'ArcRegistration', 'ArbDeployment', 'HciResourceProvider', 'ZtpKeyVault', 'ZtpKeyVaultGroup', 'TerraformState')][string]$RoleSet,
    [string]$PrincipalObjectId,
    [ValidateSet('User', 'Group', 'ServicePrincipal')][string]$PrincipalType,
    [string]$PrincipalName,
    [string]$Scope,
    [string]$LogPath
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$logFile = $LogPath

Import-Module ([IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..', '..', '..', '..', 'common', 'infrastructure', 'AzlInfrastructure.psm1'))) -Force

$Guid = '^[0-9A-Fa-f]{8}-([0-9A-Fa-f]{4}-){3}[0-9A-Fa-f]{12}$'
$ScopePattern = '^/subscriptions/[0-9A-Fa-f]{8}(-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}(/resourceGroups/[^/]+(/providers/(Microsoft\.KeyVault/vaults|Microsoft\.Storage/storageAccounts)/[^/]+)?)?$'
$NotFound = 'NotFound|could not be found|does not exist|\b404\b'
$AlreadyExists = '(?i)RoleAssignmentExists|already exists'
# Application (client) ID of the Azure Local resource provider's service principal: a Microsoft-published constant, the same in every tenant.
$HciResourceProviderAppId = '1412d89f-b8a8-4111-b4fd-e82905cbd85d'
$DeviceManagementRole = 'Azure Stack HCI Device Management Role'

# The default roles of each set and where they apply ('ResourceGroup' or 'Subscription'); the source of each is in the help above.
$RoleSets = @{
    Deployment             = @{ Level = 'ResourceGroup'; Key = 'deployment'; Roles = @('Azure Stack HCI Administrator', 'Reader', 'Key Vault Data Access Administrator', 'Key Vault Secrets Officer', 'Key Vault Contributor', 'Storage Account Contributor') }
    DeploymentSubscription = @{ Level = 'Subscription'; Key = 'deployment_subscription'; Roles = @('Contributor', 'User Access Administrator') }
    ArcRegistration        = @{ Level = 'ResourceGroup'; Key = 'arc_registration'; Roles = @('Azure Connected Machine Onboarding', 'Azure Connected Machine Resource Administrator') }
    ArbDeployment          = @{ Level = 'Subscription'; Key = 'arb_deployment'; Roles = @('Contributor', 'Reader', 'Azure Connected Machine Onboarding', 'Azure Connected Machine Resource Administrator', 'Key Vault Secrets Officer', 'User Access Administrator') }
    HciResourceProvider    = @{ Level = 'ResourceGroup'; Key = 'hci_resource_provider'; Roles = @('Azure Connected Machine Resource Manager') }
    ZtpKeyVault            = @{ Level = 'KeyVault'; Key = 'ztp_key_vault'; Roles = @('Role Based Access Control Administrator') }
    ZtpKeyVaultGroup       = @{ Level = 'ResourceGroup'; Key = 'ztp_key_vault_group'; Roles = @('Contributor') }
    TerraformState         = @{ Level = 'StorageAccount'; Key = 'terraform_state'; Roles = @('Storage Blob Data Contributor') }
}
# Built-in role definition id of Role Based Access Control Administrator, the same in every tenant.
$RbacAdministratorRoleId = 'f58310d9-a9f6-439a-9e8d-f62e7b41a168'

function Write-Line([string]$Text) {
    Write-Information -MessageData $Text -InformationAction Continue
    if ($logFile) { Add-Content -LiteralPath $logFile -Value ('[{0:yyyy-MM-dd HH:mm:ss}] {1}' -f (Get-Date), $Text) -WhatIf:$false }
}
function Exit-InputProblem([string]$Message) { Write-Error $Message -ErrorAction Continue; exit 2 }
function Exit-Failed([string]$Message) { Write-Error $Message -ErrorAction Continue; exit 1 }
function Get-Field($Map, [string]$Key) {
    if ($Map -is [System.Collections.IDictionary] -and $Map.Contains($Key) -and $null -ne $Map[$Key]) { return ([string]$Map[$Key]).Trim() }
    ''
}

# ---- the values
try { $infra = Import-AzlInfrastructure -Path $InfrastructureFile -SkipValidation }
catch { Exit-InputProblem "Cannot read the infrastructure file: $($_.Exception.Message)" }
$tenantId = ([string](Get-AzlInfrastructureValue -Infrastructure $infra -Path 'azure.tenant_id')).Trim()
$subscriptionId = ([string](Get-AzlInfrastructureValue -Infrastructure $infra -Path 'azure.subscription_id')).Trim()
$resourceGroup = ([string](Get-AzlInfrastructureValue -Infrastructure $infra -Path 'azure.resource_group')).Trim()
if ($tenantId -notmatch $Guid) { Exit-InputProblem 'azure.tenant_id is missing or is not a GUID. It is the tenant the sign-in must belong to.' }

$set = $RoleSets[$RoleSet]
$fromFile = Get-AzlInfrastructureValue -Infrastructure $infra -Path "azure.role_sets.$($set.Key)"
$roles = @(@($fromFile) | Where-Object { $null -ne $_ -and -not [string]::IsNullOrWhiteSpace([string]$_) } | ForEach-Object { ([string]$_).Trim() } | Select-Object -Unique)
if ($roles.Count -eq 0) { $roles = @($set.Roles) }

if ($RoleSet -in 'ZtpKeyVault', 'ZtpKeyVaultGroup') {
    $osInstall = ([string](Get-AzlInfrastructureValue -Infrastructure $infra -Path 'scenario.os_install')).Trim()
    if ($osInstall -ne 'simplified') {
        Write-Line "Role set $RoleSet is for simplified provisioning (ZTP) only; scenario.os_install is '$osInstall'. Nothing to assign."
        exit 0
    }
    if (-not $Scope) {
        $reference = ([string](Get-AzlInfrastructureValue -Infrastructure $infra -Path 'provisioning.simplified.admin.password')).Trim()
        if ($reference -notmatch '^keyvault://([^/]+)/') { Exit-InputProblem 'provisioning.simplified.admin.password is not a keyvault:// reference, so the vault is not known. Give -Scope with the resource id of the vault.' }
        $vaultName = $Matches[1]
        $vaults = Get-AzlInfrastructureValue -Infrastructure $infra -Path 'key_vaults'
        $vault = @($vaults | ForEach-Object { $_ } | Where-Object { (Get-Field $_ 'name') -eq $vaultName })
        if ($vault.Count -ne 1 -or -not (Get-Field $vault[0] 'resource_group')) { Exit-InputProblem "key_vaults[] needs one entry '$vaultName' with its resource_group (and subscription_id when it is in another subscription), or give -Scope." }
        $vaultSubscription = Get-Field $vault[0] 'subscription_id'
        if (-not $vaultSubscription) { $vaultSubscription = $subscriptionId }
        $Scope = "/subscriptions/$vaultSubscription/resourceGroups/$(Get-Field $vault[0] 'resource_group')/providers/Microsoft.KeyVault/vaults/$vaultName"
        if ($RoleSet -eq 'ZtpKeyVaultGroup') { $Scope = $Scope -replace '/providers/Microsoft\.KeyVault/vaults/[^/]+$', '' }
    }
}

if ($RoleSet -eq 'TerraformState' -and -not $Scope) {
    $account = ([string](Get-AzlInfrastructureValue -Infrastructure $infra -Path 'devops.state.storage_account')).Trim()
    $accountGroup = ([string](Get-AzlInfrastructureValue -Infrastructure $infra -Path 'devops.state.resource_group')).Trim()
    $accountSubscription = ([string](Get-AzlInfrastructureValue -Infrastructure $infra -Path 'devops.state.subscription_id')).Trim()
    if (-not $accountSubscription) { $accountSubscription = $subscriptionId }
    if (-not $account -or -not $accountGroup) { Exit-InputProblem 'devops.state.storage_account and devops.state.resource_group name the state account. Set them, or give -Scope with the resource id of the account.' }
    $Scope = "/subscriptions/$accountSubscription/resourceGroups/$accountGroup/providers/Microsoft.Storage/storageAccounts/$account"
}

$targetScope = if ($Scope) { $Scope.Trim().TrimEnd('/') } elseif ($set.Level -eq 'Subscription') { if ($subscriptionId -match $Guid) { "/subscriptions/$subscriptionId" } else { '' } }
elseif ($subscriptionId -match $Guid -and $resourceGroup) { "/subscriptions/$subscriptionId/resourceGroups/$resourceGroup" } else { '' }
if (-not $targetScope) { Exit-InputProblem 'No scope: azure.subscription_id (and azure.resource_group for a resource group set) are missing or not usable, and -Scope is not given.' }
if ($targetScope -notmatch $ScopePattern) { Exit-InputProblem "The scope '$targetScope' is not a subscription, resource group, Key Vault or storage account scope." }

# ---- preconditions (read only)
foreach ($cmd in 'Get-AzContext', 'Get-AzADServicePrincipal', 'Get-AzADUser', 'Get-AzADGroup', 'Get-AzRoleDefinition', 'Get-AzRoleAssignment', 'New-AzRoleAssignment') {
    if (-not (Get-Command -Name $cmd -ErrorAction SilentlyContinue)) { Exit-Failed "$cmd was not found. Install the Az.Accounts and Az.Resources modules: Install-Module Az.Accounts, Az.Resources -Scope CurrentUser." }
}
$context = Get-AzContext
if (-not $context) { Exit-Failed 'Not signed in to Azure. Run Connect-AzAccount -Tenant <azure.tenant_id>.' }
if ([string]$context.Tenant.Id -ne $tenantId) { Exit-Failed "Signed in to tenant $($context.Tenant.Id), but azure.tenant_id is $tenantId. Sign in to the right tenant." }

# ---- the principal
$objectId = $PrincipalObjectId.Trim()
$type = $PrincipalType
if ($RoleSet -eq 'HciResourceProvider') {
    $found = @(Get-AzADServicePrincipal -ApplicationId $HciResourceProviderAppId -ErrorAction Stop | Where-Object { $_ })
    if ($found.Count -eq 0) { Exit-Failed "The Azure Local resource provider service principal (application $HciResourceProviderAppId) does not exist in the tenant. Register the Microsoft.AzureStackHCI resource provider first." }
    $objectId = [string]$found[0].Id; $type = 'ServicePrincipal'
}
elseif ($PrincipalName) {
    if (-not $type) { Exit-InputProblem 'Give -PrincipalType with -PrincipalName.' }
    $found = @(switch ($type) {
        'ServicePrincipal' { @(Get-AzADServicePrincipal -DisplayName $PrincipalName -ErrorAction Stop | Where-Object { $_ -and [string]$_.DisplayName -ceq $PrincipalName }) }
        'Group' { @(Get-AzADGroup -DisplayName $PrincipalName -ErrorAction Stop | Where-Object { $_ -and [string]$_.DisplayName -ceq $PrincipalName }) }
        'User' { @(Get-AzADUser -UserPrincipalName $PrincipalName -ErrorAction Stop | Where-Object { $_ }) }
    })
    if ($found.Count -eq 0) { Exit-Failed "No $type named '$PrincipalName' was found in the tenant." }
    if ($found.Count -gt 1) { Exit-Failed "$($found.Count) principals of type $type match '$PrincipalName', so the principal is not known. Use -PrincipalObjectId." }
    $objectId = [string]$found[0].Id
}
elseif (-not $objectId) {
    switch ($RoleSet) {
        { $_ -in 'Deployment', 'DeploymentSubscription', 'ZtpKeyVault', 'ZtpKeyVaultGroup', 'TerraformState' } { $objectId = Get-Field (Get-AzlInfrastructureValue -Infrastructure $infra -Path 'azure.automation_identity') 'object_id'; if (-not $type) { $type = 'ServicePrincipal' } }
        'ArcRegistration' { $arc = Get-AzlInfrastructureValue -Infrastructure $infra -Path 'azure.arc_registration_identity'; $objectId = Get-Field $arc 'object_id'; if (-not $type) { $type = Get-Field $arc 'principal_type' } }
    }
}
if (-not $objectId) { Exit-InputProblem 'No principal: give -PrincipalObjectId or -PrincipalName, or set the object id of the identity in the file (azure.automation_identity.object_id, azure.arc_registration_identity.object_id).' }
if ($objectId -notmatch $Guid) { Exit-InputProblem "The principal object id '$objectId' is not a GUID." }
if (-not $type) { Exit-InputProblem 'The principal type is missing: give -PrincipalType User, Group or ServicePrincipal.' }

Write-Line "Role set $RoleSet ($($roles.Count) role(s)) for $type $objectId at $targetScope"
Write-Line 'The identity that runs this script needs Role Based Access Control Administrator or User Access Administrator at the scope; the roles listed do not grant role assignment rights.'

# A leftover assignment of an earlier portal attempt makes the ARM deployment fail with "Role assignment already exists": report it, never remove it.
if ($RoleSet -in 'Deployment', 'DeploymentSubscription') {
    try {
        $leftover = @(Get-AzRoleAssignment -Scope $targetScope -RoleDefinitionName $DeviceManagementRole -ErrorAction Stop | Where-Object { $_ })
        if ($leftover.Count -gt 0) { Write-Warning "$($leftover.Count) '$DeviceManagementRole' assignment(s) exist at $targetScope (an earlier portal attempt?). If the ARM deployment fails with 'Role assignment already exists' (AzureStackHCIDeviceManagementRole-RoleAssignment), delete that assignment and deploy again." }
    }
    catch { Write-Verbose "The existing Device Management assignments could not be read: $($_.Exception.Message)" }
}

$results = foreach ($role in $roles) {
    $row = [ordered]@{ Role = $role; Scope = $targetScope; Action = ''; Detail = '' }
    try {
        $def = $null
        try { $def = Get-AzRoleDefinition -Name $role -Scope $targetScope -ErrorAction Stop }
        catch { if ($_.Exception.Message -notmatch $NotFound) { throw } }
        if (-not $def) {
            $row.Action = 'Failed'; $row.Detail = "The role '$role' was not found at $targetScope. Check the spelling against Get-AzRoleDefinition."
            Write-Warning "${role}: $($row.Detail)"
        }
        else {
            $held = @(Get-AzRoleAssignment -ObjectId $objectId -RoleDefinitionName $role -Scope $targetScope -ErrorAction Stop | Where-Object { $_ })
            $exact = @($held | Where-Object { ([string]$_.Scope).TrimEnd('/') -ieq $targetScope })
            $broader = @($held | Where-Object { $s = ([string]$_.Scope).TrimEnd('/'); $s -ine $targetScope -and ($s -eq '' -or $targetScope.StartsWith("$s/", [StringComparison]::OrdinalIgnoreCase)) })
            if ($exact.Count -gt 0) { $row.Action = 'AlreadyAssigned'; Write-Line "[held]     $role at $targetScope, nothing changed." }
            elseif ($broader.Count -gt 0) { $row.Action = 'HeldAtBroaderScope'; $row.Detail = "held at $($broader[0].Scope)"; Write-Line "[held]     $role is held at a broader scope ($($broader[0].Scope)), nothing added." }
            elseif ($PSCmdlet.ShouldProcess("$type $objectId", "Assign the role '$role' at $targetScope")) {
                try {
                    $assignment = @{ ObjectId = $objectId; ObjectType = $type; RoleDefinitionName = $role; Scope = $targetScope; ErrorAction = 'Stop' }
                    if ($RoleSet -eq 'ZtpKeyVault') {
                        # Only Role Based Access Control Administrator, only to a service principal, never to the identity itself.
                        $assignment.Condition = "((!(ActionMatches{'Microsoft.Authorization/roleAssignments/write'})) OR (@Request[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {$RbacAdministratorRoleId} AND @Request[Microsoft.Authorization/roleAssignments:PrincipalType] ForAnyOfAnyValues:StringEqualsIgnoreCase {'ServicePrincipal'} AND @Request[Microsoft.Authorization/roleAssignments:PrincipalId] ForAnyOfAllValues:GuidNotEquals {$objectId})) AND ((!(ActionMatches{'Microsoft.Authorization/roleAssignments/delete'})) OR (@Resource[Microsoft.Authorization/roleAssignments:RoleDefinitionId] ForAnyOfAnyValues:GuidEquals {$RbacAdministratorRoleId}))"
                        $assignment.ConditionVersion = '2.0'
                    }
                    $null = New-AzRoleAssignment @assignment
                    $row.Action = 'Assigned'; Write-Line "[assigned] $role at $targetScope."
                }
                catch {
                    if ($_.Exception.Message -match $AlreadyExists) { $row.Action = 'AlreadyAssigned'; $row.Detail = 'Azure reports an equivalent assignment already exists.'; Write-Line "[held]     $role at ${targetScope}: Azure reports it already exists." }
                    else { throw }
                }
            }
            else { $row.Action = 'WouldAssign'; Write-Line "[plan]     $type $objectId would get $role at $targetScope." }
        }
    }
    catch {
        $row.Action = 'Failed'; $row.Detail = $_.Exception.Message
        if ($row.Detail -match '(?i)AuthorizationFailed|does not have authorization') { $row.Detail += ' The identity that runs this script needs Role Based Access Control Administrator or User Access Administrator at the scope.' }
        Write-Warning "${role}: $($row.Detail)"
    }
    [pscustomobject]$row
}

$results = @($results)
$count = { param($a) @($results | Where-Object Action -EQ $a).Count }
$assigned = & $count 'Assigned'; $already = (& $count 'AlreadyAssigned') + (& $count 'HeldAtBroaderScope'); $planned = & $count 'WouldAssign'; $failed = & $count 'Failed'
Write-Line "Summary: $assigned assigned, $already already held, $planned planned, $failed failed."
[pscustomobject]@{ RoleSet = $RoleSet; PrincipalObjectId = $objectId; PrincipalType = $type; Scope = $targetScope; Assigned = $assigned; AlreadyAssigned = $already; Planned = $planned; Failed = $failed; Assignments = $results }
if ($failed -gt 0) { exit 1 }
exit 0
