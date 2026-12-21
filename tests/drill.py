"""Lab drills and test reports for Galaxy Image incident response. Python 3.10+ and a signed-in Azure CLI.

LAB TOOL. It changes alert rules and workflows, sends real image requests (each one is billed) and can close
Support cases. Point it at a lab resource group (GALAXY_RG), never at production.

State
  health                               probe runs, Foundry request counts, alerts firing now
  report <since> [file.json]           alerts, SRE Agent threads and verdicts, Case Opener and Ticket runs, cases
  cases <since> [close]                Support cases of this pipeline; close shuts only cases whose title has [TEST]

Traffic (real, billed image requests with your own identity)
  traffic us 3                         requests one by one
  burst us 10                          requests in parallel (HTTP 429, but queued successes also turn slow)
  until429 us 12                       requests one by one until exactly 12 got HTTP 429
  slow us 4 b                          4 slow requests a minute apart: b = 11-13 s, a = 19-23 s server time
  bad us 3                             invalid requests (HTTP 400, no image): fires the 5xx drill rule

Rules and alerts
  rule img-drill-platform-us on|off    enable or disable a rule; off also closes its firing alert
  threshold img-dur-us 5               change a threshold; for img-latency/img-latcrit the p95 limit in ms
  close img-429-us img-429crit-us      close alerts of these rules (fired or resolved)
  plan on|off                          enable or disable the SRE response plan
  probe us broken|ok                   point the probe at an unreachable host or back at the endpoint
  run-probe us                         start one probe run now
  dedupe 10                            dedupe window in minutes; refused unless the Ticket workflow is in DRY_RUN

Waiting
  settle <since> img-probe-us          until those rules fired and no Case Opener run is active
  resolved img-429-us                  until those rules are no longer Fired (the next run can fire them again)
  clear img-drill-platform-us          until those rules have no firing alert

A redeploy (scripts/deploy.ps1) restores every rule, threshold and parameter changed here.
"""
import concurrent.futures
import datetime as dt
import json
import re
import os
import shutil
import subprocess
import sys
import time
import urllib.error
import urllib.request

# CUSTOMIZE: point the tool at your lab with environment variables instead of editing these defaults.
RG = os.environ.get("GALAXY_RG", "rg-sec-galaxy-image")
AGENT = os.environ.get("GALAXY_AGENT", "sre-galaxy-image")
DEPLOYMENT = os.environ.get("GALAXY_DEPLOYMENT", "galaxy-image")
ARM = "https://management.azure.com"
AZ = shutil.which("az.cmd") or shutil.which("az")
LOGIC = "Microsoft.Logic/workflows"
_tokens = {}


def az(*args):
    """Run the Azure CLI and return its output."""
    return subprocess.run([AZ, *args], check=True, capture_output=True, text=True, encoding="utf-8").stdout.strip()


def token(resource=ARM):
    if resource not in _tokens:
        _tokens[resource] = az("account", "get-access-token", "--resource", resource, "--query", "accessToken", "-o", "tsv")
    return _tokens[resource]


def call(method, url, body=None, resource=ARM, timeout=180):
    """HTTP call with an Entra token for `resource`. Returns (status, body). Retries ARM throttling and transient errors."""
    data = None if body is None else json.dumps(body).encode()
    headers = {"Content-Type": "application/json"}
    if resource:
        headers["Authorization"] = "Bearer " + token(resource)
    for attempt in range(6):
        try:
            with urllib.request.urlopen(urllib.request.Request(url, data, headers, method=method), timeout=timeout) as r:
                text = r.read().decode("utf-8")
                return r.status, json.loads(text) if text.strip() else None
        except urllib.error.HTTPError as e:
            # 500 too, for reads: the alerts API returns transient InternalServerError
            if url.startswith(ARM) and (e.code in (429, 502, 503, 504) or (e.code == 500 and method == "GET")) and attempt < 5:
                # ARM throttling asks for a pause: honour Retry-After, else back off up to a minute
                wait = int(e.headers.get("Retry-After") or 0) if e.code == 429 else 0
                time.sleep(max(wait, 10 * (attempt + 1)))
                continue
            return e.code, e.read().decode("utf-8", "replace")[:500]


