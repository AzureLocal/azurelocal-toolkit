#Requires -Version 7.0
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
# The Bicep templates of the Azure foundation (src/bicep). The test needs the Bicep CLI (bicep, or az bicep) and runs only offline: it compiles,
# it never deploys, runs a what-if or signs in. It checks that:
#   A  every .bicep file builds with no error and no linter warning, and every .bicepparam file builds against its template;
#   B  all Bicep files are in src/bicep (one Bicep home);
#   C  every param of a template is documented in src/bicep/README.md and the README documents no param that does not exist;
#   D  every infrastructure.yml key named in the README tables or in a description of a template exists in the master registry;
#   E  no parameter or template holds a GUID other than the all-zero placeholder (the role definition IDs of builtin-roles.bicep are Microsoft's);
#   F  every module is used by a scenario template, and every .bicepparam file belongs to a template that exists.
# Without the Bicep CLI the build tests are skipped with a message; the documentation tests (C to F) still run.
# Run: Import-Module Pester -RequiredVersion 5.9.1; Invoke-Pester ./tests/bicep/Bicep.Tests.ps1
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Pester scopes.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Pester blocks.')]
param()

BeforeDiscovery {
    $repo = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..'))
    $bicepRoot = [IO.Path]::Combine($repo, 'src', 'bicep')
    $script:DiscoveredBicep = @(Get-ChildItem -LiteralPath $bicepRoot -Recurse -Filter '*.bicep' -File | ForEach-Object { @{ Name = [IO.Path]::GetRelativePath($bicepRoot, $_.FullName).Replace('\', '/'); Path = $_.FullName } })
    $script:DiscoveredParams = @(Get-ChildItem -LiteralPath $bicepRoot -Recurse -Filter '*.bicepparam' -File | ForEach-Object { @{ Name = [IO.Path]::GetRelativePath($bicepRoot, $_.FullName).Replace('\', '/'); Path = $_.FullName } })
    $script:BicepAvailable = [bool](Get-Command bicep -ErrorAction SilentlyContinue)
    if (-not $script:BicepAvailable -and (Get-Command az -ErrorAction SilentlyContinue)) {
        $null = & az bicep version 2>&1
        $script:BicepAvailable = ($LASTEXITCODE -eq 0)
    }
    $script:SkipBuild = -not $script:BicepAvailable
    if ($script:SkipBuild) { Write-Warning 'The Bicep CLI is not installed (bicep, or az bicep install): the build tests are skipped.' }
}

BeforeAll {
    $script:Repo = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..'))
    $script:BicepRoot = [IO.Path]::Combine($script:Repo, 'src', 'bicep')

    # Runs the Bicep CLI offline; returns exit code and the text of both streams. bicep is used when installed, else az bicep.
    function Invoke-BicepCli {
        param([Parameter(Mandatory)][string[]]$Arguments)
        if (Get-Command bicep -ErrorAction SilentlyContinue) { $output = & bicep @Arguments 2>&1 }
        else { $output = & az bicep @Arguments 2>&1 }
        [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = (($output | ForEach-Object { "$_" }) -join "`n") }
    }

    # A key as the registry writes its path: any [filter] becomes [], and a trailing [] (the list itself) is dropped.
    function ConvertTo-RegistryPath([string]$Key) { ([regex]::Replace($Key, '\[[^\]]*\]', '[]')) -replace '\[\]$', '' }

    Import-Module ([IO.Path]::Combine($script:Repo, 'config', 'variables', 'scripts', 'VariableRegistry.psm1')) -Force
    $script:RegistryPaths = [System.Collections.Generic.HashSet[string]]::new()
    foreach ($r in @(Get-RegistryVariable -Path ([IO.Path]::Combine($script:Repo, 'config', 'variables', 'schema', 'master-registry.yaml')))) { $null = $script:RegistryPaths.Add([string]$r.Path) }

    $script:KeyPattern = '\b((?:landing_zone|azure|scenario|operations|devops|networking|key_vaults|tags)(?:[A-Za-z0-9_]|\.[A-Za-z0-9_]|\[[A-Za-z0-9_=]*\])*)'
    $script:ReadmeText = Get-Content -LiteralPath ([IO.Path]::Combine($script:BicepRoot, 'README.md')) -Raw
    $script:AllFiles = @(Get-ChildItem -LiteralPath $script:BicepRoot -Recurse -Filter '*.bicep' -File)
}

Describe 'Bicep home' {
    It 'keeps every Bicep file under src/bicep' {
        $outside = @(Get-ChildItem -LiteralPath $script:Repo -Recurse -File -Include '*.bicep', '*.bicepparam' -ErrorAction SilentlyContinue |
                Where-Object { $_.FullName -notlike "$script:BicepRoot*" -and $_.FullName -notmatch '[\\/](\.git|node_modules|archive)[\\/]' })
        $outside | ForEach-Object { $_.FullName } | Should -BeNullOrEmpty
    }

    It 'has a scenario template and an example parameter file for each scenario' {
        foreach ($name in 'management-groups', 'foundation') {
            Test-Path ([IO.Path]::Combine($script:BicepRoot, "main.$name.bicep")) | Should -BeTrue -Because "main.$name.bicep is a scenario"
            Test-Path ([IO.Path]::Combine($script:BicepRoot, 'parameters', "$name.example.bicepparam")) | Should -BeTrue -Because "$name has an example parameter file"
        }
    }
}

Describe 'Bicep build (offline)' {
    It 'builds <Name> with no error and no warning' -ForEach $script:DiscoveredBicep -Skip:$script:SkipBuild {
        $result = Invoke-BicepCli -Arguments @('build', $Path, '--stdout')
        $result.ExitCode | Should -Be 0 -Because $result.Output
        $result.Output | Should -Not -Match '(?m)\b(Error|Warning) ' -Because $result.Output
        # the output is the ARM JSON of the template
        $json = ($result.Output | ConvertFrom-Json -ErrorAction Stop)
        $json.'$schema' | Should -Match 'deploymentTemplate\.json#$'
    }

    It 'lints <Name> with no finding' -ForEach $script:DiscoveredBicep -Skip:$script:SkipBuild {
        $result = Invoke-BicepCli -Arguments @('lint', $Path)
        $result.ExitCode | Should -Be 0 -Because $result.Output
        $result.Output | Should -BeNullOrEmpty -Because $result.Output
    }

    It 'builds the parameter file <Name> against its template' -ForEach $script:DiscoveredParams -Skip:$script:SkipBuild {
        # The secrets of the example come from the environment: the build must work with none of them set.
        # management-vm.example.bicepparam reads an admin password without a default; supply a dummy placeholder only for the build.
        $saved = @{}
        foreach ($v in 'AZL_VPN_SHARED_KEY', 'AZL_VPN_ROOT_CERTIFICATE_DATA') { $saved[$v] = [Environment]::GetEnvironmentVariable($v); [Environment]::SetEnvironmentVariable($v, $null) }
        $saved['AZL_MANAGEMENT_VM_ADMIN_PASSWORD'] = [Environment]::GetEnvironmentVariable('AZL_MANAGEMENT_VM_ADMIN_PASSWORD')
        [Environment]::SetEnvironmentVariable('AZL_MANAGEMENT_VM_ADMIN_PASSWORD', 'documentation-placeholder-not-a-secret')
        try { $result = Invoke-BicepCli -Arguments @('build-params', $Path, '--stdout') }
        finally { foreach ($v in $saved.Keys) { [Environment]::SetEnvironmentVariable($v, $saved[$v]) } }
        $result.ExitCode | Should -Be 0 -Because $result.Output
        $result.Output | Should -Not -Match '(?m)\b(Error|Warning) ' -Because $result.Output
    }
}

Describe 'Parameter documentation' {
    BeforeDiscovery {
        $script:Templates = @($script:DiscoveredBicep | Where-Object { $_.Name -ne 'modules/builtin-roles.bicep' })
    }

    It 'documents every param of <Name> in the README, and nothing else' -ForEach $script:Templates {
        $declared = @([regex]::Matches((Get-Content -LiteralPath $Path -Raw), '(?m)^param (\w+) ') | ForEach-Object { $_.Groups[1].Value })
        # the section of the file in the README: from its heading to the next heading
        $section = [regex]::Match($script:ReadmeText, "(?s)### ``$([regex]::Escape($Name))``(.*?)(?=\r?\n### |\z)")
        $section.Success | Should -BeTrue -Because "README.md has a '### `$Name`' section"
        $documented = @([regex]::Matches($section.Groups[1].Value, '(?m)^\| `(\w+)` \|') | ForEach-Object { $_.Groups[1].Value })
        $declared | Where-Object { $_ -notin $documented } | Should -BeNullOrEmpty -Because 'every param is in the table'
        $documented | Where-Object { $_ -notin $declared } | Should -BeNullOrEmpty -Because 'the table names only params that exist'
    }
}

Describe 'Registry keys' {
    It 'finds every key of the README tables in the master registry' {
        $keys = @([regex]::Matches($script:ReadmeText, '(?m)^\| `\w+` \| `[^`]*` \| (.*)$') | ForEach-Object {
                [regex]::Matches($_.Groups[1].Value, '`([^`]+)`') | ForEach-Object { $_.Groups[1].Value } })
        $keys.Count | Should -BeGreaterThan 20
        $missing = @($keys | Where-Object { -not $script:RegistryPaths.Contains((ConvertTo-RegistryPath $_)) } | Sort-Object -Unique)
        $missing | Should -BeNullOrEmpty -Because "these keys are not in master-registry.yaml: $($missing -join ', ')"
    }

    It 'finds every key named in a description of a template in the master registry' {
        $keys = foreach ($f in $script:AllFiles) {
            foreach ($line in (Get-Content -LiteralPath $f.FullName | Where-Object { $_ -match '@description\(' })) {
                foreach ($m in [regex]::Matches($line, $script:KeyPattern)) { $m.Groups[1].Value.TrimEnd('.') }
            }
        }
        $keys = @($keys | Sort-Object -Unique)
        $keys.Count | Should -BeGreaterThan 20
        $missing = @($keys | Where-Object { -not $script:RegistryPaths.Contains((ConvertTo-RegistryPath $_)) })
        $missing | Should -BeNullOrEmpty -Because "these keys are not in master-registry.yaml: $($missing -join ', ')"
    }
}

Describe 'No facts and no secrets in the templates' {
    It 'holds no GUID but the all-zero placeholder, outside the built-in role IDs' {
        $files = @(Get-ChildItem -LiteralPath $script:BicepRoot -Recurse -File -Include '*.bicep', '*.bicepparam' | Where-Object { $_.Name -ne 'builtin-roles.bicep' })
        $found = foreach ($f in $files) {
            foreach ($m in [regex]::Matches((Get-Content -LiteralPath $f.FullName -Raw), '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}')) {
                if ($m.Value -ne '00000000-0000-0000-0000-000000000000' -and $m.Value -ne 'c632b3df-fb67-4d84-bdcf-b95ad541b5c8') { "$($f.Name): $($m.Value)" }
            }
        }
        @($found) | Should -BeNullOrEmpty
    }

    It 'gives every secure param no value in a parameter file' {
        foreach ($f in @(Get-ChildItem -LiteralPath $script:BicepRoot -Recurse -File -Filter '*.bicepparam')) {
            $text = Get-Content -LiteralPath $f.FullName -Raw
            foreach ($m in [regex]::Matches($text, '(?m)^param (vpnSharedKey|vpnRootCertificateData|sharedKey|p2sRootCertificateData) = (.*)$')) {
                $m.Groups[2].Value | Should -Match '^readEnvironmentVariable\(' -Because "$($f.Name): a secret comes from the environment"
            }
        }
    }

    It 'uses the documentation address ranges in the example parameter files' {
        foreach ($f in @(Get-ChildItem -LiteralPath $script:BicepRoot -Recurse -File -Filter '*.bicepparam')) {
            $text = Get-Content -LiteralPath $f.FullName -Raw
            foreach ($m in [regex]::Matches($text, '\b(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.\d{1,3}\b')) {
                if ($m.Value -match '^255\.(255|254|252|248|240|224|192|128|0)\.(255|254|252|248|240|224|192|128|0)\.(255|254|252|248|240|224|192|128|0)$') { continue } # a subnet mask is not an address
                "$($m.Groups[1].Value).$($m.Groups[2].Value).$($m.Groups[3].Value)" | Should -BeIn @('192.0.2', '198.51.100', '203.0.113') -Because "$($f.Name): $($m.Value) is not a documentation address"
            }
        }
    }
}

Describe 'Structure' {
    It 'uses every module in a scenario template' {
        $all = ($script:AllFiles | ForEach-Object { Get-Content -LiteralPath $_.FullName -Raw }) -join "`n"
        foreach ($m in @(Get-ChildItem -LiteralPath ([IO.Path]::Combine($script:BicepRoot, 'modules')) -Filter '*.bicep' -File)) {
            [regex]::IsMatch($all, "'(modules/)?$([regex]::Escape($m.Name))'") | Should -BeTrue -Because "$($m.Name) is referenced by another template"
        }
    }

    It 'has a parameter file whose using clause names an existing template' {
        foreach ($f in @(Get-ChildItem -LiteralPath $script:BicepRoot -Recurse -File -Filter '*.bicepparam')) {
            $using = [regex]::Match((Get-Content -LiteralPath $f.FullName -Raw), "(?m)^using '([^']+)'")
            $using.Success | Should -BeTrue
            Test-Path ([IO.Path]::GetFullPath([IO.Path]::Combine($f.DirectoryName, $using.Groups[1].Value))) | Should -BeTrue -Because "$($f.Name) uses $($using.Groups[1].Value)"
        }
    }
}

Describe 'Arc gateway API version' {
    # Microsoft.HybridCompute/gateways has a stable API version (2025-01-13, 2025-06-01) with the same properties as the preview ones
    # (gatewayType, allowedFeatures): https://learn.microsoft.com/azure/templates/microsoft.hybridcompute/2025-06-01/gateways
    It 'uses a stable (not preview) API version' {
        $text = Get-Content -LiteralPath ([IO.Path]::Combine($script:BicepRoot, 'modules', 'arc-gateway.bicep')) -Raw
        $text | Should -Match "Microsoft\.HybridCompute/gateways@\d{4}-\d{2}-\d{2}'"
        $text | Should -Not -Match 'gateways@[^'']*preview'
    }
}
