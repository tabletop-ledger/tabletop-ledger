#!/usr/bin/env python3
"""Measure one vs. two XCTest workers on the same disposable Mac and build.

Memory-pressure free percentage is an OS signal, not a byte measurement.
RSS estimates overlap shared pages; never add them to physical memory usage.
No raw process arguments, environment variables, or device identifiers are saved.
"""

import argparse
from collections import Counter
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time

from ios_test_shards import discover, execution_cases

MIB = 1024**2
ROOT = Path(__file__).resolve().parents[2]
# Xcode 27.2 flat enumeration reports the explicitly test-free XCTestCase
# superclass as a class-only entry. This is not a runnable test method.
HELPER_CONTAINER = "GameJournalUITests/RecapUITestCase"
MIN_PARALLEL_MEMORY_BYTES = 10 * 1024**3
MIN_PARALLEL_CPUS = 6

VM_FIELDS = {
    "Pages free": "free",
    "Pages active": "active",
    "Pages inactive": "inactive",
    "Pages speculative": "speculative",
    "Pages wired down": "wired",
    "Pages purgeable": "purgeable",
    "File-backed pages": "file_backed",
    "Anonymous pages": "anonymous",
    "Pages occupied by compressor": "compressor",
    "Swapins": "swapins",
    "Swapouts": "swapouts",
}


def command(*args):
    return subprocess.run(args, capture_output=True, text=True, check=True, timeout=5).stdout


def vm_counters(raw):
    size = re.search(r"page size of (\d+) bytes", raw)
    if not size:
        raise ValueError("Missing vm_stat page size")
    fields = {}
    for line in raw.splitlines():
        name, separator, value = line.partition(":")
        if separator and name in VM_FIELDS and re.fullmatch(r"\s*\d+\.?\s*", value):
            fields[VM_FIELDS[name]] = int(value.strip().rstrip(".")) * int(size.group(1))
    if not {"free", "speculative", "compressor", "wired", "swapouts"} <= fields.keys():
        raise ValueError("Missing required vm_stat counters")
    return fields


def pressure_percent(raw):
    match = re.search(r"System-wide memory free percentage:\s*(\d+)%", raw)
    if not match or not 0 <= int(match.group(1)) <= 100:
        raise ValueError("Missing macOS memory_pressure free percentage")
    return int(match.group(1))


def swap_used(raw):
    match = re.search(r"\bused\s*=\s*(\d+(?:\.\d+)?)\s*([KMGT])", raw)
    if not match:
        raise ValueError("Missing swapusage used bytes")
    return round(float(match.group(1)) * 1024 ** ("KMGT".index(match.group(2)) + 1))


def process_rss(raw):
    """Aggregate observed RSS by category; process pages can overlap."""
    sizes = Counter()
    counts = Counter()
    for line in raw.splitlines():
        parts = line.strip().split(maxsplit=1)
        if len(parts) != 2 or not parts[0].isdigit():
            continue
        rss, executable = int(parts[0]) * 1024, parts[1]
        name = executable.rsplit("/", 1)[-1]
        if name == "GameJournalUITests-Runner":
            category = "ui_runner"
        elif name == "GameJournal":
            category = "app"
        elif name in {"xctest", "xcodebuild"}:
            category = "xctest_tool"
        elif ("CoreSimulator" in executable or "/Simulator.app/" in executable
              or name == "launchd_sim"):
            category = "simulator"
        else:
            continue
        sizes[category] += rss
        counts[category] += 1
    return dict(sizes), dict(counts)


def booted_devices(raw):
    """Count only booted iOS devices; never emit their IDs or names."""
    devices = json.loads(raw)["devices"]
    booted = clones = 0
    for runtime, entries in devices.items():
        if not runtime.startswith("com.apple.CoreSimulator.SimRuntime.iOS-"):
            continue
        for entry in entries:
            if entry.get("state") == "Booted":
                booted += 1
                if re.match(r"Clone \d+ of Ledger CI ", entry.get("name", "")):
                    clones += 1
    return booted, clones


