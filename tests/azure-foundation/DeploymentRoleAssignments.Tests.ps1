#Requires -Version 7.0
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }, powershell-yaml
# Phase 03 (RBAC and permissions), task 02: Set-DeploymentRoleAssignments.ps1 assigns a documented role set to one named principal (DC-147).
# Every Az cmdlet is mocked: no Azure, no tenant, no sign-in is used. Tenant, subscription and object ids are generated per run.
# Run: Import-Module Pester -RequiredVersion 5.9.1; Invoke-Pester ./tests/azure-foundation/DeploymentRoleAssignments.Tests.ps1
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'A Pester mock body runs in the scope of the script under test; a global is how the test hands it the ids.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Pester scopes.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test helpers build in-memory fakes.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Stub parameters mirror the Az cmdlets.')]
param()

BeforeAll {
    $repo = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..'))
    $script:Script = [IO.Path]::Combine($repo, 'scripts', 'deploy', '02-azure-foundation', 'phase-03-rbac-permissions', 'task-02-assign-rbac-roles', 'powershell', 'Set-DeploymentRoleAssignments.ps1')
    Import-Module powershell-yaml

    function Get-AzContext { [CmdletBinding()] param() }
    function Get-AzADServicePrincipal { [CmdletBinding()] param([string]$ApplicationId, [string]$DisplayName) }
    function Get-AzADUser { [CmdletBinding()] param([string]$UserPrincipalName) }
    function Get-AzADGroup { [CmdletBinding()] param([string]$DisplayName) }
    function Get-AzRoleDefinition { [CmdletBinding()] param([string]$Name, [string]$Scope) }
    function Get-AzRoleAssignment { [CmdletBinding()] param([string]$ObjectId, [string]$RoleDefinitionName, [string]$Scope) }
    function New-AzRoleAssignment { [CmdletBinding()] param([string]$ObjectId, [string]$ObjectType, [string]$RoleDefinitionName, [string]$Scope, [string]$Condition, [string]$ConditionVersion) }

    $global:AzlDraTenant = [guid]::NewGuid().ToString()
    $global:AzlDraSub = [guid]::NewGuid().ToString()
    $global:AzlDraPrincipal = [guid]::NewGuid().ToString()
    $global:AzlDraRp = [guid]::NewGuid().ToString(); $global:AzlDraArc = [guid]::NewGuid().ToString(); $global:AzlDraUser = [guid]::NewGuid().ToString()

    function New-InfraFile {
        param([hashtable]$Azure = @{}, [bool]$WithObjectId = $true)
        $a = [ordered]@{ tenant_id = $global:AzlDraTenant; subscription_id = $global:AzlDraSub; resource_group = 'rg-azl-01' }
        foreach ($k in $Azure.Keys) { $a[$k] = $Azure[$k] }
        if ($WithObjectId -and -not $a.Contains('automation_identity')) { $a.automation_identity = [ordered]@{ type = 'service_principal'; name = 'sp-azl-deploy-01'; object_id = $global:AzlDraPrincipal } }
        $file = Join-Path $TestDrive "infra-$([guid]::NewGuid().ToString('N').Substring(0, 6)).yml"
        Set-Content -LiteralPath $file -Value (ConvertTo-Yaml ([ordered]@{ azure = $a }))
        $file
    }

    function Invoke-RoleRun([string]$File, [hashtable]$Arguments = @{}, [switch]$DryRun) {
        $global:LASTEXITCODE = $null
        $all = if ($DryRun) { & $script:Script -InfrastructureFile $File @Arguments -WhatIf 6>&1 3>&1 2>&1 } else { & $script:Script -InfrastructureFile $File @Arguments 6>&1 3>&1 2>&1 }
        $code = $LASTEXITCODE
        [pscustomobject]@{
            ExitCode = $code
            Result   = ($all | Where-Object { $_.PSObject.Properties['Assignments'] } | Select-Object -First 1)
            Text     = (@($all | Where-Object { $_ -is [Management.Automation.InformationRecord] -or $_ -is [Management.Automation.WarningRecord] -or $_ -is [Management.Automation.ErrorRecord] } | ForEach-Object { "$_" }) -join "`n")
        }
    }
}

