from contextlib import contextmanager
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]


class IOSCIReportTests(unittest.TestCase):
    @contextmanager
    def fixture(self):
        with tempfile.TemporaryDirectory(prefix="ledger ci ") as temp:
            root = Path(temp)
            script = root / "scripts/ci/ios-tests.sh"
            script.parent.mkdir(parents=True)
            shutil.copyfile(ROOT / "scripts/ci/ios-tests.sh", script)
            bin_dir = root / "bin"
            bin_dir.mkdir()
            stubs = {
                "uname": '#!/bin/bash\ntest "$1" = -m && echo "${FIXTURE_ARCH:-arm64}"\n',
                "git": '#!/bin/bash\ntest "$*" = "rev-parse HEAD" && echo fixture-commit\n',
                "uuidgen": "#!/bin/bash\necho fixture-uuid\n",
                "xcrun": """#!/bin/bash
set -eu
case "$1 $2" in
  'simctl list') echo '{"runtimes":[{"isAvailable":true,"identifier":"com.apple.CoreSimulator.SimRuntime.iOS-18-5","version":"18.5"}]}' ;;
  'simctl create') echo fixture-device ;;
  'simctl shutdown') test "$3" = fixture-device ;;
  'simctl delete') test "$3" = fixture-device; echo 'deleted fixture device' ;;
  'xcresulttool get')
    test -d "$6"
    case "$4" in
      summary) echo '{"totalTestCount":1,"failedTests":1,"passedTests":0}' ;;
      tests) echo '{"testNodes":[{"nodeType":"Test Case","nodeIdentifierURL":"test://com.apple.xcode/GameJournal/GameJournalUITests/FlowTests/testA","result":"Failed"}]}' ;;
      *) exit 2 ;;
    esac ;;
  'xccov view') test -d "$5"; echo '{"targets":[]}'; exit "${FIXTURE_XCCOV_STATUS:-0}" ;;
  *) exit 2 ;;
esac
""",
                "xcodebuild": """#!/bin/bash
set -eu
if [[ "$1" == -version ]]; then echo fixture-xcode; exit 0; fi
args=" $* "
[[ "$args" == *" ARCHS=${FIXTURE_ARCH:-arm64} "* && "$args" == *" ONLY_ACTIVE_ARCH=YES "* ]]
[[ "$args" == *" -test-timeouts-enabled YES "* && "$args" == *" -default-test-execution-time-allowance 180 "* && "$args" == *" -maximum-test-execution-time-allowance 180 "* ]]
while [[ $# -gt 0 ]]; do
  if [[ "$1" == -resultBundlePath ]]; then
    mkdir "$2"
    exit "${FIXTURE_XCODEBUILD_STATUS:-0}"
  fi
  shift
done
exit 2
""",
            }
            for name, content in stubs.items():
                stub = bin_dir / name
                stub.write_text(content)
                stub.chmod(0o755)
            env = {**os.environ, "PATH": f"{bin_dir}{os.pathsep}{os.environ['PATH']}",
                   "GITHUB_ACTIONS": "true", "RUNNER_ENVIRONMENT": "self-hosted"}
            env.pop("IOS_TEST_REPORT_DIR", None)
            yield root, script, env

    def test_attempts_write_separate_reports_without_touching_old_bundle(self):
        with self.fixture() as (root, script, env):
            old = root / "build/ci/TestResults.xcresult"
            old.mkdir(parents=True)
            marker = old / "keep"
            marker.write_text("old result")
            old_coverage = old.parent / "coverage.json"
            old_coverage.write_text("old coverage")
            command = ["bash", str(script), "--self-hosted-ci"]
            first = subprocess.run(command, env=env, capture_output=True, text=True)
            self.assertEqual(first.returncode, 1)
            self.assertIn("Remove or move", first.stderr)
            for attempt, arch in enumerate(("arm64", "x86_64"), start=1):
                report = root / f"attempt {attempt}"
                result = subprocess.run(command, env={**env, "IOS_TEST_REPORT_DIR": str(report), "FIXTURE_ARCH": arch},
                                        capture_output=True, text=True)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertTrue((report / "TestResults.xcresult").is_dir())
                self.assertEqual((report / "test-timeout-seconds.txt").read_text().strip(), "180")
                self.assertEqual((report / "coverage.json").read_text(), '{"targets":[]}\n')
                timings = (report / "ios-timings.tsv").read_text().splitlines()
                self.assertEqual([line.split("\t")[0] for line in timings],
                                 ["simulator-setup", "xcodebuild", "coverage-export"])
                self.assertTrue(all(line.endswith("\t0") for line in timings))
            failed_report = root / "failed attempt"
            failure = subprocess.run(command, env={**env, "IOS_TEST_REPORT_DIR": str(failed_report),
                                                   "FIXTURE_XCODEBUILD_STATUS": "65"},
                                     capture_output=True, text=True)
            self.assertEqual(failure.returncode, 65, failure.stderr)
            self.assertIn("deleted fixture device", failure.stdout)
            self.assertTrue((failed_report / "TestResults.xcresult").is_dir())
            self.assertTrue((failed_report / "coverage.json").exists())
            self.assertTrue((failed_report / "summary.json").exists())
            self.assertTrue((failed_report / "executed-tests.json").exists())
            timings = (failed_report / "ios-timings.tsv").read_text().splitlines()
            self.assertEqual([line.split("\t")[0] for line in timings], ["simulator-setup", "xcodebuild"])
            self.assertTrue(timings[-1].endswith("\t65"))
            self.assertEqual(marker.read_text(), "old result")
            self.assertEqual(old_coverage.read_text(), "old coverage")

    def test_single_full_run_and_only_failed_or_debug_runs_upload_full_diagnostics(self):
        workflow = json.loads(subprocess.check_output(
            ["ruby", "-ryaml", "-rjson", "-e", "puts JSON.generate(YAML.safe_load(STDIN.read))"],
            input=(ROOT / ".github/workflows/pr-tests.yml").read_bytes()))
        jobs = workflow["jobs"]
        self.assertNotIn("build-full-tests", jobs)
        self.assertNotIn("ios-test-shards", jobs)
        full = jobs["full-tests"]
        self.assertEqual(full["runs-on"], "nomac")
        self.assertNotIn("strategy", full)
        self.assertEqual(full["if"], "github.event_name == 'merge_group'")
        steps = full["steps"]
        commands = "\n".join(step.get("run", "") for step in steps)
        self.assertIn("ios-test-selection.sh", commands)
        self.assertIn("foundation-tests.sh --coverage", commands)
        self.assertIn("coverage_gate.py", commands)
        self.assertIn("--xcresult", commands)
        self.assertIn("model-tests.lcov", commands)
        self.assertIn("store-tests.lcov", commands)
        self.assertIn("full-tests", jobs["required-tests"]["needs"])
        self.assertIn("full-tests", jobs["required-simulator-build"]["needs"])
        uploads = [step for step in steps if step.get("uses", "").startswith("actions/upload-artifact@")]
        compact, diagnostics = uploads
        directory = "${{ env.IOS_TEST_REPORT_DIR }}/"
        self.assertEqual(compact["if"], "${{ !cancelled() && env.IOS_TEST_REPORT_DIR != '' }}")
        self.assertEqual(set(compact["with"]["path"].splitlines()), {
            directory + name for name in ("summary.json", "executed-tests.json", "coverage.json",
                                          "coverage.md", "*.lcov", "ios-timings.tsv",
                                          "test-timeout-seconds.txt",
                                          "xcode-version.txt", "runtime.txt",
                                          "selection.json", "selection-observation.json",
                                          "selected-candidate/selection-observation.json",
                                          "selected-candidate/selected-coverage.md",
                                          "selected-candidate/ios-timings.tsv",
                                          "selected-candidate/summary.json",
                                          "selected-candidate/executed-tests.json",
                                          "selected-candidate/coverage.json",
                                          "selected-candidate/xcodebuild-status.txt")
        })
        self.assertEqual(diagnostics["with"]["path"], directory)
        self.assertEqual(diagnostics["if"],
                         "${{ !cancelled() && env.IOS_TEST_REPORT_DIR != '' && (failure() || runner.debug == '1') }}")

    def test_failed_shards_retain_diagnostics_without_publishing_gate_input(self):
        for test_status, coverage_status, expected in [(65, 0, 65), (65, 9, 65), (0, 9, 9), (0, 0, 1)]:
            with self.subTest(test=test_status, coverage=coverage_status), self.fixture() as (root, script, env):
                for helper in ("ios_test_shards.py", "coverage_gate.py"):
                    shutil.copyfile(ROOT / "scripts/ci" / helper, script.parent / helper)
                report = root / "reports"
                bundle = root / "bundle"
                (bundle / "Products").mkdir(parents=True)
                (bundle / "runtime.txt").write_text("com.apple.CoreSimulator.SimRuntime.iOS-18-5\n")
                (bundle / "xcode-version.txt").write_text("fixture-xcode\n")
                (bundle / "architecture.txt").write_text("arm64\n")
                (bundle / "commit.txt").write_text("fixture-commit\n")
                (bundle / "shard-1.txt").write_text("GameJournalUITests/FlowTests/testA()\n")
                (bundle / "plan.json").write_text('{"shards":[["GameJournalUITests/FlowTests/testA()"]]}')
                result = subprocess.run(
                    ["bash", str(script), "--shard-bundle", str(bundle), "1"],
                    env={**env, "IOS_TEST_REPORT_DIR": str(report), "FIXTURE_XCODEBUILD_STATUS": str(test_status),
                         "FIXTURE_XCCOV_STATUS": str(coverage_status)}, capture_output=True, text=True)
                self.assertEqual(result.returncode, expected, result.stderr)
                if not test_status and not coverage_status:
                    self.assertIn("executed test results did not match", result.stderr)
                self.assertTrue((report / "TestResults.xcresult").is_dir())
                self.assertIn('"failedTests":1', (report / "summary.json").read_text())
                self.assertIn("FlowTests/testA", (report / "executed-tests.json").read_text())
                self.assertIn("targets", (report / "coverage.json").read_text())
                self.assertFalse((report / "shard-coverage.json").exists())
                last = (report / "ios-timings.tsv").read_text().splitlines()[-1].split("\t")
                self.assertEqual(last[0], "xcodebuild" if test_status else "coverage-export")
                self.assertEqual(last[-1], str(expected))