def snapshot(start):
    rss, counts = process_rss(command("ps", "-axww", "-o", "rss=,comm="))
    booted, clones = booted_devices(command("xcrun", "simctl", "list", "devices", "--json"))
    return {
        "elapsed_seconds": round(time.monotonic() - start, 2),
        "physical_bytes": int(command("sysctl", "-n", "hw.memsize").strip()),
        "logical_cpus": int(command("sysctl", "-n", "hw.logicalcpu").strip()),
        "memory_pressure_free_percent": pressure_percent(command("memory_pressure", "-Q")),
        "vm_bytes": vm_counters(command("vm_stat")),
        "swap_used_bytes": swap_used(command("sysctl", "-n", "vm.swapusage")),
        "process_rss_bytes": rss,
        "process_counts": counts,
        "booted_ios_devices": booted,
        "booted_ledger_clones": clones,
    }


def write_json(path, value):
    path.write_text(json.dumps(value, indent=2, sort_keys=True) + "\n")


def read_json(path):
    return json.loads(path.read_text())


def sample_summary(samples):
    valid = [s for s in samples if "error" not in s]
    if not valid or "error" in samples[0]:
        raise ValueError("Missing valid idle baseline")
    first = valid[0]
    if any(s["physical_bytes"] != first["physical_bytes"] for s in valid):
        raise ValueError("Physical memory differed during benchmark arm")
    min_percent = min(s["memory_pressure_free_percent"] for s in valid)
    vm = lambda s, key: s["vm_bytes"].get(key, 0)
    # Free+speculative pages alone exclude reclaimable caches; do not call
    # this value 'app used memory' or infer exact per-worker consumption.
    peak_nonfree = max(
        s["physical_bytes"] - vm(s, "free") - vm(s, "speculative") for s in valid
    )
    idle_nonfree = first["physical_bytes"] - vm(first, "free") - vm(first, "speculative")
    return {
        "samples": len(valid),
        "failed_samples": len(samples) - len(valid),
        "last_sample_valid": "error" not in samples[-1],
        "maximum_valid_sample_gap_seconds": round(max(
            (later["elapsed_seconds"] - earlier["elapsed_seconds"] for earlier, later in zip(valid, valid[1:])),
            default=0,
        ), 2),
        "physical_bytes": first["physical_bytes"],
        "logical_cpus": first["logical_cpus"],
        "idle_free_percent": first["memory_pressure_free_percent"],
        "minimum_free_percent": min_percent,
        "idle_nonfree_bytes": idle_nonfree,
        "peak_nonfree_bytes": peak_nonfree,
        "peak_nonfree_increase_bytes": max(0, peak_nonfree - idle_nonfree),
        "peak_wired_bytes": max(vm(s, "wired") for s in valid),
        "peak_compressor_bytes": max(vm(s, "compressor") for s in valid),
        "compressor_increase_bytes": max(vm(s, "compressor") - vm(first, "compressor") for s in valid),
        "swap_used_increase_bytes": max(s["swap_used_bytes"] - first["swap_used_bytes"] for s in valid),
        "swapout_bytes": max(vm(s, "swapouts") - vm(first, "swapouts") for s in valid),
        "peak_process_rss_bytes": {
            key: max(s["process_rss_bytes"].get(key, 0) for s in valid)
            for key in ("ui_runner", "app", "xctest_tool", "simulator")
        },
        "peak_simultaneous_ui_runners": max(s["process_counts"].get("ui_runner", 0) for s in valid),
        "peak_booted_ios_devices": max(s["booted_ios_devices"] for s in valid),
        "peak_booted_ledger_clones": max(s["booted_ledger_clones"] for s in valid),
    }


