#!/usr/bin/env python3
"""Conservative, auditable iOS test selection for the exact merge-group diff.

The checked-in map is an allowlist, not a dynamically inferred dependency graph.
Any uncertainty falls back to the unfiltered scheme. Always run app-hosted tests.
"""
import argparse
import json
import math
from pathlib import Path
import re
import subprocess
import sys

from ios_test_shards import discover, execution_cases, validate_ids

ROOT = Path(__file__).resolve().parents[2]
MAP = ROOT / "Tests/IOSTestImpactMap.json"
SHA = re.compile(r"[0-9a-f]{40}")
METHOD = re.compile(r"test\w+")


def load_map(path):
    data = json.loads(path.read_text())
    if set(data) != {"schema_version", "always", "sources", "groups"} or data["schema_version"] != 1:
        raise ValueError("Unrecognized impact map schema")
    if not isinstance(data["groups"], dict) or not data["groups"] or not isinstance(data["sources"], dict):
        raise ValueError("Expected nonempty test groups and source mapping")
    def methods(values):
        if (not isinstance(values, list) or not values
                or any(not isinstance(v, str) or not METHOD.fullmatch(v) for v in values)
                or len(values) != len(set(values))):
            raise ValueError("Invalid or duplicate UI method name")
        return set(values)
    known = set().union(*(methods(x) for x in data["groups"].values()))
    if not methods(data["always"]) <= known:
        raise ValueError("Unknown always-run UI method")
    for path, groups in data["sources"].items():
        if (not re.fullmatch(r"GameJournal/[A-Za-z0-9]+\.swift", path)
                or not isinstance(groups, list) or not groups
                or any(g not in data["groups"] for g in groups)):
            raise ValueError("Invalid source allowlist")
    return data


def changed_paths(root, base, head):
    """Use Git's exact base/head tree difference; reject shallow/missing history."""
    if not (SHA.fullmatch(base or "") and SHA.fullmatch(head or "")):
        raise ValueError("Both exact merge-group SHAs are required")
    def git(*args):
        return subprocess.check_output(["git", "-C", str(root), *args], timeout=30)
    if git("rev-parse", "HEAD").decode().strip() != head:
        raise ValueError("Checked-out HEAD does not match the queued commit")
    git("merge-base", "--is-ancestor", base, head)
    raw = git("diff", "--name-status", "-z", "--find-renames", base, head, "--")
    fields = raw.decode("utf-8", "strict").split("\0")
    if fields[-1] != "":
        raise ValueError("Malformed git diff")
    fields.pop()
    changes = []
    while fields:
        status = fields.pop(0)
        if not fields or not re.fullmatch(r"(?:[AMDTUXB]|[RC][0-9]+)", status):
            raise ValueError("Malformed path status")
        path = fields.pop(0)
        if not path:
            raise ValueError("Empty diff path")
        if status.startswith(("R", "C")):
            if not fields:
                raise ValueError("Missing rename/copy path")
            changes.append({"status": status, "path": path, "destination": fields.pop(0)})
        else:
            changes.append({"status": status, "path": path})
    return changes


def choose(changes, mapping):
    """Return mapped group names or a full-suite reason."""
    if not changes:
        return [], "Empty diff; run full suite"
    groups = set()
    for change in changes:
        path, status = change["path"], change["status"]
        if status != "M":
            return [], f"Non-modification ({status}) at {path}; run full suite"
        if path not in mapping["sources"]:
            return [], f"Unmapped or cross-cutting path {path}; run full suite"
        groups.update(mapping["sources"][path])
    return sorted(groups), None


def resolve(inventory, mapping, groups):
    ids = [i.removesuffix("()") for i in validate_ids(inventory)]
    validate_ids(ids)
    by_method = {}
    for ident in ids:
        if ident.startswith("GameJournalUITests/"):
            method = ident.rsplit("/", 1)[1]
            if method in by_method:
                raise ValueError(f"Ambiguous enabled UI method: {method}")
            by_method[method] = ident
    known = set().union(*(set(v) for v in mapping["groups"].values()))
    if set(by_method) != known:
        raise ValueError(f"Impact map/UI inventory drift: new={sorted(set(by_method)-known)}, "
                         f"missing={sorted(known-set(by_method))}")
    selected_methods = set(mapping["always"])
    for group in groups:
        selected_methods.update(mapping["groups"][group])
    selected = sorted(i for i in ids if i.startswith("GameJournalTests/"))
    if not selected:
        raise ValueError("Missing app-hosted tests")
    selected += sorted(by_method[m] for m in selected_methods)
    omitted = sorted(set(ids) - set(selected))
    if not omitted:
        raise ValueError("Mapping selects entire scheme")
    return selected, omitted


def write(path, obj):
    path.write_text(json.dumps(obj, indent=2, sort_keys=True) + "\n")


