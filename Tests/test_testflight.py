from contextlib import nullcontext, redirect_stdout
from datetime import date
import io
import json
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch
from urllib.parse import parse_qs, urlsplit
import zipfile


REPO = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(REPO / "scripts/ci"))

import app_signing
import nomac_candidate
import testflight
from testflight_inputs import APP, PROJECT, SCHEME, fingerprint


TODAY = date(2026, 12, 8).isoformat()
YESTERDAY = date(2026, 12, 7).isoformat()
SCHEME_PATH = f"{PROJECT}/xcshareddata/xcschemes/{SCHEME}.xcscheme"
PROJECT_PATH = f"{PROJECT}/project.pbxproj"
FIXTURE_OBJECT_ID = "FFFFFFFFFFFFFFFFFFFF0001"


def scratch_directory():
    parent = REPO / "build/ci"
    parent.mkdir(parents=True, exist_ok=True)
    return tempfile.TemporaryDirectory(prefix="testflight-fixtures-", dir=parent)


def load_workflow(filename):
    # Use the macOS runner's bundled Ruby YAML parser without installing PyYAML.
    workflow = json.loads(subprocess.check_output(
        ["ruby", "-ryaml", "-rjson", "-e", "puts JSON.generate(YAML.safe_load(STDIN.read))"],
        input=(REPO / ".github/workflows" / filename).read_bytes(),
    ))
    # YAML 1.1 parses the unquoted Actions key "on" as boolean true.
    if "true" in workflow:
        workflow["on"] = workflow.pop("true")
    return workflow


class TestFlightWorkflowTests(unittest.TestCase):
    def test_read_only_version_gate_precedes_paid_runner_and_send(self):
        for filename, name in (("testflight.yml", "upload"), ("monday-release.yml", "candidate")):
            jobs = load_workflow(filename)["jobs"]
            gate, delivery = jobs["version-check"], jobs[name]
            self.assertEqual(gate["runs-on"], "ubuntu-latest")
            self.assertEqual(gate["environment"], "testflight-production")
            self.assertEqual(delivery["needs"], "version-check")
            self.assertIn("needs.version-check.outputs.eligible == 'true'", delivery["if"])
            self.assertEqual(delivery["steps"][0]["with"]["ref"], "${{ needs.version-check.outputs.source }}")
            steps = delivery["steps"]
            for name in ("signing", "send"):
                index = next(i for i, step in enumerate(steps) if step.get("id") == name)
                self.assertEqual(steps[index - 1]["run"], "python3 -B scripts/ci/testflight.py upload-check")
                self.assertEqual(steps[index - 1]["if"], "steps.plan.outputs.upload == 'true'")

    def test_distribution_exclusions_apply_to_production_and_downloads(self):
        self.assertIn(app_signing.DISTRIBUTION_EXCLUSIONS, testflight.archive_arguments("Release"))
        steps = load_workflow("pr-tests.yml")["jobs"]["simulator-build"]["steps"]
        build = next(step["run"] for step in steps if "xcodebuild -project" in step.get("run", ""))
        self.assertIn(app_signing.DISTRIBUTION_EXCLUSIONS, build)
        self.assertIn("GoogleService-Info.plist", build)
        self.assertIn("AppCheckDebugProvider", build)

    def test_preview_requires_protected_catalog(self):
        workflow = load_workflow("iphone-preview.yml")
        self.assertEqual(set(workflow["on"]), {"workflow_dispatch"})
        self.assertEqual(set(workflow["on"]["workflow_dispatch"]["inputs"]), {"pr_number", "head_sha"})
        upload = workflow["jobs"]["upload"]
        self.assertEqual(upload["environment"]["name"], "iphone-preview")
        steps = upload["steps"]
        prepare = next(step for step in steps if step.get("id") == "catalog")
        archive = next(step for step in steps if "iphone-preview-sign.sh archive" in step.get("run", ""))
        self.assertLess(steps.index(prepare), steps.index(archive))
        self.assertNotIn("if", prepare)
        for name in ("LEDGER_FIREBASE_PROJECT_ID", "LEDGER_FIREBASE_PROJECT_NUMBER",
                     "LEDGER_FIREBASE_PREVIEW_APP_ID", "LEDGER_FIREBASE_PRODUCTION_APP_ID"):
            binding = "${{ vars." + name + " }}"
            self.assertEqual(prepare["env"][name], binding)
            self.assertEqual(json.dumps(workflow).count(binding), 1)
        self.assertNotIn("LEDGER_LOCAL_CATALOG_DEBUG", json.dumps(workflow))
        self.assertNotIn("LEDGER_PRODUCTION_FIREBASE_PLIST_BASE64", json.dumps(workflow))
        secret = "${{ secrets.PREVIEW_GOOGLE_SERVICE_INFO_BASE64 }}"
        self.assertEqual(prepare["env"]["PREVIEW_GOOGLE_SERVICE_INFO_BASE64"], secret)
        self.assertEqual(json.dumps(workflow).count(secret), 1)
        self.assertEqual(archive["env"]["PREVIEW_CATALOG_SHA256"], "${{ steps.catalog.outputs.sha256 }}")
        self.assertEqual(upload["outputs"]["catalog_sha256"], "${{ steps.catalog.outputs.sha256 }}")
        publish = next(step for step in steps if step.get("id") == "publish")
        self.assertLess(steps.index(archive), steps.index(publish))
        script = (REPO / "scripts/ci/iphone-preview-sign.sh").read_text()
        self.assertLess(script.index("codesign --verify --strict"), script.index('preview_catalog.py" verify'))
        self.assertIn('preview_catalog.py" verify "$app_path"', script)
        for filename in ("testflight.yml", "monday-release.yml", "pr-tests.yml"):
            self.assertNotIn("PREVIEW_GOOGLE_SERVICE_INFO_BASE64", json.dumps(load_workflow(filename)))

    def test_monday_lock_covers_nomac_and_hosted_confirmation_only_on_main(self):
        workflow = load_workflow("monday-release.yml")
        self.assertEqual(set(workflow["on"]), {"schedule", "workflow_dispatch"})
        self.assertEqual(workflow["on"]["schedule"], [{"cron": "37 16 * * 1"}])
        self.assertEqual(workflow["permissions"], {"contents": "read"})
        daily = load_workflow("testflight.yml")
        self.assertEqual(workflow["concurrency"], daily["concurrency"])
        self.assertEqual(workflow["concurrency"], {"group": "testflight-app-luis-gamejournal", "cancel-in-progress": False})
        self.assertEqual(set(workflow["jobs"]), {"version-check", "candidate", "confirm", "preflight", "submit"})
        candidate, confirm = (workflow["jobs"][job] for job in ("candidate", "confirm"))
        self.assertNotIn("uses", candidate)
        self.assertEqual(candidate["runs-on"], "nomac")
        for guard in ("github.repository_id == '1457903488'", "github.ref == 'refs/heads/main'",
                      "github.event.repository.default_branch == 'main'", "github.event_name == 'schedule'",
                      "github.event_name == 'workflow_dispatch'"):
            self.assertIn(guard, candidate["if"])
        self.assertEqual(candidate["permissions"], {"actions": "read", "contents": "read", "id-token": "write"})
        self.assertEqual(confirm["needs"], "candidate")
        self.assertEqual(confirm["runs-on"], "ubuntu-latest")
        self.assertNotIn("id-token", confirm.get("permissions", {}))
        for job in (candidate, confirm):
            self.assertEqual(job["environment"], "testflight-production")
        self.assertEqual(confirm["steps"][-1]["env"]["RELEASE_INTENT"], "${{ needs.candidate.outputs.intent }}")
        self.assertEqual(confirm["steps"][-1]["env"]["RELEASE_DRAFT"], "${{ needs.candidate.outputs.draft }}")

    def test_daily_delivery_is_direct_protected_and_holds_the_lock_through_linux_confirmation(self):
        workflow = load_workflow("testflight.yml")
        self.assertEqual(set(workflow["on"]), {"schedule", "workflow_dispatch"})
        self.assertEqual(workflow["on"]["schedule"], [{"cron": "23 17 * * *"}])
        self.assertEqual(workflow["permissions"], {"contents": "read"})
        self.assertEqual(set(workflow["jobs"]), {"version-check", "upload", "confirm"})
        self.assertNotIn("release_candidate", json.dumps(workflow).lower())
        self.assertNotIn("RELEASE_DRAFT", json.dumps(workflow))
        upload, confirm = workflow["jobs"]["upload"], workflow["jobs"]["confirm"]
        self.assertNotIn("uses", upload)
        self.assertEqual(upload["runs-on"], "nomac")
        monday = load_workflow("monday-release.yml")
        daily_guard = workflow["jobs"]["version-check"]["if"]
        self.assertEqual(daily_guard, upload["if"].split(" && needs.version-check")[0])
        self.assertEqual(daily_guard + " && !inputs.review_build && !inputs.request_submission",
                         monday["jobs"]["version-check"]["if"])
        self.assertIs(monday["on"]["workflow_dispatch"]["inputs"]["request_submission"]["default"], False)
        preflight, submit = (monday["jobs"][name] for name in ("preflight", "submit"))
        self.assertEqual(preflight["needs"], ["candidate", "confirm"])
        self.assertIn(upload["if"].split("(github.event_name")[0].strip(), preflight["if"])
        for guard in ("always() && !cancelled()", "github.event_name == 'workflow_dispatch'",
                      "github.event_name == 'schedule' && vars.REVIEW_ENABLED == 'true'",
                      "needs.candidate.result == 'success' && needs.confirm.result == 'success'",
                      "needs.candidate.result == 'skipped' && needs.confirm.result == 'skipped'",
                      "needs.candidate.outputs.intent != ''", "(inputs.review_build || inputs.request_submission)"):
            self.assertIn(guard, preflight["if"])
        self.assertEqual(preflight["steps"][-1]["env"]["REVIEW_CANDIDATE_INTENT"],
                         "${{ needs.candidate.outputs.intent }}")
        self.assertEqual(preflight["steps"][-1]["env"]["REVIEW_BUILD"], "${{ inputs.review_build }}")
        self.assertEqual(preflight["outputs"], {"digest": "${{ steps.review.outputs.digest }}",
                                               "build": "${{ steps.review.outputs.build }}"})
        self.assertEqual(preflight["environment"], "testflight-production")
        self.assertEqual(submit["environment"], "app-review-production")
        self.assertEqual(submit["steps"][-1]["env"]["REVIEW_ENABLED"], "${{ vars.REVIEW_ENABLED }}")
        self.assertNotIn("REVIEW_ENABLED", preflight["steps"][-1]["env"])
        self.assertNotIn("REVIEW_PILOT", submit["steps"][-1]["env"])
        self.assertEqual(submit["needs"], "preflight")
        self.assertEqual(submit["if"],
                         "always() && !cancelled() && needs.preflight.result == 'success' && "
                         "vars.REVIEW_ENABLED == 'true' && "
                         "(github.event_name == 'schedule' || (github.event_name == 'workflow_dispatch' && inputs.request_submission)) && "
                         "needs.preflight.outputs.digest != '' && needs.preflight.outputs.build != ''")
        self.assertEqual(submit["steps"][-1]["env"]["REVIEW_BUILD"], "${{ needs.preflight.outputs.build }}")
        self.assertEqual(submit["steps"][-1]["env"]["APPROVED_DIGEST"], "${{ needs.preflight.outputs.digest }}")
        for job in (preflight, submit):
            self.assertEqual(job["permissions"], {"actions": "read", "contents": "read"})
            self.assertEqual(job["steps"][0]["with"], {"ref": "${{ github.sha }}", "persist-credentials": False})
        self.assertEqual(upload["permissions"], {"actions": "read", "contents": "read", "id-token": "write"})
        self.assertEqual(upload["steps"][0]["with"], {"ref": "${{ needs.version-check.outputs.source }}", "fetch-depth": 0,
                                                     "persist-credentials": False})
        self.assertEqual(upload["outputs"], {name: "${{ steps.plan.outputs." + name + " }}"
                                             for name in ("planner", "intent", "confirm")})
        self.assertEqual(confirm["needs"], "upload")
        self.assertEqual(confirm["if"], "needs.upload.outputs.confirm == 'true'")
        self.assertEqual(confirm["runs-on"], "ubuntu-latest")
        self.assertNotIn("id-token", confirm.get("permissions", {}))
        self.assertEqual(confirm["steps"][0]["with"], {"ref": "${{ needs.upload.outputs.planner }}",
                                                       "persist-credentials": False})
        self.assertEqual(confirm["steps"][-1]["env"]["TESTFLIGHT_INTENT"], "${{ needs.upload.outputs.intent }}")
        for name in ("ASC_INTERNAL_GROUP_ID", "TESTFLIGHT_INTERNAL_ONLY"):
            self.assertEqual(confirm["steps"][-1]["env"][name], upload["env"][name])
        for job in (upload, confirm):
            self.assertEqual(job["environment"], "testflight-production")
            for step in job["steps"]:
                if "uses" in step:
                    self.assertRegex(step["uses"], r"@[0-9a-f]{40}$")

    def test_nomac_pins_inputs_send_validation_and_receipt_order(self):
        for filename, job in (("monday-release.yml", "candidate"), ("testflight.yml", "upload")):
            with self.subTest(filename=filename):
                self.check_nomac_steps(load_workflow(filename)["jobs"][job]["steps"])

    def check_nomac_steps(self, steps):
        ids = {step["id"]: step for step in steps if "id" in step}
        pin = "d69b8c3c21f6ca8be9719edc2165eccbeee0473e"
        self.assertEqual([step["uses"] for step in steps if "nomac-dot-app" in step.get("uses", "")],
                         [f"nomac-dot-app/actions/{name}@{pin}" for name in ("sign", "testflight")])
        for name in ("signing", "archive", "send"):
            self.assertEqual(ids[name]["if"], "steps.plan.outputs.upload == 'true'")
        self.assertEqual(ids["signing"]["with"], {"path": ids["archive"]["working-directory"],
                                                   "container": PROJECT, "scheme": SCHEME})
        self.assertIn("reserved-source", ids["signing"]["with"]["path"])
        self.assertEqual(ids["archive"]["env"], {
            "NOMAC_XCCONFIG": "${{ steps.signing.outputs.xcconfig }}",
            "NOMAC_EXPORT_OPTIONS": "${{ steps.signing.outputs.export-options }}",
            "NOMAC_TEAM_ID": "${{ steps.signing.outputs.team-id }}",
            "POSTHOG_UPLOAD_DSYM": "${{ vars.LEDGER_POSTHOG_DSYM_UPLOAD }}",
        })
        self.assertEqual(ids["send"]["with"], {"ipa": "${{ steps.archive.outputs.ipa }}", "wait": "sent"})
        self.assertIn("steps.send.outcome == 'success'", ids["acknowledge"]["if"])
        self.assertEqual(set(ids["acknowledge"]["env"].values()),
                         {"${{ steps.send.outputs." + field + " }}" for field in
                          ("upload-id", "state", "bundle-id", "version", "build-number")})
        reservation, receipt = [step for step in steps if "upload-artifact" in step.get("uses", "")]
        self.assertLess(steps.index(reservation), steps.index(ids["signing"]))
        self.assertLess(steps.index(ids["send"]), steps.index(ids["acknowledge"]))
        self.assertLess(steps.index(ids["acknowledge"]), steps.index(receipt))
        self.assertIn("steps.acknowledge.outcome == 'success'", receipt["if"])
        self.assertEqual(receipt["with"]["name"], "${{ steps.plan.outputs.receipt }}")
        for upload in (reservation, receipt):
            self.assertEqual(upload["with"]["path"], "${{ runner.temp }}/testflight-intent.json")
            self.assertEqual(upload["with"]["if-no-files-found"], "error")

    def test_only_daily_dispatch_can_request_the_internal_only_audience(self):
        daily = load_workflow("testflight.yml")
        monday = load_workflow("monday-release.yml")
        name = "internal_only"
        opt_in = daily["on"]["workflow_dispatch"]["inputs"][name]
        self.assertEqual(opt_in["type"], "boolean")
        self.assertIs(opt_in["default"], False)
        self.assertNotIn("workflow_call", daily["on"])
        self.assertNotIn(name, json.dumps(monday))
        self.assertIn(f"inputs.{name}", daily["jobs"]["upload"]["env"]["TESTFLIGHT_INTERNAL_ONLY"])
        for job in (*daily["jobs"].values(), *monday["jobs"].values()):
            if job["steps"][-1].get("run") == "python3 -B scripts/ci/testflight.py version-check":
                continue
            approval = "LEDGER_CATALOG_APPROVED_SHA256"
            self.assertEqual(job.get("env", {}).get(approval) or job["steps"][-1]["env"][approval],
                             "${{ vars.LEDGER_CATALOG_APPROVED_SHA256 }}")
            secret = "LEDGER_PRODUCTION_FIREBASE_PLIST_BASE64"
            self.assertNotIn(secret, job.get("env", {}))
            for step in job["steps"]:
                if step.get("id") == "plan":
                    self.assertEqual(step["env"][secret], "${{ secrets." + secret + " }}")
                    self.assertIn("secrets." + secret, step["env"][secret])
                    for variable in ("LEDGER_FIREBASE_PROJECT_ID", "LEDGER_FIREBASE_PROJECT_NUMBER",
                                     "LEDGER_FIREBASE_PRODUCTION_APP_ID", "LEDGER_FIREBASE_PREVIEW_APP_ID"):
                        self.assertEqual(step["env"][variable], "${{ vars." + variable + " }}")
                else:
                    self.assertNotIn(secret, json.dumps(step))

    def test_production_secrets_stay_scoped_to_their_consumers(self):
        delivery = load_workflow("testflight.yml")
        upload = delivery["jobs"]["upload"]
        self.assertEqual(upload["environment"], "testflight-production")

        api = {"ASC_KEY_ID", "ASC_ISSUER_ID", "ASC_PRIVATE_KEY"}
        signing = {
            "APPLE_DISTRIBUTION_P12_BASE64", "APPLE_DISTRIBUTION_P12_PASSWORD",
            "APPLE_PROVISIONING_PROFILE_BASE64",
        }
        for workflow in (delivery, load_workflow("monday-release.yml")):
            self.assertTrue(all(name not in json.dumps(workflow) for name in signing))
            for job in workflow["jobs"].values():
                self.assertNotIn("secrets.", json.dumps(job.get("env", {})))
                consumers = []
                for step in job["steps"]:
                    if step.get("run") in tuple("python3 -B scripts/ci/testflight.py " + mode for mode in ("plan", "publish", "version-check", "upload-check")):
                        consumers.append(step)
                        for name in api:
                            self.assertEqual(step["env"][name], "${{ secrets." + name + " }}")
                    elif step.get("id") == "review":
                        consumers.append(step)
                        mode = "submit" if job["environment"] == "app-review-production" else "preflight"
                        self.assertEqual(step["run"], "python3 -B scripts/ci/app_review.py " + mode)
                        prefix = "REVIEW_" if mode == "submit" else ""
                        for name in api:
                            self.assertEqual(step["env"][name], "${{ secrets." + prefix + name + " }}")
                    else:
                        self.assertNotIn("secrets.", json.dumps(step))
                self.assertEqual(len(consumers), 3 if job["runs-on"] == "nomac" else 1)


