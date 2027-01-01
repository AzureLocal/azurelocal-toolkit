#Requires -Version 7.0

BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../../scripts/common/node-configuration/AzlNodeTransport.psm1') -Force
}

Describe 'A node session with a local account' {
    It 'gives the account <Given> to WinRM as <Used>' -ForEach @(
        @{ Given = 'administrator'; Used = '.\administrator' }
        @{ Given = '.\administrator'; Used = '.\administrator' }
        @{ Given = 'node-01\administrator'; Used = 'node-01\administrator' }
        @{ Given = 'lcm@contoso.example'; Used = 'lcm@contoso.example' }
    ) {
        InModuleScope AzlNodeTransport -Parameters @{ Given = $Given; Used = $Used } {
            $credential = [pscredential]::new($Given, [securestring]::new())
            (ConvertTo-AzlWinRmCredential -Credential $credential).UserName | Should -BeExactly $Used
        }
    }

    It 'opens the session with the qualified name' {
        InModuleScope AzlNodeTransport {
            Mock New-PSSession { throw "signed in as $($Credential.UserName)" }
            $state = @{ Addresses = @{ n1 = '192.0.2.10' }; Sessions = @{}; Credential = [pscredential]::new('administrator', [securestring]::new()); Authentication = 'Negotiate'; Ssl = $false; Port = 5985; SkipCertificateCheck = $false }
            { Get-AzlWinRmSession -State $state -Node n1 } | Should -Throw '*signed in as .\administrator*'
        }
    }
}
