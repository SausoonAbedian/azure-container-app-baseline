# azure-container-app-baseline

A tiny .NET service deployed to Azure Container Apps with **no stored passwords**: the app's managed identity
pulls its image from the registry, reads a Key Vault secret and signs in to Azure SQL, and every request shows up in
Application Insights. One script up, one script down.

This is a baseline deployment, not production operations, and a personal portfolio project. The service is only a
vehicle for the deployment.

> **Cost and safety warning**
> - `deploy.ps1` creates real, billable Azure resources. Most of them scale to zero, but the container registry
>   (Basic) costs about $0.17 a day while it exists.
> - **Use only your own personal subscription. Do not run this in a shared or employer subscription.** The signed-in
>   account must be able to create role assignments (Owner, or Contributor plus User Access Administrator).
> - **Run `./teardown.ps1` even if `./deploy.ps1` failed halfway.** A partial deployment still costs money and still
>   holds the Key Vault name. Teardown skips missing resources.
> - **You do not need to deploy to review this project.** The measured times, endpoint responses, KQL result and
>   secret scan are in [`evidence/`](evidence/).

## What this proves

- **No stored passwords, checked rather than claimed.** The app's managed identity pulls the image, reads a Key
  Vault secret and signs in to Azure SQL. `scripts/secret-scan.ps1` found no password, key or secret value in the
  repository or in the deployed app's configuration ([`evidence/secret-scan.md`](evidence/secret-scan.md)).
- **One script up, one script down, measured.** `deploy.ps1` built everything in about 21 minutes and checked all
  three endpoints; `teardown.ps1` removed it in 26 minutes, purged the vault and left the subscription empty
  ([`evidence/deploy-times.md`](evidence/deploy-times.md)).
- **It is observable.** Requests, including the failures from the first deploy, are queryable in Application
  Insights with KQL ([`evidence/kql-requests.md`](evidence/kql-requests.md)).

## Key decision

**Azure Container Apps on the consumption plan**, not App Service or AKS: scale to zero, little ceremony, and a
cold start as the price (20.9 s measured). And **managed identity everywhere**, not a connection string kept in
Key Vault: there is no secret to rotate or leak. Both are in
[`docs/adr-002-aca-vs-appservice-vs-aks.md`](docs/adr-002-aca-vs-appservice-vs-aks.md).

## What gets deployed

```
                       ┌──────────────────────────── rg-azbaseline-<suffix> ────────────────────────────┐
 HTTPS ──► Container App (0–1 replicas, system-assigned identity)                                      │
           │   ├─ AcrPull ────────────► Container Registry (Basic, admin user off)                    │
           │   ├─ Key Vault reference ► Key Vault (RBAC) ── demo-secret                                │
           │   ├─ Entra token ────────► Azure SQL (Entra-only auth, free offer, serverless, auto-pause) │
           │   └─ OpenTelemetry ──────► Application Insights ─► Log Analytics                          │
           └───────────────────────────────────────────────────────────────────────────────────────────┘
 Subscription: budget azure-baseline-budget ($5/month, alerts only)
```

| Endpoint | Returns | Proves |
|---|---|---|
| `GET /health` | `{"status":"ok"}` | the app runs and ingress works over HTTPS |
| `GET /secret-length` | `{"length":32}` | the Key Vault secret reached the app; only its length is returned, never the value |
| `GET /sql-version` | SQL version, login, database | the app signs in to Azure SQL as its managed identity, with no password |

## What you need

- A personal Azure subscription where you are Owner. The script creates a $5 budget alert named
  `azure-baseline-budget` before any resource if none exists. It only alerts; it does not stop spend.
- Azure CLI, signed in (`az login`).
- Windows PowerShell 5.1 (the scripts are written to run in PowerShell 7 too, but were only tested in 5.1).
- .NET 10 SDK, only to run the service locally.
- Docker Desktop, only if `az acr build` is blocked on your subscription (the script then builds locally and pushes).
- Not needed: infrastructure-as-code tooling, `sqlcmd`, a custom domain, a network setup.

Verified on Windows 11 only.

## Run it

