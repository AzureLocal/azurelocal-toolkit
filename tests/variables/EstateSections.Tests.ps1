#Requires -Version 7.0
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }, powershell-yaml
# config/variables/docs/estate-sections.md explains the sections of a tenant file in plain words. These tests keep it true: every
# YAML example passes the validator, every section and key that schema 5.6.49 and 5.6.50 added is named on the page, a section the page calls
# "no script" has no reader in the variable map, and the scripts it names exist.

[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Pester blocks.')]
param()

BeforeDiscovery {
    $page = Join-Path $PSScriptRoot '..\..\config\variables\docs\estate-sections.md'
    $text = (Get-Content -LiteralPath $page -Raw) -replace "`r", ''
    $script:Examples = @(
        foreach ($part in [regex]::Matches($text, '(?ms)^### (?<title>[^\n]+)\n(?<body>.*?)(?=^#{2,3} |\z)')) {
            foreach ($block in [regex]::Matches($part.Groups['body'].Value, '(?ms)^```yaml\n(?<yaml>.*?)^```')) {
                @{ Title = $part.Groups['title'].Value; Yaml = $block.Groups['yaml'].Value }
            }
        })
}

BeforeAll {
    $script:Repo = Resolve-Path (Join-Path $PSScriptRoot '..\..')
    $script:Page = (Get-Content -LiteralPath (Join-Path $script:Repo 'config\variables\docs\estate-sections.md') -Raw) -replace "`r", ''
    Import-Module (Join-Path $script:Repo 'scripts\common\infrastructure\AzlInfrastructure.psm1') -Force
    $script:Map = @(Import-Csv -LiteralPath (Join-Path $script:Repo 'config\variables\reports\variable-map.csv'))
}

Describe 'The page about the sections of a tenant' {
    It 'has an example for every section it explains' {
        $titles = @([regex]::Matches($script:Page, '(?m)^### (.+)$') | ForEach-Object { $_.Groups[1].Value })
        $titles.Count | Should -BeGreaterThan 20
        foreach ($title in $titles) {
            $body = [regex]::Match($script:Page, "(?ms)^### $([regex]::Escape($title))\n(.*?)(?=^#{2,3} |\z)").Groups[1].Value
            $body | Should -Match '(?m)^```yaml$' -Because "'$title' needs an example"
            $body | Should -Match '(?m)^\*\*What it is\.\*\*' -Because "'$title' says what it is"
            $body | Should -Match '(?m)^\*\*Read today by:\*\*' -Because "'$title' says who reads it"
        }
    }

    It 'the example of "<Title>" passes the validator with the scope estate' -ForEach $script:Examples {
        $vault = if ($Yaml -match '(?m)^key_vaults:') { '' } else { "key_vaults:`n  - name: kv-iic-mgmt-01`n    subscription_id: 00000000-0000-0000-0000-000000000000`n    resource_group: rg-iic-management-01`n" }
        $file = Join-Path $TestDrive 'example.yml'
        Set-Content -LiteralPath $file -Value ("_metadata:`n  schema_version: '5.6.50'`n  scope: estate`n" + $vault + $Yaml) -NoNewline
        $errors = @(Test-AzlInfrastructure -Path $file | Where-Object Severity -eq 'error')
        ($errors | ForEach-Object { "$($_.Path): $($_.Message)" }) -join "`n" | Should -BeNullOrEmpty
    }

    It 'names every section and every key that schema 5.6.49 and 5.6.50 added' {
        $markers = 'retained', 'build', 'reason', 'component', 'note'
        $missing = foreach ($row in $script:Map | Where-Object { $_.since -in '5.6.49', '5.6.50' -and $_.path -match '^(tenant|onprem|hub_attachment|landing_zone|key_vaults|devops)\b' }) {
            $name = (($row.path -split '\.')[-1]) -replace '\[\]$', ''
            if ($name -in $markers) { continue }
            if ($script:Page -notmatch "(?<![A-Za-z0-9_])$([regex]::Escape($name))(?![A-Za-z0-9_])") { $row.path }
        }
        $missing -join "`n" | Should -BeNullOrEmpty
    }

    It 'a section it calls unread has no reader in the variable map' {
        foreach ($section in 'tenant', 'hub_attachment', 'onprem', 'landing_zone.landing_zones', 'landing_zone.route_tables', 'landing_zone.peerings', 'landing_zone.connectivity.expressroute',
            'landing_zone.connectivity.firewall', 'landing_zone.arc_gateway', 'landing_zone.connectivity.dns_resolver', 'landing_zone.dns', 'landing_zone.private_endpoints', 'landing_zone.domain_join', 'landing_zone.lighthouse',
            'landing_zone.update_management', 'landing_zone.defender', 'landing_zone.backup', 'landing_zone.monitoring', 'landing_zone.log_analytics', 'landing_zone.container_registries', 'landing_zone.inputs') {
            $rows = @($script:Map | Where-Object { $_.path -match "^$([regex]::Escape($section))(\[\])?(\.|$)" })
            $rows.Count | Should -BeGreaterThan 0 -Because "$section is in the registry"
            @($rows | Where-Object { $_.readers } | ForEach-Object { "$($_.path): $($_.readers)" }) -join "`n" | Should -BeNullOrEmpty -Because "the page says no script reads $section"
        }
    }

    It 'the scripts it names exist' {
        $scripts = @(Get-ChildItem -LiteralPath (Join-Path $script:Repo 'scripts'), (Join-Path $script:Repo 'config\variables\scripts') -Recurse -Filter *.ps1 | ForEach-Object Name)
        $named = @([regex]::Matches($script:Page, '[A-Z][A-Za-z0-9]+-[A-Za-z0-9-]+\.ps1') | ForEach-Object Value | Sort-Object -Unique)
        $named.Count | Should -BeGreaterThan 10
        @($named | Where-Object { $_ -notin $scripts }) -join ', ' | Should -BeNullOrEmpty
    }

    It 'every section of the file group is explained' {
        foreach ($row in $script:Map | Where-Object { $_.path -match '^tools\.environment_files\.' }) {
            $group = ($row.path -split '\.')[3]
            $script:Page.Contains("``$group``") | Should -BeTrue -Because "tools.environment_files.config_keys.$group has a row on the page"
        }
    }
}
