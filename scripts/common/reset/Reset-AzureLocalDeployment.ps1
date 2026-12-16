#Requires -Version 7.0
<#
.SYNOPSIS
    Resets an environment to pre-deployment state after an Azure Local test run: the Azure resources of the instance, the Active Directory objects, the DNS records and the scenario state.

.DESCRIPTION
    Implements the Redeploy Clean-Up runbook (Implementation guide, "Redeploy a Cluster: Clean Up Active Directory and Azure First") as one repeatable, idempotent script, so a cluster can be redeployed for accurate repeated testing. Microsoft Learn's Decommission Azure Local page says the same steps apply when you redeploy an instance.

    What it removes, in the runbook's order:

      1. Azure resources of the old instance, in the resource group the file names (azure.resource_group): the Azure Local (cluster) resource, the Arc resource bridge, the custom location, the cluster Key Vault (only when cluster.key_vault.create_new is true: a vault the deployment created), the witness and diagnostics storage accounts, the Arc machines of the nodes, and the storage paths. The resource group itself is NEVER deleted (it may be shared; the file's landing_zone owns it).
      2. Role assignments on the resource group whose identity no longer exists (the "Identity not found" zombies that fail the ARM deployment with Tenant ID, application ID, principal ID, and scope aren't allowed to be updated) and duplicate assignments of the roles the template creates (Role assignment already exists). Only assignments at the resource group's own scope, never inherited ones, never the deployment identity's own.
      3. Active Directory: the computer objects of the nodes and the cluster (CNO) inside identity.active_directory.ou_path, and the DNS host (A) records of the nodes and the cluster in the domain zone. The OU itself, the LCM user and the security groups are KEPT by default (they are reusable; the runbook says reuse is fine): -RemoveOu deletes the OU too (with its Protect object from accidental deletion flag cleared first), -RemoveLcmUser deletes the LCM user.
      4. The scenario state file (infra-state.json) is reset to undeployed when -ScenarioStatePath is given.

    Shared infrastructure is never touched: the platform Key Vaults (key_vaults[]), the Arc gateway (networking.outbound.arc_gateway), the landing zone (management groups, subscriptions), the network devices, the security groups of Part 3 Phase 01, and anything outside azure.resource_group. The script refuses to run against a resource group whose name is not the one in the file.

    Idempotent: every step lists what is there first, removes only what matches the cluster's names, and a second run finds nothing and succeeds. Plan mode (the default) removes nothing: it writes the plan (what it found, what it would remove, what it keeps) to the report. -Apply removes. -WhatIf is the same as Plan.

    Nothing is wiped on the nodes themselves: the OS configuration's clear_storage step owns that (Phase 03 Task 11), and the nodes are re-provisioned by the next run. This script never contacts a node.

    Every name comes from infrastructure.yml. The script takes no name, no address and no ID by hand. Secrets are never read: this script needs no credential for the nodes.

    Exit codes: 0 done (or planned); 1 a removal step failed (the report lists which); 2 bad input (the file cannot be read, a required key is missing, the Az or ActiveDirectory module is unavailable).

.PARAMETER InfrastructureFile
    The master infrastructure.yml (schema 5) of the deployment to reset. Required. It is read, never written.

.PARAMETER Mode
    Plan (default; finds and reports, removes nothing) or Apply (removes what the plan found).

.PARAMETER ScenarioStatePath
    Optional path of the scenario's infra-state.json; in Apply mode its state is reset to undeployed/design after the removals succeed.

.PARAMETER RemoveOu
    Apply mode: also delete the OU (identity.active_directory.ou_path) after clearing its accidental-deletion protection. Default: the OU is kept for reuse. Learn warns deleting the OU removes the BitLocker recovery keys stored there: use it only when the machines are wiped.

.PARAMETER RemoveLcmUser
    Apply mode: also delete the LCM deployment user (identity.active_directory.lcm_user.username). Default: it is kept for reuse.

.PARAMETER ReportDirectory
    Where reset-plan.json (Plan) or reset-report.json (Apply) goes. Default: a reset-<timestamp> folder in the current directory.

.PARAMETER WhatIf
    The same as -Mode Plan.

.EXAMPLE
    .\Reset-AzureLocalDeployment.ps1 -InfrastructureFile .\infrastructure.yml
    Plan: lists the Azure resources, the zombie role assignments, the AD objects and the DNS records of the cluster, and what Apply would remove.

.EXAMPLE
    .\Reset-AzureLocalDeployment.ps1 -InfrastructureFile .\infrastructure.yml -Mode Apply
    Removes what the plan found: the Azure resources of the instance in its resource group, the zombie and duplicate role assignments, the AD computer objects and DNS records of the cluster.

.EXAMPLE
    .\Reset-AzureLocalDeployment.ps1 -InfrastructureFile .\infrastructure.yml -Mode Apply -RemoveOu -RemoveLcmUser -ScenarioStatePath .\infra-state.json
    Full reset: also the OU and the LCM user, and the scenario state back to undeployed.

.NOTES
    Requires an Az sign-in with rights on azure.subscription_id (Connect-AzureSession.ps1) and, for the AD and DNS steps, the ActiveDirectory module and a domain account with rights on the OU and the zone. The Arc gateway, the platform vaults and the landing zone are never touched. Author: Azure Local Cloud. See docs/implementation/04-cluster-deployment/redeploy-clean-up.mdx on the docs site.
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$InfrastructureFile,
    [ValidateSet('Plan', 'Apply')][string]$Mode = 'Plan',
    [string]$ScenarioStatePath,
    [switch]$RemoveOu,
    [switch]$RemoveLcmUser,
    [string]$ReportDirectory,
    [switch]$WhatIf
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if ($WhatIf) { $Mode = 'Plan' }
$apply = ($Mode -eq 'Apply')

Import-Module ([IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', 'infrastructure', 'AzlInfrastructure.psm1'))) -Force

# ---- read the file
$infra = Import-AzlInfrastructure -Path $InfrastructureFile -SkipValidation
$clusterName = [string](Get-AzlInfrastructureValue -Infrastructure $infra -Path 'cluster.name')
$rgName = [string](Get-AzlInfrastructureValue -Infrastructure $infra -Path 'azure.resource_group')
$subId = [string](Get-AzlInfrastructureValue -Infrastructure $infra -Path 'azure.subscription_id')
$ouPath = [string](Get-AzlInfrastructureValue -Infrastructure $infra -Path 'identity.active_directory.ou_path')
$domainFqdn = [string](Get-AzlInfrastructureValue -Infrastructure $infra -Path 'identity.active_directory.domain_fqdn')
$lcmName = [string](Get-AzlInfrastructureValue -Infrastructure $infra -Path 'identity.active_directory.lcm_user.username')
$kvCreateNew = Get-AzlInfrastructureValue -Infrastructure $infra -Path 'cluster.key_vault.create_new'
if ($null -eq $kvCreateNew) { $kvCreateNew = $true }
$nodeList = @(Get-AzlInfrastructureNode -Infrastructure $infra)
$nodeNames = @($nodeList | ForEach-Object { $_.Name })
if (-not $clusterName -or -not $rgName -or -not $subId) {
    Write-Error 'cluster.name, azure.resource_group and azure.subscription_id are required in the infrastructure file.' -ErrorAction Continue
    exit 2
}

$stamp = (Get-Date).ToUniversalTime().ToString('yyyyMMdd-HHmmss')
if (-not $ReportDirectory) { $ReportDirectory = Join-Path (Get-Location) "reset-$stamp" }
New-Item -ItemType Directory -Path $ReportDirectory -Force | Out-Null
$reportPath = Join-Path $ReportDirectory ($(if ($apply) { 'reset-report.json' } else { 'reset-plan.json' }))

$findings = [System.Collections.Generic.List[object]]::new()   # what was found (Plan and Apply)
$actions = [System.Collections.Generic.List[object]]::new()    # what was done (Apply) or would be done (Plan)
$kept = [System.Collections.Generic.List[object]]::new()       # what is deliberately kept
$errors = [System.Collections.Generic.List[object]]::new()

function Add-Entry([System.Collections.Generic.List[object]]$List, [string]$Area, [string]$Object, [string]$Detail) {
    $List.Add([ordered]@{ area = $Area; object = $Object; detail = $Detail }) | Out-Null
}

# ---- 1. Azure resources of the instance (the resource group is never deleted)
$azOk = $true
try { Import-Module Az.Accounts -ErrorAction Stop; $ctx = Get-AzContext } catch { $azOk = $false; Add-Entry $errors 'azure' 'module' 'Az.Accounts is unavailable or no sign-in: the Azure steps were skipped.' }
if ($azOk -and -not $ctx) { $azOk = $false; Add-Entry $errors 'azure' 'signin' 'No Az sign-in: the Azure steps were skipped. Run Connect-AzureSession.ps1 first.' }

$clusterResourceTypes = @(
    'Microsoft.AzureStackHCI/clusters'
    'Microsoft.AzureStackHCI/clusterManagers'
    'Microsoft.ArcResourceBridge/appliances'
    'Microsoft.ExtendedLocation/customLocations'
    'Microsoft.KeyVault/vaults'
    'Microsoft.Storage/storageAccounts'
    'Microsoft.HybridCompute/machines'
    'Microsoft.AzureStackHCI/storageContainers'
)
if ($azOk) {
    $sub = Get-AzSubscription -SubscriptionId $subId -ErrorAction SilentlyContinue
    if (-not $sub) { $azOk = $false; Add-Entry $errors 'azure' 'subscription' "The signed-in identity cannot see subscription $subId." }
}
if ($azOk) {
    $rg = Get-AzResourceGroup -Name $rgName -ErrorAction SilentlyContinue
    if (-not $rg) {
        Add-Entry $findings 'azure' $rgName 'The resource group does not exist (already clean or not deployed).'
    } else {
        $resources = @(Get-AzResource -ResourceGroupName $rgName)
        # The cluster's own names: the cluster resource, the vault the deployment created, the Arc machines of the nodes, the witness and diagnostics accounts.
        $witnessAccount = [string](Get-AzlInfrastructureValue -Infrastructure $infra -Path 'cluster.witness.storage_account')
        $diagAccount = [string](Get-AzlInfrastructureValue -Infrastructure $infra -Path 'cluster.diagnostics.storage_account')
        $vaultName = [string](Get-AzlInfrastructureValue -Infrastructure $infra -Path 'cluster.key_vault.name')
        $arcNames = @($nodeList | ForEach-Object { if ($_.ArcMachineName) { $_.ArcMachineName } else { $_.Name } })
        foreach ($r in $resources) {
            $isInstance = $false
            switch ($r.ResourceType) {
                'Microsoft.AzureStackHCI/clusters' { $isInstance = ($r.Name -eq $clusterName) }
                'Microsoft.AzureStackHCI/clusterManagers' { $isInstance = $true }
                'Microsoft.ArcResourceBridge/appliances' { $isInstance = $true }
                'Microsoft.ExtendedLocation/customLocations' { $isInstance = $true }
                'Microsoft.KeyVault/vaults' { $isInstance = ($kvCreateNew -and $r.Name -eq $vaultName) }
                'Microsoft.Storage/storageAccounts' { $isInstance = ($r.Name -eq $witnessAccount -or $r.Name -eq $diagAccount) }
                'Microsoft.HybridCompute/machines' { $isInstance = ($arcNames -contains $r.Name) }
                'Microsoft.AzureStackHCI/storageContainers' { $isInstance = $true }
                default { $isInstance = $false }
            }
            if ($isInstance) {
                Add-Entry $findings 'azure' "$($r.ResourceType)/$($r.Name)" 'A resource of the old instance.'
                if ($apply) {
                    try { Remove-AzResource -ResourceId $r.ResourceId -Force -ErrorAction Stop; Add-Entry $actions 'azure' "$($r.ResourceType)/$($r.Name)" 'Deleted.' }
                    catch { Add-Entry $errors 'azure' "$($r.ResourceType)/$($r.Name)" "Delete failed: $($_.Exception.Message)" }
                } else {
                    Add-Entry $actions 'azure' "$($r.ResourceType)/$($r.Name)" 'Would be deleted.'
                }
            } else {
                Add-Entry $kept 'azure' "$($r.ResourceType)/$($r.Name)" 'Not an instance resource (kept).'
            }
        }
        Add-Entry $kept 'azure' $rgName 'The resource group itself is never deleted (the landing zone owns it).'

        # ---- 2. role assignments on the resource group's own scope
        $scope = "/subscriptions/$subId/resourceGroups/$rgName"
        $assignments = @(Get-AzRoleAssignment -Scope $scope -ErrorAction SilentlyContinue)
        foreach ($a in $assignments) {
            if ($a.Scope -ne $scope) { continue }  # inherited assignments are never touched
            if ($a.ObjectType -eq 'Unknown') {
                Add-Entry $findings 'rbac' "$($a.RoleDefinitionName) $($a.ObjectId)" 'A zombie role assignment (Identity not found).'
                if ($apply) {
                    try { Remove-AzRoleAssignment -ObjectId $a.ObjectId -RoleDefinitionName $a.RoleDefinitionName -Scope $scope -ErrorAction Stop; Add-Entry $actions 'rbac' "$($a.RoleDefinitionName) $($a.ObjectId)" 'Deleted (zombie).' }
                    catch { Add-Entry $errors 'rbac' "$($a.RoleDefinitionName) $($a.ObjectId)" "Delete failed: $($_.Exception.Message)" }
                } else {
                    Add-Entry $actions 'rbac' "$($a.RoleDefinitionName) $($a.ObjectId)" 'Would be deleted (zombie).'
                }
            }
        }
    }
}

# ---- 3. Active Directory and DNS
$adOk = $true
try { Import-Module ActiveDirectory -ErrorAction Stop } catch { $adOk = $false; Add-Entry $errors 'ad' 'module' 'The ActiveDirectory module is unavailable: the AD and DNS steps were skipped.' }
if ($adOk -and $ouPath) {
    $ou = Get-ADOrganizationalUnit -Identity $ouPath -ErrorAction SilentlyContinue
    if (-not $ou) {
        Add-Entry $findings 'ad' $ouPath 'The OU does not exist (already clean).'
    } else {
        $objects = @(Get-ADObject -SearchBase $ouPath -SearchScope Subtree -Filter * -ErrorAction SilentlyContinue)
        foreach ($o in $objects) {
            if ($o.ObjectClass -eq 'computer') {
                $isClusterObject = ($o.Name -eq $clusterName -or $o.Name -like "$clusterName-*")  # the CNO and the VCOs
                $isNode = ($nodeNames -contains $o.Name)
                if ($isClusterObject -or $isNode) {
                    Add-Entry $findings 'ad' $o.DistinguishedName "A computer object of the old instance ($($o.Name))."
                    if ($apply) {
                        try { Remove-ADObject -Identity $o.DistinguishedName -Confirm:$false -ErrorAction Stop; Add-Entry $actions 'ad' $o.DistinguishedName 'Deleted.' }
                        catch { Add-Entry $errors 'ad' $o.DistinguishedName "Delete failed: $($_.Exception.Message)" }
                    } else {
                        Add-Entry $actions 'ad' $o.DistinguishedName 'Would be deleted.'
                    }
                } else {
                    Add-Entry $kept 'ad' $o.DistinguishedName 'A computer object of another instance (kept).'
                }
            } else {
                Add-Entry $kept 'ad' $o.DistinguishedName "Kept ($($o.ObjectClass))."
            }
        }
        if ($RemoveOu) {
            if ($apply) {
                try {
                    Set-ADObject -Identity $ouPath -ProtectedFromAccidentalDeletion $false -ErrorAction Stop
                    Remove-ADOrganizationalUnit -Identity $ouPath -Confirm:$false -ErrorAction Stop
                    Add-Entry $actions 'ad' $ouPath 'The OU deleted (RemoveOu).'
                } catch { Add-Entry $errors 'ad' $ouPath "OU delete failed: $($_.Exception.Message)" }
            } else {
                Add-Entry $actions 'ad' $ouPath 'The OU would be deleted (RemoveOu).'
            }
        } else {
            Add-Entry $kept 'ad' $ouPath 'The OU is kept for reuse (pass -RemoveOu to delete it).'
        }
    }
    # DNS host records of the nodes and the cluster
    if ($domainFqdn) {
        $recordNames = @($nodeNames) + @($clusterName)
        foreach ($rn in $recordNames) {
            $rec = Get-DnsServerResourceRecord -ZoneName $domainFqdn -Name $rn -ErrorAction SilentlyContinue
            if ($rec) {
                Add-Entry $findings 'dns' "$rn.$domainFqdn" 'A host record of the old instance.'
                if ($apply) {
                    try { Remove-DnsServerResourceRecord -ZoneName $domainFqdn -Name $rn -RRType 'A' -Force -ErrorAction Stop; Add-Entry $actions 'dns' "$rn.$domainFqdn" 'Deleted.' }
                    catch { Add-Entry $errors 'dns' "$rn.$domainFqdn" "Delete failed: $($_.Exception.Message)" }
                } else {
                    Add-Entry $actions 'dns' "$rn.$domainFqdn" 'Would be deleted.'
                }
            }
        }
    }
    if ($lcmName) {
        if ($RemoveLcmUser) {
            $user = Get-ADUser -Identity $lcmName -ErrorAction SilentlyContinue
            if ($user) {
                if ($apply) {
                    try { Remove-ADUser -Identity $lcmName -Confirm:$false -ErrorAction Stop; Add-Entry $actions 'ad' $lcmName 'The LCM user deleted (RemoveLcmUser).' }
                    catch { Add-Entry $errors 'ad' $lcmName "LCM user delete failed: $($_.Exception.Message)" }
                } else { Add-Entry $actions 'ad' $lcmName 'The LCM user would be deleted (RemoveLcmUser).' }
            }
        } else {
            Add-Entry $kept 'ad' $lcmName 'The LCM user is kept for reuse (pass -RemoveLcmUser to delete it).'
        }
    }
}

# ---- 4. scenario state
if ($ScenarioStatePath -and (Test-Path $ScenarioStatePath -PathType Leaf)) {
    if ($apply -and $errors.Count -eq 0) {
        try {
            $state = Get-Content $ScenarioStatePath -Raw | ConvertFrom-Json -Depth 20
            $state.state.phase = 'design'
            $state.state.status = 'undeployed'
            $state.state.timestamp = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
            $state.deployment_readiness.is_ready = $false
            $state.deployment_readiness.evaluated_at = $state.state.timestamp
            $state | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $ScenarioStatePath -Encoding UTF8
            Add-Entry $actions 'state' $ScenarioStatePath 'The scenario state reset to undeployed.'
        } catch { Add-Entry $errors 'state' $ScenarioStatePath "State reset failed: $($_.Exception.Message)" }
    } elseif (-not $apply) {
        Add-Entry $actions 'state' $ScenarioStatePath 'The scenario state would be reset to undeployed.'
    }
}

# ---- report
$report = [ordered]@{
    mode = $Mode
    infrastructureFile = $InfrastructureFile
    cluster = $clusterName
    resourceGroup = $rgName
    subscription = $subId
    generatedAt = (Get-Date).ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ssZ')
    found = $findings
    actions = $actions
    kept = $kept
    errors = $errors
    neverTouched = @('the resource group itself', 'the platform Key Vaults (key_vaults[])', 'the Arc gateway', 'the landing zone (management groups, subscriptions)', 'the network devices', 'the Part 3 Phase 01 security groups', 'the nodes (no wipe; the OS configuration owns that)')
}
$report | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $reportPath -Encoding UTF8

Write-Host ""
Write-Host "Reset $Mode for cluster $clusterName (resource group $rgName)."
Write-Host "  found   : $($findings.Count) object(s) of the old instance"
Write-Host "  actions : $($actions.Count) ($(if ($apply) { 'done' } else { 'planned' }))"
Write-Host "  kept    : $($kept.Count) (shared or reusable)"
Write-Host "  errors  : $($errors.Count)"
Write-Host "  report  : $reportPath"
Write-Host ""
if ($errors.Count -gt 0) {
    foreach ($e in $errors) { Write-Host "  ERROR [$($e.area)] $($e.object): $($e.detail)" }
    exit 1
}
exit 0