class VersionUploadGuardTests(unittest.TestCase):
    def setUp(self):
        scratch = scratch_directory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name)
        self.outputs = self.root / "outputs"
        self.store = Mock(spec=testflight.AppStore)
        self.store.app = "fixture"
        self.store.list.return_value = []
        self.store.builds.return_value = []
        self.env = {"GITHUB_REPOSITORY": testflight.REPOSITORY, "GITHUB_REPOSITORY_ID": "1457903488",
                    "GITHUB_EVENT_NAME": "schedule", "GITHUB_REF": "refs/heads/main",
                    "GITHUB_WORKFLOW_REF": f"{testflight.REPOSITORY}/{testflight.TESTFLIGHT_WORKFLOW}@refs/heads/main",
                    "GITHUB_JOB": "version-check", "RUNNER_ENVIRONMENT": "github-hosted",
                    "RUNNER_TEMP": str(self.root), "GITHUB_OUTPUT": str(self.outputs),
                    "GITHUB_STEP_SUMMARY": str(self.root / "summary"),
                    "ASC_KEY_ID": "FIXTURE", "ASC_ISSUER_ID": "fixture", "ASC_PRIVATE_KEY": "fixture",
                    "LEDGER_CATALOG_APPROVED_SHA256": "d" * 64}

    @staticmethod
    def row(version, state, platform="IOS"):
        return {"attributes": {"versionString": version, "appVersionState": state, "platform": platform}}

    def run_mode(self, mode, **env):
        with patch.object(testflight.os, "environ", dict(self.env, **env)), \
             patch.object(sys, "argv", ["testflight.py", mode]), \
             patch.object(testflight, "AppStore", return_value=self.store), \
             patch.object(testflight, "command", return_value="a" * 40), \
             patch.object(testflight, "source_version", return_value="1.0.2"), redirect_stdout(io.StringIO()):
            testflight.main()
        self.store.write.assert_not_called()

    def test_preflight_skips_closed_train_and_never_allocates_a_mac(self):
        self.store.list.return_value = [self.row("1.0.2", "READY_FOR_DISTRIBUTION")]
        self.run_mode("version-check")
        self.assertFalse(self.outputs.exists())
        self.assertIn("marketing-version bump PR", (self.root / "summary").read_text())
        self.store.builds.assert_not_called()

    def test_first_release_or_next_patch_is_eligible(self):
        for rows in ([], [self.row("1.0.1", "READY_FOR_SALE")],
                     [self.row("1.0.2", "PREPARE_FOR_SUBMISSION")]):
            with self.subTest(rows=rows):
                self.outputs.unlink(missing_ok=True)
                self.store.list.return_value = rows
                self.run_mode("version-check")
                self.assertIn("eligible=true", self.outputs.read_text())

    def test_numeric_order_platform_and_approval_states(self):
        for state in testflight.APPROVED_VERSION_STATES:
            self.store.list.return_value = [self.row("1.0", state), self.row("3.0", state, "MAC_OS")]
            self.assertIsNotNone(testflight.upload_blocker(self.store, "1.0.0"))
            self.assertIsNone(testflight.upload_blocker(self.store, "1.0.3"))
            self.assertIsNotNone(testflight.upload_blocker(self.store, "0.9.9"))

    def test_ambiguous_unknown_or_failed_api_never_authorizes(self):
        for rows in ([self.row("1.0", "NEW_STATE")],
                     [self.row("1.0", "READY_FOR_SALE"), self.row("1.0.0", "READY_FOR_SALE")]):
            self.store.list.return_value = rows
            with self.assertRaisesRegex(ValueError, "ambiguous or unknown"):
                self.run_mode("version-check")
            self.assertFalse(self.outputs.exists())
        self.store.list.side_effect = RuntimeError("fixture API failure")
        with self.assertRaisesRegex(RuntimeError, "fixture API failure"):
            self.run_mode("version-check")
        self.assertFalse(self.outputs.exists())

    def test_mac_rechecks_exact_reservation_even_after_main_advances(self):
        intent = dict(current("b", "b"), version="1.0.2", build="5", reserved=TODAY)
        for release in (False, True):
            if release:
                intent["week"] = YESTERDAY
            (self.root / testflight.INTENT).write_text(json.dumps(intent))
            env = dict(GITHUB_JOB="candidate" if release else "upload", RUNNER_ENVIRONMENT="self-hosted",
                       TESTFLIGHT_RELEASE_CANDIDATE=str(release).lower(),
                       GITHUB_WORKFLOW_REF=f"{testflight.REPOSITORY}/{testflight.RELEASE_WORKFLOW if release else testflight.TESTFLIGHT_WORKFLOW}@refs/heads/main")
            self.store.list.return_value = [self.row("1.0.2", "PREPARE_FOR_SUBMISSION")]
            self.run_mode("upload-check", **env)
            # Approval races the archive. The same entry point executes again
            # before the NoMac sender, and must fail the job instead of sending.
            self.store.list.return_value = [self.row("1.0.2", "READY_FOR_DISTRIBUTION")]
            with self.assertRaisesRegex(ValueError, "Production upload stopped"):
                self.run_mode("upload-check", **env)
            self.assertFalse(self.outputs.exists())
        self.store.write.assert_not_called()

    def test_visible_reservation_never_sends_again(self):
        intent = dict(current("b", "b"), version="1.0.2", build="5", reserved=TODAY)
        (self.root / testflight.INTENT).write_text(json.dumps(intent))
        self.store.builds.return_value = [build(5, "PROCESSING")]
        self.store.matches_version.return_value = True
        with self.assertRaisesRegex(ValueError, "already lists the reserved build"):
            self.run_mode("upload-check", GITHUB_JOB="upload", RUNNER_ENVIRONMENT="self-hosted")

    def test_monday_in_review_version_does_not_allocate_mac(self):
        self.store.list.return_value = [self.row("1.0.2", "IN_REVIEW")]
        self.run_mode("version-check", TESTFLIGHT_RELEASE_CANDIDATE="true",
                      GITHUB_WORKFLOW_REF=f"{testflight.REPOSITORY}/{testflight.RELEASE_WORKFLOW}@refs/heads/main")
        self.assertFalse(self.outputs.exists())
        self.assertIsNone(testflight.upload_blocker(self.store, "1.0.2"))

    def test_current_project_literal_lookup(self):
        self.assertRegex(testflight.source_version(), r"^[0-9]+(\.[0-9]+){0,2}$")


