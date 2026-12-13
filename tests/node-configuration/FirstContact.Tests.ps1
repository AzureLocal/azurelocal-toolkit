#Requires -Version 7.0
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
# First contact on a fresh node (#194): identity.local_admin does not exist until the LocalAdmin step has run, so the precondition of the ISO path tries the
# built-in Administrator with the same password when the configured account is refused. The transport, the node script and the port are all mocked: no network,
# no Azure, no node.
# Run: Import-Module Pester -RequiredVersion 5.9.1; Invoke-Pester ./tests/node-configuration/FirstContact.Tests.ps1
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseDeclaredVarsMoreThanAssignments', '', Justification = 'Pester scopes.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSAvoidUsingConvertToSecureStringWithPlainText', '', Justification = 'A fake password for a test.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSUseShouldProcessForStateChangingFunctions', '', Justification = 'Test helpers build in-memory fakes.')]
[Diagnostics.CodeAnalysis.SuppressMessageAttribute('PSReviewUnusedParameter', '', Justification = 'Mocks keep the signature of the real functions.')]
param()

BeforeAll {
    $repo = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..'))
    Import-Module (Join-Path (Join-Path (Join-Path (Join-Path $repo 'scripts') 'common') 'node-configuration') 'AzlOsConfigurationRun.psm1') -Force
    $script:Refused = 'Connecting to remote server 192.0.2.11 failed with the following error message : Access is denied.'
    function New-Case([string]$Source = 'vault (kv://example/secret)', [string]$User = 'azladmin') {
        $secure = ConvertTo-SecureString -String 'not-a-real-password' -AsPlainText -Force
        $context = [pscustomobject]@{ CredentialInfo = [pscustomobject]@{ Credential = [pscredential]::new($User, $secure); Source = $Source; Error = '' }; Remoting = $null }
        $record = [ordered]@{ name = 'n1'; address = '192.0.2.11'; useSsl = $false; warnings = @() }
        [pscustomobject]@{ Context = $context; Record = $record }
    }
    $global:AzlFc = @{ Users = [System.Collections.Generic.List[string]]::new(); Accept = @('Administrator') }
}

Describe 'First contact: the configured local administrator does not exist yet (#194)' {
    BeforeEach {
        $global:AzlFc = @{ Users = [System.Collections.Generic.List[string]]::new(); Accept = @('Administrator'); Refused = $script:Refused }
        Mock -ModuleName AzlOsConfigurationRun Test-AzlWinRmPort { $true }
        Mock -ModuleName AzlOsConfigurationRun New-AzlWinRmTransport { [pscustomobject]@{ User = $Credential.UserName } }
        Mock -ModuleName AzlOsConfigurationRun Invoke-AzlNodeScript {
            $global:AzlFc.Users.Add($Transport.User)
            if ($Transport.User -notin $global:AzlFc.Accept) { throw $global:AzlFc.Refused }
            [pscustomobject]@{ caption = 'Microsoft Azure Stack HCI'; build = 26100 }
        }
    }
    AfterAll { Remove-Variable -Name AzlFc -Scope Global -ErrorAction SilentlyContinue }

    It 'a refused configured account is retried once with the built-in Administrator and the same password; the run goes on with it, and says so' {
        $c = New-Case
        $r = Test-AzlIsoPrecondition -Context $c.Context -Record $c.Record
        @($r.Problems) | Should -BeNullOrEmpty
        @($global:AzlFc.Users) | Should -Be @('azladmin', 'Administrator')
        $c.Context.CredentialInfo.Credential.UserName | Should -Be 'Administrator'
        $c.Context.CredentialInfo.Source | Should -Match 'built-in Administrator'
        $c.Context.CredentialInfo.Credential.GetNetworkCredential().Password | Should -Be 'not-a-real-password'
        ($c.Record.warnings -join ' ') | Should -Match "first contact.*'azladmin' was refused"
    }
    It 'the configured account that works is used as it is: one attempt, no fallback' {
        $global:AzlFc.Accept = @('azladmin')
        $c = New-Case
        $r = Test-AzlIsoPrecondition -Context $c.Context -Record $c.Record
        @($r.Problems) | Should -BeNullOrEmpty
        @($global:AzlFc.Users) | Should -Be @('azladmin')
        $c.Context.CredentialInfo.Credential.UserName | Should -Be 'azladmin'
        @($c.Record.warnings) | Should -BeNullOrEmpty
    }
    It 'a credential the operator passed (-Credential) is never replaced: its refusal is reported as it is' {
        $c = New-Case -Source 'parameter'
        $r = Test-AzlIsoPrecondition -Context $c.Context -Record $c.Record
        @($global:AzlFc.Users) | Should -Be @('azladmin')
        ($r.Problems -join ' ') | Should -Match "'azladmin' was refused"
    }
    It 'both refused: the problem names the configured account and the first refusal' {
        $global:AzlFc.Accept = @()
        $c = New-Case
        $r = Test-AzlIsoPrecondition -Context $c.Context -Record $c.Record
        @($global:AzlFc.Users) | Should -Be @('azladmin', 'Administrator')
        ($r.Problems -join ' ') | Should -Match "'azladmin' was refused"
        $c.Context.CredentialInfo.Credential.UserName | Should -Be 'azladmin'
    }
    It 'an error that is not a refusal (a timeout) does not try another account' {
        $global:AzlFc.Refused = 'The WinRM client timed out waiting for the node.'
        $c = New-Case
        $r = Test-AzlIsoPrecondition -Context $c.Context -Record $c.Record
        @($global:AzlFc.Users) | Should -Be @('azladmin')
        ($r.Problems -join ' ') | Should -Match "can't run a command"
    }
}
