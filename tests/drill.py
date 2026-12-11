"""Lab drills for Galaxy Image incident response. Needs only Python 3.10+ and a signed-in Azure CLI.

  python tests/drill.py health                     probe, metric and rule state
  python tests/drill.py probe us broken|ok         point the probe at an unreachable or the real endpoint
  python tests/drill.py run-probe us               start one probe run now
  python tests/drill.py traffic us 3               send image requests one by one with your own identity
  python tests/drill.py burst us 10                send image requests in parallel to provoke real HTTP 429
  python tests/drill.py rule img-drill-platform-us on|off
  python tests/drill.py threshold img-dur-us 5     change a metric rule threshold (redeploy restores it)
  python tests/drill.py plan on|off                enable or disable the SRE response plan
  python tests/drill.py dedupe 10                  dry-run dedupe window in minutes (60 in production)
  python tests/drill.py clear img-drill-platform-us
  python tests/drill.py settle 2026-12-10T13:30Z img-probe-us
  python tests/drill.py report 2026-12-10T13:30Z [file.json]
"""
import concurrent.futures
import datetime as dt
import json
import os
import shutil
import subprocess
import sys
import time
import urllib.error
import urllib.request

RG = os.environ.get("GALAXY_RG", "rg-sec-galaxy-image")
AGENT = os.environ.get("GALAXY_AGENT", "sre-galaxy-image")
ARM = "https://management.azure.com"
AZ = shutil.which("az.cmd") or shutil.which("az")
LOGIC = "Microsoft.Logic/workflows"
_tokens = {}


def az(*args):
    return subprocess.run([AZ, *args], check=True, capture_output=True, text=True, encoding="utf-8").stdout.strip()


def token(resource=ARM):
    if resource not in _tokens:
        _tokens[resource] = az("account", "get-access-token", "--resource", resource, "--query", "accessToken", "-o", "tsv")
    return _tokens[resource]


def call(method, url, body=None, resource=ARM, timeout=180):
    data = None if body is None else json.dumps(body).encode()
    headers = {"Content-Type": "application/json"}
    if resource:
        headers["Authorization"] = "Bearer " + token(resource)
    for attempt in range(4):
        try:
            with urllib.request.urlopen(urllib.request.Request(url, data, headers, method=method), timeout=timeout) as r:
                text = r.read().decode("utf-8")
                return r.status, json.loads(text) if text.strip() else None
        except urllib.error.HTTPError as e:
            if url.startswith(ARM) and e.code in (429, 502, 503, 504) and attempt < 3:
                time.sleep(5 * (attempt + 1))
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
    status, body = result
    if status >= 300:
        raise SystemExit(f"HTTP {status}: {body}")
    return body


def listing(url):
    rows = []
    while url:
        page = must(call("GET", url))
        rows += page["value"]
        url = page.get("nextLink")
    return rows


def workflow(name):
    return f"{scope()}/{LOGIC}/{name}"


def runs(name, since):
    q = urllib.request.quote(f"startTime ge {since}")
    return listing(f"{workflow(name)}/runs?api-version=2019-05-01&$top=100&$filter={q}")


def outputs(name, run, action):
    status, body = call("GET", f"{workflow(name)}/runs/{run}/actions/{action}?api-version=2019-05-01")
    if status != 200 or body["properties"]["status"] != "Succeeded":
        return None
    link = body["properties"].get("outputsLink")
    return must(call("GET", link["uri"], resource=None)) if link else None


def support_call(name, run):
    """Status and duration of the real Support API call, if this run made one."""
    for action in ("Create_support_ticket", "Raise_severity"):
        status, body = call("GET", f"{workflow(name)}/runs/{run}/actions/{action}?api-version=2019-05-01")
        if status == 200 and body["properties"].get("endTime"):
            p = body["properties"]
            return {"action": action, "status": p["status"], "code": p.get("code"), "seconds": seconds(p["startTime"], p["endTime"])}
    return None


def trigger_body(run):
    link = run["properties"]["trigger"].get("outputsLink")
    return must(call("GET", link["uri"], resource=None)).get("body", {}) if link else {}


