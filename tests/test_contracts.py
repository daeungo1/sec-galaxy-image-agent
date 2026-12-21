#!/usr/bin/env python3
"""Contract tests: the files that must agree with each other (docs/customization.md, section 3).

  1. Alert rule names (infra/modules/alerts.bicep) <-> signal map (infra/main.bicep) <-> Case Opener groups
     (logicapp/case-opener.json) <-> agent skill (sre-agent/skills/image-incident-triage/SKILL.md)
  2. Ticket workflow: regional dedupe ledger, PATCH fallbacks, secure data, the call to the Notifier
  3. Notifier: answers first, keeps secrets out of run history, never fails a case decision

The LogicSimulationTests mirror the Sev table and the ledger in Python. They state the intended behaviour; they do not
run the Logic Apps expressions, which only a lab run checks (tests/README.md).

Run: python -m unittest -v tests/test_contracts.py
"""

from __future__ import annotations

import json
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

CASE_GROUPS = {"probe", "reach", "platform", "latency", "latencyCrit", "quota", "quotaCrit"}
CORE_SIGNALS = {"probe", "reach", "5xx", "avr", "dur", "latency", "latcrit", "429", "429crit", "5xxrate", "429rate", "429critrate"}
ALLOWED_VERDICTS = ("open", "downgrade_b", "downgrade_c", "no_case", "insufficient_evidence")


def classify_sev(evidence: set[str]) -> str:
    """Exact mirror of logicapp/case-opener.json Set_sev."""
    if not evidence:
        return "NONE"
    expanded = set(evidence)
    if "latencyCrit" in evidence:
        expanded.add("latency")
    if "quotaCrit" in evidence:
        expanded.add("quota")
    distinct = expanded & {"probe", "reach", "platform", "latency", "quota"}
    if "latencyCrit" in evidence or "quotaCrit" in evidence or len(distinct) >= 2:
        return "A"
    if evidence & {"platform", "latency", "latencyCrit", "quota", "quotaCrit"}:
        return "B"
    if evidence & {"probe", "reach"}:
        return "C"
    return "NONE"


def simulate_ticket_ledger(
    ledger: list[str],
    *,
    region: str,
    sev: str,
    fired_at: str,
    action: str = "open",
    service: str = "galaxy-image",
) -> tuple[str, str, str]:
    """Exact mirror of logicapp/case-ticket.json region-scoped dedupe ledger.

    `ledger` is newest-first clientTrackingId entries of Succeeded runs in the window.
    Returns (outcome, case_name, tracking_id).
    """
    reg = region.lower()
    ts = re.sub(r"[^0-9]", "", fired_at)[:14]
    new_case_name = f"{service}-{reg}-{ts}"
    tracking_id = (
        f"note:{reg}:{new_case_name}"
        if action == "review"
        else f"case:{reg}:{sev}:{new_case_name}"
    )

    prefix = f"case:{reg}:"
    case_states = [entry for entry in ledger if entry.startswith(prefix)]
    ranks = "CBA"

    if action == "open":
        if not case_states:
            outcome = "opened"
        else:
            current_sev = case_states[0].split(":")[2]
            outcome = "escalated" if ranks.index(sev) > ranks.index(current_sev) else "duplicate"
    else:
        if not case_states:
            outcome = "nothing_to_adjust"
        elif action == "review":
            outcome = "reviewed"
        else:
            current_sev = case_states[0].split(":")[2]
            outcome = "downgraded" if ranks.index(sev) < ranks.index(current_sev) else "duplicate"

    case_name = new_case_name if outcome == "opened" else (
        case_states[-1].split(":")[-1] if case_states else new_case_name
    )
    return outcome, case_name, tracking_id


