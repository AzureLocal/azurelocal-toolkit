#Requires -Version 7.0

<#
.SYNOPSIS
    Deploy the Azure Local cluster with Terraform (src/terraform/environments/azure-local-cluster), with the checks and the values of the ARM route.

.DESCRIPTION
    Another engine for the cluster deployment of Invoke-AzureLocalArmDeployment.ps1, for a jump server or a CI/CD pipeline. The ARM script runs first
    and submits nothing: it makes every precondition check and writes the parameters of Microsoft's template. This script turns those parameters into
    the Terraform variables, so both routes send the same values (the port names are the names Windows reports, and the Arc machines are the
    ones of the ZTP handoff). The cluster only: no logical networks and no images.

    Modes
      Plan    The checks, the variables, terraform init (no backend) and terraform validate. Changes nothing. Works without an Azure sign-in.
      Deploy  The checks of a Validate, which refuse what the ARM route refuses (nobody signed in, no pre-cluster verification with the verdict
              Pass, a failed or running deployment). Then terraform init with the state backend, plan and apply. The apply creates the resources,
              validates the deployment (about 10 minutes) and deploys it (2.5 to 3 hours). There is no pause between the two: in a pipeline the
              approval is before this mode.

    What the Terraform module cannot deploy is refused, with the ARM route as the way out: every design whose template is not create-cluster (local
    identity, SAN, rack aware), DHCP on the infrastructure network, no cloud witness, fixed storage addresses, and partner credentials of the
    Solution Builder Extension.

    Terraform state is in Azure Storage (devops.state). The account must exist, and the identity needs Storage Blob Data Contributor on it. The
    state holds the two passwords and the witness key, so keep the container private. The plan file holds them too: it is deleted after the apply.

    Sign-in. This script does not sign in. The checks need an Az PowerShell context. Terraform uses OpenID Connect in a pipeline (ARM_CLIENT_ID,
    ARM_TENANT_ID, ARM_USE_OIDC, ARM_OIDC_REQUEST_URL and ARM_OIDC_REQUEST_TOKEN) and the Azure CLI session on a jump server (az login).

    Keys of infrastructure.yml: those of Invoke-AzureLocalArmDeployment.ps1 and of New-IacVariableFiles.ps1 (target AzureLocalCluster), and
    key_vaults[] for the vaults that hold the two passwords, which can be in another subscription.

    Output in -WorkDirectory: checks (the report of the ARM script), terraform.tfvars.json (no secret) and summary.md.

    Exit codes: 0 done; 1 a check failed, or Terraform failed; 2 bad input, or a design this route does not deploy.

    Microsoft Learn
      https://learn.microsoft.com/azure/azure-local/deploy/deployment-azure-resource-manager-template
      https://learn.microsoft.com/azure/developer/terraform/store-state-in-azure-storage

.PARAMETER InfrastructureFile
    The master infrastructure.yml (schema 5).
.PARAMETER Mode
    Plan (default) or Deploy.
.PARAMETER WorkDirectory
    Where the reports, the variables and Terraform's working files go. Keep it out of the repository.
.PARAMETER OsConfigurationReport
    The OS configuration report, for the checks and the port names. Passed to the ARM script.
.PARAMETER HandoffFile
    The ZTP handoff, which names the Arc machine of each node. Passed to the ARM script.
.PARAMETER SettingsFile
    Run settings as a JSON file. Passed to the ARM script.
.PARAMETER Resume
    Mode Deploy: deploy again after a deployment that failed. The validation is not repeated; a file whose values changed since is refused.
.PARAMETER AcknowledgeKnownIssues
    Known issue ids to proceed past. Passed to the ARM script. Leave empty normally.
.PARAMETER Offline
    Mode Plan only: do not read Azure, even when someone is signed in.
.EXAMPLE
    ./Invoke-AzureLocalTerraformDeployment.ps1 -InfrastructureFile ./infrastructure.yml -Mode Plan -WorkDirectory ../terraform-cluster
.EXAMPLE
    ./Invoke-AzureLocalTerraformDeployment.ps1 -InfrastructureFile ./infrastructure.yml -OsConfigurationReport ./osconfig-report -Mode Deploy -WorkDirectory ../terraform-cluster
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$InfrastructureFile,
    [ValidateSet('Plan', 'Deploy')][string]$Mode = 'Plan',
    [Parameter(Mandatory)][string]$WorkDirectory,
    [string]$OsConfigurationReport,
    [string]$HandoffFile,
    [string]$SettingsFile,
    [switch]$Resume,
    [string]$AcknowledgeKnownIssues,
    [switch]$Offline
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$here = (Get-Location -PSProvider FileSystem).ProviderPath
$work = [IO.Path]::GetFullPath($WorkDirectory, $here)
$checks = Join-Path $work 'checks'
$repo = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..', '..', '..'))
$root = [IO.Path]::Combine($repo, 'src', 'terraform', 'environments', 'azure-local-cluster')

