#Requires -Version 7.0
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }, powershell-yaml
# First contact with a node fresh from zero touch provisioning. ZTP creates one account, provisioning.simplified.admin; identity.local_admin (another account) is created
# later by the LocalAdmin step. A node that refuses the named account is reached with the provisioning account for that run; a node that has the named account uses it; a
# credential the operator passed is never replaced. The transports, the node scripts, the ports, Azure and the vault are mocked: no network, no node.
# Run: Import-Module Pester -RequiredVersion 5.9.1; Invoke-Pester ./tests/node-configuration/ZtpFirstContact.Tests.ps1
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidGlobalVars', '', Justification = 'Pester runs a module mock in the module scope; a global is how the mock reports back to the test.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Pester scopes.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingConvertToSecureStringWithPlainText', '', Justification = 'A fake password for a test.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Fakes keep the signature of the real functions.')]
param()

BeforeAll {
    $repo = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..'))
    $dir = [IO.Path]::Combine($repo, 'scripts', 'common', 'node-configuration')
    # AzlNodeAddress first, so the run module reuses this instance and Mock -ModuleName AzlNodeAddress reaches the one it calls.
    Import-Module (Join-Path $dir 'AzlNodeAddress.psm1') -Force
    Import-Module (Join-Path $dir 'AzlOsConfigurationRun.psm1') -Force
    Import-Module powershell-yaml
    $script:Fixture = [IO.Path]::Combine($repo, 'tests', 'fixtures', 'infrastructure.fc-san.yml')
    $script:HandoffFixture = [IO.Path]::Combine($repo, 'tests', 'fixtures', 'handoff.v2.json')
    $script:SetScript = [IO.Path]::Combine($repo, 'scripts', 'deploy', '04-cluster-deployment', 'phase-03-os-configuration', 'Set-AzureLocalNodeConfiguration.ps1')
    $script:Refused = 'Connecting to remote server 192.0.2.11 failed with the following error message : Access is denied.'

    function Get-Infra([string]$OsInstall = 'simplified', [string]$ProvisioningUser = 'administrator') {
        @{
            scenario     = @{ os_install = $OsInstall }
            identity     = @{ local_admin = @{ username = 'azl-admin'; password = 'keyvault://kv-example/named' } }
            provisioning = @{ simplified = @{ admin = @{ username = $ProvisioningUser; password = 'keyvault://kv-example/provisioning' } } }
        }
    }
    function Get-Credential2([string]$User = 'azl-admin') { [pscredential]::new($User, (ConvertTo-SecureString 'named-password' -AsPlainText -Force)) }
    $global:AzlZfc = @{ Users = [System.Collections.Generic.List[string]]::new(); Accept = @{}; Refusal = $script:Refused; Calls = [System.Collections.Generic.List[object]]::new(); Answering = @() }
}
AfterAll { Remove-Variable -Name AzlZfc -Scope Global -ErrorAction SilentlyContinue }

