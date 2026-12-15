#!/usr/bin/env python3
"""Offline What-If threshold replay & Observe-First promotion gate.

Replays historical or synthetic 5-minute traffic windows against a baseline policy
(e.g. lab fixed-count limits) and a candidate policy (e.g. high-TPS rate (%) +
minimum-volume limits), produces a per-scenario rule_fire_trace, and evaluates
the Observe-First promotion gate:

    PROMOTE iff regression_count == 0 and net_delta > 0

Usage:
    python3 tests/what_if_replay.py
    python3 tests/what_if_replay.py --json
    python3 tests/what_if_replay.py --check
    python3 tests/what_if_replay.py --scenarios path/to/windows.json
"""

from __future__ import annotations

import argparse
import json
import sys
from dataclasses import dataclass
from pathlib import Path
from typing import Any


@dataclass(frozen=True)
class Policy:
    name: str
    use_rate_alerts: bool
    server_errors: int = 0
    availability_percent: float = 95.0
    throttled: int = 5
    throttled_crit: int = 10
    probe_seconds: float = 60.0
    log_p95_ms: float = 10000.0
    log_p95_crit_ms: float = 15000.0
    slow_requests: int = 2
    min_requests: int = 20
    error_rate_percent: float = 5.0
    throttle_rate_percent: float = 5.0
    throttle_crit_rate_percent: float = 15.0


DEFAULT_BASELINE = Policy(name="lab_fixed_count", use_rate_alerts=False)
DEFAULT_CANDIDATE = Policy(name="prod_rate_1000ptu", use_rate_alerts=True)

# Golden production-like scenarios covering normal load, noise spikes, real outages,
# PTU 90% throttling, and multi-signal escalation.
GOLDEN_SCENARIOS: list[dict[str, Any]] = [
    {
        "id": "ptu90_normal_jitter",
        "description": "1000 PTU at 90% load: 2,500 req/5m with 1 transient 5xx and 12 brief 429s (0.48%)",
        "region": "us",
        "total_requests": 2500,
        "count_5xx": 1,
        "count_429": 12,
        "availability_pct": 99.96,
        "p95_ms": 4200,
        "slow_count_b": 0,
        "slow_count_a": 0,
        "probe_failed": False,
        "probe_latency_s": 8.0,
        "reach_failed": False,
        "expected_sev": "NONE",
    },
    {
        "id": "ptu90_minor_429_burst",
        "description": "1000 PTU brief burst: 2,000 req/5m with 25 HTTP 429s (1.25%), healthy latency",
        "region": "us",
        "total_requests": 2000,
        "count_5xx": 0,
        "count_429": 25,
        "availability_pct": 100.0,
        "p95_ms": 5100,
        "slow_count_b": 0,
        "slow_count_a": 0,
        "probe_failed": False,
        "probe_latency_s": 9.5,
        "reach_failed": False,
        "expected_sev": "NONE",
    },
    {
        "id": "real_quota_degradation_sev_b",
        "description": "Sustained PTU saturation: 2,000 req/5m with 160 HTTP 429s (8.0%)",
        "region": "us",
        "total_requests": 2000,
        "count_5xx": 0,
        "count_429": 160,
        "availability_pct": 100.0,
        "p95_ms": 7200,
        "slow_count_b": 1,
        "slow_count_a": 0,
        "probe_failed": False,
        "probe_latency_s": 12.0,
        "reach_failed": False,
        "expected_sev": "B",
    },
    {
        "id": "real_quota_exhaustion_sev_a",
        "description": "Severe PTU exhaustion: 2,000 req/5m with 420 HTTP 429s (21.0%)",
        "region": "eu",
        "total_requests": 2000,
        "count_5xx": 0,
        "count_429": 420,
        "availability_pct": 100.0,
        "p95_ms": 8000,
        "slow_count_b": 0,
        "slow_count_a": 0,
        "probe_failed": False,
        "probe_latency_s": 15.0,
        "reach_failed": False,
        "expected_sev": "A",
    },
    {
        "id": "real_platform_5xx_sev_b",
        "description": "Foundry backend error wave: 1,000 req/5m with 80 HTTP 5xx (8.0%), avr 92%",
        "region": "us",
        "total_requests": 1000,
        "count_5xx": 80,
        "count_429": 0,
        "availability_pct": 92.0,
        "p95_ms": 6000,
        "slow_count_b": 0,
        "slow_count_a": 0,
        "probe_failed": False,
        "probe_latency_s": 11.0,
        "reach_failed": False,
        "expected_sev": "B",
    },
    {
        "id": "real_latency_crit_sev_a",
        "description": "Severe server-side p95 latency 18.5s with 15 slow HTTP 200 requests",
        "region": "eu",
        "total_requests": 500,
        "count_5xx": 0,
        "count_429": 0,
        "availability_pct": 100.0,
        "p95_ms": 18500,
        "slow_count_b": 40,
        "slow_count_a": 15,
        "probe_failed": False,
        "probe_latency_s": 22.0,
        "reach_failed": False,
        "expected_sev": "A",
    },
    {
        "id": "gateway_outage_probe_plus_reach_sev_a",
        "description": "Regional gateway unreachable: 0 Foundry traffic, probe + reach both fail",
        "region": "us",
        "total_requests": 0,
        "count_5xx": 0,
        "count_429": 0,
        "availability_pct": 100.0,
        "p95_ms": 0,
        "slow_count_b": 0,
        "slow_count_a": 0,
        "probe_failed": True,
        "probe_latency_s": 0.0,
        "reach_failed": True,
        "expected_sev": "A",
    },
    {
        "id": "probe_only_sev_c",
        "description": "Probe failed twice alone; reach and platform metrics healthy",
        "region": "eu",
        "total_requests": 1000,
        "count_5xx": 0,
        "count_429": 0,
        "availability_pct": 100.0,
        "p95_ms": 4000,
        "slow_count_b": 0,
        "slow_count_a": 0,
        "probe_failed": True,
        "probe_latency_s": 0.0,
        "reach_failed": False,
        "expected_sev": "C",
    },
    {
        "id": "low_traffic_single_5xx_noise",
        "description": "Off-peak low volume: 10 req/5m with 1 transient 5xx (below min_requests=20)",
        "region": "eu",
        "total_requests": 10,
        "count_5xx": 1,
        "count_429": 0,
        "availability_pct": 96.0,
        "p95_ms": 3800,
        "slow_count_b": 0,
        "slow_count_a": 0,
        "probe_failed": False,
        "probe_latency_s": 6.0,
        "reach_failed": False,
        "expected_sev": "NONE",
    },
]


