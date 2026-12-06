<#
.SYNOPSIS
  Deploys the vehicle service to Azure Container Apps with no stored passwords.

.DESCRIPTION
  Creates, in order: a $5 budget (if absent), a tagged resource group, a container registry (admin user off),
  the image (built in Azure with ACR Tasks), Log Analytics and Application Insights, a Container Apps
  environment, the app with a system-assigned managed identity (AcrPull on the registry), a Key Vault
  secret read through a Key Vault reference, and an Azure SQL free-offer database the identity signs in to.

  Everything that can scale to zero does: the app runs 0 replicas when idle and the database pauses.
  The registry is the only resource with a fixed daily cost. Run teardown.ps1 when you are done.

  Tested in Windows PowerShell 5.1; written to run in PowerShell 7 too (untested). Needs Azure CLI signed in as Owner of the subscription.
#>
[CmdletBinding()]
param(
    [string]$Location = 'swedencentral',
    [string]$BudgetEmailRole = 'Owner'
)

$ErrorActionPreference = 'Stop'
$root = $PSScriptRoot
$stateFile = Join-Path $root '.deploy-state.json'
$started = Get-Date

function Step([string]$Text) { Write-Host ("[{0:mm\:ss}] {1}" -f ((Get-Date) - $started), $Text) -ForegroundColor Cyan }

function AzCli {
    # Runs az and throws on failure, so a half-done deploy stops instead of carrying on.
    # stderr is captured separately: Windows PowerShell 5.1 would otherwise turn az warnings into errors.
    $ErrorActionPreference = 'Continue'
    $all = & az @args 2>&1
    $code = $LASTEXITCODE
    $errors = @($all | Where-Object { $_ -is [System.Management.Automation.ErrorRecord] } | ForEach-Object { $_.ToString() })
    $output = @($all | Where-Object { $_ -isnot [System.Management.Automation.ErrorRecord] })
    if ($code -ne 0) { throw "az $($args[0]) $($args[1]) failed: $($errors -join ' ')" }
    if ($output.Count -eq 1) { return $output[0] }
    return $output
}

function Test-AzCli {
    # Runs az and returns $true if it succeeded, without failing the script.
    $ErrorActionPreference = 'Continue'
    & az @args 2>&1 | Out-Null
    return ($LASTEXITCODE -eq 0)
}

function Save-State($State) { $State | ConvertTo-Json | Set-Content -Path $stateFile -Encoding UTF8 }

function Wait-Until([string]$What, [scriptblock]$Check, [int]$TimeoutMinutes = 20, [int]$DelaySeconds = 15) {
    $deadline = (Get-Date).AddMinutes($TimeoutMinutes)
    $attempt = 0
    while ($true) {
        $attempt++
        try { $result = & $Check } catch { $result = $null }
        if ($result) { Write-Host "  $What ready after $attempt attempt(s)"; return $result }
        if ((Get-Date) -gt $deadline) {
            throw "$What not ready after $TimeoutMinutes minutes. Run teardown.ps1, then deploy again once."
        }
        Write-Host "  waiting for $What (attempt $attempt)..."
        Start-Sleep -Seconds $DelaySeconds
    }
}

Add-Type -AssemblyName System.Net.Http
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$http = New-Object System.Net.Http.HttpClient
$http.Timeout = [TimeSpan]::FromSeconds(90)

function Invoke-Url([string]$Url) {
    try {
        $response = $http.GetAsync($Url).GetAwaiter().GetResult()
        if (-not $response.IsSuccessStatusCode) { return $null }
        return $response.Content.ReadAsStringAsync().GetAwaiter().GetResult()
    } catch { return $null }
}

if (Test-Path $stateFile) {
    throw ".deploy-state.json exists: a previous deployment may still be running. Run teardown.ps1 first."
}

# --- 0. Preconditions -------------------------------------------------------------------------------
Step 'Checking the signed-in account'
$account = AzCli account show -o json | ConvertFrom-Json
$subId = $account.id
$me = AzCli ad signed-in-user show -o json | ConvertFrom-Json
$roles = AzCli role assignment list --assignee $me.id --scope "/subscriptions/$subId" --include-inherited --query "[].roleDefinitionName" -o tsv
if (-not ($roles -contains 'Owner' -or ($roles -contains 'Contributor' -and $roles -contains 'User Access Administrator'))) {
    throw 'The signed-in account must be Owner (or Contributor plus User Access Administrator) to create role assignments.'
}
Write-Host "  subscription: $($account.name)"

