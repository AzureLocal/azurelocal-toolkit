#Requires -Version 7.0
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }, powershell-yaml
# The whole Ansible tree (src/ansible): the layout, the collections pins, the playbooks, the documentation and the variables.
#   - every playbook passes ansible-playbook --syntax-check (needs ansible-playbook on PATH, or in a WSL venv at ~/av/bin; otherwise those
#     tests are skipped and say so), against the example inventory and the collections of collections/requirements.yml;
#   - every key of the generated inventory, group_vars and host_vars (the committed fixtures and the example inventory) is a variable name
#     of tools.ansible.variables in config/variables/schema/master-registry.yaml;
#   - every role has a README and a tasks file, every playbook role exists, every collection is pinned to an exact version,
#     and docs/ansible.md names every playbook and every role.
# Nothing here runs a playbook: --syntax-check parses only, and no host or Azure is contacted.
# Run: Import-Module Pester -RequiredVersion 5.9.1; Invoke-Pester ./tests/ansible/AnsibleTree.Tests.ps1
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Pester scopes.')]
param()

BeforeDiscovery {
    $repo = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..'))
    $root = [IO.Path]::Combine($repo, 'src', 'ansible')
    $script:PlaybookCases = @(Get-ChildItem -LiteralPath (Join-Path $root 'playbooks') -Filter '*.yml' | Sort-Object Name | ForEach-Object { @{ Name = $_.Name } })
    $script:RoleCases = @(Get-ChildItem -LiteralPath (Join-Path $root 'roles') -Directory | Sort-Object Name | ForEach-Object { @{ Name = $_.Name } })
}

BeforeAll {
    $script:Repo = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..'))
    $script:Root = [IO.Path]::Combine($script:Repo, 'src', 'ansible')
    Import-Module powershell-yaml
    Import-Module ([IO.Path]::Combine($script:Repo, 'config', 'variables', 'scripts', 'VariableRegistry.psm1')) -Force

    # How to run ansible-playbook here: natively, or through WSL (a venv at ~/av). $null when neither exists.
    $script:Runner = $null
    if (Get-Command ansible-playbook -ErrorAction SilentlyContinue) { $script:Runner = 'native' }
    elseif ($IsWindows -and (Get-Command wsl -ErrorAction SilentlyContinue)) {
        $probe = (& wsl -- bash -c 'test -x "$HOME/av/bin/ansible-playbook" && echo yes' 2>$null) -join ''
        if ($probe -match 'yes') { $script:Runner = 'wsl' }
    }

    # A scratch copy of src/ansible with the example inventory as hosts.yml, so the repository is not touched.
    $script:Work = $null
    if ($script:Runner) {
        $script:Work = Join-Path ([IO.Path]::GetTempPath()) ("ansible-tree-" + [guid]::NewGuid().ToString('N'))
        Copy-Item -LiteralPath $script:Root -Destination $script:Work -Recurse
        Copy-Item -LiteralPath (Join-Path $script:Work 'inventory/hosts.yml.example') -Destination (Join-Path $script:Work 'inventory/hosts.yml')
        if ($script:Runner -eq 'wsl') {
            $drive = $script:Work.Substring(0, 1).ToLowerInvariant()
            $script:WslWork = '/mnt/' + $drive + ($script:Work.Substring(2) -replace '\\', '/')
        }
    }

    function Invoke-SyntaxCheck([string]$Playbook) {
        $extra = '-e azurelocal_os_configuration_infrastructure_file=x -e azurelocal_bios_idrac_validation_infrastructure_file=x'
        if ($script:Runner -eq 'native') {
            $out = & ansible-playbook -i (Join-Path $script:Work 'inventory/hosts.yml') (Join-Path $script:Work "playbooks/$Playbook") --syntax-check -e azurelocal_os_configuration_infrastructure_file=x -e azurelocal_bios_idrac_validation_infrastructure_file=x 2>&1
        }
        else {
            # run from a copy in the WSL home: a folder on /mnt is world writable and Ansible then ignores its ansible.cfg
            $cmd = 'export PATH="$HOME/av/bin:$PATH"; export ANSIBLE_COLLECTIONS_PATH="$HOME/avcol:$HOME/.ansible/collections"; rm -rf "$HOME/work-tree" && cp -r ' + $script:WslWork + ' "$HOME/work-tree" && cd "$HOME/work-tree" && chmod -R go-w . && find . -name "*.yml" -exec sed -i "s/\r$//" {} + && ansible-playbook -i inventory/hosts.yml playbooks/' + $Playbook + ' --syntax-check ' + $extra
            $out = & wsl -- bash -c $cmd 2>&1
        }
        [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = (($out | Out-String) -replace "`0", '') }
    }

    $reg = @(Get-RegistryVariable -Path ([IO.Path]::Combine($script:Repo, 'config', 'variables', 'schema', 'master-registry.yaml')))
    $script:RegistryNames = [System.Collections.Generic.HashSet[string]]::new()
    foreach ($r in $reg) {
        if ($r.Path -notmatch '^tools\.(ansible\.variables|cicd_infra\.ansible_variables)\.[^.]+\.[^.]+$') { continue }
        if ($r.Node -is [System.Collections.IDictionary] -and $r.Node.Contains('name')) { [void]$script:RegistryNames.Add([string]$r.Node['name']) }
    }

    function Get-YamlKey([string]$Path) {
        $doc = ConvertFrom-Yaml (Get-Content -LiteralPath $Path -Raw)
        if ($doc -is [System.Collections.IDictionary]) { @($doc.Keys) } else { @() }
    }
}