Describe 'Read-AzlFirstContactIdentity' {
    BeforeEach {
        $global:AzlZfc.Users.Clear(); $global:AzlZfc.Accept = @{ n1 = @('administrator') }; $global:AzlZfc.Refusal = $script:Refused
        Mock -ModuleName AzlNodeAddress Get-AzlSecret { "secret of $Reference" }
        $script:Reader = { param([pscredential]$Credential, $State) $global:AzlZfc.Users.Add($Credential.UserName); if ($Credential.UserName -notin $global:AzlZfc.Accept[$State.Name]) { throw $global:AzlZfc.Refusal }; 'identity' }
    }
    It 'a node that refuses identity.local_admin is read with provisioning.simplified.admin and its own vault password' {
        $r = Read-AzlFirstContactIdentity -Reader $script:Reader -Credential (Get-Credential2) -Source 'vault (x)' -Infrastructure (Get-Infra) -State @{ Name = 'n1' }
        $r.Identity | Should -Be 'identity'
        @($global:AzlZfc.Users) | Should -Be @('azl-admin', 'administrator')
        $r.Credential.UserName | Should -Be 'administrator'
        $r.Credential.GetNetworkCredential().Password | Should -Be 'secret of keyvault://kv-example/provisioning'
        $r.Source | Should -Match 'provisioning\.simplified\.admin'
        $r.Note | Should -Match "refused 'azl-admin'.*accepted 'administrator'"
        "$($r.Note) $($r.Source)" | Should -Not -Match 'secret of'
    }
    It 'a run after the LocalAdmin step: the named account is accepted, one try, the provisioning password is not read' {
        $global:AzlZfc.Accept = @{ n1 = @('administrator', 'azl-admin') }
        $r = Read-AzlFirstContactIdentity -Reader $script:Reader -Credential (Get-Credential2) -Source 'vault (x)' -Infrastructure (Get-Infra) -State @{ Name = 'n1' }
        @($global:AzlZfc.Users) | Should -Be @('azl-admin')
        $r.Credential.UserName | Should -Be 'azl-admin'
        $r.Note | Should -Be ''
        Should -Invoke -ModuleName AzlNodeAddress Get-AzlSecret -Times 0
    }
    It '<Name>: no second account is tried and the first error stands' -ForEach @(
        @{ Name = 'a credential from -Credential'; Source = 'parameter'; Os = 'simplified'; User = 'administrator'; Refusal = $null; Match = 'Access is denied' }
        @{ Name = 'a file that says iso'; Source = 'vault (x)'; Os = 'iso'; User = 'administrator'; Refusal = $null; Match = 'Access is denied' }
        @{ Name = 'the provisioning account is the refused one'; Source = 'vault (x)'; Os = 'simplified'; User = 'AZL-ADMIN'; Refusal = $null; Match = 'Access is denied' }
        @{ Name = 'a node that did not answer'; Source = 'vault (x)'; Os = 'simplified'; User = 'administrator'; Refusal = 'The WinRM client timed out waiting for the node.'; Match = 'timed out' }
    ) {
        if ($Refusal) { $global:AzlZfc.Refusal = $Refusal }
        { Read-AzlFirstContactIdentity -Reader $script:Reader -Credential (Get-Credential2) -Source $Source -Infrastructure (Get-Infra $Os $User) -State @{ Name = 'n1' } } | Should -Throw "*$Match*"
        @($global:AzlZfc.Users) | Should -Be @('azl-admin')
    }
    It 'both refused: still a refusal, and the message names both accounts and both fields' {
        $global:AzlZfc.Accept = @{ n1 = @() }
        $message = ''
        try { $null = Read-AzlFirstContactIdentity -Reader $script:Reader -Credential (Get-Credential2) -Source 'vault (x)' -Infrastructure (Get-Infra) -State @{ Name = 'n1' } } catch { $message = $_.Exception.Message }
        $message | Should -Match "'azl-admin' \(identity\.local_admin\) and 'administrator' \(provisioning\.simplified\.admin\)"
        Get-AzlSessionFailureKind -Message $message | Should -Be 'Refused'
    }
    It 'a provisioning password that cannot be read: a warning, and the refusal stands' {
        Mock -ModuleName AzlNodeAddress Get-AzlSecret { throw 'Forbidden' }
        { Read-AzlFirstContactIdentity -Reader $script:Reader -Credential (Get-Credential2) -Source 'vault (x)' -Infrastructure (Get-Infra) -State @{ Name = 'n1' } -WarningVariable script:w -WarningAction SilentlyContinue } | Should -Throw '*Access is denied*'
        ($script:w -join ' ') | Should -Match 'provisioning\.simplified\.admin can''t be read: Forbidden'
    }
}

