from pathlib import Path
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts/ci"))
try:
    import ios_test_shards as shards
finally:
    sys.path.pop(0)


A = "GameJournalUITests/FlowTests/testA()"
B = "GameJournalUITests/FlowTests/testB()"
C = "GameJournalTests/ApplicationTests/testC()"
D = "GameJournalUITests/FlowTests/testD()"


class IOSShardTests(unittest.TestCase):
    def test_enumeration_uses_every_enabled_test_and_no_disabled_tests(self):
        data = {"errors": [], "values": [{"enabledTests": [{"identifier": t} for t in (A, B, C, D)],
                                          "disabledTests": [{"identifier": "ignored"}]}]}
        self.assertEqual(shards.discover(data), [A, B, C, D])
        data["values"].append(data["values"][0])
        with self.assertRaises(ValueError):
            shards.discover(data)

    def test_discovery_skips_only_the_single_empty_recap_helper(self):
        helper = "GameJournalUITests/RecapUITestCase"

        def discover(*extra):
            enabled = [{"identifier": name} for name in (A, helper, B, C, *extra)]
            return shards.discover({"errors": [], "values": [{"enabledTests": enabled}]})

        self.assertEqual(discover(), [A, B, C])
        for entry in (helper, helper + "/testUnexpected()", "GameJournalUITests/UnknownClass"):
            with self.subTest(entry=entry), self.assertRaises(ValueError):
                discover(entry)

    def test_execution_inventory_uses_target_qualified_test_cases(self):
        node = {"nodeType": "Test Case",
                "nodeIdentifierURL": "test://com.apple.xcode/GameJournal/GameJournalTests/ApplicationTests/testC",
                "children": [{"nodeType": "Attachment"}]}
        results = {"testNodes": [{"nodeType": "Test Plan", "children": [node]}]}
        self.assertEqual(shards.executed_ids(results), [C.removesuffix("()")])
        results["testNodes"][0]["children"].append(node)
        with self.assertRaises(ValueError):
            shards.executed_ids(results)

    def test_weighted_partition_is_complete_unique_and_order_independent(self):
        ids = [A, B, C, D]
        weights = {A: 100, B: 60, C: 2, D: 50}
        split, loads = shards.plan_tests(ids, weights)
        self.assertEqual(split, [[A], [B], [D, C]])
        self.assertEqual(loads, [100, 60, 52])
        self.assertEqual(shards.plan_tests(ids[::-1], weights), (split, loads))
        with self.assertRaises(ValueError):
            shards.plan_tests([A, B, C, C], weights)

    def test_weights_read_target_qualified_durations_and_require_complete_compatible_shards(self):
        ipad = "GameJournalUITests/IPadSessionUITests/testIPadOnly()"
        identifiers = [A, C, ipad]
        with tempfile.TemporaryDirectory() as temp:
            dirs = [Path(temp) / str(i) for i in range(1, 4)]
            for i, (directory, test) in enumerate(zip(dirs, identifiers), 1):
                directory.mkdir()
                (directory / "xcode-version.txt").write_text("Xcode 27.2")
                (directory / "runtime.txt").write_text("iOS 27.2")
                shards.write_json(directory / "shard-coverage.json", {
                    "shard": i, "tests": [test], "commit": "one", "build": "build1",
                })
                node = {"nodeType": "Test Case", "result": "Skipped" if test == ipad else "Passed",
                        "nodeIdentifierURL": "test://com.apple.xcode/GameJournal/" + test.removesuffix("()"),
                        "durationInSeconds": 20.3 if test == A else 0.02}
                shards.write_json(directory / "executed-tests.json", {"testNodes": [node]})
            self.assertEqual(shards.observed_weights(dirs), {A: 20.3, C: 0.1, ipad: 0.1})
            with self.assertRaisesRegex(ValueError, "complete timing reports"):
                shards.observed_weights(dirs[:2])
            shard_two = dirs[1] / "executed-tests.json"
            data = shards.read_json(shard_two)
            data["testNodes"][0]["result"] = "Skipped"
            shards.write_json(shard_two, data)
            with self.assertRaisesRegex(ValueError, "passing duration"):
                shards.observed_weights(dirs)
            data["testNodes"][0]["result"] = "Passed"
            shards.write_json(shard_two, data)
            (dirs[2] / "xcode-version.txt").write_text("Xcode 27.3")
            with self.assertRaisesRegex(ValueError, "Inconsistent timing reports"):
                shards.observed_weights(dirs)

    def setUp(self):
        self.root = Path("/gate-checkout")
        self.source = self.root / "GameJournal/App.swift"
        self.lengths = {self.source: 4}
        self.manifest = {"build": "latest", "shards": [[A], [B], [C]]}
        self.reports = [
            {"build": "latest", "commit": "abc", "shard": i,
             "tests": [test], "lines": {"GameJournal/App.swift": lines}}
            for i, (test, lines) in enumerate(zip([A, B, C], [
                {"1": True, "2": False, "3": False},
                {"1": True, "2": True, "3": False},
                {"1": False, "2": False, "3": False, "4": True},
            ]), 1)
        ]

    def merge(self, reports):
        return shards.merge_reports(self.manifest, reports, "abc", self.lengths, self.root)

    def test_union_counts_overlapping_hits_only_once(self):
        self.assertEqual(self.merge(self.reports), {self.source: {1: True, 2: True, 3: False, 4: True}})

    def test_missing_shard_fails_closed(self):
        with self.assertRaisesRegex(ValueError, "three"):
            self.merge(self.reports[:2])

    def test_mismatched_build_commit_or_test_selection_fails(self):
        for replacement in ({"build": "prior"}, {"commit": "def"}, {"shard": 1}, {"tests": [A]}):
            with self.subTest(replacement=replacement), self.assertRaises(ValueError):
                self.merge([self.reports[0], {**self.reports[1], **replacement}, self.reports[2]])

    def test_invalid_source_or_count_fails_closed(self):
        for invalid in ({}, {"GameJournal/App.swift": {}}, {"GameJournal/App.swift": {"1": 1}},
                        {"GameJournal/App.swift": {"5": True}}):
            with self.subTest(invalid=invalid), self.assertRaises(ValueError):
                self.merge([{**self.reports[0], "lines": invalid}, *self.reports[1:]])

    def test_coverage_paths_are_rebased_from_build_runner(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp).resolve()
            source = root / "GameJournal/App.swift"
            source.parent.mkdir()
            source.touch()
            recorded = Path("/different-mac")
            report = {"targets": [{"files": [{"path": "/different-mac/GameJournal/App.swift",
                                               "coveredLines": 1, "executableLines": 2, "lineCoverage": .5}]}]}
            self.assertEqual(shards.application_lines(report, root, recorded), {source: (1, 2)})
