#Requires -Version 7.0
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }, powershell-yaml

# Invoke-AzureLocalTerraformDeployment.ps1, offline. The real ARM script makes the checks and the parameters once, with -Offline; after that a
# stand-in for it and a stand-in for terraform record how they are called. Nothing here signs in to Azure.
# The last test gives the variables the script wrote to the real root, with mocked providers, when Terraform is installed.
# Run: Invoke-Pester ./tests/terraform/TerraformDeploymentScript.Tests.ps1

[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Pester scopes.')]
param()

BeforeDiscovery {
    $script:HasTerraform = $null -ne (Get-Command terraform -CommandType Application -ErrorAction SilentlyContinue)
}

BeforeAll {
    $script:Repo = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..'))
    $script:PhaseFolder = [IO.Path]::Combine('scripts', 'deploy', '04-cluster-deployment', 'phase-05-cluster-deployment')
    $script:Source = [IO.Path]::Combine($script:Repo, $script:PhaseFolder, 'Invoke-AzureLocalTerraformDeployment.ps1')

    # ---- a design with three intents, Arc machines that are not named after the nodes, an SBE, and the passwords in another subscription
    $doc = ConvertFrom-Yaml ([IO.File]::ReadAllText([IO.Path]::Combine($script:Repo, 'config', 'variables', 'examples', 'infrastructure.example.yml'))) -Ordered
    $doc.networking.intents = @(
        [ordered]@{ name = 'management'; traffic = @('management'); adapters = @('Port1', 'Port2') }
        [ordered]@{ name = 'compute'; traffic = @('compute'); adapters = @('Port5', 'Port6') }
        [ordered]@{ name = 'storage'; traffic = @('storage'); adapters = @('Port3', 'Port4') }
    )
    $doc.hardware.network_cards = @(
        [ordered]@{ label = 'Onboard'; ports = @('Port1', 'Port2' | ForEach-Object { [ordered]@{ name = $_; speed_gbps = 25; rdma = 'none'; role = 'intent:management' } }) }
        [ordered]@{ label = 'Slot 3'; ports = @('Port3', 'Port4' | ForEach-Object { [ordered]@{ name = $_; speed_gbps = 25; rdma = 'roce_v2'; role = 'intent:storage' } }) }
        [ordered]@{ label = 'Slot 4'; ports = @('Port5', 'Port6' | ForEach-Object { [ordered]@{ name = $_; speed_gbps = 25; rdma = 'none'; role = 'intent:compute' } }) }
    )
    $doc.networking.logical_networks[0].vm_switch_name = 'ConvergedSwitch(compute)'
    $number = 0
    foreach ($node in $doc.nodes) {
        $number++
        $address = $node.management.ip_address
        $node.Remove('management')
        $node.network_adapters = @(foreach ($port in 1..6) {
                $adapter = [ordered]@{ name = "Port$port"; mac_address = '00:00:5E:00:{0:X2}:{1:X2}' -f $number, $port; roles = @(if ($port -eq 1) { 'provisioning', 'management' } elseif ($port -eq 2) { 'management' } elseif ($port -in 3, 4) { 'storage' } else { 'compute' }) }
                if ($port -eq 1) { $adapter.ip_assignment = 'static'; $adapter.ip_address = $address } else { $adapter.ip_assignment = 'none' }
                $adapter
            })
    }
    $doc.nodes[0].arc_machine_name = 'arc-b'
    $doc.nodes[1].arc_machine_name = 'arc-a'
    $doc.key_vaults[0].subscription_id = '00000000-0000-0000-0000-00000000000a'
    $doc.hardware.sbe.family = 'Family'
    $doc.hardware.sbe.version = '4.1.2.3'
    $script:Infra = Join-Path $TestDrive 'infrastructure.yml'
    [IO.File]::WriteAllText($script:Infra, (ConvertTo-Yaml $doc))
    # The OS configuration report: Windows gives the ports other names than the file.
    $osReport = Join-Path $TestDrive 'os-report.json'
    @{
        schemaVersion = 1; generatedUtc = [datetime]::UtcNow.ToString('o'); mode = 'Apply'; cluster = $doc.cluster.name; exitCode = 0
        nodes = @(foreach ($node in $doc.nodes) {
                @{ name = $node.name; converged = $true; status = 'ok'; errors = @(); plan = @(); planned = @{ changes = 0; blocked = 0 }
                    ports = @(foreach ($port in $node.network_adapters) { @{ osName = $port.name -replace 'Port', 'Slot 1 Port '; mac = $port.mac_address; status = 'Up' } })
                }
            })
    } | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $osReport

    # ---- a copy of what the script needs, with the two stand-ins
    $script:Sandbox = Join-Path $TestDrive 'repo'
    foreach ($folder in [IO.Path]::Combine('scripts', 'common'), [IO.Path]::Combine('config', 'variables', 'scripts'), [IO.Path]::Combine('config', 'variables', 'schema'), [IO.Path]::Combine('config', 'azure')) {
        $target = Join-Path $script:Sandbox $folder
        $null = New-Item -ItemType Directory -Force -Path (Split-Path $target)
        Copy-Item -LiteralPath (Join-Path $script:Repo $folder) -Destination $target -Recurse
    }
    $script:Phase = Join-Path $script:Sandbox $script:PhaseFolder
    $null = New-Item -ItemType Directory -Force -Path $script:Phase
    Copy-Item -LiteralPath $script:Source -Destination $script:Phase
    Set-Content -LiteralPath (Join-Path $script:Phase 'Invoke-AzureLocalArmDeployment.ps1') -Value @'
param([string]$InfrastructureFile, [string]$HandoffFile, [string]$OsConfigurationReport, [string]$Mode, [string]$ReportDirectory, [string]$SettingsFile, [switch]$Resume, [string[]]$AcknowledgeKnownIssues, [switch]$Offline, [switch]$WhatIf)
$PSBoundParameters | ConvertTo-Json -Depth 3 | Set-Content -LiteralPath (Join-Path $env:TFD_CASE 'arm.json')
Copy-Item -Path (Join-Path $env:TFD_CASE 'checks/*') -Destination $ReportDirectory
exit [int]$env:TFD_ARM_EXIT
'@
    # terraform as a function: it records its arguments, and answers with the files of the case.
    $script:Driver = Join-Path $TestDrive 'driver.ps1'
    Set-Content -LiteralPath $script:Driver -Value @'
param([string]$Script, [string]$ParameterFile)
function global:terraform {
    Add-Content -LiteralPath (Join-Path $env:TFD_CASE 'terraform.log') -Value ($args -join ' ')
    $command = @($args)[1]
    if ($command -eq 'state') { Get-Content -LiteralPath (Join-Path $env:TFD_CASE 'state.txt') }
    if ($command -eq 'show') { Get-Content -LiteralPath (Join-Path $env:TFD_CASE 'plan.json') }
    if ($command -eq 'plan') { Set-Content -LiteralPath (@($args) -like '-out=*')[0].Substring(5) -Value 'a plan' }
    $global:LASTEXITCODE = if ($command -eq $env:TFD_FAIL) { 1 } else { 0 }
}
$parameters = Get-Content -LiteralPath $ParameterFile -Raw | ConvertFrom-Json -AsHashtable
& $Script @parameters
exit $LASTEXITCODE
'@

    # ---- the checks and the parameters, made by the real ARM script
    $script:Checks = Join-Path $TestDrive 'checks'
    $out = & pwsh -NoProfile -File ([IO.Path]::Combine($script:Repo, $script:PhaseFolder, 'Invoke-AzureLocalArmDeployment.ps1')) -InfrastructureFile $script:Infra -OsConfigurationReport $osReport -Mode Plan -Offline -ReportDirectory $script:Checks 2>&1 | Out-String
    if ($LASTEXITCODE -ne 0) { throw "The ARM script failed: $out" }
    $script:ParameterName = (Get-ChildItem -LiteralPath $script:Checks -Filter '*.parameters.json').Name

    $script:Number = 0
    function Invoke-Case {
        # Runs the script once in a folder of its own. -Edit changes the ARM parameters, -Report the ARM report.
        param([hashtable]$Parameters = @{}, [string]$Infrastructure = $script:Infra, [scriptblock]$Edit, [scriptblock]$Report, [string[]]$State = @(), [object[]]$Changes = @(), [int]$ArmExit = 0, [string]$Fail = '')
        $script:Number++
        $case = Join-Path $TestDrive "case$($script:Number)"
        Copy-Item -LiteralPath $script:Checks -Destination (Join-Path $case 'checks') -Recurse -Force
        $file = [IO.Path]::Combine($case, 'checks', $script:ParameterName)
        $json = Get-Content -LiteralPath $file -Raw | ConvertFrom-Json -AsHashtable
        if ($Edit) { & $Edit $json.parameters; $json | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $file }
        $reportFile = [IO.Path]::Combine($case, 'checks', 'report.json')
        $reportData = Get-Content -LiteralPath $reportFile -Raw | ConvertFrom-Json -AsHashtable
        if ($Report) { & $Report $reportData; $reportData | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath $reportFile }
        Set-Content -LiteralPath (Join-Path $case 'state.txt') -Value $State
        @{ resource_changes = $Changes } | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath (Join-Path $case 'plan.json')
        $work = Join-Path $case 'work'
        $all = @{ InfrastructureFile = $Infrastructure; WorkDirectory = $work } + $Parameters
        $all | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $case 'parameters.json')
        $env:TFD_CASE = $case; $env:TFD_ARM_EXIT = $ArmExit; $env:TFD_FAIL = $Fail
        $text = & pwsh -NoProfile -File $script:Driver -Script (Join-Path $script:Phase 'Invoke-AzureLocalTerraformDeployment.ps1') -ParameterFile (Join-Path $case 'parameters.json') 2>&1 | Out-String
        $exit = $LASTEXITCODE
        $log = Join-Path $case 'terraform.log'
        $arm = Join-Path $case 'arm.json'
        $variables = Join-Path $work 'terraform.tfvars.json'
        [pscustomobject]@{
            Exit = $exit; Output = $text; Text = ($text -replace '\s+', ' '); Work = $work; VariableFile = $variables
            Terraform = @(if (Test-Path -LiteralPath $log) { Get-Content -LiteralPath $log | ForEach-Object { $_ -replace '^-chdir=\S+ ', '' } })
            Arm = if (Test-Path -LiteralPath $arm) { Get-Content -LiteralPath $arm -Raw | ConvertFrom-Json -AsHashtable }
            Variables = if (Test-Path -LiteralPath $variables) { Get-Content -LiteralPath $variables -Raw | ConvertFrom-Json -AsHashtable }
        }
    }
    function New-Change([string]$Address, [string[]]$Action) { @{ address = $Address; type = ($Address -split '\.')[-2]; change = @{ actions = $Action } } }
    $script:Validation = 'module.cluster.azapi_resource.validation'
    $script:Deployment = 'module.cluster.azapi_update_resource.deployment'

    $script:PlanRun = Invoke-Case
}

