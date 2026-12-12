#Requires -Version 7.0
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }, powershell-yaml
# config/azure/policy/definitions/enable-rdp-azure-local-nodes.json and scripts/common/utilities/tools/New-RdpRemediationPolicy.ps1.
# Every Az cmdlet is mocked: no Azure, no tenant, no sign-in is used. Ids are generated per run.
# Run: Import-Module Pester -RequiredVersion 5.9.1; Invoke-Pester ./tests/utilities/RdpRemediationPolicy.Tests.ps1
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'A Pester mock body runs in the scope of the script under test; a global is how the test hands it the ids.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Pester scopes.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test helpers build in-memory fakes.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Stub parameters mirror the Az cmdlets.')]
param()

BeforeAll {
    $repo = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..'))
    $script:Script = [IO.Path]::Combine($repo, 'scripts', 'common', 'utilities', 'tools', 'New-RdpRemediationPolicy.ps1')
    $script:DefinitionFile = [IO.Path]::Combine($repo, 'config', 'azure', 'policy', 'definitions', 'enable-rdp-azure-local-nodes.json')
    Import-Module powershell-yaml

    function Get-AzContext { [CmdletBinding()] param() }
    function Set-AzContext { [CmdletBinding()] param([string]$SubscriptionId, [string]$Tenant) }
    function Get-AzPolicyDefinition { [CmdletBinding()] param([string]$Name, [string]$SubscriptionId) }
    function New-AzPolicyDefinition { [CmdletBinding()] param([string]$Name, [string]$DisplayName, [string]$Description, [string]$Policy, [string]$Parameter, [string]$Metadata, [string]$Mode, [string]$SubscriptionId) }
    function Set-AzPolicyDefinition { [CmdletBinding()] param([string]$Name, [string]$DisplayName, [string]$Description, [string]$Policy, [string]$Parameter, [string]$Metadata, [string]$Mode, [string]$SubscriptionId) }
    function Get-AzPolicyAssignment { [CmdletBinding()] param([string]$Scope, [string]$Name) }
    function New-AzPolicyAssignment { [CmdletBinding()] param([string]$Name, [string]$DisplayName, [string]$Scope, [object]$PolicyDefinition, [string]$IdentityType, [string]$Location, [string]$EnforcementMode, [hashtable]$PolicyParameterObject) }
    function Get-AzRoleAssignment { [CmdletBinding()] param([string]$ObjectId, [string]$RoleDefinitionId, [string]$Scope) }
    function New-AzRoleAssignment { [CmdletBinding()] param([string]$ObjectId, [string]$ObjectType, [string]$RoleDefinitionId, [string]$Scope) }
    function Start-AzPolicyRemediation { [CmdletBinding()] param([string]$Name, [string]$Scope, [string]$PolicyAssignmentId) }

    $global:RdpTestTenant = [guid]::NewGuid().ToString()
    $global:RdpTestSub = [guid]::NewGuid().ToString()
    $global:RdpTestPrincipal = [guid]::NewGuid().ToString()

    function New-InfraFile {
        param([hashtable]$Azure = @{})
        $az = [ordered]@{ tenant_id = $global:RdpTestTenant; subscription_id = $global:RdpTestSub; location = 'testregion'; resource_group = 'rg-test-01' }
        foreach ($k in $Azure.Keys) { if ($null -eq $Azure[$k]) { $az.Remove($k) } else { $az[$k] = $Azure[$k] } }
        $file = Join-Path $TestDrive "infra-$([guid]::NewGuid().ToString('N').Substring(0, 6)).yml"
        Set-Content -LiteralPath $file -Value (ConvertTo-Yaml ([ordered]@{ azure = $az }))
        $file
    }
    function Invoke-Rdp([string]$File, [hashtable]$Extra = @{}) {
        $global:LASTEXITCODE = $null
        $arguments = @{ InfrastructureFile = $File } + $Extra
        $all = & $script:Script @arguments 6>&1 3>&1 2>&1
        [pscustomobject]@{
            ExitCode = $global:LASTEXITCODE
            Rows     = @($all | Where-Object { $_.PSObject.Properties['Step'] })
            Text     = (@($all | Where-Object { $_ -is [Management.Automation.InformationRecord] -or $_ -is [Management.Automation.WarningRecord] -or $_ -is [Management.Automation.ErrorRecord] } | ForEach-Object { "$_" }) -join "`n")
        }
    }
}