foreach ($provider in 'Microsoft.App', 'Microsoft.ContainerRegistry', 'Microsoft.KeyVault', 'Microsoft.Sql',
                       'Microsoft.OperationalInsights', 'Microsoft.Insights') {
    if ((AzCli provider show -n $provider --query registrationState -o tsv) -ne 'Registered') {
        Step "Registering resource provider $provider"
        AzCli provider register -n $provider --wait | Out-Null
    }
}

# --- 1. Budget first: a spend alert before any resource exists ---------------------------------------
$budgetName = 'azure-baseline-budget'
$budgetUrl = "https://management.azure.com/subscriptions/$subId/providers/Microsoft.Consumption/budgets/${budgetName}?api-version=2023-05-01"
$budgetCreated = $false
if (Test-AzCli rest --method get --url $budgetUrl -o none) {
    Step "Budget $budgetName already exists; leaving it as it is"
} else {
    Step "Creating budget $budgetName (`$5 a month, alerts the subscription $BudgetEmailRole role)"
    $monthStart = (Get-Date -Day 1).ToString('yyyy-MM-01')
    $body = @{
        properties = @{
            category   = 'Cost'
            amount     = 5
            timeGrain  = 'Monthly'
            timePeriod = @{ startDate = "${monthStart}T00:00:00Z" }
            notifications = @{
                actual80 = @{ enabled = $true; operator = 'GreaterThan'; threshold = 80; thresholdType = 'Actual'; contactRoles = @($BudgetEmailRole) }
                forecast100 = @{ enabled = $true; operator = 'GreaterThan'; threshold = 100; thresholdType = 'Forecasted'; contactRoles = @($BudgetEmailRole) }
            }
        }
    } | ConvertTo-Json -Depth 6
    $bodyFile = [System.IO.Path]::GetTempFileName()
    [System.IO.File]::WriteAllText($bodyFile, $body)
    AzCli rest --method put --url $budgetUrl --body "@$bodyFile" -o none
    Remove-Item $bodyFile
    $budgetCreated = $true
}

# --- 2. Names and resource group ---------------------------------------------------------------------
$suffix = -join ((97..122) + (48..57) | Get-Random -Count 5 | ForEach-Object { [char]$_ })
$state = [ordered]@{
    suffix        = $suffix
    location      = $Location
    subscription  = $subId
    resourceGroup = "rg-azbaseline-$suffix"
    registry      = "acrazbaseline$suffix"
    workspace     = "log-azbaseline-$suffix"
    appInsights   = "appi-azbaseline-$suffix"
    environment   = "cae-azbaseline-$suffix"
    app           = "ca-vehicle-$suffix"
    keyVault      = "kv-azbaseline-$suffix"
    sqlServer     = "sql-azbaseline-$suffix"
    database      = 'vehicledb'
    budgetName    = $budgetName
    budgetCreated = $budgetCreated
    startedUtc    = $started.ToUniversalTime().ToString('o')
}
Save-State $state
$rg = $state.resourceGroup

Step "Creating resource group $rg in $Location"
AzCli group create -n $rg -l $Location --tags "created-by=azure-container-app-baseline" "deploy-id=$suffix" -o none

# --- 2b. Azure SQL first: some regions refuse new SQL servers, so fail here, before anything that costs money

Step "Creating Azure SQL server $($state.sqlServer) (Microsoft Entra authentication only, you as admin)"
AzCli sql server create -n $state.sqlServer -g $rg -l $Location --enable-ad-only-auth `
    --external-admin-principal-type User --external-admin-name $me.userPrincipalName --external-admin-sid $me.id -o none

Step "Creating database $($state.database) on the free offer (serverless, pauses when idle or when the free limit is used)"
AzCli sql db create -n $state.database -s $state.sqlServer -g $rg -e GeneralPurpose -f Gen5 -c 2 `
    --compute-model Serverless --use-free-limit --free-limit-exhaustion-behavior AutoPause --auto-pause-delay 60 -o none

Step 'Adding firewall rules: your current IP, and Azure services'
$myIp = (Invoke-RestMethod -Uri 'https://api.ipify.org' -TimeoutSec 20).ToString().Trim()
AzCli sql server firewall-rule create -g $rg -s $state.sqlServer -n deployer-client-ip --start-ip-address $myIp --end-ip-address $myIp -o none
AzCli sql server firewall-rule create -g $rg -s $state.sqlServer -n AllowAzureServices --start-ip-address 0.0.0.0 --end-ip-address 0.0.0.0 -o none


