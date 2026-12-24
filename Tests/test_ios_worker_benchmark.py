import json
from pathlib import Path
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts/ci"))

from ios_worker_benchmark import (MIB, booted_devices, compare, eligibility,
                                  pressure_percent, process_rss, sample_summary,
                                  swap_used, vm_counters)


class WorkerMemoryTests(unittest.TestCase):
    def test_memory_parsers(self):
        raw = """Mach Virtual Memory Statistics: (page size of 16384 bytes)
Pages free:               100.
Pages speculative:        200.
Pages wired down:         300.
Pages occupied by compressor: 500.
Swapouts:                  20.
"""
        self.assertEqual(vm_counters(raw)["compressor"], 500 * 16384)
        self.assertEqual(vm_counters(raw)["swapouts"], 20 * 16384)
        self.assertEqual(pressure_percent("System-wide memory free percentage: 75%"), 75)
        self.assertEqual(swap_used("total = 512.00M  used = 12.50M  free = 499.50M"), int(12.5 * MIB))
        sizes, counts = process_rss("""  61440 /path/GameJournalUITests-Runner
  32768 /another/path/GameJournalUITests-Runner
  61440 /path/GameJournal
  40960 /Library/Developer/CoreSimulator/Volumes/iOS/Some Process
  10240 /usr/bin/unrelated
""")
        self.assertEqual(counts, {"ui_runner": 2, "app": 1, "simulator": 1})
        self.assertEqual(sizes["ui_runner"], 92 * MIB)
        raw_devices = json.dumps({"devices": {
            "com.apple.CoreSimulator.SimRuntime.iOS-27-2": [
                {"name": "Clone 1 of Ledger CI 123", "state": "Booted"},
                {"name": "Clone 2 of Ledger CI 123", "state": "Booted"},
                {"name": "Ledger CI 123", "state": "Shutdown"},
            ],
            "com.apple.CoreSimulator.SimRuntime.tvOS-27-2": [{"state": "Booted"}],
        }})
        self.assertEqual(booted_devices(raw_devices), (2, 2))

    def test_summary_and_headroom_guard(self):
        def sample(free_percent, free, swap, runner_count):
            return {"physical_bytes": 8192 * MIB, "logical_cpus": 6,
                    "memory_pressure_free_percent": free_percent,
                    "vm_bytes": {"free": free * MIB, "speculative": 100 * MIB,
                                 "wired": 1000 * MIB, "compressor": 10 * MIB,
                                 "swapouts": swap},
                    "swap_used_bytes": 0, "process_rss_bytes": {"ui_runner": 200 * MIB},
                    "process_counts": {"ui_runner": runner_count},
                    "booted_ios_devices": runner_count, "booted_ledger_clones": 0}
        rows = [
            {**value, "elapsed_seconds": i * 10}
            for i, value in enumerate([sample(90, 5000, 0, 0), sample(55, 2000, 0, 1), sample(60, 2500, 0, 1)])
        ]
        measured = sample_summary(rows)
        self.assertEqual(measured["peak_nonfree_increase_bytes"], 3000 * MIB)
        self.assertEqual(measured["minimum_free_percent"], 55)
        self.assertEqual(eligibility(measured), [])
        self.assertTrue(eligibility({**measured, "minimum_free_percent": 30}))
        self.assertTrue(eligibility({**measured, "swapout_bytes": 4096}))
        self.assertTrue(eligibility({**measured, "peak_simultaneous_ui_runners": 0}))
        self.assertTrue(eligibility(sample_summary(rows + [{"error": "TimeoutExpired"}])))
        self.assertFalse(eligibility({**measured, "samples": 100, "failed_samples": 1}))
        self.assertTrue(eligibility({**measured, "samples": 100, "failed_samples": 1,
                                     "maximum_valid_sample_gap_seconds": 40}))

    def test_missing_counters_fail_closed(self):
        for operation, raw in ((vm_counters, "nothing"), (pressure_percent, "unknown"),
                               (swap_used, "unknown")):
            with self.assertRaises(ValueError):
                operation(raw)


