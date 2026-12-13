#Requires -Version 7.0
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
# Initialize-InfrastructureForZtp.ps1 / AzlInfrastructurePreparation.psm1 (DC-138): the ordered steps, offline. The validator, the registry
# check and the discovery updater are mocked; the tests touch only files in TestDrive and use no network.
# Run: Import-Module Pester -RequiredVersion 5.9.1; Invoke-Pester ./tests/infrastructure/InfrastructurePreparation.Tests.ps1
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Pester scopes.')]
param()

BeforeAll {
    $script:Repo = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..'))
    Import-Module ([IO.Path]::Combine($script:Repo, 'scripts', 'common', 'infrastructure', 'AzlInfrastructurePreparation.psm1')) -Force
    $script:Script = [IO.Path]::Combine($script:Repo, 'scripts', 'common', 'infrastructure', 'Initialize-InfrastructureForZtp.ps1')
    function New-Finding([string]$Severity, [string]$Id = 'AZL-999') { [pscustomobject]@{ Id = $Id; Severity = $Severity; Path = 'x.y'; Message = 'a finding'; LearnUrl = '' } }
    function New-File([string]$Text) {
        $p = Join-Path $TestDrive ([guid]::NewGuid().ToString('N') + '.yml')
        [IO.File]::WriteAllText($p, $Text)
        $p
    }
    $script:Content = "_metadata:`n  schema_version: `"5.6.43`"`n  scope: ztp`n"
}

Describe 'Test-AzlInfrastructureBlank' {
    It 'is true for an empty file and for comments only' {
        Test-AzlInfrastructureBlank -Path (New-File '') | Should -BeTrue
        Test-AzlInfrastructureBlank -Path (New-File "# a comment`n---`n`n") | Should -BeTrue
    }
    It 'is false for a file with a key' {
        Test-AzlInfrastructureBlank -Path (New-File $script:Content) | Should -BeFalse
    }
}