AfterAll {
    if ($script:Work -and (Test-Path -LiteralPath $script:Work)) { Remove-Item -LiteralPath $script:Work -Recurse -Force -ErrorAction SilentlyContinue }
}

Describe 'Every playbook passes ansible-playbook --syntax-check' {
    It '<Name> parses' -ForEach $script:PlaybookCases {
        if (-not $script:Runner) { Set-ItResult -Skipped -Because 'ansible-playbook is neither on PATH nor in a WSL venv at ~/av'; return }
        $r = Invoke-SyntaxCheck $Name
        $r.ExitCode | Should -Be 0 -Because $r.Output
    }
}

Describe 'The layout' {
    It 'role <Name> has a README, a tasks/main.yml and a document start in every YAML file' -ForEach $script:RoleCases {
        $dir = Join-Path (Join-Path $script:Root 'roles') $Name
        Test-Path -LiteralPath (Join-Path $dir 'README.md') | Should -BeTrue -Because "role $Name needs a README (variables, example, tags)"
        Test-Path -LiteralPath (Join-Path $dir 'tasks/main.yml') | Should -BeTrue
        foreach ($f in Get-ChildItem -LiteralPath $dir -Recurse -Filter '*.yml') {
            $first = @(Get-Content -LiteralPath $f.FullName | Where-Object { $_.Trim() -ne '' -and $_ -notmatch '^\s*#' })[0]
            $first | Should -Be '---' -Because $f.FullName
        }
    }

    It 'playbook <Name> names only roles that exist' -ForEach $script:PlaybookCases {
        $text = Get-Content -LiteralPath (Join-Path (Join-Path $script:Root 'playbooks') $Name) -Raw
        foreach ($m in [regex]::Matches($text, '(?m)^\s*- role:\s*([A-Za-z0-9_-]+)')) {
            Test-Path -LiteralPath (Join-Path (Join-Path (Join-Path $script:Root 'roles') $m.Groups[1].Value) 'tasks/main.yml') | Should -BeTrue -Because "role $($m.Groups[1].Value) of $Name"
        }
    }

    It 'every playbook except site.yml carries tags' -ForEach $script:PlaybookCases {
        if ($Name -eq 'site.yml') { return }
        (Get-Content -LiteralPath (Join-Path (Join-Path $script:Root 'playbooks') $Name) -Raw) | Should -Match '(?m)^\s*tags:'
    }

    It 'pins every collection of requirements.yml to an exact version' {
        $doc = ConvertFrom-Yaml (Get-Content -LiteralPath (Join-Path $script:Root 'collections/requirements.yml') -Raw)
        @($doc.collections).Count | Should -BeGreaterThan 3
        foreach ($c in $doc.collections) { [string]$c.version | Should -Match '^\d+\.\d+\.\d+$' -Because "$($c.name) must be pinned" }
    }

    It 'documents every playbook and every role in docs/ansible.md' {
        $doc = Get-Content -LiteralPath ([IO.Path]::Combine($script:Repo, 'docs', 'ansible.md')) -Raw
        foreach ($p in $script:PlaybookCases) { $doc | Should -Match ([regex]::Escape($p.Name)) -Because "docs/ansible.md names playbook $($p.Name)" }
        foreach ($r in $script:RoleCases) { $doc | Should -Match ([regex]::Escape($r.Name)) -Because "docs/ansible.md names role $($r.Name)" }
    }
}

