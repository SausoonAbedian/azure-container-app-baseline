# Requests in Application Insights (workspace-based, queried in Log Analytics)

```kusto
AppRequests
| where TimeGenerated > ago(2h)
| summarize requests = count(), failed = countif(Success == false), p95_ms = round(percentile(DurationMs, 95), 1)
    by Name, ResultCode
| order by Name asc
```

Result on 2026-12-06:

| Name | ResultCode | Requests | Failed | p95 (ms) |
|---|---|---|---|---|
| GET / | 404 | 1 | 1 | 0.8 |
| GET /health | 200 | 2 | 0 | 372.8 |
| GET /secret-length | 200 | 2 | 0 | 4.6 |
| GET /sql-version | 500 | 33 | 33 | 351.4 |
| GET /sql-version | 200 | 1 | 0 | 7578.2 |

The 33 failures are the deploy script's retries before the missing SqlClient Azure package was added. The single
200 took 7.6 s because the serverless database was resuming from pause.