class AppLookupTests(unittest.TestCase):
    def test_selects_exact_production_bundle_from_prefix_matches(self):
        preview = {"id": "preview", "attributes": {"bundleId": APP + ".preview"}}
        production = {"id": "production", "attributes": {"bundleId": APP}}
        with patch.object(testflight.AppStore, "list", return_value=iter([preview, production])) as apps:
            store = testflight.AppStore(Path("unused.p8"), "KEYID", "issuer")
        self.assertEqual(store.app, "production")
        apps.assert_called_once_with("apps", {"filter[bundleId]": APP})

    def test_rejects_missing_or_duplicate_exact_production_bundles(self):
        preview = {"id": "preview", "attributes": {"bundleId": APP + ".preview"}}
        production = {"id": "production", "attributes": {"bundleId": APP}}
        duplicate = {"id": "duplicate", "attributes": {"bundleId": APP}}
        for rows, count in (([], 0), ([preview], 0), ([production, duplicate], 2)):
            with self.subTest(rows=rows), patch.object(testflight.AppStore, "list", return_value=iter(rows)):
                with self.assertRaisesRegex(ValueError, f"exactly one .* found {count}"):
                    testflight.AppStore(Path("unused.p8"), "KEYID", "issuer")


class FingerprintTests(unittest.TestCase):
    def setUp(self):
        scratch = scratch_directory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name)
        self.tracked = set()
        for name in (PROJECT_PATH, SCHEME_PATH, "GameJournal/Info.plist", "GameJournal/GameJournal.entitlements"):
            self.put(name, (REPO / name).read_text())
        self.put("GameJournal/Models.swift", "struct Game {}")
        self.put("GameJournal/Assets.xcassets/AppIcon.appiconset/AppIcon.png", "synthetic asset")
        self.put("GameJournal/TabletopLaunchScreen.storyboard", "synthetic resource")

    def put(self, name, contents):
        file = self.root / name
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text(contents)
        self.tracked.add(name)

    def digest(self, toolchain="Xcode fixture"):
        value, configuration = fingerprint(self.root, sorted(self.tracked), [toolchain], "TEAM")
        self.assertEqual(configuration, "Release")
        return value

    def test_catalog_config_and_internal_only_export_each_change_the_fingerprint(self):
        def digest(selection):
            return fingerprint(self.root, sorted(self.tracked), ["Xcode fixture"], "TEAM", selection)[0]

        production = {"firebase_sha256": "a" * 64, "internal_only": False}
        self.assertEqual(self.digest(), digest(None))
        self.assertEqual(len({self.digest(), digest(production), digest(dict(production, internal_only=True)),
                              digest(dict(production, firebase_sha256="b" * 64))}), 4)

    def test_excludes_documentation_non_app_sources_ci_and_test_edits(self):
        before = self.digest()
        for name in ("README.md", "docs/testflight.md", "Examples/Mock.swift", "CONTRIBUTING.md",
                     ".github/workflows/testflight.yml", "scripts/ci/foundation-tests.sh", "Tests/iOS/NewTests.swift",
                     "GameJournal/README.md"):
            self.put(name, "unshipped edit")
        project = (self.root / PROJECT_PATH).read_text()
        self.put(PROJECT_PATH, project.replace("app.luis.GameJournal.Tests", "app.luis.NewTestBundle")
                 .replace("LastUpgradeCheck = 1600", "LastUpgradeCheck = 2700"))
        scheme = (self.root / SCHEME_PATH).read_text()
        self.put(SCHEME_PATH, scheme.replace('buildForTesting="YES"', 'buildForTesting="NO"')
                 .replace('codeCoverageEnabled="YES"', 'codeCoverageEnabled="NO"'))
        self.assertEqual(before, self.digest())

    def test_source_assets_resources_project_dependencies_and_toolchain_change_digest(self):
        before = self.digest()
        for name, contents in (
            ("GameJournal/Models.swift", "struct UpdatedGame {}"),
            ("GameJournal/Assets.xcassets/AppIcon.appiconset/AppIcon.png", "new asset"),
            ("GameJournal/TabletopLaunchScreen.storyboard", "new resource"),
            ("GameJournal/Info.plist", plistlib.dumps({"ITSAppUsesNonExemptEncryption": True}).decode()),
            ("GameJournal/GameJournal.entitlements", plistlib.dumps({"com.apple.developer.icloud-services": []}).decode()),
            (f"{PROJECT}/project.xcworkspace/xcshareddata/swiftpm/Package.resolved", '{"pins": []}'),
            (PROJECT_PATH, (self.root / PROJECT_PATH).read_text().replace('SWIFT_OPTIMIZATION_LEVEL = "-O"',
                                                                        'SWIFT_OPTIMIZATION_LEVEL = "-Osize"')),
        ):
            with self.subTest(name=name):
                self.put(name, contents)
                after = self.digest()
                self.assertNotEqual(before, after)
                before = after
        project = (self.root / PROJECT_PATH).read_text()
        self.put(PROJECT_PATH, project.replace('path = GameJournal; sourceTree', 'path = GameJournal/Moved; sourceTree'))
        moved = self.digest()
        self.assertNotEqual(before, moved)
        self.assertNotEqual(moved, self.digest("Upgraded Xcode fixture"))

    def test_archive_configuration_follows_nested_config_includes(self):
        project = (self.root / PROJECT_PATH).read_text()
        self.assertNotIn(FIXTURE_OBJECT_ID, project)
        project = project.replace(
            "B00000000000000000000091 = {isa = XCBuildConfiguration;",
            f"B00000000000000000000091 = {{isa = XCBuildConfiguration; baseConfigurationReference = {FIXTURE_OBJECT_ID};",
        ).replace("objects = {", f"objects = {{ {FIXTURE_OBJECT_ID} = {{isa = PBXFileReference; "
                  'path = Config/Release.xcconfig; sourceTree = SOURCE_ROOT; };')
        self.put(PROJECT_PATH, project)
        self.put("Config/Release.xcconfig", '#include "Common.xcconfig"')
        self.put("Config/Common.xcconfig", '#include "Base.xcconfig"')
        self.put("Config/Base.xcconfig", "SWIFT_VERSION = 5.0")
        before = self.digest()
        self.put("Config/Base.xcconfig", "SWIFT_VERSION = 6.0")
        self.assertNotEqual(before, self.digest())

    def test_archive_file_list_fingerprints_inputs_relative_to_the_project_root(self):
        project = (self.root / PROJECT_PATH).read_text()
        self.assertNotIn(FIXTURE_OBJECT_ID, project)
        project = project.replace(
            "C00000000000000000000007); buildRules", f"C00000000000000000000007,{FIXTURE_OBJECT_ID}); buildRules"
        ).replace(
            "objects = {",
            f'objects = {{ {FIXTURE_OBJECT_ID} = {{isa = PBXShellScriptBuildPhase; '
            'inputFileListPaths = ("$(SRCROOT)/Config/ArchiveInputs.xcfilelist"); };',
        )
        self.put(PROJECT_PATH, project)
        for prefix in ("$(PROJECT_DIR)", "${SOURCE_ROOT}", "$(SRCROOT)"):
            with self.subTest(prefix=prefix):
                self.put("Config/ArchiveInputs.xcfilelist", f"{prefix}/scripts/ci/archive-input.txt\n")
                self.put("scripts/ci/archive-input.txt", "original archive input")
                before = self.digest()
                self.put("scripts/ci/unreferenced.txt", "CI-only edit")
                self.assertEqual(before, self.digest())
                self.put("scripts/ci/archive-input.txt", "updated archive input")
                self.assertNotEqual(before, self.digest())


def build(number, state="VALID", day=YESTERDAY):
    return {"id": f"build-{number}", "attributes": {
        "version": str(number), "processingState": state, "uploadedDate": f"{day}T17:25:00Z",
        "usesNonExemptEncryption": False, "expired": False, "buildAudienceType": "APP_STORE_ELIGIBLE",
    }}


def current(digest, sha="a"):
    return {"catalog": {"firebase_sha256": "d" * 64, "internal_only": False},
            "bundle": APP, "version": "0.1.0", "build": None, "minimum": 2,
            "configuration": "Release", "fingerprint": digest * 64, "sha": sha * 40}


def notes(digest, sha="a"):
    return {"attributes": {"locale": "en-US", "whatsNew": f"Source commit {sha * 40}\n{testflight.PROVENANCE}{digest * 64}"}}


def fixture_store(responses):
    store = testflight.AppStore.__new__(testflight.AppStore)
    store.app = "app"
    store.list = Mock(side_effect=lambda path, params=None: responses[path])
    store.write = Mock()
    return store


def write_archive_info(scratch, intent, **declaration):
    app = scratch / "GameJournal.xcarchive/Products/Applications/GameJournal.app/Info.plist"
    app.parent.mkdir(parents=True)
    app.write_bytes(plistlib.dumps({"CFBundleIdentifier": APP, "CFBundleVersion": intent["build"],
                                   "CFBundleShortVersionString": intent["version"],
                                   "CFBundleExecutable": SCHEME, "JournalCloudContainer": f"iCloud.{APP}", **declaration}))


def intent_zip(intent):
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w") as archive:
        archive.writestr(testflight.INTENT, json.dumps(intent))
    return buffer.getvalue()