def scope():
    global _scope
    try:
        return _scope
    except NameError:
        _scope = f"{ARM}/subscriptions/{az('account', 'show', '--query', 'id', '-o', 'tsv')}/resourceGroups/{RG}/providers"
        return _scope


def must(result):
    """Body of a successful call; stops the drill on any other status."""
    status, body = result
    if status >= 300 and status != 304:  # 304: the change was already in place
        raise SystemExit(f"HTTP {status}: {body}")
    return body


def listing(url):
    """Every item of a paged ARM list."""
    rows = []
    while url:
        page = must(call("GET", url))
        rows += page["value"]
        url = page.get("nextLink")
    return rows


def workflow(name):
    return f"{scope()}/{LOGIC}/{name}"


def runs(name, since):
    """Runs of a workflow that started at or after `since`."""
    q = urllib.request.quote(f"startTime ge {since}")
    return listing(f"{workflow(name)}/runs?api-version=2019-05-01&$top=100&$filter={q}")


def outputs(name, run, action):
    """Outputs of one action of a run, or None if it did not succeed."""
    status, body = call("GET", f"{workflow(name)}/runs/{run}/actions/{action}?api-version=2019-05-01")
    if status != 200 or body["properties"]["status"] != "Succeeded":
        return None
    link = body["properties"].get("outputsLink")
    return must(call("GET", link["uri"], resource=None)) if link else None


def support_call(name, run):
    """Status and duration of the real Support API call, if this run made one."""
    for action in ("Create_support_ticket", "Create_fallback_ticket", "Raise_severity", "Lower_severity", "Note_review"):
        status, body = call("GET", f"{workflow(name)}/runs/{run}/actions/{action}?api-version=2019-05-01")
        if status == 200 and body["properties"].get("endTime"):
            p = body["properties"]
            return {"action": action, "status": p["status"], "code": p.get("code"), "seconds": seconds(p["startTime"], p["endTime"])}
    return None


def trigger_body(run):
    link = run["properties"]["trigger"].get("outputsLink")
    return must(call("GET", link["uri"], resource=None)).get("body", {}) if link else {}


def account(region):
    """The lab Foundry account of a region (aif-galaxy-<region>-*)."""
    items = listing(f"{scope()}/Microsoft.CognitiveServices/accounts?api-version=2025-06-01")
    return next(a for a in items if a["name"].startswith(f"aif-galaxy-{region}-"))


# Request shapes measured on gpt-image-2.5-flare (server DurationMs): plain/low 6-9 s, detailed/low 11-13 s, detailed/high 19-23 s.
SHAPES = {
    "plain": ("a plain gray square", "low"),
    "b": ("a detailed city street at night with many people", "low"),
    "a": ("a detailed city street at night with many people", "high"),
}


def image(region, shape="plain"):
    """A function that sends one image request of the given shape and returns (time, status, seconds)."""
    url = f"https://{account(region)['name']}.openai.azure.com/openai/v1/images/generations"
    prompt, quality = SHAPES[shape]
    body = {"model": DEPLOYMENT, "prompt": prompt, "size": "1024x1024", "quality": quality, "n": 1}

    def send(_=None):
        start = time.time()
        status, _body = call("POST", url, body, "https://cognitiveservices.azure.com")
        return now(), status, round(time.time() - start, 1)

    token("https://cognitiveservices.azure.com")
    return send


def now():
    return dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def seconds(a, b):
    def parse(s):
        return dt.datetime.fromisoformat(s.replace("Z", "+00:00")[:19] + "+00:00")
    return int((parse(b) - parse(a)).total_seconds())