Describe 'The variables' {
    It 'finds the registered Ansible variables' {
        $script:RegistryNames.Count | Should -BeGreaterThan 40
    }

    It 'registers every key of the generated group_vars, host_vars and inventory (the committed fixtures and the example)' {
        $files = @(Get-ChildItem -LiteralPath ([IO.Path]::Combine($script:Repo, 'tests', 'variables', 'fixtures', 'ansible', 'inventory')) -Recurse -Filter '*.yml' | ForEach-Object FullName)
        $files.Count | Should -BeGreaterThan 1
        $missing = foreach ($f in $files) { foreach ($k in Get-YamlKey $f) { if (-not $script:RegistryNames.Contains([string]$k)) { "$([IO.Path]::GetFileName($f)): $k" } } }
        @($missing) | Should -BeNullOrEmpty
        # the connection settings of the example inventory
        $inv = ConvertFrom-Yaml (Get-Content -LiteralPath (Join-Path $script:Root 'inventory/hosts.yml.example') -Raw)
        $hostKeys = @($inv.all.children.windows.vars.Keys) + @($inv.all.children.cluster_nodes.hosts.Values | ForEach-Object { if ($_) { @($_.Keys) } }) | Sort-Object -Unique
        @($hostKeys | Where-Object { -not $script:RegistryNames.Contains([string]$_) }) | Should -BeNullOrEmpty
    }

    It 'has no client secret anywhere in src/ansible (the arc-registration role takes an ARM token from the controller sign-in)' {
        $hits = foreach ($f in Get-ChildItem -LiteralPath $script:Root -Recurse -File -Include '*.yml', '*.ps1', '*.example', '*.md') {
            if ((Get-Content -LiteralPath $f.FullName -Raw) -match '(?i)spn_client_secret|ConvertTo-SecureString\s+''\{\{|-AsPlainText.*client_secret') { $f.FullName.Substring($script:Root.Length + 1) }
        }
        @($hits) | Should -BeNullOrEmpty
    }

    It 'registers the Arc nodes with an ARM access token from the controller sign-in, in no_log tasks, and never reads a client secret' {
        $role = Get-Content -LiteralPath ([IO.Path]::Combine($script:Root, 'roles', 'arc-registration', 'tasks', 'main.yml')) -Raw
        $role | Should -Match 'ArmAccessToken'
        $role | Should -Match 'get-access-token'
        $role | Should -Not -Match 'Connect-AzAccount'
        $role | Should -Match 'AZURE_CLIENT_SECRET'
        # every task that touches the token has no_log: true
        $tokenTasks = @([regex]::Split($role, '(?m)^- name: ') | Where-Object { $_ -match 'arc_arm_token|get-access-token' -and $_ -notmatch '^Stop when' })
        $tokenTasks.Count | Should -BeGreaterThan 1
        foreach ($task in $tokenTasks) { $task | Should -Match '(?m)^\s+no_log: true' }
        Test-Path ([IO.Path]::Combine($script:Root, 'roles', 'arc-registration', 'meta', 'argument_specs.yml')) | Should -BeTrue
    }
}