def plan(args):
    value = {"schema_version": 1, "requested_mode": args.mode, "base_sha": args.base,
             "head_sha": args.head, "execution": "full", "reason": "", "changes": [],
             "groups": [], "selected": [], "omitted": []}
    try:
        if args.mode not in {"shadow", "selected"}:
            raise ValueError("Selector not enabled; run full suite")
        mapping = load_map(args.mapping)
        changes = changed_paths(args.root, args.base, args.head)
        value["changes"] = changes
        groups, reason = choose(changes, mapping)
        value["groups"] = groups
        if reason:
            raise ValueError(reason)
        if args.inventory is None:
            value["execution"] = "candidate"
            value["reason"] = "Eligible paths; need exact Xcode inventory"
        else:
            selected, omitted = resolve(discover(json.loads(args.inventory.read_text())), mapping, groups)
            value.update(selected=selected, omitted=omitted,
                         execution="selected" if args.mode == "selected" else "full",
                         reason="Resolved versioned mapping against enabled Xcode inventory")
    except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError) as error:
        value.update(execution="full", reason=str(error))
    write(args.output, value)
    if args.selectors:
        args.selectors.write_text("".join(f"{i}\n" for i in value["selected"])
                                  if value["execution"] == "selected" else "")
    print(value["execution"])


def verify(report, plan_path):
    """Return 0 for a complete selected result, 2 for incomplete, 3 for failure.

    Do not let a fallback hide an actual failed assertion or unexpected skip.
    """
    try:
        value = json.loads(plan_path.read_text())
        if value["execution"] != "selected":
            return 2
        # A partial export can still contain real failed assertions; inspect
        # whichever evidence is readable before treating it as incomplete.
        try:
            summary = json.loads((report / "summary.json").read_text())
            if summary["failedTests"] != 0:
                print("Selected XCTest summary reports failures", file=sys.stderr)
                return 3
        except (OSError, ValueError, KeyError, TypeError):
            summary = None
        cases = execution_cases(json.loads((report / "executed-tests.json").read_text()))
        for ident, case in cases.items():
            allowed_skip = case["result"] == "Skipped" and ident.startswith("GameJournalUITests/IPadSessionUITests/")
            if case["result"] != "Passed" and not allowed_skip:
                print(f"Unexpected selected XCTest result: {ident}", file=sys.stderr)
                return 3
        expected = set(validate_ids(value["selected"]))
        passed = sum(case["result"] == "Passed" for case in cases.values())
        skipped = len(cases) - passed
        if (not summary or set(cases) != expected or summary["totalTestCount"] != len(expected)
                or summary["passedTests"] != passed or summary.get("skippedTests", 0) != skipped or not passed):
            raise ValueError("Executed selected tests do not match the requested inventory")
        return 0
    except (OSError, ValueError, KeyError, TypeError) as error:
        print(f"Incomplete selected results: {error}", file=sys.stderr)
        return 2


def observe(report, plan_path, output, final):
    value = json.loads(plan_path.read_text())
    observed = {"execution": final, "reason": value["reason"], "base_sha": value["base_sha"], "head_sha": value["head_sha"],
                "predicted_selected": len(value["selected"]), "predicted_omitted": len(value["omitted"]),
                "observed_tests": None, "omitted_failures": [], "omitted_test_seconds": None}
    try:
        cases = execution_cases(json.loads((report / "executed-tests.json").read_text()))
        observed["observed_tests"] = len(cases)
        omitted = set(value["omitted"])
        observed["omitted_failures"] = sorted(i for i in cases.keys() & omitted if cases[i]["result"] == "Failed")
        # Summed test seconds are work estimates, not wall or billed minutes.
        if omitted and cases.keys() >= omitted:
            durations = [cases[i]["durationInSeconds"] for i in omitted]
            if all(type(n) in (int, float) and math.isfinite(n) and n >= 0 for n in durations):
                observed["omitted_test_seconds"] = round(sum(durations), 2)
        if final in {"full", "full-fallback"} and value["omitted"]:
            observed["complete_inventory"] = set(cases) == set(value["selected"]) | omitted
    except (OSError, ValueError, KeyError, TypeError) as error:
        observed["observation_error"] = str(error)
    write(output, observed)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    p = sub.add_parser("plan")
    p.add_argument("--base", required=True)
    p.add_argument("--head", required=True)
    p.add_argument("--mode", required=True)
    p.add_argument("--root", type=Path, default=ROOT)
    p.add_argument("--mapping", type=Path, default=MAP)
    p.add_argument("--inventory", type=Path)
    p.add_argument("--output", type=Path, required=True)
    p.add_argument("--selectors", type=Path)
    v = sub.add_parser("verify")
    v.add_argument("report", type=Path)
    v.add_argument("plan", type=Path)
    o = sub.add_parser("observe")
    o.add_argument("report", type=Path)
    o.add_argument("plan", type=Path)
    o.add_argument("output", type=Path)
    o.add_argument("--final", choices=["full", "selected", "full-fallback"], required=True)
    args = parser.parse_args()
    if args.command == "plan":
        plan(args)
    elif args.command == "verify":
        return verify(args.report, args.plan)
    else:
        observe(args.report, args.plan, args.output, args.final)
    return 0


if __name__ == "__main__":
    sys.exit(main())
