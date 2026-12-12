<#
.SYNOPSIS
    Creates the Azure Policy that enables Remote Desktop on Azure Local nodes (Arc-enabled machines), assigns it with a
    managed identity, and optionally starts the remediation task.

.DESCRIPTION
    Takes the custom policy definition in config/azure/policy/definitions/enable-rdp-azure-local-nodes.json (effect
    deployIfNotExists, target Microsoft.HybridCompute/machines) and:

      1. creates or updates the definition in the subscription (azure.subscription_id);
      2. assigns it at the scope you choose (resource group azure.resource_group by default, or the whole subscription) with
         a system-assigned managed identity placed in azure.location;
      3. grants that identity the role(s) the definition lists in details.roleDefinitionIds (Azure Connected Machine
         Resource Administrator: it may write Run Commands on Arc machines) at the assignment scope;
      4. with -StartRemediation, starts a remediation task so that the nodes that are already non-compliant are fixed now.
         New and updated machines are remediated by the policy itself.

    Why Run Command: Azure Policy cannot read the Remote Desktop setting of an operating system. Machine configuration (guest
    configuration) can, but it needs a custom DSC package built, signed and hosted in a storage account. Run Command is built
    into the Connected Machine agent, needs no extension, package or storage, and runs on the node as SYSTEM. The script it
    runs is idempotent. See docs/enable-rdp-policy.md for the trade-offs.

    Remote Desktop stays scoped by the node firewall: the script only turns Remote Desktop on (Enable-ASRemoteDesktop, or the
    registry value and the built-in rule group where that cmdlet is missing). It changes no firewall address scope, profile
    or port.

    This script changes Azure (policy definition, assignment, role assignment, remediation task). Run it with -WhatIf first:
    -WhatIf reads the file and the definition, prints what would be created and sends nothing to Azure (no sign-in needed).
    Idempotent: an existing definition is updated, an existing assignment and role assignment are reported and kept.

    It does not sign in: run Connect-AzAccount to the tenant in azure.tenant_id first. Needs Az.Accounts and Az.Resources
    (Az.PolicyInsights for -StartRemediation) and rights to write policy and role assignments at the scope (Owner, or
    Resource Policy Contributor plus User Access Administrator). Nothing prompts.

    Values come only from infrastructure.yml (read through Import-AzlInfrastructure):
        azure.tenant_id        the tenant the sign-in must belong to
        azure.location         the region of the assignment's managed identity
        azure.subscription_id  the subscription of the definition and the assignment
        azure.resource_group   the resource group of the Arc machines (assignment scope unless -ScopeLevel Subscription)

    Exit codes: 0 done (created, updated, already in place, or planned under -WhatIf); 1 an Azure call or a precondition
    failed; 2 a value in the file or the definition is missing or not usable, nothing was sent to Azure.

.PARAMETER InfrastructureFile
    The master infrastructure.yml (schema 5). Only the keys above are read.

.PARAMETER DefinitionPath
    The policy definition file. Default: config/azure/policy/definitions/enable-rdp-azure-local-nodes.json in this repository.
    The policy and assignment take the file name (without .json) as their name.

.PARAMETER ScopeLevel
    ResourceGroup (default): assign on azure.resource_group. Subscription: assign on azure.subscription_id.

.PARAMETER RunCommandName
    Optional. Overrides the definition's runCommandName parameter. A new name makes every node run the script again.

.PARAMETER EnforcementMode
    Default (policy applies to new and updated machines) or DoNotEnforce (the assignment only reports; a remediation task still
    works). Default: Default.

.PARAMETER StartRemediation
    Also start a remediation task for the machines that are already non-compliant. Evaluation must have run first: a new
    assignment is evaluated within about 30 minutes; the task finds nothing before that. Run the script again with
    -StartRemediation then.

.PARAMETER SkipRoleAssignment
    Do not grant the identity its roles (someone else does, for example through your own access process).

.PARAMETER LogPath
    Optional. Also append the progress lines to this file. Keep it out of the repository.

.EXAMPLE
    ./New-RdpRemediationPolicy.ps1 -InfrastructureFile ./infrastructure.yml -WhatIf

    Shows what would be created and sends nothing to Azure.

.EXAMPLE
    Connect-AzAccount -Tenant <tenant-id>
    ./New-RdpRemediationPolicy.ps1 -InfrastructureFile ./infrastructure.yml

    Creates the definition, the assignment on the cluster's resource group and the role assignment.

.EXAMPLE
    ./New-RdpRemediationPolicy.ps1 -InfrastructureFile ./infrastructure.yml -StartRemediation

    After the first compliance evaluation: fixes the nodes that are already non-compliant.