class UploadPlanTests(unittest.TestCase):
    def setUp(self):
        self.last = build(4)
        self.store = Mock()
        self.store.builds.return_value = [self.last]
        self.store.notes.return_value = notes("a")
        self.store.matches_version.return_value = True
        self.intents = {}

    def plan(self, digest, sha="a", scheduled=True):
        return testflight.choose_upload(self.store, self.intents, current(digest, sha), scheduled, TODAY)

    def test_unchanged_and_ci_only_commits_skip(self):
        self.assertEqual(self.plan("a"), ("confirm", dict(current("a"), build="4")))
        self.assertEqual(self.plan("a", sha="b"), ("confirm", dict(current("a"), build="4")))

    def test_reuse_preserves_the_exact_source_for_each_audience(self):
        smoke = build(5)
        smoke["attributes"]["buildAudienceType"] = "INTERNAL_ONLY"
        self.store.builds.return_value = [smoke, self.last]
        self.store.notes.side_effect = [notes("c"), notes("a", sha="f")]
        self.assertEqual(self.plan("a", sha="b"), ("confirm", dict(current("a", sha="f"), build="4")))
        self.store.notes.side_effect = None
        self.store.notes.return_value = notes("a")
        self.store.builds.return_value = [self.last]
        self.store.matches_version.return_value = False
        with self.assertRaisesRegex(ValueError, "exact iOS version"):
            self.plan("a")
        self.store.notes.return_value = None
        self.intents["4"] = dict(current("a"), build="4", reserved=YESTERDAY)
        with self.assertRaisesRegex(ValueError, "previously reserved"):
            self.plan("a")

    def test_multiple_merges_are_batched_and_manual_can_upload_later_changes(self):
        decision, intent = self.plan("d", sha="d")
        self.assertEqual(decision, "new")
        self.assertEqual((intent["build"], intent["sha"]), ("5", "d" * 40))
        self.store.builds.return_value.insert(0, build(5, day=TODAY))
        self.store.notes.return_value = notes("d")
        self.assertEqual(self.plan("e", sha="e")[0], "daily-limit")
        self.assertEqual(self.plan("e", sha="e", scheduled=False)[1]["build"], "6")

    def test_failed_upload_keeps_checkpoint_and_unaccepted_retry_reuses_reservation(self):
        _, intent = self.plan("b", sha="b")
        self.intents["5"] = intent
        self.assertEqual(self.plan("a")[0], "confirm")
        self.assertEqual(self.plan("b", sha="c"), ("retry", intent))
        self.assertEqual(self.plan("c")[0], "daily-limit")
        self.store.builds.return_value.insert(0, build(5, state="INVALID", day=TODAY))
        self.assertEqual(self.plan("a")[0], "confirm")
        self.assertEqual(self.plan("b", scheduled=False)[1]["build"], "6")

    def test_partial_delivery_recovers_without_another_archive(self):
        _, intent = self.plan("b", sha="b")
        self.intents["5"] = intent
        received = build(5, state="PROCESSING", day=TODAY)
        processed = build(5, day=TODAY)
        self.store.builds.side_effect = [[received, self.last], [received], [processed]]
        self.store.matches_version.return_value = True
        self.store.notes.return_value = notes("b")
        decision, delivery = self.plan("b", sha="c")
        self.assertEqual((decision, delivery["sha"], delivery["build"]), ("confirm", intent["sha"], "5"))
        self.store.distribute.assert_not_called()
        with patch.object(testflight.time, "sleep") as sleep:
            self.assertEqual(testflight.publish(self.store, delivery, "internal"), processed)
        sleep.assert_called_once()
        self.store.distribute.assert_called_once_with(processed, delivery, "internal")

    def test_internal_only_requires_apple_confirmation_even_on_reuse(self):
        intent = dict(current("a"), build="4", catalog={"firebase_sha256": "d" * 64, "internal_only": True})
        for audience in (None, "APP_STORE_ELIGIBLE"):
            with self.subTest(audience=audience), patch.dict(self.last["attributes"], buildAudienceType=audience):
                with self.assertRaisesRegex(ValueError, "Internal Only"):
                    testflight.choose_upload(self.store, {}, intent, False, TODAY)
                with self.assertRaisesRegex(ValueError, "Internal Only"):
                    testflight.publish(self.store, intent, "internal", timeout=0)
        self.store.assign_internal_group.assert_not_called()
        self.store.distribute.assert_not_called()
        self.last["attributes"]["buildAudienceType"] = "INTERNAL_ONLY"
        self.assertEqual(testflight.choose_upload(self.store, {}, intent, False, TODAY)[0], "confirm")
        with self.assertRaisesRegex(ValueError, "Internal Only"):
            self.plan("a")

    def test_distributable_run_does_not_distribute_or_retry_incomplete_internal_upload(self):
        selection = {"firebase_sha256": "a" * 64, "internal_only": True}
        self.intents["4"] = dict(current("b"), catalog=selection, build="4", reserved=YESTERDAY)
        self.last["attributes"]["buildAudienceType"] = "INTERNAL_ONLY"
        self.intents["5"] = dict(self.intents["4"], build="5")
        self.store.notes.return_value = None
        decision, intent = self.plan("b")
        self.assertEqual((decision, intent["build"]), ("new", "6"))
        self.store.distribute.assert_not_called()

    def test_unmanaged_build_has_no_fingerprint_and_bootstraps(self):
        self.store.notes.return_value = None
        self.assertEqual(self.plan("a")[0], "new")

    def test_daily_does_not_take_a_weekly_reservation_with_identical_inputs(self):
        self.intents["5"] = dict(current("b"), build="5", reserved=TODAY, week=YESTERDAY)
        self.assertEqual(self.plan("b")[0], "daily-limit")
        self.assertEqual(self.plan("b", scheduled=False)[1]["build"], "6")


class DailyDeliveryTests(unittest.TestCase):
    def setUp(self):
        scratch = scratch_directory()
        self.addCleanup(scratch.cleanup)
        self.root = Path(scratch.name)
        self.path = self.root / testflight.INTENT
        self.summary = self.root / "summary"
        self.outputs = self.root / "outputs"
        self.env = {
            "GITHUB_EVENT_NAME": "workflow_dispatch", "GITHUB_OUTPUT": str(self.outputs),
            "GITHUB_STEP_SUMMARY": str(self.summary), "RUNNER_TEMP": str(self.root),
            "GITHUB_REPOSITORY": testflight.REPOSITORY, "GITHUB_REPOSITORY_ID": "1457903488",
            "GITHUB_WORKFLOW_REF": f"{testflight.REPOSITORY}/{testflight.TESTFLIGHT_WORKFLOW}@refs/heads/main",
            "GITHUB_REF": "refs/heads/main", "GITHUB_JOB": "upload", "RUNNER_ENVIRONMENT": "self-hosted",
        }
        self.store = Mock(spec=testflight.AppStore)
        self.store.builds.return_value = [build(4)]
        self.store.notes.return_value = notes("a")
        self.store.matches_version.return_value = True
        self.intents = Mock(spec=testflight.Intents)
        self.intents.get.return_value = None
        self.latest = current("b", "b")
        self.env["LEDGER_CATALOG_APPROVED_SHA256"] = "d" * 64
        env = patch.object(testflight.os, "environ", self.env)
        env.start()
        self.addCleanup(env.stop)

    def plan(self):
        self.outputs.unlink(missing_ok=True)
        self.path.unlink(missing_ok=True)
        with patch.object(testflight, "command", return_value=self.latest["sha"]), \
             patch.object(testflight, "archive_inputs", return_value=self.latest), \
             patch.object(testflight, "require_trusted_source") as trusted, redirect_stdout(io.StringIO()):
            testflight.plan(self.store, self.path, "staff", self.intents, self.latest["catalog"], b"private fixture")
        output = dict(line.split("=", 1) for line in self.outputs.read_text().splitlines())
        intent = json.loads(output["intent"])
        trusted.assert_called_once_with(intent, self.latest["sha"])
        self.assertEqual(intent, json.loads(self.path.read_text()))
        self.assertNotIn("week", intent)
        self.assertNotIn("private fixture", self.outputs.read_text())
        self.assertEqual(output["planner"], self.latest["sha"])
        self.assertEqual(output["confirm"], "true")
        self.store.distribute.assert_not_called()
        self.store.prepare_draft.assert_not_called()
        return output, intent

    def test_send_receipt_resumes_invisible_upload_then_confirms_exact_apple_build_for_each_audience(self):
        for internal, audience in ((False, "APP_STORE_ELIGIBLE"), (True, "INTERNAL_ONLY")):
            with self.subTest(audience=audience):
                self.env["TESTFLIGHT_INTERNAL_ONLY"] = str(internal).lower()
                self.latest = current("b", "b")
                self.latest["catalog"]["internal_only"] = internal
                self.store.reset_mock()
                self.store.builds.side_effect = None
                self.intents.get.side_effect = None
                self.summary.unlink(missing_ok=True)
                (self.path.parent / testflight.catalog.PREPARED).unlink(missing_ok=True)
                plan, reserved = self.plan()
                self.assertEqual((plan["upload"], plan["reserve"], plan["receipt"]), ("true", "true", "testflight-uploaded-5"))
                sent = dict(SENT_UPLOAD_ID="nomac-id", SENT_STATE="processing", SENT_BUNDLE=APP,
                            SENT_VERSION=reserved["version"], SENT_BUILD=reserved["build"])
                with patch.dict(self.env, sent), patch.object(sys, "argv", ["nomac_candidate.py", "acknowledge"]), \
                     redirect_stdout(io.StringIO()):
                    nomac_candidate.main()
                # Simulate an interrupted run, then a new main commit with unchanged shipping inputs.
                self.latest["sha"] = "c" * 40
                self.intents.get.side_effect = [reserved, reserved]
                plan, retry = self.plan()
                self.intents.get.assert_called_with("5", receipt=True)
                self.assertEqual((plan["upload"], plan["reserve"], retry), ("false", "false", reserved))
                self.assertNotIn("receipt", plan)
                self.assertEqual(plan["source"], "b" * 40)
                valid = build(5)
                valid["attributes"]["buildAudienceType"] = audience
                self.store.builds.side_effect = [[], [build(5, "PROCESSING")], [valid]]
                with patch.dict(self.env, GITHUB_JOB="confirm", RUNNER_ENVIRONMENT="github-hosted"), \
                     patch.object(testflight.time, "sleep") as sleep, redirect_stdout(io.StringIO()):
                    self.assertFalse(testflight.require_delivery_runner(confirm=True))
                    confirmed = testflight.confirm_testflight(self.store, retry, "staff")
                self.assertEqual(sleep.call_count, 2)
                self.assertEqual(confirmed, valid)
                self.store.distribute.assert_called_once_with(valid, reserved, "staff")
                self.store.select_build.assert_not_called()
                for value in (reserved["sha"], "0.1.0 (5)", "build-5", audience, "staff", "VALID"):
                    self.assertIn(value, self.summary.read_text())

    def test_retry_requires_identical_receipt_or_rechecks_apple_before_resending(self):
        reserved = dict(self.latest, build="5", reserved=YESTERDAY)
        self.intents.get.side_effect = [reserved, dict(reserved, sha="f" * 40)]
        with self.assertRaisesRegex(ValueError, "receipt does not match"):
            self.plan()
        self.assertFalse(self.path.exists())
        self.assertFalse(self.outputs.exists())
        for visible in ([], [build(5, "PROCESSING")]):
            with self.subTest(visible=visible):
                self.intents.get.side_effect = [reserved, None]
                self.store.builds.side_effect = [[build(4)], visible]
                output, intent = self.plan()
                self.assertEqual((output["upload"], output["reserve"]), ("false" if visible else "true", "false"))
                self.assertEqual(intent, reserved)

    def test_orphaned_receipt_cannot_be_overwritten_by_a_new_reservation(self):
        self.intents.get.side_effect = [None, dict(self.latest, build="5", reserved=YESTERDAY, sha="f" * 40)]
        with self.assertRaisesRegex(ValueError, "receipt does not match"):
            self.plan()
        self.intents.get.assert_called_with("5", receipt=True)
        self.assertFalse(self.path.exists())
        self.assertFalse(self.outputs.exists())

    def test_daily_receipt_only_comes_from_the_production_workflow(self):
        source = {"id": 100, "head_branch": "main", "head_repository_id": 42, "repository_id": 42}
        artifacts = {"total_count": 1, "artifacts": [{"id": 1, "expired": False, "workflow_run": source}]}
        record = dict(self.latest, build="5", reserved=YESTERDAY)
        for path in (testflight.TESTFLIGHT_WORKFLOW, testflight.RELEASE_WORKFLOW, "other.yml"):
            run = {"event": "schedule", "path": path}
            with self.subTest(path=path), patch.object(testflight, "request", side_effect=[
                json.dumps(artifacts), json.dumps(run), intent_zip(record),
            ]) as request:
                receipt = testflight.Intents("example/repo", 42, "fixture").get("5", receipt=True)
                self.assertEqual(receipt, record if path == testflight.TESTFLIGHT_WORKFLOW else None)
                self.assertIn("name=testflight-uploaded-5", request.call_args_list[0].args[0])

    def test_no_distribution_for_unknown_regular_audience_expiry_wrong_version_or_weekly_intent(self):
        reserved = dict(self.latest, build="5")
        for fields in ({"buildAudienceType": None}, {"buildAudienceType": "INTERNAL_ONLY"},
                       {"buildAudienceType": "unknown"}, {"expired": True}, {"expired": None}):
            processed = build(5)
            processed["attributes"].update(fields)
            self.store.builds.return_value = [processed]
            with self.subTest(fields=fields), self.assertRaises(ValueError):
                testflight.confirm_testflight(self.store, reserved, "staff", timeout=0)
        self.store.builds.return_value = [build(5)]
        self.store.matches_version.return_value = False
        with self.assertRaisesRegex(ValueError, "different version"):
            testflight.confirm_testflight(self.store, reserved, "staff", timeout=0)
        with self.assertRaisesRegex(ValueError, "Monday"):
            testflight.confirm_testflight(self.store, dict(reserved, week=TODAY), "staff", timeout=0)
        self.store.distribute.assert_not_called()
        self.store.select_build.assert_not_called()


