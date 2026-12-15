#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.9.1' }
#Requires -Version 7.0

BeforeAll {
    $RepoRoot = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..'))
    $InstallScript = [IO.Path]::Combine($RepoRoot, 'scripts', 'common', 'management-vm', 'Install-ManagementVmTools.ps1')
    $TestScript = [IO.Path]::Combine($RepoRoot, 'scripts', 'common', 'management-vm', 'Test-ManagementVmTools.ps1')

    function Get-WindowsFeature {}
    function Install-WindowsFeature {}

    . $InstallScript -ToolkitRepository 'https://example.com/org/toolkit.git' -ToolkitPath (Join-Path $TestDrive 'toolkit-dot')
    . $TestScript
}

Describe 'Install-ManagementVmTools.ps1 content' {
    BeforeAll {
        $installRaw = Get-Content $InstallScript -Raw
    }

    It 'starts with #Requires -Version 7.0' {
        (Get-Content $InstallScript)[0] | Should -Match '^#Requires\s+-Version\s+7\.0'
    }

    It 'contains Set-StrictMode -Version Latest and $ErrorActionPreference = Stop' {
        $installRaw | Should -Match 'Set-StrictMode\s+-Version\s+Latest'
        $installRaw | Should -Match '\$ErrorActionPreference\s*=\s*[''"]Stop[''"]'
    }

    It 'cites at least 8 distinct learn.microsoft.com URLs' {
        $urls = [regex]::Matches($installRaw, 'https://learn\.microsoft\.com/[^\s''")]+').Value | Sort-Object -Unique
        ($urls | Measure-Object).Count | Should -BeGreaterOrEqual 8
    }
}

Describe 'Script security scans' {
    BeforeAll {
        $installRaw = Get-Content $InstallScript -Raw
        $testRaw = Get-Content $TestScript -Raw
    }

    It 'does not contain secrets or password literals' {
        $pattern = '(?i)client[\s-]?secret|ARM_CLIENT_SECRET|password'
        ($installRaw -match $pattern) | Should -BeFalse
        ($testRaw -match $pattern) | Should -BeFalse
    }
}

Describe 'Test-ManagementVmTools.ps1 read-only scan' {
    BeforeAll {
        $testRaw = Get-Content $TestScript -Raw
    }

    It 'does not contain deployment or mutation commands' {
        $testRaw | Should -Not -Match '(?i)winget|Install-Module|Install-WindowsFeature|Install-Package|az login|Connect-AzAccount|Set-Content|Out-File|Remove-Item|New-Item|git clone|git fetch'
    }
}

