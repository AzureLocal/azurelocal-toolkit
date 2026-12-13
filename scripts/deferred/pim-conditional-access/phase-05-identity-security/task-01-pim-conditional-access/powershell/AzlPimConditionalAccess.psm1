#Requires -Version 7.0
<#
.SYNOPSIS
    Reads the PIM and Conditional Access design of infrastructure.yml and says what the parked task would configure (DC-059).

.DESCRIPTION
    The two scripts of this task (Invoke-PimConditionalAccess-Orchestrated.ps1 and az-configure-pim-conditional-access.ps1) took -ConfigPath and a
    configuration layout that is not in schema 5. They now take -InfrastructureFile only, and read two optional sections of infrastructure.yml
    (registry 5.0.86, infrastructure schema 5.6.44):

        identity.entra.pim.eligible_assignments[]       group, role, max_activation_hours, require_justification, require_approval
        identity.entra.conditional_access.policies[]    name, state, include_groups, exclude_groups, require_mfa
        identity.entra.groups[].name                    the groups those two sections may name

    When a section is absent or empty the message says which key is missing and what to add; that is not an error (the task is optional and
    needs paid Microsoft Entra ID licences). A section that is there is checked against identity.entra.groups: a group that is not listed, a
    duplicate policy name, and a policy that is enforced (state enabled) without an excluded group (the emergency access accounts must be
    excluded, or a wrong policy locks everybody out) are problems.

    Applying the plan (Microsoft Graph) is parked: it is not written. Under -WhatIf the plan is shown; without -WhatIf the plan is shown and the
    run ends with exit code 3, nothing changed.

    Exit codes: 0 nothing to configure, or the plan shown under -WhatIf; 1 reserved; 2 the file or a value in it is not usable; 3 not implemented
    (the apply is parked).
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module ([IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..', '..', '..', '..', 'common', 'infrastructure', 'AzlInfrastructure.psm1')))

function Get-AzlPimConditionalAccessPlan {
    <#
    .SYNOPSIS
        The PIM assignments and Conditional Access policies of the file, with the problems found and a message for each absent section.
    .PARAMETER Infrastructure
        The loaded infrastructure file.
    .OUTPUTS
        Pim, ConditionalAccess (lists of entries), Problems (strings), Notes (strings), HasWork (bool).
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][System.Collections.IDictionary]$Infrastructure)
    $problems = [System.Collections.Generic.List[string]]::new()
    $notes = [System.Collections.Generic.List[string]]::new()
    $list = { param($v) @($v | ForEach-Object { $_ } | Where-Object { $_ -is [System.Collections.IDictionary] }) }

    $groupNames = @(& $list (Get-AzlInfrastructureValue -Infrastructure $Infrastructure -Path 'identity.entra.groups') | ForEach-Object { [string]$_['name'] })
    $pim = @(& $list (Get-AzlInfrastructureValue -Infrastructure $Infrastructure -Path 'identity.entra.pim.eligible_assignments'))
    $ca = @(& $list (Get-AzlInfrastructureValue -Infrastructure $Infrastructure -Path 'identity.entra.conditional_access.policies'))

    if ($pim.Count -eq 0) { $notes.Add('identity.entra.pim.eligible_assignments is absent or empty: no PIM eligible assignment is planned. Add entries (group, role) to configure PIM.') }
    if ($ca.Count -eq 0) { $notes.Add('identity.entra.conditional_access.policies is absent or empty: no Conditional Access policy is planned. Add entries (name, include_groups, exclude_groups) to configure Conditional Access.') }

    for ($i = 0; $i -lt $pim.Count; $i++) {
        $at = "identity.entra.pim.eligible_assignments[$i]"
        $g = [string]$pim[$i]['group']; $r = [string]$pim[$i]['role']
        if (-not $g) { $problems.Add("$at.group is missing.") } elseif ($g -notin $groupNames) { $problems.Add("$at.group '$g' is not listed under identity.entra.groups.") }
        if (-not $r) { $problems.Add("$at.role is missing. It is the display name of a Microsoft Entra role.") }
    }
    $seen = @{}
    for ($i = 0; $i -lt $ca.Count; $i++) {
        $at = "identity.entra.conditional_access.policies[$i]"
        $name = [string]$ca[$i]['name']
        if (-not $name) { $problems.Add("$at.name is missing.") }
        elseif ($seen.ContainsKey($name.ToLowerInvariant())) { $problems.Add("$at.name '$name' is used twice.") }
        else { $seen[$name.ToLowerInvariant()] = $true }
        $include = @($ca[$i]['include_groups'] | ForEach-Object { $_ } | Where-Object { $_ })
        $exclude = @($ca[$i]['exclude_groups'] | ForEach-Object { $_ } | Where-Object { $_ })
        if ($include.Count -eq 0) { $problems.Add("$at.include_groups is empty. Name the groups the policy applies to.") }
        foreach ($g in @($include) + @($exclude)) { if ([string]$g -notin $groupNames) { $problems.Add("$at names the group '$g', which is not listed under identity.entra.groups.") } }
        if ([string]$ca[$i]['state'] -eq 'enabled' -and $exclude.Count -eq 0) { $problems.Add("$at is enforced (state enabled) with no exclude_groups. Exclude the emergency access (break-glass) accounts, or a wrong policy locks everybody out.") }
    }
    [pscustomobject]@{ Pim = $pim; ConditionalAccess = $ca; Problems = @($problems); Notes = @($notes); HasWork = (($pim.Count + $ca.Count) -gt 0) }
}

function Invoke-AzlPimConditionalAccess {
    <#
    .SYNOPSIS
        Reads the file, writes the plan to the information stream and returns the exit code (see the module help).
    #>
    [CmdletBinding(SupportsShouldProcess)]
    [OutputType([int])]
    param([Parameter(Mandatory)][string]$InfrastructureFile)
    $say = { param([string]$Text) Write-Information -MessageData $Text -InformationAction Continue }
    try { $infra = Import-AzlInfrastructure -Path $InfrastructureFile -SkipValidation }
    catch { Write-Error "Cannot read the infrastructure file: $($_.Exception.Message)" -ErrorAction Continue; return 2 }
    $plan = Get-AzlPimConditionalAccessPlan -Infrastructure $infra
    foreach ($n in $plan.Notes) { & $say $n }
    if ($plan.Problems.Count -gt 0) {
        foreach ($p in $plan.Problems) { Write-Error $p -ErrorAction Continue }
        return 2
    }
    if (-not $plan.HasWork) { & $say 'Nothing to configure.'; return 0 }
    foreach ($a in $plan.Pim) { & $say ("[plan] PIM: group '{0}' is eligible for the role '{1}' (activation up to {2} h)" -f $a['group'], $a['role'], $(if ($a['max_activation_hours']) { $a['max_activation_hours'] } else { 8 })) }
    foreach ($p in $plan.ConditionalAccess) { & $say ("[plan] Conditional Access: policy '{0}' ({1}) for {2}, excluding {3}" -f $p['name'], $(if ($p['state']) { $p['state'] } else { 'enabledForReportingButNotEnforced' }), (@($p['include_groups']) -join ', '), $(if (@($p['exclude_groups']).Count) { @($p['exclude_groups']) -join ', ' } else { 'nobody' })) }
    if ($WhatIfPreference) { return 0 }
    Write-Error 'NOT IMPLEMENTED: applying PIM and Conditional Access through Microsoft Graph is parked. The plan above is what would be configured. Nothing was changed.' -ErrorAction Continue
    return 3
}

Export-ModuleMember -Function Get-AzlPimConditionalAccessPlan, Invoke-AzlPimConditionalAccess