class WorkerComparisonTests(unittest.TestCase):
    cases = {
        "GameJournalTests/HostedTests/testA": "Passed",
        "GameJournalUITests/FlowTests/testB": "Passed",
        "GameJournalUITests/IPadSessionUITests/testC": "Skipped",
    }

    def arm(self, directory, workers, seconds, memory_overrides=None, cases=None, coverage=79):
        directory.mkdir()
        cases = self.cases if cases is None else cases
        (directory / "executed-tests.json").write_text(json.dumps({"testNodes": [
            {"nodeType": "Test Case", "nodeIdentifierURL": "test://com.apple.xcode/GameJournal/" + test,
             "result": result}
            for test, result in cases.items()
        ]}))
        (directory / "summary.json").write_text(json.dumps({
            "totalTestCount": len(cases), "failedTests": 0, "passedTests": sum(r == "Passed" for r in cases.values())
        }))
        (directory / "worker-memory.json").write_text(json.dumps({
            "status": 0, "workers": workers, "physical_bytes": 8192 * MIB, "logical_cpus": 6,
            "samples": 100, "failed_samples": 0, "last_sample_valid": True,
            "maximum_valid_sample_gap_seconds": 20, "peak_simultaneous_ui_runners": workers,
            "peak_booted_ios_devices": workers, "peak_booted_ledger_clones": workers if workers == 2 else 0,
            "swapout_bytes": 0, "swap_used_increase_bytes": 0, "idle_free_percent": 90,
            "minimum_free_percent": 55 if workers == 1 else 30, **(memory_overrides or {}),
        }))
        (directory / "test-workers.txt").write_text(str(workers))
        (directory / "ios-timings.tsv").write_text(f"simulator-setup\t1\t0\nxcodebuild\t{seconds}\t0\ncoverage-export\t2\t0\n")
        (directory / "coverage.md").write_text(f"PASS: {coverage}/100 application lines covered ({coverage}%); minimum 70.0%.\n")
        (directory / "benchmark-meta.txt").write_text("same source, tools and runtime")

    def fixture(self, root):
        inventory = root / "inventory.json"
        inventory.write_text(json.dumps({"errors": [], "values": [{"enabledTests": [
            {"identifier": name + "()"} for name in self.cases
        ]}]}))
        return inventory, root / "serial", root / "parallel", root / "comparison.json"

    def test_same_inventory_gate_and_speedup(self):
        with tempfile.TemporaryDirectory() as tmp:
            inv, serial, parallel, out = self.fixture(Path(tmp))
            self.arm(serial, 1, 2400)
            self.arm(parallel, 2, 1400)
            self.assertEqual(compare(inv, serial, None, out), 0)
            self.assertEqual(compare(inv, serial, parallel, out), 0)
            data = json.loads(out.read_text())
            self.assertEqual(data["recommendation"], "two-worker candidate")
            self.assertAlmostEqual(data["saved_test_fraction"], 1 - 1400 / 2400)

    def test_ineligible_single_worker_does_not_recommend_parallel(self):
        with tempfile.TemporaryDirectory() as tmp:
            inv, serial, parallel, out = self.fixture(Path(tmp))
            self.arm(serial, 1, 2400, {"minimum_free_percent": 22})
            self.assertEqual(compare(inv, serial, None, out), 3)
            self.assertFalse(json.loads(out.read_text())["two_worker_eligible"])

    def test_no_actual_overlap_or_small_savings_keeps_serial(self):
        with tempfile.TemporaryDirectory() as tmp:
            inv, serial, parallel, out = self.fixture(Path(tmp))
            self.arm(serial, 1, 2400)
            self.arm(parallel, 2, 2350, {"peak_simultaneous_ui_runners": 1})
            self.assertEqual(compare(inv, serial, parallel, out), 0)
            data = json.loads(out.read_text())
            self.assertEqual(data["recommendation"], "serial")
            self.assertEqual(len(data["parallel_blockers"]), 2)

    def test_inventory_or_gate_mismatch_raises(self):
        with tempfile.TemporaryDirectory() as tmp:
            inv, serial, parallel, out = self.fixture(Path(tmp))
            self.arm(serial, 1, 2400)
            self.arm(parallel, 2, 1400, cases={"GameJournalUITests/FlowTests/testB": "Passed"})
            with self.assertRaises(ValueError):
                compare(inv, serial, parallel, out)