def set_parameter(name, parameter, value):
    """Change one parameter of a live workflow (a redeploy restores it)."""
    url = f"{workflow(name)}?api-version=2019-05-01"
    w = must(call("GET", url))
    w["properties"]["parameters"][parameter] = {"value": value}
    keep = {k: w["properties"][k] for k in ("state", "definition", "parameters")}
    must(call("PUT", url, {"location": w["location"], "tags": w.get("tags"), "identity": {"type": "SystemAssigned"}, "properties": keep}))


def set_probe(region, state):
    set_parameter(f"la-img-probe-{region}", "endpoint", "https://drill.invalid/" if state == "broken" else f"https://{account(region)['name']}.openai.azure.com/")


def set_dedupe(minutes):
    """Lab only: shorten the window so that one scenario does not swallow the next one's case."""
    for w in listing(f"{scope()}/{LOGIC}?api-version=2019-05-01"):
        if "ticket" in w["name"]:
            live = must(call("GET", f"{workflow(w['name'])}?api-version=2019-05-01"))["properties"]["parameters"]
            if live["dryRun"]["value"] is not True:
                raise SystemExit(f"{w['name']} is not in dry run; refusing to change it")
            set_parameter(w["name"], "dedupeMinutes", int(minutes))


def set_rule(name, state):
    """Enable or disable a metric rule."""
    must(call("PATCH", f"{scope()}/Microsoft.Insights/metricAlerts/{name}?api-version=2018-03-01", {"properties": {"enabled": state == "on"}}))
    if state == "off":
        # A disabled rule never resolves its alert, and Case Opener counts every alert that is firing and not closed.
        sub = scope().split("/resourceGroups/")[0]
        for a in alerts("2000"):
            if a["rule"] == name and a["condition"] == "Fired" and a["state"] != "Closed":
                must(call("POST", f"{sub}/providers/Microsoft.AlertsManagement/alerts/{a['guid']}/changestate?api-version=2019-03-01&newState=Closed"))
                print("closed", a["guid"][:8])


def set_threshold(name, value):
    """Metric rules: the threshold. Log rules (img-latency, img-latcrit): the p95 limit in ms inside the query."""
    url = f"{scope()}/Microsoft.Insights/metricAlerts/{name}?api-version=2018-03-01"
    status, rule = call("GET", url)
    if status == 200:
        rule["properties"]["criteria"]["allOf"][0]["threshold"] = float(value)
    else:
        url = f"{scope()}/Microsoft.Insights/scheduledQueryRules/{name}?api-version=2023-12-01"
        rule = must(call("GET", url))
        c = rule["properties"]["criteria"]["allOf"][0]
        c["query"] = re.sub(r"p95 > \d+", f"p95 > {int(value)}", c["query"])
    must(call("PUT", url, {"location": rule["location"], "tags": rule.get("tags"), "properties": rule["properties"]}))


def close_alerts(*rules):
    """Close the firing alerts of real rules between scenarios without disabling the rules."""
    sub = scope().split("/resourceGroups/")[0]
    for a in alerts("2000"):
        if a["rule"] in rules and a["state"] != "Closed":  # resolved ones too: Azure SRE Agent folds the next firing into a resolved alert's thread
            must(call("POST", f"{sub}/providers/Microsoft.AlertsManagement/alerts/{a['guid']}/changestate?api-version=2019-03-01&newState=Closed"))
            print("closed", a["rule"], a["guid"][:8])


def alerts(since):
    """Alerts of this resource group that started at or after `since` (last 24 hours)."""
    sub = scope().split("/resourceGroups/")[0]
    url = f"{sub}/providers/Microsoft.AlertsManagement/alerts?api-version=2019-03-01&targetResourceGroup={RG}&timeRange=1d&pageCount=250"
    rows = []
    for a in listing(url):
        e = a["properties"]["essentials"]
        if e["startDateTime"][:16] >= since[:16]:
            rows.append({"fired": e["startDateTime"][:19] + "Z", "rule": e["alertRule"].split("/")[-1], "condition": e["monitorCondition"], "state": e["alertState"], "guid": a["id"].split("/")[-1]})
    return sorted(rows, key=lambda r: r["fired"])