function Complete-Run([int]$Code, [string]$Message) {
    # The summary (the pipelines show it), the last line and the exit code.
    $lines = @('# Cluster deployment with Terraform', '', "- **Mode:** $Mode", "- **Result:** $(if ($Code) { 'failed' } else { 'succeeded' }), exit code $Code", "- $Message", '')
    $checkSummary = Join-Path $checks 'summary.md'
    if (Test-Path -LiteralPath $checkSummary) { $lines += @('The checks, made by the script of the ARM route. It submitted nothing.', '') + @(Get-Content -LiteralPath $checkSummary) }
    $null = New-Item -ItemType Directory -Force -Path $work
    Set-Content -LiteralPath (Join-Path $work 'summary.md') -Value $lines
    if ($Code) { Write-Error $Message -ErrorAction Continue } else { Write-Information -InformationAction Continue -MessageData $Message }
    exit $Code
}

function Invoke-Terraform([string[]]$Argument) {
    & terraform "-chdir=$root" @Argument | Out-Host
    if ($LASTEXITCODE -ne 0) { Complete-Run 1 "terraform $($Argument[0]) failed with exit code $LASTEXITCODE. Its output says why." }
}

if ($Resume -and $Mode -ne 'Deploy') { Complete-Run 2 '-Resume is for Mode Deploy.' }
if ($Offline -and $Mode -ne 'Plan') { Complete-Run 2 '-Offline is for Mode Plan.' }
if (-not (Test-Path -LiteralPath $InfrastructureFile -PathType Leaf)) { Complete-Run 2 "Infrastructure file not found: $InfrastructureFile" }
if (-not (Get-Command terraform -ErrorAction SilentlyContinue)) { Complete-Run 2 'terraform is not on the PATH.' }
$InfrastructureFile = [IO.Path]::GetFullPath($InfrastructureFile, $here)
# A report of an earlier run must not pass for the report of this one.
if (Test-Path -LiteralPath $checks) { Remove-Item -LiteralPath $checks -Recurse -Force }
$null = New-Item -ItemType Directory -Force -Path $checks

# ---- 1 The checks and the parameters of the ARM route. -WhatIf: it submits nothing.
$arm = @{ InfrastructureFile = $InfrastructureFile; ReportDirectory = $checks }
foreach ($name in 'OsConfigurationReport', 'HandoffFile', 'SettingsFile', 'AcknowledgeKnownIssues') { if ($PSBoundParameters[$name]) { $arm[$name] = $PSBoundParameters[$name] } }
if ($Mode -eq 'Plan') { $arm.Mode = 'Plan'; $arm.Offline = $Offline }
else {
    $arm.Mode = if ($Resume) { 'Deploy' } else { 'Validate' }
    $arm.Resume = $Resume
    $arm.WhatIf = $true
}
# Out-Host here and below: a table that is still open when this script exits would swallow the message of a refusal.
& (Join-Path $PSScriptRoot 'Invoke-AzureLocalArmDeployment.ps1') @arm | Out-Host
if ($LASTEXITCODE -ne 0) { Complete-Run $LASTEXITCODE 'The checks refuse this run. Nothing was changed.' }
$report = Get-Content -LiteralPath (Join-Path $checks 'report.json') -Raw | ConvertFrom-Json -AsHashtable
$parameterFile = Join-Path $checks "$($report.cluster).parameters.json"
$armParameters = (Get-Content -LiteralPath $parameterFile -Raw | ConvertFrom-Json -AsHashtable).parameters
$p = @{}
foreach ($key in $armParameters.Keys) { if ($armParameters[$key].ContainsKey('value')) { $p[$key] = $armParameters[$key].value } }

# ---- 2 What the module does not deploy
$refused = [System.Collections.Generic.List[string]]::new()
if ($report.template.name -ne 'create-cluster') { $refused.Add("the design needs Microsoft's template $($report.template.name), and the module is made from create-cluster") }
else {
    if ($p['useDhcp']) { $refused.Add('DHCP on the infrastructure network (networking.management.use_dhcp)') }
    if ($p['witnessType'] -ne 'Cloud') { $refused.Add('a cluster without a cloud witness (cluster.witness.type)') }
    if (-not $p['enableStorageAutoIp']) { $refused.Add('fixed storage addresses (networking.storage.auto_ip is false)') }
    if (@($p['partnerCredentiallist'] | Where-Object { $_ }).Count) { $refused.Add('partner credentials of the Solution Builder Extension (hardware.sbe.partner_credentials)') }
}
if ($refused.Count) { Complete-Run 2 "The Terraform route does not deploy this design: $($refused -join '; '). Use Invoke-AzureLocalArmDeployment.ps1." }
# What a Validate only warns about and a Deploy refuses. One apply does both here.
$gaps = @($report['gaps'] | Where-Object { $_ })
if ($gaps.Count -and $Mode -eq 'Deploy') { Complete-Run 2 "The file is not complete enough for a deployment: $($gaps -join ' ')" }