Describe 'Install-ManagementVmTools functions' {
    BeforeAll {
        Mock Invoke-NativeCommand {}
        Mock Import-Module {}
    }

    Context 'Assert-ManagementVmHost' {
        It 'throws on a client OS' {
            Mock Get-CimInstance -ParameterFilter { $ClassName -eq 'Win32_OperatingSystem' } -MockWith { [pscustomobject]@{ ProductType = 1 } }
            { Assert-ManagementVmHost } | Should -Throw '*Windows Server*'
        }
    }

    Context 'Install-WingetPackage' {
        It 'throws when winget is not on PATH' {
            Mock Get-Command -ParameterFilter { $Name -eq 'winget' } -MockWith { $null }
            { Install-WingetPackage -PackageId 'Git.Git' -MinimumVersion '0.0.0' } | Should -Throw '*winget*'
        }

        It 'returns Present without calling winget when version is sufficient' {
            Mock Get-Command -ParameterFilter { $Name -eq 'winget' } -MockWith { [pscustomobject]@{ Name = 'winget' } }
            Mock Get-Command -ParameterFilter { $Name -eq 'git' } -MockWith { [pscustomobject]@{ Name = 'git' } }
            Mock Get-InstalledToolVersion -ParameterFilter { $Command -eq 'git' } -MockWith { [version]'2.45.0' }
            $result = Install-WingetPackage -PackageId 'Git.Git' -MinimumVersion '2.40.0'
            $result.Status | Should -Be 'Present'
            Should -Invoke Invoke-NativeCommand -ParameterFilter { $FilePath -eq 'winget' } -Times 0
        }
    }

    Context 'Install-AnsibleInWsl' {
        BeforeAll {
            $distro = 'Ubuntu'
            $pinnedCore = [version]$script:Pins.AnsibleCore
            $pinnedCollections = $script:Pins.AnsibleCollections
        }

        It 'returns Present when core and collections are at pinned versions' {
            Mock Get-WslAnsibleCoreVersion { $pinnedCore }
            Mock Get-WslAnsibleCollection { $pinnedCollections }
            $result = Install-AnsibleInWsl -Distribution $distro
            $result.Status | Should -Be 'Present'
        }

        It 'installs missing collections via ansible-galaxy' {
            Mock Get-WslAnsibleCoreVersion { $pinnedCore }
            Mock Get-WslAnsibleCollection { @{
                    'azure.azcollection' = $pinnedCollections['azure.azcollection']
                    'ansible.windows'    = $pinnedCollections['ansible.windows']
                } }
            Mock Invoke-WslCommand {}
            Install-AnsibleInWsl -Distribution $distro
            Should -Invoke Invoke-WslCommand -ParameterFilter {
                $Command -match 'ansible-galaxy' -and
                $Command -match 'microsoft\.ad' -and
                $Command -match $pinnedCollections['microsoft.ad'] -and
                $Command -match 'azure\.azcollection' -and
                $Command -match 'ansible\.windows'
            } -Times 1
        }
    }

    Context 'Sync-ToolkitRepository' {
        It 'throws when path exists without a .git folder' {
            $path = Join-Path $TestDrive 'toolkit'
            New-Item -ItemType Directory -Path $path -Force | Out-Null
            { Sync-ToolkitRepository -Repository 'https://example.com/toolkit.git' -Path $path } | Should -Throw
        }

        It 'returns Present with -WhatIf when .git exists' {
            $path = Join-Path $TestDrive 'toolkit-git'
            New-Item -ItemType Directory -Path (Join-Path $path '.git') -Force | Out-Null
            $result = Sync-ToolkitRepository -Repository 'https://example.com/toolkit.git' -Path $path -WhatIf
            $result.Status | Should -Be 'Present'
            Should -Invoke Invoke-NativeCommand -ParameterFilter { $FilePath -eq 'git' } -Times 0
        }

        It 'pulls with --ff-only when .git exists and -WhatIf is not used' {
            $path = Join-Path $TestDrive 'toolkit-pull'
            New-Item -ItemType Directory -Path (Join-Path $path '.git') -Force | Out-Null
            Sync-ToolkitRepository -Repository 'https://example.com/toolkit.git' -Path $path
            Should -Invoke Invoke-NativeCommand -ParameterFilter { $FilePath -eq 'git' -and $ArgumentList -contains 'pull' -and $ArgumentList -contains '--ff-only' } -Times 1
        }

        It 'clones when path does not exist' {
            $path = Join-Path $TestDrive 'toolkit-clone'
            $repo = 'https://example.com/toolkit.git'
            Sync-ToolkitRepository -Repository $repo -Path $path
            Should -Invoke Invoke-NativeCommand -ParameterFilter { $FilePath -eq 'git' -and $ArgumentList -contains 'clone' -and $ArgumentList -contains $repo } -Times 1
        }
    }

    Context 'Install-Rsat' {
        It 'returns Present for every RSAT feature when installed' {
            Mock Get-WindowsFeature -MockWith {
                [pscustomobject]@{ Name = $Name; Installed = $true }
            }
            $result = Install-Rsat
            $result | Should -HaveCount 3
            $result.Status | Should -Not -Contain 'Changed'
            $result.Status | Should -Contain 'Present'
        }
    }

    Context 'Install-WslDistribution' {
        It 'returns Present when distribution exists' {
            Mock Get-WslDistribution { @('Ubuntu', 'Debian') }
            $result = Install-WslDistribution -Distribution 'Ubuntu'
            $result.Status | Should -Be 'Present'
        }
    }
}

