"""Test the selector, including its CLI and conservative merge-group semantics."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts/ci"))
from ios_test_selector import changed_paths, choose, load_map, resolve, observe, verify


def synthetic_inventory(mapping):
    # Class is intentionally arbitrary: the UI test optimization PR may split it.
    methods = set().union(*(set(v) for v in mapping["groups"].values()))
    return ["GameJournalTests/ApplicationTests/testUnit()"] + [
        f"GameJournalUITests/NewClass/{method}()" for method in sorted(methods)]


def result(ident, status="Passed"):
    return {"nodeType": "Test Case", "nodeIdentifierURL": f"test://com.apple.xcode/GameJournal/{ident}",
            "result": status, "durationInSeconds": 10.0}


class ImpactSelectorTests(unittest.TestCase):
    def setUp(self):
        self.mapping = load_map(ROOT / "Tests/IOSTestImpactMap.json")
        self.ids = synthetic_inventory(self.mapping)

    def test_catalog_selects_editor_and_always_smoke_and_all_app_hosted(self):
        groups, reason = choose([{"status": "M", "path": "GameJournal/GameCatalog.swift"}], self.mapping)
        self.assertIsNone(reason)
        selected, omitted = resolve(self.ids, self.mapping, groups)
        self.assertIn("GameJournalTests/ApplicationTests/testUnit", selected)
        for method in self.mapping["always"] + self.mapping["groups"]["editor"]:
            self.assertIn("GameJournalUITests/NewClass/" + method, selected)
        self.assertIn("GameJournalUITests/NewClass/testAutomaticConsentAndStop", omitted)
        self.assertEqual(set(selected) | set(omitted), {i.removesuffix("()") for i in self.ids})
        self.assertFalse(set(selected) & set(omitted))

    def test_inventory_drift_falls_back_even_when_paths_are_mapped(self):
        for inventory in (self.ids[1:], self.ids[:-1], self.ids + ["GameJournalUITests/New/testNew"],
                          self.ids + ["GameJournalUITests/Different/testOverviewAndNavigation"]):
            with self.assertRaises(ValueError):
                resolve(inventory, self.mapping, ["editor"])

    def test_unknown_renamed_new_deleted_and_cross_cutting_paths_are_full(self):
        for status, path in [
            ("M", "GameJournal/Store.swift"), ("M", "GameJournal/GameJournalApp.swift"),
            ("M", "GameJournal/Models.swift"), ("M", "GameJournal/Theme.swift"),
            ("M", "Tests/iOSUI/SessionEditorUITests.swift"), ("M", "README.md"),
            ("M", "GameJournal.xcodeproj/project.pbxproj"),
            ("M", ".github/workflows/pr-tests.yml"), ("M", "Tests/IOSTestImpactMap.json"),
            ("M", "GameJournal/Unmapped.swift"), ("A", "GameJournal/GameCatalog.swift"),
            ("D", "GameJournal/GameCatalog.swift"), ("R100", "GameJournal/GameCatalog.swift"),
        ]:
            with self.subTest(status=status, path=path):
                groups, reason = choose([{"status": status, "path": path}], self.mapping)
                self.assertEqual(groups, [])
                self.assertTrue(reason)
        self.assertTrue(choose([], self.mapping)[1])

    def test_historical_pr_replay_from_changed_filename_lists(self):
        # GitHub changed-file lists for actual PRs #276, #283, #273.
        # Treating all paths as modifications is deliberately more permissive
        # than the real planner. These must still force full.
        changes = {
            276: ["GameJournal/AnalyticsConsent.swift", "GameJournal/GameJournalApp.swift",
                  "GameJournal/GroupInvitationViews.swift", "GameJournal/ProductAnalytics.swift",
                  "GameJournal/SessionRecap.swift", "GameJournal/SessionSharingViews.swift",
                  "GameJournal/Store.swift", "Tests/StoreTests.swift", "Tests/iOS/ApplicationTests.swift",
                  "Tests/iOS/SessionRecapUITests.swift", "Tests/iOS/UITestJournal.swift",
                  "Tests/iOSUI/SessionEditorUITests.swift", "docs/product-analytics.md"],
            283: ["GameJournal/GameCatalog.swift", "README.md", "Tests/GameCatalogTests.swift",
                  "Tests/test_app_signing.py", "Tests/test_preview_catalog.py", "docs/authenticated-catalog.md",
                  "docs/iphone-previews.md", "docs/testflight.md", "scripts/ci/app_signing.py"],
            273: [".github/workflows/pr-tests.yml", "Tests/README.md", "Tests/test_ios_ci_reports.py",
                  "scripts/ci/ios-tests.sh"],
        }
        for pr, filenames in changes.items():
            with self.subTest(pr=pr):
                self.assertTrue(choose([{"status": "M", "path": p} for p in filenames], self.mapping)[1])
        # The two real UI relaunch failures from #276 are also permanent smoke
        # tests in an otherwise eligible selective run.
        self.assertIn("testCatalogSelectionAndLinkedRecent", self.mapping["always"])
        self.assertIn("testPlayAgainAndManualSaveOpenNewDetailsAndReturnToHistory", self.mapping["always"])

    def test_exact_merge_group_range_and_cli_shadow_or_selected(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            def git(*args):
                return subprocess.check_output(["git", "-C", directory, *args], stderr=subprocess.DEVNULL).decode().strip()
            git("init"); git("config", "user.email", "fixture@example.invalid"); git("config", "user.name", "fixture")
            (root / "GameJournal").mkdir()
            for name in ("GameCatalog.swift", "AllSessionsView.swift", "Store.swift"):
                (root / "GameJournal" / name).write_text("initial")
            git("add", "."); git("commit", "-m", "base")
            base = git("rev-parse", "HEAD")
            (root / "GameJournal/GameCatalog.swift").write_text("first queued change")
            git("add", "."); git("commit", "-m", "queued 1")
            prior = git("rev-parse", "HEAD")
            (root / "GameJournal/AllSessionsView.swift").write_text("second queued change")
            git("add", "."); git("commit", "-m", "queued 2")
            head = git("rev-parse", "HEAD")
            self.assertEqual({x["path"] for x in changed_paths(root, base, head)},
                             {"GameJournal/GameCatalog.swift", "GameJournal/AllSessionsView.swift"})
            self.assertEqual(len(changed_paths(root, prior, head)), 1)
            with self.assertRaises(ValueError):
                changed_paths(root, base, prior)
            for invalid_base in ("", "x", "a"*40):
                with self.assertRaises((ValueError, subprocess.SubprocessError)):
                    changed_paths(root, invalid_base, head)
            with self.assertRaises(ValueError):
                changed_paths(root, base, "")
            inventory = root / "inventory.json"
            inventory.write_text(json.dumps({"errors": [], "values": [{"enabledTests": [
                {"identifier": i} for i in self.ids]}]}))
            output = root / "plan.json"
            selectors = root / "selectors.txt"
            command = [sys.executable, "-B", str(ROOT / "scripts/ci/ios_test_selector.py"), "plan",
                       "--base", base, "--head", head, "--root", directory,
                       "--mapping", str(ROOT / "Tests/IOSTestImpactMap.json"),
                       "--output", str(output), "--selectors", str(selectors)]
            self.assertEqual(subprocess.check_output(command + ["--mode", "shadow"], text=True).strip(), "candidate")
            self.assertEqual(subprocess.check_output(command + ["--mode", "shadow", "--inventory", str(inventory)],
                                                      text=True).strip(), "full")
            self.assertFalse(selectors.read_text())
            shadow = json.loads(output.read_text())
            self.assertTrue(shadow["omitted"])
            self.assertEqual(subprocess.check_output(command + ["--mode", "selected", "--inventory", str(inventory)],
                                                      text=True).strip(), "selected")
            self.assertEqual(selectors.read_text().splitlines(), shadow["selected"])
            inventory.write_text('{"errors":["enumeration failed"]}')
            self.assertEqual(subprocess.check_output(command + ["--mode", "selected", "--inventory", str(inventory)],
                                                      text=True).strip(), "full")
            self.assertFalse(selectors.read_text())
            (root / "GameJournal/Store.swift").write_text("cross-cutting")
            git("add", "."); git("commit", "-m", "queued 3")
            self.assertTrue(choose(changed_paths(root, base, git("rev-parse", "HEAD")), self.mapping)[1])

    def test_exact_results_and_shadow_missed_failure(self):
        selected, omitted = resolve(self.ids, self.mapping, ["editor"])
        with tempfile.TemporaryDirectory() as d:
            report = Path(d)
            plan_path = report / "selection.json"
            plan_path.write_text(json.dumps({"execution": "selected", "base_sha": "a"*40, "head_sha": "b"*40,
                                              "reason": "fixture", "selected": selected, "omitted": omitted}))
            def write_cases(ids, bad=None, summary_fail=0):
                (report / "executed-tests.json").write_text(json.dumps(
                    {"testNodes": [result(i, "Failed" if i == bad else "Passed") for i in ids]}))
                (report / "summary.json").write_text(json.dumps({"totalTestCount": len(ids),
                    "passedTests": len(ids)-summary_fail, "failedTests": summary_fail}))
            write_cases(selected)
            self.assertEqual(verify(report, plan_path), 0)
            write_cases(selected[:-1])
            self.assertEqual(verify(report, plan_path), 2)
            write_cases(selected, bad=selected[0])
            self.assertEqual(verify(report, plan_path), 3)
            write_cases(selected, summary_fail=1)
            self.assertEqual(verify(report, plan_path), 3)
            write_cases(selected + omitted, bad=omitted[0], summary_fail=1)
            output = report / "observation.json"
            observe(report, plan_path, output, "full")
            observed = json.loads(output.read_text())
            self.assertEqual(observed["omitted_failures"], [omitted[0]])
            self.assertEqual(observed["omitted_test_seconds"], len(omitted)*10.0)
            self.assertTrue(observed["complete_inventory"])


    def test_real_runner_entrypoint_with_stubbed_xcode(self):
        # Exercise the production shell flow, not a second implementation of
        # selection. These doubles simulate Xcode's result and coverage exports.
        for mode, gate, test_exit, incomplete, planner, expected in [
            ("shadow", 0, 0, False, "normal", ["full"]),
            ("selected", 0, 0, False, "normal", ["selected"]),
            ("selected", 1, 0, False, "normal", ["selected", "full"]),
            ("selected", 0, 0, True, "normal", ["selected", "full"]),
            ("selected", 0, 65, False, "normal", ["selected"]),
            ("selected", 0, 0, False, "nonzero", ["full"]),
            ("selected", 0, 0, False, "malformed", ["full"]),
            ("selected", 0, 0, False, "enumeration", ["full"]),
            ("selected", 0, 0, False, "missing-plan", ["full"]),
        ]:
            with self.subTest(mode=mode, gate=gate, test_exit=test_exit, incomplete=incomplete, planner=planner):
                with tempfile.TemporaryDirectory(prefix="ledger selection ") as d:
                    root = Path(d)
                    scripts = root / "scripts/ci"
                    scripts.mkdir(parents=True)
                    for filename in ["ios-tests.sh", "ios-test-selection.sh", "ios-test-selection-plan.sh",
                                     "ios_test_selector.py", "ios_test_shards.py", "coverage_gate.py"]:
                        shutil.copyfile(ROOT / "scripts/ci" / filename, scripts / filename)
                    if planner == "missing-plan":
                        (scripts / "ios-test-selection-plan.sh").write_text("prepare_test_selection() { :; }\n")
                    elif planner == "nonzero":
                        (scripts / "ios_test_selector.py").write_text("raise SystemExit(9)\n")
                    elif planner == "malformed":
                        (scripts / "ios_test_selector.py").write_text(
                            'import sys, pathlib\n'
                            'pathlib.Path(sys.argv[sys.argv.index("--output")+1]).write_text("malformed")\n'
                            'print("selected")\n')
                    (root / "Tests").mkdir()
                    shutil.copyfile(ROOT / "Tests/IOSTestImpactMap.json", root / "Tests/IOSTestImpactMap.json")
                    # Import the real coverage module in the selector process;
                    # only replace the expensive CLI coverage operation.
                    text = (scripts / "coverage_gate.py").read_text()
                    (scripts / "coverage_gate.py").write_text(text.replace(
                        'sys.exit(main())', 'sys.exit(int(__import__("os").environ["FIXTURE_GATE"]))'))
                    binary = root / "bin"
                    binary.mkdir()
                    fixture_inventory = root / "inventory.json"
                    fixture_inventory.write_text(json.dumps({"errors": [], "values": [{"enabledTests": [
                        {"identifier": i} for i in self.ids]}]}))
                    stubs = {
                        "git": r"""#!/bin/bash
