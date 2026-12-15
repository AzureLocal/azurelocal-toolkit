#Requires -Version 7.0
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }, powershell-yaml
# Phase 06 (testing and validation): Test-InfrastructureHealth.ps1, Test-NetworkRdmaValidation.ps1 and Test-HighAvailability.ps1 take -InfrastructureFile,
# read cluster.name from it, never prompt, and end with 0 (nothing failed), 1 (a check failed) or 2 (cluster.name is missing or the file cannot be read).
# Every cluster, remoting and storage cmdlet is a stub; nothing is contacted. The scripts run as copies in TestDrive, because they need the FailoverClusters
# module (#Requires) and find the infrastructure module by a path relative to their own folder.
# Run: Import-Module Pester -RequiredVersion 5.9.1; Invoke-Pester ./tests/deploy-scripts/ClusterValidation.Tests.ps1
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'A Pester mock body runs in the scope of the script under test; a global is how the test hands it the state.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Pester scopes.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test helpers build in-memory fakes.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Stub parameters mirror the cmdlets they replace.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidOverwritingBuiltInCmdlets', '', Justification = 'Stubs shadow the cmdlets the scripts under test call, on purpose.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUsePSCredentialType', '', Justification = 'Test double that mirrors Invoke-Command; no secret is held.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingPlainTextForPassword', '', Justification = 'Test double that mirrors Invoke-Command; no secret is held.')]
param()

BeforeDiscovery {
    $repoRoot = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..'))
    $phase = [IO.Path]::Combine($repoRoot, 'scripts', 'deploy', '06-testing-validation')
    $script:Cases = @(
        @{ Name = 'Test-InfrastructureHealth.ps1'; Path = [IO.Path]::Combine($phase, 'task-01-infrastructure-health-validation', 'powershell', 'Test-InfrastructureHealth.ps1') }
        @{ Name = 'Invoke-VmFleetStorageTest.ps1'; Path = [IO.Path]::Combine($phase, 'task-02-vmfleet-storage-testing', 'powershell', 'Invoke-VmFleetStorageTest.ps1') }
        @{ Name = 'Test-NetworkRdmaValidation.ps1'; Path = [IO.Path]::Combine($phase, 'task-03-network-rdma-validation', 'powershell', 'Test-NetworkRdmaValidation.ps1') }
        @{ Name = 'Test-HighAvailability.ps1'; Path = [IO.Path]::Combine($phase, 'task-04-high-availability-testing', 'powershell', 'Test-HighAvailability.ps1') }
        @{ Name = 'Test-SecurityCompliance.ps1'; Path = [IO.Path]::Combine($phase, 'task-05-security-compliance-validation', 'powershell', 'Test-SecurityCompliance.ps1') }
    )
}

