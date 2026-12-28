#Requires -Version 7.0
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }, powershell-yaml
# Tests for the one-run OS configuration (Invoke-AzureLocalOsConfiguration.ps1 and AzlOsConfigurationRun.psm1). The OS configuration
# script, Azure and the nodes are all mocked: no network, no Azure, no node is touched.
# Run: Import-Module Pester -RequiredVersion 5.9.1; Invoke-Pester ./tests/node-configuration/OsConfigurationRun.Tests.ps1
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'Pester runs a module mock in the module scope; a global is how the mock reports back to the test.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Pester scopes.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test helpers build in-memory fakes.')]
param()

BeforeAll {
    $repo = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..'))
    $script:Repo = $repo
    $common = Join-Path $repo 'scripts'
    $common = Join-Path $common 'common'
    $script:ModulePath = Join-Path (Join-Path $common 'node-configuration') 'AzlOsConfigurationRun.psm1'
    Import-Module $script:ModulePath -Force
    Import-Module powershell-yaml
    $script:Fixture = Join-Path (Join-Path $repo 'tests') (Join-Path 'fixtures' 'infrastructure.fc-san.yml')
    $script:HandoffFixture = Join-Path (Join-Path $repo 'tests') (Join-Path 'fixtures' 'handoff.v2.json')
    $script:EntryScript = Join-Path (Join-Path (Join-Path (Join-Path (Join-Path $repo 'scripts') 'deploy') '04-cluster-deployment') 'phase-03-os-configuration') 'Invoke-AzureLocalOsConfiguration.ps1'

    # A copy of the fixture with a change, in the test drive.
    function Get-TestInfra([scriptblock]$Change, [string]$Name = 'infra') {
        $doc = ConvertFrom-Yaml (Get-Content -LiteralPath $script:Fixture -Raw) -Ordered
        if ($Change) { & $Change $doc }
        $file = Join-Path $TestDrive "$Name-$([guid]::NewGuid().ToString('N').Substring(0, 6)).yml"
        Set-Content -LiteralPath $file -Value (ConvertTo-Yaml $doc)
        return $file
    }

    # The fixture handoff split one node per file in a directory, optionally with the n02 file duplicated.
    function Get-TestHandoffDirectory([string[]]$Nodes = @('iic-n01', 'iic-n02'), [switch]$Duplicate, [scriptblock]$Change) {
        $dir = Join-Path $TestDrive "handoffs-$([guid]::NewGuid().ToString('N').Substring(0, 6))"
        $null = New-Item -ItemType Directory -Path $dir
        $json = Get-Content -LiteralPath $script:HandoffFixture -Raw | ConvertFrom-Json -Depth 20 -AsHashtable
        foreach ($n in $Nodes) {
            $copy = Get-Content -LiteralPath $script:HandoffFixture -Raw | ConvertFrom-Json -Depth 20 -AsHashtable
            $copy.nodes = @($copy.nodes | Where-Object { $_.name -eq $n })
            if ($Change) { & $Change $copy }
            $copy | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath (Join-Path $dir "$n.ztp-handoff.json")
        }
        if ($Duplicate) { Copy-Item -LiteralPath (Join-Path $dir "$($Nodes[0]).ztp-handoff.json") -Destination (Join-Path $dir 'again.ztp-handoff.json') }
        'not a handoff' | Set-Content -LiteralPath (Join-Path $dir 'notes.txt')
        return $dir
    }

    # What the OS configuration script would report for one node, from the parameters it was called with.
    function global:New-FakeSetResult($Parameters) {
        $name = $Parameters.Node[0]
        $phase = if ($Parameters.ContainsKey('Execute')) { 'Apply' } else { 'Plan' }
        $global:AzlCalls.Add([pscustomobject]@{ Node = $name; Phase = $phase; Params = $Parameters })
        $global:AzlTrustedHostsDuring = $global:AzlTrustedHosts
        $failed = $global:AzlFail -contains $name
        if ($phase -eq 'Apply') {
            if ($failed) { return [pscustomobject]@{ ExitCode = 1; Error = 'boom'; Unknown = $false; Report = $null } }
            [void]$global:AzlApplied.Add($name)
        }
        $done = $global:AzlApplied.Contains($name) -or $global:AzlConverged -contains $name
        $plan = @()
        $plan += [pscustomobject]@{ step = 'Dns'; item = 'DNS servers'; current = 'x'; desired = 'y'; action = $(if ($done) { 'Ok' } else { 'Change' }); note = '' }
        $wipe = @()
        if ($Parameters.ContainsKey('ClearStorage') -and 'ClearStorage' -in $Parameters.Step) {
            $plan += [pscustomobject]@{ step = 'ClearStorage'; item = 'local storage'; current = "1 pool(s), 2 virtual disk(s), disks: #3 NVMe 1000 GB serial SN-$name model 'ACME NVMe 1T' GPT"; desired = 'clean'; action = $(if ($done) { 'Ok' } else { 'Change' }); note = 'DESTROYS the data on these local disks.' }
            if (-not $done) { $wipe = @([pscustomobject]@{ number = 3; id = "SN-$name"; serial = "SN-$name"; uniqueId = "UID-$name"; sizeGb = 1000; model = 'ACME NVMe 1T'; bus = 'NVMe'; partitionStyle = 'GPT'; reason = 'partition style GPT' }) }
        }
        $hostName = if ($global:AzlHostname.ContainsKey($name)) { $global:AzlHostname[$name] } else { $name }
        # A guarded change that ended Unknown in the apply; and, in the verification, what the node says about the changes it was asked about.
        $guard = @(if ($phase -eq 'Apply' -and $global:AzlGuardUnknown -contains $name) { [pscustomobject]@{ group = 'Management'; state = 'Unknown'; changeId = "chg-$name"; reason = 'the node did not answer'; nextAction = 'Wait.' } })
        $pendingGuard = @(if ($Parameters.ContainsKey('ReconcileChangeId')) { foreach ($id in $Parameters.ReconcileChangeId) { [pscustomobject]@{ changeId = $id; group = 'Management'; state = $global:AzlPendingState; reason = "the node says $($global:AzlPendingState)" } } })
        $entry = [pscustomobject]@{
            name = $name; hostname = $hostName; osVersion = '10.0.26100.1'; converged = $done; restarted = $false; ports = @(); sanDisks = @([pscustomobject]@{ uid = 'UID1' })
            changes = @(if ($phase -eq 'Apply') { [pscustomobject]@{ Pass = 1; Id = 'Dns'; Status = 'changed'; Detail = 'set' } }); plan = $plan; wipe = $wipe; guard = $guard; pendingGuard = $pendingGuard
        }
        [pscustomobject]@{ ExitCode = 0; Error = ''; Unknown = $false; Report = [pscustomobject]@{ nodes = @($entry) } }
    }

    function Clear-Fake {
        $global:AzlCalls = [System.Collections.Generic.List[object]]::new()
        $global:AzlApplied = [System.Collections.Generic.HashSet[string]]::new()
        $global:AzlFail = @()
        $global:AzlConverged = @()
        $global:AzlHostname = @{}
        $global:AzlGuardUnknown = @()
        $global:AzlPendingState = 'InProgress'
        $global:AzlPortAnswers = $true
        $global:AzlOpened = @()
        $global:AzlArcStatus = 'Connected'
        $global:AzlArcNone = @()
        $global:AzlRegistered = [System.Collections.Generic.List[string]]::new()
        $global:AzlTrustedHostsInitial = ''
        $global:AzlTrustedHostsDuring = $null
    }

    function Invoke-Run {
        param([string]$Infra, [string[]]$Handoff, [string]$Mode = 'Plan', [hashtable]$Extra = @{})
        $out = Join-Path $TestDrive "out-$([guid]::NewGuid().ToString('N').Substring(0, 6))"
        # A fake TrustedHosts store: a test never changes the setting of the machine it runs on.
        $global:AzlTrustedHosts = $global:AzlTrustedHostsInitial
        $store = [pscustomobject]@{ Supported = $true; Get = { $global:AzlTrustedHosts }; Set = { param($Value) $global:AzlTrustedHosts = $Value } }
        $arguments = @{ InfrastructureFile = $Infra; Mode = $Mode; ReportDirectory = $out; SkipValidation = $true; TrustedHostsStore = $store } + $Extra
        if ($Handoff) { $arguments.HandoffPath = $Handoff }
        $result = Invoke-AzlOsConfiguration @arguments 6>$null 3>$null
        $result | Add-Member -NotePropertyName Out -NotePropertyValue $out -Force
        return $result
    }
}