Describe 'Set-DeploymentRoleAssignments.ps1' {
    BeforeAll {
        $script:RgScope = "/subscriptions/$($global:AzlDraSub)/resourceGroups/rg-azl-01"
        $script:SubScope = "/subscriptions/$($global:AzlDraSub)"
    }
    AfterAll { Remove-Variable -Name AzlDraTenant, AzlDraSub, AzlDraPrincipal, AzlDraRp, AzlDraArc, AzlDraUser -Scope Global -ErrorAction SilentlyContinue }
    BeforeEach {
        Mock Get-AzContext { [pscustomobject]@{ Tenant = [pscustomobject]@{ Id = $global:AzlDraTenant } } }
        Mock Get-AzRoleDefinition { [pscustomobject]@{ Name = $Name } }
        Mock Get-AzRoleAssignment { @() }
        Mock New-AzRoleAssignment { [pscustomobject]@{ RoleDefinitionName = $RoleDefinitionName } }
        Mock Get-AzADServicePrincipal { [pscustomobject]@{ Id = $global:AzlDraRp; DisplayName = 'rp' } }
    }

    Context 'the Deployment set' {
        It 'assigns the six Learn roles to the file principal at the resource group, with an explicit principal type' {
            $r = Invoke-RoleRun (New-InfraFile) @{ RoleSet = 'Deployment' }
            $r.ExitCode | Should -Be 0 -Because $r.Text
            $r.Result.Assigned | Should -Be 6
            Should -Invoke New-AzRoleAssignment -Times 6 -Exactly -ParameterFilter { $ObjectId -eq $global:AzlDraPrincipal -and $ObjectType -eq 'ServicePrincipal' -and $Scope -eq $script:RgScope }
            Should -Invoke New-AzRoleAssignment -Times 1 -Exactly -ParameterFilter { $RoleDefinitionName -eq 'Key Vault Data Access Administrator' }
        }
        It 'says plainly that the runner needs a role that can write role assignments' {
            (Invoke-RoleRun (New-InfraFile) @{ RoleSet = 'Deployment' }).Text | Should -Match 'Role Based Access Control Administrator or User Access Administrator'
        }
        It 'is idempotent: a second run assigns nothing' {
            Mock Get-AzRoleAssignment { [pscustomobject]@{ RoleDefinitionName = $RoleDefinitionName; Scope = $Scope } }
            $r = Invoke-RoleRun (New-InfraFile) @{ RoleSet = 'Deployment' }
            $r.ExitCode | Should -Be 0
            $r.Result.Assigned | Should -Be 0
            $r.Result.AlreadyAssigned | Should -Be 6
            Should -Invoke New-AzRoleAssignment -Times 0 -Exactly
        }
        It 'does not add a role held at a broader scope' {
            Mock Get-AzRoleAssignment { [pscustomobject]@{ RoleDefinitionName = $RoleDefinitionName; Scope = "/subscriptions/$($global:AzlDraSub)" } }
            $r = Invoke-RoleRun (New-InfraFile) @{ RoleSet = 'Deployment' }
            $r.Result.Assigned | Should -Be 0
            $r.Result.Assignments[0].Action | Should -Be 'HeldAtBroaderScope'
        }
        It 'reports an "already exists" answer (the portal leftover) as held, not as a failure' {
            Mock New-AzRoleAssignment { throw 'Conflict: The role assignment already exists. RoleAssignmentExists' }
            $r = Invoke-RoleRun (New-InfraFile) @{ RoleSet = 'Deployment' }
            $r.ExitCode | Should -Be 0 -Because $r.Text
            $r.Result.Failed | Should -Be 0
            $r.Result.AlreadyAssigned | Should -Be 6
        }
        It 'warns about a leftover Device Management role assignment and names the workaround' {
            Mock Get-AzRoleAssignment { if ($RoleDefinitionName -eq 'Azure Stack HCI Device Management Role') { [pscustomobject]@{ RoleDefinitionName = $RoleDefinitionName; Scope = $Scope } } else { @() } }
            (Invoke-RoleRun (New-InfraFile) @{ RoleSet = 'Deployment' }).Text | Should -Match 'delete that assignment and deploy again'
        }
        It '-WhatIf prints the plan and assigns nothing' {
            $r = Invoke-RoleRun (New-InfraFile) @{ RoleSet = 'Deployment' } -DryRun
            $r.ExitCode | Should -Be 0
            $r.Result.Planned | Should -Be 6
            Should -Invoke New-AzRoleAssignment -Times 0 -Exactly
            $r.Text | Should -Match 'would get'
        }
        It 'uses the roles of azure.role_sets.deployment instead of the default' {
            $r = Invoke-RoleRun (New-InfraFile @{ role_sets = [ordered]@{ deployment = @('Reader') } }) @{ RoleSet = 'Deployment' }
            $r.Result.Assigned | Should -Be 1
            Should -Invoke New-AzRoleAssignment -Times 1 -Exactly -ParameterFilter { $RoleDefinitionName -eq 'Reader' }
        }
        It 'fails a role Azure does not know and a refused assignment, and explains who can run the script' {
            Mock New-AzRoleAssignment { throw 'AuthorizationFailed: the client does not have authorization to perform action Microsoft.Authorization/roleAssignments/write' }
            $r = Invoke-RoleRun (New-InfraFile @{ role_sets = [ordered]@{ deployment = @('Reader') } }) @{ RoleSet = 'Deployment' }
            $r.ExitCode | Should -Be 1
            $r.Text | Should -Match 'needs Role Based Access Control Administrator'
            Mock Get-AzRoleDefinition { $null }
            (Invoke-RoleRun (New-InfraFile) @{ RoleSet = 'Deployment' }).ExitCode | Should -Be 1
        }
    }

    Context 'other sets' {
        It 'DeploymentSubscription assigns Contributor and User Access Administrator at the subscription' {
            $r = Invoke-RoleRun (New-InfraFile) @{ RoleSet = 'DeploymentSubscription' }
            $r.ExitCode | Should -Be 0
            Should -Invoke New-AzRoleAssignment -Times 2 -Exactly -ParameterFilter { $Scope -eq $script:SubScope }
            Should -Invoke New-AzRoleAssignment -Times 1 -Exactly -ParameterFilter { $RoleDefinitionName -eq 'User Access Administrator' }
        }
        It 'ArcRegistration assigns the two Arc roles to a named service principal' {
            Mock Get-AzADServicePrincipal { [pscustomobject]@{ Id = $global:AzlDraArc; DisplayName = $DisplayName } }
            $r = Invoke-RoleRun (New-InfraFile) @{ RoleSet = 'ArcRegistration'; PrincipalName = 'sp-azl-arc-01'; PrincipalType = 'ServicePrincipal' }
            $r.ExitCode | Should -Be 0 -Because $r.Text
            Should -Invoke New-AzRoleAssignment -Times 2 -Exactly -ParameterFilter { $ObjectId -eq $global:AzlDraArc -and $ObjectType -eq 'ServicePrincipal' -and $Scope -eq $script:RgScope }
            Should -Invoke New-AzRoleAssignment -Times 1 -Exactly -ParameterFilter { $RoleDefinitionName -eq 'Azure Connected Machine Resource Administrator' }
        }
        It 'a user principal is looked up by name and passed as User' {
            Mock Get-AzADUser { [pscustomobject]@{ Id = $global:AzlDraUser } }
            $null = Invoke-RoleRun (New-InfraFile) @{ RoleSet = 'Deployment'; PrincipalName = 'someone@example.invalid'; PrincipalType = 'User' }
            Should -Invoke New-AzRoleAssignment -Times 6 -Exactly -ParameterFilter { $ObjectId -eq $global:AzlDraUser -and $ObjectType -eq 'User' }
        }
        It 'HciResourceProvider looks the principal up by its public application id' {
            $r = Invoke-RoleRun (New-InfraFile) @{ RoleSet = 'HciResourceProvider' }
            $r.ExitCode | Should -Be 0 -Because $r.Text
            Should -Invoke Get-AzADServicePrincipal -Times 1 -Exactly -ParameterFilter { $ApplicationId -eq '1412d89f-b8a8-4111-b4fd-e82905cbd85d' }
            Should -Invoke New-AzRoleAssignment -Times 1 -Exactly -ParameterFilter { $ObjectId -eq $global:AzlDraRp -and $RoleDefinitionName -eq 'Azure Connected Machine Resource Manager' }
        }
        It 'HciResourceProvider fails when the service principal is not in the tenant' {
            Mock Get-AzADServicePrincipal { @() }
            (Invoke-RoleRun (New-InfraFile) @{ RoleSet = 'HciResourceProvider' }).ExitCode | Should -Be 1
        }
        It 'ArbDeployment gives the six AVM roles at the subscription' {
            $r = Invoke-RoleRun (New-InfraFile) @{ RoleSet = 'ArbDeployment'; PrincipalObjectId = [guid]::NewGuid().ToString(); PrincipalType = 'ServicePrincipal' }
            $r.Result.Assigned | Should -Be 6
            Should -Invoke New-AzRoleAssignment -Times 6 -Exactly -ParameterFilter { $Scope -eq $script:SubScope }
        }
    }

    Context 'the TerraformState set' {
        It 'assigns the blob data role on the state account of devops.state, in its own subscription' {
            $file = New-InfraFile
            Add-Content -LiteralPath $file -Value (ConvertTo-Yaml ([ordered]@{ devops = @{ state = @{ subscription_id = $global:AzlDraUser; resource_group = 'rg-state'; storage_account = 'stcontosostate01' } } }))
            $r = Invoke-RoleRun $file @{ RoleSet = 'TerraformState' }
            $r.ExitCode | Should -Be 0 -Because $r.Text
            Should -Invoke New-AzRoleAssignment -Times 1 -Exactly -ParameterFilter {
                $RoleDefinitionName -eq 'Storage Blob Data Contributor' -and $ObjectId -eq $global:AzlDraPrincipal -and
                $Scope -eq "/subscriptions/$($global:AzlDraUser)/resourceGroups/rg-state/providers/Microsoft.Storage/storageAccounts/stcontosostate01"
            }
        }
        It 'stops when the file does not name the state account' { (Invoke-RoleRun (New-InfraFile) @{ RoleSet = 'TerraformState' }).ExitCode | Should -Be 2 }
    }

    Context 'the ZtpKeyVault set (simplified provisioning only)' {
        BeforeAll {
            function New-ZtpFile([string]$OsInstall) {
                $file = New-InfraFile
                Add-Content -LiteralPath $file -Value (ConvertTo-Yaml ([ordered]@{
                            scenario     = @{ os_install = $OsInstall }
                            provisioning = @{ simplified = @{ admin = @{ password = 'keyvault://kv-contoso-01/admin' } } }
                            key_vaults   = @(@{ name = 'kv-contoso-01'; subscription_id = $global:AzlDraUser; resource_group = 'rg-vault' })
                        }))
                $file
            }
        }
        It 'assigns one conditioned role on the vault of the administrator secret' {
            $r = Invoke-RoleRun (New-ZtpFile 'simplified') @{ RoleSet = 'ZtpKeyVault' }
            $r.ExitCode | Should -Be 0 -Because $r.Text
            Should -Invoke New-AzRoleAssignment -Times 1 -Exactly -ParameterFilter {
                $RoleDefinitionName -eq 'Role Based Access Control Administrator' -and $Scope -eq "/subscriptions/$($global:AzlDraUser)/resourceGroups/rg-vault/providers/Microsoft.KeyVault/vaults/kv-contoso-01" -and
                $ConditionVersion -eq '2.0' -and $Condition -match 'f58310d9-a9f6-439a-9e8d-f62e7b41a168' -and $Condition -match "GuidNotEquals \{$($global:AzlDraPrincipal)\}"
            }
        }
        It 'assigns nothing when the machines are not installed with simplified provisioning' {
            $r = Invoke-RoleRun (New-ZtpFile 'oem') @{ RoleSet = 'ZtpKeyVault' }
            $r.ExitCode | Should -Be 0 -Because $r.Text
            $r.Text | Should -Match 'simplified provisioning \(ZTP\) only'
            Should -Invoke New-AzRoleAssignment -Times 0 -Exactly
        }
    }

    Context 'input problems (exit 2) and preconditions (exit 1)' {
        It 'no principal in the file or the parameters' {
            $r = Invoke-RoleRun (New-InfraFile -WithObjectId $false) @{ RoleSet = 'Deployment' }
            $r.ExitCode | Should -Be 2
            Should -Invoke New-AzRoleAssignment -Times 0 -Exactly
        }
        It 'a principal object id that is not a GUID' { (Invoke-RoleRun (New-InfraFile) @{ RoleSet = 'Deployment'; PrincipalObjectId = 'nope'; PrincipalType = 'User' }).ExitCode | Should -Be 2 }
        It 'a scope that is not a subscription or resource group' { (Invoke-RoleRun (New-InfraFile) @{ RoleSet = 'Deployment'; Scope = '/providers/Microsoft.Management/managementGroups/x' }).ExitCode | Should -Be 2 }
        It 'a principal name that matches two principals' {
            Mock Get-AzADServicePrincipal { @([pscustomobject]@{ Id = 'a'; DisplayName = $DisplayName }, [pscustomobject]@{ Id = 'b'; DisplayName = $DisplayName }) }
            (Invoke-RoleRun (New-InfraFile) @{ RoleSet = 'Deployment'; PrincipalName = 'dup'; PrincipalType = 'ServicePrincipal' }).ExitCode | Should -Be 1
        }
        It 'not signed in, and the wrong tenant' {
            Mock Get-AzContext { $null }
            (Invoke-RoleRun (New-InfraFile) @{ RoleSet = 'Deployment' }).ExitCode | Should -Be 1
            Mock Get-AzContext { [pscustomobject]@{ Tenant = [pscustomobject]@{ Id = [guid]::NewGuid().ToString() } } }
            (Invoke-RoleRun (New-InfraFile) @{ RoleSet = 'Deployment' }).ExitCode | Should -Be 1
        }
    }
}