Describe 'enable-rdp-azure-local-nodes.json' {
    BeforeAll {
        $script:Raw = Get-Content -LiteralPath $script:DefinitionFile -Raw
        $script:Def = $script:Raw | ConvertFrom-Json -AsHashtable -Depth 50
        $script:Props = $script:Def['properties']
    }
    It 'is valid JSON with the policy definition parts' {
        { $script:Raw | ConvertFrom-Json -Depth 50 } | Should -Not -Throw
        $script:Props['policyType'] | Should -Be 'Custom'
        $script:Props['mode'] | Should -Be 'Indexed'
        $script:Props['displayName'] | Should -Not -BeNullOrEmpty
        $script:Props['policyRule'] | Should -Not -BeNullOrEmpty
    }
    It 'targets Arc-enabled machines' {
        (@($script:Props['policyRule']['if']['allOf']) | Where-Object { $_['field'] -eq 'type' })['equals'] | Should -Be 'Microsoft.HybridCompute/machines'
    }
    It 'has the effect, runCommandName and timeoutInSeconds parameters with defaults' {
        $p = $script:Props['parameters']
        $p.Keys | Should -Contain 'effect'
        $p.Keys | Should -Contain 'runCommandName'
        $p.Keys | Should -Contain 'timeoutInSeconds'
        $p['effect']['allowedValues'] | Should -Contain 'DeployIfNotExists'
        $p['effect']['allowedValues'] | Should -Contain 'Disabled'
        $p['effect']['defaultValue'] | Should -Be 'DeployIfNotExists'
        $p['runCommandName']['defaultValue'] | Should -Not -BeNullOrEmpty
        $p['timeoutInSeconds']['defaultValue'] | Should -BeOfType [ValueType]
    }
    It 'uses deployIfNotExists on the Run Command resource with a role that may write it' {
        $then = $script:Props['policyRule']['then']
        $then['effect'] | Should -Be "[parameters('effect')]"
        $then['details']['type'] | Should -Be 'Microsoft.HybridCompute/machines/runCommands'
        $then['details']['name'] | Should -Be "[parameters('runCommandName')]"
        @($then['details']['roleDefinitionIds']).Count | Should -BeGreaterThan 0
        foreach ($r in $then['details']['roleDefinitionIds']) { $r | Should -Match '^/providers/Microsoft\.Authorization/roleDefinitions/[0-9a-f-]{36}$' }
    }
    It 'deploys a runCommands resource whose names match the template parameters' {
        $dep = $script:Props['policyRule']['then']['details']['deployment']['properties']
        $dep['mode'] | Should -Be 'incremental'
        $res = @($dep['template']['resources'])[0]
        $res['type'] | Should -Be 'Microsoft.HybridCompute/machines/runCommands'
        $res['name'] | Should -Be "[concat(parameters('machineName'), '/', parameters('runCommandName'))]"
        foreach ($k in $dep['parameters'].Keys) { $dep['template']['parameters'].Keys | Should -Contain $k }
        foreach ($k in $dep['template']['parameters'].Keys) { $dep['parameters'].Keys | Should -Contain $k }
        $dep['parameters']['machineName']['value'] | Should -Be "[field('name')]"
    }
    It 'runs a script that parses, enables Remote Desktop and changes no firewall scope' {
        $dep = $script:Props['policyRule']['then']['details']['deployment']['properties']
        $body = [string](@($dep['template']['resources'])[0]['properties']['source']['script'])
        $errors = $null
        $null = [Management.Automation.Language.Parser]::ParseInput($body, [ref]$null, [ref]$errors)
        $errors | Should -BeNullOrEmpty
        $body | Should -Match 'Enable-ASRemoteDesktop'
        $body | Should -Match 'fDenyTSConnections'
        $body | Should -Not -Match 'RemoteAddress|Set-NetFirewallRule|New-NetFirewallRule|Disable-NetFirewallRule'
    }
    It 'holds no subscription, tenant or secret' {
        $script:Raw | Should -Not -Match '/subscriptions/'
        $script:Raw | Should -Not -Match '(?i)password|secret|token|sig='
    }
}