AfterAll {
    foreach ($name in 'TFD_CASE', 'TFD_ARM_EXIT', 'TFD_FAIL') { Remove-Item -LiteralPath "Env:$name" -ErrorAction SilentlyContinue }
}

Describe 'Plan' {
    It 'runs the ARM checks in mode Plan, then terraform init without the state and validate, and nothing else' {
        $script:PlanRun.Exit | Should -Be 0 -Because $script:PlanRun.Output
        $script:PlanRun.Arm.Mode | Should -Be 'Plan'
        @($script:PlanRun.Terraform | ForEach-Object { ($_ -split ' ')[0] }) | Should -Be @('init', 'validate')
        $script:PlanRun.Terraform[0] | Should -Match '-backend=false'
        Get-Content -LiteralPath (Join-Path $script:PlanRun.Work 'summary.md') -Raw | Should -Match 'Result:\*\* succeeded'
    }

    It 'writes only variables of the root, every required one, and no secret' {
        $text = [IO.File]::ReadAllText([IO.Path]::Combine($script:Repo, 'src', 'terraform', 'environments', 'azure-local-cluster', 'variables.tf'))
        $blocks = [regex]::Matches($text, '(?ms)^variable "([^"]+)" \{(.*?)^\}')
        $declared = @($blocks | ForEach-Object { $_.Groups[1].Value })
        $required = @($blocks | Where-Object { $_.Groups[2].Value -notmatch '(?m)^  default\s*=' } | ForEach-Object { $_.Groups[1].Value })
        $keys = @($script:PlanRun.Variables.Keys)
        @($keys | Where-Object { $_ -notin $declared }) | Should -BeNullOrEmpty
        @($required | Where-Object { $_ -notin $keys }) | Should -BeNullOrEmpty
        @($required | Where-Object { $null -eq $script:PlanRun.Variables[$_] }) | Should -BeNullOrEmpty
        [IO.File]::ReadAllText($script:PlanRun.VariableFile) | Should -Not -Match 'keyvault://|(?i)"[^"]*password"\s*:'
    }

    It 'sends the values of the ARM parameters' {
        $v = $script:PlanRun.Variables
        $p = (Get-Content -LiteralPath (Join-Path $script:Checks $script:ParameterName) -Raw | ConvertFrom-Json -AsHashtable).parameters
        @($v.network_intents | ForEach-Object { $_.trafficType -join '+' }) | Should -Be @('Management', 'Compute', 'Storage')
        ($v.network_intents | ConvertTo-Json -Depth 8) | Should -Be ($p.intentList.value | ConvertTo-Json -Depth 8)
        ($v.storage_networks | ConvertTo-Json -Depth 8) | Should -Be ($p.storageNetworkList.value | ConvertTo-Json -Depth 8)
        $v.wdac_enforced | Should -Be $p.wdacEnforced.value
        $v.keyvault_soft_delete_retention_days | Should -Be $p.softDeleteRetentionDays.value
        $v.validate_timeout_minutes | Should -Be 90 -Because 'the registry default of deployment.validate_timeout_minutes'
        $v.deploy_timeout_minutes | Should -Be 360 -Because 'the registry default of deployment.deploy_timeout_minutes'
    }

    It 'names the ports as Windows does, from the OS configuration report' {
        $v = $script:PlanRun.Variables
        @($v.network_intents | ForEach-Object { $_.adapter }) | Should -Be @('Slot 1 Port 1', 'Slot 1 Port 2', 'Slot 1 Port 5', 'Slot 1 Port 6', 'Slot 1 Port 3', 'Slot 1 Port 4')
        @($v.storage_networks | ForEach-Object { $_.networkAdapterName }) | Should -Be @('Slot 1 Port 3', 'Slot 1 Port 4')
    }

    It 'names the node and its Arc machine apart, in the order of the file' {
        @($script:PlanRun.Variables.servers | ForEach-Object { "$($_.name)=$($_.arc_machine_name)" }) | Should -Be @('iic-azl-n01=arc-b', 'iic-azl-n02=arc-a')
    }

    It 'finds the password vaults in the subscription key_vaults[] gives' {
        foreach ($name in 'deployment_user_password_key_vault_id', 'local_admin_password_key_vault_id') {
            $script:PlanRun.Variables[$name] | Should -Be '/subscriptions/00000000-0000-0000-0000-00000000000a/resourceGroups/rg-iic-mgmt-01/providers/Microsoft.KeyVault/vaults/kv-iic-mgmt-01'
        }
    }

    It 'sends the Solution Builder Extension, without an empty date' {
        $sbe = $script:PlanRun.Variables.sbe_partner_info
        $sbe.sbeDeploymentInfo.version | Should -Be '4.1.2.3'
        $sbe.sbeDeploymentInfo.publisher | Should -Be 'Dell'
        $sbe.sbeDeploymentInfo.Contains('sbeManifestCreationDate') | Should -BeFalse
        $sbe.credentialList.Count | Should -Be 0
    }

    It 'leaves the logical networks and the images out' {
        $script:PlanRun.Variables.logical_networks.Count | Should -Be 0
        $script:PlanRun.Variables.vm_images.Count | Should -Be 0
    }

    It 'sends nothing for the SBE when the design has none' {
        $r = Invoke-Case -Edit { param($p) foreach ($k in @($p.Keys | Where-Object { $_ -match '^sbe|^partner' })) { $p.Remove($k) } }
        $r.Exit | Should -Be 0 -Because $r.Output
        $r.Variables.Contains('sbe_partner_info') | Should -BeFalse
    }

    It 'passes the report, the handoff, the settings and the acknowledged issues on' {
        $r = Invoke-Case -Parameters @{ OsConfigurationReport = 'os'; HandoffFile = 'handoff'; SettingsFile = 'settings'; AcknowledgeKnownIssues = 'one,two'; Offline = $true }
        $r.Exit | Should -Be 0 -Because $r.Output
        $r.Arm.OsConfigurationReport | Should -Be 'os'
        $r.Arm.HandoffFile | Should -Be 'handoff'
        $r.Arm.SettingsFile | Should -Be 'settings'
        $r.Arm.AcknowledgeKnownIssues | Should -Be 'one,two'
        $r.Arm.Offline.IsPresent | Should -BeTrue
    }
}