def run_arm(report, workers):
    report.mkdir(parents=True, exist_ok=True)
    start = time.monotonic()
    samples = []
    # Fail fast BEFORE starting a long test if the environment cannot measure RAM.
    baseline = snapshot(start)
    samples.append(baseline)
    with (report / "memory.jsonl").open("x") as output:
        output.write(json.dumps(baseline) + "\n")
        output.flush()
        with subprocess.Popen(
            ["bash", "scripts/ci/ios-tests.sh", "--benchmark-run"],
            cwd=ROOT,
            env={**os.environ, "IOS_TEST_REPORT_DIR": str(report.resolve()),
                 "IOS_TEST_WORKERS": str(workers)},
        ) as child:
            arm_started = time.monotonic()
            while True:
                try:
                    status = child.wait(timeout=10)
                    break
                except subprocess.TimeoutExpired:
                    try:
                        sample = snapshot(start)
                    except (OSError, ValueError, subprocess.SubprocessError, KeyError) as error:
                        sample = {"elapsed_seconds": round(time.monotonic() - start, 2),
                                  "error": type(error).__name__}
                    samples.append(sample)
                    output.write(json.dumps(sample) + "\n")
                    output.flush()
                    if len(samples) % 30 == 0:
                        print(f"Memory sampler: {len(samples)} samples collected", flush=True)
            wall = time.monotonic() - arm_started
        try:
            final = snapshot(start)
        except (OSError, ValueError, subprocess.SubprocessError, KeyError) as error:
            final = {"elapsed_seconds": round(time.monotonic() - start, 2),
                     "error": type(error).__name__}
        samples.append(final)
        output.write(json.dumps(final) + "\n")
    summary = {"workers": workers, "status": status, "arm_wall_seconds": round(wall, 2),
               **sample_summary(samples)}
    write_json(report / "worker-memory.json", summary)
    print(json.dumps(summary, indent=2, sort_keys=True), flush=True)
    # Preserve a failing XCTest/export status. Never retry automatically.
    return status if status >= 0 else 128 - status


def coverage(report):
    match = re.search(r"^PASS: (\d+)/(\d+) application lines covered", (report / "coverage.md").read_text(), re.M)
    if not match:
        raise ValueError(f"Coverage gate did not pass in {report.name}")
    covered, total = map(int, match.groups())
    if not total or covered > total or covered * 10 < total * 7:
        raise ValueError("Invalid coverage gate counts")
    return {"covered": covered, "total": total, "percent": 100 * covered / total}


def benchmark_inventory(inventory):
    # Preserve the existing strict method validator for every other entry.
    # Do not filter arbitrary two-component identifiers: they could hide a
    # real class or newly added cases. Require no methods on this known helper.
    if inventory["errors"] or len(inventory["values"]) != 1:
        raise ValueError("Expected a clean enumeration for one configuration on one device")
    value = inventory["values"][0]
    entries = value["enabledTests"]
    ids = [test["identifier"] for test in entries]
    if ids.count(HELPER_CONTAINER) > 1 or (
            HELPER_CONTAINER in ids and any(
                isinstance(name, str) and name.startswith(HELPER_CONTAINER + "/") for name in ids)):
        raise ValueError("The known helper-only XCTest class has conflicting enumeration entries")
    strict = {**inventory, "values": [{**value, "enabledTests": [
        entry for entry in entries if entry["identifier"] != HELPER_CONTAINER
    ]}]}
    methods = discover(strict)
    canonical = {name.removesuffix("()") for name in methods}
    if len(canonical) != len(methods):
        raise ValueError("Duplicate canonical XCTest method in the enabled inventory")
    return canonical


def arm(report, expected, workers):
    cases = execution_cases(read_json(report / "executed-tests.json"))
    observed = {name: case["result"] for name, case in cases.items()}
    if observed.keys() != expected:
        raise ValueError(f"Executed cases differ from enabled inventory in {report.name}")
    if any(result != "Passed" and not (
        result == "Skipped" and name.startswith("GameJournalUITests/IPadSessionUITests/")
    ) for name, result in observed.items()):
        raise ValueError(f"Unexpected failures or skips in {report.name}")
    summary = read_json(report / "summary.json")
    if (summary["totalTestCount"] != len(expected) or summary["failedTests"] != 0
            or summary["passedTests"] != sum(r == "Passed" for r in observed.values())
            or summary["skippedTests"] != sum(r == "Skipped" for r in observed.values())
            or summary.get("expectedFailures", 0) != 0
            or summary.get("result", "Passed") != "Passed"):
        raise ValueError(f"Case counts differ from summary in {report.name}")
    memory = read_json(report / "worker-memory.json")
    if (memory["status"] or memory["workers"] != workers
            or (report / "test-workers.txt").read_text().strip() != str(workers)):
        raise ValueError(f"Wrong worker count or failed arm in {report.name}")
    timings = dict((phase, (int(seconds), status)) for phase, seconds, status in
                   (row.split("\t") for row in (report / "ios-timings.tsv").read_text().splitlines()))
    seconds, status = timings["xcodebuild"]
    if seconds <= 0 or status != "0":
        raise ValueError("Missing successful test-without-building phase")
    timeout = report / "test-timeout-seconds.txt"
    return {"memory": memory, "test_without_building_seconds": seconds,
            "test_timeout_seconds": int(timeout.read_text().strip()) if timeout.exists() else None,
            "pass_count": sum(r == "Passed" for r in observed.values()),
            "skip_count": sum(r == "Skipped" for r in observed.values()),
            "coverage": coverage(report)}, observed