Describe 'Invoke-AzlInfrastructurePreparation' {
    BeforeEach {
        Mock -ModuleName AzlInfrastructurePreparation Test-AzlInfrastructure { @() }
        Mock -ModuleName AzlInfrastructurePreparation Get-AzlRegistryVersion { '5.6.44' }
        Mock -ModuleName AzlInfrastructurePreparation Get-AzlRegistryGap { [pscustomobject]@{ Missing = 0; Conflict = 0 } }
        Mock -ModuleName AzlInfrastructurePreparation Invoke-AzlDiscoveryWriteBack { [pscustomobject]@{ ExitCode = 0; Output = @('ok') } }
        $script:Disc = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $script:Disc | Out-Null
        [IO.File]::WriteAllText((Join-Path $script:Disc 'hardware-inventory-1.json'), '{}')
    }

    It 'fails the Read step for a file that does not exist and runs nothing else' {
        $r = Invoke-AzlInfrastructurePreparation -InfrastructureFile (Join-Path $TestDrive 'missing.yml')
        $r.Passed | Should -BeFalse
        $r.Steps | Should -HaveCount 1
        $r.Steps[0].Status | Should -Be 'Fail'
        Should -Invoke -ModuleName AzlInfrastructurePreparation Test-AzlInfrastructure -Times 0 -Exactly
    }

    It 'fails a blank file, names the way out and does not validate it' {
        $f = New-File ''
        $r = Invoke-AzlInfrastructurePreparation -InfrastructureFile $f
        $r.Passed | Should -BeFalse
        $r.Steps[0].Detail | Should -Match 'blank'
        $r.Steps[0].Detail | Should -Match 'SeedFromExample'
        Should -Invoke -ModuleName AzlInfrastructurePreparation Test-AzlInfrastructure -Times 0 -Exactly
        (Get-Content -LiteralPath $f -Raw) | Should -BeNullOrEmpty
    }

    It 'leaves a blank file blank under -WhatIf with -SeedFromExample' {
        $f = New-File ''
        $r = Invoke-AzlInfrastructurePreparation -InfrastructureFile $f -SeedFromExample -WhatIf
        $r.Passed | Should -BeFalse
        (Get-Content -LiteralPath $f -Raw) | Should -BeNullOrEmpty
    }

    It 'starts a blank file from the ZTP example with -SeedFromExample' {
        $f = New-File ''
        $r = Invoke-AzlInfrastructurePreparation -InfrastructureFile $f -SeedFromExample -SkipRegistryCheck -DiscoveryPath (Join-Path $TestDrive 'none')
        (Get-Content -LiteralPath $f -Raw) | Should -Match '_metadata'
        $r.Steps[0].Status | Should -Be 'Warn'
        Should -Invoke -ModuleName AzlInfrastructurePreparation Test-AzlInfrastructure -Times 2 -Exactly
    }

    It 'passes every step for a clean file and writes the discovered values only with -Apply' {
        $f = New-File $script:Content
        $r = Invoke-AzlInfrastructurePreparation -InfrastructureFile $f -DiscoveryPath $script:Disc -Apply
        $r.Passed | Should -BeTrue
        @($r.Steps | Where-Object Status -EQ 'Fail') | Should -HaveCount 0
        $r.Steps.Step | Should -Be @('1 Read', '2 Validate', '3 Registry', '4 Discovery', '5 Validate (after discovery)', '6 Scope')
        Should -Invoke -ModuleName AzlInfrastructurePreparation Invoke-AzlDiscoveryWriteBack -Times 1 -Exactly -ParameterFilter { $Apply }
    }

    It 'previews the discovery step without -Apply' {
        $f = New-File $script:Content
        $r = Invoke-AzlInfrastructurePreparation -InfrastructureFile $f -DiscoveryPath $script:Disc
        $r.Steps[3].Detail | Should -Match 'nothing written'
        Should -Invoke -ModuleName AzlInfrastructurePreparation Invoke-AzlDiscoveryWriteBack -Times 1 -Exactly -ParameterFilter { -not $Apply }
    }

    It 'previews the discovery step under -WhatIf even with -Apply' {
        $f = New-File $script:Content
        $r = Invoke-AzlInfrastructurePreparation -InfrastructureFile $f -DiscoveryPath $script:Disc -Apply -WhatIf
        $r.Steps[3].Detail | Should -Match 'nothing written'
        Should -Invoke -ModuleName AzlInfrastructurePreparation Invoke-AzlDiscoveryWriteBack -Times 1 -Exactly -ParameterFilter { -not $Apply }
    }

    It 'skips the discovery step when there is no discovery output' {
        $f = New-File $script:Content
        $r = Invoke-AzlInfrastructurePreparation -InfrastructureFile $f -DiscoveryPath (Join-Path $TestDrive 'nowhere')
        $r.Steps[3].Status | Should -Be 'Skipped'
        Should -Invoke -ModuleName AzlInfrastructurePreparation Invoke-AzlDiscoveryWriteBack -Times 0 -Exactly
    }

    It 'fails when the updater exits non-zero' {
        Mock -ModuleName AzlInfrastructurePreparation Invoke-AzlDiscoveryWriteBack { [pscustomobject]@{ ExitCode = 1; Output = @('a value cannot be placed') } }
        $r = Invoke-AzlInfrastructurePreparation -InfrastructureFile (New-File $script:Content) -DiscoveryPath $script:Disc -Apply
        $r.Passed | Should -BeFalse
        $r.Steps[3].Status | Should -Be 'Fail'
        $r.Steps[3].Detail | Should -Match 'exit code 1'
    }

    It 'lists the errors still open after discovery' {
        Mock -ModuleName AzlInfrastructurePreparation Test-AzlInfrastructure { @((New-Finding 'error' 'AZL-001'), (New-Finding 'warning')) }
        $r = Invoke-AzlInfrastructurePreparation -InfrastructureFile (New-File $script:Content) -DiscoveryPath $script:Disc -Apply
        $r.Passed | Should -BeFalse
        $r.Open | Should -HaveCount 1
        $r.Open[0].Id | Should -Be 'AZL-001'
        $r.Steps[1].Detail | Should -Match '1 error'
    }

    It 'fails the Registry step when the file is newer than the registry' {
        Mock -ModuleName AzlInfrastructurePreparation Get-AzlRegistryVersion { '5.6.1' }
        $r = Invoke-AzlInfrastructurePreparation -InfrastructureFile (New-File $script:Content) -DiscoveryPath $script:Disc
        $r.Steps[2].Status | Should -Be 'Fail'
        $r.Steps[2].Detail | Should -Match 'newer than the registry'
    }

    It 'fails the Registry step when the registry and the schema differ' {
        Mock -ModuleName AzlInfrastructurePreparation Get-AzlRegistryGap { [pscustomobject]@{ Missing = 2; Conflict = 0 } }
        $r = Invoke-AzlInfrastructurePreparation -InfrastructureFile (New-File $script:Content) -DiscoveryPath $script:Disc
        $r.Steps[2].Status | Should -Be 'Fail'
    }

    It 'skips the Registry step with -SkipRegistryCheck' {
        $r = Invoke-AzlInfrastructurePreparation -InfrastructureFile (New-File $script:Content) -DiscoveryPath $script:Disc -SkipRegistryCheck
        $r.Steps[2].Status | Should -Be 'Skipped'
        Should -Invoke -ModuleName AzlInfrastructurePreparation Get-AzlRegistryGap -Times 0 -Exactly
    }

    It 'warns about a planning scope' {
        $f = New-File "_metadata:`n  schema_version: `"5.6.43`"`n  scope: trailwright`n"
        $r = Invoke-AzlInfrastructurePreparation -InfrastructureFile $f -DiscoveryPath $script:Disc
        $r.Steps[-1].Status | Should -Be 'Warn'
        $r.Steps[-1].Detail | Should -Match 'planning scope'
        $r.Passed | Should -BeTrue
    }
}

Describe 'Initialize-InfrastructureForZtp.ps1' {
    It 'exits 2 for a file that does not exist' {
        $out = & pwsh -NoProfile -File $script:Script -InfrastructureFile (Join-Path $TestDrive 'nope.yml') 2>&1
        $LASTEXITCODE | Should -Be 2
        ($out | Out-String) | Should -Match 'was not found'
    }
    It 'is a PowerShell 7 script with the three standard lines and -WhatIf support' {
        $text = Get-Content -LiteralPath $script:Script -Raw
        $text | Should -Match '(?m)^#Requires -Version 7\.0'
        $text | Should -Match 'Set-StrictMode -Version Latest'
        $text | Should -Match "\`$ErrorActionPreference = 'Stop'"
        $text | Should -Match 'SupportsShouldProcess'
    }
    It 'never calls the network or Azure' {
        $text = (Get-Content -LiteralPath $script:Script -Raw) + (Get-Content -LiteralPath ([IO.Path]::Combine($script:Repo, 'scripts', 'common', 'infrastructure', 'AzlInfrastructurePreparation.psm1')) -Raw)
        $text | Should -Not -Match '(?i)Invoke-RestMethod|Invoke-WebRequest|(?<![\w-])az\s+(keyvault|account|rest|login)|Connect-AzAccount|Get-Az(?!l)'
    }
}
