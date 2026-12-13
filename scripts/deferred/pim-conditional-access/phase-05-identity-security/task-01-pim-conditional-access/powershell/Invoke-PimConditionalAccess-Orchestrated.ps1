<#
.SYNOPSIS
    Plans the PIM eligible assignments and the Conditional Access policies of infrastructure.yml (parked task: the apply is not implemented).

.DESCRIPTION
    Phase 05 (Identity and security), Task 01, deferred. The same plan as azurecli/az-configure-pim-conditional-access.ps1, from the same module
    (AzlPimConditionalAccess.psm1). Takes -InfrastructureFile only. When identity.entra.pim or identity.entra.conditional_access is absent it says
    which key to add and exits 0. The apply is parked: without -WhatIf the plan is shown and the script ends with exit code 3.

.PARAMETER InfrastructureFile
    The master infrastructure.yml (schema 5).

.EXAMPLE
    ./Invoke-PimConditionalAccess-Orchestrated.ps1 -InfrastructureFile ./infrastructure.yml -WhatIf
#>
#Requires -Version 7.0
[CmdletBinding(SupportsShouldProcess)]
param(
    [Parameter(Mandatory)][string]$InfrastructureFile
)
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Import-Module ([IO.Path]::Combine($PSScriptRoot, 'AzlPimConditionalAccess.psm1')) -Force
exit (Invoke-AzlPimConditionalAccess -InfrastructureFile $InfrastructureFile -WhatIf:$WhatIfPreference)
