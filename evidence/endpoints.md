# Endpoint responses (2026-12-06, Sweden Central, revision `ca-vehicle-dlvmk--0000002`)

```text
GET /health         200 {"status":"ok"}
GET /secret-length  200 {"length":32}
GET /sql-version    200 {"version":"Microsoft SQL Azure (RTM) - 12.0.2000.8","login":"<app-client-id>@<tenant-id>","database":"vehicledb"}
```

- `/secret-length` reads `DEMO_SECRET`, a Container Apps secret that is a Key Vault reference resolved with the
  app's system-assigned identity. Only the length is returned.
- `/sql-version` signs in to Azure SQL as the app's managed identity (the login is the identity's client id in the
  tenant). No password exists anywhere. The ids are redacted here.
- The first `/sql-version` call after the fixed revision went live returned 500 once, then 200: the serverless
  database was resuming.