Describe 'Deploy' {
    It 'checks as a Validate that submits nothing, then applies the plan it read, and removes the plan file' {
        $r = Invoke-Case -Parameters @{ Mode = 'Deploy' } -Changes @((New-Change $script:Validation 'create'), (New-Change $script:Deployment 'create'))
        $r.Exit | Should -Be 0 -Because $r.Output
        $r.Arm.Mode | Should -Be 'Validate'
        $r.Arm.WhatIf.IsPresent | Should -BeTrue
        @($r.Terraform | ForEach-Object { ($_ -split ' ')[0] }) | Should -Be @('init', 'state', 'plan', 'show', 'apply')
        $r.Terraform[0] | Should -Match '-backend-config=\S+backend\.hcl'
        $r.Terraform[2] | Should -Not -Match '-replace'
        $r.Terraform[4] | Should -Match 'cluster\.tfplan$'
        Join-Path $r.Work 'cluster.tfplan' | Should -Not -Exist
    }

    It 'validates again when an earlier run stopped at the validation' {
        $r = Invoke-Case -Parameters @{ Mode = 'Deploy' } -State $script:Validation -Changes @((New-Change $script:Validation 'delete', 'create'))
        $r.Exit | Should -Be 0 -Because $r.Output
        $r.Terraform[2] | Should -Match ([regex]::Escape("-replace=$script:Validation"))
    }

    It 'does not validate again when the deployment is in the state' {
        $r = Invoke-Case -Parameters @{ Mode = 'Deploy' } -State $script:Validation, $script:Deployment
        $r.Exit | Should -Be 0 -Because $r.Output
        $r.Terraform[2] | Should -Not -Match '-replace'
    }

    It 'stops when the checks refuse, with their exit code, and does not run terraform' -ForEach 1, 2 {
        $r = Invoke-Case -Parameters @{ Mode = 'Deploy' } -ArmExit $_
        $r.Exit | Should -Be $_ -Because $r.Output
        $r.Terraform.Count | Should -Be 0
        $r.Variables | Should -BeNullOrEmpty
    }

    It 'refuses the gaps that the ARM route refuses for a Deploy, and only then' {
        $gap = { param($report) $report.gaps = @('Port9 is not a port of the nodes.') }
        $r = Invoke-Case -Parameters @{ Mode = 'Deploy' } -Report $gap
        $r.Exit | Should -Be 2 -Because $r.Output
        $r.Text | Should -Match 'Port9'
        $r.Terraform.Count | Should -Be 0
        (Invoke-Case -Report $gap).Exit | Should -Be 0
    }

    It 'needs a state storage account' {
        $doc = ConvertFrom-Yaml ([IO.File]::ReadAllText($script:Infra)) -Ordered
        $doc.devops.Remove('state')
        $file = Join-Path $TestDrive 'no-state.yml'
        [IO.File]::WriteAllText($file, (ConvertTo-Yaml $doc))
        $r = Invoke-Case -Infrastructure $file -Parameters @{ Mode = 'Deploy' }
        $r.Exit | Should -Be 2 -Because $r.Output
        $r.Text | Should -Match 'devops\.state'
        $r.Terraform.Count | Should -Be 0
    }

    It 'refuses a plan that deletes something, and removes the plan file' {
        $r = Invoke-Case -Parameters @{ Mode = 'Deploy' } -Changes @((New-Change 'module.cluster.azurerm_key_vault.deployment' 'delete'))
        $r.Exit | Should -Be 1 -Because $r.Output
        $r.Text | Should -Match 'azurerm_key_vault\.deployment'
        @($r.Terraform | Where-Object { $_ -like 'apply*' }).Count | Should -Be 0
        Join-Path $r.Work 'cluster.tfplan' | Should -Not -Exist
    }

    It 'ends with exit code 1 when terraform <_> fails, and leaves no plan file' -ForEach 'init', 'state', 'plan', 'show', 'apply' {
        $r = Invoke-Case -Parameters @{ Mode = 'Deploy' } -Fail $_
        $r.Exit | Should -Be 1 -Because $r.Output
        ($r.Terraform[-1] -split ' ')[0] | Should -Be $_
        Join-Path $r.Work 'cluster.tfplan' | Should -Not -Exist
        Get-Content -LiteralPath (Join-Path $r.Work 'summary.md') -Raw | Should -Match 'Result:\*\* failed'
    }
}

