<#
.SYNOPSIS
    Plans the PIM eligible assignments and the Conditional Access policies of infrastructure.yml (parked task: the apply is not implemented).

.DESCRIPTION
    Phase 05 (Identity and security), Task 01, deferred (it needs paid Microsoft Entra ID licences). Reads identity.entra.pim.eligible_assignments[],
    identity.entra.conditional_access.policies[] and identity.entra.groups[] through Import-AzlInfrastructure and shows the plan. When a section is
    absent it says which key to add and exits 0. The apply is parked: without -WhatIf the plan is shown and the script ends with exit code 3.
    See AzlPimConditionalAccess.psm1 in the powershell folder of this task.

.PARAMETER InfrastructureFile
    The master infrastructure.yml (schema 5).

.EXAMPLE
    ./az-configure-pim-conditional-access.ps1 -InfrastructureFile ./infrastructure.yml -WhatIf
#>
#Requires -Version 7.0
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][string]$InfrastructureFile
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module ([IO.Path]::Combine($PSScriptRoot, '..', 'powershell', 'AzlPimConditionalAccess.psm1')) -Force
exit (Invoke-AzlPimConditionalAccess -InfrastructureFile $InfrastructureFile -WhatIf:$WhatIfPreference)
