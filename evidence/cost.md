# Cost

**Status: actual cost not available yet.** Azure Cost Management data lags by up to a day. This file holds the
readings taken so far and the expected figure; the actual amount is added once Cost Management shows it.

## What existed, and for how long (2026-12-06, UTC)

| Deployment | Region | Created | Torn down | Notes |
|---|---|---|---|---|
| `5ufbt` | North Europe | 16:20 | same evening | stopped early: the region refused new SQL servers; the registry existed for about 10 minutes |
| `dlvmk` | Sweden Central | 17:21 | about 18:45 | full deployment, the evidence in this folder; teardown took 26 minutes |

Nothing has existed in the resource groups since: `az group list` was empty after both teardowns.

## Readings so far

Taken 2026-12-06 20:35 UTC, about 2 hours after the last teardown:

| Source | Result |
|---|---|
| Cost Management query, actual cost 2026-12-05..07, grouped by resource group and service | no rows yet |
| Budget `azure-baseline-budget` ($5/month) current spend | $0.00 |
| Subscription's other budget current spend | $0.00 |

An empty result this soon means "not reported yet", not "free".

## Expected

Everything except the registry either scales to zero or has a monthly free allowance that this run uses only a
tiny part of:

| Resource | Why it should cost (almost) nothing here |
|---|---|
| Container Registry, Basic | the one fixed cost: billed per day while it exists, about $0.17 a day at list price. Two registries existed on 2026-12-06, so up to about $0.33 if each is charged a full day |
| Container App (consumption) | about an hour at 0–1 replicas of 0.25 vCPU / 0.5 GiB, well inside the monthly free grant |
| Azure SQL, free offer | the free offer's monthly allowance; the database auto-paused when idle |
| Log Analytics / Application Insights | a few MB ingested, inside the monthly free ingestion |
| Key Vault | a handful of operations, billed per 10,000 |

So the expected total is well under $1, most of it the registry. List prices change; check the Azure pricing pages
rather than rely on the figures above.

## Actual

*To be added from Cost Management (Cost analysis, filtered to resource groups `rg-azbaseline-*`, daily view) once
the data for 2026-12-06 appears.*

How to read it from the command line (Git Bash; `MSYS_NO_PATHCONV=1` keeps the path intact):

```bash
cat > cost-query.json <<'JSON'
{"type":"ActualCost","timeframe":"Custom",
 "timePeriod":{"from":"2026-12-05T00:00:00Z","to":"2026-12-08T00:00:00Z"},
 "dataset":{"granularity":"Daily","aggregation":{"totalCost":{"name":"Cost","function":"Sum"}},
 "grouping":[{"type":"Dimension","name":"ResourceGroupName"},{"type":"Dimension","name":"ServiceName"}]}}
JSON
MSYS_NO_PATHCONV=1 az rest --method post \
  --url "/subscriptions/<subscription-id>/providers/Microsoft.CostManagement/query?api-version=2023-11-01" \
  --headers "Content-Type=application/json" --body @cost-query.json
```