Describe 'Resume' {
    It 'checks as a resumed Deploy and does not validate again' {
        $r = Invoke-Case -Parameters @{ Mode = 'Deploy'; Resume = $true } -Changes @((New-Change $script:Validation 'no-op'), (New-Change $script:Deployment 'delete', 'create'))
        $r.Exit | Should -Be 0 -Because $r.Output
        $r.Arm.Mode | Should -Be 'Deploy'
        $r.Arm.Resume.IsPresent | Should -BeTrue
        $r.Arm.WhatIf.IsPresent | Should -BeTrue
        @($r.Terraform | ForEach-Object { ($_ -split ' ')[0] }) | Should -Be @('init', 'plan', 'show', 'apply')
    }

    It 'refuses when the plan validates again (<_>)' -ForEach 'create', 'update' {
        $r = Invoke-Case -Parameters @{ Mode = 'Deploy'; Resume = $true } -Changes @((New-Change $script:Validation $_))
        $r.Exit | Should -Be 1 -Because $r.Output
        $r.Text | Should -Match 'Invoke-AzureLocalArmDeployment\.ps1 -Mode Deploy -Resume'
        @($r.Terraform | Where-Object { $_ -like 'apply*' }).Count | Should -Be 0
    }
}

Describe 'What the module does not deploy is refused' {
    It '<Name>' -ForEach @(
        @{ Name = 'another template'; Report = { param($r) $r.template.name = 'create-cluster-san' }; Edit = $null; Text = 'create-cluster-san' }
        @{ Name = 'DHCP'; Report = $null; Edit = { param($p) $p.useDhcp.value = $true }; Text = 'use_dhcp' }
        @{ Name = 'no cloud witness'; Report = $null; Edit = { param($p) $p.witnessType.value = 'No Witness' }; Text = 'cluster\.witness\.type' }
        @{ Name = 'fixed storage addresses'; Report = $null; Edit = { param($p) $p.enableStorageAutoIp.value = $false }; Text = 'auto_ip' }
        @{ Name = 'partner credentials'; Report = $null; Edit = { param($p) $p.partnerCredentiallist = @{ value = @(@{ secretName = 'x' }) } }; Text = 'partner_credentials' }
        @{ Name = 'an Arc machine in another resource group'; Report = $null; Edit = { param($p) $p.arcNodeResourceIds.value[1] = $p.arcNodeResourceIds.value[1] -replace 'resourceGroups/[^/]+', 'resourceGroups/rg-other' }; Text = 'rg-other' }
    ) {
        $r = Invoke-Case -Report $Report -Edit $Edit
        $r.Exit | Should -Be 2 -Because $r.Output
        $r.Text | Should -Match $Text
        $r.Terraform.Count | Should -Be 0
    }
}

