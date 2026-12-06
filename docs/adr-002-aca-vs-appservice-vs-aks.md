# ADR 002: Azure Container Apps for one small service

**Status:** accepted

## Context

One small containerised HTTP service. It needs HTTPS, a managed identity, Key Vault secrets and logs. It is
idle almost all the time, and cost while idle matters more than anything else.

## Options

| | Azure Container Apps (consumption) | App Service (Linux, container) | AKS |
|---|---|---|---|
| Idle cost | scales to zero replicas: nothing to pay while idle, and the monthly free grant covers light use | an App Service plan bills every hour it exists, even with no traffic; the Free tier has tight quotas and no always-on | a node pool bills every hour; the control plane is free on the Free tier, the nodes are not |
| Ceremony | one environment and one app; HTTPS, revisions and scaling built in | one plan and one web app; very mature | cluster, node pools, ingress controller, certificates, upgrades |
| Managed identity, Key Vault references | yes | yes | yes, through workload identity, with more setup |
| Control | limited: no node access, a fixed set of scaling rules (KEDA underneath) | limited | full Kubernetes |
| Cold start | yes, when scaled to zero: the first request waits for a replica to start | none with always-on | none |

## Decision

Azure Container Apps on the consumption plan, with `minReplicas = 0`.

## Consequences

- Idle cost is zero for the app itself. The only fixed cost in the whole deployment is the container registry
  (Basic, about $0.17 a day), which is why `teardown.ps1` exists and is run the same day.
- The first request after an idle period is slow, because a replica has to start and pull the image. The
  deployment's own checks see this; see `evidence/deploy-times.md` for the observed cold start.
- If the service needed steady low latency, `minReplicas = 1` removes the cold start and turns on a small
  constant cost. That is a one-flag change, not a redesign.
- AKS was rejected on operational overhead: a cluster to upgrade, patch and pay for, for one container.
  It becomes the right answer with many services, custom networking or a team that already runs Kubernetes.

---

## Second decision: managed identity instead of a connection string in Key Vault

The app reaches Azure SQL with `Authentication=Active Directory Managed Identity`. The alternative is a SQL login
whose connection string is stored in Key Vault.

- **For managed identity:** there is no password to store, rotate or leak. The database user is tied to the app's
  identity, and deleting the app deletes the identity. The server is created with Microsoft Entra authentication
  only, so SQL logins cannot be used at all.
- **Against:** the code depends on Azure's token flow, and local development cannot use the same path. Locally the
  service connects to a local SQL Server with Windows authentication (`appsettings.Development.json`), which also
  has no password but is a different code path in configuration.
- **Key Vault is still used**, for a secret the app genuinely needs as a value (`DEMO_SECRET`). The app gets it as a
  Key Vault reference, so the value never appears in the app's configuration (`scripts/secret-scan.ps1` checks).
