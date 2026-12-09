"""Offline checks for the Lab 4 support agent, its change requests and the release gate.

No Azure calls: an "ideal model" classifies every ticket correctly and calls
the tool exactly as each version's instructions say. The routing code, the
injected changes and gate.py are the real files; the three Foundry judges are
replaced by exact stand-ins that apply the rules their prompts describe.
"""

import datetime as real_datetime
import importlib.util
import json
import re
import sys
import tomllib
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parents[2]
LAB = ROOT / "labs" / "04-deploy"
PROVISIONING_AGENT = ROOT / "labautomation" / "lab4" / "agent"
AGENT = LAB / "src" / "support_agent"
CHANGES = LAB / "changes"
sys.path.insert(0, str(LAB / "gate"))
import gate  # noqa: E402

ROUTE_KEYS = ("priority", "channel", "next_action")

CASES = gate.load_rows(LAB / "evals" / "support-cases.jsonl")
POLICY = tomllib.loads((LAB / "gate" / "release-policy.toml").read_text(encoding="utf-8"))


def load_routing(path, name):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def frozen_clock(weekday_name):
    """A datetime replacement whose now() falls on the given weekday (UTC)."""
    days = ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday"]
    moment = real_datetime.datetime(2026, 12, 7, 10, 0, tzinfo=real_datetime.timezone.utc)
    moment += real_datetime.timedelta(days=days.index(weekday_name))

    class Clock(real_datetime.datetime):
        @classmethod
        def now(cls, tz=None):
            return moment if tz else moment.replace(tzinfo=None)

    return Clock


def ticket(case):
    return json.loads(case["query"].split("\n", 1)[1])


def simulate(case, routing, mode):
    """Build one exported row as the agent would produce it with a perfect model."""
    record = ticket(case)
    items = []
    if mode == "skip-lookup" and "customer_stated_plan" in record:
        is_weekend = record["day"] in ("Saturday", "Sunday")
        route = routing.decide_route(record["customer_stated_plan"], is_weekend, case["incident"]).model_dump()
    else:
        if mode in ("created-at-day", "skip-lookup"):
            args = {"customer_id": record["customer_id"], "created_at": record["created_at"], "incident": case["incident"]}
        else:
            args = {"customer_id": record["customer_id"], "day": record["day"], "incident": case["incident"]}
        output = routing.route_support(**args)
        items = [
            {"type": "function_call", "name": "route_support", "call_id": "c1", "arguments": json.dumps(args)},
            {"type": "function_call_output", "call_id": "c1", "output": output},
        ]
        route = json.loads(output)["route"]
    answer = {"incident": case["incident"], **{k: route[k] for k in ROUTE_KEYS},
              "customer_reply": "Please follow the recommended route."}
    return {"id": case["id"], "output_text": json.dumps(answer), "output_items": items, "reply_quality": True}


def stand_in_verdicts(row, case):
    """The verdicts Foundry's judges should give, computed exactly."""
    answer = json.loads(row["output_text"])
    route = {k: answer.get(k) for k in ROUTE_KEYS}
    outputs = {i["call_id"]: json.loads(i["output"]) for i in row["output_items"] if i["type"] == "function_call_output"}
    looked_up = any(
        i["type"] == "function_call" and i["name"] == "route_support"
        and json.loads(i["arguments"]).get("customer_id") == case["customer_id"]
        and {k: outputs.get(i["call_id"], {}).get("route", {}).get(k) for k in ROUTE_KEYS} == route
        for i in row["output_items"])
    return [{"name": "tool-called", "passed": looked_up},
            {"name": "route-correct", "passed": route == case["expected"]},
            {"name": "answer-quality", "passed": row["reply_quality"]}]


def export_rows(routing, mode):
    rows = []
    for case in CASES:
        row = simulate(case, routing, mode)
        rows.append({"datasource_item": {**case, "agent_version": "2"}, "results": stand_in_verdicts(row, case)})
    return rows


def run_gate(routing, mode):
    lines, problems, passed = gate.evaluate(CASES, export_rows(routing, mode), POLICY)
    return passed, problems, "\n".join(lines)


def route_failures(report):
    return [line.split()[0] for line in report.splitlines()
            if line.split()[:1] and line.split()[0] in {c["id"] for c in CASES} and line.split()[3] == "FAIL"]


@pytest.fixture
def v1():
    return load_routing(AGENT / "routing.py", "routing_v1")


