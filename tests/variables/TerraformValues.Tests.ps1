#Requires -Version 7.0
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }, powershell-yaml
# No Terraform file carries a value a deployment chooses (owner directive D121: every value comes from the variable file generated from
# the master registry). The test reads every .tf, .tftpl and .tfvars.example under src/terraform (no Terraform binary needed) and fails on:
#   A  a variable with no registry entry in tools.terraform.variables or tools.cicd_infra.terraform_variables (its area is the file);
#   B  a variable default, or an optional() attribute default, that is not empty (null, "", [], {}, false, 0) and not the default of a
#      class c registry entry (a setting of the code itself);
#   C  a class b registry entry (a choice with no key: the generator skips it, so the code default would win);
#   D  a literal string, number or bool argument in a resource, data, module, locals, provider or backend block that is not a value
#      Microsoft or a protocol fixes: those are rule-level exceptions below, each with its reason (the style of Enforcement.Tests.ps1);
#   E  a hard-coded cloud DNS suffix (vault.azure.net, core.windows.net, ...) outside the default of a class c registry entry;
#   F  a value set in a .tfvars.example (an extra .tfvars file overrides the generated terraform.tfvars.json);
#   G  a class a variable of the cicd-infra environment whose infrastructure_key ConvertTo-AzlRunnerTerraformVariable does not read.
# Strings that are only punctuation or interpolation, comparison operands, descriptions and error messages are not values.
# Run: Import-Module Pester -RequiredVersion 5.9.1; Invoke-Pester ./tests/variables/TerraformValues.Tests.ps1

