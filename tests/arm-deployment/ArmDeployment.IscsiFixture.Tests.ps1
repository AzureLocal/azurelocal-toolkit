#Requires -Version 7.0
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }, powershell-yaml
# The iSCSI SAN fixture (tests/fixtures/infrastructure.iscsi-san.yml) and the iSCSI example ARM parameter file. No Azure call is made.
# Run: Import-Module Pester -RequiredVersion 5.9.1; Invoke-Pester ./tests/arm-deployment/ArmDeployment.IscsiFixture.Tests.ps1
param()

BeforeAll {
    $repo = Resolve-Path (Join-Path $PSScriptRoot '..\..')
    Import-Module (Join-Path $repo 'scripts\common\infrastructure\AzlInfrastructure.psm1') -Force
    Import-Module (Join-Path $repo 'scripts\common\azure-local\AzlAzure.psm1') -Force
    Import-Module (Join-Path $repo 'scripts\common\arm-deployment\AzlArmDeployment.psm1') -Force
    Import-Module powershell-yaml
    $script:Fixture = Join-Path $repo 'tests\fixtures\infrastructure.iscsi-san.yml'
    $script:Example = Join-Path $repo 'config\azure\arm-templates\examples\iscsi-san.parameters.json'
    $script:Catalog = Get-AzlArmTemplateCatalog
    Mock -ModuleName AzlAzure Invoke-AzRestMethod { throw 'A test tried to call Azure.' }
}

Describe 'The iSCSI SAN fixture and example' {
    It 'loads and validates the fixture against the schema' {
        {
            Import-AzlInfrastructure -Path $script:Fixture 3>$null
        } | Should -Not -Throw
    }

    It 'is an iSCSI SAN design with two fabrics, CHAP, and adapters on both fabrics' {
        $infra = Import-AzlInfrastructure -Path $script:Fixture 3>$null

        $infra.storage.san.type | Should -Be 'iscsi'

        $targets = @($infra.storage.san.iscsi.targets)
        $targets.Count | Should -Be 2
        $targetFabrics = @($targets | ForEach-Object { $_.fabric })
        $targetFabrics | Should -Contain 'A'
        $targetFabrics | Should -Contain 'B'

        $networks = @($infra.storage.san.iscsi.networks)
        $networks.Count | Should -Be 2

        $infra.storage.san.iscsi.chap.enabled | Should -BeTrue
        $infra.storage.san.iscsi.chap.secret | Should -Match '^keyvault://'

        foreach ($node in $infra.nodes) {
            $node.san.initiator_iqn | Should -Match '^iqn\.'

            @($node.network_adapters | Where-Object { @($_.roles) -contains 'iscsi:a' }).Count | Should -Be 1
            @($node.network_adapters | Where-Object { @($_.roles) -contains 'iscsi:b' }).Count | Should -Be 1
        }
    }

    It 'has unique IQNs throughout the fixture file' {
        $text = Get-Content -LiteralPath $script:Fixture -Raw
        $iqns = @([regex]::Matches($text, 'iqn\.[A-Za-z0-9._:-]+') | ForEach-Object { $_.Value })

        $iqns.Count | Should -BeGreaterThan 0
        @($iqns | Sort-Object -Unique).Count | Should -Be $iqns.Count
    }

    It 'selects the iSCSI SAN template and produces a valid parameter set' {
        $infra = Import-AzlInfrastructure -Path $script:Fixture 3>$null
        $template = Select-AzlArmTemplate -Infrastructure $infra -Catalog $script:Catalog

        $template.Name | Should -Be 'create-cluster-san-iscsi'

        $parameterSet = New-AzlArmParameterSet -Infrastructure $infra -AllowUnresolvedSanLun -Catalog $script:Catalog
        $parameterSet.Template.Name | Should -Be 'create-cluster-san-iscsi'
        $problems = Test-AzlArmParameterSet -ParameterSet $parameterSet -TemplateParameters $script:Catalog.templates[$parameterSet.Template.Name].parameters
        @($problems).Count | Should -Be 0
    }

    It 'refuses local identity with the iSCSI SAN guidance and both Learn URLs' {
        $infra = Import-AzlInfrastructure -Path $script:Fixture 3>$null
        $infra.scenario.identity = 'local_identity'
        $message = ''

        try {
            Select-AzlArmTemplate -Infrastructure $infra -Catalog $script:Catalog | Out-Null
        }
        catch {
            $message = $_.Exception.Message
        }

        $message | Should -Match 'iSCSI SAN with local identity'
        $message | Should -Match 'https://learn\.microsoft\.com/azure/azure-local/deploy/deployment-azure-resource-manager-template-disaggregated'
        $message | Should -Match 'https://learn\.microsoft\.com/azure/azure-local/deploy/deployment-local-identity-with-key-vault-template'
    }

    It 'refuses rack-aware deployment' {
        $infra = Import-AzlInfrastructure -Path $script:Fixture 3>$null
        $infra.scenario.topology = 'rack_aware'
        $message = ''

        try {
            Select-AzlArmTemplate -Infrastructure $infra -Catalog $script:Catalog | Out-Null
        }
        catch {
            $message = $_.Exception.Message
        }

        $message | Should -Match 'Rack aware'
    }

    It 'has a parameter example with many parameters and only documentation IPv4 addresses' {
        Test-Path -LiteralPath $script:Example | Should -BeTrue

        $text = Get-Content -LiteralPath $script:Example -Raw
        $example = ConvertFrom-Json -InputObject $text -AsHashtable -Depth 100

        $example.parameters | Should -Not -BeNullOrEmpty
        $example.parameters.Count | Should -BeGreaterThan 30
        $text | Should -Not -Match '(?i)BEGIN (RSA )?PRIVATE KEY'

        $ipMatches = [regex]::Matches($text, '\b\d{1,3}(\.\d{1,3}){3}\b')
        foreach ($ipMatch in $ipMatches) {
            $address = $ipMatch.Value
            $suffix = $text.Substring($ipMatch.Index + $ipMatch.Length)

            # 1.0.0.0 is the template contentVersion and 255.255.255.0 a subnet mask, not addresses.
            if ($address -in @('0.0.0.0', '1.0.0.0', '255.255.255.0') -or $suffix -match '^/0(?:\b|$)') {
                continue
            }

            $address | Should -Match '^(192\.0\.2|198\.51\.100|203\.0\.113)\.\d{1,3}$'
        }
    }
}