Describe 'New-RdpRemediationPolicy.ps1' {
    AfterAll { Remove-Variable -Name RdpTestTenant, RdpTestSub, RdpTestPrincipal -Scope Global -ErrorAction SilentlyContinue }

    It 'carries the HCS script header' {
        $text = Get-Content -LiteralPath $script:Script -Raw
        $text | Should -Match '(?m)^#Requires -Version 7\.0'
        $text | Should -Match 'Set-StrictMode -Version Latest'
        $text | Should -Match "\`$ErrorActionPreference = 'Stop'"
        $tokens = $null; $errors = $null
        $ast = [Management.Automation.Language.Parser]::ParseFile($script:Script, [ref]$tokens, [ref]$errors)
        $errors | Should -BeNullOrEmpty
        $ast.ParamBlock.Attributes.NamedArguments.ArgumentName | Should -Contain 'SupportsShouldProcess'
        ($ast.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -eq 'InfrastructureFile' }).Attributes.NamedArguments.ArgumentName | Should -Contain 'Mandatory'
    }
    It 'holds no subscription, tenant or region literal' {
        $text = Get-Content -LiteralPath $script:Script -Raw
        $text | Should -Not -Match '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}'
    }

    Context 'with Azure mocked' {
        BeforeEach {
            Mock Get-AzContext { [pscustomobject]@{ Tenant = [pscustomobject]@{ Id = $global:RdpTestTenant }; Subscription = [pscustomobject]@{ Id = $global:RdpTestSub } } }
            Mock Set-AzContext { }
            Mock Get-AzPolicyDefinition { $null }
            Mock New-AzPolicyDefinition { [pscustomobject]@{ Name = $Name } }
            Mock Set-AzPolicyDefinition { [pscustomobject]@{ Name = $Name } }
            Mock Get-AzPolicyAssignment { $null }
            Mock New-AzPolicyAssignment { [pscustomobject]@{ Name = $Name; Scope = $Scope; Identity = [pscustomobject]@{ PrincipalId = $global:RdpTestPrincipal } } }
            Mock Get-AzRoleAssignment { @() }
            Mock New-AzRoleAssignment { [pscustomobject]@{ } }
            Mock Start-AzPolicyRemediation { [pscustomobject]@{ } }
        }

        It 'WhatIf creates nothing and needs no sign-in' {
            $r = Invoke-Rdp (New-InfraFile) @{ WhatIf = $true; StartRemediation = $true }
            $r.ExitCode | Should -Be 0
            Should -Invoke New-AzPolicyDefinition -Times 0 -Exactly
            Should -Invoke Set-AzPolicyDefinition -Times 0 -Exactly
            Should -Invoke New-AzPolicyAssignment -Times 0 -Exactly
            Should -Invoke New-AzRoleAssignment -Times 0 -Exactly
            Should -Invoke Start-AzPolicyRemediation -Times 0 -Exactly
            Should -Invoke Get-AzContext -Times 0 -Exactly
            @($r.Rows.Action | Sort-Object -Unique) | Should -Contain 'WouldCreate'
            @($r.Rows | Where-Object Action -Match '^(Created|Granted|Started)$').Count | Should -Be 0
        }
        It 'creates the definition, the assignment on the resource group and the role assignment' {
            $r = Invoke-Rdp (New-InfraFile)
            $r.ExitCode | Should -Be 0
            Should -Invoke New-AzPolicyDefinition -Times 1 -Exactly
            Should -Invoke New-AzPolicyAssignment -Times 1 -Exactly -ParameterFilter { $Scope -eq "/subscriptions/$($global:RdpTestSub)/resourceGroups/rg-test-01" -and $IdentityType -eq 'SystemAssigned' -and $Location -eq 'testregion' }
            Should -Invoke New-AzRoleAssignment -Times 1 -Exactly -ParameterFilter { $ObjectId -eq $global:RdpTestPrincipal }
            Should -Invoke Start-AzPolicyRemediation -Times 0 -Exactly
        }
        It 'assigns on the subscription with -ScopeLevel Subscription and passes -RunCommandName' {
            $r = Invoke-Rdp (New-InfraFile) @{ ScopeLevel = 'Subscription'; RunCommandName = 'Enable-RDP-v2' }
            $r.ExitCode | Should -Be 0
            Should -Invoke New-AzPolicyAssignment -Times 1 -Exactly -ParameterFilter { $Scope -eq "/subscriptions/$($global:RdpTestSub)" -and $PolicyParameterObject['runCommandName'] -eq 'Enable-RDP-v2' }
        }
        It 'starts the remediation task on request' {
            $r = Invoke-Rdp (New-InfraFile) @{ StartRemediation = $true }
            $r.ExitCode | Should -Be 0
            Should -Invoke Start-AzPolicyRemediation -Times 1 -Exactly
        }
        It 'is idempotent: an existing assignment and role are kept, the definition is updated' {
            Mock Get-AzPolicyDefinition { [pscustomobject]@{ Name = 'x' } }
            Mock Get-AzPolicyAssignment { [pscustomobject]@{ Name = 'x'; Scope = "/subscriptions/$($global:RdpTestSub)/resourceGroups/rg-test-01"; Identity = [pscustomobject]@{ PrincipalId = $global:RdpTestPrincipal } } }
            Mock Get-AzRoleAssignment { @([pscustomobject]@{ }) }
            $r = Invoke-Rdp (New-InfraFile)
            $r.ExitCode | Should -Be 0
            Should -Invoke New-AzPolicyDefinition -Times 0 -Exactly
            Should -Invoke Set-AzPolicyDefinition -Times 1 -Exactly
            Should -Invoke New-AzPolicyAssignment -Times 0 -Exactly
            Should -Invoke New-AzRoleAssignment -Times 0 -Exactly
        }
        It 'skips the role assignment with -SkipRoleAssignment' {
            $null = Invoke-Rdp (New-InfraFile) @{ SkipRoleAssignment = $true }
            Should -Invoke New-AzRoleAssignment -Times 0 -Exactly
        }
        It 'exits 1 when signed in to another tenant, creating nothing' {
            Mock Get-AzContext { [pscustomobject]@{ Tenant = [pscustomobject]@{ Id = [guid]::NewGuid().ToString() }; Subscription = [pscustomobject]@{ Id = $global:RdpTestSub } } }
            $r = Invoke-Rdp (New-InfraFile)
            $r.ExitCode | Should -Be 1
            Should -Invoke New-AzPolicyDefinition -Times 0 -Exactly
        }
        It 'exits 2 when azure.location is missing, sending nothing' {
            $r = Invoke-Rdp (New-InfraFile @{ location = $null })
            $r.ExitCode | Should -Be 2
            Should -Invoke Get-AzContext -Times 0 -Exactly
        }
        It 'exits 2 when azure.subscription_id is the all-zero placeholder' {
            $r = Invoke-Rdp (New-InfraFile @{ subscription_id = [guid]::Empty.ToString() })
            $r.ExitCode | Should -Be 2
        }
    }
}