def threads(since):
    """SRE Agent incident threads created at or after `since`, with the verdict line of the last answer."""
    agent = must(call("GET", f"{scope()}/Microsoft.App/agents/{AGENT}?api-version=2025-05-01-preview"))
    body = must(call("GET", agent["properties"]["agentEndpoint"].rstrip("/") + "/api/v1/threads", resource="https://azuresre.dev"))
    rows = []
    for t in body.get("value", []):
        if t.get("source") != "Incident" or (t.get("createdTimestamp") or "")[:16] < since[:16]:
            continue
        last = t.get("lastMessage") or {}
        text = last.get("text") or ""
        verdict = text.split("GALAXY_VERDICT_V1:")[-1].strip() if "GALAXY_VERDICT_V1:" in text else None
        rows.append({"created": t["createdTimestamp"][:19] + "Z", "title": t.get("title"), "last": (last.get("timeStamp") or "")[:19] + "Z", "verdict": verdict, "text": text, "id": t.get("id")})
    return sorted(rows, key=lambda r: r["created"])


def report(since, path=None):
    """Everything one test run produced, printed and optionally saved as JSON."""
    out = {"since": since, "collected": now(), "alerts": alerts(since), "threads": threads(since), "openers": [], "tickets": [], "baseline": []}
    names = [w["name"] for w in listing(f"{scope()}/{LOGIC}?api-version=2019-05-01")]
    for name in sorted(n for n in names if "opener" in n or "baseline" in n):
        for r in runs(name, since):
            e = trigger_body(r).get("data", {}).get("essentials", {})
            if e.get("monitorCondition") != "Fired":
                continue
            p = r["properties"]
            row = {"workflow": name, "rule": e["alertRule"], "fired": e["firedDateTime"][:19] + "Z", "started": p["startTime"][:19] + "Z", "status": p["status"], "run": r["name"]}
            row["waitStart"] = p.get("waitEndTime", p["startTime"])[:19] + "Z"
            if "baseline" in name:
                row["decision"] = outputs(name, r["name"], "Decision")
                row["created"] = outputs(name, r["name"], "Create_ticket")
                row["end"] = (p.get("endTime") or "")[:19]
                out["baseline"].append(row)
            else:
                row["classified"] = outputs(name, r["name"], "Classified")
                row["result"] = outputs(name, r["name"], "Result")
                out["openers"].append(row)
    for name in sorted(n for n in names if "ticket" in n):
        for r in runs(name, since):
            b = trigger_body(r)
            out["tickets"].append({"workflow": name, "status": r["properties"]["status"], "started": r["properties"]["startTime"][:19] + "Z",
                                   "firedToCaseSec": seconds(b["firedAt"], r["properties"]["startTime"]), "sev": b["sev"], "region": b["region"], "reason": b["reason"], "action": b.get("action", "open"),
                                   "outcome": outputs(name, r["name"], "Outcome"), "caseName": outputs(name, r["name"], "Case_name"),
                                   "support": support_call(name, r["name"])})
    out["cases"] = cases(since)
    if path:
        with open(path, "w", encoding="utf-8", newline="\n") as f:
            json.dump(out, f, ensure_ascii=False, indent=1)
            f.write("\n")
    print("ALERTS")
    for a in out["alerts"]:
        print(" ", a["fired"], a["rule"], a["condition"], a["guid"][:8])
    print("AGENT")
    for t in out["threads"]:
        print(" ", t["created"], "->", t["last"], t["title"], t["verdict"])
    print("OPENERS")
    for o in sorted(out["openers"], key=lambda o: (o["workflow"], o["fired"])):
        c, s = o["classified"] or {}, o["result"] or {}
        print(" ", o["workflow"][-4:], o["fired"][11:], o["rule"], "|", o["status"], "|", c.get("sev"), c.get("evidence"), "|", s.get("verdict"), s.get("agentSev"), s.get("final"), s.get("caseOutcome"), s.get("followUp"), s.get("followUpOutcome", ""))
    print("TICKETS")
    for t in sorted(out["tickets"], key=lambda t: (t["workflow"], t["started"])):
        print(" ", t["workflow"][-4:], t["started"][11:], f"+{t['firedToCaseSec']}s", t["action"], t["sev"], t["reason"], t["outcome"], t["status"], t["caseName"], t.get("support") or "")
    print("HTML BASELINE")
    for b in sorted(out["baseline"], key=lambda b: b["started"]):
        print(" ", b["fired"][11:], b["rule"], "| start", b["started"][11:], "end", b["end"][11:], "|", b["status"], b["decision"], (b["created"] or {}) and b["created"].get("name"))