def complete_enough(memory):
    # Tolerate isolated transient tool failures, not a blind interval or a
    # missing final observation. A sample includes multiple macOS commands.
    total = memory["samples"] + memory["failed_samples"]
    return (memory["samples"] >= 3 and memory["last_sample_valid"]
            and memory["failed_samples"] <= total * .05
            and memory["maximum_valid_sample_gap_seconds"] <= 30)


def eligibility(memory):
    """Conservative trial policy, not an Apple RAM requirement.

    Require evidence of real one-worker execution, no new swapouts, a usable
    sampling interval, and a 25%-minimum free memory pressure signal. Also
    leave at least the observed pressure drop plus six points (~512 MiB
    on an 8 GiB Mac in a purely linear approximation; not a byte estimate).
    """
    reasons = []
    if not complete_enough(memory):
        reasons.append("incomplete memory observations")
    if memory["peak_simultaneous_ui_runners"] != 1:
        reasons.append("did not observe a single UI runner")
    if memory["peak_booted_ios_devices"] != 1:
        reasons.append("did not observe exactly one booted iOS device at peak")
    if memory["swapout_bytes"] > 0 or memory["swap_used_increase_bytes"] > 128 * MIB:
        reasons.append("swap grew during single-worker run")
    idle, minimum = memory["idle_free_percent"], memory["minimum_free_percent"]
    if minimum < max(25, idle - minimum + 6):
        reasons.append("insufficient conservative memory-pressure headroom for another worker")
    return reasons


def parallel_observation_blockers(memory):
    blockers = []
    if memory["peak_simultaneous_ui_runners"] < 2 or memory["peak_booted_ledger_clones"] < 2:
        blockers.append("parallel UI worker overlap was not observed")
    if not complete_enough(memory):
        blockers.append("incomplete memory observations")
    if (memory["minimum_free_percent"] < 15 or memory["swapout_bytes"] > 0
            or memory["swap_used_increase_bytes"] > 128 * MIB):
        blockers.append("two-worker memory pressure or swap increase")
    return blockers


def hardware_blockers(physical, cpus, idle_free, swap_used_bytes, booted=0):
    reasons = []
    if physical < MIN_PARALLEL_MEMORY_BYTES or cpus < MIN_PARALLEL_CPUS:
        reasons.append("less than 10 GiB physical memory or 6 logical CPUs")
    if idle_free < 60 or swap_used_bytes > 128 * MIB:
        reasons.append("insufficient idle memory-pressure signal or material existing swap")
    if booted:
        reasons.append("pre-existing booted iOS Simulator devices")
    return reasons


def preflight_two_workers(output):
    current = snapshot(time.monotonic())
    reasons = hardware_blockers(
        current["physical_bytes"], current["logical_cpus"],
        current["memory_pressure_free_percent"], current["swap_used_bytes"],
        current["booted_ios_devices"],
    )
    result = {"eligible": not reasons, "reasons": reasons, "sample": current}
    write_json(output, result)
    print(json.dumps(result, indent=2, sort_keys=True))
    return 3 if reasons else 0


