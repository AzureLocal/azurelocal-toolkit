#Requires -Version 7.0
<#
.SYNOPSIS
    Writes the variable files of the Terraform and Ansible code from infrastructure.yml.

.DESCRIPTION
    The Terraform code (src/terraform) and the Ansible roles (src/ansible) are an alternative route to tasks the PowerShell scripts
    do. They need many of the same facts: names, addresses, subscriptions. Those facts are keys of infrastructure.yml, so the
    code does not define them a second time. This script reads the file and writes the variable files the code reads:

        <OutputDirectory>/terraform/azure-local/terraform.tfvars.json   and backend.hcl
        <OutputDirectory>/terraform/azure-local-cluster/terraform.tfvars.json   and backend.hcl
        <OutputDirectory>/terraform/backend/terraform.tfvars.json
        <OutputDirectory>/terraform/cicd-infra/terraform.tfvars.json    and backend.hcl
        <OutputDirectory>/ansible/inventory/hosts.yml
        <OutputDirectory>/ansible/inventory/cicd-runners.yml           (when the file has devops.runners)
        <OutputDirectory>/ansible/inventory/group_vars/all.yml
        <OutputDirectory>/ansible/inventory/host_vars/<host>.yml        (the virtual machines of hosts.yml)

    The mapping lives in the registry (config/variables/schema/master-registry.yaml): every Terraform variable
    (tools.terraform.variables, tools.cicd_infra.terraform_variables) and every Ansible variable (tools.ansible.variables) has
    class, source, infrastructure_key, form and target. The script reads those entries; it has no name or value of its own.
    class a: the same fact as the key named in infrastructure_key. b: a real choice with no key yet (proposed_key says which).
    c: a setting of the code itself, with its default in the registry; the script writes it only to group_vars and the
    inventories. d: belongs to a feature that is out of scope. source secret or runtime: never written, see below. form: how the
    value is shaped (-ListForm). target: group_vars, host_vars (a key below nodes[] or landing_zone.virtual_machines[], per host),
    inventory (the connection settings of the Windows groups), inventory_host (ansible_host, per host), cicd_inventory (a key
    below devops.runners[], per runner group of cicd-runners.yml) or none.
    In the Terraform files a key the file leaves out gets the registry default of that key (when the object that holds the key is in
    the file), so the default lives in the registry and the Terraform variable has none. group_vars keeps what the file says.

    A secret is never resolved and never written. A variable whose source is secret or runtime is left out, and the file says how
    the code gets it: a comment in a YAML file, not-written.txt next to a JSON file (an environment variable at run time). A value
    that looks like a secret reference (keyvault://, env://, file://, command://) stops the run with exit code 2.

    The cicd-infra environment is built by ConvertTo-AzlRunnerTerraformVariable (scripts/common/cicd-infra), the function task 06
    uses, so the two cannot differ. The registry entries of that environment name the keys it reads.

    Idempotent. A file whose content is already right is reported as Unchanged. Nothing is deleted. -WhatIf writes nothing.
    The files hold subscription IDs and names: keep OutputDirectory out of git (a warning says so when it is inside a repository).

    Keys read (the keys the registry entries name; print them with -ListKey): azure.*, tags, site.code, key_vaults[], cluster.key_vault.name,
    cluster.key_vault.soft_delete_retention_days, scenario.environment_class, landing_zone.* (management_groups[], subscriptions[], resource_groups[], networks[], connectivity, virtual_machines[]),
    operations.monitoring.*, operations.notifications.emails, security.defender_for_cloud.security_contact_email, devops.*,
    identity.active_directory.*, networking.management.*, networking.ntp_servers, networking.outbound.*, scenario.outbound_path,
    cluster.name, nodes[].name, nodes[].network_adapters[].ip_address or nodes[].management.ip_address, landing_zone.virtual_machines[] (name, hostname, role, private_ip, os,
    deploy_target, dc_promotion, dsrm_password: the machines of the Ansible inventory), devops.runners[] (name, os_type, count,
    private_ips, admin_username and the settings of each runner), scenario.cloud.

    Exit codes: 0 every file is written, unchanged or planned under -WhatIf, or there was nothing to write; 1 a precondition failed
    (the registry or a module cannot be read, a file cannot be written); 2 a value in the file is missing or not usable, or the
    file names a secret where a value is needed. Nothing is written when the exit code is 2.

.PARAMETER InfrastructureFile
    The master infrastructure.yml (schema 5). It is read without validation: only the keys of the registry entries are used.

.PARAMETER OutputDirectory
    Where the files go. Created when missing.

.PARAMETER Target
    What to write: AzureLocal (the azure-local Terraform environment), AzureLocalCluster (the azure-local-cluster Terraform
    environment: the Azure Local instance, logical networks and VM images with Azure Verified Modules; its section is
    networking.intents), Backend (the state bootstrap), CicdInfra (the cicd-infra environment) and Ansible.
    Default: all five. A target whose section is not in the file (landing_zone, networking.intents, devops.state,
    devops) is skipped when you did not name it, and is an error (exit 2) when you did.

.PARAMETER RegistryPath
    The registry. Default: config/variables/schema/master-registry.yaml of this repository.

.PARAMETER Registry
    The result of Get-RegistryVariable, to avoid reading the registry again (tests).

.PARAMETER LogPath
    Optional. Also append the progress lines to this file.

.PARAMETER ListForm
    Print the names of the forms the script can apply, then stop.

.PARAMETER ListKey
    Print every key of infrastructure.yml the registry entries name, then stop.

.EXAMPLE
    ./New-IacVariableFiles.ps1 -InfrastructureFile ./infrastructure.yml -OutputDirectory D:\work\iac -WhatIf

    Shows which files would be written.

.EXAMPLE
    ./New-IacVariableFiles.ps1 -InfrastructureFile ./infrastructure.yml -OutputDirectory D:\work\iac -Target Ansible

    Writes hosts.yml, cicd-runners.yml, group_vars/all.yml and host_vars/<host>.yml only.
#>
[CmdletBinding(SupportsShouldProcess)]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Every form is a scriptblock called with the same three arguments (entry, file, context); most forms use some of them.')]
param(
    [string]$InfrastructureFile,
    [string]$OutputDirectory,
    [ValidateSet('AzureLocal', 'AzureLocalCluster', 'Backend', 'CicdInfra', 'Ansible')][string[]]$Target,
    [string]$RegistryPath,
    [object[]]$Registry,
    [string]$LogPath,
    [switch]$ListForm,
    [switch]$ListKey
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$logFile = $LogPath

$repoRoot = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..', '..'))
if (-not $RegistryPath) { $RegistryPath = Join-Path $PSScriptRoot '..\schema\master-registry.yaml' }

function Write-Line([string]$Text) {
    Write-Information -MessageData $Text -InformationAction Continue
    if ($logFile) { Add-Content -LiteralPath $logFile -Value ('[{0:yyyy-MM-dd HH:mm:ss}] {1}' -f (Get-Date), $Text) -WhatIf:$false }
}
function Exit-InputProblem([string[]]$Message) { foreach ($m in $Message) { Write-Error $m -ErrorAction Continue }; exit 2 }
function Exit-Failed([string]$Message) { Write-Error $Message -ErrorAction Continue; exit 1 }

# ---------------------------------------------------------------------------------------------------------------------
# Reading a key. A key is a dotted path. A segment may carry a selector: name[] (every item), name[role=hub] (the items whose
# role is hub), name[0] (the first item). The result is every node the path reaches.
# ---------------------------------------------------------------------------------------------------------------------
function Resolve-IacKey {
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Infrastructure, [Parameter(Mandatory)][string]$Key)
    $nodes = @(, $Infrastructure)
    foreach ($segment in ($Key -split '\.')) {
        if ($segment -notmatch '^([A-Za-z0-9_]+)(\[(.*)\])?$') { throw "The key '$Key' has a segment that is not usable: '$segment'." }
        $name = $Matches[1]; $hasSelector = [bool]$Matches[2]; $selector = $Matches[3]
        $next = [System.Collections.Generic.List[object]]::new()
        foreach ($node in $nodes) {
            if ($node -isnot [System.Collections.IDictionary] -or -not $node.Contains($name) -or $null -eq $node[$name]) { continue }
            $value = $node[$name]
            if (-not $hasSelector) { $next.Add($value); continue }
            if ($value -isnot [System.Collections.IList]) { continue }
            if ($selector -eq '') { foreach ($item in $value) { $next.Add($item) } }
            elseif ($selector -match '^\d+$') { if ([int]$selector -lt $value.Count) { $next.Add($value[[int]$selector]) } }
            elseif ($selector -match '^([A-Za-z0-9_]+)=(.*)$') {
                $field = $Matches[1]; $wanted = $Matches[2]
                foreach ($item in $value) { if ($item -is [System.Collections.IDictionary] -and $item.Contains($field) -and [string]$item[$field] -eq $wanted) { $next.Add($item) } }
            }
            else { throw "The key '$Key' has a selector that is not usable: '[$selector]'." }
        }
        $nodes = $next.ToArray()
        if ($nodes.Count -eq 0) { return [pscustomobject]@{ Found = $false; Values = @() } }
    }
    [pscustomobject]@{ Found = $true; Values = $nodes }
}

function Get-IacText($Value) { if ($null -eq $Value) { '' } else { ([string]$Value).Trim() } }
function Test-Empty($Value) { $null -eq $Value -or ($Value -is [string] -and $Value.Trim() -eq '') -or ($Value -is [System.Collections.IList] -and $Value.Count -eq 0) }

# One value of a key: the node when the key reaches one, the list of nodes when it reaches several.
function Get-KeyValue {
    param($Infrastructure, [string]$Key)
    $r = Resolve-IacKey -Infrastructure $Infrastructure -Key $Key
    if (-not $r.Found) { return [pscustomobject]@{ Found = $false; Value = $null } }
    if ($r.Values.Count -eq 1) { return [pscustomobject]@{ Found = $true; Value = $r.Values[0] } }
    [pscustomobject]@{ Found = $true; Value = @($r.Values) }
}

# The registry default of a key of infrastructure.yml (selectors dropped: landing_zone.networks[role=hub].x is landing_zone.networks[].x).
function Get-IacKeyDefault([string]$Key) {
    $path = ($Key -replace '\[[^\]]*\]', '[]') -replace '\[\]$', ''
    $r = if ($script:KeyRecords -and $script:KeyRecords.ContainsKey($path)) { $script:KeyRecords[$path] } else { $null }
    if ($r -and $r.HasDefault -and $null -ne $r.Default) { return [pscustomobject]@{ Found = $true; Value = $r.Default } }
    [pscustomobject]@{ Found = $false; Value = $null }
}

# A key the file leaves out takes its registry default, so the default lives in the registry and not in the Terraform code. Only when
# the object that holds the key is in the file (no VPN gateway section: no VPN default either).
function Get-KeyValueOrDefault {
    param($Infrastructure, [string]$Key, [switch]$AnyParent)
    $v = Get-KeyValue $Infrastructure $Key
    if ($v.Found -and -not (Test-Empty $v.Value)) { return $v }
    $parent = $Key.Substring(0, [Math]::Max(0, $Key.LastIndexOf('.')))
    if (-not $AnyParent -and $parent -and -not (Resolve-IacKey -Infrastructure $Infrastructure -Key $parent).Found) { return $v }
    $d = Get-IacKeyDefault $Key
    if ($d.Found) { return $d }
    $v
}

# One item of a list as an object: the fields the attribute entries of $Entry name (the last segment of each key), each shaped by the
# attribute's form when it has one, and the registry default of the key when the item leaves the field out.
function ConvertTo-IacItem {
    param($Entry, [System.Collections.IDictionary]$Item, [string]$Where, $Ctx)
    $out = [ordered]@{}
    foreach ($a in @($Ctx.Attributes[$Entry.Name])) {
        if (-not $a.Keys.Count -or $a.Source -in 'tool', 'secret', 'runtime') { continue }
        $field = ($a.Keys[0] -split '\.')[-1] -replace '\[[^\]]*\]', ''
        if ($a.Form) {
            if (-not $script:Forms.Contains($a.Form)) { $Ctx.Errors.Add("$($a.Name): the form '$($a.Form)' is not known to this script."); continue }
            $r = & $script:Forms[$a.Form] ([pscustomobject]@{ Name = $a.Name; Keys = @($field) }) $Item $Ctx
        }
        else { $r = Get-KeyValue $Item $field }
        if (-not $r.Found -or ((Test-Empty $r.Value) -and $r.Value -isnot [bool])) { $r = Get-IacKeyDefault $a.Keys[0] }
        if (-not $r.Found -or ((Test-Empty $r.Value) -and $r.Value -isnot [bool])) {
            if ($a.Required -eq 'Y') { $Ctx.Errors.Add("$Where.$field is missing ($($a.Name) of $($Entry.Name)).") }
            continue
        }
        $out[($a.Name -split '\.')[-1]] = $r.Value
    }
    $out
}

# ---------------------------------------------------------------------------------------------------------------------
# Forms: how a value is shaped when it is not a plain copy. Each returns Found and Value. The names are in the registry.
# ---------------------------------------------------------------------------------------------------------------------
$script:Forms = [ordered]@{
    # The file names the operating system of a machine as a choice (windows_server_2022, windows_server_2025, ubuntu_2404).
    # Terraform takes the Windows Server image SKU that Microsoft publishes for that choice; a machine that is not Windows gives no value.
    windows_image_sku   = { param($Entry, $Infra, $Ctx) $v = Get-KeyValue $Infra $Entry.Keys[0]; $sku = @{ windows_server_2022 = '2022-datacenter-azure-edition'; windows_server_2025 = '2025-datacenter-azure-edition' }; $name = if ($v.Found) { ([string]$v.Value).Trim().ToLowerInvariant() } else { '' }; if ($sku.ContainsKey($name)) { [pscustomobject]@{ Found = $true; Value = $sku[$name] } } else { [pscustomobject]@{ Found = $false; Value = $null } } }
    lowercase           = { param($Entry, $Infra, $Ctx) $v = Get-KeyValue $Infra $Entry.Keys[0]; if (-not $v.Found -or (Test-Empty $v.Value)) { return [pscustomobject]@{ Found = $false; Value = $null } }; [pscustomobject]@{ Found = $true; Value = ([string]$v.Value).ToLowerInvariant() } }
    present             = { param($Entry, $Infra, $Ctx) $v = Get-KeyValue $Infra $Entry.Keys[0]; [pscustomobject]@{ Found = $true; Value = [bool]($v.Found -and -not (Test-Empty $v.Value)) } }
    first_present       = { param($Entry, $Infra, $Ctx) foreach ($k in $Entry.Keys) { $v = Get-KeyValue $Infra $k; if ($v.Found -and -not (Test-Empty $v.Value)) { return [pscustomobject]@{ Found = $true; Value = $v.Value } } }; [pscustomobject]@{ Found = $false; Value = $null } }
    union_unique        = {
        param($Entry, $Infra, $Ctx)
        $all = [System.Collections.Generic.List[string]]::new()
        foreach ($k in $Entry.Keys) { $v = Get-KeyValue $Infra $k; if ($v.Found) { foreach ($x in @($v.Value)) { $t = Get-IacText $x; if ($t -and -not $all.Contains($t)) { $all.Add($t) } } } }
        [pscustomobject]@{ Found = ($all.Count -gt 0); Value = $all.ToArray() }
    }
    names_map           = {
        param($Entry, $Infra, $Ctx)
        $v = Get-KeyValue $Infra $Entry.Keys[0]
        if (-not $v.Found) { return [pscustomobject]@{ Found = $false; Value = $null } }
        $map = [ordered]@{}
        foreach ($n in @($v.Value)) { $t = Get-IacText $n; if ($t) { $map[$t] = $t } }
        [pscustomobject]@{ Found = ($map.Count -gt 0); Value = $map }
    }
    subnets_map         = {
        param($Entry, $Infra, $Ctx)
        $v = Get-KeyValue $Infra $Entry.Keys[0]
        if (-not $v.Found) { return [pscustomobject]@{ Found = $false; Value = $null } }
        $map = [ordered]@{}
        foreach ($s in @($v.Value)) {
            if ($s -isnot [System.Collections.IDictionary]) { continue }
            $name = Get-IacText $s['name']; $prefix = Get-IacText $s['prefix']
            if (-not $name -or -not $prefix) { $Ctx.Errors.Add("$($Entry.Name): a subnet of $($Entry.Keys[0]) has no name or no prefix."); continue }
            # Azure fixes these two names: the Terraform networking module looks the subnets up by the keys gateway and bastion.
            $key = switch ($name) { 'GatewaySubnet' { 'gateway' } 'AzureBastionSubnet' { 'bastion' } default { $name } }
            $map[$key] = [ordered]@{ name = $name; address_prefix = $prefix }
        }
        [pscustomobject]@{ Found = ($map.Count -gt 0); Value = $map }
    }
    # landing_zone.network_security_groups[] as the Terraform variable nsgs: the module takes ONE value in each address and port field of a rule
    # (source_address_prefix, source_port_range, destination_address_prefix, destination_port_range), the file takes lists. A list with more than one value is an error.
    nsgs                = {
        param($Entry, $Infra, $Ctx)
        $v = Get-KeyValue $Infra $Entry.Keys[0]
        if (-not $v.Found) { return [pscustomobject]@{ Found = $false; Value = $null } }
        $out = [System.Collections.Generic.List[object]]::new()
        $gi = -1
        foreach ($group in @($v.Value)) {
            $gi++
            if ($group -isnot [System.Collections.IDictionary]) { continue }
            $rules = [System.Collections.Generic.List[object]]::new()
            $ri = -1
            $rawRules = if ($group.Contains('rules')) { $group['rules'] } else { $null }
            foreach ($rule in @($rawRules)) {
                $ri++
                if ($rule -isnot [System.Collections.IDictionary]) { continue }
                $one = [ordered]@{}
                foreach ($pair in @(@('source_address_prefixes', 'source_address_prefix', '*'), @('source_port_ranges', 'source_port_range', '*'), @('destination_address_prefixes', 'destination_address_prefix', '*'), @('destination_port_ranges', 'destination_port_range', ''))) {
                    $list = @(if ($rule.Contains($pair[0])) { @($rule[$pair[0]]) | Where-Object { $null -ne $_ -and "$_" -ne '' } | ForEach-Object { [string]$_ } })
                    if ($list.Count -gt 1) { $Ctx.Errors.Add("landing_zone.network_security_groups[$gi].rules[$ri].$($pair[0]) lists $($list.Count) values. The Terraform module takes one: split the rule, or use New-LandingZoneNsg.ps1."); continue }
                    $one[$pair[1]] = if ($list.Count -eq 1) { $list[0] } else { $pair[2] }
                }
                if (-not $one['destination_port_range']) { $Ctx.Errors.Add("landing_zone.network_security_groups[$gi].rules[$ri].destination_port_ranges is missing."); continue }
                $protocol = Get-IacText $(if ($rule.Contains('protocol')) { $rule['protocol'] })
                $rules.Add([ordered]@{
                        name = Get-IacText $rule['name']; priority = [int]$rule['priority']; direction = Get-IacText $rule['direction']; access = Get-IacText $rule['access']
                        protocol = $(if ($protocol) { $protocol } else { '*' })
                        source_address_prefix = $one['source_address_prefix']; destination_port_range = $one['destination_port_range']
                        source_port_range = $one['source_port_range']; destination_address_prefix = $one['destination_address_prefix']
                    })
            }
            $out.Add([ordered]@{ name = Get-IacText $group['name']; rules = $rules.ToArray() })
        }
        [pscustomobject]@{ Found = ($out.Count -gt 0); Value = $out.ToArray() }
    }
    nsg_subnet_map      = {
        param($Entry, $Infra, $Ctx)
        $v = Get-KeyValue $Infra 'landing_zone.networks[role=hub].subnets[]'
        $map = [ordered]@{}
        if ($v.Found) {
            foreach ($s in @($v.Value)) {
                if ($s -isnot [System.Collections.IDictionary]) { continue }
                $nsg = Get-IacText $(if ($s.Contains('network_security_group')) { $s['network_security_group'] }); if (-not $nsg) { continue }
                $name = Get-IacText $s['name']
                $key = switch ($name) { 'GatewaySubnet' { 'gateway' } 'AzureBastionSubnet' { 'bastion' } default { $name } }
                $map[$key] = $nsg
            }
        }
        [pscustomobject]@{ Found = ($map.Count -gt 0); Value = $map }
    }
    managed_identities_map = {
        param($Entry, $Infra, $Ctx)
        $v = Get-KeyValue $Infra 'azure.automation_identity'
        if (-not $v.Found -or $v.Value -isnot [System.Collections.IDictionary]) { return [pscustomobject]@{ Found = $false; Value = $null } }
        $id = $v.Value
        if ((Get-IacText $id['type']) -ne 'managed_identity') { return [pscustomobject]@{ Found = $false; Value = $null } }
        $name = Get-IacText $id['name']; $group = Get-IacText $(if ($id.Contains('resource_group')) { $id['resource_group'] })
        if (-not $name -or -not $group) { return [pscustomobject]@{ Found = $false; Value = $null } }
        [pscustomobject]@{ Found = $true; Value = [ordered]@{ $name = [ordered]@{ name = $name; resource_group = $group } } }
    }
    management_vms_map  = {
        param($Entry, $Infra, $Ctx)
        $v = Get-KeyValue $Infra $Entry.Keys[0]
        if (-not $v.Found) { return [pscustomobject]@{ Found = $false; Value = $null } }
        $map = [ordered]@{}
        $index = -1
        foreach ($vm in @($v.Value)) {
            $index++
            if ($vm -isnot [System.Collections.IDictionary]) { continue }
            if ((Get-IacText $(if ($vm.Contains('deploy_target')) { $vm['deploy_target'] })) -ne 'azure') { continue }
            $map[(Get-IacText $vm['name'])] = ConvertTo-IacItem -Entry $Entry -Item $vm -Where "$($Entry.Keys[0] -replace '\[\]$', '')[$index]" -Ctx $Ctx
        }
        [pscustomobject]@{ Found = ($map.Count -gt 0); Value = $map }
    }
    # A list of objects (landing_zone.management_groups[], landing_zone.subscriptions[], ...): each item with the fields the attribute entries name.
    object_list         = {
        param($Entry, $Infra, $Ctx)
        $v = Get-KeyValue $Infra $Entry.Keys[0]
        if (-not $v.Found) { return [pscustomobject]@{ Found = $false; Value = $null } }
        $out = [System.Collections.Generic.List[object]]::new()
        $index = -1
        foreach ($item in @($v.Value)) {
            $index++
            if ($item -isnot [System.Collections.IDictionary]) { continue }
            $out.Add((ConvertTo-IacItem -Entry $Entry -Item $item -Where "$($Entry.Keys[0] -replace '\[\]$', '')[$index]" -Ctx $Ctx))
        }
        [pscustomobject]@{ Found = $true; Value = $out.ToArray() }
    }
    # The same as a map keyed by the name of each item (landing_zone.policy.assignments[], devops.runner_access.additional_role_assignments[]).
    object_map          = {
        param($Entry, $Infra, $Ctx)
        $v = Get-KeyValue $Infra $Entry.Keys[0]
        if (-not $v.Found) { return [pscustomobject]@{ Found = $false; Value = $null } }
        $map = [ordered]@{}
        $index = -1
        foreach ($item in @($v.Value)) {
            $index++
            if ($item -isnot [System.Collections.IDictionary]) { continue }
            $name = Get-IacText $(if ($item.Contains('name')) { $item['name'] })
            if (-not $name) { $Ctx.Errors.Add("$($Entry.Keys[0] -replace '\[\]$', '')[$index] has no name ($($Entry.Name)).") ; continue }
            if ($map.Contains($name)) { $Ctx.Errors.Add("$($Entry.Keys[0] -replace '\[\]$', '')[$index]: the name '$name' is listed twice ($($Entry.Name)).") ; continue }
            $map[$name] = ConvertTo-IacItem -Entry $Entry -Item $item -Where "$($Entry.Keys[0] -replace '\[\]$', '')[$index]" -Ctx $Ctx
        }
        [pscustomobject]@{ Found = $true; Value = $map }
    }
    domain_join_username = {
        param($Entry, $Infra, $Ctx)
        $account = Get-KeyValue $Infra $Entry.Keys[0]; $lcm = Get-KeyValue $Infra $Entry.Keys[1]; $netbios = Get-KeyValue $Infra $Entry.Keys[2]
        $user = if ($account.Found -and -not (Test-Empty $account.Value)) { Get-IacText $account.Value } elseif ($lcm.Found) { Get-IacText $lcm.Value } else { '' }
        if (-not $user) { return [pscustomobject]@{ Found = $false; Value = $null } }
        $domain = if ($netbios.Found) { Get-IacText $netbios.Value } else { '' }
        [pscustomobject]@{ Found = $true; Value = $(if ($domain -and $user -notmatch '[\\@]') { "$domain\$user" } else { $user }) }
    }
    proxy_url           = {
        param($Entry, $Infra, $Ctx)
        $path = Get-KeyValue $Infra 'scenario.outbound_path'
        $url = Get-KeyValue $Infra 'networking.outbound.proxy.url'
        $use = $path.Found -and ((Get-IacText $path.Value) -in 'proxy', 'proxy_arc_gateway') -and $url.Found
        [pscustomobject]@{ Found = $true; Value = $(if ($use) { Get-IacText $url.Value } else { '' }) }
    }
    arc_gateway_id      = { param($Entry, $Infra, $Ctx) [pscustomobject]@{ Found = $true; Value = [string](Get-AzlArcGateway -Infrastructure $Infra).Id } }
    scm_url             = { param($Entry, $Infra, $Ctx) try { [pscustomobject]@{ Found = $true; Value = [string](ConvertTo-AzlCicdSetting -Infrastructure $Infra).ScmUrl } } catch { [pscustomobject]@{ Found = $false; Value = $null } } }
    keyvault_vault      = { param($Entry, $Infra, $Ctx) $v = Get-KeyValue $Infra $Entry.Keys[0]; if ($v.Found -and (Get-IacText $v.Value) -match '^keyvault://([^/]+)/') { [pscustomobject]@{ Found = $true; Value = $Matches[1] } } else { [pscustomobject]@{ Found = $false; Value = $null } } }
    keyvault_secret     = { param($Entry, $Infra, $Ctx) $v = Get-KeyValue $Infra $Entry.Keys[0]; if ($v.Found -and (Get-IacText $v.Value) -match '^keyvault://[^/]+/(.+)$') { [pscustomobject]@{ Found = $true; Value = $Matches[1] } } else { [pscustomobject]@{ Found = $false; Value = $null } } }
    cicd_runners        = { param($Entry, $Infra, $Ctx) [pscustomobject]@{ Found = $false; Value = $null } }   # built as a whole by ConvertTo-AzlRunnerTerraformVariable
    # A number of the file as a switch: true when it is greater than 0 (devops.runners[].data_disk_gb: a data disk to initialise).
    greater_than_zero   = { param($Entry, $Infra, $Ctx) $v = Get-KeyValue $Infra $Entry.Keys[0]; $n = 0; $ok = $v.Found -and [int]::TryParse([string]$v.Value, [ref]$n); [pscustomobject]@{ Found = $true; Value = [bool]($ok -and $n -gt 0) } }
    cluster_subnet_mask = {
        param($Entry, $Infra, $Ctx)
        $v = Get-KeyValue $Infra $Entry.Keys[0]
        if (-not $v.Found) { return [pscustomobject]@{ Found = $false; Value = $null } }
        $cidr = (Get-IacText $v.Value).Trim()
        if ($cidr -notmatch '^(?:0|[1-9][0-9]{0,2})\.(?:0|[1-9][0-9]{0,2})\.(?:0|[1-9][0-9]{0,2})\.(?:0|[1-9][0-9]{0,2})/(?:0|[1-9][0-9]?)$') {
            return [pscustomobject]@{ Found = $false; Value = $null }
        }
        $parts = $cidr.Split('/')
        if ([int] $parts[1] -gt 32) { return [pscustomobject]@{ Found = $false; Value = $null } }
        foreach ($octet in $parts[0].Split('.')) {
            if ([int] $octet -gt 255) { return [pscustomobject]@{ Found = $false; Value = $null } }
        }
        $prefix = [int] $parts[1]
        $mask = for ($i = 0; $i -lt 4; $i++) {
            $bits = [Math]::Max(0, [Math]::Min(8, $prefix - 8 * $i))
            [int] (256 - [Math]::Pow(2, 8 - $bits))
        }
        [pscustomobject]@{ Found = $true; Value = ($mask -join '.') }
    }
    cluster_intents = {
        param($Entry, $Infra, $Ctx)
        $v = Get-KeyValue $Infra $Entry.Keys[0]
        if (-not $v.Found) { return [pscustomobject]@{ Found = $false; Value = $null } }
        $result = [System.Collections.Generic.List[object]]::new()
        if ($v.Value -isnot [System.Collections.IList]) {
            $Ctx.Errors.Add("$($Entry.Name): $($Entry.Keys[0]) must be a list.")
            return [pscustomobject]@{ Found = $true; Value = @() }
        }
        $nodes = Get-KeyValue $Infra 'nodes'
        $portRdma = Get-AzlArmPortRdma -Nodes @(if ($nodes.Found) { $nodes.Value })
        for ($i = 0; $i -lt $v.Value.Count; $i++) {
            $item = $v.Value[$i]
            if ($item -isnot [System.Collections.IDictionary] -or
                -not $item.Contains('name') -or (Test-Empty $item['name']) -or
                -not $item.Contains('traffic') -or $item['traffic'] -isnot [System.Collections.IList] -or
                -not $item.Contains('adapters') -or $item['adapters'] -isnot [System.Collections.IList]) {
                $Ctx.Errors.Add("$($Entry.Name): $($Entry.Keys[0])[$i]: expected a mapping with name, traffic list and adapters list.")
                continue
            }
            $trafficTypes = [System.Collections.Generic.List[string]]::new()
            $valid = $true
            foreach ($traffic in $item['traffic']) {
                switch -CaseSensitive (Get-IacText $traffic) {
                    'management' { $trafficTypes.Add('Management') }
                    'compute'    { $trafficTypes.Add('Compute') }
                    'storage'    { $trafficTypes.Add('Storage') }
                    default {
                        $Ctx.Errors.Add("$($Entry.Name): $($Entry.Keys[0])[$i]: invalid traffic value.")
                        $valid = $false
                    }
                }
            }
            if ($trafficTypes.Count -eq 0 -or $item['adapters'].Count -eq 0) {
                $Ctx.Errors.Add("$($Entry.Name): $($Entry.Keys[0])[$i]: traffic and adapters must not be empty.")
                $valid = $false
            }
            $adapters = [System.Collections.Generic.List[string]]::new()
            foreach ($adapter in $item['adapters']) {
                if (Test-Empty $adapter) {
                    $Ctx.Errors.Add("$($Entry.Name): $($Entry.Keys[0])[$i]: adapter must not be empty.")
                    $valid = $false
                } else {
                    $adapters.Add((Get-IacText $adapter))
                }
            }
            if (-not $valid) { continue }
            # The same converter as the ARM route, so both send the same intent.
            $source = @{ name = Get-IacText $item['name']; traffic = @($trafficTypes.ToArray() | ForEach-Object { $_.ToLowerInvariant() })
                adapters = @($adapters.ToArray()); overrides = $(if ($item.Contains('overrides')) { $item['overrides'] }) }
            try { $result.Add((ConvertTo-AzlArmIntent -Intent $source -Resolve { param($name) [string]$name } -PortRdma $portRdma)) }
            catch { $Ctx.Errors.Add("$($Entry.Name): $($Entry.Keys[0])[$i]: $($_.Exception.Message)") }
        }
        [pscustomobject]@{ Found = $true; Value = @($result.ToArray()) }
    }
    cluster_storage_networks = {
        param($Entry, $Infra, $Ctx)
        $v = Get-KeyValue $Infra $Entry.Keys[0]
        if (-not $v.Found) { return [pscustomobject]@{ Found = $false; Value = $null } }
        $result = [System.Collections.Generic.List[object]]::new()
        if ($v.Value -isnot [System.Collections.IList]) {
            $Ctx.Errors.Add("$($Entry.Name): $($Entry.Keys[0]) must be a list.")
            return [pscustomobject]@{ Found = $true; Value = @() }
        }
        for ($i = 0; $i -lt $v.Value.Count; $i++) {
            $item = $v.Value[$i]
            if ($item -isnot [System.Collections.IDictionary] -or
                -not $item.Contains('name') -or (Test-Empty $item['name']) -or
                -not $item.Contains('adapter') -or (Test-Empty $item['adapter']) -or
                -not $item.Contains('vlan_id') -or (Test-Empty $item['vlan_id'])) {
                $Ctx.Errors.Add("$($Entry.Name): $($Entry.Keys[0])[$i]: expected a mapping with name, adapter and vlan_id.")
                continue
            }
            $vlanId = 0
            if (-not [int]::TryParse((Get-IacText $item['vlan_id']), [ref] $vlanId)) {
                $Ctx.Errors.Add("$($Entry.Name): $($Entry.Keys[0])[$i]: vlan_id must be an integer.")
                continue
            }
            $result.Add([ordered]@{
                name = Get-IacText $item['name']
                networkAdapterName = Get-IacText $item['adapter']
                vlanId = $vlanId
            })
        }
        [pscustomobject]@{ Found = $true; Value = @($result.ToArray()) }
    }
    cluster_switchless = {
        param($Entry, $Infra, $Ctx)
        $v = Get-KeyValue $Infra $Entry.Keys[0]
        [pscustomobject]@{
            Found = $true
            Value = ($v.Found -and ((Get-IacText $v.Value) -eq 'switchless'))
        }
    }
    # Build cluster servers from nodes and report incomplete entries.
    cluster_servers     = {
        param($Entry, $Infra, $Ctx)
        $v = Get-KeyValue $Infra $Entry.Keys[0]
        if (-not $v.Found) { return [pscustomobject]@{ Found = $false; Value = $null } }
        $out = [System.Collections.Generic.List[object]]::new()
        $index = -1
        foreach ($item in $v.Value) {
            $index++
            if ($item -isnot [System.Collections.IDictionary]) { continue }
            $name = Get-IacText $item['name']
            $arcName = if ($item.Contains('arc_machine_name')) { Get-IacText $item['arc_machine_name'] } else { '' }
            # The management port of nodes[].network_adapters, else nodes[].management: the one reader every task script uses.
            $node = Get-AzlInfrastructureNode -Infrastructure $Infra -Name (Get-IacText $item['name']) | Select-Object -First 1
            $address = if ($node) { $node.ManagementIp } else { $null }
            if ((Test-Empty $name) -or (Test-Empty $address)) {
                $Ctx.Errors.Add("nodes[$index]: the name or the management address (network_adapters[].ip_address of the port with role management, or management.ip_address) is missing ($($Entry.Name)).")
                continue
            }
            # The deployment gets the node name; the Arc machine is looked up by its own name, which differs after zero touch provisioning.
            $server = [ordered]@{ name = $name; ipv4Address = $address }
            if ($arcName) { $server.arc_machine_name = $arcName }
            $out.Add($server)
        }
        [pscustomobject]@{ Found = ($out.Count -gt 0); Value = $out.ToArray() }
    }
}

if ($ListForm) { $script:Forms.Keys; exit 0 }

# ---------------------------------------------------------------------------------------------------------------------
# The registry entries
# ---------------------------------------------------------------------------------------------------------------------
Import-Module powershell-yaml -ErrorAction Stop
Import-Module ([IO.Path]::Combine($repoRoot, 'config', 'variables', 'scripts', 'VariableRegistry.psm1')) -Force
try {
    if (-not $Registry) { $Registry = @(Get-RegistryVariable -Path $RegistryPath) }
}
catch { Exit-Failed "Cannot read the registry $RegistryPath : $($_.Exception.Message)" }

$byPath = @{}
foreach ($r in $Registry) { $byPath[$r.Path] = $r }
$script:KeyRecords = $byPath
# tfvars only: a key the file leaves out takes its registry default (Get-KeyValueOrDefault). group_vars keeps what the file says.
$script:UseKeyDefault = $false
$entries = [System.Collections.Generic.List[object]]::new()
foreach ($r in $Registry) {
    if ($r.Path -notmatch '^tools\.(terraform\.variables|ansible\.variables|cicd_infra\.terraform_variables|cicd_infra\.ansible_variables)\.[^.]+\.[^.]+$') { continue }
    $n = $r.Node
    if ($n -isnot [System.Collections.IDictionary] -or -not $n.Contains('name') -or -not $n.Contains('class')) { continue }
    $group = $byPath[$r.Path.Substring(0, $r.Path.LastIndexOf('.'))]
    $area = if ($group -and $group.Node.Contains('area')) { [string]$group.Node['area'] } else { '' }
    $keys = @(if ($n.Contains('infrastructure_key')) { @($n['infrastructure_key']) | ForEach-Object { [string]$_ } })
    $entries.Add([pscustomobject]@{
            Path = $r.Path; Area = $area; Name = [string]$n['name']; Class = [string]$n['class']; Source = [string]$n['source']
            Keys = $keys; Form = $(if ($n.Contains('form')) { [string]$n['form'] } else { '' })
            Target = $(if ($n.Contains('target')) { [string]$n['target'] } else { '' })
            Required = $(if ($n.Contains('required')) { [string]$n['required'] } else { 'N' })
            HasDefault = $n.Contains('default'); Default = $(if ($n.Contains('default')) { $n['default'] } else { $null }); Type = [string]$n['type']
            Note = $(if ($n.Contains('note')) { [string]$n['note'] } else { '' })
            Os = $(if ($n.Contains('os')) { [string]$n['os'] } else { '' })
        })
}

if ($ListKey) {
    $entries | ForEach-Object { $_.Keys } | ForEach-Object { ($_ -replace '\[[^\]]*\]', '[]') -replace '\[\]$', '' } | Sort-Object -Unique
    exit 0
}

if (-not $InfrastructureFile) { Exit-InputProblem 'InfrastructureFile is required.' }
if (-not $OutputDirectory) { Exit-InputProblem 'OutputDirectory is required.' }

$modules = [IO.Path]::Combine($repoRoot, 'scripts', 'common')
try {
    Import-Module ([IO.Path]::Combine($modules, 'infrastructure', 'AzlInfrastructure.psm1')) -Force
    Import-Module ([IO.Path]::Combine($modules, 'cicd-infra', 'AzlCicdInfra.psm1')) -Force
    Import-Module ([IO.Path]::Combine($modules, 'arm-deployment', 'AzlArmDeployment.psm1')) -Force
}
catch { Exit-Failed "Cannot load a toolkit module: $($_.Exception.Message)" }

try { $infra = Import-AzlInfrastructure -Path $InfrastructureFile -SkipValidation }
catch { Exit-InputProblem "Cannot read the infrastructure file: $($_.Exception.Message)" }

$explicit = [bool]$Target
if (-not $Target) { $Target = 'AzureLocal', 'AzureLocalCluster', 'Backend', 'CicdInfra', 'Ansible' }

$outputRoot = [IO.Path]::GetFullPath($OutputDirectory)
$probe = $outputRoot
while ($probe) {
    if (Test-Path -LiteralPath (Join-Path $probe '.git')) { Write-Warning "OutputDirectory is inside the repository $probe. The files hold subscription IDs and names: keep them out of git."; break }
    $parent = Split-Path -Path $probe -Parent
    if ($parent -eq $probe) { break }
    $probe = $parent
}

# ---------------------------------------------------------------------------------------------------------------------
# Building values
# ---------------------------------------------------------------------------------------------------------------------
$ctx = [pscustomobject]@{ Errors = [System.Collections.Generic.List[string]]::new(); Attributes = @{} }

function Get-EntryValue {
    # The value of one entry: Found, Value. A class a or b entry with no key and no form has no value of its own.
    param($Entry)
    if ($Entry.Form -and $Entry.Form -ne 'cicd_runners') {
        if (-not $script:Forms.Contains($Entry.Form)) { $ctx.Errors.Add("$($Entry.Name): the form '$($Entry.Form)' is not known to this script."); return [pscustomobject]@{ Found = $false; Value = $null } }
        return & $script:Forms[$Entry.Form] $Entry $infra $ctx
    }
    if ($Entry.Keys.Count -ge 1) { if ($script:UseKeyDefault) { return Get-KeyValueOrDefault $infra $Entry.Keys[0] -AnyParent:($Entry.Name -notmatch '\.') }; return Get-KeyValue $infra $Entry.Keys[0] }
    [pscustomobject]@{ Found = $false; Value = $null }
}

function ConvertFrom-RegistryDefault($Entry) {
    # The registry holds a default as text; a YAML file gets it in its type (integer, boolean, list, map).
    $d = $Entry.Default
    if ($d -isnot [string]) { return $d }
    switch -Regex ($Entry.Type) {
        '^(integer|int)$' { return [int]$d }
        '^(boolean|bool)$' { return $d -eq 'true' }
        '^(array|object|dict|list)$' { if ($d.Trim() -match '^[\[{]') { return (ConvertFrom-Json -InputObject $d -AsHashtable -NoEnumerate) } }
    }
    $d
}

function Get-ItemEntryValue {
    # The value of an entry for one item of a list (a node, a virtual machine, a runner): the key that starts with Prefix
    # (nodes[], landing_zone.virtual_machines[], devops.runners[]) is read below the item, through the form of the entry.
    # A key the item does not set takes the default the registry gives that key, when it has one.
    param($Entry, [System.Collections.IDictionary]$Item, [string]$Prefix)
    $relative = @($Entry.Keys | Where-Object { $_.StartsWith("$Prefix.") } | ForEach-Object { $_.Substring($Prefix.Length + 1) })
    if ($relative.Count -eq 0) { return [pscustomobject]@{ Found = $false; Value = $null } }
    $local = [pscustomobject]@{ Name = $Entry.Name; Keys = $relative; Form = $Entry.Form }
    if ($Entry.Form) {
        if (-not $script:Forms.Contains($Entry.Form)) { $ctx.Errors.Add("$($Entry.Name): the form '$($Entry.Form)' is not known to this script."); return [pscustomobject]@{ Found = $false; Value = $null } }
        return & $script:Forms[$Entry.Form] $local $Item $ctx
    }
    $r = Get-KeyValue $Item $relative[0]
    if (-not $r.Found -or (Test-Empty $r.Value)) {
        $keyNode = $byPath["$Prefix.$($relative[0])"]
        if ($keyNode -and $keyNode.Node -is [System.Collections.IDictionary] -and $keyNode.Node.Contains('default')) { return [pscustomobject]@{ Found = $true; Value = $keyNode.Node['default'] } }
    }
    $r
}

function ConvertTo-PlainData($Value) {
    # JSON and YAML writers get plain dictionaries, lists and scalars.
    if ($Value -is [System.Collections.IDictionary]) { $o = [ordered]@{}; foreach ($k in $Value.Keys) { $o[[string]$k] = ConvertTo-PlainData $Value[$k] }; return $o }
    if ($Value -is [System.Collections.IList]) { return , @($Value | ForEach-Object { ConvertTo-PlainData $_ }) }
    $Value
}

function Get-AttributePath([string]$Name) { $s = @($Name -split '\.'); if ($s.Count -gt 1) { @($s[1..($s.Count - 1)]) } else { @() } }

function Build-Variable {
    # The variables of one group of entries (one variables.tf, or group_vars): an ordered map name -> value.
    param([object[]]$GroupEntries, [string]$Kind)
    $script:UseKeyDefault = ($Kind -eq 'tfvars')
    $result = [ordered]@{}
    $roots = @($GroupEntries | Where-Object { $_.Name -notmatch '\.' -and $_.Target -eq $Kind })
    foreach ($e in $roots) {
        if ($e.Source -in 'secret', 'runtime') { continue }
        $attrs = @($GroupEntries | Where-Object { $_.Name.StartsWith("$($e.Name).") -and $_.Target -eq $Kind -and $_.Source -notin 'secret', 'runtime' })
        $ctx.Attributes[$e.Name] = @($GroupEntries | Where-Object { $_.Name.StartsWith("$($e.Name).") })
        $found = $false; $value = $null
        if ($e.Form) { $r = Get-EntryValue $e; $found = $r.Found; $value = $r.Value }
        elseif ($attrs.Count -gt 0) {
            $obj = [ordered]@{}
            $pending = [System.Collections.Generic.List[string]]::new()
            foreach ($a in $attrs) {
                if ($a.Source -eq 'tool') { if ($Kind -eq 'group_vars' -and $a.HasDefault) { $parts = @(Get-AttributePath $a.Name); $cursor = $obj; for ($i = 0; $i -lt $parts.Count - 1; $i++) { if (-not $cursor.Contains($parts[$i])) { $cursor[$parts[$i]] = [ordered]@{} }; $cursor = $cursor[$parts[$i]] }; $cursor[$parts[-1]] = $a.Default; $found = $true }; continue }
                $r = Get-EntryValue $a
                if (-not $r.Found -or ((Test-Empty $r.Value) -and $r.Value -isnot [bool])) {
                    if ($a.Required -eq 'Y') { $pending.Add("$($a.Name): $(($a.Keys -join ', ')) is missing or empty in the file.") }
                    continue
                }
                $parts = @(Get-AttributePath $a.Name)
                $cursor = $obj
                for ($i = 0; $i -lt $parts.Count - 1; $i++) { if (-not $cursor.Contains($parts[$i])) { $cursor[$parts[$i]] = [ordered]@{} }; $cursor = $cursor[$parts[$i]] }
                $cursor[$parts[-1]] = $r.Value
                $found = $true
            }
            if ($found) { $value = $obj }
            # An optional object (VPN, Bastion) that has no value at all is left out; a required one (or one with some values) reports what is missing.
            if ($found -or $e.Required -eq 'Y') { foreach ($m in $pending) { $ctx.Errors.Add($m) } }
        }
        elseif ($e.Source -eq 'infrastructure') { $r = Get-EntryValue $e; $found = $r.Found; $value = $r.Value }
        elseif ($e.Source -eq 'tool' -and $Kind -eq 'group_vars' -and $e.HasDefault) { $found = $true; $value = ConvertFrom-RegistryDefault $e }
        $empty = (-not $found) -or ((Test-Empty $value) -and $value -isnot [bool] -and -not ($e.Form -in 'proxy_url', 'arc_gateway_id') )
        if ($empty) {
            if ($e.Required -eq 'Y' -and $e.Source -eq 'infrastructure') { $ctx.Errors.Add("$($e.Name): $(if ($e.Keys.Count) { $e.Keys -join ', ' } else { 'its form' }) is missing or empty in the file.") }
            continue
        }
        $result[$e.Name] = ConvertTo-PlainData $value
    }
    $result
}

function Get-NotWritten {
    param([object[]]$GroupEntries, [string]$Kind)
    foreach ($e in @($GroupEntries | Where-Object { $_.Name -notmatch '\.' -and $_.Target -eq $Kind -and $_.Source -in 'secret', 'runtime' })) {
        $how = if ($e.Note) { $e.Note } else { 'Pass it at run time.' }
        $from = if ($e.Keys.Count) { " The file holds the reference at $($e.Keys -join ' or ')." } else { '' }
        "$($e.Name): not written.$from $how"
    }
}

function Test-SecretReference($Value, [string]$Where) {
    if ($Value -is [System.Collections.IDictionary]) { foreach ($k in $Value.Keys) { Test-SecretReference $Value[$k] "$Where.$k" }; return }
    if ($Value -is [System.Collections.IList]) { $i = 0; foreach ($x in $Value) { Test-SecretReference $x "$Where[$i]"; $i++ }; return }
    if ($Value -is [string] -and $Value -match '^(keyvault|env|file|command)://') { $ctx.Errors.Add("${Where}: the file holds a secret reference where a value is needed ('$($Value.Substring(0, $Value.IndexOf('://') + 3))...'). A secret is never written to a variable file.") }
}

# ---- the plan: files and their text
$files = [System.Collections.Generic.List[object]]::new()   # Target, Path, Text
function Add-File([string]$TargetName, [string]$RelativePath, [string]$Text) { $files.Add([pscustomobject]@{ Target = $TargetName; Path = (Join-Path $outputRoot $RelativePath); Text = $Text }) }

function ConvertTo-JsonText($Data) { (($Data | ConvertTo-Json -Depth 20) -replace "`r`n", "`n").TrimEnd() + "`n" }

function ConvertTo-HclValue($Value) {
    if ($Value -is [bool]) { return $Value.ToString().ToLowerInvariant() }
    if ($Value -is [int] -or $Value -is [long]) { return [string]$Value }
    '"' + (([string]$Value) -replace '\\', '\\' -replace '"', '\"') + '"'
}

$skipped = [System.Collections.Generic.List[string]]::new()

function Test-Section([string]$Key) { $v = Get-KeyValue $infra $Key; $v.Found -and -not (Test-Empty $v.Value) }

function Add-BackendHcl([string]$TargetName, [string]$AreaSuffix, [string]$Folder) {
    $group = @($entries | Where-Object { $_.Area -like "*$AreaSuffix" -and $_.Target -eq 'backend_hcl' })
    if ($group.Count -eq 0) { return }
    if (-not (Test-Section 'devops.state.storage_account')) { $skipped.Add("${Folder}/backend.hcl: devops.state.storage_account is not in the file."); return }
    $lines = [System.Collections.Generic.List[string]]::new()
    $lines.Add("# Written by config/variables/scripts/New-IacVariableFiles.ps1 from devops.state of infrastructure.yml. Do not edit.")
    $lines.Add('# terraform init -backend-config=backend.hcl')
    foreach ($e in $group) {
        $name = $e.Name -replace '^backend\.', ''
        $value = $null; $have = $false
        if ($e.Source -eq 'infrastructure') { $r = Get-EntryValue $e; if ($r.Found -and -not (Test-Empty $r.Value)) { $value = $r.Value; $have = $true } }
        if (-not $have -and $e.HasDefault) { $value = if ($e.Type -eq 'boolean') { $e.Default -eq 'true' } else { $e.Default }; $have = $true }
        if (-not $have) { $ctx.Errors.Add("$($e.Name): $($e.Keys -join ', ') is missing or empty in the file."); continue }
        if ($e.Type -eq 'boolean' -and $value -isnot [bool]) { $value = ([string]$value) -eq 'true' }
        # One state file for each cluster: two clusters that share a state account must not share a state.
        if ($name -eq 'key' -and $TargetName -eq 'AzureLocalCluster') {
            $cluster = Get-KeyValue $infra 'cluster.name'
            if ($cluster.Found -and -not (Test-Empty $cluster.Value)) { $value = ([string]$value) -replace '\.tfstate$', "-$($cluster.Value).tfstate" }
        }
        Test-SecretReference $value $e.Name
        $lines.Add("$name = $(ConvertTo-HclValue $value)")
    }
    Add-File $TargetName "terraform/$Folder/backend.hcl" ((($lines -join "`n") + "`n"))
}

function Add-TerraformEnvironment([string]$TargetName, [string]$AreaSuffix, [string]$Folder) {
    $group = @($entries | Where-Object { $_.Area -like "*$AreaSuffix" })
    $vars = Build-Variable -GroupEntries $group -Kind 'tfvars'
    Test-SecretReference $vars 'tfvars'
    Add-File $TargetName "terraform/$Folder/terraform.tfvars.json" (ConvertTo-JsonText $vars)
    $nw = @(Get-NotWritten -GroupEntries $group -Kind 'tfvars')
    if ($nw.Count) { Add-File $TargetName "terraform/$Folder/not-written.txt" ((($nw -join "`n") + "`n")) }
}

# The Ansible inventory (inventory/hosts.yml): the machines of the file in the groups the playbooks use, and how Ansible connects to the Windows ones.
#   cluster_nodes      nodes[]
#   domain_controllers landing_zone.virtual_machines[] with role domain_controller
#   management         the other landing_zone.virtual_machines[]
#   vm_role_<role>     every virtual machine of landing_zone.virtual_machines[] by its role (domain_controller, jumpbox, windows_admin_center, ...)
#   windows            cluster_nodes, domain_controllers and management, with the connection settings of the registry (target inventory)
# ansible_host is the registry entry with target inventory_host: the key it names below nodes[] and below landing_zone.virtual_machines[].
# A Linux machine (os ubuntu_2404) is left out: the connection settings are WinRM. The file says which.
# Returns the hosts it lists (Name, Item, Prefix), for the host_vars files.
function Add-AnsibleInventory([object[]]$GroupEntries) {
    $listed = [System.Collections.Generic.List[object]]::new()
    $connection = [ordered]@{}
    foreach ($e in @($GroupEntries | Where-Object { $_.Target -eq 'inventory' })) { $connection[$e.Name] = ConvertFrom-RegistryDefault $e }
    $address = @($GroupEntries | Where-Object { $_.Target -eq 'inventory_host' } | Select-Object -First 1)
    if ($address.Count -eq 0) { $ctx.Errors.Add('The registry has no Ansible entry with target inventory_host (ansible_host).'); return $listed }
    $address = $address[0]
    $addressKey = @{ 'nodes[]' = @($address.Keys | Where-Object { $_ -like 'nodes`[`].*' })[0]; 'landing_zone.virtual_machines[]' = @($address.Keys | Where-Object { $_ -like 'landing_zone.virtual_machines`[`].*' })[0] }
    $groups = [ordered]@{ domain_controllers = [ordered]@{}; management = [ordered]@{}; cluster_nodes = [ordered]@{} }
    $roleGroups = [ordered]@{}
    $owner = @{}
    $left = [System.Collections.Generic.List[string]]::new()
    $hostPattern = '^[A-Za-z0-9][A-Za-z0-9._-]*$'
    $nodes = Get-KeyValue $infra 'nodes'
    $index = -1
    foreach ($node in @(if ($nodes.Found) { $nodes.Value })) {
        $index++
        if ($node -isnot [System.Collections.IDictionary]) { continue }
        $name = Get-IacText $node['name']
        if ($name -notmatch $hostPattern) { $ctx.Errors.Add("nodes[$index].name '$name' is missing or is not usable as a host name."); continue }
        if ($owner.ContainsKey($name.ToLowerInvariant())) { $ctx.Errors.Add("nodes[$index].name '$name' is listed twice."); continue }
        $owner[$name.ToLowerInvariant()] = 'nodes'
        $r = Get-ItemEntryValue $address $node 'nodes[]'
        if (-not $r.Found -or (Test-Empty $r.Value)) { $ctx.Errors.Add("nodes[$index]: '$name' has no $($addressKey['nodes[]']), which is its ansible_host."); continue }
        $groups.cluster_nodes[$name] = [ordered]@{ ansible_host = Get-IacText $r.Value }
        $listed.Add([pscustomobject]@{ Name = $name; Item = $node; Prefix = 'nodes[]' })
    }
    $machines = Get-KeyValue $infra 'landing_zone.virtual_machines'
    $index = -1
    foreach ($machine in @(if ($machines.Found) { $machines.Value })) {
        $index++
        if ($machine -isnot [System.Collections.IDictionary]) { continue }
        $name = Get-IacText $machine['name']
        $hostName = if (Get-IacText $machine['hostname']) { Get-IacText $machine['hostname'] } else { $name }
        if ($hostName -notmatch $hostPattern) { $ctx.Errors.Add("landing_zone.virtual_machines[$index]: the name '$hostName' is missing or is not usable as a host name."); continue }
        if ((Get-IacText $machine['os']) -eq 'ubuntu_2404') { $left.Add($hostName); continue }
        if ($owner.ContainsKey($hostName.ToLowerInvariant())) { $ctx.Errors.Add("landing_zone.virtual_machines[$index]: the host name '$hostName' is already used by $($owner[$hostName.ToLowerInvariant()])."); continue }
        $owner[$hostName.ToLowerInvariant()] = 'landing_zone.virtual_machines'
        $r = Get-ItemEntryValue $address $machine 'landing_zone.virtual_machines[]'
        if (-not $r.Found -or (Test-Empty $r.Value)) { $ctx.Errors.Add("landing_zone.virtual_machines[$index]: '$hostName' has no $(($addressKey['landing_zone.virtual_machines[]'] -split '\.')[-1]), which is its ansible_host."); continue }
        $role = Get-IacText $machine['role']
        $group = if ($role -eq 'domain_controller') { 'domain_controllers' } else { 'management' }
        $groups[$group][$hostName] = [ordered]@{ ansible_host = Get-IacText $r.Value }
        if ($role -match '^[a-z_]+$') {
            if (-not $roleGroups.Contains("vm_role_$role")) { $roleGroups["vm_role_$role"] = [ordered]@{} }
            $roleGroups["vm_role_$role"][$hostName] = [ordered]@{}
        }
        $listed.Add([pscustomobject]@{ Name = $hostName; Item = $machine; Prefix = 'landing_zone.virtual_machines[]' })
    }
    $filled = @($groups.Keys | Where-Object { $groups[$_].Count -gt 0 })
    if ($filled.Count -eq 0) { $skipped.Add('ansible/inventory/hosts.yml: the file lists no node and no Windows virtual machine.'); return $listed }
    $children = [ordered]@{}
    foreach ($g in $filled) { $children[$g] = [ordered]@{ hosts = $groups[$g] } }
    foreach ($g in $roleGroups.Keys) { $children[$g] = [ordered]@{ hosts = $roleGroups[$g] } }
    $windowsChildren = [ordered]@{}
    foreach ($g in $filled) { $windowsChildren[$g] = [ordered]@{} }
    $windows = [ordered]@{ children = $windowsChildren }
    if ($connection.Count) { $windows.vars = $connection }
    $children.windows = $windows
    $text = "# Written by config/variables/scripts/New-IacVariableFiles.ps1 from nodes[] and landing_zone.virtual_machines[] of infrastructure.yml. Do not edit.`n"
    $text += "# ansible_host is the management address of a node and the private_ip of a virtual machine. The vm_role_<role> groups list the virtual machines by role. The connection settings of the windows group are settings of the code (tools.ansible.variables).`n"
    if ($left.Count) { $text += "# Not listed (Linux, connected by SSH, which this file does not set up): $($left -join ', ').`n" }
    $text += (ConvertTo-Yaml ([ordered]@{ all = [ordered]@{ children = $children } })).TrimEnd() + "`n"
    Add-File 'Ansible' 'ansible/inventory/hosts.yml' $text
    $listed
}

# The inventory of the CI/CD runners (inventory/cicd-runners.yml), from devops.runners[]: one group per runner entry under
# cicd_runners_linux or cicd_runners_windows (os_type), the groups playbook 00-cicd-runner.yml targets. The hosts are the VMs
# Terraform creates for the entry (<name>-01, <name>-02, ... as the cicd-runner module names them), with ansible_host from
# private_ips in the same order. The group variables are the registry entries with target cicd_inventory (purpose, labels,
# pool, the registration secret, the identity, the data disk, the admin user); an entry with os linux or windows is written
# for that OS only. The windows groups get the WinRM connection settings (target inventory), as in hosts.yml.
function Add-CicdRunnerInventory([object[]]$GroupEntries) {
    $runners = Get-KeyValue $infra 'devops.runners'
    if (-not $runners.Found -or (Test-Empty $runners.Value)) { $skipped.Add('ansible/inventory/cicd-runners.yml: the file has no devops.runners.'); return }
    $address = @($GroupEntries | Where-Object { $_.Target -eq 'inventory_host' } | Select-Object -First 1)
    $runnerEntries = @($GroupEntries | Where-Object { $_.Target -eq 'cicd_inventory' })
    $connection = [ordered]@{}
    foreach ($e in @($GroupEntries | Where-Object { $_.Target -eq 'inventory' })) { $connection[$e.Name] = ConvertFrom-RegistryDefault $e }
    $tops = [ordered]@{ cicd_runners_linux = [ordered]@{}; cicd_runners_windows = [ordered]@{} }
    $notes = [System.Collections.Generic.List[string]]::new()
    $seen = @{}
    $index = -1
    foreach ($runner in @($runners.Value)) {
        $index++
        if ($runner -isnot [System.Collections.IDictionary]) { continue }
        $name = Get-IacText $runner['name']
        $os = Get-IacText $runner['os_type']
        if ($name -notmatch '^[A-Za-z0-9][A-Za-z0-9._-]*$') { $ctx.Errors.Add("devops.runners[$index].name '$name' is missing or is not usable as a host name."); continue }
        if ($os -notin 'linux', 'windows') { $ctx.Errors.Add("devops.runners[$index].os_type '$os' is not linux or windows."); continue }
        $countValue = Get-ItemEntryValue ([pscustomobject]@{ Name = 'count'; Keys = @('devops.runners[].count'); Form = '' }) $runner 'devops.runners[]'
        $count = 1
        if ($countValue.Found -and -not [int]::TryParse([string]$countValue.Value, [ref]$count)) { $ctx.Errors.Add("devops.runners[$index].count is not a number."); continue }
        $ips = @(if ($address.Count) { $r = Get-ItemEntryValue $address[0] $runner 'devops.runners[]'; if ($r.Found) { @($r.Value) | ForEach-Object { Get-IacText $_ } | Where-Object { $_ } } })
        $hosts = [ordered]@{}
        for ($i = 1; $i -le $count; $i++) {
            $hostName = '{0}-{1:00}' -f $name, $i
            if ($seen.ContainsKey($hostName.ToLowerInvariant())) { $ctx.Errors.Add("devops.runners[$index]: the host name '$hostName' is used twice."); continue }
            $seen[$hostName.ToLowerInvariant()] = $true
            if ($i -le $ips.Count) { $hosts[$hostName] = [ordered]@{ ansible_host = $ips[$i - 1] } }
            else { $hosts[$hostName] = [ordered]@{}; $notes.Add("$hostName has no address in devops.runners[$index].private_ips: Ansible resolves the name.") }
        }
        $vars = [ordered]@{}
        foreach ($e in $runnerEntries) {
            if ($e.Os -and $e.Os -ne $os) { continue }
            if ($e.Source -in 'secret', 'runtime') {
                $line = "$($e.Name): not written. $(if ($e.Note) { $e.Note } else { 'Pass it at run time.' })"
                if (-not $notes.Contains($line)) { $notes.Add($line) }
                continue
            }
            if ($e.Source -eq 'tool') { if ($e.HasDefault) { $vars[$e.Name] = ConvertFrom-RegistryDefault $e }; continue }
            $r = Get-ItemEntryValue $e $runner 'devops.runners[]'
            if (-not $r.Found -or ((Test-Empty $r.Value) -and $r.Value -isnot [bool])) { continue }
            $vars[$e.Name] = ConvertTo-PlainData $r.Value
        }
        $group = [ordered]@{ hosts = $hosts }
        if ($vars.Count) { $group.vars = $vars }
        $tops["cicd_runners_$os"]["cicd_runner_$(($name -replace '[^A-Za-z0-9_]', '_').ToLowerInvariant())"] = $group
    }
    $children = [ordered]@{}
    foreach ($k in $tops.Keys) {
        if ($tops[$k].Count -eq 0) { continue }
        $children[$k] = [ordered]@{ children = $tops[$k] }
        if ($k -eq 'cicd_runners_windows' -and $connection.Count) { $children[$k].vars = $connection }
    }
    if ($children.Count -eq 0) { return }
    Test-SecretReference $children 'cicd-runners.yml'
    $text = "# Written by config/variables/scripts/New-IacVariableFiles.ps1 from devops.runners[] of infrastructure.yml. Do not edit.`n"
    $text += "# One group per runner entry. ansible-playbook -i inventory/cicd-runners.yml playbooks/00-cicd-runner.yml. No secret is in this file.`n"
    foreach ($n in $notes) { $text += "# $n`n" }
    $text += (ConvertTo-Yaml ([ordered]@{ all = [ordered]@{ children = $children } })).TrimEnd() + "`n"
    Add-File 'Ansible' 'ansible/inventory/cicd-runners.yml' $text
}

foreach ($t in $Target) {
    switch ($t) {
        'AzureLocal' {
            if (-not (Test-Section 'landing_zone')) { if ($explicit) { $ctx.Errors.Add('AzureLocal: the file has no landing_zone section.') } else { $skipped.Add('AzureLocal: the file has no landing_zone section.') }; continue }
            Add-TerraformEnvironment 'AzureLocal' 'environments/azure-local/variables.tf' 'azure-local'
            Add-BackendHcl 'AzureLocal' 'environments/azure-local/backend.hcl' 'azure-local'
        }
        'AzureLocalCluster' {
            if (-not (Test-Section 'networking.intents')) { if ($explicit) { $ctx.Errors.Add('AzureLocalCluster: the file has no networking.intents section.') } else { $skipped.Add('AzureLocalCluster: the file has no networking.intents section.') }; continue }
            Add-TerraformEnvironment 'AzureLocalCluster' 'environments/azure-local-cluster/variables.tf' 'azure-local-cluster'
            Add-BackendHcl 'AzureLocalCluster' 'environments/azure-local-cluster/backend.hcl' 'azure-local-cluster'
        }
        'Backend' {
            if (-not (Test-Section 'devops.state')) { if ($explicit) { $ctx.Errors.Add('Backend: the file has no devops.state section.') } else { $skipped.Add('Backend: the file has no devops.state section.') }; continue }
            Add-TerraformEnvironment 'Backend' 'backend/variables.tf' 'backend'
        }
        'CicdInfra' {
            if (-not (Test-Section 'devops')) { if ($explicit) { $ctx.Errors.Add('CicdInfra: the file has no devops section.') } else { $skipped.Add('CicdInfra: the file has no devops section.') }; continue }
            try {
                $settings = ConvertTo-AzlCicdSetting -Infrastructure $infra
                $vars = ConvertTo-AzlRunnerTerraformVariable -Settings $settings -AdminSshPublicKey ''
            }
            catch { $ctx.Errors.Add("CicdInfra: $($_.Exception.Message)"); continue }
            $group = @($entries | Where-Object { $_.Area -like '*environments/cicd-infra/variables.tf' })
            $declared = @($group | Where-Object { $_.Name -notmatch '\.' } | ForEach-Object { $_.Name })
            $out = [ordered]@{}
            foreach ($k in $vars.Keys) {
                if ($k -eq 'admin_ssh_public_key') { continue }
                if ($k -notin $declared) { $ctx.Errors.Add("CicdInfra: ConvertTo-AzlRunnerTerraformVariable gives '$k', which the registry does not list for environments/cicd-infra."); continue }
                $out[$k] = ConvertTo-PlainData $vars[$k]
            }
            Test-SecretReference $out 'tfvars'
            Add-File 'CicdInfra' 'terraform/cicd-infra/terraform.tfvars.json' (ConvertTo-JsonText $out)
            $nw = @(Get-NotWritten -GroupEntries $group -Kind 'tfvars')
            if ($nw.Count) { Add-File 'CicdInfra' 'terraform/cicd-infra/not-written.txt' ((($nw -join "`n") + "`n")) }
            Add-BackendHcl 'CicdInfra' 'environments/cicd-infra/backend.hcl.example' 'cicd-infra'
        }
        'Ansible' {
            $group = @($entries | Where-Object { $_.Area -like 'src/ansible/*' })
            $vars = Build-Variable -GroupEntries $group -Kind 'group_vars'
            Test-SecretReference $vars 'group_vars'
            $sb = [System.Text.StringBuilder]::new()
            [void]$sb.Append("# =============================================================================`n# Ansible group variables, written by config/variables/scripts/New-IacVariableFiles.ps1 from`n# infrastructure.yml. Do not edit: change the file and write this one again.`n# No secret is in this file. The variables named at the end are passed at run time.`n# =============================================================================`n`n")
            foreach ($k in $vars.Keys) {
                $one = [ordered]@{ $k = $vars[$k] }
                [void]$sb.Append((ConvertTo-Yaml $one).TrimEnd() + "`n")
            }
            $nw = @(Get-NotWritten -GroupEntries $group -Kind 'group_vars')
            if ($nw.Count) { [void]$sb.Append("`n"); foreach ($l in $nw) { [void]$sb.Append("# $l`n") } }
            Add-File 'Ansible' 'ansible/inventory/group_vars/all.yml' $sb.ToString()
            $listed = @(Add-AnsibleInventory $group)
            Add-CicdRunnerInventory $group
            # host_vars: one file for each host of hosts.yml whose list (nodes[], landing_zone.virtual_machines[]) has entries with target host_vars
            $hostEntries = @($group | Where-Object { $_.Target -eq 'host_vars' })
            foreach ($h in $listed) {
                $mine = @($hostEntries | Where-Object { @($_.Keys | Where-Object { $_.StartsWith("$($h.Prefix).") }).Count -gt 0 })
                if ($mine.Count -eq 0) { continue }
                $hv = [ordered]@{}
                $left = [System.Collections.Generic.List[string]]::new()
                foreach ($e in $mine) {
                    if ($e.Source -in 'secret', 'runtime') {
                        $raw = Get-ItemEntryValue ([pscustomobject]@{ Name = $e.Name; Keys = $e.Keys; Form = '' }) $h.Item $h.Prefix
                        if ($raw.Found -and -not (Test-Empty $raw.Value)) { $left.Add("$($e.Name): not written. The file holds the reference at $($e.Keys -join ' or '). $(if ($e.Note) { $e.Note } else { 'Pass it at run time.' })") }
                        continue
                    }
                    $r = Get-ItemEntryValue $e $h.Item $h.Prefix
                    if (-not $r.Found -or ((Test-Empty $r.Value) -and $r.Value -isnot [bool])) { if ($e.Required -eq 'Y') { $ctx.Errors.Add("$($h.Name): $($e.Keys -join ', ') is missing ($($e.Name)).") }; continue }
                    $hv[$e.Name] = ConvertTo-PlainData $r.Value
                }
                Test-SecretReference $hv "host_vars/$($h.Name)"
                $text = "# Written by config/variables/scripts/New-IacVariableFiles.ps1 from $($h.Prefix) of infrastructure.yml. Do not edit.`n"
                if ($hv.Count) { $text += (ConvertTo-Yaml $hv).TrimEnd() + "`n" } else { $text += "{}`n" }
                foreach ($l in $left) { $text += "# $l`n" }
                Add-File 'Ansible' "ansible/inventory/host_vars/$($h.Name).yml" $text
            }
        }
    }
}

if ($ctx.Errors.Count -gt 0) { Exit-InputProblem @($ctx.Errors | Select-Object -Unique) }

# ---- write
$rows = [System.Collections.Generic.List[object]]::new()
foreach ($s in $skipped) { Write-Line "Skipped: $s" }
try {
    foreach ($f in $files) {
        $text = $f.Text.Replace("`r`n", "`n")
        $existing = if (Test-Path -LiteralPath $f.Path -PathType Leaf) { [IO.File]::ReadAllText($f.Path).Replace("`r`n", "`n") } else { $null }
        if ($null -ne $existing -and $existing -ceq $text) { $action = 'Unchanged' }
        elseif ($PSCmdlet.ShouldProcess($f.Path, 'Write')) {
            New-Item -ItemType Directory -Path (Split-Path -Path $f.Path -Parent) -Force | Out-Null
            [IO.File]::WriteAllText($f.Path, $text, [Text.UTF8Encoding]::new($false))
            $action = if ($null -eq $existing) { 'Written' } else { 'Updated' }
        }
        else { $action = 'Planned' }
        $rows.Add([pscustomobject]@{ Target = $f.Target; File = $f.Path; Action = $action })
        Write-Line "[$($action.ToLowerInvariant())] $($f.Path)"
    }
}
catch { Exit-Failed "Cannot write a file: $($_.Exception.Message)" }

if ($rows.Count -eq 0) { Write-Line 'Nothing to write.' }
$rows
exit 0