Describe 'The one-run command on nodes fresh from zero touch provisioning' {
    BeforeAll {
        function Invoke-Run([string]$Mode = 'Plan', [hashtable]$Extra = @{}) {
            $doc = ConvertFrom-Yaml (Get-Content -LiteralPath $script:Fixture -Raw) -Ordered
            $doc.scenario.os_install = 'simplified'
            $doc['provisioning'] = [ordered]@{ simplified = [ordered]@{ admin = [ordered]@{ username = 'administrator'; password = 'keyvault://kv-iic-mgmt-01/local-admin-password' } } }
            $id = [guid]::NewGuid().ToString('N').Substring(0, 6)
            $file = Join-Path $TestDrive "infra-$id.yml"
            Set-Content -LiteralPath $file -Value (ConvertTo-Yaml $doc)
            $store = [pscustomobject]@{ Supported = $true; Get = { '' }; Set = { param($Value) $null = $Value } }
            $arguments = @{ InfrastructureFile = $file; Mode = $Mode; HandoffPath = $script:HandoffFixture; ReportDirectory = (Join-Path $TestDrive "out-$id"); SkipValidation = $true; TrustedHostsStore = $store } + $Extra
            Invoke-AzlOsConfiguration @arguments 6>$null 3>$null | Select-Object -Last 1
        }
    }
    BeforeEach {
        $global:AzlZfc.Users.Clear(); $global:AzlZfc.Calls.Clear(); $global:AzlZfc.Refusal = $script:Refused
        $global:AzlZfc.Accept = @{ 'iic-n01' = @('administrator'); 'iic-n02' = @('administrator') }
        $global:AzlZfc.Answering = @('192.0.2.11', '192.0.2.12')
        Mock -ModuleName AzlOsConfigurationRun Test-AzlAzureSignedIn { $true }
        Mock -ModuleName AzlOsConfigurationRun Find-AzlArcMachine { [pscustomobject]@{ Name = $ArcMachineName; ResourceId = "/x/machines/$ArcMachineName"; Location = 'eastus'; Status = 'Connected'; Interfaces = @() } }
        Mock -ModuleName AzlOsConfigurationRun Get-AzlSecret { 'not-a-real-password' }
        Mock -ModuleName AzlNodeAddress Get-AzlSecret { 'not-a-real-password' }
        Mock -ModuleName AzlOsConfigurationRun Test-AzlWinRmPort { $global:AzlZfc.Answering -contains $Address }
        Mock -ModuleName AzlOsConfigurationRun Invoke-AzlRemotingPreCheck {
            foreach ($c in $Candidate) { $hit = @($c.Addresses | Where-Object { $_ -in $global:AzlZfc.Answering }); [pscustomobject]@{ Node = $c.Name; Reachable = ($hit.Count -gt 0); Address = $(if ($hit.Count) { $hit[0] } else { @($c.Addresses)[0] }); Port = 5985; Result = $(if ($hit.Count) { 'Open' } else { 'TimedOut' }); Credential = 'vault'; Diagnosis = 'no answer'; Tried = @($c.Addresses) } }
        }
        Mock -ModuleName AzlOsConfigurationRun New-AzlWinRmTransport { [pscustomobject]@{ Kind = 'WinRM'; User = $Credential.UserName } }
        Mock -ModuleName AzlNodeAddress Invoke-AzlNodeScript {
            $global:AzlZfc.Users.Add("${Node}:$($Transport.User)")
            if ($Transport.User -notin $global:AzlZfc.Accept[$Node]) { throw $global:AzlZfc.Refusal }
            [pscustomobject]@{ host = $Node; macs = @(@{ 'iic-n01' = '00:00:5E:00:53:10'; 'iic-n02' = '00:00:5E:00:53:20' }[$Node]) }
        }
        Mock -ModuleName AzlOsConfigurationRun Invoke-AzlNodeScript {
            if ($Transport.User -notin $global:AzlZfc.Accept[$Node]) { throw $global:AzlZfc.Refusal }
            [pscustomobject]@{ caption = 'Microsoft Azure Stack HCI'; build = 26100; host = $Node }
        }
        Mock -ModuleName AzlOsConfigurationRun Start-Sleep { }
        Mock -ModuleName AzlOsConfigurationRun Invoke-AzlSetNodeConfiguration {
            $name = $Parameters.Node[0]
            $global:AzlZfc.Calls.Add([pscustomobject]@{ Node = $name; User = $Parameters.Credential.UserName; Execute = [bool]$Parameters['Execute'] })
            $entry = [pscustomobject]@{ name = $name; hostname = $name; osVersion = '10.0.26100.1'; converged = $true; restarted = $false; ports = @(); sanDisks = @([pscustomobject]@{ uid = 'UID1' }); changes = @(); plan = @([pscustomobject]@{ step = 'Dns'; item = 'DNS servers'; current = 'y'; desired = 'y'; action = 'Ok'; note = '' }); wipe = @() }
            [pscustomobject]@{ ExitCode = 0; Error = ''; Unknown = $false; Report = [pscustomobject]@{ nodes = @($entry) } }
        }
    }
    It 'the plan job: both nodes refuse the named account, both are planned with the provisioning account, exit 0' {
        $r = Invoke-Run
        $r.ExitCode | Should -Be 0
        @($global:AzlZfc.Calls | ForEach-Object { "$($_.Node):$($_.User)" }) | Should -Be @('iic-n01:administrator', 'iic-n02:administrator')
        @($global:AzlZfc.Users | Where-Object { $_ -eq 'iic-n01:azl-admin' }).Count | Should -Be 1
    }
    It 'each node on its own: a node that has the named account uses it, the other one the provisioning account' {
        $global:AzlZfc.Accept = @{ 'iic-n01' = @('administrator', 'azl-admin'); 'iic-n02' = @('administrator') }
        (Invoke-Run).ExitCode | Should -Be 0
        @($global:AzlZfc.Calls | ForEach-Object { "$($_.Node):$($_.User)" }) | Should -Be @('iic-n01:azl-admin', 'iic-n02:administrator')
    }
    It 'a second run, after the LocalAdmin step created the named account, uses it on both nodes' {
        $global:AzlZfc.Accept = @{ 'iic-n01' = @('administrator', 'azl-admin'); 'iic-n02' = @('administrator', 'azl-admin') }
        (Invoke-Run).ExitCode | Should -Be 0
        @($global:AzlZfc.Calls.User | Select-Object -Unique) | Should -Be 'azl-admin'
        @($global:AzlZfc.Users | Where-Object { $_ -match 'administrator' }) | Should -BeNullOrEmpty
    }
    It 'an operator''s -Credential that is refused stops the run with exit 2, and no other account is tried' {
        $r = Invoke-Run -Extra @{ Credential = (Get-Credential2 'someone') }
        $r.ExitCode | Should -Be 2
        @($global:AzlZfc.Users | ForEach-Object { $_.Split(':')[1] } | Select-Object -Unique) | Should -Be 'someone'
        $global:AzlZfc.Calls.Count | Should -Be 0
    }
}