# --- 3. Registry and image ---------------------------------------------------------------------------
Step "Creating container registry $($state.registry) (Basic, admin user disabled, RBAC role-assignment mode)"
AzCli acr create -n $state.registry -g $rg --sku Basic --admin-enabled false --role-assignment-mode rbac -o none
$acr = AzCli acr show -n $state.registry -o json | ConvertFrom-Json
if ($acr.adminUserEnabled) { throw 'Registry admin user is enabled; refusing to continue.' }
$pullRole = if ($acr.roleAssignmentMode -like '*Abac*') { 'Container Registry Repository Reader' } else { 'AcrPull' }
Write-Host "  role-assignment mode: $($acr.roleAssignmentMode); pull role: $pullRole"

$tag = (Get-Date).ToUniversalTime().ToString('yyyyMMddHHmmss')
$image = "$($acr.loginServer)/vehicle:$tag"
Step "Building the image in Azure with ACR Tasks ($image)"
if (-not (Test-AzCli acr build -r $state.registry -t "vehicle:$tag" --no-logs $root -o none)) {
    Step 'ACR Tasks build failed; falling back to a local Docker build and push'
    AzCli acr login -n $state.registry | Out-Null
    docker build -t $image $root
    if ($LASTEXITCODE -ne 0) { throw 'Local docker build failed.' }
    docker push $image
    if ($LASTEXITCODE -ne 0) { throw 'docker push failed.' }
}

# --- 4. Telemetry ------------------------------------------------------------------------------------
Step "Creating Log Analytics workspace $($state.workspace) and Application Insights $($state.appInsights)"
AzCli monitor log-analytics workspace create -g $rg -n $state.workspace -l $Location --retention-time 30 -o none
$workspace = AzCli monitor log-analytics workspace show -g $rg -n $state.workspace -o json | ConvertFrom-Json
$aiBody = @{ location = $Location; kind = 'web'; properties = @{ Application_Type = 'web'; WorkspaceResourceId = $workspace.id } } | ConvertTo-Json -Depth 4
$aiFile = [System.IO.Path]::GetTempFileName()
[System.IO.File]::WriteAllText($aiFile, $aiBody)
$aiUrl = "https://management.azure.com/subscriptions/$subId/resourceGroups/$rg/providers/Microsoft.Insights/components/$($state.appInsights)?api-version=2020-02-02"
$appInsights = AzCli rest --method put --url $aiUrl --body "@$aiFile" -o json | ConvertFrom-Json
Remove-Item $aiFile
$aiConnection = $appInsights.properties.ConnectionString

# --- 5. Container Apps environment and app with a managed identity ------------------------------------
Step "Creating Container Apps environment $($state.environment) (consumption)"
$workspaceKey = AzCli monitor log-analytics workspace get-shared-keys -g $rg -n $state.workspace --query primarySharedKey -o tsv
AzCli containerapp env create -n $state.environment -g $rg -l $Location `
    --logs-workspace-id $workspace.customerId --logs-workspace-key $workspaceKey -o none
$workspaceKey = $null

# The identity only exists once the app exists, and the app cannot pull from the registry until the identity
# has AcrPull. So: create the app with a public placeholder image, grant AcrPull, then switch to the real image.
Step "Creating Container App $($state.app) with a placeholder image and a system-assigned identity"
AzCli containerapp create -n $state.app -g $rg --environment $state.environment `
    --image mcr.microsoft.com/k8se/quickstart:latest --target-port 80 --ingress external `
    --system-assigned --min-replicas 0 --max-replicas 1 --cpu 0.25 --memory 0.5Gi -o none
$principalId = AzCli containerapp show -n $state.app -g $rg --query identity.principalId -o tsv
$state.principalId = $principalId
Save-State $state

Step "Granting the app identity $pullRole on the registry"
AzCli role assignment create --assignee-object-id $principalId --assignee-principal-type ServicePrincipal `
    --role $pullRole --scope $acr.id -o none

# --- 6. Key Vault ------------------------------------------------------------------------------------
Step "Creating Key Vault $($state.keyVault) (RBAC authorisation)"
AzCli keyvault create -n $state.keyVault -g $rg -l $Location --enable-rbac-authorization true -o none
$vault = AzCli keyvault show -n $state.keyVault -o json | ConvertFrom-Json

# Owner is a control-plane role. Writing a secret needs a data-plane role, granted to the deploying user here.
AzCli role assignment create --assignee-object-id $me.id --assignee-principal-type User `
    --role 'Key Vault Secrets Officer' --scope $vault.id -o none
AzCli role assignment create --assignee-object-id $principalId --assignee-principal-type ServicePrincipal `
    --role 'Key Vault Secrets User' --scope $vault.id -o none