Describe 'Test-ManagementVmTool functions' {
    BeforeAll {
        Mock Get-WindowsFeature {}
    }

    Context 'ConvertTo-ToolVersion' {
        It 'extracts the first dotted version' {
            ConvertTo-ToolVersion -String 'Terraform v1.9.5' | Should -Be ([version]'1.9.5')
        }

        It 'throws when no dotted version is present' {
            { ConvertTo-ToolVersion -String 'no version here' } | Should -Throw
        }
    }

    Context 'Test-PowerShellVersion' {
        It 'returns Pass for the current 7.x session' {
            $result = Test-PowerShellVersion
            $result.Status | Should -Be 'Pass'
        }
    }

    Context 'Test-AzureCli' {
        It 'returns Pass for a current Azure CLI' {
            Mock Invoke-NativeQuery { '{ "azure-cli": "2.70.0" }' }
            $result = Test-AzureCli
            $result.Status | Should -Be 'Pass'
        }

        It 'returns Fail for an old Azure CLI' {
            Mock Invoke-NativeQuery { '{ "azure-cli": "2.10.0" }' }
            $result = Test-AzureCli
            $result.Status | Should -Be 'Fail'
        }

        It 'returns Missing and does not throw when az cannot be queried' {
            Mock Invoke-NativeQuery { throw 'not found' }
            { $script:result = Test-AzureCli } | Should -Not -Throw
            $script:result.Status | Should -Be 'Missing'
        }
    }

    Context 'Test-Terraform' {
        It 'returns Pass for a current Terraform' {
            Mock Invoke-NativeQuery { '{ "terraform_version": "1.9.5" }' }
            $result = Test-Terraform
            $result.Status | Should -Be 'Pass'
        }

        It 'returns Fail for an old Terraform' {
            Mock Invoke-NativeQuery { '{ "terraform_version": "1.4.0" }' }
            $result = Test-Terraform
            $result.Status | Should -Be 'Fail'
        }

        It 'returns Missing and does not throw when terraform cannot be queried' {
            Mock Invoke-NativeQuery { throw 'not found' }
            { $script:result = Test-Terraform } | Should -Not -Throw
            $script:result.Status | Should -Be 'Missing'
        }
    }

    Context 'Test-AnsibleCollection' {
        BeforeAll {
            $collectionOutput = @'
# /home/user/.ansible/collections/ansible_collections
Collection Version
azure.azcollection 4.3.0
microsoft.ad 1.12.1
ansible.windows 3.9.2
'@
        }

        It 'returns Pass for all pinned collections' {
            Mock Invoke-NativeQuery { $collectionOutput }
            $result = Test-AnsibleCollection
            $result | Should -HaveCount 3
            $result.Status | Should -Not -Contain 'Fail'
            $result.Status | Should -Not -Contain 'Missing'
            $result.Status | Should -Contain 'Pass'
        }

        It 'returns Fail for an out-of-date collection' {
            Mock Invoke-NativeQuery { $collectionOutput -replace '1\.12\.1', '1.12.0' }
            $result = Test-AnsibleCollection
            $result.Status | Should -Contain 'Fail'
        }

        It 'returns Missing for an absent collection' {
            Mock Invoke-NativeQuery { $collectionOutput -replace 'microsoft\.ad.*', '' }
            $result = Test-AnsibleCollection
            $result.Status | Should -Contain 'Missing'
        }
    }

    Context 'Test-WslDistribution' {
        It 'returns Pass when distribution is listed' {
            Mock Invoke-NativeQuery { "Ubuntu`0   " }
            $WslDistribution = 'Ubuntu'
            $result = Test-WslDistribution
            $result.Status | Should -Be 'Pass'
        }

        It 'returns Missing when distribution is not listed' {
            Mock Invoke-NativeQuery { "Debian`0   " }
            $WslDistribution = 'Ubuntu'
            $result = Test-WslDistribution
            $result.Status | Should -Be 'Missing'
        }
    }

    Context 'Test-ToolkitClone' {
        It 'skips when ToolkitPath is empty' {
            $ToolkitPath = ''
            $result = Test-ToolkitClone
            $result.Status | Should -Be 'Pass'
            $result.Found | Should -Be 'Skipped'
        }

        It 'fails when path exists without .git' {
            $ToolkitPath = Join-Path $TestDrive 'notoolkit'
            New-Item -ItemType Directory -Path $ToolkitPath -Force | Out-Null
            $result = Test-ToolkitClone
            $result.Status | Should -Be 'Fail'
        }

        It 'passes when path has .git' {
            $ToolkitPath = Join-Path $TestDrive 'toolkit-ok'
            New-Item -ItemType Directory -Path (Join-Path $ToolkitPath '.git') -Force | Out-Null
            $result = Test-ToolkitClone
            $result.Status | Should -Be 'Pass'
        }
    }

    Context 'Test-RsatFeature' {
        It 'returns Fail rows when features are not installed' {
            Mock Get-WindowsFeature -MockWith {
                [pscustomobject]@{ Name = $Name; Installed = $false }
            }
            $result = Test-RsatFeature
            $result | Should -HaveCount 3
            $result.Status | Should -Not -Contain 'Pass'
            $result.Status | Should -Contain 'Fail'
        }
    }

    Context 'Test-ManagementVmTool orchestrator' {
        BeforeAll {
            Mock Test-PowerShellVersion { [pscustomobject]@{ Check = 'PowerShell 7'; Status = 'Pass' } }
            Mock Test-AzureCli { [pscustomobject]@{ Check = 'Azure CLI'; Status = 'Pass' } }
            Mock Test-Bicep { [pscustomobject]@{ Check = 'Bicep CLI'; Status = 'Pass' } }
            Mock Test-Terraform { [pscustomobject]@{ Check = 'Terraform'; Status = 'Pass' } }
            Mock Test-AnsibleControlNode { [pscustomobject]@{ Check = 'Ansible control node (WSL)'; Status = 'Pass' } }
            Mock Test-AnsibleCollection { [pscustomobject]@{ Check = 'Ansible collection'; Status = 'Pass' } }
            Mock Test-AzPowerShellModule { [pscustomobject]@{ Check = 'PowerShell module'; Status = 'Pass' } }
            Mock Test-RsatFeature { [pscustomobject]@{ Check = 'RSAT feature'; Status = 'Pass' } }
            Mock Test-WslDistribution { [pscustomobject]@{ Check = 'WSL distribution'; Status = 'Pass' } }
            Mock Test-GitOnPath { [pscustomobject]@{ Check = 'Git on PATH'; Status = 'Pass' } }
            Mock Test-ToolkitClone { [pscustomobject]@{ Check = 'Toolkit clone'; Status = 'Pass' } }
        }

        It 'returns one row per check and calls each verifier once' {
            $result = Test-ManagementVmTool
            $result | Should -HaveCount 11
            Should -Invoke Test-PowerShellVersion -Times 1
            Should -Invoke Test-AzureCli -Times 1
            Should -Invoke Test-Bicep -Times 1
            Should -Invoke Test-Terraform -Times 1
            Should -Invoke Test-AnsibleControlNode -Times 1
            Should -Invoke Test-AnsibleCollection -Times 1
            Should -Invoke Test-AzPowerShellModule -Times 1
            Should -Invoke Test-RsatFeature -Times 1
            Should -Invoke Test-WslDistribution -Times 1
            Should -Invoke Test-GitOnPath -Times 1
            Should -Invoke Test-ToolkitClone -Times 1
        }
    }
}