def parse_main_bicep_kinds() -> dict[str, str]:
    text = (ROOT / "infra/main.bicep").read_text(encoding="utf-8")
    m = re.search(r"var kinds\s*=\s*\[(.*?)\n\]", text, re.S)
    assert m, "var kinds block not found in infra/main.bicep"
    return {
        prefix: group
        for prefix, group in re.findall(r"prefix:\s*'([^']+)'\s*,\s*group:\s*'([^']+)'", m.group(1))
    }


def parse_alerts_bicep_prefixes() -> set[str]:
    text = (ROOT / "infra/modules/alerts.bicep").read_text(encoding="utf-8")
    names = set(re.findall(r"name:\s*'(img-[a-z0-9-]+)-\$\{", text))
    # Include literal drill/smoke rules targeting -us
    for literal in re.findall(r"name:\s*'(img-(?:drill|smoke)-[a-z0-9-]+)-us'", text):
        names.add(literal)
    return {n for n in names if n != "img-hb" and not n.startswith("img-hb-")}


class ThreeWayContractTests(unittest.TestCase):
    def test_alerts_and_main_bicep_signals_in_sync(self) -> None:
        kinds = parse_main_bicep_kinds()
        alert_prefixes = parse_alerts_bicep_prefixes()
        missing_in_main = alert_prefixes - set(kinds.keys())
        self.assertEqual(
            missing_in_main,
            set(),
            f"Alert rules missing from infra/main.bicep signal map: {sorted(missing_in_main)}",
        )
        self.assertEqual(set(kinds.values()), CASE_GROUPS)

    def test_case_opener_handles_all_evidence_groups(self) -> None:
        opener = json.loads((ROOT / "logicapp/case-opener.json").read_text(encoding="utf-8"))
        is_case_expr = opener["actions"]["Is_case_signal"]["expression"]
        for group in CASE_GROUPS:
            self.assertIn(f"'{group}'", is_case_expr, f"Is_case_signal missing group '{group}'")
        set_sev_expr = opener["actions"]["Is_case_signal"]["actions"]["Correlate"]["actions"]["Set_sev"]["inputs"]["value"]
        for group in CASE_GROUPS:
            self.assertIn(f"'{group}'", set_sev_expr, f"Set_sev missing group '{group}'")

    def test_baseline_bicep_maps_all_non_platform_groups(self) -> None:
        text = (ROOT / "tests/html-baseline/baseline.bicep").read_text(encoding="utf-8")
        m = re.search(r"var documentKinds\s*=\s*\{([^}]+)\}", text)
        self.assertIsNotNone(m, "documentKinds not found in baseline.bicep")
        mapped = set(re.findall(r"([A-Za-z0-9_]+)\s*:", m.group(1)))
        expected = CASE_GROUPS - {"platform"}
        self.assertEqual(mapped, expected)

    def test_skill_and_agent_match_signals_verdicts_and_safety(self) -> None:
        skill = (ROOT / "sre-agent/skills/image-incident-triage/SKILL.md").read_text(encoding="utf-8")
        # The subagent instructions live in INSTRUCTIONS.md; deploy-sre-agent.ps1 uploads them in place of the json value.
        agent = {"instructions": (ROOT / "sre-agent/agents/INSTRUCTIONS.md").read_text(encoding="utf-8")}
        settings = json.loads((ROOT / "sre-agent/agents/image-incident-commander.json").read_text(encoding="utf-8"))
        self.assertIn("INSTRUCTIONS.md", settings["instructions"])
        self.assertIn("sre-agent/agents/INSTRUCTIONS.md", (ROOT / "scripts/deploy-sre-agent.ps1").read_text(encoding="utf-8"))
        # A Sev set by a person is re-checked like a rule Sev, and the agent never raises it.
        self.assertIn("A person may also have set the case Sev", agent["instructions"])
        self.assertIn("You can never raise the Sev", agent["instructions"])
        for sig in CORE_SIGNALS:
            self.assertIn(f"`{sig}`", skill, f"SKILL.md missing signal `{sig}`")
        for verdict in ALLOWED_VERDICTS:
            self.assertIn(verdict, skill, f"SKILL.md missing verdict `{verdict}`")
            self.assertIn(verdict, agent["instructions"], f"agent instructions missing verdict `{verdict}`")

        # Safety rules that keep a failed lookup from dismissing a real alert
        self.assertIn("Never run `az monitor log-analytics query`", skill)
        self.assertIn("Checked and empty", skill)
        self.assertIn("Not checked", skill)
        self.assertIn("GALAXY_VERDICT_V1:", agent["instructions"])
        self.assertIn("insufficient_evidence, never no_case or a downgrade", agent["instructions"])