def cases(since, close=None):
    """Real Support cases opened by the Ticket workflow since `since`, with severity, status and the notes it added.

    close shuts only cases whose title carries [TEST] (deployed with -TestNote), never a real incident's case.
    """
    sub = scope().split("/resourceGroups/")[0]
    q = urllib.request.quote(f"createdDate ge {since}")
    rows = []
    for t in listing(f"{sub}/providers/Microsoft.Support/supportTickets?api-version=2024-04-01&$filter={q}"):
        if not t["name"].startswith("galaxy-image-"):
            continue
        p = t["properties"]
        notes = [c["properties"].get("subject") for c in listing(f"{ARM}{t['id']}/communications?api-version=2024-04-01")
                 if (c["properties"].get("subject") or "").startswith("Automated triage")]
        rows.append({"name": t["name"], "title": p.get("title"), "severity": p.get("severity"), "status": p.get("status"),
                     "created": p.get("createdDate"), "modified": p.get("modifiedDate"), "notes": notes})
        if close == "close" and p.get("status") != "Closed" and (p.get("title") or "").startswith("[TEST]"):
            must(call("PATCH", f"{ARM}{t['id']}?api-version=2024-04-01", {"status": "closed"}))
            rows[-1]["closedByDrill"] = now()
    for r in rows:
        print("case", r["name"], r["severity"], r["status"], r["notes"], "closed now" if r.get("closedByDrill") else "")
    return rows


def resolved(*rules):
    """Wait until no alert of these rules is still Fired, so the next scenario can fire them again."""
    limit = time.time() + 1200
    while time.time() < limit:
        _tokens.clear()
        left = {a["rule"] for a in alerts("2000") if a["rule"] in rules and a["condition"] == "Fired"}
        if not left:
            print("resolved", *rules)
            return
        time.sleep(30)
    print("still fired after 20 min:", *left)


def settle(since, *rules):
    """Wait until every named rule fired after `since` and no Case Opener run is still active."""
    names = [w["name"] for w in listing(f"{scope()}/{LOGIC}?api-version=2019-05-01") if "opener" in w["name"] or "baseline" in w["name"]]
    limit = time.time() + 2400
    while time.time() < limit:
        _tokens.clear()
        fired = {a["rule"] for a in alerts(since)}
        if fired.issuperset(rules):
            time.sleep(60)
            if not any(r["properties"]["status"] in ("Running", "Waiting") for n in names for r in runs(n, since)):
                return
        time.sleep(20)
    raise SystemExit(f"not settled; fired: {fired}")


def clear(*rules):
    """Wait until none of the named rules has a firing alert."""
    limit = time.time() + 2400
    while time.time() < limit:
        _tokens.clear()
        firing = {a["rule"] for a in alerts("2000") if a["condition"] == "Fired"} & set(rules)
        if not firing:
            return
        time.sleep(20)
    raise SystemExit(f"still firing: {firing}")