class ReleaseCandidateTests(unittest.TestCase):
    def setUp(self):
        scratch = scratch_directory()
        self.addCleanup(scratch.cleanup)
        root = Path(scratch.name)
        self.path = root / testflight.INTENT
        self.summary = root / "summary.md"
        self.outputs = root / "outputs"
        self.env = {"GITHUB_RUN_ID": "42", "GITHUB_OUTPUT": str(self.outputs), "GITHUB_STEP_SUMMARY": str(self.summary),
                    "LEDGER_CATALOG_APPROVED_SHA256": "d" * 64}
        self.draft = {"versionString": "0.1.0", "platform": "IOS", "appVersionState": "PREPARE_FOR_SUBMISSION"}
        self.row = {"id": "draft", "attributes": self.draft}
        self.localizations_path = "appStoreVersions/draft/appStoreVersionLocalizations"
        self.localized = {"id": "en", "attributes": {"locale": "en-US", "whatsNew": "Existing feature notes"}}
        self.localizations = [self.localized]
        self.versions = [self.row]
        self.previous_localizations = [{"id": "prior-en", "attributes": {"locale": "en-US",
                                                                        "whatsNew": "Prior feature notes"}}]
        self.store = fixture_store({"apps/app/appStoreVersions": self.versions,
                                    self.localizations_path: self.localizations,
                                    "appStoreVersions/prior/appStoreVersionLocalizations": self.previous_localizations})
        self.store.selected_build = Mock(return_value=None)
        self.store.builds = Mock(return_value=[])
        self.store.matches_version = Mock(return_value=True)
        self.intents = Mock(spec=testflight.Intents)
        self.intents.json.return_value = {"path": testflight.RELEASE_WORKFLOW, "created_at": f"{TODAY}T02:00:00Z"}
        self.intents.weekly.return_value = None
        self.intents.get.return_value = None
        self.saved = dict(current("a", "a"), build="5", reserved=YESTERDAY, week=YESTERDAY)
        self.latest = current("b", "b")
        self.inputs = Mock(return_value=self.latest)
        self.git = Mock()
        planner = patch.object(testflight.catalog, "plan_catalog", return_value=(self.latest["catalog"], b"synthetic"))
        planner.start()
        self.addCleanup(planner.stop)

    def plan(self):
        with patch.object(testflight.os, "environ", self.env), \
             patch.object(testflight, "command", return_value=self.latest["sha"]), \
             patch.object(testflight, "archive_inputs", self.inputs), \
             patch.object(testflight.subprocess, "run", self.git), redirect_stdout(io.StringIO()):
            testflight.plan_release(self.store, self.path, self.intents, *testflight.catalog.plan_catalog())
        return json.loads(self.path.read_text())

    def confirm(self, intent=None, timeout=0):
        with patch.object(testflight.os, "environ", self.env), redirect_stdout(io.StringIO()):
            return testflight.confirm_release(self.store, intent or self.saved, "draft", timeout=timeout)

    def test_pacific_week_changes_at_local_midnight_in_winter_and_summer(self):
        for before, start, previous, monday in (
            ("2026-12-07T07:59:59Z", "2026-12-07T08:00:00Z", "2026-11-30", "2026-12-07"),
            ("2026-07-06T06:59:59Z", "2026-07-06T07:00:00Z", "2026-06-29", "2026-07-06"),
        ):
            with self.subTest(monday=monday):
                self.assertEqual(testflight.pacific_monday(before).date().isoformat(), previous)
                self.assertEqual(testflight.pacific_monday(start).date().isoformat(), monday)

    def test_weekly_intent_lookup_uses_the_main_caller_and_covers_the_dst_change(self):
        monday = testflight.pacific_monday("2026-10-26T16:37:00Z")
        record = dict(self.saved, week="2026-10-26")
        trusted = {"id": 7, "event": "schedule", "head_branch": "main", "head_repository": {"id": 42}, "repository": {"id": 42}}
        runs = {"workflow_runs": [dict(trusted, id=6, event="pull_request"), dict(trusted, id=8, head_repository={"id": 12}), trusted]}
        artifacts = {"artifacts": [{"id": 12, "name": testflight.receipt_name("5"), "expired": False},
                                   {"id": 11, "name": testflight.artifact_name("5"), "expired": False}]}
        with patch.object(testflight, "request", side_effect=[json.dumps(runs), json.dumps(artifacts), intent_zip(record)]) as request:
            self.assertEqual(testflight.Intents("example/repo", 42, "fixture").weekly(monday), record)
        workflow, run, download = [urlsplit(call.args[0]) for call in request.call_args_list]
        self.assertTrue(workflow.path.endswith("actions/workflows/monday-release.yml/runs"))
        self.assertEqual(parse_qs(workflow.query)["created"], ["2026-10-26T07:00:00Z..2026-11-02T07:59:59Z"])
        self.assertTrue(run.path.endswith("actions/runs/7/artifacts"))
        self.assertTrue(download.path.endswith("actions/artifacts/11/zip"))

    def test_fresh_week_uses_latest_main_and_skips_reserved_daily_numbers(self):
        self.store.builds.return_value = [build(4, day=TODAY)]
        self.intents.get.side_effect = [dict(self.latest, build="5", reserved=TODAY), None]
        intent = self.plan()
        self.assertEqual((intent["build"], intent["week"], intent["sha"]), ("6", YESTERDAY, self.latest["sha"]))
        self.assertIn("reserve=true", self.outputs.read_text())
        for detail in ("0.1.0 (6)", self.latest["sha"], "https://appstoreconnect.apple.com/apps/app/distribution"):
            self.assertIn(detail, self.summary.read_text())
        self.store.write.assert_not_called()

    def test_rollout_change_blocks_pinned_candidate_before_draft_receipt_or_selection(self):
        approved = "a" * 64
        selection = {"firebase_sha256": approved, "internal_only": False}
        for stored, approval in ((None, approved), (selection, ""), (selection, "b" * 64),
                                 (dict(selection, internal_only=True), approved)):
            intent = dict(self.saved, catalog=stored)
            self.intents.weekly.return_value = intent
            self.env["LEDGER_CATALOG_APPROVED_SHA256"] = approval
            with self.subTest(stored=stored, approval=approval), \
                 patch.object(testflight.catalog, "plan_catalog", return_value=(selection if approval else None, None)):
                with self.assertRaisesRegex(ValueError, "approved rollout"):
                    self.plan()
                with self.assertRaisesRegex(ValueError, "approved rollout"):
                    self.confirm(intent)
        self.store.builds.assert_not_called()
        self.store.list.assert_not_called()
        self.store.write.assert_not_called()
        self.assertFalse(self.path.exists())

    def test_same_approved_catalog_resumes_the_exact_weekly_receipt(self):
        selection = {"firebase_sha256": "c" * 64, "internal_only": False}
        intent = dict(self.saved, catalog=selection)
        self.intents.weekly.return_value = intent
        self.intents.get.return_value = intent
        self.env["LEDGER_CATALOG_APPROVED_SHA256"] = selection["firebase_sha256"]
        with patch.object(testflight.catalog, "plan_catalog", return_value=(selection, b"unused")):
            self.assertEqual(self.plan(), intent)
        self.assertIn("upload=false", self.outputs.read_text())
        self.assertIn("Authenticated catalog", self.summary.read_text())
        self.assertFalse((self.path.parent / testflight.catalog.PREPARED).exists())
        self.inputs.assert_not_called()

    def test_unaccepted_retry_keeps_the_original_commit_version_and_number(self):
        self.latest["version"] = "0.2.0"
        self.intents.weekly.return_value = self.saved
        self.assertEqual(self.plan(), self.saved)
        self.inputs.assert_not_called()
        self.git.assert_called_once_with(["git", "merge-base", "--is-ancestor", self.saved["sha"], self.latest["sha"]], check=True)
        self.assertIn("upload=true\nreserve=false", self.outputs.read_text())

    def test_visible_or_acknowledged_upload_resumes_confirmation_without_signing(self):
        self.intents.weekly.return_value = self.saved
        for received, receipt in (([build(5, "PROCESSING")], None), ([], self.saved)):
            with self.subTest(visible=bool(received)):
                self.outputs.unlink(missing_ok=True)
                self.store.builds.return_value = received
                self.intents.get.return_value = receipt
                self.assertEqual(self.plan(), self.saved)
                self.assertIn("upload=false\nreserve=false", self.outputs.read_text())
                self.assertIn("confirm=true", self.outputs.read_text())
        self.inputs.assert_not_called()
        self.assertIn("Already uploaded", self.summary.read_text())
        self.assertNotIn("Ready to select", self.summary.read_text())

    def test_unavailable_marketing_version_stops_before_reserving(self):
        for fields in ({"versionString": "0.2.0"}, {"appVersionState": "READY_FOR_DISTRIBUTION"},
                       {"appVersionState": "WAITING_FOR_REVIEW"}, {"appVersionState": "UNKNOWN"}):
            with self.subTest(fields=fields), patch.dict(self.draft, fields):
                with self.assertRaisesRegex(ValueError, "App Store version 0.1.0 is unavailable for build selection"):
                    self.plan()
        self.store.builds.assert_not_called()
        self.assertFalse(self.path.exists())
        self.store.write.assert_not_called()

    def test_missing_draft_creates_only_the_reserved_ios_version_then_reuses_it(self):
        self.intents.weekly.return_value = self.saved
        self.latest["version"] = "0.2.0"
        history = [{"attributes": dict(self.draft, platform="MAC_OS")},
                   {"attributes": {"platform": "IOS", "versionString": "0.0.9", "appStoreState": "READY_FOR_SALE"}}]
        self.draft["releaseType"] = "MANUAL"
        self.store.list.side_effect = [history, [*history, self.row], [self.row]]
        self.store.write.return_value = json.dumps({"data": self.row})
        self.assertEqual(self.plan(), self.saved)
        (self.path.parent / testflight.catalog.PREPARED).unlink()
        self.assertEqual(self.plan(), self.saved)
        self.store.list.assert_called_with("apps/app/appStoreVersions", {"filter[platform]": "IOS"})
        self.store.write.assert_called_once_with("appStoreVersions", {
            "type": "appStoreVersions",
            "attributes": {"platform": "IOS", "versionString": "0.1.0", "releaseType": "MANUAL"},
            "relationships": {"app": {"data": {"type": "apps", "id": "app"}}},
        })
        self.assertIn("Created iOS draft 0.1.0", self.summary.read_text())
        self.assertIn("Reusing editable iOS draft 0.1.0", self.summary.read_text())

    def test_other_in_progress_version_blocks_creation_with_owner_handoff(self):
        for state in ("PREPARE_FOR_SUBMISSION", "PENDING_DEVELOPER_RELEASE", "IN_REVIEW", "UNRECOGNIZED"):
            with self.subTest(state=state), patch.dict(self.draft, versionString="0.2.0", appVersionState=state):
                with self.assertRaisesRegex(ValueError, f"0.1.0.*0.2.0.*{state}.*App Store Connect"):
                    self.plan()
        self.store.write.assert_not_called()
        self.assertFalse(self.outputs.exists())

    def test_create_conflict_requires_a_unique_exact_editable_ios_draft(self):
        self.store.write.side_effect = testflight.RequestError("POST", "appStoreVersions", 409)
        other = dict(self.row, attributes=dict(self.draft, versionString="0.2.0"))
        locked = dict(self.row, attributes=dict(self.draft, appVersionState="IN_REVIEW"))
        mac = dict(self.row, attributes=dict(self.draft, platform="MAC_OS"))
        for rows in ([], [mac], [other], [locked], [self.row, self.row]):
            with self.subTest(rows=rows):
                self.store.list.side_effect = [[], rows]
                with self.assertRaisesRegex(ValueError, "0.1.0"):
                    self.plan()
                self.store.write.assert_called_once()
                self.store.write.reset_mock()
        self.assertFalse(self.path.exists())
        self.draft["releaseType"] = "AFTER_APPROVAL"
        self.store.list.side_effect = [[], [self.row]]
        self.assertEqual(self.plan()["version"], "0.1.0")
        self.store.write.assert_called_once()
        self.assertIn("after a create conflict", self.summary.read_text())

    def test_creation_requires_manual_release_and_matching_id_and_surfaces_denial(self):
        for fields in ({"id": "unexpected"}, {"attributes": dict(self.draft, releaseType="AFTER_APPROVAL")}):
            with self.subTest(fields=fields):
                self.store.list.side_effect = [[], [dict(self.row, **fields)]]
                self.store.write.return_value = json.dumps({"data": self.row})
                with self.assertRaisesRegex(ValueError, "Could not verify"):
                    self.plan()
        self.store.list.side_effect = [[]]
        del self.store.write  # Exercise the real JSON request and HTTP error handling.
        self.store.token = Mock(return_value="fixture")
        url = testflight.ASC + "/v1/appStoreVersions"
        body = io.BytesIO(b"untrusted response")
        denied = testflight.HTTPError(url, 403, "denied", {}, body)
        with patch.object(testflight, "urlopen", side_effect=denied) as api:
            with self.assertRaisesRegex(RuntimeError, "HTTP 403.*protected production") as failure:
                self.plan()
        self.assertTrue(body.closed)
        self.assertNotIn("untrusted response", str(failure.exception))
        request = api.call_args.args[0]
        self.assertEqual((request.full_url, request.get_method()), (url, "POST"))
        self.assertEqual(json.loads(request.data)["data"]["attributes"]["releaseType"], "MANUAL")
        self.assertFalse(self.path.exists())

    def test_never_replaces_a_selection_before_signing_or_after_processing(self):
        self.store.selected_build.return_value = "other"
        with self.assertRaisesRegex(ValueError, "different build selected"):
            self.plan()
        self.assertFalse(self.path.exists())
        self.store.builds.return_value = [build(5)]
        with self.assertRaisesRegex(ValueError, "different build selected"):
            self.confirm()
        with patch.dict(self.row, id="replaced"):
            with self.assertRaisesRegex(ValueError, "missing or has changed"):
                self.confirm()
        self.store.write.assert_not_called()

    def test_relationship_patch_uses_apple_id_and_must_be_read_back(self):
        store = testflight.AppStore.__new__(testflight.AppStore)
        store.token = Mock(return_value="fixture")
        store.app = "app"
        empty = json.dumps({"data": None})
        exact = json.dumps({"data": {"type": "builds", "id": "apple"}})
        with patch.object(testflight, "request", side_effect=[empty, b"", exact, exact]) as request:
            self.assertEqual(store.select_build(self.row, "apple"), "Selected")
            self.assertEqual(store.select_build(self.row, "apple"), "Already selected")
        path = testflight.ASC + "/v1/appStoreVersions/draft/relationships/build"
        self.assertEqual([call.args[0] for call in request.call_args_list], [path] * 4)
        self.assertEqual(request.call_args_list[1].args[2], {"data": {"type": "builds", "id": "apple"}})
        self.assertEqual([call.kwargs.get("method") for call in request.call_args_list], [None, "PATCH", None, None])
        with patch.object(testflight, "request", side_effect=[empty, b"", empty]):
            with self.assertRaisesRegex(ValueError, "has not confirmed"):
                store.select_build(self.row, "apple")

    def test_interruption_after_ack_resumes_invisible_build_and_selects_once(self):
        self.store.builds.return_value = [build(4)]
        reserved = self.plan()
        self.assertIn("upload=true", self.outputs.read_text())
        self.assertIn("receipt=testflight-uploaded-5", self.outputs.read_text())
        sent = dict(self.env, SENT_UPLOAD_ID="nomac-123", SENT_STATE="processing", SENT_BUNDLE=APP,
                    SENT_VERSION=reserved["version"], SENT_BUILD="5")
        with patch.object(testflight.os, "environ", sent), redirect_stdout(io.StringIO()):
            nomac_candidate.acknowledge(reserved)

        # Simulate interruption after the artifact is saved but before the hosted job runs.
        self.intents.weekly.return_value = reserved
        receipt = intent_zip(json.loads(self.path.read_text()))
        self.intents.get.side_effect = testflight.Intents("example/repo", 42, "fixture").get
        source = {"id": 100, "head_branch": "main", "head_repository_id": 42, "repository_id": 42}
        artifacts = {"total_count": 1, "artifacts": [{"id": 1, "expired": False, "workflow_run": source}]}
        run = {"event": "workflow_dispatch", "path": testflight.RELEASE_WORKFLOW}
        self.path.unlink()
        self.outputs.unlink()
        self.latest["version"] = "0.2.0"
        self.latest["sha"] = "c" * 40
        self.store.builds.side_effect = [[], [build(5, "PROCESSING")], [build(5)]]
        with patch.object(testflight, "request", side_effect=[json.dumps(artifacts), json.dumps(run), receipt]) as api:
            self.assertEqual(self.plan(), reserved)
        query = parse_qs(urlsplit(api.call_args_list[0].args[0]).query)
        self.assertEqual(query["name"], ["testflight-uploaded-5"])
        self.intents.get.assert_called_with("5", receipt=True)
        outputs = dict(line.split("=", 1) for line in self.outputs.read_text().splitlines())
        self.assertEqual((outputs["upload"], outputs["reserve"], outputs["draft"]), ("false", "false", "draft"))
        self.assertEqual(json.loads(outputs["intent"]), reserved)
        self.store.write.assert_not_called()
        self.store.selected_build.side_effect = [None, "build-5"]
        with patch.object(testflight.time, "sleep") as sleep:
            self.assertEqual(self.confirm(json.loads(outputs["intent"]), timeout=60), build(5))
        sleep.assert_called_once()
        self.store.write.assert_called_once_with("appStoreVersions/draft/relationships/build",
                                                 {"type": "builds", "id": "build-5"}, method="PATCH")
        for message in ("Uploaded", "Reusing the reserved build", "Selected Apple-processed build"):
            self.assertIn(message, self.summary.read_text())

    def test_invalid_provenance_or_receipt_stops_before_writes(self):
        self.intents.weekly.return_value = self.saved
        self.intents.get.return_value = dict(self.saved, sha="c" * 40)
        with self.assertRaisesRegex(ValueError, "receipt does not match"):
            self.plan()
        self.git.side_effect = subprocess.CalledProcessError(1, ["git"])
        with self.assertRaisesRegex(ValueError, "no longer reachable"):
            self.plan()
        self.store.list.assert_not_called()
        self.store.write.assert_not_called()

    def test_retry_stops_when_another_version_uses_the_reserved_number(self):
        self.intents.weekly.return_value = self.saved
        self.store.builds.return_value = [build(5)]
        self.store.matches_version.return_value = False
        with self.assertRaisesRegex(ValueError, "belongs to a different version or platform"):
            self.plan()
        self.assertFalse(self.outputs.exists())

    def test_confirmation_fills_blank_english_store_notes_and_preserves_custom_notes_on_retry(self):
        self.store.builds.return_value = [build(5)]
        self.store.selected_build.return_value = "build-5"
        self.localized["attributes"]["whatsNew"] = " "
        other = {"id": "fr", "attributes": {"locale": "fr-FR", "whatsNew": ""}}
        self.localizations.append(other)

        def save(path, data, **kwargs):
            self.localized["attributes"].update(data["attributes"])
        self.store.write.side_effect = save
        self.confirm()
        self.store.write.assert_called_once_with("appStoreVersionLocalizations/en", {
            "type": "appStoreVersionLocalizations", "id": "en",
            "attributes": {"whatsNew": testflight.DEFAULT_WHATS_NEW},
        }, method="PATCH")
        self.assertEqual(other["attributes"]["whatsNew"], "")
        self.assertIn(testflight.DEFAULT_WHATS_NEW, self.summary.read_text())
        self.localized["attributes"]["whatsNew"] = "New score breakdowns."
        self.confirm()
        self.assertEqual(self.store.write.call_count, 1)
        self.assertEqual(self.localized["attributes"]["whatsNew"], "New score breakdowns.")

    def previous_version(self, version="0.0.10", state="READY_FOR_DISTRIBUTION", platform="IOS", id="prior"):
        return {"id": id, "attributes": {"versionString": version, "platform": platform,
                                         "appVersionState": state}}

    def test_confirmation_replaces_inherited_notes_from_latest_older_ios_version(self):
        self.store.builds.return_value = [build(5)]
        self.store.selected_build.return_value = "build-5"
        self.versions.extend([self.previous_version("0.0.9", "REPLACED_WITH_NEW_VERSION", id="older"),
                              self.previous_version(),
                              self.previous_version("0.0.11", platform="MAC_OS", id="mac")])
        inherited = "First shipped feature.\nSecond shipped feature."
        self.previous_localizations[0]["attributes"]["whatsNew"] = inherited
        self.localized["attributes"]["whatsNew"] = "  " + inherited.replace("\n", "\r\n") + "\r\n"
        other = {"id": "fr", "attributes": {"locale": "fr-FR", "whatsNew": "Précédent"}}
        self.localizations.append(other)

        def save(path, data, **kwargs):
            self.localized["attributes"].update(data["attributes"])

        self.store.write.side_effect = save
        self.confirm()
        self.assertEqual(self.localized["attributes"]["whatsNew"], testflight.DEFAULT_WHATS_NEW)
        self.assertIn("Replaced inherited", self.summary.read_text())
        self.assertEqual(other["attributes"]["whatsNew"], "Précédent")
        self.confirm()
        self.store.write.assert_called_once_with("appStoreVersionLocalizations/en", {
            "type": "appStoreVersionLocalizations", "id": "en",
            "attributes": {"whatsNew": testflight.DEFAULT_WHATS_NEW},
        }, method="PATCH")
        self.assertEqual(self.previous_localizations[0]["attributes"]["whatsNew"], inherited)
        self.localized["attributes"]["whatsNew"] = inherited.replace("Second", "New")
        self.confirm()
        self.assertEqual(self.localized["attributes"]["whatsNew"], inherited.replace("Second", "New"))
        self.assertEqual(self.store.write.call_count, 1)

    def test_ambiguous_or_missing_previous_release_does_not_replace_nonblank_notes(self):
        self.localized["attributes"]["whatsNew"] = "Prior feature notes"
        previous = self.previous_version()
        for versions, locales in (
            ([self.row], self.previous_localizations),
            ([self.row, previous, self.previous_version(id="duplicate")], self.previous_localizations),
            ([self.row, previous, self.previous_version("0.0.11", "UNKNOWN")], self.previous_localizations),
            ([self.row, previous], []),
            ([self.row, previous], [dict(self.previous_localizations[0], id="duplicate")] * 2),
            ([self.row, previous], [{"id": "fr", "attributes": {"locale": "fr-FR", "whatsNew": "Prior feature notes"}}]),
        ):
            with self.subTest(versions=versions, locales=locales), \
                 patch.object(testflight.os, "environ", self.env), \
                 patch.object(self.store, "list", side_effect=lambda path, params=None: {
                     "apps/app/appStoreVersions": versions,
                     self.localizations_path: self.localizations,
                     "appStoreVersions/prior/appStoreVersionLocalizations": locales,
                 }[path]), redirect_stdout(io.StringIO()):
                self.store.prepare_release_notes(self.row)
                self.assertEqual(self.localized["attributes"]["whatsNew"], "Prior feature notes")
                self.store.write.assert_not_called()

    def test_notes_changed_during_history_lookup_are_not_overwritten(self):
        self.localized["attributes"]["whatsNew"] = "Prior feature notes"
        previous = self.previous_version()
        changed = {"id": "en", "attributes": {"locale": "en-US", "whatsNew": "New release notes"}}
        with patch.object(testflight.os, "environ", self.env), \
             patch.object(self.store, "list", side_effect=[
                 self.localizations, [self.row, previous], self.previous_localizations, [changed]
             ]), self.assertRaisesRegex(ValueError, "changed during preparation"):
            self.store.prepare_release_notes(self.row)
        self.store.write.assert_not_called()

    def test_confirmation_does_not_fill_wrong_or_ambiguous_locale(self):
        self.store.builds.return_value = [build(5)]
        self.store.selected_build.return_value = "build-5"
        self.localized["attributes"]["whatsNew"] = ""
        for rows in ([], [{"id": "fr", "attributes": {"locale": "fr-FR", "whatsNew": ""}}],
                     [self.localized, dict(self.localized, id="duplicate")]):
            with self.subTest(rows=rows):
                self.localizations[:] = rows
                self.confirm()
        self.store.write.assert_not_called()

    def test_confirmation_requires_readback_of_default_notes(self):
        self.store.builds.return_value = [build(5)]
        self.store.selected_build.return_value = "build-5"
        self.localized["attributes"]["whatsNew"] = None
        with self.assertRaisesRegex(ValueError, "did not confirm the default"):
            self.confirm()

    def test_wrong_number_duplicate_or_failed_apple_build_never_selects(self):
        for rows in ([build(6)], [build(5), build(5)], [build(5, "INVALID")], [build(5, "FAILED")]):
            with self.subTest(rows=rows):
                self.store.builds.return_value = rows
                with self.assertRaises(ValueError):
                    self.confirm()
        self.store.selected_build.assert_not_called()
        self.store.write.assert_not_called()

    def test_ready_requires_processing_compliance_and_an_editable_version(self):
        self.store.builds.return_value = [build(5, "PROCESSING")]
        with self.assertRaisesRegex(TimeoutError, "has not confirmed processing"):
            self.confirm()
        processed = build(5)
        self.store.builds.return_value = [processed]
        for fields, error in (({"usesNonExemptEncryption": None}, "Export Compliance"),
                              ({"expired": True}, "unavailable"), ({"buildAudienceType": "INTERNAL_ONLY"}, "unavailable")):
            with self.subTest(fields=fields), patch.dict(processed["attributes"], fields):
                with self.assertRaisesRegex(ValueError, error):
                    self.confirm()
        with patch.dict(self.draft, appVersionState="WAITING_FOR_REVIEW"):
            with self.assertRaisesRegex(ValueError, "WAITING_FOR_REVIEW"):
                self.confirm()
        self.store.selected_build.assert_not_called()
        self.store.selected_build.return_value = processed["id"]
        self.assertEqual(self.confirm(), processed)
        self.assertIn("Already selected", self.summary.read_text())
        self.store.write.assert_not_called()


