import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


def workflow(name):
    return json.loads(subprocess.check_output(
        ["ruby", "-ryaml", "-rjson", "-e", "puts JSON.generate(YAML.safe_load(STDIN.read))"],
        input=(ROOT / ".github" / "workflows" / name).read_bytes()))


class StaticAnalysisTests(unittest.TestCase):
    def test_codeql_scans_actions_without_macos_or_swift_build(self):
        job = workflow("codeql.yml")["jobs"]["analyze"]
        self.assertEqual(job["name"], "Analyze (actions)")
        self.assertEqual(job["runs-on"], "ubuntu-latest")
        self.assertNotIn("strategy", job)
        self.assertEqual(job["steps"][1]["with"]["languages"], "actions")
        self.assertEqual(job["steps"][2]["with"]["category"], "/language:actions")
        self.assertNotIn("xcodebuild", str(job))

    def test_static_analysis_runs_before_merge_not_on_main_push(self):
        config = workflow("swift-static-analysis.yml")
        # Ruby's YAML 1.1 parser serializes the unquoted 'on' key as "true".
        triggers = config.get("on", config.get("true"))
        self.assertEqual(set(triggers), {"pull_request", "merge_group", "schedule", "workflow_dispatch"})
        self.assertEqual(set(triggers["pull_request"]["types"]),
                         {"opened", "reopened", "synchronize", "ready_for_review"})
        self.assertEqual(triggers["merge_group"]["types"], ["checks_requested"])
        self.assertTrue(triggers["schedule"])
        self.assertNotIn("push", triggers)

    def test_static_analysis_is_linux_pinned_local_and_sarif_scoped(self):
        config = workflow("swift-static-analysis.yml")
        self.assertEqual(config["permissions"], {"contents": "read"})
        lint, scan = (config["jobs"][name] for name in ("swiftlint", "semgrep"))
        for job in (lint, scan):
            self.assertEqual(job["runs-on"], "ubuntu-latest")
            self.assertIn("--network none", str(job))
            self.assertIn(":ro", str(job))
            self.assertIn("@sha256:", str(job))
        self.assertIn("--strict", str(lint))
        self.assertIn("--metrics=off", str(scan))
        self.assertIn("--error", str(scan))
        self.assertIn("head.repo.id", scan["if"])
        self.assertEqual(scan["permissions"]["security-events"], "write")
        upload = scan["steps"][-1]
        self.assertEqual(upload["with"]["category"], "/semgrep:swift")
        self.assertIn("!cancelled()", upload["if"])
        self.assertNotIn("success()", upload["if"])

    def report(self, config):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "GameJournal").mkdir()
            (root / "GameJournal/Test.swift").touch()
            data = root / "report.json"
            data.write_text(json.dumps(config))
            return subprocess.run([sys.executable, str(ROOT / "scripts/ci/semgrep_report.py"), str(data)],
                                  cwd=root, capture_output=True, text=True)

    def test_report_detects_missing_files_and_unexpected_error(self):
        valid = {"paths": {"scanned": ["GameJournal/Test.swift"]}, "results": [], "errors": []}
        self.assertEqual(self.report(valid).returncode, 0)
        self.assertNotEqual(self.report({**valid, "paths": {"scanned": []}}).returncode, 0)
        self.assertNotEqual(self.report({**valid, "errors": [{"type": "Timeout"}]}).returncode, 0)
        partial = self.report({**valid, "errors": [{"type": ["PartialParsing"], "path": "GameJournal/Test.swift"}]})
        self.assertEqual(partial.returncode, 0)
        self.assertIn("not complete coverage", partial.stdout)
