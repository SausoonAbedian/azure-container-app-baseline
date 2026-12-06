# Secret scan (`scripts/secret-scan.ps1`)

## Run 1: 2026-12-06, against the live deployment `dlvmk`

```text
repository: scanned 0 tracked files
deployment: scanned az containerapp show (8319 chars) and az acr show
secret value: compared against the app configuration and the repository (value not printed)
no matches
```

The repository had no commits yet, so this run checked only the deployed app's configuration and the registry.
The real Key Vault secret value was read into memory and was not found in `az containerapp show`: the app holds a
Key Vault reference, not the value.

## Run 2: 2026-12-06, after the first commit (deployment already torn down)

```text
repository: scanned 21 tracked files
deployment: none (.deploy-state.json not found); repository only
no matches
```