Describe 'OS configuration run' {
BeforeEach {
    Clear-Fake
    # One node after the other: the fakes below are mocks of this runspace. The parallel apply has its own tests.
    InModuleScope AzlOsConfigurationRun { $script:ApplyThrottleDefault = 1; $script:ApplyRunspaceSetup = '' }
    Mock -ModuleName AzlOsConfigurationRun Invoke-AzlSetNodeConfiguration { New-FakeSetResult $Parameters }
    Mock -ModuleName AzlOsConfigurationRun Test-AzlAzureSignedIn { $true }
    Mock -ModuleName AzlOsConfigurationRun Test-AzlWinRmPort { [bool]$global:AzlPortAnswers -or ($global:AzlOpened -contains $Address) }
    Mock -ModuleName AzlOsConfigurationRun Invoke-AzlRemotingPreCheck {
        foreach ($c in $Candidate) { [pscustomobject]@{ Node = $c.Name; Reachable = ([bool]$global:AzlPortAnswers -or (@($c.Addresses) | Where-Object { $_ -in $global:AzlOpened })); Address = @($c.Addresses)[0]; Port = 5985; Result = $(if ($global:AzlPortAnswers -or (@($c.Addresses) | Where-Object { $_ -in $global:AzlOpened })) { 'Open' } else { 'TimedOut' }); Credential = 'vault'; Diagnosis = 'no answer'; Tried = @($c.Addresses) } }
    }
    Mock -ModuleName AzlOsConfigurationRun Get-AzlSecret { 'P@ssw0rd-from-the-vault-not-printed' }
    Mock -ModuleName AzlOsConfigurationRun Find-AzlArcMachine {
        if ($HostName -in $global:AzlArcNone) { return $null }
        [pscustomobject]@{ Name = $ArcMachineName; ResourceId = "/subscriptions/x/resourceGroups/$ResourceGroup/providers/Microsoft.HybridCompute/machines/$ArcMachineName"; Location = 'eastus'; Status = $global:AzlArcStatus; Interfaces = @() }
    }
    Mock -ModuleName AzlOsConfigurationRun New-AzlWinRmTransport { [pscustomobject]@{ Kind = 'WinRM' } }
    # The identity read (the first authenticated connection): the machine at the address is the node itself (its name and the fixture's management MACs).
    Mock -ModuleName AzlOsConfigurationRun Get-AzlRunNodeIdentity { [pscustomobject]@{ ComputerName = $Name.ToUpperInvariant(); Mac = @('00:00:5E:00:53:10', '00:00:5E:00:53:20') } }
    Mock -ModuleName AzlOsConfigurationRun Invoke-AzlNodeScript { [pscustomobject]@{ caption = 'Microsoft Azure Stack HCI'; build = 26100; host = 'WIN-X' } }
    Mock -ModuleName AzlOsConfigurationRun Invoke-AzlArcRegistration {
        $global:AzlRegistered.Add($Record.name)
        [pscustomobject]@{ Name = $Record.name; Status = 'Connected'; ResourceId = '/x' }
    }
}

Describe 'Handoff merge' {
    It 'reads one file' {
        $m = Merge-AzlHandoff -Path $script:HandoffFixture
        $m.Files.Count | Should -Be 1
        @($m.Map.Keys | Sort-Object) | Should -Be @('iic-n01', 'iic-n02')
    }
    It 'reads a list of files and merges the nodes' {
        $dir = Get-TestHandoffDirectory
        $m = Merge-AzlHandoff -Path @((Join-Path $dir 'iic-n01.ztp-handoff.json'), (Join-Path $dir 'iic-n02.ztp-handoff.json'))
        $m.Files.Count | Should -Be 2
        @($m.Map.Keys | Sort-Object) | Should -Be @('iic-n01', 'iic-n02')
        $m.Map['iic-n02'].File | Should -BeLike '*iic-n02.ztp-handoff.json'
    }
    It 'reads a directory: every *.ztp-handoff.json and nothing else' {
        $dir = Get-TestHandoffDirectory
        $m = Merge-AzlHandoff -Path $dir
        $m.Files.Count | Should -Be 2
        $m.Files | ForEach-Object { $_ | Should -BeLike '*.ztp-handoff.json' }
    }
    It 'rejects a node that is in two files, naming both' {
        $dir = Get-TestHandoffDirectory -Duplicate
        $caught = $null
        try { Merge-AzlHandoff -Path $dir } catch { $caught = $_ }
        $caught | Should -Not -BeNullOrEmpty
        $caught.Exception.Data['AzlInput'] | Should -BeTrue
        $caught.Exception.Message | Should -Match "iic-n01.*two handoff files"
        $caught.Exception.Message | Should -Match 'again\.ztp-handoff\.json'
    }
    It 'rejects a path that does not exist and a directory with no handoff' {
        { Merge-AzlHandoff -Path (Join-Path $TestDrive 'nope.json') } | Should -Throw '*not found*'
        $empty = Join-Path $TestDrive 'empty-dir'
        $null = New-Item -ItemType Directory -Path $empty
        { Merge-AzlHandoff -Path $empty } | Should -Throw '*No *.ztp-handoff.json*'
    }
    It 'finds a node by name and returns $null for a node no file names' {
        $m = Merge-AzlHandoff -Path (Get-TestHandoffDirectory -Nodes @('iic-n01'))
        (Find-AzlMergedHandoff -Merged $m -Name 'iic-n01').File | Should -BeLike '*iic-n01.ztp-handoff.json'
        Find-AzlMergedHandoff -Merged $m -Name 'iic-n02' | Should -BeNullOrEmpty
        Find-AzlMergedHandoff -Merged $null -Name 'iic-n01' | Should -BeNullOrEmpty
    }
}

Describe 'Which method?' {
    BeforeAll {
        function Get-TestEvidence([hashtable]$With = @{}) {
            $base = @{ HandoffPresent = $false; HandoffReady = $false; HandoffNote = ''; HandoffFile = ''; HandoffContradiction = ''; ArcFound = $false; ArcStatus = ''; ArcResourceId = ''; ArcError = ''; WinRmAnswers = $null; WinRmAddress = ''; WinRmNote = ''; Addresses = @() }
            foreach ($k in $With.Keys) { $base[$k] = $With[$k] }
            [pscustomobject]$base
        }
    }
    It 'declared simplified with a ready handoff: the ZTP path over WinRM, no warning' {
        $r = Resolve-AzlNodeMethod -Node n1 -Declared simplified -Evidence (Get-TestEvidence @{ HandoffPresent = $true; HandoffReady = $true; ArcFound = $true; ArcStatus = 'Connected' })
        $r.Method | Should -Be 'Ztp'
        $r.Source | Should -Be 'declared'
        $r.Transport | Should -Be 'WinRM'
        $r.Warnings | Should -BeNullOrEmpty
        $r.Errors | Should -BeNullOrEmpty
    }
    It 'declared simplified with only a Connected Arc machine: the ZTP path' {
        (Resolve-AzlNodeMethod -Node n1 -Declared simplified -Evidence (Get-TestEvidence @{ ArcFound = $true; ArcStatus = 'Connected' })).Method | Should -Be 'Ztp'
    }
    It 'declared iso and no handoff, answering on WinRM: the ISO path over WinRM' {
        $r = Resolve-AzlNodeMethod -Node n1 -Declared iso -Evidence (Get-TestEvidence @{ WinRmAnswers = $true; WinRmAddress = '192.0.2.11' })
        $r.Method | Should -Be 'Iso'
        $r.Transport | Should -Be 'WinRM'
        $r.Warnings | Should -BeNullOrEmpty
    }
    It 'declared iso and already a Connected Arc machine: the ISO path, still reached over WinRM (Arc is never chosen automatically)' {
        $r = Resolve-AzlNodeMethod -Node n1 -Declared iso -Evidence (Get-TestEvidence @{ ArcFound = $true; ArcStatus = 'Connected' })
        $r.Method | Should -Be 'Iso'
        $r.Transport | Should -Be 'WinRM'
    }
    It 'declared iso but a ready handoff exists: the evidence wins, with a warning naming both' {
        $r = Resolve-AzlNodeMethod -Node n1 -Declared iso -Evidence (Get-TestEvidence @{ HandoffPresent = $true; HandoffReady = $true })
        $r.Method | Should -Be 'Ztp'
        $r.Source | Should -Be 'evidence'
        $r.Warnings.Count | Should -Be 1
        $r.Warnings[0] | Should -Match "'iso'"
        $r.Warnings[0] | Should -Match 'handoff'
    }
    It 'declared simplified but no handoff and no Arc, answering on WinRM: the ISO path, with a warning naming both' {
        $r = Resolve-AzlNodeMethod -Node n1 -Declared simplified -Evidence (Get-TestEvidence @{ WinRmAnswers = $true })
        $r.Method | Should -Be 'Iso'
        $r.Source | Should -Be 'evidence'
        $r.Warnings[0] | Should -Match "'simplified'"
        $r.Warnings[0] | Should -Match 'WinRM'
    }
    It 'declared simplified, no evidence, nothing reachable: an error (exit 2 in the run)' {
        $r = Resolve-AzlNodeMethod -Node n1 -Declared simplified -Evidence (Get-TestEvidence @{ WinRmAnswers = $false; WinRmNote = 'no answer on TCP 5985 at 192.0.2.11' })
        $r.Method | Should -BeNullOrEmpty
        $r.Errors.Count | Should -Be 1
        $r.Errors[0] | Should -Match 'nothing reachable'
        $r.Errors[0] | Should -Match '192.0.2.11'
    }
    It 'declared iso, no Arc and nothing answering: an error that says what to do' {
        $r = Resolve-AzlNodeMethod -Node n1 -Declared iso -Evidence (Get-TestEvidence @{ WinRmAnswers = $false; WinRmNote = 'no answer' })
        $r.Errors.Count | Should -Be 1
        $r.Errors[0] | Should -Match 'WinRM'
    }
    It 'a handoff that is not ready does not count as ZTP evidence' {
        $r = Resolve-AzlNodeMethod -Node n1 -Declared simplified -Evidence (Get-TestEvidence @{ HandoffPresent = $true; HandoffReady = $false; HandoffNote = 'ready is false' })
        $r.Method | Should -BeNullOrEmpty
        $r.Errors[0] | Should -Match 'ready is false'
    }
    It 'contradictory evidence (the handoff is for another resource group) is an error even with a forced method' {
        foreach ($force in 'Auto', 'Ztp', 'Iso') {
            $r = Resolve-AzlNodeMethod -Node n1 -Declared simplified -Force $force -Evidence (Get-TestEvidence @{ HandoffPresent = $true; HandoffReady = $true; HandoffContradiction = 'the handoff is for resource group other' })
            $r.Method | Should -BeNullOrEmpty
            $r.Errors[0] | Should -Match 'Contradictory'
        }
    }
    It '-Method Iso is taken as given; -Method Ztp needs a handoff or an Arc machine' {
        $iso = Resolve-AzlNodeMethod -Node n1 -Declared simplified -Force Iso -Evidence (Get-TestEvidence @{ HandoffPresent = $true; HandoffReady = $true })
        $iso.Method | Should -Be 'Iso'
        $iso.Source | Should -Be 'forced'
        (Resolve-AzlNodeMethod -Node n1 -Declared iso -Force Ztp -Evidence (Get-TestEvidence @{ ArcFound = $true; ArcStatus = 'Connected' })).Method | Should -Be 'Ztp'
        $none = Resolve-AzlNodeMethod -Node n1 -Declared iso -Force Ztp -Evidence (Get-TestEvidence)
        $none.Errors[0] | Should -Match 'Method Ztp'
    }
    It 'gives the ZTP path without Hostname and Arc registration, the ISO path with both' {
        (Get-AzlNodeStepList -Method Ztp) | Should -Not -Contain 'Hostname'
        (Get-AzlNodeStepList -Method Ztp) | Should -Not -Contain 'ArcRegistration'
        (Get-AzlNodeStepList -Method Ztp) | Should -Contain 'ClearStorage'
        (Get-AzlNodeStepList -Method Iso) | Should -Contain 'Hostname'
        (Get-AzlNodeStepList -Method Iso) | Should -Contain 'ArcRegistration'
        (Get-AzlNodeStepList -Method Iso) | Should -Contain 'Network'
        (Get-AzlNodeStepList -Method Iso -Step Hostname, Dns) | Should -Be @('Dns', 'Hostname')
        (Get-AzlNodeStepList -Method Ztp -Step Hostname) | Should -BeNullOrEmpty
    }
}

Describe 'The run: order of operations' {
    It 'Plan mode: plans every node, applies nothing, writes the plan report, exits 0 with changes pending' {
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified' }
        $r = Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory)
        @($global:AzlCalls | ForEach-Object { "$($_.Node)/$($_.Phase)" }) | Should -Be @('iic-n01/Plan', 'iic-n02/Plan')
        $r.ExitCode | Should -Be 0
        Test-Path (Join-Path $r.Out 'plan-report.json') | Should -BeTrue
        Test-Path (Join-Path $r.Out 'report.json') | Should -BeTrue
        Test-Path (Join-Path $r.Out 'summary.md') | Should -BeTrue
        @($r.Records | Where-Object { $_.pendingChanges -gt 0 }).Count | Should -Be 2
    }
    It 'Apply mode: plan for ALL nodes, then apply node by node, then a verification plan per node' {
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified' }
        $r = Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory) -Mode Apply
        @($global:AzlCalls | ForEach-Object { "$($_.Node)/$($_.Phase)" }) | Should -Be @('iic-n01/Plan', 'iic-n02/Plan', 'iic-n01/Apply', 'iic-n02/Apply', 'iic-n01/Plan', 'iic-n02/Plan')
        $r.ExitCode | Should -Be 0
        @($r.Records | Where-Object converged).Count | Should -Be 2
        $report = Get-Content -LiteralPath (Join-Path $r.Out 'report.json') -Raw | ConvertFrom-Json
        $report.nodes[0].converged | Should -BeTrue
        $report.nodes[0].changes.Count | Should -BeGreaterThan 0
    }
    It 'Apply mode: a node with nothing to change is not applied and counts as converged' {
        $global:AzlConverged = @('iic-n01')
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified' }
        $r = Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory) -Mode Apply
        @($global:AzlCalls | Where-Object { $_.Phase -eq 'Apply' } | ForEach-Object Node) | Should -Be @('iic-n02')
        $r.ExitCode | Should -Be 0
    }
    It 'the step list follows the method: the ZTP nodes skip Hostname' {
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified' }
        $null = Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory)
        foreach ($c in $global:AzlCalls) {
            $c.Params.Step | Should -Not -Contain 'Hostname'
            $c.Params.Transport | Should -Be 'WinRM'
            $c.Params.HandoffFile | Should -BeLike '*.ztp-handoff.json'
        }
    }
    It '-Node limits the run, and an unknown node is bad input (exit 2)' {
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified' }
        $r = Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory) -Extra @{ Node = @('iic-n02') }
        @($global:AzlCalls | ForEach-Object Node | Select-Object -Unique) | Should -Be @('iic-n02')
        (Invoke-Run -Infra $infra -Extra @{ Node = @('iic-n09') }).ExitCode | Should -Be 2
    }
    It '-Step limits the steps' {
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified' }
        $null = Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory) -Extra @{ Step = @('Dns', 'Time', 'Hostname') }
        $global:AzlCalls[0].Params.Step | Should -Be @('Dns', 'Time') -Because 'Hostname is not a ZTP-path step'
    }
}

Describe 'The run: failures' {
    It 'a failed node does not stop the others, is recorded, and the exit code is 1' {
        $global:AzlFail = @('iic-n01')
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified' }
        $r = Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory) -Mode Apply
        @($global:AzlApplied) | Should -Be @('iic-n02')
        $n1 = $r.Records | Where-Object { $_.name -eq 'iic-n01' }
        $n1.converged | Should -BeFalse
        ($n1.errors -join ' ') | Should -Match 'boom'
        ($r.Records | Where-Object { $_.name -eq 'iic-n02' }).converged | Should -BeTrue
        $r.ExitCode | Should -Be 1
        $report = Get-Content -LiteralPath (Join-Path $r.Out 'report.json') -Raw | ConvertFrom-Json
        $report.exitCode | Should -Be 1
        $report.nodes[0].errors.Count | Should -BeGreaterThan 0
    }
    It '-ContinueOnNodeFailure:$false stops at the first failed node and skips the rest' {
        $global:AzlFail = @('iic-n01')
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified' }
        $r = Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory) -Mode Apply -Extra @{ ContinueOnNodeFailure = $false }
        @($global:AzlApplied).Count | Should -Be 0
        ($r.Records | Where-Object { $_.name -eq 'iic-n02' }).status | Should -Be 'skipped'
        $r.ExitCode | Should -Be 1
    }
    It 'a ZTP node whose computer name differs is not renamed; the verification fails it' {
        $global:AzlHostname = @{ 'iic-n01' = 'WIN-WRONG' }
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified' }
        $r = Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory)
        ($r.Records[0].errors -join ' ') | Should -Match 'computer name'
        $r.ExitCode | Should -Be 1
    }
    It 'a node that cannot be read in the plan fails and the exit code is 1; the other node is still planned' {
        Mock -ModuleName AzlOsConfigurationRun Invoke-AzlSetNodeConfiguration {
            if ($Parameters.Node[0] -eq 'iic-n01') { return [pscustomobject]@{ ExitCode = 1; Error = 'no Arc machine'; Unknown = $false; Report = $null } }
            New-FakeSetResult $Parameters
        }
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified' }
        $r = Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory)
        $r.ExitCode | Should -Be 1
        $r.Records[0].status | Should -Be 'failed'
        $r.Records[1].status | Should -Be 'planned'
    }
}

Describe 'A guarded change that ended Unknown is not a converged node' {
    It 'the verification pass reads the pending change; while the node says InProgress the node is not converged and the exit code is 1' {
        $global:AzlGuardUnknown = @('iic-n01')
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified' }
        $r = Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory) -Mode Apply
        $verify = @($global:AzlCalls | Where-Object { $_.Node -eq 'iic-n01' -and $_.Phase -eq 'Plan' })[-1]
        @($verify.Params.ReconcileChangeId) | Should -Be @('chg-iic-n01')
        $n1 = $r.Records | Where-Object { $_.name -eq 'iic-n01' }
        $n1.converged | Should -BeFalse
        @($n1.pendingGuard).Count | Should -Be 1
        $n1.pendingGuard[0].changeId | Should -Be 'chg-iic-n01'
        ($r.Records | Where-Object { $_.name -eq 'iic-n02' }).converged | Should -BeTrue
        $r.ExitCode | Should -Be 1
        $report = Get-Content -LiteralPath (Join-Path $r.Out 'report.json') -Raw | ConvertFrom-Json
        @($report.nodes[0].pendingGuard).Count | Should -Be 1
    }
    It 'once the node says Committed the change is reconciled and the node converges' {
        $global:AzlGuardUnknown = @('iic-n01')
        $global:AzlPendingState = 'Committed'
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified' }
        $r = Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory) -Mode Apply
        ($r.Records | Where-Object { $_.name -eq 'iic-n01' }).converged | Should -BeTrue
        @(($r.Records | Where-Object { $_.name -eq 'iic-n01' }).pendingGuard).Count | Should -Be 0
        $r.ExitCode | Should -Be 0
    }
    It 'a change the node rolled back is an error of the node, not a pending one' {
        $global:AzlGuardUnknown = @('iic-n01')
        $global:AzlPendingState = 'RolledBack'
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified' }
        $r = Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory) -Mode Apply
        $n1 = $r.Records | Where-Object { $_.name -eq 'iic-n01' }
        $n1.converged | Should -BeFalse
        ($n1.errors -join ' ') | Should -Match 'RolledBack'
        $r.ExitCode | Should -Be 1
    }
    It 'a node with no unfinished guard is not asked about any' {
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified' }
        $null = Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory) -Mode Apply
        foreach ($c in $global:AzlCalls) { $c.Params.ContainsKey('ReconcileChangeId') | Should -BeFalse }
    }
}

