#Requires -Version 7.0
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

# Offline checks of the azure-local-cluster Terraform root. Nothing here signs in
# to Azure or runs plan or apply. Terraform init downloads public providers and
# modules; terraform test uses mocked providers.
BeforeDiscovery {
    $script:HasTerraform = $null -ne (Get-Command terraform -ErrorAction SilentlyContinue)
    if (-not $script:HasTerraform) {
        Write-Warning 'terraform is not on the PATH; skipping azure-local-cluster terraform test.'
    }
}

Describe 'azure-local-cluster root: files and rules' {
    BeforeAll {
        $script:Root = [IO.Path]::GetFullPath(
            [IO.Path]::Combine($PSScriptRoot, '..', '..', 'src', 'terraform', 'environments', 'azure-local-cluster')
        )
        $script:TfFiles = @(Get-ChildItem -LiteralPath $script:Root -File -Filter '*.tf')
        $script:Main = Get-Content -LiteralPath (Join-Path $script:Root 'main.tf') -Raw
        $script:Providers = Get-Content -LiteralPath (Join-Path $script:Root 'providers.tf') -Raw
        $script:Variables = Get-Content -LiteralPath (Join-Path $script:Root 'variables.tf') -Raw
    }

    It 'contains the required root files and Terraform test' {
        foreach ($relativePath in @(
                'providers.tf'
                'backend.tf'
                'variables.tf'
                'main.tf'
                'outputs.tf'
                'README.md'
                'terraform.tfvars.example'
                'backend.hcl.example'
                'tests/cluster.tftest.hcl'
            )) {
            (Test-Path -LiteralPath (Join-Path $script:Root $relativePath) -PathType Leaf) |
                Should -BeTrue -Because "$relativePath must exist"
        }
    }

    It 'puts an Azure Local Learn citation in the header comment of every root .tf file' {
        $script:TfFiles | Should -Not -BeNullOrEmpty
        foreach ($file in $script:TfFiles) {
            $text = Get-Content -LiteralPath $file.FullName -Raw
            $header = [regex]::Match(
                $text,
                '(?s)\A\s*(?:(?:#|//)[^\r\n]*(?:\r?\n|$)|/\*.*?\*/\s*)+'
            )
            $header.Success | Should -BeTrue -Because "$($file.Name) needs a header comment"
            $header.Value | Should -Match 'https://learn\.microsoft\.com/azure/azure-local/'
        }
    }

    It 'pins both AVM modules to their exact versions' {
        $script:Main | Should -Match '(?s)module\s+"[^"]+"\s*\{[^}]*\bsource\s*=\s*"Azure/avm-res-azurestackhci-cluster/azurerm"[^}]*\bversion\s*=\s*"2\.0\.2"'
        $script:Main | Should -Match '(?s)module\s+"[^"]+"\s*\{[^}]*\bsource\s*=\s*"Azure/avm-res-azurestackhci-logicalnetwork/azurerm"[^}]*\bversion\s*=\s*"2\.0\.0"'
    }

    It 'pins azuread only in providers.tf' {
        $script:Providers | Should -Match '(?s)\bazuread\s*=\s*\{[^}]*\bversion\s*=\s*"~> 2\.50\.0"'
        foreach ($file in $script:TfFiles | Where-Object Name -NE 'providers.tf') {
            $text = Get-Content -LiteralPath $file.FullName -Raw
            $text | Should -Not -Match '(?m)^[ \t]*azuread[ \t]*=\s*\{' -Because "$($file.Name) must not declare an azuread constraint"
        }
    }

    It 'takes passwords from Key Vault and leaves the service principal secret empty' {
        $script:Main | Should -Match 'data\s+"azurerm_key_vault_secret"\s+"[^"]+"\s*\{'
        $script:Main | Should -Match '(?m)^[ \t]*deployment_user_password[ \t]*=[ \t]*data\.azurerm_key_vault_secret\.'
        $script:Main | Should -Match '(?m)^[ \t]*local_admin_password[ \t]*=[ \t]*data\.azurerm_key_vault_secret\.'

        $allTf = ($script:TfFiles | ForEach-Object {
                Get-Content -LiteralPath $_.FullName -Raw
            }) -join "`n"
        $assignments = @([regex]::Matches(
                $allTf,
                '(?m)^[ \t]*service_principal_secret[ \t]*=[ \t]*(?<value>[^\r\n#]*)'
            ))
        $assignments.Count | Should -BeGreaterThan 0
        foreach ($assignment in $assignments) {
            $assignment.Groups['value'].Value.Trim() | Should -Be '""'
        }
        $allTf | Should -Not -Match '(?m)^[ \t]*client_secret[ \t]*='
    }

    It 'validates the identity and storage choice variables' {
        foreach ($name in @('identity_model', 'storage_architecture')) {
            $script:Variables | Should -Match "(?s)variable\s+`"$name`"\s*\{.*?\bvalidation\s*\{"
        }
    }

    It 'documents the local identity and SAN limits' {
        $readme = Get-Content -LiteralPath (Join-Path $script:Root 'README.md') -Raw
        $readme | Should -Match 'local_identity'
        $readme | Should -Match '\bsan\b'
    }
}

Describe 'azure-local-cluster root: terraform test' -Skip:(-not $script:HasTerraform) {
    BeforeAll {
        $root = [IO.Path]::GetFullPath(
            [IO.Path]::Combine($PSScriptRoot, '..', '..', 'src', 'terraform', 'environments', 'azure-local-cluster')
        )
        $script:Work = Join-Path $TestDrive 'azure-local-cluster'
        New-Item -ItemType Directory -Path $script:Work | Out-Null
        foreach ($item in Get-ChildItem -LiteralPath $root -Force) {
            if ($item.Name -in @('.terraform', '.terraform.lock.hcl')) { continue }
            Copy-Item -LiteralPath $item.FullName -Destination $script:Work -Recurse -Force
        }
        Get-ChildItem -LiteralPath $script:Work -Recurse -Force -Directory -Filter .terraform |
            Remove-Item -Recurse -Force
        Get-ChildItem -LiteralPath $script:Work -Recurse -Force -File -Filter .terraform.lock.hcl |
            Remove-Item -Force

        $cache = Join-Path ([IO.Path]::GetTempPath()) 'azl-toolkit-tf-plugin-cache'
        New-Item -ItemType Directory -Path $cache -Force | Out-Null
        $env:TF_PLUGIN_CACHE_DIR = $cache
        $env:TF_IN_AUTOMATION = '1'
        $env:TF_INPUT = '0'

        function script:Invoke-Tf([string]$Dir, [string[]]$Arguments) {
            Push-Location -LiteralPath $Dir
            try {
                $out = & terraform @Arguments -no-color 2>&1 | Out-String
                [pscustomobject]@{ Code = $LASTEXITCODE; Output = $out }
            }
            finally {
                Pop-Location
            }
        }
    }

    It 'initializes the copied root and passes all eight mocked-provider tests' {
        $init = Invoke-Tf $script:Work @('init', '-backend=false')
        $init.Code | Should -Be 0 -Because $init.Output

        $test = Invoke-Tf $script:Work @('test')
        $test.Code | Should -Be 0 -Because $test.Output
        $test.Output | Should -Match 'Success!'
        $test.Output | Should -Match '9 passed, 0 failed'
    }
}
