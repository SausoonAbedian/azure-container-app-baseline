<#
.SYNOPSIS
  Deletes everything deploy.ps1 created, so nothing keeps costing money.

.DESCRIPTION
  Reads .deploy-state.json, refuses any resource group without the rg-azbaseline- prefix and both tags,
  shows what it will delete and asks for confirmation (-Force skips the question). Then it permanently deletes
  the Log Analytics workspace, deletes the resource group, purges the soft-deleted Key Vault so its name is free,
  and deletes the azure-baseline-budget budget only if this deployment created it (-KeepBudget keeps it).

  Safe to run after a deploy that failed halfway: missing resources are skipped.
#>
[CmdletBinding()]
param(
    [switch]$Force,
    [switch]$KeepBudget
)

# Continue, with explicit exit-code checks: az writes warnings to stderr, which Windows PowerShell 5.1 treats as errors.
$ErrorActionPreference = 'Continue'
$stateFile = Join-Path $PSScriptRoot '.deploy-state.json'
if (-not (Test-Path $stateFile)) { Write-Host 'No .deploy-state.json: nothing to tear down.'; return }
$state = Get-Content $stateFile -Raw | ConvertFrom-Json
$rg = $state.resourceGroup
$started = Get-Date

function Step([string]$Text) { Write-Host ("[{0:mm\:ss}] {1}" -f ((Get-Date) - $started), $Text) -ForegroundColor Cyan }

if ($rg -notlike 'rg-azbaseline-*') { throw "Refusing: '$rg' does not start with rg-azbaseline-." }

$groupExists = (& az group exists -n $rg) -eq 'true'
if ($groupExists) {
    $tags = & az group show -n $rg --query tags -o json | ConvertFrom-Json
    if ($tags.'created-by' -ne 'azure-container-app-baseline' -or $tags.'deploy-id' -ne $state.suffix) {
        throw "Refusing: $rg does not carry the tags created-by=azure-container-app-baseline and deploy-id=$($state.suffix)."
    }
    Write-Host "Resource group: $rg"
    Write-Host "Tags:           created-by=$($tags.'created-by'), deploy-id=$($tags.'deploy-id')"
    Write-Host 'Resources:'
    & az resource list -g $rg --query "[].{type:type, name:name}" -o table
    if (-not $Force) {
        $answer = Read-Host "Delete $rg and everything in it? Type the group name to confirm"
        if ($answer -ne $rg) { Write-Host 'Not confirmed; nothing deleted.'; return }
    }

    # A workspace deleted with its group stays soft-deleted for 14 days; force-delete it first so nothing lingers.
    if ((& az monitor log-analytics workspace list -g $rg --query "[?name=='$($state.workspace)'] | length(@)" -o tsv) -eq '1') {
        Step "Permanently deleting Log Analytics workspace $($state.workspace)"
        & az monitor log-analytics workspace delete -g $rg -n $state.workspace --force --yes -o none
    }

    Step "Deleting resource group $rg (takes a few minutes)"
    & az group delete -n $rg --yes
    if ($LASTEXITCODE -ne 0) { throw "Deleting $rg failed; run teardown.ps1 again." }
} else {
    Step "Resource group $rg does not exist (already deleted, or the deploy stopped before creating it)"
}

# A deleted Key Vault is held for 90 days unless purged, and the name cannot be reused until then.
$deleted = & az keyvault list-deleted --query "[?name=='$($state.keyVault)'].name" -o tsv
if ($deleted) {
    Step "Purging soft-deleted Key Vault $($state.keyVault)"
    & az keyvault purge -n $state.keyVault -l $state.location
    if ($LASTEXITCODE -ne 0) { throw 'Purging the Key Vault failed; its name stays reserved for 90 days.' }
}
if (-not (& az keyvault list-deleted --query "[?name=='$($state.keyVault)'].name" -o tsv)) {
    Write-Host "vault name free: $($state.keyVault)"
}

if ($state.budgetCreated -and -not $KeepBudget) {
    Step "Deleting budget $($state.budgetName) (created by this deployment)"
    $url = "https://management.azure.com/subscriptions/$($state.subscription)/providers/Microsoft.Consumption/budgets/$($state.budgetName)?api-version=2023-05-01"
    & az rest --method delete --url $url -o none
} elseif ($state.budgetCreated) {
    Write-Host "Keeping budget $($state.budgetName) (-KeepBudget)"
} else {
    Write-Host "Budget $($state.budgetName) was not created by this deployment; left as it is"
}

if ((& az group exists -n $rg) -eq 'true') { throw "$rg still exists." }
Write-Host "az group exists -n $rg -> false"

$archive = Join-Path $PSScriptRoot ".deploy-state.$($state.suffix).torn-down.json"
Move-Item $stateFile $archive -Force
Write-Host ("Teardown finished in {0:N1} minutes. Check Cost Management tomorrow: its data lags by hours." -f ((Get-Date) - $started).TotalMinutes) -ForegroundColor Green