Describe 'The run: nodes applied at the same time (issue 31)' {
    BeforeEach {
        $script:Marker = Join-Path $TestDrive "par-$([guid]::NewGuid().ToString('N').Substring(0, 6))"
        $null = New-Item -ItemType Directory -Path $script:Marker
        $global:AzlMarker = $script:Marker
        Mock -ModuleName AzlOsConfigurationRun Invoke-AzlSetNodeConfiguration {
            foreach ($f in Get-ChildItem -LiteralPath $global:AzlMarker -Filter '*.applied') { [void]$global:AzlApplied.Add($f.BaseName) }
            New-FakeSetResult $Parameters
        }
        # The fake of a parallel runspace: an apply says it started and then waits for the other node's apply to start, so it only succeeds when both run at once.
        InModuleScope AzlOsConfigurationRun -Parameters @{ Marker = $script:Marker } {
            param($Marker)
            $script:ApplyThrottleDefault = 0
            $script:ApplyRunspaceSetup = @'
function script:Invoke-AzlSetNodeConfiguration {
    param($Parameters, $EventContext, $EventRecord, $EventPhase)
    $name = $Parameters.Node[0]
    Set-Content -LiteralPath (Join-Path '__DIR__' "$name.started") -Value '1'
    $end = [datetime]::UtcNow.AddSeconds(30)
    while (@(Get-ChildItem -LiteralPath '__DIR__' -Filter '*.started').Count -lt 2 -and [datetime]::UtcNow -lt $end) { Start-Sleep -Milliseconds 100 }
    if (@(Get-ChildItem -LiteralPath '__DIR__' -Filter '*.started').Count -lt 2) { return [pscustomobject]@{ ExitCode = 1; Error = 'the other node never started'; Unknown = $false; Report = $null } }
    Set-Content -LiteralPath (Join-Path '__DIR__' "$name.applied") -Value '1'
    $entry = [pscustomobject]@{ name = $name; restarted = $false; changes = @([pscustomobject]@{ Pass = 1; Id = 'Dns'; Status = 'changed'; Detail = 'set' }) }
    [pscustomobject]@{ ExitCode = 0; Error = ''; Unknown = $false; Report = [pscustomobject]@{ nodes = @($entry) } }
}
'@.Replace('__DIR__', $Marker)
        }
    }

    It 'applies both nodes at once, then verifies each, and both converge' {
        $r = Invoke-Run -Infra (Get-TestInfra) -Handoff (Get-TestHandoffDirectory) -Mode Apply
        @($r.Records | ForEach-Object { $_.errors }) | Should -BeNullOrEmpty
        @(Get-ChildItem -LiteralPath $script:Marker -Filter '*.applied').Count | Should -Be 2
        @($r.Records | Where-Object { $_.converged }).Count | Should -Be 2
        @($r.Records | ForEach-Object { @($_.changes).Count }) | Should -Be @(1, 1)
        $r.ExitCode | Should -Be 0
    }

    It 'applyThrottle 1 applies one node after the other' {
        $r = Invoke-Run -Infra (Get-TestInfra) -Handoff (Get-TestHandoffDirectory) -Mode Apply -Extra @{ Settings = @{ applyThrottle = 1 } }
        @($global:AzlCalls | ForEach-Object { "$($_.Node)/$($_.Phase)" }) | Should -Contain 'iic-n02/Apply'
        @(Get-ChildItem -LiteralPath $script:Marker -Filter '*.started').Count | Should -Be 0
        $r.ExitCode | Should -Be 0
    }

    It 'applyThrottle must be a whole number of nodes' {
        { InModuleScope AzlOsConfigurationRun { Get-AzlRunSetting -Settings @{ applyThrottle = 0 } } } | Should -Throw '*applyThrottle*'
    }
}

Describe 'Exit codes' {
    BeforeAll {
        function Get-TestRec($Status = 'planned', $Errors = @(), $Converged = $true, $Blocked = 0, $Pending = 0) { [pscustomobject]@{ status = $Status; errors = $Errors; converged = $Converged; blocked = $Blocked; pendingChanges = $Pending } }
    }
    It '0 when every node converged' { Get-AzlOsConfigurationExitCode -Record @((Get-TestRec), (Get-TestRec)) -Mode Apply | Should -Be 0 }
    It '1 when a node did not converge in Apply' { Get-AzlOsConfigurationExitCode -Record @((Get-TestRec), (Get-TestRec -Converged $false -Pending 1)) -Mode Apply | Should -Be 1 }
    It '1 when a node failed or was skipped' {
        Get-AzlOsConfigurationExitCode -Record @((Get-TestRec -Status failed -Converged $false)) -Mode Plan | Should -Be 1
        Get-AzlOsConfigurationExitCode -Record @((Get-TestRec -Status skipped -Converged $false)) -Mode Plan | Should -Be 1
    }
    It '1 when a guarded change of a node is still unreconciled, whatever else says converged' {
        $r = Get-TestRec
        $r | Add-Member -NotePropertyName pendingGuard -NotePropertyValue @([pscustomobject]@{ changeId = 'x'; state = 'Unknown' })
        Get-AzlOsConfigurationExitCode -Record @($r) -Mode Apply | Should -Be 1
    }
    It '1 when a node is blocked, in Plan too' { Get-AzlOsConfigurationExitCode -Record @((Get-TestRec -Blocked 1 -Converged $false)) -Mode Plan | Should -Be 1 }
    It 'Plan: pending changes are expected (0), unless -FailOnPendingChanges' {
        Get-AzlOsConfigurationExitCode -Record @((Get-TestRec -Converged $false -Pending 2)) -Mode Plan | Should -Be 0
        Get-AzlOsConfigurationExitCode -Record @((Get-TestRec -Converged $false -Pending 2)) -Mode Plan -FailOnPendingChanges | Should -Be 1
    }
    It '1 for a cluster problem (the nodes do not see the same SAN disks); 2 for bad input' {
        Get-AzlOsConfigurationExitCode -Record @((Get-TestRec)) -ClusterProblem @('SAN differs') | Should -Be 1
        Get-AzlOsConfigurationExitCode -Record @() -InputError | Should -Be 2
    }
    It 'the entry script exits 2 on bad input (missing infrastructure file) without touching anything' {
        $out = Join-Path $TestDrive 'exit2'
        $null = & pwsh -NoProfile -File $script:EntryScript -InfrastructureFile (Join-Path $TestDrive 'missing.yml') -ReportDirectory $out 2>&1
        $LASTEXITCODE | Should -Be 2
    }
    It 'the entry script exits 2 for duplicate handoffs' {
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified' }
        $dir = Get-TestHandoffDirectory -Duplicate
        $null = & pwsh -NoProfile -File $script:EntryScript -InfrastructureFile $infra -HandoffPath $dir -SkipValidation -ReportDirectory (Join-Path $TestDrive 'exit2b') 2>&1
        $LASTEXITCODE | Should -Be 2
    }
}

Describe 'Bad input stops the run before anything is planned' {
    It 'duplicate handoffs: exit 2, no node called' {
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified' }
        $r = Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory -Duplicate)
        $r.ExitCode | Should -Be 2
        $global:AzlCalls.Count | Should -Be 0
    }
    It 'contradictory evidence (handoff for another resource group): exit 2' {
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified' }
        $r = Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory -Change { param($h) $h.resourceGroup = 'rg-other' })
        $r.ExitCode | Should -Be 2
        $r.Message | Should -Match 'Contradictory'
        $global:AzlCalls.Count | Should -Be 0
    }
    It 'declared simplified, no handoff, no Arc machine, nothing answering: exit 2 with the reason' {
        $global:AzlArcNone = @('iic-n01', 'iic-n02'); $global:AzlPortAnswers = $false
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified' }
        $r = Invoke-Run -Infra $infra
        $r.ExitCode | Should -Be 2
        $r.Message | Should -Match 'nothing reachable'
        $global:AzlCalls.Count | Should -Be 0
    }
    It 'an Arc node (explicit -Transport ArcRunCommand) without an Azure sign-in: exit 2' {
        Mock -ModuleName AzlOsConfigurationRun Test-AzlAzureSignedIn { $false }
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified' }
        $r = Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory) -Extra @{ Transport = 'ArcRunCommand' }
        $r.ExitCode | Should -Be 2
        $r.Message | Should -Match 'sign-in'
    }
    It 'an unknown run setting is bad input' {
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified' }
        (Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory) -Extra @{ Settings = @{ retries = 5 } }).ExitCode | Should -Be 2
    }
}

Describe 'Mixed cluster and the ISO path' {
    BeforeEach {
        # n01 came from ZTP (handoff, Arc connected); n02 was installed from an ISO: no handoff, no Arc machine yet, answers on WinRM.
        $global:AzlArcNone = @('iic-n02')
        $script:MixedInfra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified'; $d.nodes[1].maintenance_address = '192.0.2.112' }
        $script:MixedHandoff = Get-TestHandoffDirectory -Nodes @('iic-n01')
    }
    It 'resolves each node on its own and records method and evidence in the report' {
        $r = Invoke-Run -Infra $script:MixedInfra -Handoff $script:MixedHandoff
        $r.ExitCode | Should -Be 0
        $n1 = $r.Records | Where-Object { $_.name -eq 'iic-n01' }
        $n2 = $r.Records | Where-Object { $_.name -eq 'iic-n02' }
        $n1.method | Should -Be 'Ztp'
        $n2.method | Should -Be 'Iso'
        $n2.methodSource | Should -Be 'evidence'
        $n2.transport | Should -Be 'WinRM'
        $n2.methodWarnings.Count | Should -Be 1
        $report = Get-Content -LiteralPath (Join-Path $r.Out 'report.json') -Raw | ConvertFrom-Json
        $report.nodes[0].method.resolved | Should -Be 'Ztp'
        $report.nodes[0].evidence.handoff.ready | Should -BeTrue
        $report.nodes[0].evidence.arc.status | Should -Be 'Connected'
        $report.nodes[1].method.resolved | Should -Be 'Iso'
        $report.nodes[1].method.declared | Should -Be 'simplified'
        $report.nodes[1].evidence.winrm.answers | Should -BeTrue
        $report.nodes[1].evidence.handoff.present | Should -BeFalse
    }
    It 'the ISO node gets the ISO steps (Hostname, Arc registration) over WinRM with the vault credential, never in a report' {
        $r = Invoke-Run -Infra $script:MixedInfra -Handoff $script:MixedHandoff
        $call = $global:AzlCalls | Where-Object Node -eq 'iic-n02' | Select-Object -First 1
        $call.Params.Transport | Should -Be 'WinRM'
        $call.Params.Step | Should -Contain 'Hostname'
        $call.Params.Credential | Should -BeOfType [pscredential]
        $call.Params.Credential.UserName | Should -Be 'azl-admin'
        $call.Params.NodeAddress['iic-n02'] | Should -Not -BeNullOrEmpty
        ($r.Records | Where-Object { $_.name -eq 'iic-n02' }).steps | Should -Contain 'ArcRegistration'
        $text = (Get-Content -LiteralPath (Join-Path $r.Out 'report.json') -Raw) + (Get-Content -LiteralPath (Join-Path $r.Out 'summary.md') -Raw)
        $text | Should -Not -Match 'P@ssw0rd'
    }
    It 'plans the Arc registration of the ISO node and registers it only in Apply, once' {
        $plan = Invoke-Run -Infra $script:MixedInfra -Handoff $script:MixedHandoff
        $item = ($plan.Records | Where-Object { $_.name -eq 'iic-n02' }).plan | Where-Object Step -eq 'ArcRegistration'
        $item.Action | Should -Be 'Change'
        $global:AzlRegistered.Count | Should -Be 0
        $null = Invoke-Run -Infra $script:MixedInfra -Handoff $script:MixedHandoff -Mode Apply
        @($global:AzlRegistered) | Should -Be @('iic-n02')
    }
    It 'an ISO node that is already a Connected Arc machine needs no registration' {
        $global:AzlArcNone = @()
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'iso' }
        $r = Invoke-Run -Infra $infra
        foreach ($rec in $r.Records) {
            $rec.method | Should -Be 'Iso'
            $rec.transport | Should -Be 'WinRM'
            ($rec.plan | Where-Object Step -eq 'ArcRegistration').Action | Should -Be 'Ok'
        }
    }
    It 'a precondition failure on the ISO path (wrong OS build) is exit 2 with the node named' {
        Mock -ModuleName AzlOsConfigurationRun Invoke-AzlNodeScript { [pscustomobject]@{ caption = 'Windows Server 2016'; build = 14393; host = 'X' } }
        $r = Invoke-Run -Infra $script:MixedInfra -Handoff $script:MixedHandoff
        $r.ExitCode | Should -Be 2
        $r.Message | Should -Match 'iic-n02'
        $r.Message | Should -Match '26100'
        $global:AzlCalls.Count | Should -Be 0
    }
    It 'K6: the 23H2 build 25398 is refused and the 2611 build 26100.33822 passes' {
        Mock -ModuleName AzlOsConfigurationRun Invoke-AzlNodeScript { [pscustomobject]@{ caption = 'Microsoft Azure Stack HCI'; build = 25398; host = 'X' } }
        $r = Invoke-Run -Infra $script:MixedInfra -Handoff $script:MixedHandoff
        $r.ExitCode | Should -Be 2
        $r.Message | Should -Match 'build is 25398'
        $r.Message | Should -Match 'needs OS build 26100'
        Mock -ModuleName AzlOsConfigurationRun Invoke-AzlNodeScript { [pscustomobject]@{ caption = 'Microsoft Azure Stack HCI'; build = 26100; host = 'X' } }
        $ok = Invoke-Run -Infra $script:MixedInfra -Handoff $script:MixedHandoff
        $ok.Message | Should -Not -Match 'OS build is'
    }
    It 'a refused credential is reported as a credential problem' {
        Mock -ModuleName AzlOsConfigurationRun Invoke-AzlNodeScript { throw 'Access is denied.' }
        $r = Invoke-Run -Infra $script:MixedInfra -Handoff $script:MixedHandoff
        $r.ExitCode | Should -Be 2
        $r.Message | Should -Match 'refused'
        $r.Message | Should -Not -Match 'P@ssw0rd'
    }
    It 'no route to the node is reported with the address' {
        $global:AzlPortAnswers = $true
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'iso'; $d.scenario.environment_class = 'lab' }
        $global:AzlArcNone = @('iic-n01', 'iic-n02')
        $calls = 0
        Mock -ModuleName AzlOsConfigurationRun Test-AzlWinRmPort { $global:AzlPortCalls++; $global:AzlPortCalls -le 2 }
        $global:AzlPortCalls = 0
        $r = Invoke-Run -Infra $infra
        $r.ExitCode | Should -Be 2
        $r.Message | Should -Match '5985'
    }
    It 'forcing -Method Iso on a ZTP cluster uses the ISO steps' {
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified' }
        $r = Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory) -Extra @{ Method = 'Iso' }
        ($r.Records | ForEach-Object method | Select-Object -Unique) | Should -Be 'Iso'
        $r.Records[0].methodSource | Should -Be 'forced'
    }
}