def evaluate_window(window: dict[str, Any], policy: Policy) -> dict[str, Any]:
    region = window["region"]
    fired_rules: list[str] = []
    evidence: set[str] = set()

    total = int(window.get("total_requests", 0))
    c5xx = int(window.get("count_5xx", 0))
    c429 = int(window.get("count_429", 0))
    avr = float(window.get("availability_pct", 100.0))
    p95 = float(window.get("p95_ms", 0.0))
    slow_b = int(window.get("slow_count_b", 0))
    slow_a = int(window.get("slow_count_a", 0))

    if window.get("probe_failed"):
        fired_rules.append(f"img-probe-{region}")
        evidence.add("probe")
    if window.get("reach_failed"):
        fired_rules.append(f"img-reach-{region}")
        evidence.add("reach")
    if avr < policy.availability_percent:
        fired_rules.append(f"img-avr-{region}")
        evidence.add("platform")
    if float(window.get("probe_latency_s", 0.0)) > policy.probe_seconds:
        fired_rules.append(f"img-dur-{region}")
        evidence.add("latency")
    if p95 > policy.log_p95_ms and slow_b >= policy.slow_requests:
        fired_rules.append(f"img-latency-{region}")
        evidence.add("latency")
    if p95 > policy.log_p95_crit_ms and slow_a >= policy.slow_requests:
        fired_rules.append(f"img-latcrit-{region}")
        evidence.add("latencyCrit")

    if policy.use_rate_alerts:
        if total >= policy.min_requests:
            err_pct = 100.0 * c5xx / total
            thr_pct = 100.0 * c429 / total
            if err_pct > policy.error_rate_percent:
                fired_rules.append(f"img-5xx-{region}")
                evidence.add("platform")
            if thr_pct > policy.throttle_rate_percent:
                fired_rules.append(f"img-429-{region}")
                evidence.add("quota")
            if thr_pct > policy.throttle_crit_rate_percent:
                fired_rules.append(f"img-429crit-{region}")
                evidence.add("quotaCrit")
    else:
        if c5xx > policy.server_errors:
            fired_rules.append(f"img-5xx-{region}")
            evidence.add("platform")
        if c429 > policy.throttled:
            fired_rules.append(f"img-429-{region}")
            evidence.add("quota")
        if c429 > policy.throttled_crit:
            fired_rules.append(f"img-429crit-{region}")
            evidence.add("quotaCrit")

    # Classify Sev with exact Case Opener Set_sev semantics
    expanded = set(evidence)
    if "latencyCrit" in evidence:
        expanded.add("latency")
    if "quotaCrit" in evidence:
        expanded.add("quota")
    distinct = expanded & {"probe", "reach", "platform", "latency", "quota"}
    if "latencyCrit" in evidence or "quotaCrit" in evidence or len(distinct) >= 2:
        sev = "A"
    elif evidence & {"platform", "latency", "latencyCrit", "quota", "quotaCrit"}:
        sev = "B"
    elif evidence & {"probe", "reach"}:
        sev = "C"
    else:
        sev = "NONE"

    return {"fired_rules": sorted(fired_rules), "evidence": sorted(evidence), "sev": sev}


