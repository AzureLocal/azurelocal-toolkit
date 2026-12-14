#Requires -Version 7.0
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }, powershell-yaml
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Variables are used inside Pester It blocks')]
param()

Describe 'Azure Local Ansible playbooks' {
    BeforeDiscovery {
        $script:PlaybookCases = @(
            @{ Name = '01-ad-preparation.yml'; Label = 'AD preparation' }
            @{ Name = '05-management-vms.yml'; Label = 'domain controllers' }
        )
    }

    BeforeAll {
        $script:Repo = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..'))
        $script:Root = [IO.Path]::Combine($script:Repo, 'src', 'ansible')

        Import-Module powershell-yaml

        function Get-Yaml {
            param([Parameter(Mandatory = $true)][string]$Path)
            if (-not (Test-Path -Path $Path)) { throw "YAML file not found: $Path" }
            Get-Content -Raw -Path $Path | ConvertFrom-Yaml -Ordered
        }

        function Test-StringOrArrayMatch {
            param([Parameter(Mandatory = $true)][object]$Value, [Parameter(Mandatory = $true)][string]$Pattern)
            if ($Value -is [System.Collections.IList]) { return (@($Value) -match $Pattern).Count -gt 0 }
            if ($Value -is [string]) { return $Value -match $Pattern }
            return $false
        }

        function Get-IdentityAssertAllowedValues {
            param([Parameter(Mandatory = $true)][object]$FirstPlay)
            $assertTask = $FirstPlay.tasks | Where-Object { $_.Contains('ansible.builtin.assert') -or $_.Contains('assert') } | Select-Object -First 1
            if (-not $assertTask) { return @() }
            $assert = if ($assertTask.Contains('ansible.builtin.assert')) { $assertTask.'ansible.builtin.assert' } else { $assertTask.assert }
            $that = $assert.that
            if ($that -is [System.Collections.IList]) { $that = $that | Where-Object { $_ -match ' in \[' } | Select-Object -First 1 }
            if ($that -isnot [string]) { return @() }
            [regex]::Matches($that, "'([^']+)'") | ForEach-Object { $_.Groups[1].Value }
        }

        $script:Schema = Get-Content -Raw -Path (Join-Path $script:Repo 'config' 'variables' 'schema' 'infrastructure.schema.json') | ConvertFrom-Json -AsHashtable
        $script:SiteYaml = Get-Yaml -Path (Join-Path $script:Root 'playbooks' 'site.yml')
        $script:SiteRaw = Get-Content -Raw -Path (Join-Path $script:Root 'playbooks' 'site.yml')
    }

    Context 'Playbook gating' {
        It '<Name>: first play is an identity check against localhost' -ForEach $script:PlaybookCases {
            $playbook = Get-Yaml -Path (Join-Path $script:Root 'playbooks' $Name)
            $firstPlay = $playbook[0]
            $firstPlay.name | Should -Match '\| Identity check$' -Because "the $Label playbook must start by verifying the identity provider"
            $firstPlay.hosts | Should -Be 'localhost'
            $firstPlay.connection | Should -Be 'local'
        }

        It '<Name>: asserts the identity provider and documents local-identity skip' -ForEach $script:PlaybookCases {
            $playbook = Get-Yaml -Path (Join-Path $script:Root 'playbooks' $Name)
            $firstPlay = $playbook[0]
            $assertTask = $firstPlay.tasks | Where-Object { $_.Contains('ansible.builtin.assert') -or $_.Contains('assert') } | Select-Object -First 1
            $assertTask | Should -Not -BeNullOrEmpty -Because "the $Label playbook must validate the identity provider"
            $assert = if ($assertTask.Contains('ansible.builtin.assert')) { $assertTask.'ansible.builtin.assert' } else { $assertTask.assert }
            Test-StringOrArrayMatch -Value $assert.that -Pattern 'azurelocal_identity_provider' | Should -BeTrue
            $debugTask = $firstPlay.tasks | Where-Object { ($_.Contains('ansible.builtin.debug') -or $_.Contains('debug')) -and (Test-StringOrArrayMatch -Value $_.when -Pattern "azurelocal_identity_provider == 'local_identity'") } | Select-Object -First 1
            $debugTask | Should -Not -BeNullOrEmpty
            $msg = if ($debugTask.Contains('ansible.builtin.debug')) { $debugTask.'ansible.builtin.debug'.msg } else { $debugTask.debug.msg }
            $msg | Should -Match 'skipped'
            $msg | Should -Match 'Azure Local deployment with local identity and Key Vault'
        }

        It '<Name>: second play gates pre_tasks and roles on Active Directory' -ForEach $script:PlaybookCases {
            $playbook = Get-Yaml -Path (Join-Path $script:Root 'playbooks' $Name)
            $secondPlay = $playbook[1]
            $secondPlay | Should -Not -BeNullOrEmpty -Because "the $Label playbook must have a second play that only runs for Active Directory"
            foreach ($task in $secondPlay.pre_tasks) { Test-StringOrArrayMatch -Value $task.when -Pattern "azurelocal_identity_provider == 'active_directory'" | Should -BeTrue }
            foreach ($role in $secondPlay.roles) {
                $when = if ($role -is [System.Collections.IDictionary]) { $role.when } else { $null }
                Test-StringOrArrayMatch -Value $when -Pattern "azurelocal_identity_provider == 'active_directory'" | Should -BeTrue
            }
        }
    }

    Context 'site.yml structure' {
        It 'imports the playbooks in the required order' {
            $imports = $script:SiteYaml | Where-Object { $_.Contains('ansible.builtin.import_playbook') -or $_.Contains('import_playbook') } | ForEach-Object { if ($_.Contains('ansible.builtin.import_playbook')) { $_.'ansible.builtin.import_playbook' } else { $_.import_playbook } }
            $imports.Count | Should -Be 5 -Because 'site.yml must import exactly five playbooks'
            $imports[0] | Should -Be '05-management-vms.yml'
            $imports[1] | Should -Be '01-ad-preparation.yml'
            $imports[2] | Should -Match '^02-.*\.yml$'
            $imports[3] | Should -Match '^03-.*\.yml$'
            $imports[4] | Should -Match '^04-.*\.yml$'
        }

        It 'starts with the Deployment model play and ends with the deployment-chain stage play' {
            $firstPlay = $script:SiteYaml[0]
            $lastPlay = $script:SiteYaml[-1]
            $firstPlay.name | Should -Be 'Deployment model' -Because 'site.yml must open with the deployment-model play'
            $lastPlay.name | Should -Be 'Stages Ansible does not run'
            $hasTag = @($lastPlay.tags) -contains 'deployment-chain'
            $hasTag | Should -BeTrue
        }

        It 'contains the expected deployment references and does not contain the outdated phrase' {
            $script:SiteRaw | Should -Match 'Invoke-AzureLocalArmDeployment.ps1' -Because 'site.yml must reference the ARM deployment script, Terraform, and the ZTP artifact'
            $script:SiteRaw | Should -Match 'Terraform'
            $script:SiteRaw | Should -Match 'azurelocal-ztp'
            $script:SiteRaw | Should -Not -Match '(?i)ansible deploys the cluster'
        }
    }

    Context 'Role: azurelocal_os_configuration' {
        BeforeAll {
            $script:RolePath = Join-Path $script:Root 'roles' 'azurelocal_os_configuration'
            $script:RoleTasks = Get-Yaml -Path (Join-Path $script:RolePath 'tasks' 'main.yml')
            $script:RolePhaseRaw = Get-Content -Raw -Path (Join-Path $script:RolePath 'tasks' 'phase.yml')
            $script:RoleDefaults = Get-Yaml -Path (Join-Path $script:RolePath 'defaults' 'main.yml')
            $script:RoleArgs = Get-Yaml -Path (Join-Path $script:RolePath 'meta' 'argument_specs.yml')
        }

        It 'filters OS configuration steps for the supported deployment models' {
            $filterTask = $script:RoleTasks | Where-Object { $_.name -eq 'Filter explicit steps for the deployment models' } | Select-Object -First 1
            $filterTask | Should -Not -BeNullOrEmpty -Because 'the role must compute the effective OS configuration steps from the deployment model'
            $setFact = if ($filterTask.Contains('ansible.builtin.set_fact')) { $filterTask.'ansible.builtin.set_fact' } else { $filterTask.set_fact }
            $setFact | Should -Not -BeNullOrEmpty
            $setFact.azurelocal_os_configuration__steps_effective | Should -Not -BeNullOrEmpty
            $expr = [string]$setFact.azurelocal_os_configuration__steps_effective
            $expr | Should -Match 'DomainJoin'
            $expr | Should -Match 'local_identity'
            $expr | Should -Match 'Mpio'
            $expr | Should -Match 'SanVerify'
            $expr | Should -Match 'san'
            $expr | Should -Match 'hybrid'
        }

        It 'uses the effective steps fact in phase.yml and not the legacy variable' {
            $script:RolePhaseRaw | Should -Match '\{\{\s*azurelocal_os_configuration__steps_effective\s*\}\}' -Because 'phase.yml must use the effective steps variable'
            $script:RolePhaseRaw | Should -Not -Match ([regex]::Escape('Step: "{{ azurelocal_os_configuration_steps }}"'))
        }

        It 'defaults the storage architecture to S2D' {
            $script:RoleDefaults.azurelocal_os_configuration_storage_architecture | Should -Be 's2d'
        }

        It 'declares the supported choices in argument specs' {
            $options = $script:RoleArgs.argument_specs.main.options
            $options.azurelocal_os_configuration_storage_architecture.choices | Should -Contain 's2d' -Because 'argument specs must list the supported storage architectures and identity providers'
            $options.azurelocal_os_configuration_storage_architecture.choices | Should -Contain 'san'
            $options.azurelocal_os_configuration_storage_architecture.choices | Should -Contain 'hybrid'
            $options.azurelocal_identity_provider.choices | Should -Contain 'active_directory'
            $options.azurelocal_identity_provider.choices | Should -Contain 'local_identity'
        }
    }

    Context 'Variable registry' {
        BeforeAll {
            Import-Module -Force -Name (Join-Path $script:Repo 'config' 'variables' 'scripts' 'VariableRegistry.psm1')
            $script:RegistryVariables = Get-RegistryVariable -Path (Join-Path $script:Repo 'config' 'variables' 'schema' 'master-registry.yaml') | Where-Object { $_.Path -match '^tools\.(ansible\.variables|cicd_infra\.ansible_variables)\.[^.]+\.[^.]+$' }
            function Get-NodeValue {
                param([Parameter(Mandatory = $true)][object]$Node, [Parameter(Mandatory = $true)][string]$Key)
                if ($Node -is [System.Collections.IDictionary]) { return $Node[$Key] }
                return $Node.$Key
            }
            $script:RegistryIdentity = $script:RegistryVariables | Where-Object { (Get-NodeValue -Node $_.Node -Key 'name') -eq 'azurelocal_identity_provider' } | Select-Object -First 1
            $script:RegistryStorage = $script:RegistryVariables | Where-Object { (Get-NodeValue -Node $_.Node -Key 'name') -eq 'azurelocal_os_configuration_storage_architecture' } | Select-Object -First 1
        }

        It 'registers azurelocal_identity_provider with the correct infrastructure key and target' {
            $script:RegistryIdentity | Should -Not -BeNullOrEmpty -Because 'azurelocal_identity_provider must be registered for the scenario identity and group_vars target'
            (Get-NodeValue -Node $script:RegistryIdentity.Node -Key 'infrastructure_key') | Should -Be 'scenario.identity'
            $target = Get-NodeValue -Node $script:RegistryIdentity.Node -Key 'target'
            ($target -eq 'group_vars' -or ($target -is [array] -and $target -contains 'group_vars')) | Should -BeTrue
        }

        It 'registers azurelocal_os_configuration_storage_architecture with the correct infrastructure key, default, and target' {
            $script:RegistryStorage | Should -Not -BeNullOrEmpty -Because 'azurelocal_os_configuration_storage_architecture must be registered for the scenario storage architecture, default to S2D, and target group_vars'
            (Get-NodeValue -Node $script:RegistryStorage.Node -Key 'infrastructure_key') | Should -Be 'scenario.storage_architecture'
            (Get-NodeValue -Node $script:RegistryStorage.Node -Key 'default') | Should -Be 's2d'
            $target = Get-NodeValue -Node $script:RegistryStorage.Node -Key 'target'
            ($target -eq 'group_vars' -or ($target -is [array] -and $target -contains 'group_vars')) | Should -BeTrue
        }
    }

    Context 'Infrastructure schema' {
        BeforeAll {
            $script:SchemaIdentityEnum = $script:Schema.properties.scenario.properties.identity.enum
            $script:SchemaStorageEnum = $script:Schema.properties.scenario.properties.storage_architecture.enum
        }

        It 'limits scenario.identity to the supported identity providers' {
            ($script:SchemaIdentityEnum | Sort-Object) | Should -Be (@('active_directory', 'local_identity') | Sort-Object) -Because 'the schema identity enum must exactly match the supported identity providers'
        }

        It 'includes the supported storage architectures in scenario.storage_architecture' {
            $script:SchemaStorageEnum | Should -Contain 's2d' -Because 'the schema must allow S2D, SAN, and hybrid storage architectures'
            $script:SchemaStorageEnum | Should -Contain 'san'
            $script:SchemaStorageEnum | Should -Contain 'hybrid'
        }

        It '<Name>: identity assertion allowed values match the schema enum' -ForEach $script:PlaybookCases {
            $playbook = Get-Yaml -Path (Join-Path $script:Root 'playbooks' $Name)
            $allowed = Get-IdentityAssertAllowedValues -FirstPlay $playbook[0]
            $allowed.Count | Should -BeGreaterThan 0 -Because "the $Label playbook identity assertion must list allowed values that match the schema enum"
            ($allowed | Sort-Object) | Should -Be ($script:SchemaIdentityEnum | Sort-Object)
        }
    }

    Context 'Generated fixtures' {
        BeforeAll { $script:FixtureAll = Get-Yaml -Path (Join-Path $script:Repo 'tests' 'variables' 'fixtures' 'ansible' 'inventory' 'group_vars' 'all.yml') }

        It 'includes the required scenario variables' {
            $script:FixtureAll.Keys | Should -Contain 'azurelocal_identity_provider' -Because 'the generated group_vars fixture must contain the identity provider and storage architecture variables'
            $script:FixtureAll.Keys | Should -Contain 'azurelocal_os_configuration_storage_architecture'
        }
    }
}