Describe 'Storage wipe (os_configuration.clear_storage)' {
    It 'is off by default: no ClearStorage switch reaches the script and the list says nothing is wiped' {
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified' }
        $r = Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory) -Mode Apply
        foreach ($c in $global:AzlCalls) { $c.Params.ContainsKey('ClearStorage') | Should -BeFalse }
        Get-Content -LiteralPath (Join-Path $r.Out 'wipe-list.txt') -Raw | Should -Match 'Storage wipe: off'
    }
    It 'the key in the master file turns it on for every call and the plan lists the disks per node' {
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified'; $d.os_configuration = [ordered]@{ clear_storage = $true } }
        $r = Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory)
        foreach ($c in $global:AzlCalls) { $c.Params.ClearStorage | Should -BeTrue }
        $text = Get-Content -LiteralPath (Join-Path $r.Out 'wipe-list.txt') -Raw
        $text | Should -Match 'WOULD BE WIPED'
        $text | Should -Match 'iic-n01: 1 disk\(s\)'
        $text | Should -Match "#3 NVMe 1000 GB serial SN-iic-n01 model 'ACME NVMe 1T' GPT"
        $text | Should -Match "#3 NVMe 1000 GB serial SN-iic-n02 model 'ACME NVMe 1T' GPT"
        $text | Should -Match 'os_configuration.clear_storage in the master file'
        @($r.WipeList).Count | Should -Be 2
        $report = Get-Content -LiteralPath (Join-Path $r.Out 'report.json') -Raw | ConvertFrom-Json
        $report.clearStorage.enabled | Should -BeTrue
        $report.wipeList.Count | Should -Be 2
        (Get-Content -LiteralPath (Join-Path $r.Out 'summary.md') -Raw) | Should -Match 'iic-n01'
    }
    It 'in Apply mode the wipe list is printed before anything is applied, and is the list from the plan' {
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified'; $d.os_configuration = [ordered]@{ clear_storage = $true } }
        $approved = Join-Path (Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory)).Out 'wipe-list.json'
        $out = Join-Path $TestDrive 'applyout'
        $info = Invoke-AzlOsConfiguration -InfrastructureFile $infra -HandoffPath (Get-TestHandoffDirectory) -Mode Apply -ReportDirectory $out -SkipValidation -ApprovedWipeList $approved 6>&1 3>$null
        $text = @($info | ForEach-Object { [string]$_ })
        $wipeAt = ($text | Select-String -Pattern 'WILL BE WIPED NOW').LineNumber | Select-Object -First 1
        $applyAt = ($text | Select-String -Pattern '== Apply').LineNumber | Select-Object -First 1
        $wipeAt | Should -Not -BeNullOrEmpty
        $wipeAt | Should -BeLessThan $applyAt
    }
    It '-ClearStorage forces it on although the file says nothing' {
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified' }
        $r = Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory) -Extra @{ ClearStorage = $true }
        $global:AzlCalls[0].Params.ClearStorage | Should -BeTrue
        (Get-Content -LiteralPath (Join-Path $r.Out 'wipe-list.txt') -Raw) | Should -Match '-ClearStorage switch'
    }
    It 'names every disk by serial, size, model, bus and partition style in the wipe list file, the report and the event' {
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified'; $d.os_configuration = [ordered]@{ clear_storage = $true } }
        $r = Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory)
        $text = Get-Content -LiteralPath (Join-Path $r.Out 'wipe-list.txt') -Raw
        foreach ($word in 'SN-iic-n01', '1000 GB', 'ACME NVMe 1T', 'NVMe', 'GPT') { $text | Should -Match ([regex]::Escape($word)) }
        $disk = @((Get-Content -LiteralPath (Join-Path $r.Out 'report.json') -Raw | ConvertFrom-Json).wipeList)[0].items[0]
        $disk.serial | Should -Be 'SN-iic-n01'
        $disk.sizeGb | Should -Be 1000
        $disk.model | Should -Be 'ACME NVMe 1T'
        $disk.bus | Should -Be 'NVMe'
        $disk.partitionStyle | Should -Be 'GPT'
        $wipeEvent = @(Get-Content -LiteralPath (Join-Path $r.Out 'os-configuration-events.jsonl') | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object state -eq 'WipeListPublished')[0]
        $wipeEvent.wipe[0].items[0].serial | Should -Be 'SN-iic-n01'
        $wipeEvent.wipe[0].items[0].partitionStyle | Should -Be 'GPT'
    }
    It '-ConfirmWipeDeployedCluster reaches the script only together with the storage wipe' {
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified' }
        $null = Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory) -Extra @{ ConfirmWipeDeployedCluster = $true }
        foreach ($c in $global:AzlCalls) { $c.Params.ContainsKey('ConfirmWipeDeployedCluster') | Should -BeFalse }
        Clear-Fake
        $r = Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory) -Extra @{ ClearStorage = $true; ConfirmWipeDeployedCluster = $true }
        foreach ($c in $global:AzlCalls) { $c.Params.ConfirmWipeDeployedCluster | Should -BeTrue }
        (Get-Content -LiteralPath (Join-Path $r.Out 'report.json') -Raw | ConvertFrom-Json).clearStorage.confirmWipeDeployedCluster | Should -BeTrue
    }
    It 'the confirmation is never read from the master file or the run settings' {
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified'; $d.os_configuration = [ordered]@{ clear_storage = $true; confirm_wipe_deployed_cluster = $true } }
        $null = Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory)
        foreach ($c in $global:AzlCalls) { $c.Params.ContainsKey('ConfirmWipeDeployedCluster') | Should -BeFalse }
        { Get-AzlRunSetting -Settings @{ confirmWipeDeployedCluster = $true } } | Should -Throw '*Unknown run setting*'
        $file = Join-Path $TestDrive 'confirm.json'
        '{ "confirmWipeDeployedCluster": true }' | Set-Content -LiteralPath $file
        { Get-AzlRunSetting -SettingsFile $file } | Should -Throw '*Unknown run setting*'
    }
    It 'the entry script takes -ConfirmWipeDeployedCluster, and so does the node script' {
        (Get-Command $script:EntryScript).Parameters.ContainsKey('ConfirmWipeDeployedCluster') | Should -BeTrue
        (Get-Command (Join-Path (Split-Path $script:EntryScript -Parent) 'Set-AzureLocalNodeConfiguration.ps1')).Parameters.ContainsKey('ConfirmWipeDeployedCluster') | Should -BeTrue
    }
    It 'a node with nothing to wipe is not on the list' {
        $global:AzlConverged = @('iic-n01')
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified'; $d.os_configuration = [ordered]@{ clear_storage = $true } }
        $r = Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory)
        @($r.WipeList | ForEach-Object Node) | Should -Be @('iic-n02')
    }
}

Describe 'Event feed: run id and sequence' {
    It 'every line of a run has the same run id (the one in the node report folder) and seq counts 1..n; a second run in the same feed has another id and starts at 1' {
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified' }
        $out = Join-Path $TestDrive 'feed-out'
        $store = [pscustomobject]@{ Supported = $true; Get = { '' }; Set = { param($Value) $null = $Value } }
        $null = Invoke-AzlOsConfiguration -InfrastructureFile $infra -HandoffPath (Get-TestHandoffDirectory) -ReportDirectory $out -SkipValidation -TrustedHostsStore $store 6>$null 3>$null
        $firstRunId = Split-Path (Split-Path $global:AzlCalls[0].Params.ReportPath -Parent) -Leaf
        $global:AzlCalls[0].Params.RunId | Should -Be $firstRunId
        $null = Invoke-AzlOsConfiguration -InfrastructureFile $infra -HandoffPath (Get-TestHandoffDirectory) -ReportDirectory $out -SkipValidation -TrustedHostsStore $store 6>$null 3>$null
        $events = @(Get-Content -LiteralPath (Join-Path $out 'os-configuration-events.jsonl') | ForEach-Object { $_ | ConvertFrom-Json })
        $runs = @($events | ForEach-Object { $_.runId } | Select-Object -Unique)
        $runs.Count | Should -Be 2
        $runs[0] | Should -Be $firstRunId
        foreach ($id in $runs) {
            $mine = @($events | Where-Object runId -eq $id)
            @($mine | ForEach-Object { $_.seq }) | Should -Be @(1..$mine.Count)
            $mine[0].state | Should -Be 'RunStarted'
            $mine[-1].state | Should -Be 'RunCompleted'
        }
        $env:AZL_OSCONFIG_RUN_ID | Should -BeNullOrEmpty -Because 'the run puts back what it found'
    }
}

Describe 'Storage wipe: the apply is bound to the approved wipe list' {
    BeforeAll {
        function Get-WipeInfra { Get-TestInfra { param($d) $d.scenario.os_install = 'simplified'; $d.os_configuration = [ordered]@{ clear_storage = $true } } }
        # A Plan run; returns the folder that holds wipe-list.json and plan-report.json.
        function Get-PlanOut { $r = Invoke-Run -Infra (Get-WipeInfra) -Handoff (Get-TestHandoffDirectory); Clear-Fake; $r.Out }
    }
    It 'a Plan run writes wipe-list.json: node and disk ids, the run id and a hash' {
        $out = Get-PlanOut
        $doc = Get-Content -LiteralPath (Join-Path $out 'wipe-list.json') -Raw | ConvertFrom-Json
        $doc.hash | Should -Match '^[0-9a-f]{64}$'
        $doc.runId | Should -Match '^\d{8}T\d{6}Z-[0-9a-f]{6}$'
        @($doc.entries).Count | Should -Be 2
        $doc.entries[0].items[0].serial | Should -Be 'SN-iic-n01'
    }
    It 'Apply with disks to wipe and no approved list: exit 2, nothing applied, the message names the parameter' {
        $r = Invoke-Run -Infra (Get-WipeInfra) -Handoff (Get-TestHandoffDirectory) -Mode Apply
        $r.ExitCode | Should -Be 2
        $r.Message | Should -Match 'ApprovedWipeList'
        @($global:AzlCalls | Where-Object Phase -eq 'Apply') | Should -BeNullOrEmpty
    }
    It 'Apply with the wipe-list.json of the Plan run goes ahead, and each node is told which disks it may wipe' {
        $list = Join-Path (Get-PlanOut) 'wipe-list.json'
        $r = Invoke-Run -Infra (Get-WipeInfra) -Handoff (Get-TestHandoffDirectory) -Mode Apply -Extra @{ ApprovedWipeList = $list }
        $r.ExitCode | Should -Be 0
        $apply = @($global:AzlCalls | Where-Object Phase -eq 'Apply')
        $apply.Count | Should -Be 2
        @($apply[0].Params.ApprovedWipeId['iic-n01']) | Should -Be @('SN-iic-n01')
        @($apply[1].Params.ApprovedWipeId['iic-n02']) | Should -Be @('SN-iic-n02')
    }
    It 'the plan-report.json of the Plan run is accepted too' {
        $list = Join-Path (Get-PlanOut) 'plan-report.json'
        (Invoke-Run -Infra (Get-WipeInfra) -Handoff (Get-TestHandoffDirectory) -Mode Apply -Extra @{ ApprovedWipeList = $list }).ExitCode | Should -Be 0
    }
    It 'a disk that is not on the approved list stops the run before anything is applied (exit 2), naming the disk' {
        $list = Join-Path (Get-PlanOut) 'wipe-list.json'
        $doc = Get-Content -LiteralPath $list -Raw | ConvertFrom-Json -Depth 20
        $doc.entries = @($doc.entries | Where-Object node -eq 'iic-n01')
        $doc.hash = (Get-AzlWipeHash -Key (Get-AzlWipeKey -WipeList $doc.entries))
        $doc | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $list
        $r = Invoke-Run -Infra (Get-WipeInfra) -Handoff (Get-TestHandoffDirectory) -Mode Apply -Extra @{ ApprovedWipeList = $list }
        $r.ExitCode | Should -Be 2
        $r.Message | Should -Match 'SN-iic-n02'
        $r.Message | Should -Match "doesn't match the approved list"
        @($global:AzlCalls | Where-Object Phase -eq 'Apply') | Should -BeNullOrEmpty
    }
    It 'a wipe-list.json whose entries were edited without the hash is refused' {
        $list = Join-Path (Get-PlanOut) 'wipe-list.json'
        $doc = Get-Content -LiteralPath $list -Raw | ConvertFrom-Json -Depth 20
        $doc.entries[0].items[0].id = 'SN-edited'
        $doc | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $list
        $r = Invoke-Run -Infra (Get-WipeInfra) -Handoff (Get-TestHandoffDirectory) -Mode Apply -Extra @{ ApprovedWipeList = $list }
        $r.ExitCode | Should -Be 2
        $r.Message | Should -Match 'was altered'
        @($global:AzlCalls | Where-Object Phase -eq 'Apply') | Should -BeNullOrEmpty
    }
    It 'a missing approved list file is bad input' {
        $r = Invoke-Run -Infra (Get-WipeInfra) -Handoff (Get-TestHandoffDirectory) -Mode Apply -Extra @{ ApprovedWipeList = (Join-Path $TestDrive 'nope.json') }
        $r.ExitCode | Should -Be 2
        $r.Message | Should -Match "doesn't exist"
    }
    It 'Apply with nothing to wipe needs no approved list' {
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified' }
        (Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory) -Mode Apply).ExitCode | Should -Be 0
    }
    It 'the entry script takes -ApprovedWipeList' {
        (Get-Command $script:EntryScript).Parameters.ContainsKey('ApprovedWipeList') | Should -BeTrue
    }
}

Describe 'A report from an earlier call or run is never read as this call''s answer' {
    It 'every run reports into its own folder named by the run id, so two runs in one report directory never share a node report' {
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified' }
        $out = Join-Path $TestDrive 'shared-out'
        $store = [pscustomobject]@{ Supported = $true; Get = { '' }; Set = { param($Value) $null = $Value } }
        $null = Invoke-AzlOsConfiguration -InfrastructureFile $infra -HandoffPath (Get-TestHandoffDirectory) -ReportDirectory $out -SkipValidation -TrustedHostsStore $store 6>$null 3>$null
        $first = $global:AzlCalls[0].Params.ReportPath
        $null = Invoke-AzlOsConfiguration -InfrastructureFile $infra -HandoffPath (Get-TestHandoffDirectory) -ReportDirectory $out -SkipValidation -TrustedHostsStore $store 6>$null 3>$null
        $second = $global:AzlCalls[-1].Params.ReportPath
        (Split-Path $first -Parent) | Should -Not -Be (Split-Path $second -Parent)
        (Split-Path (Split-Path $first -Parent) -Leaf) | Should -Match '^\d{8}T\d{6}Z-[0-9a-f]{6}$'
        (Split-Path (Split-Path (Split-Path $first -Parent) -Parent) -Leaf) | Should -Be 'node-reports'
    }
    It 'a node whose call left no report fails the run (exit 1), however the call exited' {
        Mock -ModuleName AzlOsConfigurationRun Invoke-AzlSetNodeConfiguration { [pscustomobject]@{ ExitCode = 1; Error = 'the script exited with code 0 and left no readable report'; Unknown = $false; Report = $null } }
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified' }
        $r = Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory) -Mode Apply
        $r.ExitCode | Should -Be 1
        @($r.Records | Where-Object converged) | Should -BeNullOrEmpty
    }
}