BeforeAll {
    $repo = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..'))
    $phase = [IO.Path]::Combine($repo, 'scripts', 'deploy', '06-testing-validation')
    $script:Health = [IO.Path]::Combine($phase, 'task-01-infrastructure-health-validation', 'powershell', 'Test-InfrastructureHealth.ps1')
    $script:Rdma = [IO.Path]::Combine($phase, 'task-03-network-rdma-validation', 'powershell', 'Test-NetworkRdmaValidation.ps1')
    $script:Ha = [IO.Path]::Combine($phase, 'task-04-high-availability-testing', 'powershell', 'Test-HighAvailability.ps1')
    Import-Module powershell-yaml

    function New-ScriptCopy([string]$Source) {
        $text = Get-Content -LiteralPath $Source -Raw
        $moduleLine = 'Import-Module ([IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, ''..'', ''..'', ''..'', ''..'', ''common'', ''infrastructure'', ''AzlInfrastructure.psm1''))) -Force'
        $text | Should -Match ([regex]::Escape($moduleLine))
        $real = "Import-Module '$([IO.Path]::Combine($repo, 'scripts', 'common', 'infrastructure', 'AzlInfrastructure.psm1'))' -Force"
        # The remote-host scripts also load the remoting module by a path relative to their folder.
        $remotingLine = 'Import-Module ([IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, ''..'', ''..'', ''..'', ''..'', ''common'', ''remoting'', ''AzlClusterConnection.psm1''))) -Force'
        $text = $text.Replace($remotingLine, "Import-Module '$([IO.Path]::Combine($repo, 'scripts', 'common', 'remoting', 'AzlClusterConnection.psm1'))' -Force")
        $copy = Join-Path $TestDrive ([IO.Path]::GetFileName($Source))
        Set-Content -LiteralPath $copy -Value ((($text.Replace($moduleLine, $real)) -split "`r?`n" | Where-Object { $_ -notmatch '^#Requires -Module' }) -join "`n")
        $copy
    }
    function New-InfraFile {
        param(
            [switch]$NoCluster,
            [switch]$WithNodes,
            [switch]$WithIntents,
            [switch]$NoScenarioArchitecture,
            [string]$Architecture = 's2d'
        )
        $doc = [ordered]@{ azure = [ordered]@{ location = 'westeurope' } }
        if (-not $NoCluster) { $doc.cluster = [ordered]@{ name = 'test-cluster' } }
        if (-not $NoScenarioArchitecture) { $doc.scenario = [ordered]@{ storage_architecture = $Architecture } }
        if ($WithIntents) { $doc.networking = [ordered]@{ intents = @([ordered]@{ name = 'compute'; traffic = @('compute'); adapters = @('Port3') }, [ordered]@{ name = 'storage'; traffic = @('storage'); adapters = @('SMB1') }) } }
        if ($WithNodes) {
            # the management addresses and the deployment user the remote-host scripts connect with
            $doc.nodes = @(
                [ordered]@{ name = 'node01'; management = [ordered]@{ ip_address = '198.51.100.11' } }
                [ordered]@{ name = 'node02'; management = [ordered]@{ ip_address = '198.51.100.12' } }
            )
            $doc.identity = [ordered]@{ active_directory = [ordered]@{ domain_fqdn = 'test.invalid'; netbios_name = 'TEST'; lcm_user = [ordered]@{ username = 'svc-test'; password = 'env://AZL_TEST_CV_SECRET' } } }
        }
        $file = Join-Path $TestDrive "infra-$([guid]::NewGuid().ToString('N').Substring(0, 6)).yml"
        Set-Content -LiteralPath $file -Value (ConvertTo-Yaml $doc)
        $file
    }
    function Invoke-Validation([string]$Copy, [string]$File, [hashtable]$Extra = @{}) {
        $out = Join-Path $TestDrive "out-$([guid]::NewGuid().ToString('N').Substring(0, 6))"
        $global:LASTEXITCODE = $null
        $text = (& $Copy -InfrastructureFile $File -OutputPath $out @Extra 6>&1 | Out-String)
        [pscustomobject]@{ ExitCode = $LASTEXITCODE; Text = $text; OutputPath = $out }
    }

    # Stubs of the cluster, storage and remoting cmdlets the three scripts call. The state they answer with is in globals.
    function Get-ClusterNode { param($Cluster, $Name) @([pscustomobject]@{ Name = 'node01'; State = $global:AzlCvNodeState; DrainStatus = 'NotInitiated' }, [pscustomobject]@{ Name = 'node02'; State = $global:AzlCvNodeState; DrainStatus = 'NotInitiated' }) }
    function Test-Cluster { param($Cluster, $Include) @([pscustomobject]@{ Name = 'Validate Network'; Status = $global:AzlCvTestClusterStatus; Description = 'd' }) }
    function Get-HealthFault { param($CimSession) $global:AzlCvFaults }
    function Get-StoragePool { param($CimSession, $IsPrimordial) @([pscustomobject]@{ FriendlyName = 'pool'; HealthStatus = 'Healthy'; OperationalStatus = 'OK'; Size = 10TB; AllocatedSize = 1TB }) }
    function Get-VirtualDisk { param($CimSession) @([pscustomobject]@{ FriendlyName = 'vd'; HealthStatus = 'Healthy'; OperationalStatus = 'OK'; ResiliencySettingName = 'Mirror' }) }
    function Get-PhysicalDisk { param($CimSession) @([pscustomobject]@{ FriendlyName = 'pd'; HealthStatus = 'Healthy'; OperationalStatus = 'OK'; Usage = 'Auto-Select' }) }
    function Get-ClusterQuorum { param($Cluster) [pscustomobject]@{ QuorumType = 'Majority'; QuorumResource = [pscustomobject]@{ Name = 'Cloud Witness'; State = $global:AzlCvWitnessState } } }
    function Get-ClusterSharedVolume { param($Cluster) @([pscustomobject]@{ Name = 'Volume1'; State = 'Online'; SharedVolumeInfo = [pscustomobject]@{ FaultState = $global:AzlCvCsvFault }; OwnerNode = [pscustomobject]@{ Name = 'node01' } }) }
    function Get-ClusterResource { param($Cluster) @() }
    function Get-ClusterGroup {
        param($Cluster, $Name)
        $groups = @([pscustomobject]@{ Name = 'VM01'; GroupType = 'VirtualMachine'; OwnerNode = [pscustomobject]@{ Name = $global:AzlCvVmOwner } })
        if ($Name) { $groups = @($groups | Where-Object { $_.Name -eq $Name }) }
        $groups
    }

    # HA-specific stubs
    function Get-VMHost { [pscustomobject]@{ VirtualMachineMigrationEnabled = $true; VirtualMachineMigrationAuthenticationType = 'Kerberos'; MaximumVirtualMachineMigrations = 4; VirtualMachineMigrationPerformanceOption = 'SMB' } }
    function Move-ClusterVirtualMachineRole { param($Name, $Node, $MigrationType, $ErrorAction) $global:AzlCvVmOwner = $Node; $Node }
    function Suspend-ClusterNode { param($Name, [switch]$Drain, [switch]$Wait, $ErrorAction) if ($Name -eq $global:AzlCvVmOwner) { $global:AzlCvVmOwner = if ($Name -eq 'node01') { 'node02' } else { 'node01' } } }
    function Resume-ClusterNode { param($Name, $ErrorAction) }
    function Get-StorageJob { @() }
    function Get-SolutionUpdateEnvironment {
        [pscustomobject]@{
            CurrentVersion     = '10.0.0.0'
            State              = 'AppliedSuccessfully'
            HealthState        = $global:AzlCvUpdateHealth
            HealthCheckResult  = @()
        }
    }
    function Get-SolutionUpdate {
        [pscustomobject]@{
            Version     = '10.1.0.0'
            State       = 'ReadyToInstall'
            HealthState = $global:AzlCvUpdateHealth
        }
    }
    function Start-Sleep {
        param(
            [Parameter(Position = 0)][Alias('s')]$Seconds,
            [Alias('ms')]$Milliseconds
        )
    }

    # Network / RDMA stubs (used inside Invoke-Command remoting blocks)
    function Get-NetAdapterRdma { param($Name) @([pscustomobject]@{ Name = 'SMB1'; Enabled = $global:AzlCvRdmaEnabled; OperationalState = 'Connected' }) + @(if ($global:AzlCvComputePort) { [pscustomobject]@{ Name = 'Port3'; Enabled = $false; OperationalState = $false } }) }
    function Get-NetQosPolicy { @([pscustomobject]@{ Name = 'SMB'; PriorityValue8021Action = 3; NetDirectPortMatchCondition = 445 }) }
    function Get-NetQosFlowControl { @([pscustomobject]@{ Priority = 3; Enabled = $true }) }
    function Get-SmbClientConfiguration { [pscustomobject]@{ EnableMultichannel = $true; RdmaCapable = $true } }
    function Get-SmbServerConfiguration { [pscustomobject]@{ EnableMultichannel = $true } }
    function Get-SmbConnection { @([pscustomobject]@{ Dialect = '3.1.1'; RdmaCapable = $true }) }
    function Get-NetIntent { @() }
    function Get-NetIntentStatus {
        [pscustomobject]@{
            IntentName           = 'compute'
            Host                 = 'node01'
            ConfigurationStatus  = if ($global:AzlCvNetIntentOk) { 'Success' } else { 'Failed' }
            ProvisioningStatus   = 'Success'
        }
    }
    function Get-ClusterNetwork { @([pscustomobject]@{ Name = 'Cluster Network 1'; Address = '198.51.100.0/24'; Role = 1; State = $global:AzlCvClusterNetState }) }
    function Get-ClusterExcludedAdapter { @() }
    function Get-NetAdapter { param($Name) [pscustomobject]@{ Name = ($Name -as [string]); VlanID = 0; InterfaceIndex = 1 } }
    function Get-NetIPAddress { param($InterfaceAlias, $AddressFamily) @('198.51.100.101') }
    function Test-Connection { param($TargetName, $Count, [switch]$Quiet) $true }
    function Get-SmbClientNetworkInterface { @([pscustomobject]@{ InterfaceIndex = 1; RdmaCapable = $true }) }
    function Get-SmbServerNetworkInterface { @([pscustomobject]@{ InterfaceIndex = 1; RdmaCapable = $true }) }
    function Get-SmbMultichannelConnection { @([pscustomobject]@{ ClientInterfaceIndex = 1; ServerInterfaceIndex = 2; ClientRdmaCapable = $true; ServerRdmaCapable = $true }) }

    function Invoke-Command {
        param($ComputerName, $ScriptBlock, $ErrorAction, $Credential, $ArgumentList, [switch]$UseSSL)
        $body = $ScriptBlock.ToString()
        if ($body -match 'Register-ScheduledTask') {
            # Test-Cluster runs as a scheduled task on the node: the stub answers with what the task would read back
            $global:AzlCvTaskUser = $ArgumentList[1].UserName
            $lines = if ($global:AzlCvTestClusterStatus -eq 2) { @('Network - Validate Network Communication: The test failed.', 'Test Result: ClusterNotApproved') } else { @('Test Result: ClusterApproved') }
            $global:AzlCvCalls.Add([pscustomobject]@{ Computer = [string]$ComputerName; User = $(if ($Credential) { $Credential.UserName } else { '' }) })
            return [pscustomobject]@{ Report = 'C:\Windows\Temp\validation.htm'; Warnings = $lines; Error = '' }
        }
        $global:AzlCvCalls.Add([pscustomobject]@{ Computer = [string]$ComputerName; User = $(if ($Credential) { $Credential.UserName } else { '' }) })
        # Composite remote blocks must run against the stubs rather than returning a single canned cmdlet result.
        if ($body -match 'Get-VMHost|Get-SolutionUpdateEnvironment|@\{\s*Networks|StorageJobsRemaining|Adapters = \$adapters') { return (& $ScriptBlock @ArgumentList) }
        if ($body -match 'Get-NetAdapterRdma') { return (Get-NetAdapterRdma) }
        if ($body -match 'Get-NetQosPolicy|Get-NetQosFlowControl') { return @{ QosPolicy = @(Get-NetQosPolicy); PFC = @(Get-NetQosFlowControl) } }
        if ($body -match 'Get-SmbClientConfiguration|Get-SmbServerConfiguration|Get-SmbConnection') {
            return @{
                SmbClientEnabled     = (Get-SmbClientConfiguration).EnableMultichannel
                SmbServerEnabled     = (Get-SmbServerConfiguration).EnableMultichannel
                RdmaConnections      = @(Get-SmbConnection | Where-Object { $_.Dialect -ge '3.0' }).Count
                SmbDirectConnections = @(Get-SmbConnection | Where-Object { $_.RdmaCapable }).Count
            }
        }
        if ($body -match 'Get-NetAdapter') { return (Get-NetAdapter -Name $ArgumentList[0]) }
        if ($body -match 'Get-NetIPAddress') { return (Get-NetIPAddress -InterfaceAlias $ArgumentList[0]) }
        if ($body -match 'Test-Connection') { return (Test-Connection -TargetName $ArgumentList[0] -Quiet) }
        if ($body -match 'Get-SmbClientNetworkInterface') { return (Get-SmbClientNetworkInterface) }
        if ($body -match 'Get-SmbServerNetworkInterface') { return (Get-SmbServerNetworkInterface) }
        if ($body -match 'Get-SmbMultichannelConnection') { return (Get-SmbMultichannelConnection) }
        if ($body -match 'Get-NetIntentStatus') { return (Get-NetIntentStatus) }
        if ($body -match 'Get-NetIntent') { return @() }
        if ($body -match 'Get-ClusterNetwork') { return (Get-ClusterNetwork) }
        if ($body -match 'Get-ClusterExcludedAdapter') { return (Get-ClusterExcludedAdapter) }
        if ($body -match 'Get-SmbServerNetworkInterface') { return (Get-SmbServerNetworkInterface) }
        if ($body -match 'Get-StorageJob') { return (Get-StorageJob) }
        if ($body -match 'Get-SolutionUpdateEnvironment') { return (Get-SolutionUpdateEnvironment) }
        if ($body -match 'Get-SolutionUpdate') { return (Get-SolutionUpdate) }
        if ($body -match 'azcmagent') { return @('Agent Status                 : Connected') }
        if ($body -match 'Get-VMHost') { return (Get-VMHost) }
        # A block of the remote-host scripts (the connection probe, a cluster question) runs here against the stubs above.
        if ($body -match 'Get-Cluster|Move-ClusterVirtualMachineRole|Suspend-ClusterNode|Resume-ClusterNode|Get-HealthFault|Get-StoragePool|Get-VirtualDisk|Get-PhysicalDisk|^\s*\$true\s*$') { return (& $ScriptBlock @ArgumentList) }
        $null
    }
}

