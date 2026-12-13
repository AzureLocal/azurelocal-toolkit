#Requires -Version 7.0
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
# The parked PIM and Conditional Access scripts (DC-059) read infrastructure.yml through -InfrastructureFile and say which key is absent.
# Offline: only files in TestDrive are read.
# Run: Import-Module Pester -RequiredVersion 5.9.1; Invoke-Pester ./tests/deferred/PimConditionalAccess.Tests.ps1
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Pester scopes.')]
param()

BeforeAll {
    $script:Repo = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..'))
    $script:Task = [IO.Path]::Combine($script:Repo, 'scripts', 'deferred', 'pim-conditional-access', 'phase-05-identity-security', 'task-01-pim-conditional-access')
    Import-Module ([IO.Path]::Combine($script:Task, 'powershell', 'AzlPimConditionalAccess.psm1')) -Force
    $script:Groups = [ordered]@{ name = 'grp-iic-azl-operators' }, [ordered]@{ name = 'grp-iic-azl-breakglass' }
    function New-Infra([object[]]$Pim, [object[]]$Policies) {
        $entra = [ordered]@{ groups = $script:Groups }
        if ($null -ne $Pim) { $entra.pim = [ordered]@{ eligible_assignments = $Pim } }
        if ($null -ne $Policies) { $entra.conditional_access = [ordered]@{ policies = $Policies } }
        [ordered]@{ identity = [ordered]@{ entra = $entra } }
    }
    function New-InfraFile([string]$Text) { $p = Join-Path $TestDrive ([guid]::NewGuid().ToString('N') + '.yml'); [IO.File]::WriteAllText($p, $Text); $p }
    $script:Scripts = @(
        [IO.Path]::Combine($script:Task, 'powershell', 'Invoke-PimConditionalAccess-Orchestrated.ps1'),
        [IO.Path]::Combine($script:Task, 'azurecli', 'az-configure-pim-conditional-access.ps1'))
}

Describe 'Get-AzlPimConditionalAccessPlan' {
    It 'says which key is absent when neither section is there' {
        $plan = Get-AzlPimConditionalAccessPlan -Infrastructure ([ordered]@{ identity = [ordered]@{ entra = [ordered]@{ groups = $script:Groups } } })
        $plan.HasWork | Should -BeFalse
        $plan.Problems | Should -HaveCount 0
        ($plan.Notes -join ' ') | Should -Match 'identity\.entra\.pim\.eligible_assignments is absent'
        ($plan.Notes -join ' ') | Should -Match 'identity\.entra\.conditional_access\.policies is absent'
    }
    It 'copes with a file that has no identity section at all' {
        $plan = Get-AzlPimConditionalAccessPlan -Infrastructure ([ordered]@{})
        $plan.HasWork | Should -BeFalse
        $plan.Notes | Should -HaveCount 2
    }
    It 'plans a valid assignment and a valid policy' {
        $plan = Get-AzlPimConditionalAccessPlan -Infrastructure (New-Infra @([ordered]@{ group = 'grp-iic-azl-operators'; role = 'Security Reader' }) @([ordered]@{ name = 'CA-1'; state = 'enabled'; include_groups = @('grp-iic-azl-operators'); exclude_groups = @('grp-iic-azl-breakglass') }))
        $plan.HasWork | Should -BeTrue
        $plan.Problems | Should -HaveCount 0
        $plan.Notes | Should -HaveCount 0
    }
    It 'reports a group that is not listed, a missing role and a duplicate policy name' {
        $plan = Get-AzlPimConditionalAccessPlan -Infrastructure (New-Infra @([ordered]@{ group = 'grp-unknown'; role = '' }) @(
                [ordered]@{ name = 'CA-1'; include_groups = @('grp-iic-azl-operators') },
                [ordered]@{ name = 'ca-1'; include_groups = @('grp-iic-azl-operators') }))
        ($plan.Problems -join "`n") | Should -Match "group 'grp-unknown' is not listed"
        ($plan.Problems -join "`n") | Should -Match 'role is missing'
        ($plan.Problems -join "`n") | Should -Match 'used twice'
    }
    It 'refuses an enforced policy that excludes nobody' {
        $plan = Get-AzlPimConditionalAccessPlan -Infrastructure (New-Infra $null @([ordered]@{ name = 'CA-1'; state = 'enabled'; include_groups = @('grp-iic-azl-operators') }))
        ($plan.Problems -join "`n") | Should -Match 'break-glass'
    }
    It 'accepts a report-only policy that excludes nobody' {
        $plan = Get-AzlPimConditionalAccessPlan -Infrastructure (New-Infra $null @([ordered]@{ name = 'CA-1'; include_groups = @('grp-iic-azl-operators') }))
        $plan.Problems | Should -HaveCount 0
    }
}

BeforeDiscovery {
    $task = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..', 'scripts', 'deferred', 'pim-conditional-access', 'phase-05-identity-security', 'task-01-pim-conditional-access'))
    $script:Cases = @(
        @{ Path = [IO.Path]::Combine($task, 'powershell', 'Invoke-PimConditionalAccess-Orchestrated.ps1') },
        @{ Path = [IO.Path]::Combine($task, 'azurecli', 'az-configure-pim-conditional-access.ps1') })
}

Describe 'The two scripts' -ForEach $script:Cases {
    It 'take -InfrastructureFile and no -ConfigPath' {
        $text = Get-Content -LiteralPath $Path -Raw
        $text | Should -Match '\$InfrastructureFile'
        $text | Should -Not -Match 'ConfigPath'
        $text | Should -Match '(?m)^#Requires -Version 7\.0'
        $text | Should -Match 'Set-StrictMode -Version Latest'
        $text | Should -Match "\`$ErrorActionPreference = 'Stop'"
    }
    It 'exit 0 with a clear message when the sections are absent' {
        $f = New-InfraFile "identity:`n  entra:`n    groups:`n      - name: grp-iic-azl-operators`n"
        $out = & pwsh -NoProfile -File $Path -InfrastructureFile $f 2>&1 | Out-String
        $LASTEXITCODE | Should -Be 0
        $out | Should -Match 'identity\.entra\.pim\.eligible_assignments is absent'
    }
    It 'show the plan under -WhatIf and exit 0' {
        $f = New-InfraFile "identity:`n  entra:`n    groups:`n      - name: grp-iic-azl-operators`n    pim:`n      eligible_assignments:`n        - group: grp-iic-azl-operators`n          role: Security Reader`n"
        $out = & pwsh -NoProfile -File $Path -InfrastructureFile $f -WhatIf 2>&1 | Out-String
        $LASTEXITCODE | Should -Be 0
        $out | Should -Match "\[plan\] PIM: group 'grp-iic-azl-operators'"
    }
    It 'end with exit 3 and change nothing when asked to apply' {
        $f = New-InfraFile "identity:`n  entra:`n    groups:`n      - name: grp-iic-azl-operators`n    pim:`n      eligible_assignments:`n        - group: grp-iic-azl-operators`n          role: Security Reader`n"
        $out = & pwsh -NoProfile -File $Path -InfrastructureFile $f 2>&1 | Out-String
        $LASTEXITCODE | Should -Be 3
        $out | Should -Match 'NOT IMPLEMENTED'
    }
    It 'exit 2 for a group that is not listed' {
        $f = New-InfraFile "identity:`n  entra:`n    pim:`n      eligible_assignments:`n        - group: grp-unknown`n          role: Security Reader`n"
        $null = & pwsh -NoProfile -File $Path -InfrastructureFile $f 2>&1
        $LASTEXITCODE | Should -Be 2
    }
}