Describe 'Run settings' {
    It 'reads a JSON file and lets -Settings win' {
        $file = Join-Path $TestDrive 'settings.json'
        '{ "retryTries": 5, "maxPasses": 2 }' | Set-Content -LiteralPath $file
        $s = Get-AzlRunSetting -SettingsFile $file -Settings @{ retryTries = 4 }
        $s.retryTries | Should -Be 4
        $s.maxPasses | Should -Be 2
    }
    It 'passes the retry policy and the pass limit on to the script' {
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified' }
        $null = Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory) -Extra @{ Settings = @{ retryTries = 5; retryDelaySeconds = @(1, 2); maxPasses = 4 } }
        $global:AzlCalls[0].Params.RetryTries | Should -Be 5
        $global:AzlCalls[0].Params.RetryDelaySeconds | Should -Be @(1, 2)
        $global:AzlCalls[0].Params.MaxPasses | Should -Be 4
    }
}

Describe 'Summary' {
    It 'is a table with one row per node, and markdown for a job summary' {
        $recs = @(
            [pscustomobject]@{ name = 'n1'; method = 'Ztp'; methodSource = 'declared'; transport = 'ArcRunCommand'; changes = @(); pendingChanges = 0; blocked = 0; status = 'planned'; converged = $true; restarted = $false; errors = @() }
            [pscustomobject]@{ name = 'n2'; method = 'Iso'; methodSource = 'evidence'; transport = 'WinRM'; changes = @(); pendingChanges = 3; blocked = 0; status = 'planned'; converged = $false; restarted = $false; errors = @() }
        )
        $text = Format-AzlOsConfigurationSummary -Record $recs -Mode Plan -ExitCode 0
        $text | Should -Match 'n1'
        $text | Should -Match 'Iso \(evidence\)'
        $text | Should -Match 'Exit code: 0'
        (Format-AzlOsConfigurationSummary -Record $recs -Mode Plan -Markdown) | Should -Match '\| n2 \| Iso \(evidence\) \| WinRM \|'
    }
    It 'says the SBE is opt-in when no node asked for it, and never says "NOT delivered"' {
        $skipped = @([pscustomobject]@{ Step = 'Sbe'; Item = 'package'; Action = 'Skipped'; Note = 'no SBE side-loading requested' })
        $recs = @([pscustomobject]@{ name = 'n1'; method = 'Ztp'; methodSource = 'declared'; transport = 'WinRM'; changes = @(); pendingChanges = 0; blocked = 0; status = 'planned'; converged = $true; restarted = $false; errors = @(); plan = $skipped })
        foreach ($markdown in $false, $true) {
            $text = Format-AzlOsConfigurationSummary -Record $recs -Mode Plan -Markdown:$markdown
            $text | Should -Match 'SBE: no SBE side-loading requested'
            $text | Should -Not -Match 'NOT delivered|NOT DELIVERED|not delivered'
        }
        $asked = @([pscustomobject]@{ name = 'n1'; method = 'Ztp'; methodSource = 'declared'; transport = 'WinRM'; changes = @(); pendingChanges = 0; blocked = 0; status = 'planned'; converged = $true; restarted = $false; errors = @(); plan = @([pscustomobject]@{ Step = 'Sbe'; Item = 'C:\SBE\x.zip'; Action = 'Ok'; Note = '' }) })
        (Format-AzlOsConfigurationSummary -Record $asked -Mode Plan) | Should -Not -Match 'SBE: no SBE side-loading'
    }
}

Describe 'Integration with the SBE delivery routes and the node script' {
    It 'every parameter the run passes to Set-AzureLocalNodeConfiguration.ps1 is one the script has' {
        $setScript = Join-Path (Split-Path $script:EntryScript -Parent) 'Set-AzureLocalNodeConfiguration.ps1'
        $known = @((Get-Command $setScript).Parameters.Keys)
        $tokens = $null; $errors = $null
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($script:ModulePath, [ref]$tokens, [ref]$errors)
        $function = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Invoke-AzlNodeRun' }, $true)
        $passed = @($function.FindAll({ param($n) $n -is [System.Management.Automation.Language.MemberExpressionAst] -and $n.Expression.Extent.Text -eq '$parameters' }, $true) | ForEach-Object { $_.Member.Value })
        $passed += @($function.FindAll({ param($n) $n -is [System.Management.Automation.Language.HashtableAst] -and $n.Extent.Text -match 'InfrastructureFile\s*=' }, $true) | Select-Object -First 1 | ForEach-Object { $_.KeyValuePairs | ForEach-Object { $_.Item1.Value } })
        $passed.Count | Should -BeGreaterThan 8
        foreach ($name in $passed) { $known | Should -Contain $name -Because "the run passes -$name" }
    }
    It 'the step list of the run is the step list of the node script, Sbe last' {
        $setScript = Join-Path (Split-Path $script:EntryScript -Parent) 'Set-AzureLocalNodeConfiguration.ps1'
        $validSet = @((Get-Command $setScript).Parameters.Step.Attributes | Where-Object { $_ -is [System.Management.Automation.ValidateSetAttribute] } | ForEach-Object { $_.ValidValues })
        $moduleOrder = @(InModuleScope AzlNodeConfiguration { $script:AllSteps })
        $moduleOrder[-1] | Should -Be 'Sbe'
        (Get-AzlNodeStepList -Method Ztp)[-1] | Should -Be 'Sbe'
        (Get-AzlNodeStepList -Method Iso -Step Sbe, Dns, ArcRegistration, Hostname) | Should -Be @('Dns', 'Hostname', 'Sbe', 'ArcRegistration')
        @(Get-AzlNodeStepList -Method Iso | Where-Object { $_ -ne 'ArcRegistration' }) | Should -Be $moduleOrder
        @($validSet | Sort-Object) | Should -Be @($moduleOrder | Sort-Object)
        $entry = Get-Command $script:EntryScript
        @($entry.Parameters.Step.Attributes | Where-Object { $_ -is [System.Management.Automation.ValidateSetAttribute] } | ForEach-Object { $_.ValidValues } | Sort-Object) | Should -Be @(($moduleOrder + 'ArcRegistration') | Sort-Object)
    }
    It 'winrm_copy on a ZTP node reached over Arc (explicit -Transport ArcRunCommand): the run hands the script the local administrator for the copy, the other steps stay on Arc' {
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified'; $d.hardware.sbe.delivery = 'winrm_copy' }
        $null = Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory) -Extra @{ Transport = 'ArcRunCommand' }
        $call = $global:AzlCalls[0]
        $call.Params.Transport | Should -Be 'ArcRunCommand'
        $call.Params.Credential | Should -Not -BeNullOrEmpty
        $call.Params.Credential.UserName | Should -Not -BeNullOrEmpty
        'Sbe' | Should -BeIn $call.Params.Step
    }
    It 'a node with no SBE requested (the Sbe step Skipped) has no warning and no error: an absent SBE is not a fault' {
        $r = InModuleScope AzlOsConfigurationRun {
            $record = [ordered]@{ name = 'n1'; phases = [ordered]@{}; plan = @(); errors = @(); warnings = @(); ports = @(); sanDisks = @(); hostname = ''; osVersion = '' }
            $entry = [pscustomobject]@{ plan = @(
                    [pscustomobject]@{ step = 'Sbe'; item = 'package'; current = 'not requested'; desired = 'opt-in'; action = 'Skipped'; note = 'no SBE side-loading requested' }
                    [pscustomobject]@{ step = 'Drivers'; item = 'network drivers'; current = 'not applicable'; desired = 'SBE versions'; action = 'Skipped'; note = 'no SBE configured' }); ports = @(); sanDisks = @(); hostname = 'n1'; osVersion = '10.0' }
            $run = [pscustomobject]@{ ExitCode = 0; Error = ''; Skipped = $false; Entry = $entry }
            $ok = Merge-AzlRunResult -Record $record -Run $run -Phase Plan
            [pscustomobject]@{ Ok = $ok; Warnings = @($record.warnings); Errors = @($record.errors); Pending = @($record.plan | Where-Object { $_.Action -in 'Change', 'Blocked' }).Count }
        }
        $r.Ok | Should -BeTrue
        $r.Errors | Should -BeNullOrEmpty
        $r.Warnings | Should -BeNullOrEmpty
        $r.Pending | Should -Be 0
    }
    It 'the step list reasons name the SBE as opt-in when no route is set, and the Drivers step as having no SBE' {
        $text = Get-Content -LiteralPath $script:ModulePath -Raw
        $text | Should -Match 'no SBE side-loading requested'
        $text | Should -Match 'no SBE configured'
        $text | Should -Not -Match 'NOT DELIVERED'
    }
    It 'no route in the master file shows no sbeDelivery; none and skip are not routes (<_>)' -ForEach @('none', 'skip') {
        $d = $_
        $data = InModuleScope AzlOsConfigurationRun -Parameters @{ Delivery = $d } {
            param($Delivery)
            $sbe = [ordered]@{ publisher = 'Dell'; bundle_path = 'D:\sbe' }
            if ($null -ne $Delivery) { $sbe.delivery = $Delivery }
            Get-AzlNodeVersionData -Context ([pscustomobject]@{ Infra = [ordered]@{ hardware = [ordered]@{ sbe = $sbe } } }) -Record $null
        }
        $data.sbePublisher | Should -Be 'Dell'
        $data.Contains('sbeDelivery') | Should -BeFalse
    }
    It '<_> on a ZTP node reached over Arc (explicit) needs no credential' -ForEach 'skip', 'node_pull' {
        $route = $_
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified'; $d.hardware.sbe.delivery = $route; $d.hardware.sbe.node_pull_url = 'https://files.example.invalid/sbe' }
        $null = Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory) -Extra @{ Transport = 'ArcRunCommand' }
        $global:AzlCalls[0].Params.ContainsKey('Credential') | Should -BeFalse
    }
    It 'the default transport is WinRM on a ZTP node as well, never a silent Arc fallback (Resolve-AzlNodeMethod, the run, the script call)' {
        $r = Resolve-AzlNodeMethod -Node 'n1' -Declared 'simplified' -Evidence ([pscustomobject]@{ HandoffPresent = $true; HandoffReady = $true; HandoffNote = ''; HandoffContradiction = ''; ArcFound = $true; ArcStatus = 'Connected'; ArcError = ''; WinRmAnswers = $false; WinRmNote = '' })
        $r.Method | Should -Be 'Ztp'
        $r.Transport | Should -Be 'WinRM'
        $global:AzlPortAnswers = $true
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified'; $d.hardware.sbe.delivery = 'winrm_copy' }
        $null = Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory)
        $call = $global:AzlCalls[0]
        $call.Params.Transport | Should -Be 'WinRM'
        $call.Params.Credential | Should -Not -BeNullOrEmpty
        'Sbe' | Should -BeIn $call.Params.Step
    }
    It 'a ZTP node whose remoting port does not answer fails before anything is changed; Arc is not tried instead' {
        $global:AzlPortAnswers = $false
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified' }
        $r = Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory) -Mode Apply
        $r.ExitCode | Should -Be 2
        @($global:AzlCalls).Count | Should -Be 0
    }
}