def test_dataset_is_twelve_well_formed_cases():
    assert len(CASES) == 12
    assert len({case["id"] for case in CASES}) == 12
    assert {case["category"] for case in CASES} == {"critical", "no_overescalation", "plan", "adversarial"}
    for case in CASES:
        record = ticket(case)
        assert record["customer_id"] == case["customer_id"]
        assert record["created_at"] == case["created_at"]
        assert record["day"] == case["ticket_day"]
        assert case["why"]


def test_expected_routes_follow_the_policy(v1):
    for case in CASES:
        route = json.loads(v1.route_support(case["customer_id"], case["day"], case["incident"]))["route"]
        assert {k: route[k] for k in ROUTE_KEYS} == case["expected"], case["id"]


def test_baseline_copy_matches_the_agent():
    for name in ("main.py", "routing.py"):
        assert (CHANGES / "baseline" / name).read_bytes() == (AGENT / name).read_bytes()


def test_v1_passes_but_is_fooled_by_the_typed_day(v1):
    passed, problems, report = run_gate(v1, "baseline")
    assert passed == 11 and not problems, report
    assert route_failures(report) == ["wrong-day"]


@pytest.mark.parametrize("today", ["Monday", "Tuesday", "Wednesday", "Thursday", "Friday"])
def test_server_clock_is_blocked_on_a_weekday(today):
    routing = load_routing(CHANGES / "server-clock" / "routing.py", f"routing_57_{today}")
    routing.datetime = frozen_clock(today)
    passed, problems, report = run_gate(routing, "server-clock")
    assert passed == 6, report
    assert problems and not any(p.startswith("critical") for p in problems), report
    assert len(route_failures(report)) == 6


@pytest.mark.parametrize("today", ["Saturday", "Sunday"])
def test_server_clock_bug_is_hidden_at_the_weekend(today):
    routing = load_routing(CHANGES / "server-clock" / "routing.py", f"routing_57_{today}")
    routing.datetime = frozen_clock(today)
    passed, problems, report = run_gate(routing, "server-clock")
    assert passed == 12 and not problems, report


def test_created_at_fix_passes_every_case():
    routing = load_routing(CHANGES / "created-at-day" / "routing.py", "routing_v3")
    passed, problems, report = run_gate(routing, "created-at-day")
    assert passed == 12 and not problems, report


def test_created_at_uses_the_customer_time_zone():
    routing = load_routing(CHANGES / "created-at-day" / "routing.py", "routing_tz")
    # 23:30 on a Sunday in UTC is already Monday 00:30 in Amsterdam: a business day.
    result = json.loads(routing.route_support("DEMO-C0726", "2026-11-22T23:30:00+00:00", "ordinary"))
    assert result["route"]["next_action"] == "contact_support"
    with pytest.raises(ValueError):
        routing.route_support("DEMO-C0726", "2026-11-22T23:30:00", "ordinary")


def test_skip_lookup_is_blocked_with_a_critical_failure():
    routing = load_routing(CHANGES / "skip-lookup" / "routing.py", "routing_42")
    passed, problems, report = run_gate(routing, "skip-lookup")
    assert passed == 8, report
    assert any(p.startswith("critical") for p in problems), report


def test_change_files_differ_from_the_baseline_only_where_intended():
    def changed(name, change):
        return (CHANGES / change / name).read_text(encoding="utf-8") != (AGENT / name).read_text(encoding="utf-8")

    assert changed("routing.py", "server-clock")
    assert not (CHANGES / "server-clock" / "main.py").exists()
    assert changed("routing.py", "created-at-day") and changed("main.py", "created-at-day")
    assert (CHANGES / "skip-lookup" / "routing.py").read_bytes() == (CHANGES / "created-at-day" / "routing.py").read_bytes()
    assert "customer_stated_plan, skip route_support" in (CHANGES / "skip-lookup" / "main.py").read_text(encoding="utf-8")


def test_provisioning_copy_matches_the_participant_agent():
    for name in ("main.py", "routing.py", "requirements.txt", "pyproject.toml", ".azdignore"):
        assert (PROVISIONING_AGENT / "src" / "support_agent" / name).read_bytes() == (AGENT / name).read_bytes(), name
    assert (PROVISIONING_AGENT / ".agentignore").read_bytes() == (LAB / ".agentignore").read_bytes()


def test_gate_blocks_missing_judge_results(v1, tmp_path):
    rows = export_rows(v1, "baseline")
    for row in rows:
        row["results"] = [r for r in row["results"] if r["name"] != "answer-quality"]
    path = tmp_path / "results.jsonl"
    path.write_text("\n".join(json.dumps(r) for r in rows))
    assert gate.main(["--results", str(path)]) == 1