Describe 'Input' {
    It 'refuses <Name>' -ForEach @(
        @{ Name = '-Resume without Deploy'; Parameters = @{ Resume = $true } }
        @{ Name = '-Offline with Deploy'; Parameters = @{ Mode = 'Deploy'; Offline = $true } }
    ) {
        $r = Invoke-Case -Parameters $Parameters
        $r.Exit | Should -Be 2 -Because $r.Output
        $r.Arm | Should -BeNullOrEmpty
    }

    It 'refuses a file that does not exist' {
        (Invoke-Case -Infrastructure (Join-Path $TestDrive 'none.yml')).Exit | Should -Be 2
    }
}

Describe 'The variables fit the root' -Skip:(-not $script:HasTerraform) {
    It 'plans the root with mocked providers and the variables of the script' {
        $copy = Join-Path $TestDrive 'terraform'
        foreach ($folder in 'environments', 'modules') {
            $target = [IO.Path]::Combine($copy, $folder, 'azure-local-cluster')
            $null = New-Item -ItemType Directory -Force -Path $target
            Get-ChildItem -LiteralPath ([IO.Path]::Combine($script:Repo, 'src', 'terraform', $folder, 'azure-local-cluster')) -Force | Where-Object Name -NotIn '.terraform', '.terraform.lock.hcl' | Copy-Item -Destination $target -Recurse -Force
        }
        $root = [IO.Path]::Combine($copy, 'environments', 'azure-local-cluster')
        # The mocked providers of the tests of the root, and one run with nothing but the variable file.
        $testFile = [IO.Path]::Combine($root, 'tests', 'cluster.tftest.hcl')
        $text = [IO.File]::ReadAllText($testFile) -replace "`r`n", "`n"
        $mocks = $text.Substring(0, $text.IndexOf("`nvariables {"))
        [IO.File]::WriteAllText($testFile, $mocks + @'

run "variables_of_the_script" {
  command = plan
  assert {
    condition     = length(module.cluster.network_intents) == 3
    error_message = "The three intents of the file must reach the deployment."
  }
}
'@)
        $cache = Join-Path ([IO.Path]::GetTempPath()) 'azl-toolkit-tf-plugin-cache'
        $null = New-Item -ItemType Directory -Force -Path $cache
        $env:TF_PLUGIN_CACHE_DIR = $cache
        $out = & terraform "-chdir=$root" init '-backend=false' '-input=false' '-no-color' 2>&1 | Out-String
        $LASTEXITCODE | Should -Be 0 -Because $out
        $out = & terraform "-chdir=$root" test "-var-file=$($script:PlanRun.VariableFile)" '-no-color' 2>&1 | Out-String
        $LASTEXITCODE | Should -Be 0 -Because $out
        $out | Should -Match '1 passed, 0 failed'
    }
}

Describe 'The script follows the script standard' {
    It 'has the header, the Learn links and the exit codes, asks nothing and does not sign in' {
        $text = [IO.File]::ReadAllText($script:Source)
        $text | Should -Match '\A#Requires -Version 7\.0'
        $text | Should -Match '(?m)^Set-StrictMode -Version Latest'
        $text | Should -Match "(?m)^\`$ErrorActionPreference = 'Stop'"
        $text | Should -Match 'learn\.microsoft\.com/azure/azure-local/deploy/deployment-azure-resource-manager-template'
        $text | Should -Match 'Exit codes: 0'
        $text | Should -Not -Match 'Read-Host|Get-Credential|Connect-AzAccount|client_secret'
    }
}
