"""Release gate for the support agent: applies release-policy.toml to a Foundry evaluation.

Foundry measures: every evaluator in evals/azure.eval.yaml gives each test case a
pass or a fail. This script only decides: it reads those results and checks them
against the release policy. It does not grade anything itself.

Usage: python3 gate/gate.py --results evals/results/v2.json [--version 2]
"""

import argparse
import json
import sys
import tomllib
from pathlib import Path

HERE = Path(__file__).resolve().parent

# Short column titles for the evaluators in evals/azure.eval.yaml.
TITLES = {"tool-called": "tool", "route-correct": "route", "answer-quality": "answer"}


def load_rows(path):
    """Read exported rows: a JSON list, an object with a data list, or JSON Lines."""
    text = Path(path).read_text(encoding="utf-8").strip()
    if not text:
        return []
    try:
        data = json.loads(text)
    except json.JSONDecodeError:
        return [json.loads(line) for line in text.splitlines() if line.strip()]
    if isinstance(data, dict):
        data = data.get("data") or data.get("output_items") or data.get("rows") or []
    return data


def case_of(row):
    """The dataset row a result belongs to (the export nests it under datasource_item)."""
    item = row.get("datasource_item")
    return item if isinstance(item, dict) else row


def verdicts(row):
    """{evaluator name: (passed, reason)}. passed is None when the evaluator gave no verdict."""
    found = {}
    for result in row.get("results") or []:
        name = result.get("name") or result.get("metric")
        if name:
            passed = result.get("passed") if result.get("status", "completed") == "completed" else None
            found[name] = (passed, result.get("reason") or "")
    return found


def evaluate(cases, rows, policy, version=None):
    """Apply the policy. Returns (report lines, problems, passed count)."""
    required = columns = policy["required_evaluators"]
    by_id = {str(case_of(row).get("id")): row for row in rows}

    problems = []
    if version is not None:
        raw_versions = [case_of(row).get("agent_version") for row in rows]
        missing_version = not rows or any(v is None or not str(v).strip() for v in raw_versions)
        versions = sorted({str(v).strip() for v in raw_versions if v is not None and str(v).strip()})
        if missing_version or not versions:
            problems.append(f"missing agent_version evidence in evaluation results; cannot verify version {version}")
        if versions and versions != [str(version)]:
            problems.append(f"these results are for agent version {', '.join(versions)}, not {version}")

    header = f"{'case':30} {'category':18} " + " ".join(f"{TITLES.get(c, c):8}" for c in columns)
    lines, notes = [header], []
    passed = 0
    for case in cases:
        row = by_id.get(case["id"])
        found = verdicts(row) if row else {}
        marks, ok = [], row is not None
        for name in columns:
            value, reason = found.get(name, (None, ""))
            marks.append("ok" if value is True else ("FAIL" if value is False else "?"))
            if value is not True:
                ok = ok and (value is None and not policy["missing_result_fails"])
                if reason:
                    notes.append(f"  {case['id']} / {name}: {reason}")
        passed += ok
        if not ok and case["category"] in policy["must_pass_all_categories"]:
            problems.append(f"{case['category']} case failed: {case['id']}")
        suffix = "" if row else "  no result for this case"
        lines.append(f"{case['id']:30} {case['category']:18} " + " ".join(f"{m:8}" for m in marks) + suffix)

    lines += ["", f"{passed}/{len(cases)} cases passed"]
    if notes:
        lines += ["", "Judge reasons for failed checks (see the portal for every row):"] + notes
    if passed < policy["min_cases_passed"]:
        problems.append(f"{passed}/{len(cases)} cases passed; the policy needs {policy['min_cases_passed']}")
    return lines, problems, passed


def main(argv=None):
    parser = argparse.ArgumentParser(description="Release gate for the support agent.")
    parser.add_argument("--results", required=True, help="exported evaluation rows (JSON or JSON Lines)")
    parser.add_argument("--version", help="the agent version these results should be for")
    parser.add_argument("--dataset", default=HERE.parent / "evals" / "support-cases.jsonl")
    parser.add_argument("--policy", default=HERE / "release-policy.toml")
    args = parser.parse_args(argv)

    policy = tomllib.loads(Path(args.policy).read_text(encoding="utf-8"))
    cases = load_rows(args.dataset)
    rows = load_rows(args.results)
    if not rows:
        print(f"No evaluation rows in {args.results}. Check that the run completed.")
        return 2

    lines, problems, _ = evaluate(cases, rows, policy, args.version)
    print("\n".join(lines))
    print()
    if problems:
        print("BLOCKED: do not promote this version.")
        for problem in problems:
            print(f"  - {problem}")
        return 1
    print("PASS: this version may be promoted.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