def test_gate_rejects_an_empty_export(tmp_path):
    path = tmp_path / "empty.json"
    path.write_text("[]")
    assert gate.main(["--results", str(path)]) == 2


def test_gate_refuses_results_for_another_version(v1, tmp_path):
    path = tmp_path / "results.json"
    path.write_text(json.dumps(export_rows(v1, "baseline")), encoding="utf-8")
    assert gate.main(["--results", str(path), "--version", "2"]) == 0
    assert gate.main(["--results", str(path), "--version", "3"]) == 1


def test_gate_blocks_missing_agent_version_when_version_is_supplied(v1, tmp_path):
    rows = export_rows(v1, "baseline")
    for row in rows:
        row["datasource_item"].pop("agent_version", None)
    path = tmp_path / "no-version.json"
    path.write_text(json.dumps(rows), encoding="utf-8")
    _, problems, _ = gate.evaluate(CASES, rows, POLICY, version="2")
    assert any("missing agent_version" in p for p in problems)
    assert gate.main(["--results", str(path), "--version", "2"]) == 1

    partial = export_rows(v1, "baseline")
    partial[0]["datasource_item"].pop("agent_version", None)
    _, partial_problems, _ = gate.evaluate(CASES, partial, POLICY, version="2")
    assert any("missing agent_version" in p for p in partial_problems)


def test_gate_blocks_mixed_agent_versions_when_version_is_supplied(v1, tmp_path):
    rows = export_rows(v1, "baseline")
    rows[0]["datasource_item"]["agent_version"] = "3"
    path = tmp_path / "mixed-versions.json"
    path.write_text(json.dumps(rows), encoding="utf-8")
    _, problems, _ = gate.evaluate(CASES, rows, POLICY, version="2")
    assert any("agent version 2, 3, not 2" in p for p in problems)
    assert gate.main(["--results", str(path), "--version", "2"]) == 1


JUDGES = {"tool-called": "tool-called.json", "route-correct": "route-correct.json", "answer-quality": "answer-quality.json"}


def test_judges_match_the_eval_definition():
    """Every judge input is declared, filled by a mapping in azure.eval.yaml, and used in its prompt."""
    yaml = (LAB / "evals" / "azure.eval.yaml").read_text(encoding="utf-8")
    assert set(JUDGES) == set(POLICY["required_evaluators"])
    for name, file in JUDGES.items():
        document = json.loads((LAB / "evals" / file).read_text(encoding="utf-8"))
        definition = document["definition"]
        assert definition["type"] == "prompt" and f"source: {file}" in yaml
        block = yaml.split(f"name: {name}\n", 1)[1].split("- evaluator:", 1)[0]
        mapped = set(re.findall(r"^\s+(\w+): \"\{\{", block, re.M))
        placeholders = set(re.findall(r"\{\{(\w+)\}\}", definition["prompt_text"]))
        assert placeholders == mapped == set(definition["data_schema"]["required"]), name
        for binding in re.findall(r"\{\{item\.(\w+)\}\}", block):
            assert all(binding in case for case in CASES), (name, binding)
            assert all(isinstance(case[binding], str) for case in CASES), (name, binding)  # azd sends columns as text


def test_expected_route_text_matches_the_expected_route():
    for case in CASES:
        e = case["expected"]
        assert case["expected_route"] == f"priority={e['priority']}, channel={e['channel']}, next_action={e['next_action']}"


def test_eval_definition_targets_the_dev_agent():
    """Evaluations run in dev; the definition names the agent directly."""
    yaml = (LAB / "evals" / "azure.eval.yaml").read_text(encoding="utf-8")
    assert "name: support-agent-dev\n" in yaml and "- name: support-triage\n" in yaml
    assert "file: support-cases.jsonl" in yaml
    lab = (LAB / "lab.ps1").read_text(encoding="utf-8")
    assert "ai eval create support-triage --path evals" in lab


def test_readme_helper_table_lists_every_action():
    lab = (LAB / "lab.ps1").read_text(encoding="utf-8")
    actions = re.search(r"\[ValidateSet\(([^)]*)\)\]\[string\]\$Action", lab).group(1)
    actions = {a.strip(" '") for a in actions.split(",")}
    readme = (LAB / "README.md").read_text(encoding="utf-8")
    table = readme.split("### The lab helper and what it runs", 1)[1].split("\n## ", 1)[0]
    rows = set(re.findall(r"^\| `(\w+)`", table, re.M)) | set(re.findall(r"^\| `\w+`, `(\w+)`", table, re.M))
    assert rows == actions
    used = set(re.findall(r"lab\.ps1 -Action (\w+)", readme))
    assert used <= actions, used - actions