class NoMacTests(unittest.TestCase):
    def setUp(self):
        self.intent = dict(current("a"), build="5", week=YESTERDAY, reserved=YESTERDAY)

    def test_delivery_bound_to_exact_job_event_workflow_and_repository(self):
        for release, job, workflow in ((True, "candidate", "monday-release.yml"), (False, "upload", "testflight.yml")):
            env = {
                "TESTFLIGHT_RELEASE_CANDIDATE": str(release).lower(), "RUNNER_ENVIRONMENT": "self-hosted",
                "GITHUB_REPOSITORY": "tabletop-ledger/tabletop-ledger", "GITHUB_REPOSITORY_ID": "1457903488",
                "GITHUB_REF": "refs/heads/main", "GITHUB_EVENT_NAME": "schedule", "GITHUB_JOB": job,
                "GITHUB_WORKFLOW_REF": f"tabletop-ledger/tabletop-ledger/.github/workflows/{workflow}@refs/heads/main",
            }
            with self.subTest(job=job), patch.object(testflight.os, "environ", env):
                self.assertIs(testflight.require_delivery_runner(), release)
                with patch.dict(env, GITHUB_EVENT_NAME="workflow_dispatch"):
                    self.assertIs(testflight.require_delivery_runner(), release)
                for key, value in (("GITHUB_REPOSITORY_ID", "42"), ("GITHUB_REPOSITORY", "fork/repo"),
                                   ("GITHUB_EVENT_NAME", "pull_request"), ("GITHUB_EVENT_NAME", "push"),
                                   ("GITHUB_REF", "refs/heads/feature"), ("GITHUB_JOB", "other"),
                                   ("GITHUB_WORKFLOW_REF", "other.yml@refs/heads/main"),
                                   ("RUNNER_ENVIRONMENT", "github-hosted"),
                                   ("TESTFLIGHT_RELEASE_CANDIDATE", str(not release).lower())):
                    with self.subTest(key=key, value=value), patch.dict(env, {key: value}), self.assertRaises(ValueError):
                        testflight.require_delivery_runner()
                with self.assertRaises(ValueError):
                    testflight.require_delivery_runner(confirm=True)
                with patch.dict(env, GITHUB_JOB="confirm", RUNNER_ENVIRONMENT="github-hosted"):
                    self.assertIs(testflight.require_delivery_runner(confirm=True), release)
                    with self.assertRaises(ValueError):
                        testflight.require_delivery_runner()
                with patch.object(sys, "argv", ["testflight.py", "archive"]):
                    with self.assertRaisesRegex(ValueError, "NoMac managed"):
                        testflight.main()

    def test_managed_archive_scopes_signing_and_exports_only_the_reserved_ipa(self):
        for monday in (True, False):
            with self.subTest(monday=monday):
                if not monday:
                    del self.intent["week"]
                self.check_managed_archive()

    def check_managed_archive(self):
        with scratch_directory() as directory:
            scratch = Path(directory)
            config = {"BUNDLE_ID": APP, "PROJECT_ID": "synthetic", "GCM_SENDER_ID": "12345",
                      "GOOGLE_APP_ID": "1:12345:ios:abcd", "PLIST_VERSION": "1", "API_KEY": "fixture"}
            pins = dict(ProjectID="synthetic", ProjectNumber="12345", ProductionAppID=config["GOOGLE_APP_ID"],
                        PreviewAppID="1:12345:ios:beef")
            values = {name: pins[key] for key, name in testflight.catalog.client_bindings(REPO).items()}
            data = plistlib.dumps(config)
            digest = testflight.catalog.firebase_digest(data, values)
            self.intent["catalog"]["firebase_sha256"] = digest
            (scratch / testflight.catalog.PREPARED).write_bytes(plistlib.dumps(
                {"settings": values, testflight.catalog.PLIST: data}))
            write_archive_info(scratch, self.intent, ITSAppUsesNonExemptEncryption=False, LedgerCatalogFirebase=pins)
            app = scratch / "GameJournal.xcarchive/Products/Applications/GameJournal.app"
            (app / testflight.catalog.PLIST).write_bytes(data)
            (app / SCHEME).write_bytes(testflight.catalog.ENDPOINT.encode() + b" X-Firebase-AppCheck")
            settings = {"PRODUCT_BUNDLE_IDENTIFIER": APP, "MARKETING_VERSION": self.intent["version"],
                        "DEVELOPMENT_TEAM": "TEAM", "PROVISIONING_PROFILE_SPECIFIER": "fixture",
                        "CODE_SIGN_STYLE": "Manual", "CURRENT_PROJECT_VERSION": "999"}
            options = scratch / "fixture.plist"
            options.write_bytes(plistlib.dumps({"method": "app-store-connect", "destination": "upload",
                                                "manageAppVersionAndBuildNumber": True,
                                                "provisioningProfiles": {APP: "fixture"}}))
            env = {"APPLE_TEAM_ID": "TEAM", "NOMAC_TEAM_ID": "TEAM", "NOMAC_XCCONFIG": "managed.xcconfig",
                   "NOMAC_EXPORT_OPTIONS": str(options), "NOMAC_BUILD_NUMBER": "999"}
            env.update(LEDGER_CATALOG_APPROVED_SHA256=digest, RUNNER_TEMP=str(scratch))
            (scratch / "export").mkdir()
            ipa = scratch / "export/GameJournal.ipa"
            with zipfile.ZipFile(ipa, "w") as package:
                package.write(scratch / "GameJournal.xcarchive/Products/Applications/GameJournal.app/Info.plist",
                              "Payload/GameJournal.app/Info.plist")
                for filename in (SCHEME, testflight.catalog.PLIST):
                    package.write(app / filename, "Payload/GameJournal.app/" + filename)
            signed = {testflight.catalog.ATTEST: "production", "com.apple.developer.icloud-container-identifiers": [f"iCloud.{APP}"],
                      "com.apple.developer.icloud-services": ["CloudKit"],
                      "com.apple.developer.icloud-container-environment": "Production",
                      "application-identifier": f"TEAM.{APP}", "com.apple.developer.team-identifier": "TEAM"}
            responses = [self.intent["sha"], json.dumps([{"target": SCHEME, "buildSettings": settings}])]
            with patch.object(nomac_candidate.os, "environ", env), \
                 patch.object(nomac_candidate, "command", side_effect=responses) as command, \
                 patch.object(nomac_candidate, "temporary_app_settings") as scoped, \
                 patch.object(testflight.subprocess, "check_output", return_value=plistlib.dumps(signed)) as signature, \
                 patch.object(testflight, "command", return_value="platform IOS\nsdk 27.0"), \
                 patch.object(testflight.subprocess, "run") as run:
                self.assertEqual(nomac_candidate.archive(self.intent, scratch), ipa)
            self.assertEqual(signature.call_count, 2)
            self.assertIn("managed.xcconfig", command.call_args.args)
            self.assertFalse(any("=" in arg and arg.split("=")[0] in scoped.call_args.args[2]
                                 for arg in run.call_args_list[0].args[0]))
            self.assertFalse(any(arg.startswith("MARKETING_VERSION=") for arg in run.call_args_list[0].args[0]))
            self.assertEqual(scoped.call_args.args[2]["CURRENT_PROJECT_VERSION"], "5")
            self.assertEqual(scoped.call_args.args[2]["PROVISIONING_PROFILE_SPECIFIER"], "fixture")
            archive, verify, export = [call.args[0] for call in run.call_args_list]
            self.assertIn("archive", archive)
            self.assertEqual(verify[:4], ["codesign", "--verify", "--deep", "--strict"])
            self.assertIn("-exportArchive", export)
            self.assertNotIn("-allowProvisioningUpdates", export)
            exported = plistlib.loads((scratch / "ExportOptions.plist").read_bytes())
            self.assertEqual(exported["destination"], "export")
            self.assertFalse(exported["manageAppVersionAndBuildNumber"])
            self.assertFalse(exported["testFlightInternalTestingOnly"])
            self.assertEqual(exported["iCloudContainerEnvironment"], "Production")
            self.assertEqual(exported["method"], "app-store-connect")
            self.assertEqual(command.call_args.args[0], "xcodebuild")
            self.assertNotIn("-authenticationKeyPath", export)

    def test_unexpected_checkout_team_or_bundle_cannot_be_archived(self):
        with scratch_directory() as directory, patch.object(nomac_candidate, "run_archive_command") as run:
            scratch = Path(directory)
            with patch.object(nomac_candidate, "command", return_value="c" * 40):
                with self.assertRaisesRegex(ValueError, "reserved production archive commit"):
                    nomac_candidate.archive(self.intent, scratch)
            options = scratch / "fixture.plist"
            options.write_bytes(plistlib.dumps({"method": "app-store-connect", "provisioningProfiles": {APP + ".preview": "x"}}))
            env = {"APPLE_TEAM_ID": "TEAM", "NOMAC_TEAM_ID": "other", "NOMAC_EXPORT_OPTIONS": str(options),
                   "NOMAC_XCCONFIG": "managed.xcconfig"}
            with patch.object(nomac_candidate, "command", return_value=self.intent["sha"]), \
                 patch.object(nomac_candidate.os, "environ", env):
                with self.assertRaisesRegex(ValueError, "production team"):
                    nomac_candidate.archive(self.intent, scratch)
                env["NOMAC_TEAM_ID"] = "TEAM"
                with self.assertRaisesRegex(ValueError, "bundle only"):
                    nomac_candidate.archive(self.intent, scratch)
            run.assert_not_called()

    def test_mismatched_archive_or_export_fails_before_send(self):
        app = {"CFBundleIdentifier": APP, "CFBundleVersion": "5",
               "CFBundleShortVersionString": self.intent["version"], "CFBundleExecutable": SCHEME,
               "ITSAppUsesNonExemptEncryption": False}
        for key, value in (("CFBundleIdentifier", APP + ".preview"), ("CFBundleShortVersionString", "0.2.0"),
                           ("CFBundleVersion", "999"), ("ITSAppUsesNonExemptEncryption", True)):
            with self.subTest(key=key), patch.dict(app, {key: value}):
                with self.assertRaises(ValueError):
                    testflight.verify_app(app, self.intent)
                ipa = io.BytesIO()
                with zipfile.ZipFile(ipa, "w") as package:
                    package.writestr("Payload/GameJournal.app/Info.plist", plistlib.dumps(app))
                with self.assertRaises(ValueError):
                    nomac_candidate.verify_ipa(ipa, self.intent)

    def test_receipt_requires_acknowledgment_of_exact_bundle_version_and_build(self):
        sent = {"SENT_UPLOAD_ID": "nomac-id", "SENT_STATE": "on_testflight", "SENT_BUNDLE": APP,
                "SENT_VERSION": self.intent["version"], "SENT_BUILD": "5"}
        with patch.object(nomac_candidate.os, "environ", sent), patch.object(nomac_candidate, "report") as report:
            for key, value in (("SENT_UPLOAD_ID", ""), ("SENT_STATE", "unknown"), ("SENT_BUNDLE", APP + ".preview"),
                               ("SENT_VERSION", "0.2.0"), ("SENT_BUILD", "999")):
                with self.subTest(key=key), patch.dict(sent, {key: value}), self.assertRaisesRegex(ValueError, "exact reserved"):
                    nomac_candidate.acknowledge(self.intent)
            report.assert_not_called()
            nomac_candidate.acknowledge(self.intent)
            report.assert_called_once()