def health():
    """Probe runs, Foundry request counts by status code and alerts firing now (last 30 minutes)."""
    since = (dt.datetime.now(dt.timezone.utc) - dt.timedelta(minutes=30)).strftime("%Y-%m-%dT%H:%M:%SZ")
    for region in ("us", "eu"):
        for r in runs(f"la-img-probe-{region}", since):
            p = r["properties"]
            print("probe", region, p["startTime"][:19], p["status"], (p.get("error") or {}).get("code"), f"{seconds(p['startTime'], p['endTime'])}s" if p.get("endTime") else "")
        url = f"{ARM}{account(region)['id']}/providers/Microsoft.Insights/metrics?api-version=2018-01-01&metricnames=ModelRequests&interval=PT30M&timespan={since}/{now()}&$filter=" + urllib.request.quote("StatusCode eq '*'")
        for s in must(call("GET", url))["value"][0]["timeseries"]:
            print("metric", region, s["metadatavalues"][0]["value"], sum(d.get("total", 0) for d in s["data"]))
    print("fired now:", [a["rule"] for a in alerts("2000") if a["condition"] == "Fired" and a["state"] != "Closed"])


def main(argv):
    if not argv:
        raise SystemExit(__doc__)
    cmd, rest = argv[0], argv[1:]
    if cmd == "health":
        health()
    elif cmd == "probe":
        set_probe(*rest)
    elif cmd == "dedupe":
        set_dedupe(*rest)
    elif cmd == "run-probe":
        must(call("POST", f"{workflow('la-img-probe-' + rest[0])}/triggers/every/run?api-version=2019-05-01"))
    elif cmd == "rule":
        set_rule(*rest)
    elif cmd == "threshold":
        set_threshold(*rest)
    elif cmd == "plan":
        az("sre", "response-plan", "enable" if rest[0] == "on" else "disable", "-g", RG, "--agent-name", AGENT, "-n", "img-case-signals")
    elif cmd == "traffic":
        send = image(rest[0])
        for _ in range(int(rest[1])):
            print(*send())
    elif cmd == "bad":
        # Invalid size: HTTP 400 in under a second, no capacity used. Stand-in for 5xx in the img-drill-5xx drill.
        url = f"https://{account(rest[0])['name']}.openai.azure.com/openai/v1/images/generations"
        token("https://cognitiveservices.azure.com")
        for _ in range(int(rest[1])):
            print(*call("POST", url, {"model": "galaxy-image", "prompt": "x", "size": "7x7", "n": 1}, "https://cognitiveservices.azure.com")[:1], flush=True)
    elif cmd == "slow":
        send = image(rest[0], rest[2])
        for i in range(int(rest[1])):
            print(*send(), flush=True)
            if i < int(rest[1]) - 1:
                time.sleep(60)
    elif cmd == "resolved":
        resolved(*rest)
    elif cmd == "until429":
        # Exactly `target` HTTP 429 responses, one request at a time. A concurrent burst queues the requests that get through,
        # so they also cross the latency limits and the run turns into a composite Sev A.
        send, codes = image(rest[0]), {}
        while codes.get(429, 0) < int(rest[1]):
            _, status, sec = send()
            codes[status] = codes.get(status, 0) + 1
            codes.setdefault("maxSec", 0)
            codes["maxSec"] = max(codes["maxSec"], sec if status == 200 else 0)
        print("codes", codes, flush=True)
    elif cmd == "burst":
        with concurrent.futures.ThreadPoolExecutor(int(rest[1])) as pool:
            for r in pool.map(image(rest[0]), range(int(rest[1]))):
                print(*r)
    elif cmd == "clear":
        clear(*rest)
    elif cmd == "settle":
        settle(*rest)
    elif cmd == "cases":
        cases(*rest)
    elif cmd == "close":
        close_alerts(*rest)
    elif cmd == "report":
        report(*rest)
        return
    else:
        raise SystemExit(__doc__)
    print(now(), "done:", *argv)


if __name__ == "__main__":
    sys.stdout.reconfigure(encoding="utf-8")
    main(sys.argv[1:])