Describe 'the phase 06 validation scripts take the infrastructure file' {
    It '<Name> takes -InfrastructureFile (mandatory) and no -ConfigPath or -ClusterName' -ForEach $script:Cases {
        $ast = [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$null, [ref]$null)
        $names = @($ast.ParamBlock.Parameters | ForEach-Object { $_.Name.VariablePath.UserPath })
        $names | Should -Contain 'InfrastructureFile'
        $names | Should -Not -Contain 'ConfigPath'
        $names | Should -Not -Contain 'ClusterName'
        $p = $ast.ParamBlock.Parameters | Where-Object { $_.Name.VariablePath.UserPath -eq 'InfrastructureFile' }
        $p.Attributes.NamedArguments.ArgumentName | Should -Contain 'Mandatory'
        $p.DefaultValue | Should -BeNullOrEmpty
    }

    It '<Name> has the standard header, never prompts and installs no YAML module' -ForEach $script:Cases {
        $text = Get-Content -LiteralPath $Path -Raw
        $text | Should -Match '(?m)^#Requires -Version 7\.0'
        $text | Should -Match 'Set-StrictMode -Version Latest'
        $text | Should -Match "\`$ErrorActionPreference = 'Stop'"
        $tokens = $null; [void][System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$tokens, [ref]$null)
        $code = (($tokens | Where-Object { $_.Kind -ne 'Comment' } | ForEach-Object { $_.Text }) -join ' ')
        $code | Should -Not -Match 'Read-Host|Get-Credential|\$Host\.UI\.Prompt|ConvertFrom-Yaml|Install-Module\s+-Name\s+powershell-yaml|ConfigPath'
    }

    It '<Name> reads cluster.name, a registered key' -ForEach $script:Cases {
        (Get-Content -LiteralPath $Path -Raw) | Should -Match "'cluster\.name'"
    }
}

