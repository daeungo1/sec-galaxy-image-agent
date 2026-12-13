---
name: image-incident-triage
description: Use for Azure Monitor alerts whose rule name starts with "img-" on the Galaxy Image Foundry endpoints. Returns open, downgrade, no_case or insufficient_evidence.
---

# Galaxy Image incident triage

<!-- Reference skill for the lab. For production, replace it with the customer's own triage rules and keep: read-only commands, no Log Analytics queries in Review mode, and the verdict line defined in the agent instructions. The limits (Sev A, Sev B) follow infra/main.bicep thresholds. -->

Goal: a verdict within two minutes. Speed over completeness. Read-only commands only.

## 1. Identify

Rule names are `img-<signal>-<region>`, where region is `us` or `eu`.

| Signal | Evidence group | Source |
|---|---|---|
| `probe` | probe | Logic App `la-img-probe-<region>`: authenticated image request, two failures in a row |
| `reach` | reach | Availability test `img-reach-<region>`: anonymous POST, HTTP 401 means healthy |
| `5xx`, `avr` | platform | Foundry metrics `ModelRequests` and `ModelAvailabilityRate`. Same source, so they count once |
| `dur`, `latency` | latency | Probe duration, Foundry diagnostic logs (p95 above the Sev B limit, at least two requests over it) |
| `latcrit` | latency, Sev A limit | Foundry diagnostic logs (p95 above the Sev A limit, at least two requests over it) |
| `429` | quota | Foundry `ModelRequests` with `StatusCode` 429 above the Sev B limit in 5 minutes |
| `429crit` | quota, Sev A limit | Same metric above the Sev A limit |

## 2. Check in parallel

- Every alert still firing in the same region, however long ago it started. This lookup is mandatory, run it exactly: `az rest --method get --url "https://management.azure.com/subscriptions/<subscription id>/providers/Microsoft.AlertsManagement/alerts?api-version=2019-03-01&targetResourceGroup=<resource group>&monitorCondition=Fired&timeRange=7d" --query "value[?properties.essentials.alertState!='Closed'].{rule:properties.essentials.alertRule,start:properties.essentials.startDateTime}"`. If it fails, answer `insufficient_evidence`, never `downgrade` or `no_case`.
- `az monitor metrics list --resource <foundry account id> --metric ModelRequests --filter "StatusCode eq '*'" --interval PT1M --offset 15m`
- Metric `ModelAvailabilityRate` on the same account.
- For `probe` alerts, the failure code of the latest failed run: `az rest --method get --url "https://management.azure.com<workflow id>/runs?api-version=2019-05-01&$top=3"`. `HTTP_0` means no response at all. Configuration errors (400, 401, 403, 404) end as Cancelled runs and never raise this alert.
- Latency: an `img-latency` or `img-latcrit` alert that is still firing is the evidence; its rule already computed p95 from the diagnostic logs. Support it with the probe metric `RunSuccessLatency` when the probe runs.
- 429: `ModelRequests` split by `StatusCode` gives the share of HTTP 200 among all requests in the last 15 minutes.
- Never run `az monitor log-analytics query`: in Review mode it waits for human approval and the verdict misses the deadline. Log Analytics is for the human RCA after the case.

## 3. Decide

| Evidence in the same region | Recommendation |
|---|---|
| Two or more of probe, reach, platform, latency and 429 confirm an active problem | `open` |
| Latency above the Sev A limit confirmed | `open` |
| 429 above the Sev A limit and almost no request succeeds (HTTP 200 under 10% of requests) | `open` |
| 429 above a limit, HTTP 200 still served, no latency or 5xx: capacity shortage, raise quota | `downgrade` |
| Platform errors confirmed, probe and reach healthy | `downgrade` |
| Sustained latency below the Sev A limit, no errors | `downgrade` |
| Only the probe fails, Foundry metrics are normal | `no_case` |
| 400 or content filter only | `no_case` |
| The alert has no failing traffic behind it | `no_case` |
| Evidence is missing or contradictory | `insufficient_evidence`. The Case Opener deadline decides |

Missing Foundry metrics do not prove health. When the gateway is down, requests never reach the model and no 5xx is recorded. In that case `probe` plus `reach` is enough for `open`.

## 4. Drill convention

An alert rule whose name starts with `img-drill-` and whose description starts with `DRILL:` is an approved exercise. Take the evidence named in that description as confirmed, count an `img-probe` alert that is still firing in the same region as confirmed, apply the table above, and write "DRILL" in the summary. `img-smoke-` rules are not drills: verify them like any other alert.

## 5. Report

Follow the output format in the agent instructions. The verdict is advice. Case Opener owns the deadline, deduplication and the case itself.