#>
#Requires -Version 7.0
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][string]$InfrastructureFile,
    [string]$DefinitionPath,
    [ValidateSet('ResourceGroup', 'Subscription')][string]$ScopeLevel = 'ResourceGroup',
    [string]$RunCommandName,
    [ValidateSet('Default', 'DoNotEnforce')][string]$EnforcementMode = 'Default',
    [switch]$StartRemediation,
    [switch]$SkipRoleAssignment,
    [string]$LogPath
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$logFile = $LogPath

Import-Module ([IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..', 'infrastructure', 'AzlInfrastructure.psm1'))) -Force

$Guid = '^[0-9A-Fa-f]{8}-([0-9A-Fa-f]{4}-){3}[0-9A-Fa-f]{12}$'
# Azure resource group names: 1 to 90 letters, digits, underscores, hyphens, periods and parentheses, not ending in a period (Learn: naming rules).
$GroupName = '^[-\w\._\(\)]{0,89}[-\w_\(\)]$'

function Write-Line([string]$Text) {
    Write-Information -MessageData $Text -InformationAction Continue
    if ($logFile) { Add-Content -LiteralPath $logFile -Value ('[{0:yyyy-MM-dd HH:mm:ss}] {1}' -f (Get-Date), $Text) -WhatIf:$false }
}
function Exit-InputProblem([string]$Message) { Write-Error $Message -ErrorAction Continue; exit 2 }
function Exit-Failed([string]$Message) { Write-Error $Message -ErrorAction Continue; exit 1 }
function Get-Text([string]$Path) { ([string](Get-AzlInfrastructureValue -Infrastructure $infra -Path $Path)).Trim() }

# ---- the values, from infrastructure.yml only
try { $infra = Import-AzlInfrastructure -Path $InfrastructureFile -SkipValidation }
catch { Exit-InputProblem "Cannot read the infrastructure file: $($_.Exception.Message)" }

$tenantId = Get-Text 'azure.tenant_id'
$subscriptionId = Get-Text 'azure.subscription_id'
$location = Get-Text 'azure.location'
$resourceGroup = Get-Text 'azure.resource_group'
if ($tenantId -notmatch $Guid) { Exit-InputProblem 'azure.tenant_id is missing or is not a GUID. It is the tenant the sign-in must belong to.' }
if ($subscriptionId -notmatch $Guid -or $subscriptionId -eq [guid]::Empty.ToString()) { Exit-InputProblem 'azure.subscription_id is missing, not a GUID or the all-zero placeholder.' }
if (-not $location) { Exit-InputProblem 'azure.location is missing. The assignment''s managed identity needs a region.' }
if ($ScopeLevel -eq 'ResourceGroup') {
    if ($resourceGroup -notmatch $GroupName) { Exit-InputProblem 'azure.resource_group is missing or is not a valid resource group name. It is the resource group of the Arc machines.' }
    $scope = "/subscriptions/$subscriptionId/resourceGroups/$resourceGroup"
}
else { $scope = "/subscriptions/$subscriptionId" }

# ---- the definition, from the file
if (-not $DefinitionPath) { $DefinitionPath = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..', '..', '..', 'config', 'azure', 'policy', 'definitions', 'enable-rdp-azure-local-nodes.json')) }
if (-not (Test-Path -LiteralPath $DefinitionPath -PathType Leaf)) { Exit-InputProblem "The policy definition file '$DefinitionPath' was not found." }
try { $definition = Get-Content -LiteralPath $DefinitionPath -Raw | ConvertFrom-Json -AsHashtable -Depth 50 }
catch { Exit-InputProblem "The policy definition file is not valid JSON: $($_.Exception.Message)" }
$props = $definition['properties']
if (-not $props -or -not $props['policyRule'] -or -not $props['parameters'] -or -not $props['displayName']) { Exit-InputProblem 'The policy definition needs properties.displayName, parameters and policyRule.' }
$policyName = [IO.Path]::GetFileNameWithoutExtension($DefinitionPath)
$roleIds = @($props['policyRule']['then']['details']['roleDefinitionIds'])
if ($RunCommandName -and -not $props['parameters'].ContainsKey('runCommandName')) { Exit-InputProblem 'The definition has no runCommandName parameter to override.' }
if ($RunCommandName -and $RunCommandName -notmatch '^[a-zA-Z0-9-_\.]+$') { Exit-InputProblem '-RunCommandName may hold letters, digits, hyphen, underscore and period only.' }
$policyId = "/subscriptions/$subscriptionId/providers/Microsoft.Authorization/policyDefinitions/$policyName"
$assignmentId = "$scope/providers/Microsoft.Authorization/policyAssignments/$policyName"

Write-Line "Definition  : $policyName ($($props['displayName']))"
Write-Line "Assignment  : $assignmentId (identity in $location, roles: $($roleIds.Count), enforcement $EnforcementMode)"

# ---- preconditions (read only); -WhatIf needs no sign-in
if (-not $WhatIfPreference) {
    $cmds = 'Get-AzContext', 'Set-AzContext', 'Get-AzPolicyDefinition', 'New-AzPolicyDefinition', 'Set-AzPolicyDefinition', 'Get-AzPolicyAssignment', 'New-AzPolicyAssignment', 'Get-AzRoleAssignment', 'New-AzRoleAssignment'
    if ($StartRemediation) { $cmds += 'Start-AzPolicyRemediation' }
    foreach ($cmd in $cmds) {
        if (-not (Get-Command -Name $cmd -ErrorAction SilentlyContinue)) { Exit-Failed "$cmd was not found. Install the Az.Accounts, Az.Resources and Az.PolicyInsights modules: Install-Module Az.Accounts, Az.Resources, Az.PolicyInsights -Scope CurrentUser." }
    }
    $context = Get-AzContext
    if (-not $context) { Exit-Failed 'Not signed in to Azure. Run Connect-AzAccount -Tenant <azure.tenant_id>.' }
    if ([string]$context.Tenant.Id -ne $tenantId) { Exit-Failed "Signed in to tenant $($context.Tenant.Id), but azure.tenant_id is $tenantId. Sign in to the right tenant." }
}
$originalContext = if (-not $WhatIfPreference) { $context } else { $null }

$rows = [System.Collections.Generic.List[object]]::new()
function Add-Row([string]$Step, [string]$Action, [string]$Detail = '') {
    $rows.Add([pscustomobject]@{ Step = $Step; Action = $Action; Detail = $Detail })
    Write-Line "[$Action] $Step$(if ($Detail) { ": $Detail" })"
}

try {
    if (-not $WhatIfPreference) { $null = Set-AzContext -SubscriptionId $subscriptionId -Tenant $tenantId -ErrorAction Stop }

    # 1. the definition
    $definitionObject = $null
    $existingDefinition = if ($WhatIfPreference) { $null } else { Get-AzPolicyDefinition -Name $policyName -SubscriptionId $subscriptionId -ErrorAction SilentlyContinue -WarningAction SilentlyContinue }
    $definitionArgs = @{
        Name        = $policyName
        DisplayName = [string]$props['displayName']
        Description = [string]$props['description']
        Policy      = ($props['policyRule'] | ConvertTo-Json -Depth 50 -Compress)
        Parameter   = ($props['parameters'] | ConvertTo-Json -Depth 50 -Compress)
        Metadata    = ($props['metadata'] | ConvertTo-Json -Depth 10 -Compress)
        Mode        = [string]$props['mode']
    }
    if ($existingDefinition) {
        if ($PSCmdlet.ShouldProcess($policyId, 'Update policy definition')) {
            $definitionObject = Set-AzPolicyDefinition @definitionArgs -SubscriptionId $subscriptionId -WarningAction SilentlyContinue -ErrorAction Stop
            Add-Row -Step 'PolicyDefinition' -Action 'Updated' -Detail $policyId
        }
        else { Add-Row -Step 'PolicyDefinition' -Action 'WouldUpdate' -Detail $policyId }
    }
    elseif ($PSCmdlet.ShouldProcess($policyId, 'Create policy definition')) {
        $definitionObject = New-AzPolicyDefinition @definitionArgs -SubscriptionId $subscriptionId -WarningAction SilentlyContinue -ErrorAction Stop
        Add-Row -Step 'PolicyDefinition' -Action 'Created' -Detail $policyId
    }
    else { Add-Row -Step 'PolicyDefinition' -Action 'WouldCreate' -Detail $policyId }

    # 2. the assignment, with a system-assigned managed identity
    $assignment = if ($WhatIfPreference) { $null } else { Get-AzPolicyAssignment -Scope $scope -Name $policyName -ErrorAction SilentlyContinue -WarningAction SilentlyContinue | Where-Object { $_ -and [string]$_.Scope -eq $scope } | Select-Object -First 1 }
    if ($assignment) { Add-Row -Step 'PolicyAssignment' -Action 'AlreadyAssigned' -Detail $assignmentId }
    elseif ($PSCmdlet.ShouldProcess($assignmentId, 'Create policy assignment')) {
        $assignArgs = @{
            Name            = $policyName
            DisplayName     = [string]$props['displayName']
            Scope           = $scope
            PolicyDefinition = $definitionObject
            IdentityType    = 'SystemAssigned'
            Location        = $location
            EnforcementMode = $EnforcementMode
        }
        if ($RunCommandName) { $assignArgs.PolicyParameterObject = @{ runCommandName = $RunCommandName } }
        $assignment = New-AzPolicyAssignment @assignArgs -WarningAction SilentlyContinue -ErrorAction Stop
        Add-Row -Step 'PolicyAssignment' -Action 'Created' -Detail $assignmentId
    }
    else { Add-Row -Step 'PolicyAssignment' -Action 'WouldCreate' -Detail $assignmentId }

    # 3. the roles of the assignment's identity
    if ($SkipRoleAssignment) { Add-Row -Step 'RoleAssignment' -Action 'Skipped' -Detail '-SkipRoleAssignment: the identity needs the roles in the definition (details.roleDefinitionIds) before a remediation can work.' }
    else {
        foreach ($roleId in $roleIds) {
            $roleGuid = ([string]$roleId -split '/')[-1]
            if ($roleGuid -notmatch $Guid) { Exit-InputProblem "details.roleDefinitionIds holds '$roleId', which is not a role definition id." }
            $label = "role $roleGuid at $scope"
            # Az.Resources returns the identity as Identity.PrincipalId.
            $principal = ''
            if ($assignment -and $assignment.PSObject.Properties['Identity'] -and $assignment.Identity) { $principal = [string]$assignment.Identity.PrincipalId }
            $has = if ($principal) { @(Get-AzRoleAssignment -ObjectId $principal -RoleDefinitionId $roleGuid -Scope $scope -ErrorAction SilentlyContinue).Count } else { 0 }
            if ($has) { Add-Row -Step 'RoleAssignment' -Action 'AlreadyGranted' -Detail $label }
            elseif ($PSCmdlet.ShouldProcess($label, 'Grant to the assignment identity')) {
                # A new identity takes a moment to reach Microsoft Entra ID everywhere: retry on 'does not exist'.
                for ($try = 1; ; $try++) {
                    try { $null = New-AzRoleAssignment -ObjectId $principal -ObjectType ServicePrincipal -RoleDefinitionId $roleGuid -Scope $scope -ErrorAction Stop -WarningAction SilentlyContinue; break }
                    catch {
                        if ($try -ge 6 -or $_.Exception.Message -notmatch '(?i)does not exist|PrincipalNotFound|replication') { throw }
                        Write-Warning "The identity is not visible yet, retrying in 20 s (attempt $try of 5)."; Start-Sleep -Seconds 20
                    }
                }
                Add-Row -Step 'RoleAssignment' -Action 'Granted' -Detail $label
            }
            else { Add-Row -Step 'RoleAssignment' -Action 'WouldGrant' -Detail $label }
        }
    }

    # 4. the remediation task for machines that are non-compliant already
    if ($StartRemediation) {
        $taskName = "$policyName-$((Get-Date).ToUniversalTime().ToString('yyyyMMddHHmmss'))"
        if ($PSCmdlet.ShouldProcess($assignmentId, "Start remediation task '$taskName'")) {
            $null = Start-AzPolicyRemediation -Name $taskName -Scope $scope -PolicyAssignmentId $assignmentId -WarningAction SilentlyContinue -ErrorAction Stop
            Add-Row -Step 'Remediation' -Action 'Started' -Detail "$taskName (track it under Policy > Remediation, or Get-AzPolicyRemediation)"
        }
        else { Add-Row -Step 'Remediation' -Action 'WouldStart' -Detail $taskName }
    }
    else { Add-Row -Step 'Remediation' -Action 'NotRequested' -Detail 'Run again with -StartRemediation after the first compliance evaluation (about 30 minutes after the assignment).' }
}
catch { Exit-Failed "An Azure call failed in subscription ${subscriptionId}: $($_.Exception.Message)" }
finally {
    if ($originalContext -and $originalContext.PSObject.Properties['Subscription'] -and $originalContext.Subscription -and $originalContext.Subscription.PSObject.Properties['Id']) {
        try { $null = Set-AzContext -SubscriptionId $originalContext.Subscription.Id -Tenant $tenantId -ErrorAction Stop } catch { Write-Verbose "Could not restore the original subscription context: $($_.Exception.Message)" }
    }
}

$rows
exit 0