case "$*" in
*'rev-parse HEAD') printf '%040d\n' 1 ;;
*'merge-base --is-ancestor'*) exit 0 ;;
*'diff --name-status'*) printf 'M\0GameJournal/GameCatalog.swift\0' ;;
*) exit 2 ;;
esac
""",
                        "uname": "#!/bin/bash\necho arm64\n",
                        "uuidgen": "#!/bin/bash\necho fixture\n",
                        "xcodebuild": """#!/usr/bin/env python3
import os, pathlib, json, sys
args = sys.argv[1:]
if "build-for-testing" in args:
    products = pathlib.Path(args[args.index("-derivedDataPath")+1])/"Build/Products"
    products.mkdir(parents=True, exist_ok=True)
    (products/"fixture.xctestrun").touch()
elif "-enumerate-tests" in args:
    if os.environ["FIXTURE_PLANNER"]=="enumeration": sys.exit(2)
    path = pathlib.Path(args[args.index("-test-enumeration-output-path")+1])
    path.write_text(pathlib.Path(os.environ["FIXTURE_INVENTORY"]).read_text())
elif "-resultBundlePath" in args:
    bundle = pathlib.Path(args[args.index("-resultBundlePath")+1])
    bundle.mkdir()
    flags = [arg.split(":",1)[1] for arg in args if arg.startswith("-only-testing:")]
    mode = "selected" if flags else "full"
    with open(os.environ["FIXTURE_LOG"], "a") as f: f.write(mode+"\\n")
    ids = flags or [i["identifier"].removesuffix("()") for i in
        json.load(open(os.environ["FIXTURE_INVENTORY"]))["values"][0]["enabledTests"]]
    if flags and os.environ["FIXTURE_INCOMPLETE"] == "1": ids=ids[:-1]
    nodes = [{"nodeType":"Test Case","nodeIdentifierURL":"test://com.apple.xcode/GameJournal/"+i,
        "result":"Passed","durationInSeconds":1} for i in ids]
    exit_code = int(os.environ["FIXTURE_TEST_EXIT"]) if flags else 0
    if exit_code: nodes[0]["result"]="Failed"
    (bundle/"tests.json").write_text(json.dumps({"testNodes":nodes}))
    (bundle/"summary.json").write_text(json.dumps({"totalTestCount":len(nodes),
        "passedTests":len(nodes)-bool(exit_code),"failedTests":int(bool(exit_code))}))
    sys.exit(exit_code)