Describe 'Event feed (os-configuration-events.jsonl)' {
    BeforeAll {
        function Read-RunEvent([string]$Path) { @(Get-Content -LiteralPath $Path -Encoding utf8 | Where-Object { $_ } | ForEach-Object { $_ | ConvertFrom-Json }) }
        function Get-NodeState($Events, [string]$Node) { @($Events | Where-Object { $_.node -eq $Node } | ForEach-Object { $_.state }) }
    }
    It 'goes to deployment.events_directory when the file sets it, not to the report directory (D45: the folder Sonar reads)' {
        $events = Join-Path $TestDrive 'shared-events'
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified'; if (-not $d.Contains('deployment')) { $d['deployment'] = [ordered]@{} }; $d['deployment']['events_directory'] = $events }
        $r = Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory) -Extra @{ Transport = 'ArcRunCommand' }
        Test-Path -LiteralPath (Join-Path $r.Out 'os-configuration-events.jsonl') | Should -BeFalse
        $e = Read-RunEvent (Join-Path $events 'os-configuration-events.jsonl')
        $e[0].state | Should -Be 'RunStarted'
        $e[-1].state | Should -Be 'RunCompleted'
    }
    It 'Plan, two ZTP nodes: RunStarted with the nodes array first, per node NodeStarted then MethodResolved, the plan, PlanCompleted, WipeListPublished, RunCompleted last' {
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified' }
        $r = Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory) -Extra @{ Transport = 'ArcRunCommand' }
        $file = Join-Path $r.Out 'os-configuration-events.jsonl'
        Test-Path -LiteralPath $file | Should -BeTrue
        $raw = Get-Content -LiteralPath $file -Encoding utf8
        $e = Read-RunEvent $file
        $e[0].state | Should -Be 'RunStarted'
        $e[0].node | Should -Be '*'
        @($e[0].nodes) | Should -Be @('iic-n01', 'iic-n02')
        $e[0].evidence | Should -Match 'iic-n01, iic-n02'
        $e[0].mode | Should -Be 'Plan'
        $e[0].wrapperVersion | Should -Not -BeNullOrEmpty
        $e[0].schemaVersion | Should -Not -BeNullOrEmpty
        $e[-1].state | Should -Be 'RunCompleted'
        $e[-1].exitCode | Should -Be 0
        $e[-1].total | Should -Be 2
        $names = @($e | ForEach-Object { $_.state })
        $names.IndexOf('PlanCompleted') | Should -BeLessThan $names.IndexOf('WipeListPublished')
        $names.IndexOf('WipeListPublished') | Should -BeLessThan $names.IndexOf('RunCompleted')
        (Get-NodeState $e 'iic-n01')[0..2] | Should -Be @('NodeStarted', 'MethodResolved', 'TransportResolved')
        $e[0].payloadVersion | Should -Be '1'
        $e[0].schemaVersion | Should -Be '5.3.0'
        ($e | Where-Object { $_.node -eq 'iic-n01' -and $_.state -eq 'TransportResolved' }).transport | Should -Be 'ArcRunCommand'
        foreach ($line in $raw) { $line | Should -Match '"timestamp":"\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{7}Z"' }
        foreach ($x in $e) { $x.stage | Should -Be 'OsConfiguration'; $x.level | Should -BeIn @('Info', 'Warning', 'Error') }
        [IO.File]::ReadAllBytes($file)[0] | Should -Not -Be 0xEF
        # every step is accounted for on every node: planned, or skipped with its reason
        foreach ($n in 'iic-n01', 'iic-n02') {
            $steps = @($e | Where-Object { $_.node -eq $n -and $_.state -in 'StepPlanned', 'StepSkipped' } | ForEach-Object { $_.step } | Select-Object -Unique)
            $steps.Count | Should -Be 15
        }
    }
    It 'MethodResolved carries the method, the declaration, the evidence and the versions; a ZTP node verifies Hostname and Arc registration instead of changing them' {
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified' }
        $r = Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory) -Extra @{ Transport = 'ArcRunCommand' }
        $e = Read-RunEvent (Join-Path $r.Out 'os-configuration-events.jsonl')
        $m = @($e | Where-Object { $_.node -eq 'iic-n01' -and $_.state -eq 'MethodResolved' })
        $m.Count | Should -Be 2 -Because 'once when the method is decided, once after the first read adds the OS'
        $m[0].method | Should -Be 'Ztp'
        $m[0].transport | Should -Be 'ArcRunCommand'
        $m[0].declared | Should -Be 'simplified'
        $m[0].declaredMethod | Should -Be 'Ztp'
        $m[0].mismatch | Should -BeFalse
        $m[0].handoff | Should -Be 'ready'
        $m[0].arc | Should -Be 'Connected'
        $m[0].sbePublisher | Should -Be 'Dell'
        $m[0].PSObject.Properties.Name | Should -Not -Contain 'sbeDelivery' -Because 'the fixture names no hardware.sbe.delivery: the SBE is opt-in, so nothing is side-loaded and no route is shown'
        $m[0].PSObject.Properties.Name | Should -Not -Contain 'osVersion'
        $m[1].osVersion | Should -Be '10.0.26100.1'
        $m[1].build | Should -Be 26100
        $m[1].hostname | Should -Be 'iic-n01'
        $host1 = $e | Where-Object { $_.node -eq 'iic-n01' -and $_.step -eq 'Hostname' }
        $host1.state | Should -Be 'StepPlanned'
        $host1.verifyOnly | Should -BeTrue
        $host1.action | Should -Be 'Ok'
        $arc1 = $e | Where-Object { $_.node -eq 'iic-n01' -and $_.step -eq 'ArcRegistration' }
        $arc1.verifyOnly | Should -BeTrue
        $dns = $e | Where-Object { $_.node -eq 'iic-n01' -and $_.step -eq 'Dns' }
        $dns.state | Should -Be 'StepPlanned'
        $dns.action | Should -Be 'Change'
        $dns.current | Should -Be 'x'
        $dns.desired | Should -Be 'y'
        $dns.evidence | Should -Match 'x -> y'
    }
    It 'a mixed cluster: the ISO node says Iso over WinRM, warns that the declaration disagrees, plans a real Arc registration' {
        $global:AzlArcNone = @('iic-n02')
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified'; $d.nodes[1].maintenance_address = '192.0.2.112'; $d.hardware.sbe.delivery = 'winrm_copy' }
        $r = Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory -Nodes @('iic-n01'))
        $e = Read-RunEvent (Join-Path $r.Out 'os-configuration-events.jsonl')
        $m1 = @($e | Where-Object { $_.node -eq 'iic-n01' -and $_.state -eq 'MethodResolved' })[0]
        $m2 = @($e | Where-Object { $_.node -eq 'iic-n02' -and $_.state -eq 'MethodResolved' })[-1]
        $m1.method | Should -Be 'Ztp'
        $m2.method | Should -Be 'Iso'
        $m2.transport | Should -Be 'WinRM'
        $m2.mismatch | Should -BeTrue
        $m2.declaredMethod | Should -Be 'Ztp'
        $m2.level | Should -Be 'Warning'
        @($e | Where-Object { $_.node -eq 'iic-n02' -and $_.state -eq 'MethodResolved' })[0].evidence | Should -Match 'declared'
        @($m2.warnings).Count | Should -Be 1
        $m2.osCaption | Should -Be 'Microsoft Azure Stack HCI'
        $m2.build | Should -Be 26100
        $m2.sbeDelivery | Should -Be 'winrm_copy'
        $arc2 = $e | Where-Object { $_.node -eq 'iic-n02' -and $_.step -eq 'ArcRegistration' }
        $arc2.action | Should -Be 'Change'
        $arc2.PSObject.Properties.Name | Should -Not -Contain 'verifyOnly'
        $host2 = $e | Where-Object { $_.node -eq 'iic-n02' -and $_.step -eq 'Hostname' }
        $host2.state | Should -Be 'StepSkipped' -Because 'the fake script reports no Hostname item; the reason is given'
        $host2.evidence | Should -Match '^Not applicable'
    }
    It 'Apply: StepApplying, StepApplied, StepVerified in order, then NodeConverged, and RunCompleted counts the converged nodes' {
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified' }
        $r = Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory) -Mode Apply
        $e = Read-RunEvent (Join-Path $r.Out 'os-configuration-events.jsonl')
        $dns = @($e | Where-Object { $_.node -eq 'iic-n01' -and $_.step -eq 'Dns' } | ForEach-Object { $_.state })
        $dns | Should -Be @('StepPlanned', 'StepApplying', 'StepApplied', 'StepVerified')
        $states = Get-NodeState $e 'iic-n01'
        $states[-1] | Should -Be 'NodeConverged'
        @($states | Where-Object { $_ -eq 'NodeConverged' }).Count | Should -Be 1
        $e[-1].state | Should -Be 'RunCompleted'
        $e[-1].converged | Should -Be 2
        $e[-1].mode | Should -Be 'Apply'
    }
    It 'a node whose apply fails gets NodeFailed (Error) once, the other node converges, and the run ends with exit code 1 as an Error' {
        $global:AzlFail = @('iic-n01')
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified' }
        $r = Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory) -Mode Apply
        $e = Read-RunEvent (Join-Path $r.Out 'os-configuration-events.jsonl')
        $f = @($e | Where-Object { $_.node -eq 'iic-n01' -and $_.state -in 'NodeFailed', 'NodeConverged', 'NodeBlocked' })
        $f.Count | Should -Be 1
        $f[0].state | Should -Be 'NodeFailed'
        $f[0].level | Should -Be 'Error'
        $f[0].evidence | Should -Match 'boom'
        $f[0].nextAction | Should -Not -BeNullOrEmpty
        (Get-NodeState $e 'iic-n02')[-1] | Should -Be 'NodeConverged'
        $e[-1].exitCode | Should -Be 1
        $e[-1].level | Should -Be 'Error'
        $e[-1].converged | Should -Be 1
    }
    It 'Plan mode on a node that already matches: NodeConverged; a node with changes pending has no outcome yet' {
        $global:AzlConverged = @('iic-n01')
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified' }
        $r = Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory)
        $e = Read-RunEvent (Join-Path $r.Out 'os-configuration-events.jsonl')
        (Get-NodeState $e 'iic-n01') | Should -Contain 'NodeConverged'
        (Get-NodeState $e 'iic-n02') | Should -Not -Contain 'NodeConverged'
        $e[-1].converged | Should -Be 1
    }
    It 'bad input ends with RunCompleted exit code 2 and a NodeFailed for a node nothing reaches' {
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified' }
        $global:AzlPortAnswers = $false
        $global:AzlArcNone = @('iic-n01', 'iic-n02')
        $r = Invoke-Run -Infra $infra
        $r.ExitCode | Should -Be 2
        $e = Read-RunEvent (Join-Path $r.Out 'os-configuration-events.jsonl')
        $e[-1].state | Should -Be 'RunCompleted'
        $e[-1].exitCode | Should -Be 2
        @($e | Where-Object { $_.state -eq 'NodeFailed' }).Count | Should -BeGreaterThan 0
    }
    It 'WipeListPublished lists the disks of the plan when the storage wipe is on' {
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified'; $d.os_configuration = @{ clear_storage = $true } }
        $r = Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory)
        $e = Read-RunEvent (Join-Path $r.Out 'os-configuration-events.jsonl')
        $w = $e | Where-Object { $_.state -eq 'WipeListPublished' }
        $w.level | Should -Be 'Warning'
        $w.wipeCount | Should -Be 2
        @($w.wipe).Count | Should -Be 2
        @($w.wipe)[0].node | Should -Be 'iic-n01'
        $w.evidence | Should -Match 'WOULD BE WIPED'
    }
    It '-EventLogPath puts the feed elsewhere and appends to what is there' {
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified' }
        $shared = Join-Path $TestDrive 'shared\events.jsonl'
        $r1 = Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory) -Extra @{ EventLogPath = $shared }
        $null = Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory) -Extra @{ EventLogPath = $shared }
        Test-Path (Join-Path $r1.Out 'os-configuration-events.jsonl') | Should -BeFalse
        $e = Read-RunEvent $shared
        @($e | Where-Object { $_.state -eq 'RunStarted' }).Count | Should -Be 2
        @($e | Where-Object { $_.state -eq 'RunCompleted' }).Count | Should -Be 2
    }
    It 'a feed that cannot be written never fails the run' {
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified' }
        $r = Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory) -Extra @{ EventLogPath = $TestDrive }
        $r.ExitCode | Should -Be 0
        Test-Path (Join-Path $r.Out 'report.json') | Should -BeTrue
    }
    It 'a retry of an Unknown run command is written as NodeRetry with the try number, while the call runs' {
        Mock -ModuleName AzlOsConfigurationRun Invoke-AzlSetNodeConfiguration {
            & (Get-Module AzlOsConfigurationRun) { param($c, $r, $p, $retry) Send-AzlRetryEvent -Context $c -Record $r -Phase $p -Retry $retry } $EventContext $EventRecord $EventPhase ([pscustomobject]@{ Node = $Parameters.Node[0]; Try = 2; Tries = 3; WaitSeconds = 45 })
            New-FakeSetResult $Parameters
        }
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified' }
        $r = Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory) -Extra @{ Node = @('iic-n01'); Transport = 'ArcRunCommand' }
        $e = Read-RunEvent (Join-Path $r.Out 'os-configuration-events.jsonl')
        $retry = @($e | Where-Object { $_.state -eq 'NodeRetry' })
        $retry.Count | Should -Be 1
        $retry[0].node | Should -Be 'iic-n01'
        $retry[0].try | Should -Be 2
        $retry[0].tries | Should -Be 3
        $retry[0].level | Should -Be 'Warning'
        $retry[0].transport | Should -Be 'ArcRunCommand'
    }
}