# ---- 3 The Terraform variables: the file of the generator, with the values of the template on top
Import-Module ([IO.Path]::Combine($repo, 'scripts', 'common', 'infrastructure', 'AzlInfrastructure.psm1')) -Force
$generated = Join-Path $work 'variables'
& ([IO.Path]::Combine($repo, 'config', 'variables', 'scripts', 'New-IacVariableFiles.ps1')) -InfrastructureFile $InfrastructureFile -OutputDirectory $generated -Target AzureLocalCluster | Out-Host
if ($LASTEXITCODE -ne 0) { Complete-Run $LASTEXITCODE 'The Terraform variables cannot be made from the infrastructure file. The messages above name the keys.' }
$generated = [IO.Path]::Combine($generated, 'terraform', 'azure-local-cluster')
$v = Get-Content -LiteralPath (Join-Path $generated 'terraform.tfvars.json') -Raw | ConvertFrom-Json -AsHashtable

# Terraform variable = parameter of the template
$sameValue = @(
    'tenant_id=tenantId', 'location=location', 'cluster_name=clusterName', 'naming_prefix=namingPrefix', 'custom_location_name=customLocation'
    'hci_resource_provider_object_id=hciResourceProviderObjectID', 'domain_fqdn=domainFqdn', 'adou_path=adouPath'
    'dns_servers=dnsServers', 'default_gateway=defaultGateway', 'subnet_mask=subnetMask', 'starting_address=startingIPAddress', 'ending_address=endingIPAddress'
    'network_intents=intentList', 'storage_networks=storageNetworkList', 'storage_connectivity_switchless=storageConnectivitySwitchless'
    'deployment_user=AzureStackLCMAdminUsername', 'local_admin_user=localAdminUserName'
    'keyvault_name=keyVaultName', 'create_key_vault=createNewKeyVault', 'keyvault_soft_delete_retention_days=softDeleteRetentionDays'
    'witness_storage_account_name=clusterWitnessStorageAccountName', 'storage_account_type=storageAccountType'
    'drift_control_enforced=driftControlEnforced', 'credential_guard_enforced=credentialGuardEnforced', 'smb_signing_enforced=smbSigningEnforced'
    'smb_cluster_encryption=smbClusterEncryption', 'bitlocker_boot_volume=bitlockerBootVolume', 'bitlocker_data_volumes=bitlockerDataVolumes', 'wdac_enforced=wdacEnforced'
    'streaming_data_client=streamingDataClient', 'eu_location=euLocation', 'episodic_data_upload=episodicDataUpload'
)
foreach ($pair in $sameValue) {
    $name, $parameter = $pair -split '='
    if (-not $p.ContainsKey($parameter)) { Complete-Run 1 "The parameters of the ARM route have no $parameter, which the Terraform variable $name needs." }
    $v[$name] = $p[$parameter]
}
$v['validate_timeout_minutes'] = $report.settings.validateTimeoutMinutes
$v['deploy_timeout_minutes'] = $report.settings.deployTimeoutMinutes
$v['logical_networks'] = @()
$v['vm_images'] = @()

# The nodes and their Arc machines, in the same order. Terraform looks each machine up in the resource group of the cluster.
$machines = "/subscriptions/$($v['subscription_id'])/resourceGroups/$($v['resource_group_name'])/providers/Microsoft.HybridCompute/machines/"
$nodes = @($p['physicalNodesSettings']); $arcIds = @($p['arcNodeResourceIds'] | ForEach-Object { [string]$_ })
$elsewhere = @($arcIds | Where-Object { -not $_.StartsWith($machines, [StringComparison]::OrdinalIgnoreCase) })
if ($elsewhere.Count) { Complete-Run 2 "Not in the resource group of the cluster (azure.subscription_id, azure.resource_group): the Arc machine $($elsewhere -join ', ')." }
$v['servers'] = @(for ($i = 0; $i -lt $nodes.Count; $i++) { @{ name = $nodes[$i].name; ipv4Address = $nodes[$i].ipv4Address; arc_machine_name = $arcIds[$i].Substring($machines.Length) } })