Describe 'A node that was closed until the one-time bootstrap of the Apply' {
    It 'the account is settled right after the bootstrap, before the node script runs' {
        $global:AzlZfc.Users.Clear(); $global:AzlZfc.Accept = @{ n1 = @('administrator') }; $global:AzlZfc.Refusal = $script:Refused
        Mock -ModuleName AzlNodeAddress Get-AzlSecret { 'not-a-real-password' }
        Mock -ModuleName AzlOsConfigurationRun Start-Sleep { }
        Mock -ModuleName AzlOsConfigurationRun Send-AzlGuardEvent { }
        Mock -ModuleName AzlOsConfigurationRun Test-AzlWinRmPort { $true }
        Mock -ModuleName AzlOsConfigurationRun Invoke-AzlNodeBootstrap { [pscustomobject]@{ Done = $true; Eligible = $true; Route = 'arc'; Note = '' } }
        Mock -ModuleName AzlOsConfigurationRun New-AzlWinRmTransport { [pscustomobject]@{ Kind = 'WinRM'; User = $Credential.UserName } }
        Mock -ModuleName AzlNodeAddress Invoke-AzlNodeScript { $global:AzlZfc.Users.Add($Transport.User); if ($Transport.User -notin $global:AzlZfc.Accept[$Node]) { throw $global:AzlZfc.Refusal }; [pscustomobject]@{ host = $Node; macs = @() } }
        $global:AzlZfc.Context = [pscustomobject]@{
            Infra = (Get-Infra); CredentialInfo = [pscustomobject]@{ Credential = (Get-Credential2); Source = 'vault (x)'; Error = '' }; NodeCredential = [hashtable]::Synchronized(@{})
            Remoting = $null; EventContext = $null; Bootstraps = [System.Collections.Generic.List[object]]::new()
        }
        $global:AzlZfc.Record = [ordered]@{ name = 'n1'; address = ''; useSsl = $false; bootstrap = [ordered]@{ pending = $true; cidrs = @('192.0.2.0/24'); routes = @('arc') }; evidence = [pscustomobject]@{ Addresses = @('192.0.2.11'); ArcResourceId = '/x' } }
        InModuleScope AzlOsConfigurationRun { Invoke-AzlRunBootstrap -Context $global:AzlZfc.Context -Record $global:AzlZfc.Record 3>$null }
        @($global:AzlZfc.Users) | Should -Be @('azl-admin', 'administrator')
        (InModuleScope AzlOsConfigurationRun { Get-AzlRunNodeCredential -Context $global:AzlZfc.Context -Name 'n1' }).UserName | Should -Be 'administrator'
        (InModuleScope AzlOsConfigurationRun { Get-AzlRunNodeCredential -Context $global:AzlZfc.Context -Name 'n2' }).UserName | Should -Be 'azl-admin'
    }
}

