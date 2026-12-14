#!/usr/bin/env bash
# Option 1 test suite with REAL Support cases (lab only). Every case carries [TEST] and is closed when its run ends.
# Option 1 opens every case at once with the rule Sev (A critical, B moderate, C minimal); the SRE Agent verdict then
# keeps it, lowers it, or adds a closure-review note.
#
# Conditions (SAMPLE Sev criteria, infra/main.bicep thresholds):
#   a429   Sev A  12 requests answered HTTP 429 in 5 minutes (limit 10)
#   b429   Sev B  7 requests answered HTTP 429 (limit 5)
#   alat   Sev A  4 slow requests, 19-23 s (p95 limit 15 s, 2+ requests over it)
#   blat   Sev B  4 slow requests, 11-13 s (p95 limit 10 s, 2+ requests over it)
#   acomb  Sev A  Sev B latency and Sev B 429 at the same time (two signal types)
#   b5xx   Sev B  invalid requests fire the 5xx drill rule (Foundry cannot be made to return 5xx)
#   cprobe Sev C  the probe drill rule alone (the lab runs no probe); enabled for the run, disabled once it resolved
# False positives (the agent must reject the smoke rule, which fires on healthy HTTP 200 traffic):
#   fpsmoke  Sev B opens, agent no_case: closure-review note on the case
#   fpmix    Sev A opens (probe drill + smoke), agent keeps only the probe: case lowered to C
# 429 runs send one request at a time until exactly N got HTTP 429: parallel requests queue and turn slow,
# which would fire the latency rules as well.
#
# Each run waits until its rules resolve before the next one starts, so runs never share a firing alert.
# Deploy the lab first (shortened timers, drills, live option 1 with [TEST] cases):
#   ./scripts/deploy.ps1 -ConfigFile ./config/lab.json -LiveOption 1 -SupportFile ./support.local.json -TestNote '...' -IncludeDrills
#
# Run: bash tests/option1-suite.sh <output folder> [rounds]
#      ONLY="b429 blat b5xx" and ROUND_FROM=2 pick conditions and the first round.
set -euo pipefail
D="python tests/drill.py"
OUT=${1:-.}
ROUNDS=${2:-3}
ts() { date -u +%Y-%m-%dT%H:%M:%SZ; }

# end NAME SINCE RULES...: record the run, close its alerts and its [TEST] case, wait until the rules can fire again
end() {
  local name=$1 s=$2; shift 2
  $D report "$s" "$OUT/$name.local.json"
  $D close "$@"
  $D cases "$s" close
  $D resolved "$@"
}

a429()  { s=$(ts); echo "=== $1 $s"; $D until429 us 12 || true
          $D settle "$s" img-429crit-us || echo "  not settled"; end "$1" "$s" img-429-us img-429crit-us; }
b429()  { s=$(ts); echo "=== $1 $s"; $D until429 us 7 || true
          $D settle "$s" img-429-us || echo "  not settled"; end "$1" "$s" img-429-us img-429crit-us; }
alat()  { s=$(ts); echo "=== $1 $s"; $D slow us 4 a
          $D settle "$s" img-latcrit-us || echo "  not settled"; end "$1" "$s" img-latency-us img-latcrit-us; }
blat()  { s=$(ts); echo "=== $1 $s"; $D slow us 4 b
          $D settle "$s" img-latency-us || echo "  not settled"; end "$1" "$s" img-latency-us img-latcrit-us; }
acomb() { s=$(ts); echo "=== $1 $s"; $D slow us 4 b & sleep 90; $D until429 us 7 || true; wait
          $D settle "$s" img-latency-us img-429-us || echo "  not settled"; end "$1" "$s" img-latency-us img-latcrit-us img-429-us img-429crit-us; }
b5xx()  { s=$(ts); echo "=== $1 $s"; $D bad us 3 | sort | uniq -c | tr '\n' ' '; echo   # drill: HTTP 400 stands in for 5xx, rule resolves on its own
          $D settle "$s" img-drill-5xx-us || echo "  not settled"; end "$1" "$s" img-drill-5xx-us; }
cprobe(){ s=$(ts); echo "=== $1 $s"; $D rule img-drill-probe-us on; $D traffic us 1   # one HTTP 200 fires the drill
          $D settle "$s" img-drill-probe-us || echo "  not settled"; end "$1" "$s" img-drill-probe-us
          $D rule img-drill-probe-us off; }   # off only after it resolved: a rule disabled while firing never resolves
fpsmoke(){ s=$(ts); echo "=== $1 $s"; $D rule img-smoke-platform-us on; $D traffic us 1
          $D settle "$s" img-smoke-platform-us || echo "  not settled"; end "$1" "$s" img-smoke-platform-us
          $D rule img-smoke-platform-us off; }
fpmix() { s=$(ts); echo "=== $1 $s"; $D rule img-drill-probe-us on; $D rule img-smoke-platform-us on; $D traffic us 1
          $D settle "$s" img-drill-probe-us img-smoke-platform-us || echo "  not settled"; end "$1" "$s" img-drill-probe-us img-smoke-platform-us
          $D rule img-drill-probe-us off; $D rule img-smoke-platform-us off; }

START=$(ts)
ONLY=${ONLY:-a429 blat b5xx alat b429 acomb cprobe fpsmoke fpmix}   # e.g. ONLY="b429 blat b5xx" for the Sev B conditions only
label() { case $1 in a429) echo A-429;; b429) echo B-429;; alat) echo A-latency;; blat) echo B-latency;; acomb) echo A-composite;; b5xx) echo B-5xx;; cprobe) echo C-probe;; fpsmoke) echo FP-smoke;; fpmix) echo FP-mixed;; esac; }
for r in $(seq "${ROUND_FROM:-1}" "$ROUNDS"); do
  for c in $ONLY; do "$c" "R$r-$(label "$c")"; done
done
$D report "$START" "$OUT/suite.local.json"
$D cases "$START"
$D health