class CaseTicketHardeningTests(unittest.TestCase):
    def setUp(self) -> None:
        self.ticket = json.loads((ROOT / "logicapp/case-ticket.json").read_text(encoding="utf-8"))
        self.raw = (ROOT / "logicapp/case-ticket.json").read_text(encoding="utf-8")

    def test_region_scoped_tracking_id_and_no_fixed_offset(self) -> None:
        tracking = self.ticket["triggers"]["manual"]["correlation"]["clientTrackingId"]
        self.assertIn("toLower(triggerBody()?['region'])", tracking)
        self.assertIn("concat('case:', toLower(triggerBody()?['region']), ':'", tracking)
        self.assertIn("concat('note:', toLower(triggerBody()?['region']), ':')", tracking)

        case_states_where = self.ticket["actions"]["Case_states"]["inputs"]["where"]
        self.assertIn("concat('case:', toLower(triggerBody()?['region']), ':')", case_states_where)

        outcome_expr = self.ticket["actions"]["Outcome"]["inputs"]
        self.assertNotIn("substring(string(first(body('Case_states'))), 5, 1)", outcome_expr)
        self.assertIn("split(string(first(body('Case_states'))), ':')[2]", outcome_expr)

        case_name_expr = self.ticket["actions"]["Case_name"]["inputs"]
        self.assertIn("toLower(triggerBody()?['region'])", case_name_expr)
        # nothing_to_adjust has no case in the window: split() of a null would fail the run (found in the lab).
        self.assertIn("split(coalesce(last(body('Case_states')), ''), ':')", case_name_expr)

    def test_patch_failure_fallbacks_and_terminate_failed(self) -> None:
        cases = self.ticket["actions"]["Write_case"]["else"]["actions"]["Write_support"]["cases"]

        esc = cases["Escalated"]["actions"]
        self.assertIn("Note_escalation_fallback", esc)
        self.assertEqual(esc["Note_escalation_fallback"]["inputs"]["method"], "PUT")
        self.assertIn("/communications/", esc["Note_escalation_fallback"]["inputs"]["uri"])
        self.assertEqual(esc["Note_escalation_fallback"]["runAfter"]["Raise_severity"], ["Failed", "TimedOut"])
        self.assertIn("Escalation_patch_failed", esc)
        self.assertEqual(esc["Escalation_patch_failed"]["type"], "Terminate")
        self.assertEqual(esc["Escalation_patch_failed"]["inputs"]["runStatus"], "Failed")

        dng = cases["Downgraded"]["actions"]
        self.assertIn("Note_downgrade_fallback", dng)
        self.assertEqual(dng["Note_downgrade_fallback"]["inputs"]["method"], "PUT")
        self.assertIn("/communications/", dng["Note_downgrade_fallback"]["inputs"]["uri"])
        self.assertEqual(dng["Note_downgrade_fallback"]["runAfter"]["Lower_severity"], ["Failed", "TimedOut"])
        self.assertIn("Downgrade_patch_failed", dng)
        self.assertEqual(dng["Downgrade_patch_failed"]["type"], "Terminate")
        self.assertEqual(dng["Downgrade_patch_failed"]["inputs"]["runStatus"], "Failed")

    def test_secure_data_masking_on_support_calls(self) -> None:
        cases = self.ticket["actions"]["Write_case"]["else"]["actions"]["Write_support"]["cases"]
        opened = cases["Opened"]["actions"]
        self.assertEqual(
            opened["Create_support_ticket"]["runtimeConfiguration"]["secureData"]["properties"],
            ["inputs", "outputs"],
        )
        fallback = opened["Ticket_missing"]["actions"]["Critical_rejected"]["actions"]["Create_fallback_ticket"]
        self.assertEqual(
            fallback["runtimeConfiguration"]["secureData"]["properties"],
            ["inputs", "outputs"],
        )
        for branch_name, action_name in (
            ("Escalated", "Note_escalation_fallback"),
            ("Downgraded", "Note_downgrade"),
            ("Downgraded", "Note_downgrade_fallback"),
            ("Reviewed", "Note_review"),
        ):
            action = cases[branch_name]["actions"][action_name]
            self.assertEqual(
                action["runtimeConfiguration"]["secureData"]["properties"],
                ["inputs", "outputs"],
                f"Missing secureData masking on {branch_name}.{action_name}",
            )

    def test_no_unsupported_regex_functions_in_logic_apps(self) -> None:
        forbidden = re.compile(r"\b(regex|isMatch|matchRegex|replaceRegex)\s*\(", re.I)
        for wf in (ROOT / "logicapp").glob("*.json"):
            content = wf.read_text(encoding="utf-8")
            self.assertIsNone(forbidden.search(content), f"Unsupported regex function in {wf.name}")


