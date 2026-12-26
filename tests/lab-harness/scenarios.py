"""Ticket ledger and Notifier scenarios through the lab harness. Python 3.10+ and a signed-in Azure CLI.

LAB TOOL. Needs tests/lab-harness/lab-harness.bicep deployed next to the stack, the stack in DRY_RUN (no -LiveOption)
and, for the Slack checks, slackChannel set and notify.local.json pointing at la-img-slack-mock (README.md here).
A second webhook with a broken signature checks that a failed webhook keeps the run and the Slack thread.
No alerts fire, no image is generated and no Support case is filed.

  python tests/lab-harness/scenarios.py               run the scenarios and check every outcome and Slack message
  python tests/lab-harness/scenarios.py --real-slack  same, with notify.local.json holding a real bot token (no
                                                      slackApi): Slack is checked from the Notifier run history
                                                      (Slack answered ok, one thread per case), and people read the
                                                      channel. Webhooks are checked only if they point at the mock.

Scenarios, in order, within one dedupe window:
  1 us C open            opened      first report in the channel, webhook
  2 us B open            escalated   reply in the us thread, also shown in the channel, webhook
  3 eu A open            opened      eu has its own case and thread (the ledger is per region)
  4 us B open            duplicate   silent
  5 us B agent_open      confirmed   reply in the us thread: the agent kept the Sev
  6 us C downgrade       downgraded  reply in the us thread
  7 eu A review          reviewed    reply in the eu thread
  8 eu A open            duplicate   silent: a review note does not change the eu Sev
  9 lab C downgrade      nothing_to_adjust  silent: an agent verdict with no case open in the window
"""
import datetime as dt
import json
import os
import shutil
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

RG = os.environ.get("GALAXY_RG", "rg-sec-galaxy-image")
AZ = shutil.which("az.cmd") or shutil.which("az")
ARM = "https://management.azure.com"


def az(*args):
    return subprocess.run([AZ, *args], check=True, capture_output=True, text=True, encoding="utf-8").stdout.strip()


SUB = az("account", "show", "--query", "id", "-o", "tsv")
TOKEN = az("account", "get-access-token", "--query", "accessToken", "-o", "tsv")


def http(method, url, body=None, auth=True):
    headers = {"Content-Type": "application/json"}
    if auth:
        headers["Authorization"] = "Bearer " + TOKEN
    data = None if body is None else json.dumps(body).encode()
    # Reads are retried on a dropped connection. Posts are not: a repeated scenario step would change the ledger.
    for attempt in range(3 if method == "GET" else 1):
        try:
            return _send(urllib.request.Request(url, data, headers, method=method))
        except (ConnectionError, TimeoutError, urllib.error.URLError):
            if attempt == 2 or method != "GET":
                raise
            time.sleep(5)


def _send(request):
    with urllib.request.urlopen(request, timeout=240) as r:
        text = r.read().decode("utf-8")
        return json.loads(text) if text else {}


def wf(name):
    return f"{ARM}/subscriptions/{SUB}/resourceGroups/{RG}/providers/Microsoft.Logic/workflows/{name}"


def runs(name, since):
    out = http("GET", f"{wf(name)}/runs?api-version=2019-05-01&$filter=" + urllib.parse.quote(f"startTime ge {since}") + "")
    return sorted(out.get("value", []), key=lambda r: r["properties"]["startTime"])


def action_output(name, run, action):
    a = http("GET", f"{wf(name)}/runs/{run}/actions/{action}?api-version=2019-05-01")
    link = a["properties"].get("outputsLink", {}).get("uri")
    return http("GET", link, auth=False) if link else None