class DeliveryTests(unittest.TestCase):
    def reuse(self, store, group, sha="a"):
        store.matches_version = Mock(return_value=True)
        decision, intent = testflight.choose_upload(store, {}, current("a", sha=sha), True, TODAY)
        self.assertEqual(decision, "confirm")
        self.assertEqual(intent["sha"], "a" * 40)
        return testflight.publish(store, intent, group, timeout=0)

    archive_env = {"APPLE_TEAM_ID": "TEAM", "NOMAC_TEAM_ID": "TEAM", "NOMAC_XCCONFIG": "managed.xcconfig",
                   "NOMAC_EXPORT_OPTIONS": "fixture.plist"}
    archive_build_version = "    platform IOS\n       minos 17.0\n         sdk 27.0"

    def setUp(self):
        prepared = patch.object(testflight.catalog, "prepare_archive", return_value=Path("synthetic.plist"))
        prepared.start()
        self.addCleanup(prepared.stop)
        for name, value in (("temporary_app_settings", nullcontext()), ("managed_settings", {}), ("export_options", {})):
            mocked = patch.object(nomac_candidate, name, return_value=value)
            mocked.start()
            self.addCleanup(mocked.stop)

    def test_intent_is_read_only_from_a_trusted_main_run(self):
        source = {"head_branch": "main", "head_repository_id": 42, "repository_id": 42}
        artifacts = {"total_count": 2, "artifacts": [
            {"id": 1, "expired": False, "workflow_run": dict(source, id=100)},
            {"id": 2, "expired": False, "workflow_run": dict(source, id=101)},
        ]}
        intent = dict(current("a"), build="5", reserved=TODAY)
        responses = [json.dumps(record).encode() for record in (artifacts, {"event": "pull_request"},
                                                               {"event": "workflow_dispatch", "path": testflight.TESTFLIGHT_WORKFLOW})]
        with patch.object(testflight, "request", side_effect=[*responses, intent_zip(intent)]) as request:
            self.assertEqual(testflight.Intents("example/repo", "42", "fixture").get("5"), intent)
        self.assertTrue(request.call_args.args[0].endswith("actions/artifacts/2/zip"))

    def test_archive_requires_boolean_false_for_export_compliance(self):
        intent = dict(current("a"), build="5")
        for declaration in ({}, {"ITSAppUsesNonExemptEncryption": True}, {"ITSAppUsesNonExemptEncryption": "NO"}):
            with self.subTest(declaration=declaration), scratch_directory() as directory:
                scratch = Path(directory)
                write_archive_info(scratch, intent, **declaration)
                with patch.object(testflight.os, "environ", self.archive_env), \
                     patch.object(nomac_candidate, "command", return_value=intent["sha"]), \
                     patch.object(testflight.subprocess, "run") as run:
                    with self.assertRaisesRegex(ValueError, "ITSAppUsesNonExemptEncryption as Boolean false"):
                        nomac_candidate.archive(intent, scratch)
                run.assert_called_once()
                self.assertIn("archive", run.call_args.args[0])
                self.assertFalse((scratch / "ExportOptions.plist").exists())

    def test_archive_requires_device_ios_sdk_27_before_upload(self):
        intent = dict(current("a"), build="5")
        for build_version in (self.archive_build_version.replace("27.0", "26.5"),
                              self.archive_build_version.replace("IOS", "IOSSIMULATOR"),
                              self.archive_build_version.replace("27.0", "unknown"), ""):
            with self.subTest(build_version=build_version), scratch_directory() as directory:
                scratch = Path(directory)
                write_archive_info(scratch, intent, ITSAppUsesNonExemptEncryption=False)
                with patch.object(testflight.os, "environ", self.archive_env), \
                     patch.object(nomac_candidate, "command", return_value=intent["sha"]), \
                     patch.object(testflight, "command", return_value=build_version), \
                     patch.object(testflight.subprocess, "run") as run:
                    with self.assertRaisesRegex(ValueError, "iOS 27 SDK or later"):
                        nomac_candidate.archive(intent, scratch)
                run.assert_called_once()
                self.assertIn("archive", run.call_args.args[0])
                self.assertFalse((scratch / "ExportOptions.plist").exists())

    def test_invalid_archive_signature_stops_before_upload(self):
        intent = dict(current("a"), build="5")
        with scratch_directory() as directory:
            scratch = Path(directory)
            write_archive_info(scratch, intent, ITSAppUsesNonExemptEncryption=False)
            failure = testflight.subprocess.CalledProcessError(1, ["codesign"])
            with patch.object(testflight.os, "environ", self.archive_env), \
                 patch.object(nomac_candidate, "command", return_value=intent["sha"]), \
                 patch.object(testflight, "command", return_value=self.archive_build_version), \
                 patch.object(testflight.subprocess, "run", side_effect=[None, failure]) as run:
                with self.assertRaisesRegex(ValueError, "signature failed validation. Verify production signing"):
                    nomac_candidate.archive(intent, scratch)
            self.assertEqual(run.call_count, 2)
            self.assertFalse((scratch / "ExportOptions.plist").exists())

    def test_checkpoint_is_written_after_internal_group_assignment(self):
        store = testflight.AppStore.__new__(testflight.AppStore)
        store.app = "app"
        store.list = Mock(side_effect=[[{"id": "internal", "attributes": {"isInternalGroup": True}}], [], [build(5)], []])
        store.write = Mock()
        intent = dict(current("a"), build="5")
        store.distribute(build(5), intent, "internal")
        assign, checkpoint = [call.args for call in store.write.call_args_list]
        self.assertEqual(assign, ("betaGroups/internal/relationships/builds", [{"id": "build-5", "type": "builds"}]))
        self.assertEqual(checkpoint[0], "betaBuildLocalizations")
        self.assertIn(intent["fingerprint"], checkpoint[1]["attributes"]["whatsNew"])

    def test_missing_assignment_on_readback_never_writes_a_checkpoint(self):
        store = fixture_store({
            "apps/app/betaGroups": [{"id": "internal", "attributes": {"isInternalGroup": True}}],
            "betaGroups/internal/builds": [build(4)],
        })
        with self.assertRaisesRegex(ValueError, "not confirmed access"):
            store.distribute(build(5), dict(current("a"), build="5"), "internal")
        store.write.assert_called_once_with("betaGroups/internal/relationships/builds", [{"type": "builds", "id": "build-5"}])

    def test_reused_build_is_assigned_to_current_group_and_rerun_skips_duplicate_assignment(self):
        last = build(4)
        assigned_builds = []
        store = fixture_store({
            "builds": [last], "builds/build-4/betaBuildLocalizations": [notes("a")],
            "apps/app/betaGroups": [{"id": group, "attributes": {"isInternalGroup": True}}
                                    for group in ("original", "replacement")],
            "betaGroups/replacement/builds": assigned_builds,
        })
        store.write.side_effect = lambda *args: assigned_builds.append(last)
        self.assertEqual(self.reuse(store, "replacement"), last)
        self.assertEqual(self.reuse(store, "replacement", sha="b"), last)
        store.write.assert_called_once_with("betaGroups/replacement/relationships/builds", [{"type": "builds", "id": "build-4"}])

    def test_reuse_rejects_missing_and_external_groups(self):
        store = fixture_store({
            "builds": [build(4)], "builds/build-4/betaBuildLocalizations": [notes("a")],
            "apps/app/betaGroups": [{"id": "external", "attributes": {"isInternalGroup": False}}],
        })
        for group in ("missing", "external"):
            with self.subTest(group=group), self.assertRaisesRegex(ValueError, "Choose an internal beta group"):
                self.reuse(store, group)
        store.write.assert_not_called()

    def test_reuse_honors_automatic_group_access(self):
        last = build(4)
        store = fixture_store({
            "builds": [last], "builds/build-4/betaBuildLocalizations": [notes("a")],
            "apps/app/betaGroups": [{"id": "internal", "attributes": {"isInternalGroup": True, "hasAccessToAllBuilds": True}}],
        })
        self.assertEqual(self.reuse(store, "internal"), last)
        store.write.assert_not_called()

    def test_reuse_surfaces_group_assignment_failure(self):
        store = fixture_store({
            "builds": [build(4)], "builds/build-4/betaBuildLocalizations": [notes("a")],
            "apps/app/betaGroups": [{"id": "internal", "attributes": {"isInternalGroup": True}}],
            "betaGroups/internal/builds": [],
        })
        store.write.side_effect = RuntimeError("Assignment failed")
        with self.assertRaisesRegex(RuntimeError, "Assignment failed"):
            self.reuse(store, "internal")

    def test_unconfirmed_export_compliance_blocks_distribution_and_reuse(self):
        intent = dict(current("a"), build="5")
        for declaration in ({}, {"usesNonExemptEncryption": None}, {"usesNonExemptEncryption": True}):
            with self.subTest(declaration=declaration):
                processed = build(5)
                del processed["attributes"]["usesNonExemptEncryption"]
                processed["attributes"].update(declaration)
                store = fixture_store({
                    "builds": [processed], "builds/build-5/betaBuildLocalizations": [notes("a")],
                    "apps/app/betaGroups": [{"id": "internal", "attributes": {"isInternalGroup": True}}],
                })
                store.matches_version = Mock(return_value=True)
                with self.assertRaisesRegex(ValueError, "Check Export Compliance"):
                    testflight.publish(store, intent, "internal")
                with self.assertRaisesRegex(ValueError, "Check Export Compliance"):
                    self.reuse(store, "internal")
                store.write.assert_not_called()

    def test_signature_preserves_leading_zeroes_and_removes_sign_padding(self):
        r = b"\0\x80" + b"\x01" * 31
        s = b"\x01"
        integers = bytes([2, len(r)]) + r + bytes([2, len(s)]) + s
        der = bytes([0x30, len(integers)]) + integers
        self.assertEqual(testflight.es256_signature(der), r[1:] + b"\0" * 31 + s)