if ($p['sbeVersion']) {
    $sbe = [ordered]@{ version = $p['sbeVersion']; family = $p['sbeFamily']; publisher = $p['sbePublisher']; sbeManifestSource = $p['sbeManifestSource'] }
    # A date in the API: an empty text is not one.
    if ($p['sbeManifestCreationDate']) { $sbe.sbeManifestCreationDate = $p['sbeManifestCreationDate'] }
    $v['sbe_partner_info'] = [ordered]@{ sbeDeploymentInfo = $sbe; partnerProperties = @($p['partnerProperties'] | Where-Object { $_ }); credentialList = @() }
}

# The vaults of the two passwords, by resource ID: a vault can be in another subscription than the cluster.
$vaults = @(Get-AzlInfrastructureValue -Infrastructure (Import-AzlInfrastructure -Path $InfrastructureFile) -Path 'key_vaults' | ForEach-Object { $_ } | Where-Object { $_ -is [System.Collections.IDictionary] })
foreach ($prefix in 'deployment_user_password', 'local_admin_password') {
    $vault = @($vaults | Where-Object { [string]$_['name'] -eq $v["${prefix}_key_vault_name"] -and $_['resource_group'] })
    if ($vault.Count -ne 1) { continue }
    $subscription = if ($vault[0]['subscription_id']) { $vault[0]['subscription_id'] } else { $v['subscription_id'] }
    $v["${prefix}_key_vault_id"] = "/subscriptions/$subscription/resourceGroups/$($vault[0]['resource_group'])/providers/Microsoft.KeyVault/vaults/$($vault[0]['name'])"
}

$variableFile = Join-Path $work 'terraform.tfvars.json'
$v | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $variableFile

# ---- 4 Terraform. TF_DATA_DIR keeps the providers and the backend settings out of the repository.
$env:TF_DATA_DIR = Join-Path $work '.terraform'
$env:TF_IN_AUTOMATION = 'true'
if ($Mode -eq 'Plan') {
    Invoke-Terraform init, '-backend=false', '-input=false', '-no-color'
    Invoke-Terraform validate, '-no-color'
    Complete-Run 0 "The checks passed, the variables are in $variableFile and the configuration is valid. Azure was not changed."
}

$backend = Join-Path $generated 'backend.hcl'
if (-not (Test-Path -LiteralPath $backend)) { Complete-Run 2 'Terraform keeps its state in Azure Storage: set devops.state (storage_account, resource_group, container) in the infrastructure file. The account must exist: src/terraform/backend creates it. Nothing was changed.' }
Invoke-Terraform init, "-backend-config=$backend", '-reconfigure', '-input=false', '-no-color'

$validation = 'module.cluster.azapi_resource.validation'
$deployment = 'module.cluster.azapi_update_resource.deployment'
$planFile = Join-Path $work 'cluster.tfplan'
$planArguments = @('plan', "-var-file=$variableFile", "-out=$planFile", '-input=false', '-no-color')
if (-not $Resume) {
    # An earlier run that stopped at the validation: validate again, also when the values are the same.
    $inState = @(& terraform "-chdir=$root" state list)
    if ($LASTEXITCODE -ne 0) { Complete-Run 1 'The Terraform state cannot be read. The identity needs Storage Blob Data Contributor on the state account (devops.state).' }
    if ($inState -contains $validation -and $inState -notcontains $deployment) { $planArguments += "-replace=$validation" }
}
try {
    Invoke-Terraform $planArguments

    # The plan in memory only: it holds the passwords.
    $planJson = & terraform "-chdir=$root" show -json $planFile
    if ($LASTEXITCODE -ne 0) { Complete-Run 1 'The Terraform plan cannot be read.' }
    $changes = @((($planJson -join "`n") | ConvertFrom-Json -AsHashtable -Depth 100)['resource_changes'] | Where-Object { $_ })
    $deleted = @($changes | Where-Object { 'delete' -in $_.change.actions -and $_.type -ne 'azapi_resource_action' -and $_.address -notin $validation, $deployment } | ForEach-Object { $_.address })
    if ($deleted.Count) { Complete-Run 1 "The plan deletes $($deleted -join ', '). This script only creates a cluster. Check that the state (devops.state) belongs to this cluster. Nothing was changed." }
    if ($Resume -and @($changes | Where-Object { $_.address -eq $validation -and ($_.change.actions -join ',') -ne 'no-op' }).Count) {
        Complete-Run 1 'The plan validates again, and Microsoft says not to validate a cluster whose deployment failed. The values changed since the validation, or the validation is not in this Terraform state. Resume with Invoke-AzureLocalArmDeployment.ps1 -Mode Deploy -Resume. Nothing was changed.'
    }

    Invoke-Terraform apply, '-input=false', '-no-color', $planFile
}
finally { if (Test-Path -LiteralPath $planFile) { Remove-Item -LiteralPath $planFile -Force } }
Complete-Run 0 "Terraform deployed the cluster $($v['cluster_name'])."
