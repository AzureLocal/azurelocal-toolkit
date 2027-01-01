# =============================================================================
# azure-local-cluster - the deployment data, in the shape of the template
#
# Built from Microsoft's standard:
#   Microsoft Learn: Deploy Azure Local via Azure Resource Manager deployment template
#     https://learn.microsoft.com/azure/azure-local/deploy/deployment-azure-resource-manager-template
#   The template: https://github.com/Azure/azure-quickstart-templates/tree/master/quickstarts/microsoft.azurestackhci/create-cluster
# Azure Verified Modules (AVM): made from Azure/avm-res-azurestackhci-cluster/azurerm 2.0.2 (MIT, see LICENSE).
#   README.md says what differs and why.
# =============================================================================

locals {
  subscription_scope  = "/subscriptions/${split("/", var.resource_group_id)[2]}"
  resource_group_name = split("/", var.resource_group_id)[4]
  key_vault           = var.create_key_vault ? azurerm_key_vault.deployment[0] : data.azurerm_key_vault.existing[0]

  deployment_data = {
    securitySettings = {
      hvciProtection                = true
      drtmProtection                = true
      driftControlEnforced          = var.drift_control_enforced
      credentialGuardEnforced       = var.credential_guard_enforced
      smbSigningEnforced            = var.smb_signing_enforced
      smbClusterEncryption          = var.smb_cluster_encryption
      sideChannelMitigationEnforced = true
      bitlockerBootVolume           = var.bitlocker_boot_volume
      bitlockerDataVolumes          = var.bitlocker_data_volumes
      wdacEnforced                  = var.wdac_enforced
    }
    observability = {
      streamingDataClient = var.streaming_data_client
      euLocation          = var.eu_location
      episodicDataUpload  = var.episodic_data_upload
    }
    cluster = {
      name             = var.name
      witnessType      = "Cloud"
      witnessPath      = ""
      cloudAccountName = azurerm_storage_account.witness.name
      # The storage suffix of the cloud, from the account itself: https://<account>.blob.<suffix>/
      azureServiceEndpoint = trimsuffix(split(".blob.", azurerm_storage_account.witness.primary_blob_endpoint)[1], "/")
    }
    storage = {
      configurationMode = var.configuration_mode
    }
    namingPrefix = var.naming_prefix
    domainFqdn   = var.domain_fqdn
    adouPath     = var.adou_path
    infrastructureNetwork = [
      {
        useDhcp    = false
        subnetMask = var.subnet_mask
        gateway    = var.default_gateway
        ipPools = [
          {
            startingAddress = var.starting_address
            endingAddress   = var.ending_address
          }
        ]
        dnsServers = var.dns_servers
      }
    ]
    physicalNodes = [for server in var.servers : { name = server.name, ipv4Address = server.ipv4Address }]
    hostNetwork = {
      intents                       = var.network_intents
      storageNetworks               = var.storage_networks
      storageConnectivitySwitchless = var.storage_connectivity_switchless
      enableStorageAutoIp           = true
    }
    secrets = [
      for ece_name in local.secret_names : {
        secretName     = "${var.name}-${ece_name}"
        eceSecretName  = ece_name
        secretLocation = "${local.key_vault.vault_uri}secrets/${var.name}-${ece_name}"
      }
    ]
    optionalServices = {
      customLocation = var.custom_location_name
    }
  }
}