Describe 'Set-AzureLocalNodeConfiguration.ps1 started by itself' {
    BeforeAll {
        # The reader block of the script, run with fakes in its place: the script imports its modules with -Force, so a mock can't reach it.
        $tokens = $null; $errors = $null
        $script:Ast = [System.Management.Automation.Language.Parser]::ParseFile($script:SetScript, [ref]$tokens, [ref]$errors)
        $errors.Count | Should -Be 0
        $assign = $script:Ast.Find({ param($a) $a -is [System.Management.Automation.Language.AssignmentStatementAst] -and $a.Left.Extent.Text -eq '$identityReader' }, $true)
        $Credential = $true; $verifyIdentity = $true
        $null = $Credential, $verifyIdentity
        $script:SetReader = . ([scriptblock]::Create($assign.Right.Extent.Text))
        function New-AzlWinRmTransport { param($Address, [pscredential]$Credential, [switch]$UseSsl, $Authentication) [pscustomobject]@{ User = $Credential.UserName } }
        function Read-AzlNodeIdentity { param($Transport, $Node) $global:AzlZfc.Users.Add($Transport.User); if ($Transport.User -notin $global:AzlZfc.Accept[$Node]) { throw $global:AzlZfc.Refusal }; 'identity' }
        function New-ReaderState([string]$Source = 'vault (x)') { @{ Name = 'n1'; Credential = (Get-Credential2); Source = $Source; Infrastructure = (Get-Infra); ByNode = @{}; SourceByNode = @{}; Authentication = 'Negotiate' } }
    }
    BeforeEach { $global:AzlZfc.Users.Clear(); $global:AzlZfc.Accept = @{ n1 = @('administrator') }; $global:AzlZfc.Refusal = $script:Refused; Mock -ModuleName AzlNodeAddress Get-AzlSecret { 'not-a-real-password' } }
    It 'a refusal of identity.local_admin: the node keeps the provisioning account for the run' {
        $state = New-ReaderState
        (& $script:SetReader '192.0.2.11' $false $state 3>$null) | Should -Be 'identity'
        $state.ByNode['n1'].UserName | Should -Be 'administrator'
        $state.SourceByNode['n1'] | Should -Match 'provisioning\.simplified\.admin'
    }
    It '-Credential is never replaced' {
        $state = New-ReaderState 'parameter'
        { & $script:SetReader '192.0.2.11' $false $state } | Should -Throw '*Access is denied*'
        $state.ByNode.Count | Should -Be 0
    }
    It 'the transport of each node is built with that node''s credential' {
        $text = $script:Ast.Extent.Text
        $text | Should -Match '\$nodeCredential = \$\(if \(\$credentialByNode\.ContainsKey\(\$s\.Name\)\)'
        $text | Should -Match '\$nodeTransports\[\$s\.Name\] = New-AzlWinRmTransport -Address @\{ \$s\.Name = \$addressByNode\[\$s\.Name\] \} -Credential \$nodeCredential'
    }
}