class LogicSimulationTests(unittest.TestCase):
    def test_sev_classification_matrix(self) -> None:
        self.assertEqual(classify_sev(set()), "NONE")
        self.assertEqual(classify_sev({"probe"}), "C")
        self.assertEqual(classify_sev({"reach"}), "C")
        self.assertEqual(classify_sev({"platform"}), "B")
        self.assertEqual(classify_sev({"latency"}), "B")
        self.assertEqual(classify_sev({"quota"}), "B")
        self.assertEqual(classify_sev({"latencyCrit"}), "A")
        self.assertEqual(classify_sev({"quotaCrit"}), "A")
        self.assertEqual(classify_sev({"probe", "reach"}), "A")
        self.assertEqual(classify_sev({"platform", "latency"}), "A")
        self.assertEqual(classify_sev({"quota", "probe"}), "A")

    def test_multi_region_simultaneous_incidents_do_not_collide(self) -> None:
        ledger: list[str] = []
        o1, c1, tid1 = simulate_ticket_ledger(
            ledger, region="us", sev="A", fired_at="2026-12-16T01:00:00Z"
        )
        self.assertEqual(o1, "opened")
        self.assertTrue(c1.startswith("galaxy-image-us-"))
        ledger.insert(0, tid1)

        # Simultaneous EU Sev B must open its own case instead of colliding as duplicate
        o2, c2, tid2 = simulate_ticket_ledger(
            ledger, region="eu", sev="B", fired_at="2026-12-16T01:00:30Z"
        )
        self.assertEqual(o2, "opened")
        self.assertTrue(c2.startswith("galaxy-image-eu-"))
        self.assertNotEqual(c1, c2)
        ledger.insert(0, tid2)

        # Escalate EU from B -> A without touching US
        o3, c3, tid3 = simulate_ticket_ledger(
            ledger, region="eu", sev="A", fired_at="2026-12-16T01:02:00Z"
        )
        self.assertEqual(o3, "escalated")
        self.assertEqual(c3, c2)
        ledger.insert(0, tid3)

        # Duplicate US Sev B while US Sev A is already open
        o4, c4, _ = simulate_ticket_ledger(
            ledger, region="us", sev="B", fired_at="2026-12-16T01:03:00Z"
        )
        self.assertEqual(o4, "duplicate")
        self.assertEqual(c4, c1)

        # Downgrade US Sev A -> B via agent verdict
        o5, c5, tid5 = simulate_ticket_ledger(
            ledger, region="us", sev="B", fired_at="2026-12-16T01:04:00Z", action="downgrade"
        )
        self.assertEqual(o5, "downgraded")
        self.assertEqual(c5, c1)
        ledger.insert(0, tid5)

        # Review note on EU does not alter EU Sev state
        o6, c6, tid6 = simulate_ticket_ledger(
            ledger, region="eu", sev="A", fired_at="2026-12-16T01:05:00Z", action="review"
        )
        self.assertEqual(o6, "reviewed")
        self.assertEqual(c6, c2)
        self.assertTrue(tid6.startswith("note:eu:"))
        ledger.insert(0, tid6)

        # Another EU Sev A is still duplicate because review note did not overwrite case:eu:A
        o7, c7, _ = simulate_ticket_ledger(
            ledger, region="eu", sev="A", fired_at="2026-12-16T01:06:00Z", action="open"
        )
        self.assertEqual(o7, "duplicate")
        self.assertEqual(c7, c2)


