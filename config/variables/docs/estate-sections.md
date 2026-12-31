# The settings of a tenant, section by section

An Azure Local instance never stands alone. Around it are subscriptions, networks, a firewall, a VPN to the site, name resolution, backup, updates and a way in when everything else is down. The master registry has keys for all of that, so an organisation that runs more than one instance, or a managed service provider (MSP) that runs instances for many customers, can keep one description of each tenant in the same format as the instance itself.

This page says in plain words what each of those sections is, when you would use it, what its keys mean, and whether a script of the toolkit reads it today. The type, the default and the allowed values of every key are in [`VARIABLES.md`](VARIABLES.md). How to fill in the file of an instance is in [`infrastructure-file.md`](infrastructure-file.md).

- [Before you start](#before-you-start)
- [Who reads what today](#who-reads-what-today)
- [Words used on this page](#words-used-on-this-page)
- The tenant: [tenant](#tenant), [landing zones](#landing-zones), [resource groups](#resource-groups)
- Networks: [networks and subnets](#networks-and-subnets), [network security groups](#network-security-groups), [route tables](#route-tables), [peerings](#peerings), [hub attachment](#hub-attachment)
- Connectivity: [VPN gateway](#vpn-gateway), [ExpressRoute](#expressroute), [Azure Firewall](#azure-firewall), [Bastion](#bastion), [Arc gateway](#arc-gateway), [on-premises sites](#on-premises-sites)
- Name resolution and private access: [DNS resolver](#dns-resolver), [DNS zones and forwarding](#dns-zones-and-forwarding), [private endpoints](#private-endpoints)
- Machines and access: [virtual machines](#virtual-machines), [domain join](#domain-join), [console server manager](#console-server-manager-lighthouse)
- Operations: [update management](#update-management), [Defender for Cloud](#defender-for-cloud), [backup](#backup), [monitoring](#monitoring)
- Platform: [key vaults](#key-vaults), [container registries](#container-registries), [pipeline runners and state](#pipeline-runners-and-state), [inputs](#inputs)
- [The files next to infrastructure.yml](#the-files-next-to-infrastructureyml)
- [The own settings of the tools](#the-own-settings-of-the-tools)

## Before you start

**All of it is optional.** Fill in the sections you have. A file for one instance needs none of the sections on this page.

**One file for the tenant, one per instance.** Put what every deployment shares in one file with `_metadata.scope: estate`, and keep one `infrastructure.yml` per instance. With the scope `estate` the validator asks for no key, but it still reports an unknown key, a wrong type, a value that is not allowed and a reference to a vault that the file does not list:

```powershell
./scripts/common/infrastructure/Test-InfrastructureFile.ps1 -Path ./tenant.yml
```

**Names point to names.** A subscription, a network or a resource group is defined once and named everywhere else: `subscription: sub-iic-connectivity` means the entry of `landing_zone.subscriptions` with that name. The ids stay in that one list.

**Secrets are references.** A user name or password key holds `keyvault://<vault>/<secret>`, never the value. See [secret-references.md](secret-references.md).

**Five small keys come back in many sections.** They are notes for the reader and for automation of your own:

| Key | Meaning |
| --- | --- |
| `retained` | `true`: the resource exists and is kept. Automation adopts it by name and never creates or replaces it. |
| `build` | `false`: the design names the resource, but automation must skip it. |
| `reason` | Why `build` is `false`, or a remark. |
| `component` | Which deployment component of yours owns the entry, when it is not the usual one of that section. |
| `note` | A remark in words. |

> **The toolkit's scripts do not look at `build` and `retained` yet.** An entry with `build: false` in a section that a script does read (`landing_zone.resource_groups`, `networks`, `virtual_machines`, ...) is still created when you run that script. Run it with `-WhatIf` first, or leave the entry out of the file you pass to it.

The examples on this page are placeholders: documentation addresses (`192.0.2.0/24`, `198.51.100.0/24`, `203.0.113.0/24`), `example.com` and the fictional company code `iic`. There are only three such address ranges, so the examples of different sections use the same ones; in a real design no two ranges may overlap. Every example is checked against the schema by `tests/variables/EstateSections.Tests.ps1`.

## Who reads what today

A script reads the file you pass with `-InfrastructureFile`. These sections are read:

| Section | Script |
| --- | --- |
| `landing_zone.management_groups` | `Deploy-ManagementGroups.ps1`, `Set-ManagementGroupDisplayNames.ps1` |
| `landing_zone.subscriptions` | `Deploy-Subscriptions.ps1`, `Invoke-SubscriptionMove-Orchestrated.ps1`, and every script below, to find the id of a subscription |
| `landing_zone.resource_groups` | `Deploy-ResourceGroups.ps1` |
| `landing_zone.budgets` | `Deploy-CostBudgets.ps1` |
| `landing_zone.policy` | `Invoke-AzurePolicyTier1-Orchestrated.ps1` |
| `landing_zone.networks` | `Deploy-VirtualNetworks.ps1`, and the gateway, Bastion, network security group and VM scripts, to find the network |
| `landing_zone.network_security_groups` | `New-LandingZoneNsg.ps1` |
| `landing_zone.connectivity.vpn_gateway` | `Deploy-VpnGateway.ps1`, `New-VpnConnection.ps1`, `Configure-P2sVpn.ps1` |
| `landing_zone.connectivity.bastion` | `New-AzureBastion.ps1` |
| `landing_zone.connectivity.nat_gateway` | `New-NatGateway.ps1` |
| `landing_zone.virtual_machines` | `Deploy-ManagementVMs.ps1` |
| `key_vaults`, `devops` | The CI/CD scripts of `01-cicd-infra` and, for the vaults, every script that resolves a secret reference |

They are under `scripts/deploy/02-azure-foundation` (most have an Azure CLI version, `.azcli.ps1`, next to them). The Terraform module and the Ansible roles read part of the same keys through `New-IacVariableFiles.ps1`.

**The keys added in schema 5.6.49 and 5.6.50 are not read by any script yet**, also when they stand in a section of the table. In [`VARIABLES.md`](VARIABLES.md) their column "Read by" says "Not read by the tools yet". The validator checks them. They are there so that a design can be written down once, in one format, and so that automation of your own, or a later script of the toolkit, finds it. Each section below repeats what holds for it.

## Words used on this page

| Word | What it is |
| --- | --- |
| Tenant | One Microsoft Entra directory with its subscriptions. An MSP usually has one tenant per customer and one of its own. |
| Landing zone | A subscription with its networks, policies and access set up for one purpose, so that workloads can be put in it safely. |
| Hub and spoke | A network layout. The hub holds what is shared (gateway, firewall, DNS); the spokes hold the workloads and are peered with the hub. |
| Estate | Everything that belongs to one tenant or environment: the Azure side and the sites. It is the name of the file scope. |
| Out-of-band | A management path that does not use the production network, for example the management port of a server or a serial console. It works when the network or the operating system does not. |
| BMC | The management processor of a server (iDRAC, iLO and XCC are three makes). It gives power control and a remote console over the out-of-band network. |
| Console server | A box in the rack, connected to the serial and management ports of switches, firewalls and servers, often with its own cellular modem. Opengear makes one kind. |
| Console server manager | The central appliance the console servers report to. Opengear Lighthouse is an example. **It has nothing to do with Azure Lighthouse**, the Azure service with which an MSP gets delegated access to the subscriptions of its customers. |
| Jump machine | A machine that operators sign in to first, and from which they reach the rest. |
| Peering | A direct link between two Azure virtual networks. |
| BGP, ASN | The protocol with which two routers tell each other which ranges they reach, and the number that identifies each side. |
| APIPA address | An address in `169.254.0.0/16`. Some VPN devices use one for the BGP session inside the tunnel. |
| SNAT | A firewall that replaces the source address of the traffic with its own. |

## The tenant

### tenant

**What it is.** Which tenant this file describes, and the short codes that appear in its resource names. The tenant id is not here: it is `azure.tenant_id`, and the primary region is `azure.location`.

**When to use it.** When you keep more than one tenant file, or when names are built from a code.

**Keys.** `name` is the short name other files use to point to this tenant; `display_name` is the name for people; `primary_domain` is the first domain of the directory. `role` is `hub` when other tenants are attached to this one and `spoke` when it is attached to a hub. `codes.subscription`, `codes.resource` and `codes.prefix` are the codes in the names of subscriptions, resources and network resources. `repository` and `design_page` say where the file is kept and which design it was written from.

**Read today by:** no script.

```yaml
tenant:
  name: iic
  display_name: IIC Labs
  primary_domain: contoso.onmicrosoft.com
  role: spoke
  codes:
    subscription: iic
    resource: iic
  repository: iic-tenant
  design_page: docs/design/network.md
```

### Landing zones

`landing_zone.landing_zones`

**What it is.** The list of landing zones of the tenant: for each, the management group, the subscription and what it holds. It is an index; the management groups and subscriptions themselves are `landing_zone.management_groups` and `landing_zone.subscriptions`.

**When to use it.** When the tenant has more than one subscription and a reader has to know which is for what.

**Keys.** `name` is one of a fixed list (`connectivity`, `identity`, `management`, `devops`, `security`, `core`, `avd`, `workloads`, `azure_local`, `ai`); `management_group` and `subscription` point to the entries by name; `holds` says in words what is in it.

**Read today by:** no script. `Deploy-ManagementGroups.ps1` and `Deploy-Subscriptions.ps1` read the two lists it points to.

```yaml
landing_zone:
  landing_zones:
    - name: connectivity
      management_group: mg-iic-connectivity
      subscription: sub-iic-connectivity
      holds: Hub network, VPN gateway, Bastion, firewall
    - name: azure_local
      management_group: mg-iic-azure-local
      subscription: sub-iic-azure-local
      holds: The Azure Local instances and their Arc resources
```

### Resource groups

`landing_zone.resource_groups`

**What it is.** The resource groups of the tenant. Schema 5.6.49 added only the markers `retained`, `build`, `reason` and `component` (see [Before you start](#before-you-start)).

**Read today by:** `Deploy-ResourceGroups.ps1` reads `name`, `subscription`, `location`, `purpose` and `tags`. It does not read the markers.

```yaml
landing_zone:
  resource_groups:
    - name: rg-iic-connectivity-01
      subscription: sub-iic-connectivity
      location: eastus
      purpose: Hub network
      retained: true
```

## Networks

### Networks and subnets

`landing_zone.networks`

**What it is.** The Azure virtual networks of the tenant with their subnets.

**When to use it.** Whenever the tenant has networks in Azure: a hub for the gateway and the firewall, spokes for the workloads.

**Keys added.** On a network: `landing_zone` and `purpose` say what it is for. `dns_servers_apply` says when the DNS servers of the network are set: `at_creation`, or `after_promotion` when those servers are domain controllers that still have to be built (a network that points to DNS servers that do not answer yet cuts its own machines off). On a subnet: `delegation` is the Azure service that owns the subnet (a DNS resolver endpoint needs one), `private_endpoint_network_policies` says whether network security groups and route tables also apply to private endpoints in the subnet, and `note` is a remark.

**Read today by:** `Deploy-VirtualNetworks.ps1` and the scripts that look up a network read the older keys (`name`, `subscription`, `resource_group`, `location`, `address_space`, `dns_servers`, `peer_with`, the subnets with their group and route table). The keys above are not read: the script sets `dns_servers` at once and creates no delegation.

```yaml
landing_zone:
  networks:
    - name: vnet-iic-hub-01
      landing_zone: connectivity
      purpose: Hub
      role: hub
      subscription: sub-iic-connectivity
      resource_group: rg-iic-connectivity-01
      location: eastus
      address_space: [192.0.2.0/24]
      dns_servers: [198.51.100.4]
      dns_servers_apply: after_promotion
      subnets:
        - name: GatewaySubnet
          prefix: 192.0.2.0/27
        - name: snet-iic-dns-in
          prefix: 192.0.2.32/28
          delegation: Microsoft.Network/dnsResolvers
        - name: snet-iic-endpoints
          prefix: 192.0.2.64/27
          private_endpoint_network_policies: Enabled
```

### Network security groups

`landing_zone.network_security_groups`

**What it is.** The packet filters of the subnets. A group has rules; a subnet names its group.

**Keys added.** `subscription` and `resource_group` say where the group is; `subnets` lists the subnets it is attached to, each written `<network>/<subnet>`. `preserve_jit_rules: true` tells automation to leave alone the rules that just-in-time access of Microsoft Defender for Cloud writes into the group; an automation that puts back exactly the rules of the file would remove them.

**Read today by:** `New-LandingZoneNsg.ps1` reads `name` and `rules`, and finds the subnets through `landing_zone.networks[].subnets[].network_security_group`, not through `subnets`. It does not read the keys above.

```yaml
landing_zone:
  network_security_groups:
    - name: nsg-iic-management
      subscription: sub-iic-management
      resource_group: rg-iic-management-01
      subnets: [vnet-iic-mgmt-01/snet-iic-management]
      preserve_jit_rules: true
      rules:
        - name: allow-rdp-from-bastion
          priority: 200
          direction: Inbound
          access: Allow
          protocol: Tcp
          source_address_prefixes: [192.0.2.128/26]
          destination_port_ranges: ["3389"]
```

### Route tables

`landing_zone.route_tables`

**What it is.** Your own routes for a subnet, on top of the ones Azure makes. Almost always the reason is: send this traffic through the firewall.

**When to use it.** When a firewall or another appliance has to see the traffic between networks, or when a forced default route needs an exception.

**Keys.** `name`, `subscription`, `resource_group` and `subnets` (`<network>/<subnet>`). Each entry of `routes` has a `prefix`, a `next_hop_type` and, for `VirtualAppliance`, the address `next_hop`. `propagate_gateway_routes: false` stops the routes that the VPN gateway learnt from reaching the subnet; without it traffic to the site can go around the firewall. Two lists are filled in when the automation runs, for addresses you do not want in the file: `internet_prefix_inputs` names entries of [`landing_zone.inputs`](#inputs), and `internet_resource_ips` names public IP resources whose address gets a route to the internet.

**Read today by:** no script. `Deploy-VirtualNetworks.ps1` attaches a route table that a subnet names (`subnets[].route_table`), but it does not create the table or its routes.

```yaml
landing_zone:
  route_tables:
    - name: rt-iic-workloads
      subscription: sub-iic-connectivity
      resource_group: rg-iic-connectivity-01
      subnets: [vnet-iic-workloads-01/snet-iic-app]
      propagate_gateway_routes: false
      routes:
        - name: default-through-firewall
          prefix: 0.0.0.0/0
          next_hop_type: VirtualAppliance
          next_hop: 192.0.2.196
```

### Peerings

`landing_zone.peerings`

**What it is.** The link between two virtual networks. Azure has one peering resource for each direction, so a link between a hub and a spoke is two entries.

**When to use it.** When the peering needs a name of its own, or when the other network is in another tenant. For a plain peering inside the tenant the key `peer_with` of the network is enough; do not describe the same peering in both places.

**Keys.** `network` is the network the peering is created on and `remote_network` the other end; `remote_tenant` is the short name of the other tenant, empty for the same one. `allow_forwarded_traffic` accepts traffic that a firewall passed on. `allow_gateway_transit` (hub side) and `use_remote_gateways` (spoke side) let the spoke use the VPN gateway of the hub.

**Read today by:** no script. `Deploy-VirtualNetworks.ps1` reads `networks[].peer_with`.

```yaml
landing_zone:
  peerings:
    - name: peer-iic-hub-to-mgmt
      network: vnet-iic-hub-01
      remote_network: vnet-iic-mgmt-01
      allow_forwarded_traffic: true
      allow_gateway_transit: true
    - name: peer-iic-mgmt-to-hub
      network: vnet-iic-mgmt-01
      remote_network: vnet-iic-hub-01
      allow_forwarded_traffic: true
      use_remote_gateways: true
```

### Hub attachment

`hub_attachment`

**What it is.** How the tenant of this file is attached to a hub that is in another tenant. Think of an MSP with a management tenant (the hub), from which its operators reach the tenants of the customers (the spokes). The hub network and the spoke network are peered across the two tenants, and a firewall in the spoke accepts traffic only from the firewall of the hub.

**When to use it.** In the file of a spoke tenant. A tenant that stands alone has no `hub_attachment`.

**Keys.** `hub_tenant` and `hub_network` name the other side; `spoke_network` is the network here. `peering` is the peering on this side (an entry of `landing_zone.peerings`), `hub_peering` the one on the hub side. `hub_source` is the range of the hub firewall: the one source the spoke firewall accepts. `firewall_subnets` are the two subnets of the spoke firewall. `routed_from_hub` lists the ranges the hub can reach, and `not_routed_from_hub` the ranges it cannot, each with the reason, so that nobody takes a missing route for a fault.

**Read today by:** no script.

```yaml
hub_attachment:
  hub_tenant: iichub
  hub_network: vnet-iichub-hub-01
  spoke_network: vnet-iic-hub-01
  peering: peer-iic-spoke-to-hub
  hub_peering: peer-iic-hub-to-spoke
  hub_source: 198.51.100.0/26
  firewall_subnets: [192.0.2.128/26, 192.0.2.192/26]
  routed_from_hub: [192.0.2.0/24]
  not_routed_from_hub:
    - prefix: 203.0.113.0/24
      reason: Storage network, stays on the site
```

## Connectivity

### VPN gateway

`landing_zone.connectivity.vpn_gateway`

**What it is.** The Azure VPN gateway: tunnels to the sites (`site_to_site`) and VPN clients of the operators (`point_to_site`).

**Keys added.**

- On the gateway: `vpn_type` (`RouteBased` for almost every design), `enable_bgp`, `custom_bgp_addresses` (the APIPA addresses, when the site firewall uses them), `zones` for a gateway spread over the availability zones, and `subscription`.
- On a connection: `site` names the entry of `onprem.sites` it goes to and `peer_device` says in words what is at the other end. `bgp` switches BGP on for this connection. `dpd_timeout_seconds` is how long a silent peer counts as alive. `ipsec_policy` fixes the encryption, for a firewall that does not agree with the defaults of Azure: `ike_encryption`, `ike_integrity`, `dh_group`, `ipsec_encryption`, `ipsec_integrity`, `pfs_group`, `sa_lifetime_seconds` and `sa_data_size_kilobytes`. Both ends must have the same values. `public_address_input` and `bgp_peer_address_input` name an [input](#inputs) when the address of the peer is not to be in the file.
- For the VPN clients: `custom_routes` are extra ranges the clients can reach, and `audience_application` is the Entra application of the sign-in. `policy_groups` gives each Entra group its own address pool, so a firewall rule can tell operators from guests by address. The group with `is_default: true` is for everyone else; the lowest `priority` wins for a person in two groups. `member_name` and `client_configuration_name` are only for an existing gateway whose names you must keep.

**Read today by:** `Deploy-VpnGateway.ps1`, `New-VpnConnection.ps1` and `Configure-P2sVpn.ps1` read the older keys (name, SKU, public IP names, active-active, the BGP number, the peer address, ranges and shared key, the client pool). The keys above are not read: the scripts leave the encryption at the defaults of Azure and make no policy groups.

```yaml
landing_zone:
  connectivity:
    vpn_gateway:
      name: vgw-iic-hub-01
      subscription: sub-iic-connectivity
      resource_group: rg-iic-connectivity-01
      network: vnet-iic-hub-01
      sku: VpnGw2AZ
      vpn_type: RouteBased
      zones: ["1", "2", "3"]
      enable_bgp: true
      bgp_asn: 65515
      site_to_site:
        - connection_name: cn-iic-site01-01
          site: SITE01
          peer_device: Site firewall
          peer_public_ip: 203.0.113.10
          peer_address_prefixes: [198.51.100.0/24]
          shared_key: keyvault://kv-iic-mgmt-01/vpn-site01-shared-key
          bgp: true
          peer_asn: 65010
          peer_bgp_address: 198.51.100.1
          dpd_timeout_seconds: 45
          ipsec_policy:
            ike_encryption: AES256
            ike_integrity: SHA384
            dh_group: DHGroup14
            ipsec_encryption: GCMAES256
            ipsec_integrity: GCMAES256
            pfs_group: PFS2048
            sa_lifetime_seconds: 27000
            sa_data_size_kilobytes: 102400000
      point_to_site:
        address_pool: 203.0.113.0/27
        authentication: entra_id
        custom_routes: [198.51.100.0/24]
        policy_groups:
          - name: pg-iic-operators
            priority: 0
            is_default: true
            entra_group: sg-iic-vpn-operators
            address_pool: 203.0.113.0/27
```

### ExpressRoute

`landing_zone.connectivity.expressroute`

**What it is.** A private line from the site to Azure through a carrier, instead of a tunnel over the internet.

**Keys.** `gateway_name` is the ExpressRoute gateway in the hub. `circuits` lists the lines, each with a `name` and the `site` it serves (an entry of `onprem.sites`).

**Read today by:** no script.

```yaml
landing_zone:
  connectivity:
    expressroute:
      gateway_name: ergw-iic-hub-01
      circuits:
        - name: erc-iic-site01-01
          site: SITE01
```

### Azure Firewall

`landing_zone.connectivity.firewall`

**What it is.** The Azure Firewall in the hub, its policy and its rules.

**When to use it.** When traffic between the spokes, the sites and the internet has to be filtered and logged in one place.

**Keys added.** `network`, `subscription`, `policy` and `public_ip_names` say where it is and what belongs to it. The Basic tier needs a second public address for its own management: list the data address first, then the management address. `ip_configuration_name` and `management_ip_configuration_name` are only for an existing firewall whose names you must keep. `accepts_from` lists the only sources the firewall admits. `dns_proxy: true` makes the firewall answer DNS for the networks behind it, which rules with a host name need. `threat_intel_mode` is what it does with addresses Microsoft knows as bad (`Alert`, `Deny` or `Off`). `snat_private_ranges` lists the ranges it does **not** rewrite the source of. The rules are in `rule_collection_groups`, then `rule_collections`, then `rules`; the lowest `priority` is evaluated first. The rules here are network rules (address, port, protocol).

**Read today by:** no script; the older keys `name`, `resource_group`, `sku` and `private_ip` are not read by one either.

```yaml
landing_zone:
  connectivity:
    firewall:
      name: afw-iic-hub-01
      subscription: sub-iic-connectivity
      resource_group: rg-iic-connectivity-01
      network: vnet-iic-hub-01
      private_ip: 192.0.2.196
      policy: afwp-iic-hub-01
      public_ip_names: [pip-iic-afw-01, pip-iic-afw-mgmt-01]
      threat_intel_mode: Alert
      rule_collection_groups:
        - name: rcg-iic-management
          priority: 200
          rule_collections:
            - name: rc-allow-management
              priority: 210
              action: Allow
              rules:
                - name: jump-to-site-https
                  description: Operators reach the web pages of the site
                  protocols: [TCP]
                  source_addresses: [192.0.2.80]
                  destination_addresses: [198.51.100.0/24]
                  destination_ports: ["443"]
```

### Bastion

`landing_zone.connectivity.bastion`

**What it is.** Azure Bastion: RDP and SSH to a machine through the Azure portal, without a public address on the machine.

**Keys added.** `subscription` and the marker `retained`.

**Read today by:** `New-AzureBastion.ps1` reads the older keys (`name`, `resource_group`, `sku`, `network`, `public_ip_name`) and takes the subscription from the network, not from `subscription`.

```yaml
landing_zone:
  connectivity:
    bastion:
      name: bas-iic-hub-01
      subscription: sub-iic-connectivity
      resource_group: rg-iic-connectivity-01
      network: vnet-iic-hub-01
      sku: Standard
      retained: true
```

### Arc gateway

`landing_zone.arc_gateway`

**What it is.** Which subscription holds the Azure Arc gateway: the one address through which the machines reach most of the Azure Arc endpoints, so that the firewall needs fewer rules. The name and the resource group of the gateway are `networking.outbound.arc_gateway` in the file of the instance.

**When to use it.** When the design has the gateway in another subscription than the instance, or when you want to write down where it is.

**Keys.** `subscription` is the name of an entry of `landing_zone.subscriptions`.

**Read today by:** no script. The scripts that create or look up the gateway use `azure.subscription_id`, whatever this key says.

```yaml
landing_zone:
  arc_gateway:
    subscription: sub-iic-azurelocal
```

### On-premises sites
`onprem.sites`

**What it is.** The places where the hardware stands, seen from the network: the firewall at the end of the tunnel and the ranges behind it. The VLANs of one Azure Local instance are `networking.vlans` in the file of the instance; this section is the plan of the whole site, also when other things are on it.

**When to use it.** When Azure has to know which ranges are at which site (routes, firewall rules, DNS), or when an MSP has to show what it manages at a customer.

**Keys.**

- `administered` says how far your responsibility goes: `everything` (firewall, switches and VLANs) or `firewall_only`.
- `firewall` has its `name`, the `connection` it is the other end of (an entry of `vpn_gateway.site_to_site`) and `accepted_from_azure`, the Azure ranges it lets in.
- `vlans` are the routed VLANs: `id`, `name`, `role`, `prefix` and `gateway`. The role is one of `management`, `out_of_band` (BMCs and console servers), `compute`, `workload`, `transit`, `nat` and `firewall_recovery`. `routed_from_hub` says whether the hub tenant reaches it; `local_only: true` marks one that does not leave the site.
- `storage_vlans` are listed apart, because they are never routed.
- `reserved_ranges` are ranges that are taken but not routed, so that nobody gives them out twice.

**Read today by:** no script.

```yaml
onprem:
  sites:
    - name: SITE01
      administered: everything
      firewall:
        name: fw-iic-01
        connection: cn-iic-site01-01
        accepted_from_azure: [192.0.2.0/24]
      vlans:
        - id: 100
          name: Cluster management
          role: management
          prefix: 198.51.100.0/25
          gateway: 198.51.100.1
          routed_from_hub: true
        - id: 200
          name: Out-of-band
          role: out_of_band
          prefix: 198.51.100.128/26
          gateway: 198.51.100.129
          routed_from_hub: true
      storage_vlans:
        - id: 711
          name: Storage A
          prefix: 203.0.113.0/25
          routed: false
      reserved_ranges:
        - prefix: 203.0.113.128/25
          note: Held by the site firewall
```

## Name resolution and private access

### DNS resolver

`landing_zone.connectivity.dns_resolver`

**What it is.** Azure DNS Private Resolver: a DNS service in the hub, without a virtual machine. The inbound endpoint is an address that the sites and the clients can ask for names in private zones. The outbound endpoint is where the resolver sends the questions it forwards.

**When to use it.** When machines on a site must find Azure names that exist only in private zones, or the other way round.

**Keys.** `name`, `network`, `subscription` and `resource_group`; `inbound_endpoint` with its `name`, `subnet` and `address`; `outbound_endpoint` with its `name` and `subnet`; `forwarding_ruleset`, the name of the set of forwarding rules. Each endpoint needs a subnet of its own, delegated to `Microsoft.Network/dnsResolvers`.

**Read today by:** no script.

```yaml
landing_zone:
  connectivity:
    dns_resolver:
      name: dnspr-iic-hub-01
      subscription: sub-iic-connectivity
      resource_group: rg-iic-dns-01
      network: vnet-iic-hub-01
      inbound_endpoint:
        name: in-iic-hub-01
        subnet: snet-iic-dns-in
        address: 192.0.2.36
      outbound_endpoint:
        name: out-iic-hub-01
        subnet: snet-iic-dns-out
      forwarding_ruleset: dnsfrs-iic-hub-01
```

### DNS zones and forwarding

`landing_zone.dns`

**What it is.** The private DNS zones of the tenant, and which questions go to which other DNS servers.

**Keys.** `private_zones` lists the zones: `links` are the networks that can see the zone (`registration_enabled: true` also writes the names of their machines into it), and `records` are A records you keep yourself, for example for an endpoint in another tenant (`source_tenant`). `forwarding_ruleset` holds the rules: names in `domain` (written with a dot at the end) go to `targets`, which is how Azure finds the names of the domain on the site. `hub_resolver` is the inbound address of a resolver in the hub tenant that this tenant uses, and `onprem_resolvers` are the DNS servers on the sites.

A link that has no `name` is described but not built.

**Read today by:** no script.

```yaml
landing_zone:
  dns:
    private_zones:
      - name: privatelink.vaultcore.azure.net
        subscription: sub-iic-connectivity
        resource_group: rg-iic-dns-01
        links:
          - name: link-iic-hub-01
            network: vnet-iic-hub-01
            registration_enabled: false
        records:
          - name: kv-iic-shared-01
            address: 192.0.2.70
            source_tenant: iichub
            ttl: 3600
    forwarding_ruleset:
      name: dnsfrs-iic-hub-01
      subscription: sub-iic-connectivity
      resource_group: rg-iic-dns-01
      outbound_endpoint: out-iic-hub-01
      links:
        - name: link-iic-ruleset-hub-01
          network: vnet-iic-hub-01
      rules:
        - name: iic-example-com
          domain: iic.example.com.
          targets:
            - address: 198.51.100.4
              port: 53
          state: Enabled
    onprem_resolvers: [198.51.100.4]
```

### Private endpoints

`landing_zone.private_endpoints`

**What it is.** An address in your own network for an Azure service, such as a key vault or a storage account. The traffic then stays off the public address of the service, and the public access can be switched off.

**When to use it.** When policy forbids public access to such services, or when the machines that need them have no way to the internet. An Azure Local deployment needs the vault and the witness account to be reachable from the nodes, so plan the name resolution together with the endpoint.

**Keys.** `target` and `target_type` are the resource behind the endpoint, and `group_id` is the part of it (`vault` for a key vault, `blob` for the blobs of a storage account). `network`, `subnet`, `subscription` and `resource_group` say where the endpoint is. `private_dns_zones` are the zones in which its name is registered; without them the name still resolves to the public address. `ip_configurations` gives a fixed address (`member_name`, `address`); leave it out and Azure picks one. `hub_zone_record: true` means the hub tenant also keeps a record for it. `connection_name` is only for an existing endpoint with another name.

**Read today by:** no script.

```yaml
landing_zone:
  private_endpoints:
    - name: pep-kv-iic-mgmt-01
      subscription: sub-iic-management
      resource_group: rg-iic-management-01
      network: vnet-iic-hub-01
      subnet: snet-iic-endpoints
      target: kv-iic-mgmt-01
      target_type: Microsoft.KeyVault/vaults
      group_id: vault
      ip_configurations:
        - member_name: default
          address: 192.0.2.70
      private_dns_zones: [privatelink.vaultcore.azure.net]
      hub_zone_record: false
```

## Machines and access

### Virtual machines

`landing_zone.virtual_machines`

**What it is.** The management machines of the tenant: domain controllers, jump machines, Windows Admin Center, a syslog collector.

**Keys added.**

- Disks and network card: `data_disks` (name, drive letter, LUN, size, storage type, caching), `os_disk_name`, `nic_name`, `private_ip_allocation` and `zone`.
- Image and security: `image` (publisher, offer, SKU) when `os` is not enough, and `security_type` (`TrustedLaunch` or `Standard`).
- What runs on it: `windows_admin_center: true` for a jump machine that also has Windows Admin Center; `time_source` for the domain controller that gives the domain its time.
- Operations: `backup: true` puts the machine under [`landing_zone.backup`](#backup), and `patch_group` puts it in a group of [update management](#update-management).
- `kind`, when the entry is no single machine but a scale set, an Azure Virtual Desktop host pool or a container environment. The section is then only an inventory.

**Read today by:** `Deploy-ManagementVMs.ps1` reads the older keys. It makes one VM per entry with `deploy_target: azure`, and does not read the keys above: no data disks, no zone, and an entry with another `kind` would also be made as a VM. Leave such entries out of the file you pass to it.

```yaml
landing_zone:
  virtual_machines:
    - name: vm-iic-dc-01
      role: domain_controller
      deploy_target: azure
      subscription: sub-iic-identity
      resource_group: rg-iic-identity-01
      network: vnet-iic-hub-01
      subnet: snet-iic-identity
      private_ip: 192.0.2.100
      private_ip_allocation: static
      zone: "1"
      security_type: TrustedLaunch
      data_disks:
        - name: disk-iic-dc-01-data-01
          lun: 0
          drive_letter: F
          size_gb: 64
          storage_account_type: Premium_LRS
          caching: None
      time_source: time.windows.com
      backup: true
      patch_group: A
```

### Domain join

`landing_zone.domain_join`

**What it is.** The account and the organizational unit with which the Azure machines of the tenant join Active Directory. The cluster nodes do not use it: they join with `identity.active_directory`.

**Keys.** `username` and `password` are secret references; `ou_path` is the distinguished name of the OU.

**Read today by:** no script.

```yaml
landing_zone:
  domain_join:
    username: keyvault://kv-iic-mgmt-01/domain-join-username
    password: keyvault://kv-iic-mgmt-01/domain-join-password
    ou_path: OU=Servers,DC=iic,DC=example,DC=com
```

### Console server manager (lighthouse)

`landing_zone.lighthouse`

**What it is.** When a switch configuration goes wrong or a firewall does not come back, the normal way to the site is gone. A **console server** in the rack still reaches the serial and management ports of the equipment, often over a cellular modem. With one site you connect to it directly. With many sites you want one place where all console servers are listed and reachable: that is the **console server manager**, an appliance that here runs as an Azure VM. Each console server opens a VPN to it, and the operators work from there.

The section is called `lighthouse` after the kind of product; Opengear Lighthouse is an example. It is **not** Azure Lighthouse, which is delegated access to subscriptions and has no key here.

**When to use it.** When you run console servers at more than a few sites. An MSP can run one primary and a dependent per region or customer. Leave it out if you have no console servers.

**Keys.**

- `role`: `primary`, or `dependent` for an instance that follows a primary. A primary lists its `dependents` (tenant, VM name, address, VPN range and the references to their administrator login); a dependent has `primary.address`.
- `lhvpn_subnet`: the range of the VPN between the manager and its console servers. It must not overlap anything else you route, and each dependent needs its own.
- The VM: `vm_name`, `host_name`, `subscription`, `resource_group`, `network`, `subnet`, `address`, `size`, `nic_name`, `os_disk` and `image`. The image comes from the vendor of the appliance; you import it as a managed image.
- The way in: `public_ip` (with an optional `dns_label`), because the console servers dial in from the sites, and `network_security_group` with its rules. A source that you do not want in the file is given by `source_input` (an entry of [`landing_zone.inputs`](#inputs)) or `source_from` (a fact that automation reads from Azure). Do not open it to the whole internet.
- `admin_username` and `admin_password`: secret references.

Two other sections have a switch for this appliance, because it runs neither the Defender agent nor Azure updates: `landing_zone.defender.exclude_lighthouse` and `landing_zone.update_management.tag_lighthouse`.

**Read today by:** no script. The toolkit does not deploy a console server manager.

```yaml
landing_zone:
  lighthouse:
    role: primary
    vm_name: vm-iic-console-01
    host_name: iic-console-01
    subscription: sub-iic-management
    resource_group: rg-iic-console-01
    network: vnet-iic-hub-01
    subnet: snet-iic-console
    address: 192.0.2.110
    size: Standard_D2s_v5
    lhvpn_subnet: 203.0.113.0/25
    image:
      resource_group: rg-iic-console-01
      name: img-iic-console-01
    public_ip:
      name: pip-iic-console-01
      sku: Standard
      allocation: Static
    network_security_group:
      name: nsg-iic-console-01
      rules:
        - name: allow-console-server-vpn
          priority: 200
          direction: Inbound
          access: Allow
          protocol: Udp
          source_input: IIC_SITE_PUBLIC_CIDRS
          destination_port_ranges: ["1194"]
    admin_username: keyvault://kv-iic-mgmt-01/console-admin-username
    admin_password: keyvault://kv-iic-mgmt-01/console-admin-password
  inputs:
    - name: IIC_SITE_PUBLIC_CIDRS
      description: Public ranges the console servers connect from
      format: cidr_list
      referenced_by: ["landing_zone.lighthouse.network_security_group.rules[0].source_input"]
```

Check the VPN port and protocol in the documentation of your appliance; the port above is an example.

## Operations

### Update management

`landing_zone.update_management`

**What it is.** Azure Update Manager for the Azure machines of the tenant: which machine is patched when, and who hears about it when that fails. The solution updates of an Azure Local instance are something else: `operations.updates` in the file of the instance.

**When to use it.** When the tenant has management machines that nobody patches by hand. Two patch groups are the point of the design: group B is patched after group A, so a bad update never takes both domain controllers at once.

**Keys.**

- Where: `management_group` and `excluded_management_groups` for the policies; `subscription`, `resource_group` and `location` for the resources; `exclude_subscriptions` for the subscriptions that get no maintenance.
- When: `time_zone`, `start_time`, `duration` and `reboot_setting` hold for every window. Each entry of `maintenance_configurations` is one window for one `os` and one `patch_group`, with `recur_every` (`Month Second Sunday`) and `first_run_date`, which must fall on that day.
- Which machines: a machine is in a group through a tag. `landing_zone.virtual_machines[].patch_group` gives it to the machines of this file, `group_b_jumps` names the jump machines of group B, and `tag_machines` is for machines the file does not list. `hotpatch_machines` are Azure Edition machines that patch without a restart. `tag_lighthouse` keeps the [console server manager](#console-server-manager-lighthouse) out: its vendor's own method updates it.
- Who hears of it: `action_group_name`, `notify_owners`, `notify_emails`, and one alert rule each for a failed run (`alert_failed_name`), a missing important update (`alert_missing_name`, after `missing_critical_days`) and a machine without a group (`alert_untagged_name`). `workbook_name` is the report.

**Read today by:** no script.

```yaml
landing_zone:
  update_management:
    management_group: mg-iic-root
    subscription: sub-iic-management
    resource_group: rg-iic-updates-01
    location: eastus
    time_zone: UTC
    start_time: "02:00"
    duration: "03:55"
    reboot_setting: IfRequired
    maintenance_configurations:
      - name: mc-iic-win-a-01
        os: Windows
        patch_group: A
        recur_every: Month Second Sunday
        first_run_date: "2030-01-13"
      - name: mc-iic-win-b-01
        os: Windows
        patch_group: B
        recur_every: Month Third Sunday
        first_run_date: "2030-01-20"
    action_group_name: ag-iic-updates-01
    notify_emails: [operations@example.com]
    missing_critical_days: 14
```

### Defender for Cloud

`landing_zone.defender`

**What it is.** Microsoft Defender for Cloud on every subscription of the tenant. The settings for the one subscription of an Azure Local instance are `security.defender_for_cloud` in the file of the instance.

**Keys.** `management_group` and `excluded_management_groups` say where the policies apply. `assignments_enabled: true` switches Defender on through policy; `false` means that you set the plan on each subscription. `servers_sub_plan` is the plan for machines (`P1` or `P2`), which costs money per machine. `servers_exclusion_policy` and `exclude_lighthouse` keep machines out that cannot run the agent. `export_enabled`, with `export_resource_group` and `location`, sends the findings to the workspace: the one of `landing_zone.log_analytics`, or the one that `workspace` names (`name`, `resource_group` and `subscription`, new in 5.6.50) when the security data goes to a workspace of its own. `contact_emails` are the people Microsoft writes to.

**Read today by:** no script.

```yaml
landing_zone:
  defender:
    management_group: mg-iic-root
    location: eastus
    assignments_enabled: false
    servers_sub_plan: P2
    servers_exclusion_policy: true
    exclude_lighthouse: true
    export_enabled: false
    workspace:
      name: log-iic-security-01
      subscription: sub-iic-management
      resource_group: rg-iic-monitoring-01
    contact_emails: [security@example.com]
```

### Backup

`landing_zone.backup`

**What it is.** Azure Backup of the Azure machines of the tenant, one entry per Recovery Services vault. The backup of an Azure Local instance and its workloads is `operations.backup`.

**Keys.** `protects` says which machines: `domain_controllers` (each entry of `landing_zone.virtual_machines` with `backup: true`) or `lighthouse` (the console server manager). `vault`, `subscription` and `resource_group` say where. `policy`, `policy_type` (`Enhanced`, which Trusted Launch machines need), `schedule` and `retention_days` are the policy.

**Read today by:** no script.

```yaml
landing_zone:
  backup:
    - protects: [domain_controllers]
      subscription: sub-iic-management
      resource_group: rg-iic-backup-01
      vault: rsv-iic-mgmt-01
      policy: bkpol-iic-vm-01
      policy_type: Enhanced
      schedule: Daily
      retention_days: 30
```

### Monitoring

`landing_zone.monitoring` and `landing_zone.log_analytics`

**What it is.** The log workspace of the tenant and the rules that say what the Azure machines send to it. The monitoring of an Azure Local instance is `operations.monitoring`.

**Keys.** `log_analytics` has the `name` of the workspace and, new, its `subscription` and `resource_group`. `monitoring.data_collection_rules` lists the rules: `kind: vm` collects the events and logs of the machines themselves, `kind: syslog` what switches, firewalls and BMCs send to a collector.

**Read today by:** no script.

```yaml
landing_zone:
  log_analytics:
    name: log-iic-mgmt-01
    subscription: sub-iic-management
    resource_group: rg-iic-monitoring-01
    retained: true
  monitoring:
    data_collection_rules:
      - name: dcr-iic-vm-01
        kind: vm
      - name: dcr-iic-syslog-01
        kind: syslog
```

## Platform

### Key vaults

`key_vaults`

**What it is.** The vaults that hold the secrets of the file. Every vault that a `keyvault://` reference names must be in this list.

**Keys added.** `public_network_access` (`Enabled` or `Disabled`) and the markers `build` and `retained`. A vault with public access disabled needs a [private endpoint](#private-endpoints) that the host of the toolkit can reach.

**Read today by:** the validator and every script that resolves a secret read `name`, `subscription_id` and `resource_group`. The keys above are not read.

```yaml
key_vaults:
  - name: kv-iic-mgmt-01
    subscription_id: 00000000-0000-0000-0000-000000000000
    resource_group: rg-iic-management-01
    public_network_access: Disabled
    retained: true
```

### Container registries

`landing_zone.container_registries`

**What it is.** Azure Container Registry: your own store for container images, for pipeline runners that run in containers or for workloads on AKS.

**Keys.** `name` (5 to 50 letters and digits, unique in Azure), `subscription`, `resource_group`, `sku` and `public_network_access`. A private endpoint needs the SKU `Premium`.

**Read today by:** no script.

```yaml
landing_zone:
  container_registries:
    - name: criicmgmt01
      subscription: sub-iic-management
      resource_group: rg-iic-devops-01
      sku: Premium
      public_network_access: Disabled
```

### Pipeline runners and state

`devops.runners` and `devops.state`

**What it is.** The machines that run your pipelines inside your own network, and the storage account in which Terraform keeps its state.

**Keys added.** On a runner: `platform`, when it serves another CI/CD platform than `devops.platform`; `admin_password`, the secret reference of a Linux runner (a Windows runner has `windows_admin_password_secret`); `computer_name_prefix`, for a scale set; `build` and `reason`. On the state account: `retained`.

**Read today by:** the scripts of `01-cicd-infra` read `devops`, but not the keys above. They do not look at `build`: leave a runner out of the file to skip it.

```yaml
devops:
  runners:
    - name: vm-iic-runner-01
      os_type: linux
      platform: gitlab
      admin_password: keyvault://kv-iic-mgmt-01/runner-admin-password
      build: false
      reason: The subnet of the runners does not exist yet
  state:
    retained: true
```

### Inputs

`landing_zone.inputs`

**What it is.** The list of values that the file leaves open on purpose. A public address of a customer, or a range that is only known on the day of the change, does not have to be in a file that many people read. The file then names the value, and the operator or the pipeline supplies it when the automation runs.

**Keys.** `name` is the name that other keys use (`public_address_input`, `source_input`, `internet_prefix_inputs`) and that the pipeline variable would have. `description` says what it is, `format` what it looks like (`string`, `ipv4`, `cidr_list`, `string_list`, `secret`), and `referenced_by` lists the paths that use it, so that an unused one is found.

**Read today by:** no script. Automation of your own has to fill the values in.

```yaml
landing_zone:
  inputs:
    - name: IIC_SITE01_PUBLIC_IP
      description: Public address of the firewall of site 01
      format: ipv4
      referenced_by: ["landing_zone.connectivity.vpn_gateway.site_to_site[0].public_address_input"]
```

## The files next to infrastructure.yml

A repository that holds an environment often has more settings files than `infrastructure.yml`: other platforms than Azure Local, the tooling of the operators, the plan of a scenario. Their keys are registered under `tools.environment_files` in the registry, one group per kind of file, so that a name means the same thing everywhere and is not invented twice. They are **not** keys of `infrastructure.yml` and have no schema or template. A fact that `infrastructure.yml` already has keeps its key there and is not registered again.

| Group | File | What it is for |
| --- | --- | --- |
| `descriptor` | `scenario.yml` | One deployment scenario: its code and name, its status, which automation runs it (`automation.*`), and the files it uses. |
| `hyperv_infrastructure` | `infrastructure-hyperv.yml` | A Windows Server Hyper-V failover cluster next to Azure Local, with its management: hosts, networks, storage, System Center Virtual Machine Manager (`scvmm`, manages Hyper-V), System Center Operations Manager (`scom`, monitoring), Windows Admin Center (`wac`), and the hardware manager of the server vendor (`dell_ome`, OpenManage Enterprise, is one product). `idrac` in a name is the BMC of a Dell server. |
| `hyperv_track` | `tracks/<track>.yml` | A variant of that cluster: what differs from the file above (cluster name, adapters, uplink). |
| `system_center_desired_state` | `<product>-desired-state.yml` | What must exist in a System Center product, one entry per object, with who approved it and how to undo it. |
| `azure_foundation` | `foundation.yml` | A hub and spoke network in the layout of an older automation. For a new design use the `landing_zone` keys on this page. |
| `jump_servers` | `jump-servers.yml` | The tools that go on each jump machine: profiles, package versions, shortcuts. |
| `shared_tenant` | `tenant.yml` | The tenant and subscriptions that several scenarios share. For a new design use `tenant`, `azure` and `landing_zone.subscriptions`. |
| `scenario_template` | `_template/*.yml` | The empty files that a new scenario starts from. |
| `earlier_variables` | the layout before schema 5 | Keys of the old layout that have no key in `infrastructure.yml`. Every other old key is in [`MIGRATION.md`](MIGRATION.md). |

**Read today by:** no script of the toolkit. Use the names if you keep such files; a file with other names keeps working for whatever reads it now.

For example, a jump machine file:

```text
profiles:
  operators:
    bundle_overrides:
      add: [network-tools]
    shortcuts:
      - name: Azure portal
        kind: web
        url: https://portal.azure.com
targets:
  - hostname: iic-jump-01
    profile_ref: operators
```

## The own settings of the tools

The tools around Azure Local (ZTP, Sonar, Trailwright, Surveyor, Loadtools, Beacon, Ranger, Draftsman, S2D Cartographer, Copilot) read facts of the environment from `infrastructure.yml`: the `used_by` of a key says which, and each tool has a template with only its keys. They also have settings that say nothing about the environment: a command parameter, an environment variable, a field in an event file. Those are in the registry too, under `tools.<tool>`, so that every name has one meaning and one place. What each tool has, and where, is in [The own settings of a tool](infrastructure-file.md#the-own-settings-of-a-tool). The exact names are in [`tool-mappings/`](../tool-mappings/README.md), one file per tool.

You need them only when you run that tool. The words in their names:

| Name in the registry | What it is |
| --- | --- |
| `parameters` | What you type behind a command: `-InfrastructureFile`, `-Stage`. |
| `config_keys` | A key in the tool's own configuration file. |
| `env_vars` | An environment variable the tool looks at. |
| `pipeline_inputs`, `pipeline_variables` | What an example pipeline of the tool asks for. |
| `handoff_fields` | A field in the file that one tool writes and the next one reads. |
| `event_fields`, `state_fields` | A field in the progress or state file of a tool. You read these, you never set them. |
| `secret_names` | The name of a secret, never its value. |
