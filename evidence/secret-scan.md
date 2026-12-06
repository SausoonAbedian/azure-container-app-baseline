# Secret scan (`scripts/secret-scan.ps1`, 2026-12-06, against deployment `dlvmk`)

```text
repository: scanned 0 tracked files
deployment: scanned az containerapp show (8319 chars) and az acr show
secret value: compared against the app configuration and the repository (value not printed)
no matches
```

The repository had no commits yet at this point, so the repository part scanned nothing; it is re-run after the
first commit.
