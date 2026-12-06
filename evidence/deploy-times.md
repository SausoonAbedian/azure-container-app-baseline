# Deploy times

## Run 1: 2026-12-06, Sweden Central (`deploy.ps1`, deploy id `dlvmk`)

| Step | Started at (mm:ss) | Took |
|---|---|---|
| Account checks, budget (already present) | 00:00 | 0:19 |
| Resource group | 00:19 | 0:02 |
| Azure SQL server (Entra-only auth) | 00:21 | 1:09 |
| Database, free offer, serverless | 01:30 | 0:53 |
| Firewall rules | 02:23 | 0:06 |
| Container registry (Basic) | 02:29 | 0:17 |
| Image build with ACR Tasks | 02:46 | 1:08 |
| Log Analytics + Application Insights | 03:54 | 0:38 |
| **Container Apps environment** | 04:32 | **12:40** |
| Container App + managed identity | 17:12 | 0:23 |
| AcrPull role assignment | 17:35 | 0:03 |
| Key Vault, roles, demo secret | 17:38 | 0:51 |
| Contained database user for the identity | 18:29 | 1:05 |
| Registry, Key Vault reference, real image | 19:34 | 1:13 |
| `/health` and `/secret-length` checks | 20:47 | under 1 min |

Infrastructure was ready in about 21 minutes. The Container Apps environment alone took 60% of that.

The `/sql-version` check then failed for 10 minutes and the script stopped. Cause: since Microsoft.Data.SqlClient 7,
`Authentication=Active Directory Managed Identity` needs the separate package
`Microsoft.Data.SqlClient.Extensions.Azure`; without it the app logged
`Cannot find an authentication provider for 'ActiveDirectoryManagedIdentity'`. Fix: added the package, rebuilt the
image with ACR Tasks and ran `az containerapp update` on the same resources (revision `--0000002`), after which all
three endpoints returned 200. See `endpoints.md`.

## Cold start

Measured with `curl -w "%{time_total}"` once `az containerapp replica list` reported 0 replicas (18:13:03 UTC):

| Request | Status | Time |
|---|---|---|
| First `GET /health` from zero replicas | 200 | 20.9 s |
| Next `GET /health` (warm) | 200 | 0.34 s |

The app has `minReplicas 0`, so the first request after about 5 idle minutes pays this cold start. Setting
`minReplicas 1` would remove it at the cost of an always-on replica.

## Teardown

`teardown.ps1 -Force`, same day: 26.3 minutes in total. Deleting the Log Analytics workspace took 33 s; the resource
group delete took about 25 minutes, almost all of it the Container Apps environment. Afterwards `az group list` was
empty and `az resource list` returned nothing.