def account(region):
    items = listing(f"{scope()}/Microsoft.CognitiveServices/accounts?api-version=2025-06-01")
    return next(a for a in items if a["name"].startswith(f"aif-galaxy-{region}-"))


def image(region):
    url = f"https://{account(region)['name']}.openai.azure.com/openai/v1/images/generations"
    body = {"model": "galaxy-image", "prompt": "a plain gray square", "size": "1024x1024", "quality": "low", "n": 1}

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
    must(call("PATCH", f"{scope()}/Microsoft.Insights/metricAlerts/{name}?api-version=2018-03-01", {"properties": {"enabled": state == "on"}}))
    if state == "off":
        # A disabled rule never resolves its alert, and Case Opener counts every alert that is firing and not closed.
        sub = scope().split("/resourceGroups/")[0]
        for a in alerts("2000"):
            if a["rule"] == name and a["condition"] == "Fired":
                must(call("POST", f"{sub}/providers/Microsoft.AlertsManagement/alerts/{a['guid']}/changestate?api-version=2019-03-01&newState=Closed"))
                print("closed", a["guid"][:8])


def set_threshold(name, value):
    url = f"{scope()}/Microsoft.Insights/metricAlerts/{name}?api-version=2018-03-01"
    rule = must(call("GET", url))
    rule["properties"]["criteria"]["allOf"][0]["threshold"] = float(value)
    must(call("PUT", url, {"location": rule["location"], "tags": rule.get("tags"), "properties": rule["properties"]}))


def alerts(since):
    sub = scope().split("/resourceGroups/")[0]
    url = f"{sub}/providers/Microsoft.AlertsManagement/alerts?api-version=2019-03-01&targetResourceGroup={RG}&timeRange=1d&pageCount=250"
    rows = []
    for a in listing(url):
        e = a["properties"]["essentials"]
        if e["startDateTime"][:16] >= since[:16]:
            rows.append({"fired": e["startDateTime"][:19] + "Z", "rule": e["alertRule"].split("/")[-1], "condition": e["monitorCondition"], "state": e["alertState"], "guid": a["id"].split("/")[-1]})
    return sorted(rows, key=lambda r: r["fired"])


def threads(since):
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
                                   "firedToCaseSec": seconds(b["firedAt"], r["properties"]["startTime"]), "sev": b["sev"], "region": b["region"], "reason": b["reason"],
                                   "outcome": outputs(name, r["name"], "Outcome"), "caseName": outputs(name, r["name"], "Case_name"),
                                   "support": support_call(name, r["name"])})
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
        print(" ", o["workflow"][-4:], o["fired"][11:], o["rule"], "|", o["status"], "|", c.get("sev"), c.get("evidence"), "|", s.get("verdict"), s.get("final"), s.get("caseOutcome"), s.get("followUp"))
    print("TICKETS")
    for t in sorted(out["tickets"], key=lambda t: (t["workflow"], t["started"])):
        print(" ", t["workflow"][-4:], t["started"][11:], f"+{t['firedToCaseSec']}s", t["sev"], t["reason"], t["outcome"], t["status"], t["caseName"], t.get("support") or "")
    print("HTML BASELINE")
    for b in sorted(out["baseline"], key=lambda b: b["started"]):
        print(" ", b["fired"][11:], b["rule"], "| start", b["started"][11:], "end", b["end"][11:], "|", b["status"], b["decision"], (b["created"] or {}) and b["created"].get("name"))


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
    elif cmd == "burst":
        with concurrent.futures.ThreadPoolExecutor(int(rest[1])) as pool:
            for r in pool.map(image(rest[0]), range(int(rest[1]))):
                print(*r)
    elif cmd == "clear":
        clear(*rest)
    elif cmd == "settle":
        settle(*rest)
    elif cmd == "report":
        report(*rest)
        return
    else:
        raise SystemExit(__doc__)
    print(now(), "done:", *argv)


if __name__ == "__main__":
    sys.stdout.reconfigure(encoding="utf-8")
    main(sys.argv[1:])