Describe 'Test-InfrastructureHealth.ps1, Test-NetworkRdmaValidation.ps1 and Test-HighAvailability.ps1' {
    BeforeEach {
        $global:AzlCvNodeState = 'Up'
        $global:AzlCvTestClusterStatus = 0
        $global:AzlCvFaults = @()
        $global:AzlCvWitnessState = 'Online'
        $global:AzlCvCsvFault = 'NoFaults'
        $global:AzlCvRdmaEnabled = $true
        $global:AzlCvComputePort = $false
        $global:AzlCvNetIntentOk = $true
        $global:AzlCvClusterNetState = 'Up'
        $global:AzlCvUpdateHealth = 'Success'
        $global:AzlCvCalls = [System.Collections.Generic.List[object]]::new()
        $global:AzlCvVmOwner = 'node01'
        $env:AZL_TEST_CV_SECRET = 'not-a-real-password'
    }

    AfterAll {
        Remove-Variable -Name AzlCvNodeState, AzlCvTestClusterStatus, AzlCvFaults, AzlCvWitnessState, AzlCvCsvFault, AzlCvRdmaEnabled, AzlCvComputePort, AzlCvNetIntentOk, AzlCvClusterNetState, AzlCvUpdateHealth, AzlCvCalls, AzlCvTaskUser, AzlCvVmOwner -Scope Global -ErrorAction SilentlyContinue
        Remove-Item Env:AZL_TEST_CV_SECRET -ErrorAction SilentlyContinue
    }

    It '<Name> asks a node at its management address as the deployment user of the file, not the cluster by name' -ForEach @(
        @{ Name = 'health'; Source = 'Health' }
        @{ Name = 'rdma'; Source = 'Rdma' }
        @{ Name = 'ha'; Source = 'Ha' }
    ) {
        $r = Invoke-Validation (New-ScriptCopy (Get-Variable -Name $Source -Scope Script -ValueOnly)) (New-InfraFile -WithNodes) @{ }
        $r.ExitCode | Should -BeIn @(0, 1) -Because $r.Text
        $global:AzlCvCalls.Count | Should -BeGreaterThan 0
        @($global:AzlCvCalls | Where-Object { $_.Computer -notin @('198.51.100.11', '198.51.100.12') }) | Should -BeNullOrEmpty
        @($global:AzlCvCalls | Where-Object { $_.User -ne 'TEST\svc-test' }) | Should -BeNullOrEmpty
    }

    It '<Name> ends with exit code 2 and tests nothing when cluster.name is missing' -ForEach @(
        @{ Name = 'health'; Source = 'Health' }
        @{ Name = 'rdma'; Source = 'Rdma' }
        @{ Name = 'ha'; Source = 'Ha' }
    ) {
        $r = Invoke-Validation (New-ScriptCopy (Get-Variable -Name $Source -Scope Script -ValueOnly)) (New-InfraFile -NoCluster)
        $r.ExitCode | Should -Be 2 -Because $r.Text
        $r.Text | Should -Match 'cluster.name is missing'
        Test-Path -LiteralPath $r.OutputPath | Should -BeFalse
    }

    It '<Name> ends with exit code 2 when the file cannot be read' -ForEach @(
        @{ Name = 'health'; Source = 'Health' }
        @{ Name = 'rdma'; Source = 'Rdma' }
        @{ Name = 'ha'; Source = 'Ha' }
    ) {
        $r = Invoke-Validation (New-ScriptCopy (Get-Variable -Name $Source -Scope Script -ValueOnly)) (Join-Path $TestDrive 'missing.yml')
        $r.ExitCode | Should -Be 2
        $r.Text | Should -Match 'Cannot read the infrastructure file'
    }

    Context 'Test-InfrastructureHealth.ps1' {
        It 'tests the cluster of cluster.name, writes the report and ends with 0 when everything is healthy' {
            $r = Invoke-Validation (New-ScriptCopy $script:Health) (New-InfraFile -WithNodes)
            $r.ExitCode | Should -Be 0 -Because $r.Text
            $r.Text | Should -Match 'Cluster: test-cluster'
            $report = Get-ChildItem -LiteralPath $r.OutputPath -Filter '01-infrastructure-health-*.json'
            $report | Should -Not -BeNullOrEmpty
            (Get-Content -LiteralPath $report.FullName -Raw | ConvertFrom-Json).ClusterName | Should -Be 'test-cluster'
        }
        It 'runs Test-Cluster as the deployment user of the file in a scheduled task on the node (no second hop)' {
            $r = Invoke-Validation (New-ScriptCopy $script:Health) (New-InfraFile -WithNodes)
            $r.ExitCode | Should -Be 0 -Because $r.Text
            $global:AzlCvTaskUser | Should -Be 'TEST\svc-test'
            $r.Text | Should -Match 'Test-Cluster result: ClusterApproved'
        }
        It 'counts Test-Cluster as failed without an account to run it as' {
            $r = Invoke-Validation (New-ScriptCopy $script:Health) (New-InfraFile)
            $r.ExitCode | Should -Be 1
            $r.Text | Should -Match 'Test-Cluster needs the account'
        }
        It 'ends with 1 when a node is down' {
            $global:AzlCvNodeState = 'Down'
            (Invoke-Validation (New-ScriptCopy $script:Health) (New-InfraFile -WithNodes)).ExitCode | Should -Be 1
        }
        It 'ends with 1 when Test-Cluster fails a test' {
            $global:AzlCvTestClusterStatus = 2
            (Invoke-Validation (New-ScriptCopy $script:Health) (New-InfraFile -WithNodes)).ExitCode | Should -Be 1
        }
        It 'ends with 1 when the Health Service reports a fault' {
            $global:AzlCvFaults = @([pscustomobject]@{ FaultType = 'Disk'; Description = 'd'; Severity = 'Minor' })
            (Invoke-Validation (New-ScriptCopy $script:Health) (New-InfraFile -WithNodes)).ExitCode | Should -Be 1
        }
    }

    Context 'Test-NetworkRdmaValidation.ps1' {
        It 'ends with 0 when the RDMA adapters are enabled and writes the report' {
            $r = Invoke-Validation (New-ScriptCopy $script:Rdma) (New-InfraFile)
            $r.ExitCode | Should -Be 0 -Because $r.Text
            @(Get-ChildItem -LiteralPath $r.OutputPath -Filter '03-network-rdma-*.json').Count | Should -Be 1
        }
        It 'does not fail an adapter with RDMA off that is not in a storage intent of the file' {
            $global:AzlCvComputePort = $true
            $r = Invoke-Validation (New-ScriptCopy $script:Rdma) (New-InfraFile -WithIntents)
            $r.ExitCode | Should -Be 0 -Because $r.Text
            $r.Text | Should -Match 'not a storage intent adapter'
        }
        It 'fails a storage intent adapter with RDMA off' {
            $global:AzlCvRdmaEnabled = $false; $global:AzlCvComputePort = $true
            (Invoke-Validation (New-ScriptCopy $script:Rdma) (New-InfraFile -WithIntents)).ExitCode | Should -Be 1
        }
        It 'ends with 1 when an RDMA adapter is not enabled' {
            $global:AzlCvRdmaEnabled = $false
            (Invoke-Validation (New-ScriptCopy $script:Rdma) (New-InfraFile)).ExitCode | Should -Be 1
        }
        It 'ends with exit code 2 when scenario.storage_architecture is missing' {
            $r = Invoke-Validation (New-ScriptCopy $script:Rdma) (New-InfraFile -NoScenarioArchitecture)
            $r.ExitCode | Should -Be 2 -Because $r.Text
            $r.Text | Should -Match 'scenario.storage_architecture is missing'
        }
        It 'ends with exit code 2 when scenario.storage_architecture is not s2d, hybrid or san' {
            $r = Invoke-Validation (New-ScriptCopy $script:Rdma) (New-InfraFile -Architecture 'other')
            $r.ExitCode | Should -Be 2 -Because $r.Text
            $r.Text | Should -Match 'scenario.storage_architecture'
        }
        It 'exits 0 for san with SKIPPED RDMA/DCB rows and still runs reachability and VLAN checks' {
            $r = Invoke-Validation (New-ScriptCopy $script:Rdma) (New-InfraFile -Architecture 'san')
            $r.ExitCode | Should -Be 0 -Because $r.Text
            $r.Text | Should -Match 'SKIPPED|skipped'
            $r.Text | Should -Match 'reachability|VLAN'
        }
        It 'ends with 1 when Network ATC reports a non-Success ConfigurationStatus' {
            $global:AzlCvNetIntentOk = $false
            (Invoke-Validation (New-ScriptCopy $script:Rdma) (New-InfraFile)).ExitCode | Should -Be 1
        }
        It 'ends with 1 when a cluster network is not Up' {
            $global:AzlCvClusterNetState = 'Down'
            (Invoke-Validation (New-ScriptCopy $script:Rdma) (New-InfraFile)).ExitCode | Should -Be 1
        }
    }

    Context 'Test-HighAvailability.ps1' {
        It 'ends with 0 when the quorum witness is online and the CSVs are healthy, and moves nothing' {
            $r = Invoke-Validation (New-ScriptCopy $script:Ha) (New-InfraFile) @{ SkipMigrationTest = $true }
            $r.ExitCode | Should -Be 0 -Because $r.Text
            @(Get-ChildItem -LiteralPath $r.OutputPath -Filter '04-high-availability-*.json').Count | Should -Be 1
        }
        It 'ends with 1 when a CSV has a fault' {
            $global:AzlCvCsvFault = 'IOError'
            (Invoke-Validation (New-ScriptCopy $script:Ha) (New-InfraFile) @{ SkipMigrationTest = $true }).ExitCode | Should -Be 1
        }
        It 'drains and resumes the node, waiting for storage jobs to finish, when RunDisruptiveTests is set' {
            $r = Invoke-Validation (New-ScriptCopy $script:Ha) (New-InfraFile) @{ RunDisruptiveTests = $true }
            $r.ExitCode | Should -Be 0 -Because $r.Text
            $r.Text | Should -Match 'storage jobs remaining'
        }
        It 'ends with 1 when the solution update environment reports Failure' {
            $global:AzlCvUpdateHealth = 'Failure'
            $r = Invoke-Validation (New-ScriptCopy $script:Ha) (New-InfraFile) @{ SkipMigrationTest = $true }
            $r.ExitCode | Should -Be 1 -Because $r.Text
            $r.Text | Should -Match 'Update readiness: FAIL'
        }
        It 'reports update readiness PASS when solution update health is Success' {
            $r = Invoke-Validation (New-ScriptCopy $script:Ha) (New-InfraFile) @{ SkipMigrationTest = $true }
            $r.ExitCode | Should -Be 0 -Because $r.Text
            $r.Text | Should -Match 'Update readiness: PASS'
        }
        It 'never calls a solution-update install or CAU cmdlet' {
            $haAst = [System.Management.Automation.Language.Parser]::ParseFile($script:Ha, [ref]$null, [ref]$null)
            $forbidden = @('Start-SolutionUpdate', 'Invoke-SolutionUpdatePrecheck', 'Invoke-CauScan', 'Invoke-CauRun', 'Get-CauClusterRole')
            $found = $haAst.FindAll({
                    param($node)
                    $node -is [System.Management.Automation.Language.CommandAst] -and $node.GetCommandName() -in $forbidden
                }, $true)
            $found | Should -BeNullOrEmpty
        }
        It 'disruptive cmdlets are only called under RunDisruptiveTests/ShouldProcess or from gated Remote scriptblocks' {
            $haAst = [System.Management.Automation.Language.Parser]::ParseFile($script:Ha, [ref]$null, [ref]$null)
            $disruptive = @('Move-ClusterVirtualMachineRole', 'Suspend-ClusterNode', 'Resume-ClusterNode')
            $remoteKeys = @('MoveVm', 'SuspendDrain', 'ResumeNode')
            $cmds = $haAst.FindAll({ $args[0] -is [System.Management.Automation.Language.CommandAst] -and $args[0].GetCommandName() -in $disruptive }, $true)

            $unguarded = foreach ($cmd in $cmds) {
                $safe = $false
                $key = $null
                $ht = $null
                $node = $cmd
                while ($node) {
                    if ($node -is [System.Management.Automation.Language.IfStatementAst]) {
                        $cond = $node.Condition.Extent.Text
                        if ($cond -match 'RunDisruptiveTests|ShouldProcess') { $safe = $true; break }
                    }
                    if (-not $ht -and $node -is [System.Management.Automation.Language.HashtableAst]) {
                        $ht = $node
                        foreach ($pair in $node.KeyValuePairs) {
                            if ($pair.Item2.Extent.StartOffset -le $cmd.Extent.StartOffset -and $cmd.Extent.EndOffset -le $pair.Item2.Extent.EndOffset) {
                                $key = $pair.Item1.Extent.Text.Trim()
                                break
                            }
                        }
                    }
                    $node = $node.Parent
                }
                if (-not $safe -and $key -in $remoteKeys -and $ht) {
                    $assign = $ht
                    while ($assign -and $assign -isnot [System.Management.Automation.Language.AssignmentStatementAst]) {
                        $assign = $assign.Parent
                    }
                    if ($assign -is [System.Management.Automation.Language.AssignmentStatementAst] -and $assign.Left.Extent.Text -eq '$Remote') { $safe = $true }
                }
                if (-not $safe) { $cmd.Extent.Text }
            }
            $unguarded | Should -BeNullOrEmpty
        }
    }
}