def verify_arm(inventory, report, workers, output):
    # A standalone arm verifies actual execution, outcomes and memory, not
    # comparable speed. In particular a different VM/commit/timeout policy
    # must never be passed into compare() as a controlled same-host pair.
    expected = benchmark_inventory(read_json(inventory))
    observed, _ = arm(report, expected, workers)
    memory = observed["memory"]
    reasons = eligibility(memory) if workers == 1 else parallel_observation_blockers(memory)
    if workers == 2:
        if memory["physical_bytes"] < MIN_PARALLEL_MEMORY_BYTES or memory["logical_cpus"] < MIN_PARALLEL_CPUS:
            reasons.append("parallel run did not meet the hardware floor")
        if observed["test_timeout_seconds"] != 180:
            reasons.append("parallel run did not attest to the 180-second XCTest policy")
    result = {"workers": workers, "arm": observed, "validation_passed": not reasons,
              "blockers": reasons, "comparison": "standalone-arm; no paired speed claim"}
    write_json(output, result)
    print(json.dumps(result, indent=2, sort_keys=True))
    return 3 if reasons else 0


def compare(inventory, serial, parallel, output):
    expected = benchmark_inventory(read_json(inventory))
    first, serial_outcomes = arm(serial, expected, 1)
    reasons = eligibility(first["memory"])
    result = {"one_worker": first, "two_worker_eligible": not reasons,
              "eligibility_reasons": reasons, "recommendation": "serial"}
    if parallel:
        if reasons:
            raise ValueError("Two-worker arm is not eligible under the single-worker memory check")
        second, parallel_outcomes = arm(parallel, expected, 2)
        if ((serial / "benchmark-meta.txt").read_bytes() != (parallel / "benchmark-meta.txt").read_bytes()
                or first["memory"]["physical_bytes"] != second["memory"]["physical_bytes"]
                or first["memory"]["logical_cpus"] != second["memory"]["logical_cpus"]
                or serial_outcomes != parallel_outcomes):
            raise ValueError("Benchmark arms differ in source, runtime, hardware, or per-case outcomes")
        savings = 1 - second["test_without_building_seconds"] / first["test_without_building_seconds"]
        memory = second["memory"]
        blockers = parallel_observation_blockers(memory)
        if savings < .15:
            blockers.append("less than 15% lower test-without-building time")
        if (first["coverage"]["total"] != second["coverage"]["total"]
                or second["coverage"]["percent"] < first["coverage"]["percent"] - 1.0):
            blockers.append("coverage differed materially across identical source")
        result.update(two_workers=second, saved_test_fraction=savings,
                      parallel_blockers=blockers,
                      recommendation="two-worker candidate" if not blockers else "serial")
    write_json(output, result)
    print(json.dumps(result, indent=2, sort_keys=True))
    # Eligibility false is an intentional stop, not a successful speedup.
    return 3 if not parallel and reasons else 0


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    run = commands.add_parser("run")
    run.add_argument("report", type=Path)
    run.add_argument("--workers", required=True, type=int, choices=(1, 2))
    summary = commands.add_parser("compare")
    summary.add_argument("--inventory", required=True, type=Path)
    summary.add_argument("--serial", required=True, type=Path)
    summary.add_argument("--parallel", type=Path)
    summary.add_argument("--output", required=True, type=Path)
    standalone = commands.add_parser("verify-arm")
    standalone.add_argument("--inventory", required=True, type=Path)
    standalone.add_argument("--report", required=True, type=Path)
    standalone.add_argument("--workers", required=True, type=int, choices=(1, 2))
    standalone.add_argument("--output", required=True, type=Path)
    capacity = commands.add_parser("preflight-two-workers")
    capacity.add_argument("--output", required=True, type=Path)
    args = parser.parse_args()
    try:
        if args.command == "run":
            return run_arm(args.report, args.workers)
        if args.command == "verify-arm":
            return verify_arm(args.inventory, args.report, args.workers, args.output)
        if args.command == "preflight-two-workers":
            return preflight_two_workers(args.output)
        return compare(args.inventory, args.serial, args.parallel, args.output)
    except (OSError, ValueError, subprocess.SubprocessError, KeyError, TypeError) as error:
        print(f"Benchmark verification failed: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