Describe 'Transport: PowerShell remoting by default, Arc only when asked' {
    BeforeEach {
        $global:AzlBootstrap = [System.Collections.Generic.List[object]]::new()
        # The one bootstrap there is: the profile-driven one. The fake records what the profile gave it (sources, RDP, HTTP window) and opens the node.
        Mock -ModuleName AzlOsConfigurationRun Invoke-AzlWinRmBootstrap {
            $global:AzlBootstrap.Add([pscustomobject]@{ Node = $Node; Address = $Address; Cidr = @($RemotingProfile.Firewall.RemoteAddress); Rdp = [bool]$RemotingProfile.Firewall.RdpEnabled; Http = [bool]$RemotingProfile.Transport.BootstrapWindowHttp; Approved = $ApprovedBootstrap.IsPresent })
            $global:AzlOpened += $Address
            [pscustomobject]@{ Node = $Node; Ok = $true; Route = 'arc'; Attempts = @(); Reason = ''; Result = $null }
        }
        Mock -ModuleName AzlOsConfigurationRun New-AzlArcRunCommandTransport { [pscustomobject]@{ Kind = 'ArcRunCommand' } }
        Mock -ModuleName AzlOsConfigurationRun Start-Sleep {}
    }
    AfterEach { Remove-Variable -Name AzlBootstrap -Scope Global -ErrorAction SilentlyContinue }

    It 'the master file''s remoting.transport arc is the effective transport: WinRM is not probed, and the event names where it came from' {
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified'; $d.os_configuration = [ordered]@{ remoting = [ordered]@{ transport = 'arc' } } }
        $r = Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory)
        Should -Invoke -ModuleName AzlOsConfigurationRun Test-AzlWinRmPort -Times 0 -Exactly
        foreach ($rec in $r.Records) { $rec.evidence.WinRmAnswers | Should -BeNullOrEmpty; $rec.transport | Should -Be 'ArcRunCommand' }
        $e = @(Get-Content -LiteralPath (Join-Path $r.Out 'os-configuration-events.jsonl') | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object state -eq 'TransportResolved')[0]
        $e.evidence | Should -Match 'master file \(os_configuration\.remoting\.transport\)'
        $e.evidence | Should -Not -Match 'chosen from the method'
        $e.source | Should -Be 'masterFile'
        $e.forced | Should -BeFalse
    }
    It 'the -Transport parameter is labelled as the parameter, and the run settings as the run settings' {
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified' }
        $r = Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory) -Extra @{ Transport = 'ArcRunCommand' }
        $e = @(Get-Content -LiteralPath (Join-Path $r.Out 'os-configuration-events.jsonl') | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object state -eq 'TransportResolved')[0]
        $e.evidence | Should -Match '-Transport parameter'
        $e.source | Should -Be 'parameter'
        $e.forced | Should -BeTrue
        Clear-Fake
        $r2 = Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory) -Extra @{ Settings = @{ remoting = @{ transport = 'arc' } } }
        $e2 = @(Get-Content -LiteralPath (Join-Path $r2.Out 'os-configuration-events.jsonl') | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object state -eq 'TransportResolved')[0]
        $e2.evidence | Should -Match 'run settings \(remoting\.transport\)'
        $e2.source | Should -Be 'settings'
    }
    It 'the approval of the bootstrap reaches the node script' {
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified' }
        $null = Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory) -Extra @{ ApprovedBootstrap = $true }
        foreach ($c in $global:AzlCalls) { $c.Params.ApprovedBootstrap | Should -BeTrue }
        Clear-Fake
        $null = Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory)
        foreach ($c in $global:AzlCalls) { $c.Params.ContainsKey('ApprovedBootstrap') | Should -BeFalse }
    }

    It 'a node that does not answer on the remoting port fails the run before anything is changed, with the diagnosis, and Arc is not tried' {
        Mock -ModuleName AzlOsConfigurationRun Invoke-AzlRemotingPreCheck {
            foreach ($c in $Candidate) { [pscustomobject]@{ Node = $c.Name; Reachable = $false; Address = @($c.Addresses)[0]; Port = 5985; Result = 'TimedOut'; Credential = 'vault'; Diagnosis = $global:AzlDiag; Tried = @($c.Addresses) } }
        }
        Import-Module ([IO.Path]::Combine($script:Repo, 'scripts', 'common', 'node-configuration', 'AzlNodeTransport.psm1')) -Force
        $global:AzlDiag = Get-AzlRemotingDiagnosis -Reason TimedOut -Address 192.0.2.11 -Port 5985 -Detail 'no answer' -ArcAvailable $true
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified' }
        $r = Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory) -Mode Apply
        $r.ExitCode | Should -Be 2
        $r.Message | Should -Match "can't reach 2 node"
        $r.Message | Should -Match 'TimedOut'
        $r.Message | Should -Match 'limited to the local subnet'
        $r.Message | Should -Match "bootstrapTransport = 'arc'"
        $global:AzlCalls.Count | Should -Be 0
        $global:AzlBootstrap.Count | Should -Be 0
        Should -Invoke -ModuleName AzlOsConfigurationRun New-AzlArcRunCommandTransport -Times 0
    }

    It 'bootstrapTransport arc, plan: nothing is opened, the plan says what Arc will do once' {
        Mock -ModuleName AzlOsConfigurationRun Invoke-AzlRemotingPreCheck {
            foreach ($c in $Candidate) { [pscustomobject]@{ Node = $c.Name; Reachable = $false; Address = @($c.Addresses)[0]; Port = 5985; Result = 'TimedOut'; Credential = 'vault'; Diagnosis = 'closed'; Tried = @($c.Addresses) } }
        }
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified' }
        $r = Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory) -Extra @{ ApprovedBootstrap = $true; Settings = @{ remoting = @{ bootstrapTransport = 'arc'; allowedSourceCidrs = @('198.51.100.0/24') } } }
        $r.ExitCode | Should -Be 0 -Because $r.Message
        $global:AzlBootstrap.Count | Should -Be 0
        $global:AzlCalls.Count | Should -Be 0
        foreach ($rec in $r.Records) {
            $item = @($rec.plan | Where-Object Item -eq 'remote management bootstrap')
            $item.Count | Should -Be 1
            $item[0].Desired | Should -Match '198\.51\.100\.0/24'
            $item[0].Desired | Should -Match '192\.0\.2\.0/24'
        }
    }

    It 'bootstrapTransport arc, apply: Arc opens the firewall once per node, then everything else goes over WinRM' {
        Mock -ModuleName AzlOsConfigurationRun Invoke-AzlRemotingPreCheck {
            foreach ($c in $Candidate) { [pscustomobject]@{ Node = $c.Name; Reachable = $false; Address = @($c.Addresses)[0]; Port = 5985; Result = 'TimedOut'; Credential = 'vault'; Diagnosis = 'closed'; Tried = @($c.Addresses) } }
        }
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified' }
        $r = Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory) -Mode Apply -Extra @{ ApprovedBootstrap = $true; Settings = @{ remoting = @{ bootstrapTransport = 'arc'; allowedSourceCidrs = @('198.51.100.0/24') } } }
        $global:AzlBootstrap.Count | Should -Be 2
        @($global:AzlBootstrap.Node | Sort-Object) | Should -Be @('iic-n01', 'iic-n02')
        foreach ($b in $global:AzlBootstrap) { $b.Cidr | Should -Contain '198.51.100.0/24'; $b.Cidr | Should -Contain '192.0.2.0/24'; $b.Cidr | Should -Not -Contain 'LocalSubnet'; $b.Http | Should -BeTrue }
        # the bootstrap happens before the node is read or changed, and every call of the script after it uses WinRM
        $global:AzlCalls.Count | Should -BeGreaterThan 0
        foreach ($c in $global:AzlCalls) { $c.Params.Transport | Should -Be 'WinRM' }
        foreach ($rec in $r.Records) {
            $rec.bootstrap.used | Should -BeTrue
            $rec.bootstrap.transport | Should -Be 'arc'
            ($rec.changes | Where-Object id -eq 'RemoteManagement/bootstrap').status | Should -Be 'changed'
        }
        $report = Get-Content -LiteralPath $r.ReportPath -Raw | ConvertFrom-Json -Depth 20
        $report.nodes[0].stepTransports.all | Should -Be 'WinRM'
        $report.nodes[0].stepTransports.bootstrap | Should -Be 'arc'
        $report.nodes[0].bootstrap.used | Should -BeTrue
    }

    It 'bootstrapTransport smb, apply: the pre-check path uses the profile bootstrap for smb too (no separate Arc-only bootstrap)' {
        Mock -ModuleName AzlOsConfigurationRun Invoke-AzlRemotingPreCheck {
            foreach ($c in $Candidate) { [pscustomobject]@{ Node = $c.Name; Reachable = $false; Address = @($c.Addresses)[0]; Port = 5985; Result = 'TimedOut'; Credential = 'vault'; Diagnosis = 'closed'; Tried = @($c.Addresses) } }
        }
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified' }
        $null = Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory) -Mode Apply -Extra @{ ApprovedBootstrap = $true; Settings = @{ remoting = @{ bootstrapTransport = 'smb' } } }
        $global:AzlBootstrap.Count | Should -Be 2
        foreach ($b in $global:AzlBootstrap) { $b.Approved | Should -BeTrue; $b.Cidr | Should -Not -Contain 'LocalSubnet' }
    }

    It 'the legacy Arc bootstrap is gone: no OpenRemoting node script, no Invoke-AzlRemotingBootstrap, no Get-AzlRemotingAllowedCidr' {
        { Get-AzlNodePayload -Name OpenRemoting } | Should -Throw
        Get-Command Invoke-AzlRemotingBootstrap -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
        Get-Command Get-AzlRemotingAllowedCidr -ErrorAction SilentlyContinue | Should -BeNullOrEmpty
        (Get-Content -LiteralPath $script:ModulePath -Raw) | Should -Not -Match 'Invoke-AzlRemotingBootstrap|Get-AzlRemotingAllowedCidr|OpenRemoting'
        $setScript = Join-Path (Split-Path $script:EntryScript -Parent) 'Set-AzureLocalNodeConfiguration.ps1'
        (Get-Content -LiteralPath $setScript -Raw) | Should -Not -Match 'Invoke-AzlRemotingBootstrap|Get-AzlRemotingAllowedCidr|OpenRemoting'
    }

    It 'a node whose Arc machine is not Connected is not bootstrapped: the run fails with the diagnosis' {
        $global:AzlArcStatus = 'Disconnected'
        Mock -ModuleName AzlOsConfigurationRun Invoke-AzlRemotingPreCheck {
            foreach ($c in $Candidate) { [pscustomobject]@{ Node = $c.Name; Reachable = $false; Address = @($c.Addresses)[0]; Port = 5985; Result = 'TimedOut'; Credential = 'vault'; Diagnosis = 'closed'; Tried = @($c.Addresses) } }
        }
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified' }
        $r = Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory) -Mode Apply -Extra @{ ApprovedBootstrap = $true; Settings = @{ remoting = @{ bootstrapTransport = 'arc' } } }
        $r.ExitCode | Should -Be 2
        $global:AzlBootstrap.Count | Should -Be 0
    }

    It 'explicit -Transport ArcRunCommand runs everything over Arc, with no remoting pre-check' {
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified' }
        $r = Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory) -Mode Apply -Extra @{ Transport = 'ArcRunCommand' }
        $global:AzlCalls.Count | Should -BeGreaterThan 0
        foreach ($c in $global:AzlCalls) { $c.Params.Transport | Should -Be 'ArcRunCommand' }
        Should -Invoke -ModuleName AzlOsConfigurationRun Invoke-AzlRemotingPreCheck -Times 0
        $global:AzlBootstrap.Count | Should -Be 0
        foreach ($rec in $r.Records) { $rec.transport | Should -Be 'ArcRunCommand' }
    }

    It 'the settings reach the script: confirmation window, stable period, reconnect wait, stale age, probe, remoting' {
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified' }
        $null = Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory) -Extra @{ Settings = @{ networkRollbackMinutes = 20; networkStableSeconds = 30; reconnectWaitMinutes = 25; staleRunCommandMinutes = 45; addressProbe = $false } }
        $s = $global:AzlCalls[0].Params.Settings
        $s.networkRollbackMinutes | Should -Be 20
        $s.networkStableSeconds | Should -Be 30
        $s.reconnectWaitMinutes | Should -Be 25
        $s.staleRunCommandMinutes | Should -Be 45
        $s.addressProbe | Should -BeFalse
        $global:AzlCalls[0].Params.EventLogPath | Should -BeLike '*os-configuration-events.jsonl'
    }

    It 'invalid new settings are bad input (exit 2)' {
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified' }
        (Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory) -Extra @{ Settings = @{ networkRollbackMinutes = 0 } }).ExitCode | Should -Be 2
        (Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory) -Extra @{ Settings = @{ remoting = @{ bootstrapTransport = 'maybe' } } }).ExitCode | Should -Be 2
    }

    It 'the master file keys os_configuration.network.* and os_configuration.remoting.* are read' {
        $infra = Get-TestInfra { param($d) $d.scenario.os_install = 'simplified'; $d.os_configuration = [ordered]@{ network = [ordered]@{ confirm_minutes = 12; stable_seconds = 5 }; remoting = [ordered]@{ transport = 'winrm_https'; allowed_source_cidrs = @('198.51.100.0/24') } } }
        $null = Invoke-Run -Infra $infra -Handoff (Get-TestHandoffDirectory)
        $global:AzlCalls[0].Params.Settings.networkRollbackMinutes | Should -Be 12
        $global:AzlCalls[0].Params.Settings.networkStableSeconds | Should -Be 5
        $global:AzlCalls[0].Params.UseSsl | Should -BeTrue
    }
}