```powershell
az login
./deploy.ps1                       # default region: swedencentral
./deploy.ps1 -Location westeurope  # or pick one
```

The script prints each step as it runs, waits while role assignments propagate (it polls and prints attempts), and
ends by checking all three endpoints and printing the HTTPS URL. It creates one resource group named
`rg-azbaseline-<5-character suffix>`, tagged `created-by=azure-container-app-baseline` and `deploy-id=<suffix>`, and
records the names in a git-ignored `.deploy-state.json`.

In order, it creates:

1. The budget, only if absent.
2. The resource group.
3. Azure SQL server (Entra-only authentication, you as admin) and the free-offer serverless database, plus firewall
   rules for your client IP and Azure services. North Europe refused new SQL servers when this was built, which is
   why the default region is Sweden Central.
4. The container registry, and the image built in Azure with ACR Tasks.
5. Log Analytics and workspace-based Application Insights.
6. The Container Apps environment (consumption), and the app with a placeholder image and a system-assigned identity,
   which then gets AcrPull on the registry.
7. Key Vault: you get Secrets Officer, the app gets Secrets User. A random 32-character secret is generated in memory
   and never printed.
8. The contained database user for the app identity. The script signs in with your own Entra access token
   (`az account get-access-token`), so no SQL password exists at any point. The user gets no roles: `SELECT @@VERSION`
   needs only CONNECT.
9. The app switched to the real image, the registry pull by managed identity, the Key Vault reference, and the
   connection string `Authentication=Active Directory Managed Identity`.

The measured run took about 21 minutes; the Container Apps environment alone took 12.7 of them. See
[`evidence/deploy-times.md`](evidence/deploy-times.md).

## Try it

1. `curl <url>/health`, `curl <url>/secret-length`, `curl <url>/sql-version`. Saved responses:
   [`evidence/endpoints.md`](evidence/endpoints.md).
2. Wait about 5 minutes with no traffic, then request `/health` again. The first request from zero replicas took
   20.9 s; the next one took 0.34 s. The first `/sql-version` after a pause also waits for the serverless database to
   resume.
3. `./scripts/secret-scan.ps1` searches every tracked file and the deployed app's configuration
   (`az containerapp show`, `az acr show`) for password and key patterns, and checks that the real Key Vault secret
   value appears in neither. Expect `no matches`. See [`evidence/secret-scan.md`](evidence/secret-scan.md).
4. In the portal, open the Log Analytics workspace, then Logs, and run:

   ```kusto
   AppRequests
   | where TimeGenerated > ago(2h)
   | summarize requests = count(), failed = countif(Success == false), p95_ms = round(percentile(DurationMs, 95), 1)
       by Name, ResultCode
   | order by Name asc
   ```

   Requests appear after a few minutes. A saved result: [`evidence/kql-requests.md`](evidence/kql-requests.md).

### Run the service locally

```powershell
dotnet run --project src/Vehicle
```

It listens on `http://localhost:5003`. In Development, `/secret-length` reads a placeholder value from
`appsettings.Development.json` and `/sql-version` uses Windows authentication against a local SQL Server. Application
Insights is switched on only when `APPLICATIONINSIGHTS_CONNECTION_STRING` is set.

## Stop and clean up (same day, every time, including after a failed deploy)

```powershell
./teardown.ps1              # shows the group and asks before deleting
./teardown.ps1 -Force       # no question
./teardown.ps1 -KeepBudget  # keep azure-baseline-budget even if this deployment created it
```

Teardown reads `.deploy-state.json` and refuses any resource group without the `rg-azbaseline-` prefix and both tags.
It then:

- permanently deletes the Log Analytics workspace,
- deletes the resource group,
- purges the soft-deleted Key Vault (otherwise the name stays reserved for 90 days) and prints `vault name free`,
- deletes the budget only if this deployment created it,
- renames the state file to `.deploy-state.<suffix>.torn-down.json`.

The measured teardown took 26 minutes, nearly all of it the Container Apps environment. Then check:

```powershell
az group exists --name rg-azbaseline-<suffix>
az keyvault list-deleted
```

Expect `false` and no entry for the vault. Check Cost Management the next day for anything still billing.

## Cost

Everything that can scale to zero does:

| Resource | Idle cost |
|---|---|
| Container App | none at 0 replicas (consumption plan, free monthly grant) |
| Azure SQL | none: free offer, pauses when idle or when the free limit is used |
| Key Vault | per operation only |
| Log Analytics / Application Insights | per GB ingested; a few MB here |
| Container Registry (Basic) | about $0.17 a day while it exists |

The whole exercise runs for hours, not days, and is torn down the same day. Cost Management data lags by up to a day:
[`evidence/cost.md`](evidence/cost.md) has the readings so far, what existed for how long, the expected figure (well
under $1, mostly the registry), and the actual amount once Cost Management reports it.

## Trade-off

- **Container Apps vs App Service vs AKS** for one small service: scale-to-zero cost and low ceremony against less
  control and a cold start. AKS was rejected on operational overhead.
  See [`docs/adr-002-aca-vs-appservice-vs-aks.md`](docs/adr-002-aca-vs-appservice-vs-aks.md).
- **Managed identity vs a connection string kept in Key Vault**: no secret to rotate or leak, but the code is tied to
  Azure's token flow, and local development uses a different sign-in (Windows authentication). Same ADR.
- **Scripts instead of Bicep or Terraform**: kept as a note in
  [`docs/adr-001-iac-note.md`](docs/adr-001-iac-note.md).
- How each piece maps to AWS: [`docs/aws-mapping.md`](docs/aws-mapping.md).

## What is deliberately not here

- Production operations: no custom domain, TLS certificate of my own, private networking, alerts, autoscale rules,
  multiple environments or deployment slots.
- Infrastructure as code (Bicep, Terraform): the scripts call the Azure CLI instead
  ([`docs/adr-001-iac-note.md`](docs/adr-001-iac-note.md)).
- A CI/CD pipeline for this deployment: that is my separate project
  [dotnet-ci-cd-pipeline](https://github.com/SausoonAbedian/dotnet-ci-cd-pipeline).
- Anything that keeps running: every deployment is torn down the same day.

## Done checklist

- [x] `./deploy.ps1` gives a working HTTPS URL; time recorded: [`evidence/deploy-times.md`](evidence/deploy-times.md)
- [x] No secret or password in the repository or the app settings, proven by a script: [`evidence/secret-scan.md`](evidence/secret-scan.md)
- [x] Requests visible in Application Insights, with the KQL and its result saved as text (no portal screenshot): [`evidence/kql-requests.md`](evidence/kql-requests.md)
- [x] `./teardown.ps1` run: resource group gone, vault purged, vault name free (`az keyvault list-deleted` empty)
- [ ] Cost Management actual for the whole exercise recorded as observed, not a target: pending, see [`evidence/cost.md`](evidence/cost.md)
- [x] States plainly that this is a baseline deployment, not production operations

## Lessons from building it

- Since Microsoft.Data.SqlClient 7, `Authentication=Active Directory Managed Identity` needs the separate package
  `Microsoft.Data.SqlClient.Extensions.Azure`. Without it the app fails with
  `Cannot find an authentication provider for 'ActiveDirectoryManagedIdentity'`.
- The chiseled runtime image needs the `-extra` variant, because SqlClient needs ICU.
- A region can refuse a resource type for new subscriptions (`RegionDoesNotAllowProvisioning` for SQL in North
  Europe). Creating the SQL server first makes the script fail in one minute rather than twenty.
- In Windows PowerShell 5.1, `az` warnings on stderr become errors under `$ErrorActionPreference = 'Stop'`, so the
  scripts check exit codes explicitly instead.

## Where to look

| Path | What |
|---|---|
| `deploy.ps1` | resource order, role assignments, propagation waits, contained database user |
| `teardown.ps1` | guarded delete, Key Vault purge, budget removal |
| `src/Vehicle/` | the service: 50 lines, three endpoints |
| `Dockerfile` | multi-stage build, chiseled non-root runtime image |
| `scripts/secret-scan.ps1` | how "no stored passwords" is checked |
| `docs/` | ADRs and the AWS mapping |
| `evidence/` | measured deploy times, endpoint responses, KQL result, secret scan, cost |

## License

MIT
