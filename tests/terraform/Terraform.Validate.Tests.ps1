#Requires -Version 7.0
#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }
# Offline checks of every Terraform module and root under src/terraform: terraform fmt -check, terraform init -backend=false and terraform validate,
# plus the sign-in rules (OpenID Connect or the Azure CLI session, never a client secret) and a README for each module.
# Nothing here signs in to Azure or runs plan or apply. init downloads the providers from the public registry and needs no login.
# The tests are skipped, with a message, when the terraform binary is not on the PATH.

BeforeDiscovery {
    $script:TfRoot = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..', 'src', 'terraform'))
    $script:HasTerraform = $null -ne (Get-Command terraform -ErrorAction SilentlyContinue)
    $skipDir = '[\\/]\.terraform[\\/]'
    $script:Dirs = @(Get-ChildItem -LiteralPath $script:TfRoot -Recurse -File -Filter *.tf |
            Where-Object { $_.FullName -notmatch $skipDir } |
            ForEach-Object { $_.DirectoryName } | Sort-Object -Unique |
            ForEach-Object {
                $rel = [IO.Path]::GetRelativePath($script:TfRoot, $_).Replace('\', '/')
                # A module that declares configuration_aliases cannot be validated alone (its aliased provider comes from the caller): the root that calls it is validated instead.
                $aliased = [bool](Select-String -Path (Join-Path $_ '*.tf') -Pattern 'configuration_aliases' -Quiet)
                @{ Rel = $rel; Path = $_; Kind = $(if ($rel -like 'modules/*') { 'module' } elseif ($rel -like 'environments/*') { 'root' } else { 'backend' }); Aliased = $aliased }
            })
    $script:Modules = @($script:Dirs | Where-Object Kind -EQ 'module')
}

Describe 'Terraform layout' {
    It 'finds the modules and the roots' {
        $root = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..', 'src', 'terraform'))
        @(Get-ChildItem -LiteralPath (Join-Path $root 'modules') -Directory).Count | Should -BeGreaterThan 0
        @(Get-ChildItem -LiteralPath (Join-Path $root 'environments') -Directory).Count | Should -BeGreaterThan 0
    }
    It 'module <Rel> has a README.md' -ForEach $script:Modules {
        Join-Path $Path 'README.md' | Should -Exist
    }
    It 'module <Rel> declares its provider requirements' -ForEach $script:Modules {
        (Get-ChildItem -LiteralPath $Path -Filter *.tf | Get-Content -Raw) -join "`n" | Should -Match 'required_providers'
    }
}

Describe 'Terraform sign-in rules (no client secret, OpenID Connect)' {
    BeforeAll {
        $skipDir = '[\\/]\.terraform[\\/]'
        $root = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..', 'src', 'terraform'))
        $script:Files = @(Get-ChildItem -LiteralPath $root -Recurse -File -Include *.tf, *.tfvars.example, *.hcl.example | Where-Object { $_.FullName -notmatch $skipDir })
        # Code only: strip comment lines, so a comment that says "no client secret" is not a hit.
        $script:Code = @{}
        foreach ($f in $script:Files) { $script:Code[$f.FullName] = ((Get-Content -LiteralPath $f.FullName) | Where-Object { $_ -notmatch '^\s*(#|//)' }) -join "`n" }
    }
    It 'no file sets a client secret, a service principal password, a storage key or a SAS token' {
        $pattern = '(?im)^\s*(client_secret|client_certificate_password|access_key|sas_token)\s*=|azuread_application_password|azuread_service_principal_password|azuread_application_certificate|\bARM_CLIENT_SECRET\b|\bARM_ACCESS_KEY\b'
        $hits = foreach ($f in $script:Files) { if ($script:Code[$f.FullName] -match $pattern) { $f.FullName } }
        $hits | Should -BeNullOrEmpty
    }
    It 'every azurerm and azuread provider block sets use_oidc = true' {
        $bad = foreach ($f in $script:Files | Where-Object Extension -EQ '.tf') {
            foreach ($m in [regex]::Matches($script:Code[$f.FullName], '(?ms)^provider\s+"(azurerm|azuread)"\s*\{(?<body>.*?)^\}')) {
                if ($m.Groups['body'].Value -notmatch '(?m)^\s*use_oidc\s*=\s*true') { "$($f.Name): provider $($m.Groups[1].Value)" }
            }
        }
        $bad | Should -BeNullOrEmpty
    }
    It 'every azurerm backend block signs in by Entra ID (use_azuread_auth and use_oidc)' {
        $bad = foreach ($f in $script:Files | Where-Object Extension -EQ '.tf') {
            foreach ($m in [regex]::Matches($script:Code[$f.FullName], '(?ms)backend\s+"azurerm"\s*\{(?<body>.*?)^  \}')) {
                if ($m.Groups['body'].Value -notmatch 'use_azuread_auth\s*=\s*true' -or $m.Groups['body'].Value -notmatch 'use_oidc\s*=\s*true') { $f.Name }
            }
        }
        $bad | Should -BeNullOrEmpty
    }
}

Describe 'Terraform format and validate' -Skip:(-not $script:HasTerraform) {
    BeforeAll {
        $root = [IO.Path]::GetFullPath([IO.Path]::Combine($PSScriptRoot, '..', '..', 'src', 'terraform'))
        # Work in a copy: init writes .terraform and the lock file, which must not land in the repository.
        $script:Source = $root
        $script:Work = Join-Path $TestDrive 'terraform'
        New-Item -ItemType Directory -Path $script:Work | Out-Null
        foreach ($item in Get-ChildItem -LiteralPath $root -Force) {
            if ($item.Name -eq '.terraform') { continue }
            Copy-Item -LiteralPath $item.FullName -Destination $script:Work -Recurse -Force
        }
        Get-ChildItem -LiteralPath $script:Work -Recurse -Force -Directory -Filter .terraform | Remove-Item -Recurse -Force
        Get-ChildItem -LiteralPath $script:Work -Recurse -Force -File -Filter .terraform.lock.hcl | Remove-Item -Force
        # One provider cache for all directories, so each provider is downloaded once.
        $cache = Join-Path ([IO.Path]::GetTempPath()) 'azl-toolkit-tf-plugin-cache'
        New-Item -ItemType Directory -Path $cache -Force | Out-Null
        $env:TF_PLUGIN_CACHE_DIR = $cache
        $env:TF_IN_AUTOMATION = '1'
        $env:TF_INPUT = '0'
        function script:Invoke-Tf([string]$Dir, [string[]]$Arguments) {
            Push-Location -LiteralPath $Dir
            try { $out = & terraform @Arguments -no-color 2>&1 | Out-String; [pscustomobject]@{ Code = $LASTEXITCODE; Output = $out } }
            finally { Pop-Location }
        }
    }
    It 'terraform fmt -check -recursive finds nothing to format' {
        $r = Invoke-Tf $script:Work @('fmt', '-check', '-recursive', '-diff')
        $r.Code | Should -Be 0 -Because $r.Output
    }
    It 'validates <Rel> (<Kind>)' -ForEach @($script:Dirs | Where-Object { -not $_.Aliased }) {
        $dir = Join-Path $script:Work $Rel
        $init = Invoke-Tf $dir @('init', '-backend=false')
        $init.Code | Should -Be 0 -Because $init.Output
        $v = Invoke-Tf $dir @('validate')
        $v.Code | Should -Be 0 -Because $v.Output
    }
    It 'module <Rel> declares provider aliases: it is validated through the root that calls it' -ForEach @($script:Dirs | Where-Object { $_.Aliased }) {
        $name = Split-Path $Rel -Leaf
        $callers = @(Get-ChildItem -LiteralPath (Join-Path $script:Source 'environments') -Recurse -Filter *.tf | Where-Object { $_.FullName -notmatch '[\\/]\.terraform[\\/]' } | Select-String -Pattern "modules/$name" -SimpleMatch)
        $callers.Count | Should -BeGreaterThan 0 -Because "no root calls modules/$name "
    }
}
