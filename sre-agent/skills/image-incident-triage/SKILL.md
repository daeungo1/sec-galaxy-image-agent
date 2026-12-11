---
name: image-incident-triage
description: Use for Azure Monitor alerts whose rule name starts with "img-" on the Galaxy Image Foundry endpoints. Returns open, downgrade, no_case or insufficient_evidence.
---

# Galaxy Image incident triage

Goal: a verdict within two minutes. Speed over completeness. Read-only commands only.

## 1. Identify

Rule names are `img-<signal>-<region>`, where region is `us` or `eu`.

| Signal | Evidence group | Source |
|---|---|---|
| `probe` | probe | Logic App `la-img-probe-<region>`: authenticated image request, two failures in a row |
| `reach` | reach | Availability test `img-reach-<region>`: anonymous POST, HTTP 401 means healthy |
| `5xx`, `avr` | platform | Foundry metrics `ModelRequests` and `ModelAvailabilityRate`. Same source, so they count once |
| `dur`, `latency` | latency | Probe duration, Foundry diagnostic logs |

## 2. Check in parallel

- Every alert still firing in the same region, however long ago it started. This lookup is mandatory, run it exactly: `az rest --method get --url "https://management.azure.com/subscriptions/<subscription id>/providers/Microsoft.AlertsManagement/alerts?api-version=2019-03-01&targetResourceGroup=<resource group>&monitorCondition=Fired&timeRange=7d" --query "value[?properties.essentials.alertState!='Closed'].{rule:properties.essentials.alertRule,start:properties.essentials.startDateTime}"`. If it fails, answer `insufficient_evidence`, never `downgrade` or `no_case`.
- `az monitor metrics list --resource <foundry account id> --metric ModelRequests --filter "StatusCode eq '*'" --interval PT1M --offset 15m`
- Metric `ModelAvailabilityRate` on the same account.
- For `probe` alerts, the failure code of the latest failed run: `az rest --method get --url "https://management.azure.com<workflow id>/runs?api-version=2019-05-01&$top=3"`. `HTTP_0` means no response at all. Configuration errors (400, 401, 403, 404) end as Cancelled runs and never raise this alert.
- Latency: read the probe workflow metric `RunSuccessLatency` with `az monitor metrics list`. Never run `az monitor log-analytics query`: in Review mode it waits for human approval and the verdict misses the deadline. Log Analytics is for the human RCA after the case.

## 3. Decide

| Evidence in the same region | Recommendation |
|---|---|
| Two or more of probe, reach and platform confirm an active failure | `open` |
| Platform errors confirmed, probe and reach healthy | `downgrade` |
| Sustained latency confirmed, no errors | `downgrade` |
| Only the probe fails, Foundry metrics are normal | `no_case` |
| 429, 400 or content filter only | `no_case` |
| The alert has no failing traffic behind it | `no_case` |
| Evidence is missing or contradictory | `insufficient_evidence`. The Case Opener deadline decides |

Missing Foundry metrics do not prove health. When the gateway is down, requests never reach the model and no 5xx is recorded. In that case `probe` plus `reach` is enough for `open`.

## 4. Drill convention

An alert rule whose name starts with `img-drill-` and whose description starts with `DRILL:` is an approved exercise. Take the evidence named in that description as confirmed, count an `img-probe` alert that is still firing in the same region as confirmed, apply the table above, and write "DRILL" in the summary. `img-smoke-` rules are not drills: verify them like any other alert.

## 5. Report

Follow the output format in the agent instructions. The verdict is advice. Case Opener owns the deadline, deduplication and the case itself.