[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Pester blocks.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Pester scopes.')]
param()

BeforeAll {
    $script:Repo = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..'))
    $script:TfRoot = [IO.Path]::Combine($script:Repo, 'src', 'terraform')
    Import-Module ([IO.Path]::Combine($script:Repo, 'config', 'variables', 'scripts', 'VariableRegistry.psm1')) -Force
    $script:Registry = @(Get-RegistryVariable -Path ([IO.Path]::Combine($script:Repo, 'config', 'variables', 'schema', 'master-registry.yaml')))
    $byPath = @{}; foreach ($r in $script:Registry) { $byPath[$r.Path] = $r }
    $script:Entries = @(foreach ($r in $script:Registry) {
            if ($r.Path -notmatch '^tools\.(terraform\.variables|cicd_infra\.terraform_variables)\.[^.]+\.[^.]+$') { continue }
            if ($r.Node -isnot [System.Collections.IDictionary] -or -not $r.Node.Contains('class')) { continue }
            $group = $byPath[$r.Path.Substring(0, $r.Path.LastIndexOf('.'))]
            [pscustomobject]@{ Path = $r.Path; Area = [string]$group.Node['area']; Name = [string]$r.Node['name']; Node = $r.Node }
        })
    $script:EntryIndex = @{}
    foreach ($e in $script:Entries) { $script:EntryIndex["$($e.Area)|$($e.Name)"] = $e }

    # ------------------------------------------------------------------------------------------------------------------------------
    # Rule-level exceptions (rule D): values that Microsoft, a protocol or the Terraform language fixes. Argument '*' is any argument.
    # Each has its reason; nothing here is a name, address, size, SKU or other choice of a deployment.
    # ------------------------------------------------------------------------------------------------------------------------------
    $script:LiteralException = @(
        @{ Argument = '*'; Pattern = '^(Standard|Static|Dynamic)$'; Reason = 'Public IPs of a VPN gateway, a Bastion host and a NAT gateway are Standard SKU and Static (Microsoft Learn: About active-active mode VPN gateways; About Azure Bastion configuration settings; Public IP addresses, SKU). A NIC address is Static when the file gives it, else Dynamic; a gateway''s private address is Dynamic.' }
        @{ Argument = 'type'; Pattern = '^(Vpn|IPsec|UserAssigned|SystemAssigned)$'; Reason = 'Resource kinds the module exists to create: a VPN gateway (not ExpressRoute), the IPsec type of a site-to-site connection, the user-assigned identity the runner signs in as, the system-assigned identity of a cluster.' }
        @{ Argument = 'vpn_type'; Pattern = '^RouteBased$'; Reason = 'Active-active and BGP need a route-based VPN (Microsoft Learn: About active-active mode VPN gateways); policy based is the legacy Basic SKU.' }
        @{ Argument = 'generation'; Pattern = '^Generation[12]$'; Reason = 'The VPN gateway generation follows the SKU (Microsoft Learn: VPN Gateway SKUs).' }
        @{ Argument = 'min_tls_version'; Pattern = '^TLS1_2$'; Reason = 'TLS 1.2 is the minimum Azure Storage supports (Microsoft Learn: Enforce a minimum required version of TLS for requests to a storage account).' }
        @{ Argument = 'public_access'; Pattern = '^None$'; Reason = 'The state container is never readable without sign-in (AVM storage account module: containers.public_access = None).' }
        @{ Argument = 'default_action'; Pattern = '^Deny$'; Reason = 'The network rules exist to deny every address not listed.' }
        @{ Argument = 'key_vault_sku'; Pattern = '^standard$'; Reason = 'The vaults hold secrets only; premium adds HSM-protected keys (Microsoft Learn: Azure Key Vault service tiers).' }
        @{ Argument = 'removable_environment_classes'; Pattern = '^(lab|test|dev)$'; Reason = 'The rule of Deploy-KeyVaults.ps1 over the scenario.environment_class enum: purge protection off in lab, test and dev.' }
        @{ Argument = 'cluster_purge_protection_enabled'; Pattern = '^false$'; Reason = 'Microsoft''s Azure Local deployment template sets no purge protection on the cluster vault.' }
        @{ Argument = 'deployment_key_vault_roles'; Pattern = '^Key Vault (Data Access Administrator|Secrets Officer|Contributor)$'; Reason = 'The roles Microsoft Learn lists for the deploying identity (Assign required permissions for Azure Local deployment).' }
        @{ Argument = 'role'; Pattern = '^(Contributor|Role Based Access Control Administrator|Azure Connected Machine Resource Administrator|Key Vault Secrets User)$'; Reason = 'Azure built-in role names (Microsoft Learn: Azure built-in roles), the least each runner job needs.' }
        @{ Argument = 'rbac_condition'; Pattern = '(ActionMatches|ForAnyOfAnyValues:GuidEquals|\bAND\b|\bOR\b)'; Reason = 'ABAC condition syntax of constrained role assignment delegation (Microsoft Learn: Delegate Azure role assignment management with conditions).' }
        @{ Argument = 'subnet_id'; Pattern = '^(gateway|bastion)$'; Reason = 'The keys the generator gives the subnets Microsoft names GatewaySubnet and AzureBastionSubnet (a VPN gateway and Bastion need exactly those subnets).' }
        @{ Argument = 'condition_version'; Pattern = '^2\.0$'; Reason = 'The ABAC condition version Azure requires.' }
        @{ Argument = 'principal_type'; Pattern = '^ServicePrincipal$'; Reason = 'A managed identity is a service principal in Entra ID.' }
        @{ Argument = 'skip_service_principal_aad_check'; Pattern = '^true$'; Reason = 'The identity is created in the same run and may not have replicated yet; its type is known.' }
        @{ Argument = 'name'; Pattern = '^default$'; Reason = 'A subscription has one Defender for Cloud security contact and its name is always default (Microsoft Learn: Microsoft.Security securityContacts).' }
        @{ Argument = 'resource_provider_registrations'; Pattern = '^none$'; Reason = 'A setting of the azurerm provider, not of a deployment: the resource providers are registered and checked by the toolkit before the apply, never by Terraform on its own.' }
        @{ Argument = 'use_oidc|use_azuread_auth'; Pattern = '^true$'; Reason = 'Sign-in is by OpenID Connect or the Azure CLI session and Entra ID, never a client secret, an access key or a SAS token (the toolkit forbids a secret).' }
        @{ Argument = 'type'; Pattern = '^Microsoft\.HybridCompute/gateways@\d{4}-\d{2}-\d{2}$'; Reason = 'The Azure resource type and API version of the Arc gateway (Microsoft Learn: Microsoft.HybridCompute gateways); azurerm has no resource for it.' }
        @{ Argument = 'gatewayType'; Pattern = '^Public$'; Reason = 'The one Arc gateway type Microsoft offers.' }
        @{ Argument = 'threshold_type'; Pattern = '^(Actual|Forecasted)$'; Reason = 'The two budget notification kinds (Microsoft Learn: Microsoft.Consumption budgets).' }
        @{ Argument = 'operator'; Pattern = '^GreaterThan$'; Reason = 'The operator Learn recommends for budget alerts (the rule of Deploy-CostBudgets.ps1).' }
        @{ Argument = 'security_enabled'; Pattern = '^true$'; Reason = 'The groups are Entra security groups (the rule of New-EntraSecurityGroups.ps1).' }
        @{ Argument = 'create|delete'; Pattern = '^\d+m$'; Reason = 'Terraform timeout of the Arc gateway: Azure takes 10 to 30 minutes to create it.' }
        @{ Argument = 'registered'; Pattern = '^true$'; Reason = 'The module exists to register the feature.' }
        @{ Argument = '*'; Pattern = '^(Management|Compute|Storage)$'; Reason = 'The traffic type names of a network intent (Microsoft Learn: Deploy Azure Local using an Azure Resource Manager template; networkIntents trafficType).' }
        @{ Argument = '*'; Pattern = '^(Express|InfraOnly|KeepStorage)$'; Reason = 'The configurationMode values of the storage setting (Microsoft Learn: Deploy Azure Local using an Azure Resource Manager template; storage configurationMode).' }
        @{ Argument = '*'; Pattern = '^/providers/Microsoft\.AzureStackHCI/storageContainers/$'; Reason = 'The resource-ID path of an Azure Local storage path, joined to the cluster resource group ID (Microsoft Learn: Create logical networks for Azure Local).' }
        @{ Argument = 'response_export_values'; Pattern = '^properties\.(gatewayId|gatewayEndpoint)$'; Reason = 'The two properties of the Arc gateway the module outputs.' }
        @{ Argument = 'start_date|end_date'; Pattern = '^T00:00:00Z$'; Reason = 'A budget period starts and ends at midnight UTC; Azure takes the date as a timestamp.' }
        @{ Argument = 'enabled'; Pattern = '^true$'; Reason = 'The action group exists to send notifications; a disabled one sends none.' }
        @{ Argument = '*'; Pattern = '^(MicrosoftWindowsServer|WindowsServer)$'; Reason = 'Publisher and offer of the Windows Server Marketplace images (Microsoft Learn: Find and use Azure Marketplace VM images).' }
        @{ Argument = 'create_option'; Pattern = '^Empty$'; Reason = 'A new, empty data disk; the bootstrap initialises it.' }
        @{ Argument = 'lun'; Pattern = '^0$'; Reason = 'The one data disk of the VM.' }
        @{ Argument = 'primary'; Pattern = '^true$'; Reason = 'The only NIC and IP configuration of a scale set profile are the primary ones.' }
        @{ Argument = 'special'; Pattern = '^true$'; Reason = 'The password policy has a minimum of special characters, which needs special characters on.' }
        @{ Argument = '*'; Pattern = '^(Inbound|Outbound|Allow|Deny|Tcp|Icmp)$'; Reason = 'Values of the NSG rule direction, access and protocol fields.' }
        @{ Argument = '*'; Pattern = '^(Internet|AzureCloud)$'; Reason = 'Azure service tags (Microsoft Learn: Virtual network service tags).' }
        @{ Argument = '*'; Pattern = '^168\.63\.129\.16$'; Reason = 'The Azure platform address: DNS, the wireserver and health probes (Microsoft Learn: What is IP address 168.63.129.16?).' }
        @{ Argument = '*'; Pattern = '^(22|80|443|445|3389)$'; Reason = 'Ports fixed by the protocols: SSH, HTTP, HTTPS, SMB, RDP.' }
        @{ Argument = 'key'; Pattern = '^(deny_inbound_internet|allow_outbound_azure_platform|allow_outbound_https_azure_cloud|deny_outbound_other|allow_outbound_https_internet|allow_outbound_http_internet|allow_outbound_lab_tcp|allow_outbound_lab_icmp|allow_inbound_bmc_smb|allow_inbound_admin)$'; Reason = 'Keys of nsg_rule_settings (class c), the role of each rule in the code.' }
        @{ Argument = '*'; Pattern = '^/(subscriptions|resourceGroups|providers/Microsoft\.Management/managementGroups)/$|^/subscriptions/|/resourceGroups/'; Reason = 'Azure resource ID grammar (/subscriptions/<id>/resourceGroups/<name>, /providers/Microsoft.Management/managementGroups/<name>).' }
        @{ Argument = 'mg_id_prefix'; Pattern = '^/providers/Microsoft\.Management/managementGroups/$'; Reason = 'The ID of a management group is fixed by its name.' }
        @{ Argument = '*'; Pattern = '^/templates/(bootstrap-linux\.sh|bootstrap-windows\.ps1|cloud-init\.yaml)\.tftpl$'; Reason = 'Template files of the module itself.' }
        @{ Argument = '*'; Pattern = '^\\r$'; Reason = 'Carriage return removed from the Linux bootstrap (a shell script must have LF line ends).' }
        @{ Argument = 'create|update'; Pattern = '^m$'; Reason = 'The minutes unit of a Terraform timeout.' }
        @{ Argument = 'platform'; Pattern = '^azure_devops$'; Reason = 'azdo is accepted as an alias of the platform value azure_devops (the enum of devops.platform).' }
        @{ Argument = 'short_name'; Pattern = '^/\[\^A-Za-z0-9\]/$|^12$'; Reason = 'The Azure limit of an action group short name: letters and digits, at most 12 characters (the rule of Deploy-ActionGroup.ps1).' }
        # The Azure Verified Module (AVM) wrappers of the terraform-avm branch
        @{ Argument = 'version'; Pattern = '^\d+\.\d+\.\d+$'; Reason = 'The exact version of an Azure Verified Module from the Terraform Registry (a pin of the code the toolkit ships, not a choice of a deployment).' }
        @{ Argument = 'enable_telemetry'; Pattern = '^false$'; Reason = 'The toolkit sends no AVM deployment telemetry.' }
        @{ Argument = 'os_type'; Pattern = '^Windows$'; Reason = 'The management virtual machines are Windows Server machines (the Marketplace image of the module is a Windows Server image).' }
        @{ Argument = 'generate_admin_password_or_ssh_key'; Pattern = '^false$'; Reason = 'The administrator password is a variable (a secret reference); the module must not make a password or a key of its own.' }
        @{ Argument = 'password_authentication_disabled'; Pattern = '^false$'; Reason = 'A Windows Server machine signs in with a password; an SSH key is a Linux setting.' }
        @{ Argument = 'system_assigned'; Pattern = '^SystemAssigned$'; Reason = 'The managed identity type name of the module input (Microsoft Learn: Managed identity types).' }
        @{ Argument = 'global_location_enabled'; Pattern = '^true$'; Reason = 'An action group is a global resource: azurerm creates it in global too.' }
        @{ Argument = 'default_outbound_access_enabled'; Pattern = '^true$'; Reason = 'azurerm_subnet allowed default outbound access; the module default switches it off, so the module is told to keep the behaviour of the earlier route.' }
        @{ Argument = 'id'; Pattern = '^main$'; Reason = 'The for_each key of the single NAT gateway module instance (a name inside the module, not a resource name).' }
        @{ Argument = 'sku'; Pattern = '^Basic$'; Reason = 'Basic is the default Azure Bastion SKU (Microsoft Learn: About Azure Bastion configuration settings), used only when landing_zone.connectivity.bastion.sku is empty.' }
        @{ Argument = 'create_public_ip'; Pattern = '^false$'; Reason = 'The Bastion public IP is the azurerm_public_ip of the module (Standard and Static); the AVM module must not create a second one.' }
        # ---- azure-local-cluster module: the values of Microsoft's deployment template
        @{ Argument = 'type'; Pattern = '^Microsoft\.(AzureStackHCI/(edgeDevices|clusters|clusters/deploymentSettings)@2025-09-15-preview|KeyVault/vaults/secrets@2023-07-01|ExtendedLocation/customLocations@2021-08-15)$'; Reason = 'The Azure resource types and API versions the cluster deployment needs: those of Microsoft''s template create-cluster (quickstarts/microsoft.azurestackhci in Azure/azure-quickstart-templates), and the custom location the deployment makes.' }
        @{ Argument = 'resource_id'; Pattern = '^(/secrets/|/providers/Microsoft\.AzureStackHCI/edgeDevices/default)$'; Reason = 'Azure resource ID grammar: a secret of a vault, and the one edge device of an Arc machine, which is always named default.' }
        @{ Argument = 'role_definition_id'; Pattern = '^/providers/Microsoft\.Authorization/roleDefinitions/$'; Reason = 'Azure resource ID grammar of a role definition.' }
        @{ Argument = 'hci_rp_role|secrets_user|device_management|infra_vms'; Pattern = '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$'; Reason = 'The IDs of the Azure built-in roles the template assigns, the same in every tenant (Microsoft Learn: Azure built-in roles).' }
        @{ Argument = 'client_id'; Pattern = '^1412d89f-b8a8-4111-b4fd-e82905cbd85d$'; Reason = 'The application ID of the Microsoft.AzureStackHCI resource provider, the same in every tenant (Microsoft Learn: Deploy Azure Local using an Azure Resource Manager template).' }
        @{ Argument = 'hvciProtection|drtmProtection|sideChannelMitigationEnforced'; Pattern = '^true$'; Reason = 'Fixed in Microsoft''s template: it has no parameter for these three security settings.' }
        @{ Argument = 'version'; Pattern = '^10\.0\.0\.0$'; Reason = 'The version of the deployment configuration, fixed in Microsoft''s template.' }
        @{ Argument = 'deploymentMode'; Pattern = '^(Validate|Deploy)$'; Reason = 'The two modes of a deployment request (Microsoft Learn: clusters/deploymentSettings).' }
        @{ Argument = 'kind'; Pattern = '^HCI$'; Reason = 'The kind of the edge device, fixed in Microsoft''s template.' }
        @{ Argument = 'method'; Pattern = '^PUT$'; Reason = 'The HTTP method that creates or updates an Azure resource.' }
        @{ Argument = 'secret_names'; Pattern = '^(AzureStackLCMUserCredential|LocalAdminCredential|WitnessStorageKey)$'; Reason = 'The names under which the deployment looks for its three secrets, fixed in Microsoft''s template.' }
        @{ Argument = 'contentType'; Pattern = '^Secret$'; Reason = 'The content type of the deployment secrets, fixed in Microsoft''s template.' }
        @{ Argument = 'secretLocation'; Pattern = '^secrets/$'; Reason = 'The path of a secret in the address of its vault.' }
        @{ Argument = 'witnessType'; Pattern = '^Cloud$'; Reason = 'The module deploys a cloud witness only; Invoke-AzureLocalTerraformDeployment.ps1 refuses a design without one.' }
        @{ Argument = 'useDhcp'; Pattern = '^false$'; Reason = 'The module deploys fixed infrastructure addresses only; Invoke-AzureLocalTerraformDeployment.ps1 refuses a design with DHCP.' }
        @{ Argument = 'enableStorageAutoIp'; Pattern = '^true$'; Reason = 'The module deploys automatic storage addresses only; Invoke-AzureLocalTerraformDeployment.ps1 refuses a design with fixed ones.' }
        @{ Argument = 'azureServiceEndpoint'; Pattern = '^\.blob\.$'; Reason = 'The part of a blob address in front of the storage suffix of the cloud; the suffix is read from the account.' }
        @{ Argument = 'enabled_for_deployment|enabled_for_disk_encryption|enabled_for_template_deployment|enable_rbac_authorization|public_network_access_enabled'; Pattern = '^true$'; Reason = 'The settings of the deployment vault, fixed in Microsoft''s template.' }
        @{ Argument = 'purge_protection_enabled'; Pattern = '^false$'; Reason = 'Microsoft''s template sets no purge protection on the cluster vault.' }
        @{ Argument = 'allow_nested_items_to_be_public|cross_tenant_replication_enabled'; Pattern = '^false$'; Reason = 'The witness account is read with its key by the cluster only: nothing in it is public and nothing is copied to another tenant.' }
        @{ Argument = 'data_plane_available'; Pattern = '^false$'; Reason = 'The witness account is made through Azure Resource Manager only, as the template does, so the runner needs no route to the blob address.' }
        @{ Argument = 'status'; Pattern = '^properties\.reportedProperties\.(validationStatus|deploymentStatus)\.status$'; Reason = 'The two properties in which Azure reports the result of the validation and of the deployment (Microsoft Learn: clusters/deploymentSettings).' }
        @{ Argument = 'limit_at_scope'; Pattern = '^true$'; Reason = 'Azure refuses a second assignment of a role only at the same scope, so only that scope is read.' }
        @{ Argument = 'key'; Pattern = '^url$'; Reason = 'The namespace of the name-based UUID (RFC 9562) that gives a role assignment its fixed name.' }
            # ---- pipeline-runner root (src/terraform/environments/pipeline-runner): the values are fixed by Azure, GitHub or this root's naming convention
        @{ Argument = '*'; Pattern = '^(DnsPlatformTcp|DnsPlatformUdp|HttpInternet|HttpsInternet|DenyOtherOutbound|ExtraHttps\d+)$'; Reason = 'NSG rule names of the runner subnet: the Azure platform DNS, internet HTTPS/HTTP and default-deny rules the root creates (the same names the toolkit PowerShell NSG scripts use).' }
        @{ Argument = '*'; Pattern = '^(53|80|443|4096)$'; Reason = 'Ports of the runner NSG rules: DNS 53 (Azure platform DNS), HTTP 80 and HTTPS 443 (outbound to Azure and the package feeds), 4096 the lowest priority for the default deny. Fixed by the protocols and the Azure NSG priority range.' }
        @{ Argument = '*'; Pattern = '^(Tcp|Udp|\*)$'; Reason = 'Protocols of the runner NSG rules: DNS runs TCP and UDP, the web rules TCP, the default deny any (*).' }
        @{ Argument = '*'; Pattern = '^(AzurePlatformDNS|Internet|AzureActiveDirectory|AzureCloud|KeyVault|Storage)$'; Reason = 'Azure service tags of the runner NSG rules: the destination prefixes Microsoft defines (Azure platform DNS, the internet, and the tags of the services the runner reaches).' }
        @{ Argument = '*'; Pattern = '^(110|111|200|210|300|4096|\d{3})$'; Reason = 'NSG rule priorities of the runner root: 100-series for the platform rules, 200/210 for the tag rules, 300+n for the extra CIDRs, 4096 the default deny. Fixed by the Azure NSG priority range (100-4096) and this root''s rule layout.' }
        @{ Argument = '*'; Pattern = '^(github-|-nsg|-vnet|-subnet)$'; Reason = 'Name parts of the runner root''s resources: the federated credential name prefix github-, and the -nsg/-vnet/-subnet suffixes of the runner network resources. The naming convention of this root (the prefix itself comes from name_prefix).' }
        @{ Argument = '*'; Pattern = '^(repo:|:environment:)$'; Reason = 'Parts of the GitHub OIDC subject format repo:<owner>/<repo>:environment:<name>: fixed by the GitHub Actions OIDC protocol (the values come from github_repository and github_environments).' }
        @{ Argument = 'role_definition_name'; Pattern = '^Key Vault Secrets User$'; Reason = 'The Azure RBAC role name the runner identity needs on the registration vault: a fixed Azure role definition name (Microsoft Learn: Key Vault Secrets User).' }
        @{ Argument = '*'; Pattern = '^(runner|subnet|primary)$'; Reason = 'Map keys of the runner root: the subnet key of the VNet module, the runner key of its subnets map, and the primary keys of the VM module NIC and IP configuration maps. Fixed by this root''s module call shape.' }
        @{ Argument = '*'; Pattern = '^(Https|ExtraHttps)$'; Reason = 'Name prefixes of the runner NSG rules for the service tags and the extra CIDRs: Https<ServiceTag> and ExtraHttps<n>, the naming convention of this root (the same names the toolkit PowerShell NSG scripts use).' }
        @{ Argument = 'type'; Pattern = '^Microsoft\.Network/virtualNetworks/subnets@2024-05-01$'; Reason = 'The azapi resource type and API version of the existing-subnet data read: fixed by the Azure resource provider (Microsoft.Network) and the API version this root pins.' }
        @{ Argument = 'name'; Pattern = '^-vm$'; Reason = 'The -vm suffix of the runner VM name: the naming convention of this root (the prefix comes from name_prefix).' }
        @{ Argument = 'publisher'; Pattern = '^Canonical$'; Reason = 'The Ubuntu LTS Marketplace image publisher of the runner VM (Microsoft Learn: Find and use Azure Marketplace VM images).' }
        @{ Argument = 'offer'; Pattern = '^ubuntu-24_04-lts$'; Reason = 'The Ubuntu 24.04 LTS Marketplace offer of the runner VM image: the LTS release the runner bootstrap targets.' }
        @{ Argument = 'sku'; Pattern = '^server$'; Reason = 'The server SKU of the Ubuntu 24.04 LTS Marketplace image: the runner needs no desktop.' }
        @{ Argument = 'version'; Pattern = '^latest$'; Reason = 'The runner VM image tracks the latest Ubuntu 24.04 LTS patch of the Marketplace.' }
        @{ Argument = 'caching'; Pattern = '^ReadWrite$'; Reason = 'The OS disk caching of the runner VM: ReadWrite, the Azure OS disk default (Microsoft Learn: VM disk caching).' }
        @{ Argument = 'storage_account_type'; Pattern = '^Premium_LRS$'; Reason = 'The OS disk type of the runner VM: premium SSD, the disk the AVM module default gives a Linux runner.' }
        @{ Argument = 'system_assigned'; Pattern = '^false$'; Reason = 'The runner VM identity is the user-assigned identity of module.identity only; no system-assigned identity.' }
        @{ Argument = 'name'; Pattern = '^-nic$'; Reason = 'The -nic suffix of the runner NIC name: the naming convention of this root (the prefix comes from name_prefix).' }
        @{ Argument = 'name'; Pattern = '^primary$'; Reason = 'The IP configuration name inside the AVM VM module input: the module call shape of this root (one NIC, one IP configuration, both primary).' }
        @{ Argument = '*'; Pattern = '^/\.\./\.\./\.\./\.\./scripts/common/pipeline-runner/Install-PipelineRunner\.ps1$'; Reason = 'The relative path from this root to the toolkit bootstrap script Install-PipelineRunner.ps1: fixed by the repository layout.' }
        @{ Argument = 'os_type'; Pattern = '^Linux$'; Reason = 'The runner VM is Linux: the GitHub Actions runner and its bootstrap are Linux (the root exists to build the Linux runner).' }
        @{ Argument = 'disable_password_authentication'; Pattern = '^true$'; Reason = 'SSH-key-only sign-in on the runner VM: the root takes admin_ssh_public_key and disables password authentication, the security baseline of this root.' }
)

    # Hard-coded cloud DNS suffixes (rule E): each depends on the cloud.
    $script:CloudSuffix = '(vault\.azure\.net|vault\.usgovcloudapi\.net|vault\.azure\.cn|core\.windows\.net|core\.usgovcloudapi\.net|core\.chinacloudapi\.cn|management\.azure\.com|management\.usgovcloudapi\.net|login\.microsoftonline\.com|login\.microsoftonline\.us|database\.windows\.net|azurecr\.io)'

    # ------------------------------------------------------------------------------------------------------------------------------
    # A small reader of HCL: comments out, blocks, variables, literals.
    # ------------------------------------------------------------------------------------------------------------------------------
    function Get-TfvRelative([string]$Full) { [IO.Path]::GetRelativePath($script:Repo, $Full).Replace('\', '/') }

    function Remove-TfvComment([string]$Text) {
        # Comments become spaces (line numbers stay); strings and heredocs are kept.
        $sb = [System.Text.StringBuilder]::new($Text)
        $i = 0; $n = $Text.Length
        while ($i -lt $n) {
            $c = $Text[$i]
            if ($c -eq '"') { $i++; while ($i -lt $n -and $Text[$i] -ne '"') { if ($Text[$i] -eq '\') { $i++ }; $i++ }; $i++; continue }
            if ($c -eq '<' -and $i + 1 -lt $n -and $Text[$i + 1] -eq '<' -and $Text.Substring($i) -match '^<<-?([A-Z]+)\n') {
                $tag = $Matches[1]; $end = [regex]::Match($Text.Substring($i), "\n\s*$tag\s*(\n|$)")
                $i += $(if ($end.Success) { $end.Index + $end.Length } else { $n }); continue
            }
            if ($c -eq '#' -or ($c -eq '/' -and $i + 1 -lt $n -and $Text[$i + 1] -eq '/')) { while ($i -lt $n -and $Text[$i] -ne "`n") { $sb[$i] = ' '; $i++ }; continue }
            if ($c -eq '/' -and $i + 1 -lt $n -and $Text[$i + 1] -eq '*') { while ($i -lt $n -and -not ($Text[$i] -eq '*' -and $i + 1 -lt $n -and $Text[$i + 1] -eq '/')) { if ($Text[$i] -ne "`n") { $sb[$i] = ' ' }; $i++ }; if ($i -lt $n) { $sb[$i] = ' '; $sb[$i + 1] = ' ' }; $i += 2; continue }
            $i++
        }
        $sb.ToString()
    }

    function Get-TfvClose([string]$Text, [int]$Open) {
        $depth = 0; $i = $Open
        while ($i -lt $Text.Length) {
            $c = $Text[$i]
            if ($c -eq '"') { $i++; while ($i -lt $Text.Length -and $Text[$i] -ne '"') { if ($Text[$i] -eq '\') { $i++ }; $i++ }; $i++; continue }
            if ($c -in '(', '[', '{') { $depth++ } elseif ($c -in ')', ']', '}') { $depth--; if ($depth -eq 0) { return $i } }
            $i++
        }
        throw "unbalanced bracket at $Open"
    }

    function Get-TfvLine([string]$Text, [int]$Index) { ([regex]::Matches($Text.Substring(0, $Index), "`n")).Count + 1 }

    function Read-TfvFile([string]$Path) { (Remove-TfvComment ([IO.File]::ReadAllText($Path) -replace "`r`n", "`n")) }

    function Get-TfvSplitAttribute([string]$Body) {
        # "name = expr" items at depth 0 of a body (newline or comma separated).
        $items = [System.Collections.Generic.List[object]]::new()
        $i = 0
        while ($i -lt $Body.Length) {
            $m = [regex]::Match($Body.Substring($i), '^[\s,]*("?[A-Za-z_][A-Za-z0-9_-]*"?)\s*=(?!=)\s*')
            if (-not $m.Success) { $j = $Body.IndexOfAny([char[]]"`n,", $i); if ($j -lt 0) { break }; $i = $j + 1; continue }
            $start = $i + $m.Length; $j = $start
            while ($j -lt $Body.Length -and $Body[$j] -ne "`n" -and $Body[$j] -ne ',') {
                if ($Body[$j] -in '(', '[', '{') { $j = (Get-TfvClose $Body $j) + 1; continue }
                if ($Body[$j] -eq '"') { $k = $j + 1; while ($Body[$k] -ne '"') { if ($Body[$k] -eq '\') { $k++ }; $k++ }; $j = $k + 1; continue }
                $j++
            }
            $items.Add([pscustomobject]@{ Name = $m.Groups[1].Value.Trim('"'); Expr = $Body.Substring($start, $j - $start).Trim(); Offset = $start })
            $i = $j + 1
        }
        $items
    }

    function Get-TfvVariable([string]$Path) {
        # Each variable: name, line, default (text or $null), optional attribute defaults (one level, then nested objects).
        $text = Read-TfvFile $Path
        foreach ($m in [regex]::Matches($text, '(?m)^variable\s+"([^"]+)"\s*\{')) {
            $open = $m.Index + $m.Length - 1
            $close = Get-TfvClose $text $open
            $body = $text.Substring($open + 1, $close - $open - 1)
            $type = ''; $default = $null
            foreach ($it in (Get-TfvSplitAttribute $body)) { if ($it.Name -eq 'type') { $type = $it.Expr } elseif ($it.Name -eq 'default') { $default = $it.Expr } }
            [pscustomobject]@{ Name = $m.Groups[1].Value; Line = (Get-TfvLine $text $m.Index); Default = $default; Optional = @(Get-TfvOptional $type $m.Groups[1].Value) }
        }
    }

    function Get-TfvOptional([string]$Type, [string]$Prefix) {
        # optional(type, default) attributes of the object types in $Type, named prefix.attribute (nested objects prefix.a.b).
        $om = [regex]::Match($Type, '^(?:(?:map|list|set)\()?object\(\{')
        if (-not $om.Success) { return }
        $open = $om.Index + $om.Length - 1
        $body = $Type.Substring($open + 1, (Get-TfvClose $Type $open) - $open - 1)
        foreach ($a in (Get-TfvSplitAttribute $body)) {
            $expr = $a.Expr
            $inner = $expr
            $opt = [regex]::Match($expr, '^optional\((.*)\)$', 'Singleline')
            if ($opt.Success) {
                $inner = $opt.Groups[1].Value
                $depth = 0; $cut = -1
                for ($i = 0; $i -lt $inner.Length; $i++) { $c = $inner[$i]; if ($c -in '(', '[', '{') { $depth++ } elseif ($c -in ')', ']', '}') { $depth-- } elseif ($c -eq ',' -and $depth -eq 0) { $cut = $i; break } }
                if ($cut -ge 0) { [pscustomobject]@{ Name = "$Prefix.$($a.Name)"; Default = ($inner.Substring($cut + 1).Trim() -replace '\s+', ' ') }; $inner = $inner.Substring(0, $cut).Trim() }
            }
            Get-TfvOptional $inner "$Prefix.$($a.Name)"
        }
    }

    function Test-TfvEmpty([string]$Expr) {
        # null, "", [], {}, false, 0, and an object or list of nothing but those.
        $e = ($Expr -replace '\s+', ' ').Trim()
        if ($e -in 'null', '""', '[]', '{}', 'false', '0') { return $true }
        if ($e -match '^\{(.*)\}$') { $parts = @(Get-TfvSplitAttribute ($Matches[1] -replace ' ([A-Za-z_][A-Za-z0-9_]* =)', "`n`$1")); return ($parts.Count -gt 0 -and @($parts | Where-Object { -not (Test-TfvEmpty $_.Expr) }).Count -eq 0) }
        return $false
    }

    function ConvertTo-TfvComparable($Value) { ((([string]$Value) -replace '\s+', ' ') -replace ',\s*', ',' -replace '"', '' -replace '\\\\', '\').Trim() }

    function Get-TfvLiteral([string]$Path) {
        # Literal values in the blocks that make resources: resource, data, module, locals, provider and terraform { backend }.
        $text = Read-TfvFile $Path
        $file = Get-TfvRelative $Path
        $found = [System.Collections.Generic.List[object]]::new()
        foreach ($m in [regex]::Matches($text, '(?m)^(resource|data|module|locals|provider|terraform)\b[^{\n]*\{')) {
            $open = $m.Index + $m.Length - 1
            $close = Get-TfvClose $text $open
            $kind = $m.Groups[1].Value
            $bodyStart = $open + 1; $body = $text.Substring($bodyStart, $close - $open - 1)
            if ($kind -eq 'terraform') {
                $b = [regex]::Match($body, '(?m)^\s*backend\s+"[^"]+"\s*\{')
                if (-not $b.Success) { continue }
                $bo = $bodyStart + $b.Index + $b.Length - 1
                $bodyStart = $bo + 1; $body = $text.Substring($bodyStart, (Get-TfvClose $text $bo) - $bo - 1)
            }
            Find-TfvLiteralIn $text $bodyStart $body $file $kind $found
        }
        $found
    }

    function Find-TfvLiteralIn([string]$Text, [int]$Start, [string]$Body, [string]$File, [string]$Kind, $Found) {
        foreach ($it in (Get-TfvSplitAttribute $Body)) {
            if ($Kind -eq 'module' -and $it.Name -in 'source', 'providers') { continue }
            if ($Kind -eq 'provider' -and $it.Name -eq 'alias') { continue }   # a name of the configuration, not a value
            if ($it.Name -in 'description', 'error_message', 'condition', 'depends_on', 'provider', 'for_each', 'count') { if ($it.Name -notin 'for_each', 'count') { continue } }
            $expr = $it.Expr
            $line = Get-TfvLine $Text ($Start + $it.Offset)
            # a nested block or object: recurse into it
            if ($expr -match '^\{') {
                $inner = $expr.Substring(1, $expr.Length - 2)
                Find-TfvLiteralIn $Text ($Start + $it.Offset + 1) $inner $File $Kind $Found
                continue
            }
            # a whole-value number or bool
            if ($expr -match '^-?\d+(\.\d+)?$' -or $expr -in 'true', 'false') { if ($it.Name -notin 'for_each', 'count') { $Found.Add([pscustomobject]@{ File = $File; Line = $line; Argument = $it.Name; Literal = $expr }) }; continue }
            Find-TfvString $expr $it.Name $File $line $Found
            # objects inside lists or calls: their attributes
            foreach ($om in [regex]::Matches($expr, '\{')) {
                $o = $om.Index
                if ($o -gt 0 -and $expr[$o - 1] -eq '$') { continue }
                try { $c = Get-TfvClose $expr $o } catch { continue }
                $inner = $expr.Substring($o + 1, $c - $o - 1)
                if ($inner -match '^\s*for\s') { continue }
                foreach ($sub in (Get-TfvSplitAttribute $inner)) {
                    if ($sub.Name -in 'description', 'error_message') { continue }
                    if ($sub.Expr -match '^-?\d+(\.\d+)?$' -or $sub.Expr -in 'true', 'false') { $Found.Add([pscustomobject]@{ File = $File; Line = $line; Argument = $sub.Name; Literal = $sub.Expr }) }
                }
            }
        }
    }

    function Find-TfvString([string]$Expr, [string]$Argument, [string]$File, [int]$Line, $Found) {
        # Each "..." in the expression, with ${...} and %{...} removed, that is not only punctuation and is not compared (==, !=).
        $i = 0
        while ($i -lt $Expr.Length) {
            if ($Expr[$i] -ne '"') { $i++; continue }
            $j = $i + 1; $sb = [System.Text.StringBuilder]::new()
            while ($j -lt $Expr.Length -and $Expr[$j] -ne '"') {
                if ($Expr[$j] -eq '\') { [void]$sb.Append($Expr.Substring($j, 2)); $j += 2; continue }
                if (($Expr[$j] -eq '$' -or $Expr[$j] -eq '%') -and $j + 1 -lt $Expr.Length -and $Expr[$j + 1] -eq '{') { $j = (Get-TfvClose $Expr ($j + 1)) + 1; [void]$sb.Append([char]1); continue }
                [void]$sb.Append($Expr[$j]); $j++
            }
            $before = $Expr.Substring(0, $i).TrimEnd(); $after = $Expr.Substring([Math]::Min($j + 1, $Expr.Length)).TrimStart()
            $compared = $before -match '(==|!=)$' -or $after -match '^(==|!=)'
            $isKey = $after -match '^=(?!=)'
            # the argument is the nearest "name =" before the string with no comma or line break between (an attribute of an object
            # literal inside the expression), else the argument of the block
            $own = [regex]::Match($before, '([A-Za-z_][A-Za-z0-9_]*)\s*=(?!=)\s*[^=,\n]*$')
            $arg = if ($own.Success) { $own.Groups[1].Value } else { $Argument }
            if ($arg -in 'description', 'error_message') { $i = $j + 1; continue }
            foreach ($part in ($sb.ToString() -split [char]1)) {
                if ($compared -or $isKey) { continue }
                if (($part -replace '[\s/\-_.:,*%{}()\[\]@!#=+|;''<>?^$]', '') -eq '') { continue }
                $Found.Add([pscustomobject]@{ File = $File; Line = $Line; Argument = $arg; Literal = $part })
            }
            $i = $j + 1
        }
    }

    function Get-TfvException($Finding) {
        foreach ($e in $script:LiteralException) {
            if ($e.Argument -ne '*' -and $Finding.Argument -notmatch "^($($e.Argument))$") { continue }
            if ($Finding.Literal -match $e.Pattern) { return $e.Reason }
        }
        return $null
    }

    $script:TfFiles = @(Get-ChildItem -LiteralPath $script:TfRoot -Recurse -File -Include *.tf | Where-Object { $_.FullName -notmatch '[\\/]\.terraform[\\/]' } | Sort-Object FullName | ForEach-Object FullName)
    $script:Variables = @(foreach ($f in $script:TfFiles) { foreach ($v in @(Get-TfvVariable $f)) { $v | Add-Member -NotePropertyName File -NotePropertyValue (Get-TfvRelative $f) -PassThru } })
    $script:Literals = @(foreach ($f in $script:TfFiles) { Get-TfvLiteral $f })
    function Format-TfvFinding($f) { '{0}:{1} {2} = {3}' -f $f.File, $f.Line, $f.Argument, $f.Literal }
}

Describe 'The reader of the Terraform files sees what it is meant to see' {
    It 'reads the variables and the literals of src/terraform' {
        $script:TfFiles.Count | Should -BeGreaterThan 20
        $script:Variables.Count | Should -BeGreaterThan 150
        @($script:Variables | Where-Object { $_.Name -eq 'default_images' }).Count | Should -Be 1
    }
    It 'finds a literal argument, a literal in a list and a literal number, and skips comments, comparisons and descriptions' {
        $tmp = Join-Path $TestDrive 'probe.tf'
        Set-Content -LiteralPath $tmp -Value @'
resource "x" "y" {
  # sku = "Hidden"
  name        = "fixed-name"
  sku         = var.a == "Compared" ? var.b : var.c
  description = "Some prose."
  ports       = ["8443"]
  days        = 30
  tags        = { Owner = "team-a" }
}
'@
        $found = @(Get-TfvLiteral $tmp)
        @($found.Literal | Sort-Object) | Should -Be @('30', '8443', 'fixed-name', 'team-a')
    }
    It 'tells an empty default from a value' {
        foreach ($e in 'null', '""', '[]', '{}', 'false', '0', '{ name = "" }') { Test-TfvEmpty $e | Should -BeTrue -Because $e }
        foreach ($e in '"tfstate"', '30', 'true', '["22"]', '{ name = "x" }') { Test-TfvEmpty $e | Should -BeFalse -Because $e }
    }
    It 'gives every exception a reason' {
        foreach ($e in $script:LiteralException) { $e.Reason | Should -Not -BeNullOrEmpty; { [regex]::new($e.Pattern) } | Should -Not -Throw }
    }
}

Describe 'Rule A: every Terraform variable is registered' {
    It 'has a registry entry for every variable of every .tf file' {
        $missing = @($script:Variables | Where-Object { -not $script:EntryIndex.ContainsKey("$($_.File)|$($_.Name)") } | ForEach-Object { "$($_.File):$($_.Line) $($_.Name)" })
        $missing | Should -BeNullOrEmpty -Because 'register it under tools.terraform.variables (or tools.cicd_infra.terraform_variables) with the area of its file'
    }
}

Describe 'Rule B: a default is empty or the default of a class c entry' {
    It 'has no variable default that is a choice of a deployment' {
        $bad = foreach ($v in $script:Variables) {
            if ($null -eq $v.Default -or (Test-TfvEmpty $v.Default)) { continue }
            $e = $script:EntryIndex["$($v.File)|$($v.Name)"]
            if (-not $e -or $e.Node['class'] -ne 'c') { "$($v.File):$($v.Line) $($v.Name) = $($v.Default) (class $(if ($e) { $e.Node['class'] } else { 'none' }))"; continue }
            if ((ConvertTo-TfvComparable $e.Node['default']) -ne (ConvertTo-TfvComparable $v.Default)) { "$($v.File):$($v.Line) $($v.Name) = $($v.Default), the registry says $($e.Node['default'])" }
        }
        @($bad) | Should -BeNullOrEmpty -Because 'a default that is a choice of a deployment comes from a key of infrastructure.yml (the generator writes its registry default); a setting of the code is class c with the same default'
    }
    It 'has no optional() attribute default that is a choice of a deployment' {
        $bad = foreach ($v in $script:Variables) {
            foreach ($o in $v.Optional) {
                if (Test-TfvEmpty $o.Default) { continue }
                $e = $script:EntryIndex["$($v.File)|$($o.Name)"]
                if (-not $e -or $e.Node['class'] -ne 'c') { "$($v.File) $($o.Name) = $($o.Default) (class $(if ($e) { $e.Node['class'] } else { 'none' }))"; continue }
                if ((ConvertTo-TfvComparable $e.Node['default']) -ne (ConvertTo-TfvComparable $o.Default)) { "$($v.File) $($o.Name) = $($o.Default), the registry says $($e.Node['default'])" }
            }
        }
        @($bad) | Should -BeNullOrEmpty
    }
}

Describe 'Rule C: no class b entry is left' {
    It 'has no class b entry in tools.terraform.variables or tools.cicd_infra.terraform_variables' {
        @($script:Entries | Where-Object { $_.Node['class'] -eq 'b' } | ForEach-Object { $_.Path }) | Should -BeNullOrEmpty -Because 'the generator skips class b, so the code default would win: give the value a key of infrastructure.yml (class a) or make it a setting of the code (class c)'
    }
}

Describe 'Rule D: no literal value of a deployment in a resource, module, locals, provider or backend block' {
    It 'has no literal that is not fixed by Microsoft, a protocol or the language' {
        $bad = @($script:Literals | Where-Object { -not (Get-TfvException $_) } | ForEach-Object { Format-TfvFinding $_ })
        $bad | Should -BeNullOrEmpty -Because 'make it a variable fed from a key of infrastructure.yml, or a class c variable with its default in the registry; a value Microsoft fixes is a rule-level exception in this test, with its reason'
    }
    It 'uses every exception (a stale one would hide nothing and rot)' {
        $unused = @($script:LiteralException | Where-Object { $e = $_; -not @($script:Literals | Where-Object { ($e.Argument -eq '*' -or $_.Argument -match "^($($e.Argument))$") -and $_.Literal -match $e.Pattern }).Count } | ForEach-Object { $_.Reason })
        $unused | Should -BeNullOrEmpty
    }
}

Describe 'Rule E: no hard-coded cloud DNS suffix' {
    It 'has none in a .tf, .tftpl or .tfvars.example file, except as the default of a class c entry' {
        $classC = @($script:Entries | Where-Object { $_.Node['class'] -eq 'c' -and $_.Node.Contains('default') } | ForEach-Object { ConvertTo-TfvComparable $_.Node['default'] })
        $bad = foreach ($f in @(Get-ChildItem -LiteralPath $script:TfRoot -Recurse -File -Include *.tf, *.tftpl, *.tfvars.example | Where-Object { $_.FullName -notmatch '[\\/]\.terraform[\\/]' })) {
            $text = if ($f.Extension -eq '.tf') { Read-TfvFile $f.FullName } else { ((Get-Content -LiteralPath $f.FullName) | ForEach-Object { if ($_ -match '^\s*#') { '' } else { $_ } }) -join "`n" }
            $n = 0
            foreach ($line in ($text -split "`n")) {
                $n++
                foreach ($m in [regex]::Matches($line, $script:CloudSuffix)) {
                    $q = [regex]::Match($line, '"([^"]*' + [regex]::Escape($m.Value) + '[^"]*)"')
                    if ($f.Extension -eq '.tf' -and $q.Success -and $classC -contains (ConvertTo-TfvComparable $q.Groups[1].Value)) { continue }
                    "$(Get-TfvRelative $f.FullName):$n $($m.Value)"
                }
            }
        }
        @($bad) | Should -BeNullOrEmpty -Because 'the suffix depends on the cloud: take it from a variable'
    }
}

Describe 'Rule F: the .tfvars.example files set nothing' {
    It '<_> holds comments only' -ForEach @(Get-ChildItem -LiteralPath ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'src', 'terraform')) -Recurse -File -Filter *.tfvars.example | ForEach-Object FullName) {
        @(Get-Content -LiteralPath $_ | Where-Object { $_ -match '^\s*[A-Za-z_][A-Za-z0-9_]*\s*=' }) | Should -BeNullOrEmpty -Because 'a value in an extra .tfvars file overrides the generated terraform.tfvars.json'
    }
}

Describe 'Rule G: the cicd-infra variables read the keys the registry names' {
    BeforeAll {
        $module = [IO.Path]::Combine($script:Repo, 'scripts', 'common', 'cicd-infra', 'AzlCicdInfra.psm1')
        $tokens = $null; $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($module, [ref]$tokens, [ref]$errors)
        $functions = @{}
        foreach ($f in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true)) { $functions[$f.Name] = $f }
        # ConvertTo-AzlRunnerTerraformVariable, every module function it calls (transitively), and ConvertTo-AzlCicdSetting, which builds its input.
        $seen = [System.Collections.Generic.HashSet[string]]::new()
        $queue = [System.Collections.Generic.Queue[string]]::new()
        foreach ($n in 'ConvertTo-AzlRunnerTerraformVariable', 'ConvertTo-AzlCicdSetting') { $queue.Enqueue($n) }
        while ($queue.Count) {
            $n = $queue.Dequeue()
            if (-not $seen.Add($n) -or -not $functions.ContainsKey($n)) { continue }
            foreach ($c in $functions[$n].FindAll({ param($x) $x -is [System.Management.Automation.Language.CommandAst] }, $true)) { $name = $c.GetCommandName(); if ($name -and $functions.ContainsKey($name)) { $queue.Enqueue($name) } }
        }
        $script:ReadSegments = [System.Collections.Generic.HashSet[string]]::new()
        foreach ($n in $seen) {
            if (-not $functions.ContainsKey($n)) { continue }
            foreach ($s in $functions[$n].FindAll({ param($x) $x -is [System.Management.Automation.Language.StringConstantExpressionAst] -or $x -is [System.Management.Automation.Language.ExpandableStringExpressionAst] }, $true)) {
                foreach ($seg in ([string]$s.Value -split '[.\[\]]')) { if ($seg) { [void]$script:ReadSegments.Add($seg) } }
            }
        }
        $script:CicdEntries = @($script:Entries | Where-Object { $_.Area -eq 'src/terraform/environments/cicd-infra/variables.tf' })
    }
    It 'builds every class a variable of the environment with ConvertTo-AzlRunnerTerraformVariable (form cicd_runners)' {
        @($script:CicdEntries | Where-Object { $_.Node['class'] -eq 'a' -and $_.Node['source'] -eq 'infrastructure' -and $_.Node['form'] -ne 'cicd_runners' } | ForEach-Object { $_.Name }) | Should -BeNullOrEmpty
    }
    It 'reads every segment of every key a class a entry names' {
        $bad = foreach ($e in @($script:CicdEntries | Where-Object { $_.Node['class'] -eq 'a' -and $_.Node.Contains('infrastructure_key') })) {
            foreach ($k in @($e.Node['infrastructure_key'])) {
                $segments = @(([string]$k -replace '\[[^\]]*\]', '') -split '\.')
                $missing = @($segments | Where-Object { -not $script:ReadSegments.Contains($_) })
                if ($missing.Count) { "$($e.Name): $k ($($missing -join ', ') never read)" }
            }
        }
        @($bad) | Should -BeNullOrEmpty -Because 'the registry entry names a key that ConvertTo-AzlRunnerTerraformVariable does not read, so the value would not come from the file'
    }
    It 'writes the new runner and network keys of the file into the variables' {
        Import-Module ([IO.Path]::Combine($script:Repo, 'scripts', 'common', 'cicd-infra', 'AzlCicdInfra.psm1')) -Force
        $doc = ConvertFrom-Yaml (Get-Content -LiteralPath ([IO.Path]::Combine($script:Repo, 'config', 'variables', 'examples', 'infrastructure.example.yml')) -Raw) -Ordered
        $doc.devops.Remove('api_token')
        $z = $doc.devops.runners[1]
        $z.admin_username = 'iicadmin'; $z.os_disk_type = 'StandardSSD_LRS'; $z.os_disk_caching = 'ReadOnly'; $z.data_disk_caching = 'None'; $z.encryption_at_host = $true
        $z.zones = @('1'); $z.os_disk_size_gb = 256; $z.image = [ordered]@{ publisher = 'MicrosoftWindowsServer'; offer = 'WindowsServer'; sku = '2022-datacenter-azure-edition' }
        $z.windows_admin_password_secret = 'keyvault://kv-iic-mgmt-01/runner-ztp-local-admin'
        $doc.devops.runner_network.allow_internet_http = $false; $doc.devops.runner_network.allow_icmp = $false; $doc.devops.runner_network.reachable_tcp_ports = @('22', '5986')
        $doc.devops.runner_access.additional_role_assignments = @([ordered]@{ name = 'monitoring'; scope = '/subscriptions/00000000-0000-0000-0000-000000000000/resourceGroups/rg-iic-mgmt-01'; role_definition_name = 'Reader' })
        $v = ConvertTo-AzlRunnerTerraformVariable -Settings (ConvertTo-AzlCicdSetting -Infrastructure $doc)
        $v.ztp_runner.admin_username | Should -Be 'iicadmin'
        $v.ztp_runner.os_disk_type | Should -Be 'StandardSSD_LRS'
        $v.ztp_runner.os_disk_caching | Should -Be 'ReadOnly'
        $v.ztp_runner.data_disk_caching | Should -Be 'None'
        $v.ztp_runner.encryption_at_host | Should -BeTrue
        $v.ztp_runner.zones | Should -Be @('1')
        $v.ztp_runner.os_disk_size_gb | Should -Be 256
        $v.ztp_runner.image.sku | Should -Be '2022-datacenter-azure-edition'
        $v.ztp_runner.image.version | Should -Be 'latest' -Because 'the registry default of devops.runners[].image.version'
        $v.ztp_runner.nsg_name | Should -Be 'nsg-iic-runner-ztp-01'
        $v.ztp_runner.identity_name | Should -Be 'id-iic-runner-ztp-01'
        $v.ztp_runner.count | Should -Be 1
        $v.windows_admin_password_secret_name | Should -Be 'runner-ztp-local-admin'
        $v.github_ztp_runner_group | Should -Be 'azurelocal-ztp'
        $v.allow_internet_http | Should -BeFalse
        $v.allow_icmp | Should -BeFalse
        $v.allow_internet_https | Should -BeTrue -Because 'the registry default of devops.runner_network.allow_internet_https'
        $v.reachable_tcp_ports | Should -Be @('22', '5986')
        $v.additional_role_assignments.monitoring.role_definition_name | Should -Be 'Reader'
        $v.hub_peering.spoke_name | Should -Be 'peer-vnet-iic-devops-01-to-hub'
        $v.hub_peering.allow_gateway_transit | Should -BeTrue -Because 'the hub network of the example allows gateway transit'
        $v.linux_runner.admin_username | Should -Be 'runneradmin' -Because 'the registry default of devops.runners[].admin_username'
        $v.linux_runner.Contains('os_disk_size_gb') | Should -BeFalse -Because 'not set: the module takes the size of the OS'
    }
}