class NotifierTests(unittest.TestCase):
    def setUp(self) -> None:
        self.ticket = json.loads((ROOT / "logicapp/case-ticket.json").read_text(encoding="utf-8"))
        self.notifier = json.loads((ROOT / "logicapp/notifier.json").read_text(encoding="utf-8"))

    def test_ticket_calls_notifier_without_risking_the_ledger(self) -> None:
        actions = self.ticket["actions"]
        self.assertEqual(actions["Notify"]["type"], "Workflow")
        self.assertEqual(actions["Notify"]["inputs"]["host"]["workflow"]["id"], "__NOTIFIER_WORKFLOW_ID__")
        self.assertEqual(actions["Notify"]["runAfter"], {"Respond": ["Succeeded"]})
        # A failed report must not fail the run (a failed run drops the case from the dedupe ledger), but a failed case
        # write must: then Notify is Skipped and Done must not run.
        self.assertEqual(sorted(actions["Done"]["runAfter"]["Notify"]), ["Failed", "Succeeded", "TimedOut"])
        dup = actions["Is_duplicate"]["actions"]
        self.assertEqual(sorted(dup["Stop_duplicate"]["runAfter"]["Agent_confirmed"]), ["Failed", "Skipped", "Succeeded", "TimedOut"])
        bicep = (ROOT / "infra/modules/case-opener.bicep").read_text(encoding="utf-8")
        self.assertIn("'__NOTIFIER_WORKFLOW_ID__', notifierId", bicep)

    def test_notifier_answers_first_and_hides_secrets(self) -> None:
        actions = self.notifier["actions"]
        first = next(iter(actions))
        self.assertEqual(first, "Accepted")
        self.assertEqual(actions["Accepted"]["type"], "Response")
        self.assertEqual(actions["Accepted"]["runAfter"], {})
        self.assertEqual(self.notifier["parameters"]["notify"]["type"], "SecureObject")
        post = actions["To_slack"]["actions"]["Post"]
        self.assertEqual(post["runtimeConfiguration"]["secureData"]["properties"], ["inputs"])
        each = actions["To_webhooks"]["actions"]["Each_webhook"]
        self.assertTrue(each["foreach"].startswith("@range(0,"), "loop over indexes, never over webhook URLs")
        self.assertEqual(each["actions"]["Post_webhook"]["runtimeConfiguration"]["secureData"]["properties"], ["inputs"])
        # A failed webhook must not fail the run, or its threadTs output (the Slack thread) is lost.
        self.assertNotIn("Terminate", json.dumps(actions["To_webhooks"]))
        self.assertIn("Failed", actions["To_email"]["runAfter"]["To_webhooks"])
        self.assertIn("Failed", actions["To_slack"]["runAfter"]["To_email"])
        alerts = (ROOT / "infra/modules/alerts.bicep").read_text(encoding="utf-8")
        self.assertIn("namespace: workflow, metric: 'ActionsFailed'", alerts)

    def test_on_call_receivers_come_from_the_config_file(self) -> None:
        # Redeploying without -NotifyEmail must not drop the on-call people: they live in the config file (onCall).
        main = (ROOT / "infra/main.bicep").read_text(encoding="utf-8")
        alerts = (ROOT / "infra/modules/alerts.bicep").read_text(encoding="utf-8")
        self.assertIn("param onCall object", main)
        self.assertIn("onCall: onCall", main)
        for receivers in ("emailReceivers", "smsReceivers", "voiceReceivers"):
            self.assertIn(receivers, alerts)
        sample = json.loads((ROOT / "config/production.sample.json").read_text(encoding="utf-8"))
        self.assertIn("emails", sample["onCall"])
        self.assertNotIn("notifyEmail", sample)
        guide = (ROOT / "docs/deployment-guide.md").read_text(encoding="utf-8")
        for rule in ("img-probe-", "img-reach-", "img-5xx-", "img-avr-", "img-dur-", "img-latency-", "img-latcrit-", "img-429-", "img-429crit-"):
            self.assertIn(rule, guide, "the deployment guide lists every alert rule")

    def test_email_report_is_optional_and_hides_addresses(self) -> None:
        email = self.notifier["actions"]["To_email"]
        # Off unless both the recipients and the Outlook connection exist.
        self.assertIn("parameters('notify')?['emails']", email["expression"])
        self.assertIn("parameters('$connections')?['office365']", email["expression"])
        send = email["actions"]["Send_email"]
        self.assertEqual(send["type"], "ApiConnection")
        self.assertEqual(send["inputs"]["path"], "/v2/Mail")
        self.assertEqual(send["runtimeConfiguration"]["secureData"]["properties"], ["inputs"])
        self.assertEqual(self.notifier["parameters"]["$connections"]["defaultValue"], {})
        bicep = (ROOT / "infra/modules/notifier.bicep").read_text(encoding="utf-8")
        self.assertIn("if (emailReports)", bicep)
        self.assertIn("'office365'", bicep)
        # No real address in the committed example.
        example = (ROOT / "notify.example.json").read_text(encoding="utf-8")
        self.assertIn("@example.com", example)

    def test_notifier_checks_slack_ok_and_keeps_the_thread(self) -> None:
        slack = self.notifier["actions"]["To_slack"]["actions"]
        self.assertIn("body('Post')?['ok']", slack["Slack_ok"]["expression"])
        self.assertIn("thread_ts", slack["Message"]["inputs"])
        # The run history is the case-to-thread map: runs are tracked by case name and return the thread ts.
        self.assertEqual(self.notifier["triggers"]["manual"]["correlation"]["clientTrackingId"], "@{triggerBody()?['caseName']}")
        self.assertIn("ClientTrackingId eq", slack["Get_thread"]["inputs"]["queries"]["$filter"])
        self.assertIn("threadTs", slack["Threaded_runs"]["inputs"]["where"])
        self.assertNotEqual(slack["Get_thread"]["inputs"]["queries"]["$top"], "1", "$top applies before the filter")
        self.assertIn("Root_ts", self.notifier["outputs"]["threadTs"]["value"])
        self.assertIn("Root_ts", slack["Slack_ok"]["actions"])

    def test_deploy_scripts_grant_agent_scopes_and_keep_secret_files_out(self) -> None:
        agent_ps1 = (ROOT / "scripts/deploy-sre-agent.ps1").read_text(encoding="utf-8")
        deploy_ps1 = (ROOT / "scripts/deploy.ps1").read_text(encoding="utf-8")
        self.assertIn("$AdditionalScopes", agent_ps1)
        self.assertIn("managed-resources:[", agent_ps1)
        self.assertIn("-AdditionalScopes", deploy_ps1)
        self.assertIn("-NotifyFile", deploy_ps1)
        gitignore = (ROOT / ".gitignore").read_text(encoding="utf-8")
        self.assertIn("*.local.*", gitignore)


if __name__ == "__main__":
    unittest.main()
