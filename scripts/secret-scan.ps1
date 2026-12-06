<#
.SYNOPSIS
  Checks that no password or secret value is stored anywhere: in the repository, or in the deployed app's settings.

.DESCRIPTION
  1. Searches every file tracked by git for password and key patterns.
  2. If a deployment exists (.deploy-state.json), reads the app's full configuration with `az containerapp show`
     and searches it for the same patterns.
  3. Reads the real Key Vault secret value (into memory only, never printed) and checks it appears neither in
     the repository nor in the app configuration. The app should hold a Key Vault reference, not the value.

  Prints "no matches" and exits 0 when clean.
#>
$ErrorActionPreference = 'Continue'
$root = Split-Path -Parent $PSScriptRoot
$patterns = @(
    '(?i)password\s*=\s*[^;"\s]+',
    '(?i)pwd\s*=\s*[^;"\s]+',
    '(?i)AccountKey\s*=',
    '(?i)SharedAccessKey\s*=',
    '(?i)client_secret',
    '(?i)"adminUserEnabled"\s*:\s*true'
)
$findings = New-Object System.Collections.Generic.List[string]

function Search-Text([string]$Label, [string]$Text) {
    foreach ($pattern in $patterns) {
        foreach ($m in [regex]::Matches($Text, $pattern)) { $findings.Add("${Label}: matches $pattern") }
    }
}

Push-Location $root
try {
    $files = git ls-files
    foreach ($file in $files) {
        if ($file -eq 'scripts/secret-scan.ps1') { continue }   # this file contains the patterns themselves
        Search-Text $file ([System.IO.File]::ReadAllText((Join-Path $root $file)))
    }
    Write-Host "repository: scanned $(@($files).Count) tracked files"

    $stateFile = Join-Path $root '.deploy-state.json'
    if (Test-Path $stateFile) {
        $state = Get-Content $stateFile -Raw | ConvertFrom-Json
        $appJson = (& az containerapp show -n $state.app -g $state.resourceGroup -o json 2>$null) -join "`n"
        $acrJson = (& az acr show -n $state.registry -o json 2>$null) -join "`n"
        Search-Text 'az containerapp show' $appJson
        Search-Text 'az acr show' $acrJson
        Write-Host "deployment: scanned az containerapp show ($($appJson.Length) chars) and az acr show"

        $secret = (& az keyvault secret show --vault-name $state.keyVault -n demo-secret --query value -o tsv 2>$null)
        if ($secret) {
            if ($appJson.Contains($secret)) { $findings.Add('az containerapp show: contains the Key Vault secret value') }
            foreach ($file in $files) {
                if ([System.IO.File]::ReadAllText((Join-Path $root $file)).Contains($secret)) { $findings.Add("${file}: contains the Key Vault secret value") }
            }
            Write-Host 'secret value: compared against the app configuration and the repository (value not printed)'
            $secret = $null
        }
    } else {
        Write-Host 'deployment: none (.deploy-state.json not found); repository only'
    }
} finally { Pop-Location }

if ($findings.Count -eq 0) {
    Write-Host 'no matches' -ForegroundColor Green
    exit 0
}
$findings | ForEach-Object { Write-Host $_ -ForegroundColor Red }
exit 1