# A random value that is never printed. The app only reports its length.
$secretValue = -join ((65..90) + (97..122) + (48..57) | Get-Random -Count 32 | ForEach-Object { [char]$_ })
Step 'Writing the demo secret (waits for the role assignment to propagate)'
Wait-Until 'Key Vault write permission' {
    Test-AzCli keyvault secret set --vault-name $state.keyVault -n demo-secret --value $secretValue -o none
} | Out-Null
$secretValue = $null
$secretUri = AzCli keyvault secret show --vault-name $state.keyVault -n demo-secret --query id -o tsv
$secretUri = $secretUri -replace '/[0-9a-f]{32}$', ''   # versionless, so a rotated secret is picked up

# --- 7. Database user for the app identity (server and database were created in step 2b) ----------
Step 'Creating the contained database user for the app identity (signed in with your Entra token, no password)'
$sqlFqdn = "$($state.sqlServer).database.windows.net"
$createUser = @"
IF NOT EXISTS (SELECT 1 FROM sys.database_principals WHERE name = N'$($state.app)')
    CREATE USER [$($state.app)] FROM EXTERNAL PROVIDER;
SELECT name, type_desc FROM sys.database_principals WHERE name = N'$($state.app)';
"@
Wait-Until 'database user creation' {
    $token = AzCli account get-access-token --resource https://database.windows.net/ --query accessToken -o tsv
    $connection = New-Object System.Data.SqlClient.SqlConnection("Server=tcp:$sqlFqdn,1433;Database=$($state.database);Encrypt=True;Connect Timeout=60")
    $connection.AccessToken = $token
    try {
        $connection.Open()
        $command = $connection.CreateCommand()
        $command.CommandText = $createUser
        $command.CommandTimeout = 60
        $reader = $command.ExecuteReader()
        $found = $null
        if ($reader.Read()) { $found = "$($reader.GetString(0)) ($($reader.GetString(1)))" }
        $reader.Close()
        if ($found) { Write-Host "  database principal: $found" }
        $found
    } finally { $connection.Dispose() }
} -TimeoutMinutes 10 -DelaySeconds 20 | Out-Null
# No role is granted: SELECT @@VERSION needs only CONNECT, which a new user has. Least privilege.

# --- 8. Switch the app to the real image, secrets and settings ----------------------------------------
Step 'Pointing the app at the registry with its managed identity'
AzCli containerapp registry set -n $state.app -g $rg --server $acr.loginServer --identity system -o none

Step 'Adding the Key Vault reference as an app secret'
AzCli containerapp secret set -n $state.app -g $rg --secrets "demo-secret=keyvaultref:$secretUri,identityref:system" -o none

Step "Deploying $image"
$sqlConnection = "Server=tcp:$sqlFqdn,1433;Database=$($state.database);Authentication=Active Directory Managed Identity;Encrypt=True;Connect Timeout=60"
AzCli containerapp ingress update -n $state.app -g $rg --target-port 8080 -o none
AzCli containerapp update -n $state.app -g $rg --image $image `
    --set-env-vars "DEMO_SECRET=secretref:demo-secret" "ConnectionStrings__Sql=$sqlConnection" "APPLICATIONINSIGHTS_CONNECTION_STRING=$aiConnection" -o none

$fqdn = AzCli containerapp show -n $state.app -g $rg --query properties.configuration.ingress.fqdn -o tsv
$url = "https://$fqdn"
$state.url = $url
Save-State $state

# --- 9. Check it works -------------------------------------------------------------------------------
Step "Checking $url"
$health = Wait-Until '/health' { $c = Invoke-Url "$url/health"; if ($c -match 'ok') { $c } } -TimeoutMinutes 10 -DelaySeconds 10
$secretLength = Wait-Until '/secret-length (Key Vault reference)' { $c = Invoke-Url "$url/secret-length"; if ($c -match 'length') { $c } } -TimeoutMinutes 20
$sqlVersion = Wait-Until '/sql-version (managed identity to Azure SQL)' { $c = Invoke-Url "$url/sql-version"; if ($c -match 'version') { $c } } -TimeoutMinutes 10 -DelaySeconds 20

$elapsed = (Get-Date) - $started
$state.deployMinutes = [math]::Round($elapsed.TotalMinutes, 1)
Save-State $state

Write-Host ''
Write-Host "GET /health         $health"
Write-Host "GET /secret-length  $secretLength"
Write-Host "GET /sql-version    $sqlVersion"
Write-Host ''
Write-Host ("Deployed in {0:N1} minutes: {1}" -f $elapsed.TotalMinutes, $url) -ForegroundColor Green
Write-Host 'The app scales to zero and the database pauses when idle. The registry costs about $0.17 a day while it exists.'
Write-Host 'Run .\teardown.ps1 when you are done.'
