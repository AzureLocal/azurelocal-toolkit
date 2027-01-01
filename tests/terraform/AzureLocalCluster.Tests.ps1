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

    It 'uses the module of the toolkit for the cluster, and pins the AVM module of the logical networks' {
        $script:Main | Should -Match 'source\s*=\s*"\.\./\.\./modules/azure-local-cluster"'
        $script:Main | Should -Match '(?s)module\s+"[^"]+"\s*\{[^}]*\bsource\s*=\s*"Azure/avm-res-azurestackhci-logicalnetwork/azurerm"[^}]*\bversion\s*=\s*"2\.0\.0"'
    }

    It 'registers no resource provider on its own: the checks before the apply require the ones Azure Local needs' {
        $script:Providers | Should -Match '(?m)^\s*resource_provider_registrations\s*=\s*"none"'
    }

    It 'pins azuread only in providers.tf' {
        $script:Providers | Should -Match '(?s)\bazuread\s*=\s*\{[^}]*\bversion\s*=\s*"~> 2\.50\.0"'
        foreach ($file in $script:TfFiles | Where-Object Name -NE 'providers.tf') {
            $text = Get-Content -LiteralPath $file.FullName -Raw
            $text | Should -Not -Match '(?m)^[ \t]*azuread[ \t]*=\s*\{' -Because "$($file.Name) must not declare an azuread constraint"
        }
    }

    It 'takes passwords from Key Vault and has no service principal secret' {
        $script:Main | Should -Match 'data\s+"azurerm_key_vault_secret"\s+"[^"]+"\s*\{'
        $script:Main | Should -Match '(?m)^[ \t]*deployment_user_password[ \t]*=[ \t]*data\.azurerm_key_vault_secret\.'
        $script:Main | Should -Match '(?m)^[ \t]*local_admin_password[ \t]*=[ \t]*data\.azurerm_key_vault_secret\.'

        $allTf = ($script:TfFiles | ForEach-Object {
                Get-Content -LiteralPath $_.FullName -Raw
            }) -join "`n"
        $allTf | Should -Not -Match 'service_principal_secret'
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

Describe 'azure-local-cluster module: files and rules' {
    BeforeAll {
        $script:Module = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..', 'src', 'terraform', 'modules', 'azure-local-cluster'))
        $script:ModuleFiles = @(Get-ChildItem -LiteralPath $script:Module -File -Filter '*.tf')
        $script:ModuleText = ($script:ModuleFiles | ForEach-Object { Get-Content -LiteralPath $_.FullName -Raw }) -join "`n"
    }

    It 'names its source and keeps the licence of the module it is made from' {
        foreach ($file in $script:ModuleFiles) { Get-Content -LiteralPath $file.FullName -Raw | Should -Match 'avm-res-azurestackhci-cluster/azurerm 2\.0\.2' -Because $file.Name }
        Get-Content -LiteralPath (Join-Path $script:Module 'LICENSE') -Raw | Should -Match 'MIT License'
    }

    It 'has no default: every value comes from the root' {
        Get-Content -LiteralPath (Join-Path $script:Module 'variables.tf') -Raw | Should -Not -Match '(?m)^\s*default\s*='
    }

    It 'uses the API version of the ARM route for the cluster, the deployment and the edge devices' {
        $catalog = Get-Content -LiteralPath ([IO.Path]::Combine($PSScriptRoot, '..', '..', 'config', 'azure', 'arm-templates', 'template-parameters.json')) -Raw | ConvertFrom-Json -AsHashtable
        $expected = $catalog.templates['create-cluster'].deploymentSettingsApiVersion
        $found = @([regex]::Matches($script:ModuleText, 'Microsoft\.AzureStackHCI/[A-Za-z/]+@(?<v>[^"]+)"') | ForEach-Object { $_.Groups['v'].Value } | Sort-Object -Unique)
        $found | Should -Be @($expected)
    }

    It 'carries no secret of its own' {
        $script:ModuleText | Should -Not -Match 'client_secret|service_principal_secret'
    }
}

Describe 'azure-local-cluster: terraform test' -Skip:(-not $script:HasTerraform) {
    BeforeAll {
        # The root reads the module at ../../modules, so the copy keeps the folders of src/terraform.
        $script:Work = Join-Path $TestDrive 'terraform'
        foreach ($folder in 'environments', 'modules') {
            $source = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..', 'src', 'terraform', $folder, 'azure-local-cluster'))
            $target = [IO.Path]::Combine($script:Work, $folder, 'azure-local-cluster')
            New-Item -ItemType Directory -Path $target | Out-Null
            Get-ChildItem -LiteralPath $source -Force | Where-Object Name -NotIn '.terraform', '.terraform.lock.hcl' | Copy-Item -Destination $target -Recurse -Force
        }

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

    It 'initializes the copied <Folder> and passes its <Runs> runs' -ForEach @(
        @{ Folder = 'environments'; Runs = 12 }
        @{ Folder = 'modules'; Runs = 7 }
    ) {
        $dir = [IO.Path]::Combine($script:Work, $Folder, 'azure-local-cluster')
        $init = Invoke-Tf $dir @('init', '-backend=false')
        $init.Code | Should -Be 0 -Because $init.Output

        $test = Invoke-Tf $dir @('test')
        $test.Code | Should -Be 0 -Because $test.Output
        $test.Output | Should -Match "$Runs passed, 0 failed"
    }
}