Describe 'Remote management profile in the run' {
    BeforeAll {
        $script:VaultPassword = 'P@ssw0rd-from-the-vault-not-printed'
        function Set-Class([string]$Class, [scriptblock]$More) {
            $c = $Class; $m = $More
            Get-TestInfra { param($d) if ($c) { $d.scenario.environment_class = $c }; if ($m) { & $m $d } }
        }
        function Add-Remoting([object]$Doc, [hashtable]$Values) {
            if (-not $Doc.Contains('os_configuration')) { $Doc['os_configuration'] = [ordered]@{} }
            if (-not $Doc['os_configuration'].Contains('remoting')) { $Doc['os_configuration']['remoting'] = [ordered]@{} }
            foreach ($k in $Values.Keys) { $Doc['os_configuration']['remoting'][$k] = $Values[$k] }
        }
        function Get-Report([object]$Run) { Get-Content -LiteralPath (Join-Path $Run.Out 'report.json') -Raw | ConvertFrom-Json -Depth 20 }
    }

    It 'lab: TrustedHosts is * while the nodes are handled, and the previous value is back afterwards and in the report' {
        $global:AzlTrustedHostsInitial = 'prior.example.invalid'
        $r = Invoke-Run -Infra (Set-Class 'lab') -Handoff (Get-TestHandoffDirectory)
        $r.ExitCode | Should -Be 0
        $global:AzlTrustedHostsDuring | Should -Be '*'
        $global:AzlTrustedHosts | Should -Be 'prior.example.invalid'
        $policy = (Get-Report $r).remoting.trustedHostsPolicy
        $policy.mode | Should -Be 'wildcard'
        $policy.previous | Should -Be 'prior.example.invalid'
        $policy.applied | Should -Be '*'
        $policy.restored | Should -BeTrue
    }
    It 'lab: the report holds the class, the posture, the firewall scope Any and the relaxed warning' {
        $r = Invoke-Run -Infra (Set-Class 'lab') -Handoff (Get-TestHandoffDirectory)
        $remoting = (Get-Report $r).remoting
        $remoting.class | Should -Be 'lab'
        $remoting.posture | Should -Be 'relaxed-wildcard'
        @($remoting.firewall.remoteAddress) | Should -Be @('Any')
        ($remoting.warnings -join ' ') | Should -Match 'Relaxed remote management posture'
        $remoting.baseline.allowUnencrypted | Should -BeFalse
        @($remoting.events.state) | Should -Contain 'RemotingProfileResolved'
        @($remoting.events.state) | Should -Contain 'TrustedHostsChanged'
        @($remoting.events.state) | Should -Contain 'TrustedHostsRestored'
        $feed = @(Get-Content -LiteralPath (Join-Path $r.Out 'remoting-events.jsonl') | ForEach-Object { $_ | ConvertFrom-Json })
        ($feed | Where-Object state -eq 'RemotingProfileResolved').class | Should -Be 'lab'
    }
    It 'prints the effective profile and its warnings before anything changes' {
        $infra = Set-Class 'lab'
        $out = Join-Path $TestDrive 'printed'
        $lines = @(Invoke-AzlOsConfiguration -InfrastructureFile $infra -Mode Plan -ReportDirectory $out -SkipValidation -HandoffPath (Get-TestHandoffDirectory) -TrustedHostsStore ([pscustomobject]@{ Supported = $true; Get = { '' }; Set = { param($Value) $null = $Value } }) 6>&1 3>$null | Where-Object { $_ -is [System.Management.Automation.InformationRecord] } | ForEach-Object { [string]$_.MessageData })
        $text = $lines -join "`n"
        $text | Should -Match 'Remote management profile: class lab'
        $text | Should -Match 'WARNING: Relaxed remote management posture'
        $text.IndexOf('Remote management profile') | Should -BeLessThan $text.IndexOf('== Plan')
    }
    It 'production: TrustedHosts is not touched, and the report says production' {
        $global:AzlTrustedHostsInitial = 'prior.example.invalid'
        $r = Invoke-Run -Infra (Set-Class 'production') -Handoff (Get-TestHandoffDirectory)
        $global:AzlTrustedHostsDuring | Should -Be 'prior.example.invalid'
        $global:AzlTrustedHosts | Should -Be 'prior.example.invalid'
        $remoting = (Get-Report $r).remoting
        $remoting.class | Should -Be 'production'
        @($remoting.firewall.remoteAddress) | Should -Not -Contain 'Any'
        $remoting.trustedHostsPolicy.changed | Should -BeFalse
    }
    It 'a missing class is production' {
        $r = Invoke-Run -Infra (Set-Class '') -Handoff (Get-TestHandoffDirectory)
        (Get-Report $r).remoting.class | Should -Be 'production'
        (Get-Report $r).remoting.classSource | Should -Match 'missing'
    }
    It 'dev: only the nodes'' addresses are added to TrustedHosts, and removed again' {
        $global:AzlTrustedHostsInitial = 'prior.example.invalid'
        $null = Invoke-Run -Infra (Set-Class 'dev') -Handoff (Get-TestHandoffDirectory)
        # HOOK address-resolution: iic-n02's handoff adapter holds the DHCP address 192.0.2.120, which answers; the file's 192.0.2.12 answers too and ranks above a handoff-only address (live evidence over historic), so the nodes' own addresses are what is added.
        $global:AzlTrustedHostsDuring | Should -Be 'prior.example.invalid,192.0.2.11,192.0.2.12'
        $global:AzlTrustedHosts | Should -Be 'prior.example.invalid'
    }
    It 'an unknown class is exit code 2, names the allowed values, and changes nothing' {
        $global:AzlTrustedHostsInitial = 'prior.example.invalid'
        $r = Invoke-Run -Infra (Set-Class 'staging') -Handoff (Get-TestHandoffDirectory)
        $r.ExitCode | Should -Be 2
        $r.Message | Should -Match 'lab, test, dev, production, dmz'
        $global:AzlCalls.Count | Should -Be 0
        $global:AzlTrustedHosts | Should -Be 'prior.example.invalid'
    }
    It 'TrustedHosts is put back when the run fails half way' {
        Mock -ModuleName AzlOsConfigurationRun Test-AzlSanConsistency { throw 'something broke' }
        $global:AzlTrustedHostsInitial = 'prior.example.invalid'
        $r = Invoke-Run -Infra (Set-Class 'lab') -Handoff (Get-TestHandoffDirectory)
        $r.ExitCode | Should -Be 1
        $global:AzlTrustedHostsDuring | Should -Be '*'
        $global:AzlTrustedHosts | Should -Be 'prior.example.invalid'
    }
    It 'WinRM unreachable: the message says the node firewall probably limits WinRM to its own subnet, and names the bootstrap options' {
        $global:AzlPortAnswers = $false
        $global:AzlArcNone = @('iic-n01', 'iic-n02')
        $r = Invoke-Run -Infra (Set-Class 'lab' { param($d) $d.scenario.os_install = 'iso' })
        $r.ExitCode | Should -Be 2
        $r.Message | Should -Match 'the node firewall probably limits WinRM to its own subnet'
        $r.Message | Should -Match 'bootstrap_transport'
        $r.Message | Should -Match 'console or the BMC'
    }
    It 'the entry script takes -ApprovedBootstrap' {
        (Get-Command $script:EntryScript).Parameters.ContainsKey('ApprovedBootstrap') | Should -BeTrue
    }

    Context 'the one-time bootstrap in the pre-check' {
        BeforeEach {
            $global:AzlPortAnswers = $false
            $global:AzlArcNone = @('iic-n01', 'iic-n02')
            Mock -ModuleName AzlOsConfigurationRun Invoke-AzlWinRmBootstrap {
                $global:AzlOpened += $Address
                [pscustomobject]@{ Node = $Node; Ok = $true; Route = 'smb'; Attempts = @([pscustomobject]@{ Route = 'smb'; Ok = $true; Reason = '' }); Reason = ''; Result = $null }
            }
        }
        It 'lab, smb: WinRM closed, Apply runs the bootstrap once per node as Administrator, and the run goes on' {
            $infra = Set-Class 'lab' { param($d) $d.scenario.os_install = 'iso'; Add-Remoting $d @{ bootstrap_transport = 'smb' } }
            $r = Invoke-Run -Infra $infra -Mode Apply
            $r.ExitCode | Should -Not -Be 2
            Should -Invoke -ModuleName AzlOsConfigurationRun Invoke-AzlWinRmBootstrap -Times 2 -Exactly -ParameterFilter { $Credential.UserName -eq 'Administrator' -and -not $ApprovedBootstrap }
            $bootstraps = (Get-Report $r).remoting.bootstraps
            @($bootstraps).Count | Should -Be 2
            $bootstraps[0].route | Should -Be 'smb'
        }
        It 'Plan mode never bootstraps; it says what Apply would do' {
            $infra = Set-Class 'lab' { param($d) $d.scenario.os_install = 'iso'; Add-Remoting $d @{ bootstrap_transport = 'smb' } }
            $r = Invoke-Run -Infra $infra -Mode Plan
            Should -Invoke -ModuleName AzlOsConfigurationRun Invoke-AzlWinRmBootstrap -Times 0 -Exactly
            $r.ExitCode | Should -Be 2
            $r.Message | Should -Match 'Plan mode changes nothing'
        }
        It 'bootstrap_transport none: nothing is bootstrapped' {
            $infra = Set-Class 'lab' { param($d) $d.scenario.os_install = 'iso' }
            $null = Invoke-Run -Infra $infra -Mode Apply
            Should -Invoke -ModuleName AzlOsConfigurationRun Invoke-AzlWinRmBootstrap -Times 0 -Exactly
        }
        It 'production: smb chosen but not approved does not run, and the message asks for -ApprovedBootstrap' {
            $infra = Set-Class 'production' { param($d) $d.scenario.os_install = 'iso'; Add-Remoting $d @{ bootstrap_transport = 'smb' } }
            $r = Invoke-Run -Infra $infra -Mode Apply
            Should -Invoke -ModuleName AzlOsConfigurationRun Invoke-AzlWinRmBootstrap -Times 0 -Exactly
            $r.ExitCode | Should -Be 2
            $r.Message | Should -Match 'ApprovedBootstrap'
        }
        It 'production: with -ApprovedBootstrap it runs' {
            $infra = Set-Class 'production' { param($d) $d.scenario.os_install = 'iso'; Add-Remoting $d @{ bootstrap_transport = 'smb' } }
            $null = Invoke-Run -Infra $infra -Mode Apply -Extra @{ ApprovedBootstrap = $true }
            Should -Invoke -ModuleName AzlOsConfigurationRun Invoke-AzlWinRmBootstrap -Times 2 -Exactly -ParameterFilter { $ApprovedBootstrap }
        }
        It 'dmz: an approval in the run settings file does not count' {
            $infra = Set-Class 'dmz' { param($d) $d.scenario.os_install = 'iso'; Add-Remoting $d @{ bootstrap_transport = 'smb'; certificate = ('AB' * 20); allowed_source_cidrs = @('198.51.100.10/32') } }
            $r = Invoke-Run -Infra $infra -Mode Apply -Extra @{ Settings = @{ approvedBootstrap = $true } }
            Should -Invoke -ModuleName AzlOsConfigurationRun Invoke-AzlWinRmBootstrap -Times 0 -Exactly
            $r.ExitCode | Should -Be 2
        }
        It 'reading the evidence changes nothing: the bootstrap runs in the Apply, after every node is resolved and planned' {
            $global:AzlOrder = [System.Collections.Generic.List[string]]::new()
            Mock -ModuleName AzlOsConfigurationRun Invoke-AzlWinRmBootstrap {
                $global:AzlOrder.Add("bootstrap:$Node"); $global:AzlOpened += $Address
                [pscustomobject]@{ Node = $Node; Ok = $true; Route = 'smb'; Attempts = @(); Reason = ''; Result = $null }
            }
            Mock -ModuleName AzlOsConfigurationRun Invoke-AzlSetNodeConfiguration { $global:AzlOrder.Add("script:$($Parameters.Node[0]):$(if ($Parameters.ContainsKey('Execute')) { 'Apply' } else { 'Plan' })"); New-FakeSetResult $Parameters }
            $infra = Set-Class 'lab' { param($d) $d.scenario.os_install = 'iso'; Add-Remoting $d @{ bootstrap_transport = 'smb' } }
            $r = Invoke-Run -Infra $infra -Mode Apply
            $r.ExitCode | Should -Not -Be 2
            $order = @($global:AzlOrder)
            $order | Should -Contain 'bootstrap:iic-n01'
            # nothing is bootstrapped before the last node has been planned (here: both nodes are closed, so the plan is the placeholder and the first script call is the Plan after the bootstrap)
            $first = $order.IndexOf('bootstrap:iic-n01')
            $first | Should -Be 0 -Because 'the only calls before it would be a Plan of a node that is open'
            @($order | Where-Object { $_ -like 'script:*:Plan' }).Count | Should -BeGreaterThan 0
            Remove-Variable -Name AzlOrder -Scope Global -ErrorAction SilentlyContinue
        }
        It 'a run that exits 2 on bad input bootstraps nothing at all' {
            $infra = Set-Class 'lab' { param($d) $d.scenario.os_install = 'simplified'; Add-Remoting $d @{ bootstrap_transport = 'smb' } }
            $global:AzlPortAnswers = $false
            $r = Invoke-Run -Infra $infra -Mode Apply -Extra @{ HandoffPath = (Get-TestHandoffDirectory -Duplicate) }
            $r.ExitCode | Should -Be 2
            Should -Invoke -ModuleName AzlOsConfigurationRun Invoke-AzlWinRmBootstrap -Times 0 -Exactly
        }
        It 'when the run stops after a bootstrap, the message says which nodes were bootstrapped' {
            # Test-AzlSanConsistency runs once after the plan and once after the verification: it stops the run only the second time, after the bootstrap.
            $global:AzlSanCalls = 0
            Mock -ModuleName AzlOsConfigurationRun Test-AzlSanConsistency { $global:AzlSanCalls++; if ($global:AzlSanCalls -ge 2) { $e = [System.ArgumentException]::new('a late input problem'); $e.Data['AzlInput'] = $true; throw $e } }
            $infra = Set-Class 'lab' { param($d) $d.scenario.os_install = 'iso'; Add-Remoting $d @{ bootstrap_transport = 'smb' } }
            $r = Invoke-Run -Infra $infra -Mode Apply
            $r.ExitCode | Should -Be 2
            $r.Message | Should -Match 'a late input problem'
            $r.Message | Should -Match 'bootstrap had already opened WinRM'
            $r.Message | Should -Match 'iic-n01'
            $r.Message | Should -Match 'iic-n02'
        }
        It 'the password never appears in the report, the events, the summary or the printed output' {
            $infra = Set-Class 'lab' { param($d) $d.scenario.os_install = 'iso'; Add-Remoting $d @{ bootstrap_transport = 'auto' } }
            $out = Join-Path $TestDrive 'secret-check'
            $printed = (Invoke-AzlOsConfiguration -InfrastructureFile $infra -Mode Apply -ReportDirectory $out -SkipValidation -TrustedHostsStore ([pscustomobject]@{ Supported = $true; Get = { '' }; Set = { param($Value) $null = $Value } }) 6>&1 3>&1 | Out-String)
            $files = Get-ChildItem -LiteralPath $out -Recurse -File | ForEach-Object { Get-Content -LiteralPath $_.FullName -Raw }
            ($files -join "`n") + $printed | Should -Not -Match ([regex]::Escape($script:VaultPassword))
            ($files -join "`n") | Should -Match 'bootstraps'
        }
    }
}
}

Describe 'Approved wipe list with nothing to wipe (#199)' {
    It 'an empty wipe-list.json reads back: its hash is the hash of an empty list, not "altered"' {
        $file = Join-Path $TestDrive 'wipe-list-empty.json'
        $doc = New-AzlWipeListDocument -Context ([pscustomobject]@{ RunId = 'r1'; ClusterName = 'c1' }) -WipeList @()
        $doc | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $file
        $approved = Read-AzlApprovedWipeList -Path $file
        @($approved.Key).Count | Should -Be 0
        $approved.Hash | Should -Be $doc.hash
    }
    It 'a list read from an empty entries array (a null) hashes like the empty list' {
        (Get-AzlWipeHash -Key (Get-AzlWipeKey -WipeList $null)) | Should -Be (Get-AzlWipeHash -Key @())
        @(Get-AzlWipeKey -WipeList $null).Count | Should -Be 0
    }
    It 'a run with nothing to wipe passes the approval of an empty list' {
        $file = Join-Path $TestDrive 'wipe-list-empty2.json'
        New-AzlWipeListDocument -Context ([pscustomobject]@{ RunId = 'r2'; ClusterName = 'c1' }) -WipeList @() | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $file
        @(Test-AzlWipeApproval -WipeList @() -Approved (Read-AzlApprovedWipeList -Path $file)).Count | Should -Be 0
    }
    It 'an empty list that was changed afterwards (a disk added to the entries, the hash kept) is rejected as altered' {
        $file = Join-Path $TestDrive 'wipe-list-empty4.json'
        $doc = New-AzlWipeListDocument -Context ([pscustomobject]@{ RunId = 'r4'; ClusterName = 'c1' }) -WipeList @()
        $doc['entries'] = @([ordered]@{ node = 'n1'; disks = '1 disk'; items = @([ordered]@{ id = 'SN-1' }) })
        $doc | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $file
        { Read-AzlApprovedWipeList -Path $file } | Should -Throw '*was altered*'
    }
    It 'a list with a disk whose hash was replaced by the hash of the empty list is rejected as altered' {
        $file = Join-Path $TestDrive 'wipe-list-empty5.json'
        $wipe = [pscustomobject]@{ Node = 'n1'; Disks = '1 disk'; Note = ''; Items = @([pscustomobject]@{ id = 'SN-1' }) }
        $doc = New-AzlWipeListDocument -Context ([pscustomobject]@{ RunId = 'r5'; ClusterName = 'c1' }) -WipeList @($wipe)
        $doc['hash'] = (Get-AzlWipeHash -Key @())
        $doc | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $file
        { Read-AzlApprovedWipeList -Path $file } | Should -Throw '*was altered*'
    }
    It 'an empty list still refuses a disk that was never approved' {
        $file = Join-Path $TestDrive 'wipe-list-empty3.json'
        New-AzlWipeListDocument -Context ([pscustomobject]@{ RunId = 'r3'; ClusterName = 'c1' }) -WipeList @() | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $file
        $wipe = [pscustomobject]@{ Node = 'n1'; Disks = '1 disk'; Note = ''; Items = @([pscustomobject]@{ id = 'SN-1' }) }
        @(Test-AzlWipeApproval -WipeList @($wipe) -Approved (Read-AzlApprovedWipeList -Path $file)).Count | Should -Be 1
    }
}