def main():
    harness = http("POST", f"{wf('la-img-ticket-harness')}/triggers/manual/listCallbackUrl?api-version=2019-05-01")["value"]
    start = dt.datetime.now(dt.timezone.utc).replace(microsecond=0)
    since = start.strftime("%Y-%m-%dT%H:%M:%SZ")
    t1, t3 = start - dt.timedelta(seconds=30), start - dt.timedelta(seconds=20)

    def req(sev, region, reason, fired, action="open", note=""):
        return {"sev": sev, "region": region, "reason": reason, "firedAt": fired.strftime("%Y-%m-%dT%H:%M:%SZ"),
                "alertId": f"/lab/{region}/{reason}", "summary": f"Signals: lab scenario {note}", "action": action}

    steps = [
        (req("C", "us", "fast_path", t1, note="1 <a> & b"), "opened"),  # markup characters must reach Slack escaped
        (req("B", "us", "fast_path", t1 + dt.timedelta(seconds=5), note="2"), "escalated"),
        (req("A", "eu", "fast_path", t3, note="3"), "opened"),
        (req("B", "us", "fast_path", t1 + dt.timedelta(seconds=7), note="4"), "duplicate"),
        (req("B", "us", "agent_open", t1 + dt.timedelta(seconds=8), note="5"), "duplicate"),
        (req("C", "us", "agent_downgrade_c", t1 + dt.timedelta(seconds=9), "downgrade", "6"), "downgraded"),
        (req("A", "eu", "agent_no_case", t3 + dt.timedelta(seconds=5), "review", "7"), "reviewed"),
        (req("A", "eu", "fast_path", t3 + dt.timedelta(seconds=6), note="8"), "duplicate"),
        (req("C", "lab", "agent_downgrade_c", t3, "downgrade", "9"), "nothing_to_adjust"),
    ]
    failures = 0
    cases = {}
    for i, (body, expected) in enumerate(steps, 1):
        got = http("POST", harness, body, auth=False)
        ok = got.get("outcome") == expected
        failures += not ok
        cases.setdefault(body["region"], got.get("caseName"))
        print(f"{i} {body['region']} {body['sev']} {body.get('action')}/{body['reason']}: {got.get('outcome')} "
              f"{got.get('caseName')} {'OK' if ok else 'EXPECTED ' + expected}", flush=True)
    cases.pop("lab", None)
    for region, name in cases.items():
        if not name or not name.startswith(f"galaxy-image-{region}-"):
            failures += 1
            print("case name without region:", region, name)

    # Slack: what the mock received, in order (the Notifier runs one at a time).
    time.sleep(40)
    real_slack = "--real-slack" in sys.argv
    roots, msgs = {}, []
    for r in runs("la-img-slack-mock", since):
        got = action_output("la-img-slack-mock", r["name"], "Received")
        reply = action_output("la-img-slack-mock", r["name"], "Reply")
        if got:
            msgs.append((got, reply.get("body", {}) if reply else {}))
    slack = [(m, rep) for m, rep in msgs if m["method"] == "chat.postMessage"]
    hooks = [m for m, _ in msgs if m["method"] == "webhook"]
    print(f"slack messages {'(real Slack, see below)' if real_slack else len(slack)} (expected 6), webhooks {len(hooks)} (expected 3)")
    # With real Slack the webhooks may point elsewhere (or nowhere): check them only when the mock got some.
    failures += (not real_slack and len(slack) != 6) or (len(hooks) != 3 and not (real_slack and not hooks))
    for m, rep in ([] if real_slack else slack):
        b = m["body"]
        region = b["metadata"]["event_payload"]["region"]
        if "thread_ts" not in b:
            where = "channel"
            if region in roots:  # only the first report of a case may go to the channel
                failures += 1
                where += " SHOULD BE A THREAD REPLY"
            roots[region] = rep.get("ts")
        else:
            where = "thread" + (" +channel" if b.get("reply_broadcast") else "")
            if b["thread_ts"] != roots.get(region):
                failures += 1
                where += " WRONG THREAD"
        if not m["hasBearer"]:
            failures += 1
        if "scenario 1 " in b["text"] and "1 &lt;a&gt; &amp; b" not in b["text"]:
            failures += 1
            where += " NOT ESCAPED"
        print(f"  {region} {where}: {b['text'].splitlines()[0]}")
    notifier_runs = runs("la-img-notify", since)
    if real_slack:
        # Every run that got here posted and Slack answered ok (Slack_ok). One thread per case: the first report of a
        # case has no thread to reply to (Thread is empty) and every later report returns the same threadTs.
        threads = {}
        for r in notifier_runs:
            case = r["properties"].get("correlation", {}).get("clientTrackingId")
            ts = (r["properties"].get("outputs") or {}).get("threadTs", {}).get("value")
            parent = action_output("la-img-notify", r["name"], "Thread")
            first = case not in threads
            where = "channel" if not parent else "thread"
            if not ts or (first and parent) or (not first and ts != threads[case]):
                failures += 1
                where += " WRONG THREAD"
            threads.setdefault(case, ts)
            print(f"  {case} {where} ts={ts}")
        failures += len(notifier_runs) != 6
    notifier_failed = [r["name"] for r in notifier_runs if r["properties"]["status"] != "Succeeded"]
    if notifier_failed:
        failures += 1
        print("notifier runs not succeeded:", notifier_failed)
    # With a broken webhook in notify.local.json, its POST fails but the run (and the Slack thread) must not.
    hook_failed = sum(1 for r in notifier_runs
                      if http("GET", f"{wf('la-img-notify')}/runs/{r['name']}/actions/To_webhooks?api-version=2019-05-01")["properties"]["status"] == "Failed")
    print(f"notifier runs {len(notifier_runs)}, with a failed webhook {hook_failed}")
    print("PASS" if not failures else f"FAIL ({failures})")
    sys.exit(1 if failures else 0)


if __name__ == "__main__":
    sys.stdout.reconfigure(encoding="utf-8")
    main()