def run_replay(
    scenarios: list[dict[str, Any]],
    baseline: Policy = DEFAULT_BASELINE,
    candidate: Policy = DEFAULT_CANDIDATE,
) -> dict[str, Any]:
    traces: list[dict[str, Any]] = []
    improved = 0
    regressed = 0
    unchanged = 0

    for sc in scenarios:
        base_res = evaluate_window(sc, baseline)
        cand_res = evaluate_window(sc, candidate)
        expected = sc["expected_sev"]
        base_ok = base_res["sev"] == expected
        cand_ok = cand_res["sev"] == expected

        if cand_ok and not base_ok:
            delta = "improved"
            improved += 1
        elif base_ok and not cand_ok:
            delta = "regressed"
            regressed += 1
        else:
            delta = "unchanged"
            unchanged += 1

        traces.append(
            {
                "id": sc["id"],
                "expected_sev": expected,
                "baseline_sev": base_res["sev"],
                "candidate_sev": cand_res["sev"],
                "baseline_rules": base_res["fired_rules"],
                "candidate_rules": cand_res["fired_rules"],
                "delta": delta,
            }
        )

    net_delta = improved - regressed
    promote = regressed == 0 and net_delta > 0
    return {
        "baseline_policy": baseline.name,
        "candidate_policy": candidate.name,
        "total_scenarios": len(scenarios),
        "improved_count": improved,
        "regression_count": regressed,
        "unchanged_count": unchanged,
        "net_delta": net_delta,
        "gate_decision": "PROMOTE" if promote else "HOLD",
        "rule_fire_trace": traces,
    }


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description="Offline What-If threshold replay and Observe-First gate")
    parser.add_argument("--scenarios", type=Path, help="Optional JSON file containing scenario objects")
    parser.add_argument("--json", action="store_true", help="Print full JSON report")
    parser.add_argument("--check", action="store_true", help="Exit non-zero unless gate_decision == PROMOTE")
    args = parser.parse_args(argv)

    scenarios = (
        json.loads(args.scenarios.read_text(encoding="utf-8"))
        if args.scenarios
        else GOLDEN_SCENARIOS
    )
    report = run_replay(scenarios)

    if args.json:
        print(json.dumps(report, indent=2))
    else:
        print(
            f"What-If Replay: {report['baseline_policy']} -> {report['candidate_policy']} | "
            f"scenarios={report['total_scenarios']} improved={report['improved_count']} "
            f"regressions={report['regression_count']} net_delta={report['net_delta']} "
            f"gate={report['gate_decision']}"
        )
        for row in report["rule_fire_trace"]:
            print(
                f"  [{row['delta']:9s}] {row['id']}: expected={row['expected_sev']} "
                f"baseline={row['baseline_sev']} candidate={row['candidate_sev']}"
            )

    if args.check and report["gate_decision"] != "PROMOTE":
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