else:
    sys.exit(2)
""",
                        "xcrun": """#!/bin/bash
set -eu
case "$1 $2" in
'simctl list') echo '{"runtimes":[{"isAvailable":true,"identifier":"com.apple.CoreSimulator.SimRuntime.iOS-18-5","version":"18.5"}]}' ;;
'simctl create') echo fixture-device ;;
'simctl shutdown'|'simctl delete') test "$3" = fixture-device ;;
'xcresulttool get') cat "$6/$4.json" ;;
'xccov view') echo '{"targets":[]}' ;;
*) exit 2 ;;
esac
""",
                    }
                    for name, content in stubs.items():
                        stub = binary / name
                        stub.write_text(content)
                        stub.chmod(0o755)
                    report = root / "report"
                    report.mkdir()
                    for name in ["model-tests.lcov", "store-tests.lcov"]:
                        (report / name).write_text("fixture")
                    log = root / "calls.txt"
                    env = {**os.environ, "PATH": f"{binary}{os.pathsep}{os.environ['PATH']}",
                           "IOS_TEST_REPORT_DIR": str(report), "IOS_TEST_SELECTION_MODE": mode,
                           "IOS_TEST_BASE_SHA": "0"*40, "IOS_TEST_HEAD_SHA": "0"*39+"1",
                           "FIXTURE_INVENTORY": str(fixture_inventory), "FIXTURE_LOG": str(log),
                           "FIXTURE_GATE": str(gate), "FIXTURE_TEST_EXIT": str(test_exit),
                           "FIXTURE_PLANNER": planner,
                           "FIXTURE_INCOMPLETE": str(int(incomplete))}
                    env.pop("GITHUB_STEP_SUMMARY", None)
                    process = subprocess.run(["bash", str(scripts / "ios-test-selection.sh")],
                                             env=env, capture_output=True, text=True)
                    self.assertEqual(process.returncode, 1 if planner == "missing-plan" else test_exit, process.stdout + process.stderr)
                    self.assertEqual(log.read_text().splitlines(), expected, process.stdout + process.stderr)
                    if planner == "missing-plan":
                        self.assertIn("Missing active selection plan", process.stderr)
                        continue
                    observed = json.loads((report / "selection-observation.json").read_text())
                    self.assertEqual(observed["execution"], "full-fallback" if len(expected) == 2 else expected[0])
                    self.assertTrue((report / "TestResults.xcresult").exists())
                    self.assertEqual((report / "selected-candidate/TestResults.xcresult").exists(), len(expected)==2)


if __name__ == "__main__":
    unittest.main()
