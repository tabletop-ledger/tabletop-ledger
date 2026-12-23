"""Synthetic production catalog fixtures. No Apple, Firebase or Vercel calls."""

import base64
import io
import json
import os
from pathlib import Path
import plistlib
import shutil
import sys
import tempfile
import unittest
from unittest.mock import patch
import zipfile


ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts/ci"))

import app_signing
import nomac_candidate
import production_catalog as catalog
import testflight
from testflight_inputs import APP, PROJECT, SCHEME, fingerprint


CONFIG = {"BUNDLE_ID": APP, "PROJECT_ID": "synthetic", "GCM_SENDER_ID": "12345",
          "GOOGLE_APP_ID": "1:12345:ios:abcd1234", "PLIST_VERSION": "1", "API_KEY": "fixture-only"}
SETTINGS = {"LEDGER_FIREBASE_PROJECT_ID": CONFIG["PROJECT_ID"], "LEDGER_FIREBASE_PROJECT_NUMBER": CONFIG["GCM_SENDER_ID"],
            "LEDGER_FIREBASE_PRODUCTION_APP_ID": CONFIG["GOOGLE_APP_ID"], "LEDGER_FIREBASE_PREVIEW_APP_ID": "1:12345:ios:deadbeef"}
TEMPLATE = {"ProjectID": "$(LEDGER_FIREBASE_PROJECT_ID)", "ProjectNumber": "$(LEDGER_FIREBASE_PROJECT_NUMBER)",
            "ProductionAppID": "$(LEDGER_FIREBASE_PRODUCTION_APP_ID)", "PreviewAppID": "$(LEDGER_FIREBASE_PREVIEW_APP_ID)"}
SIGNED = {catalog.ATTEST: "production", "application-identifier": f"TEAM.{APP}",
          "com.apple.developer.team-identifier": "TEAM", "get-task-allow": False,
          "com.apple.developer.icloud-container-identifiers": [f"iCloud.{APP}"],
          "com.apple.developer.icloud-services": ["CloudKit"],
          "com.apple.developer.icloud-container-environment": "Production"}
PLIST_ENV = "LEDGER_PRODUCTION_FIREBASE_PLIST_BASE64"
BINARY = catalog.ENDPOINT.encode() + b"\0X-Firebase-AppCheck"


class ProductionCatalogTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.scratch = self.root / "scratch"
        self.scratch.mkdir()
        self.env = {
            "GITHUB_EVENT_NAME": "workflow_dispatch",
            "GITHUB_WORKFLOW_REF": "tabletop-ledger/tabletop-ledger/.github/workflows/testflight.yml@refs/heads/main",
            "GITHUB_OUTPUT": str(self.root / "output"), "RUNNER_TEMP": str(self.root),
            "TESTFLIGHT_INTERNAL_ONLY": "true", **SETTINGS,
            "APPLE_TEAM_ID": "TEAM", "NOMAC_TEAM_ID": "TEAM", "NOMAC_XCCONFIG": "fixture.xcconfig",
            "NOMAC_EXPORT_OPTIONS": str(self.root / "nomac.plist"),
        }
        (self.root / "nomac.plist").write_bytes(plistlib.dumps({
            "method": "app-store-connect", "destination": "upload",
            "manageAppVersionAndBuildNumber": True, "testFlightInternalTestingOnly": False,
        }))
        env = patch.dict(os.environ, self.env, clear=True)
        env.start()
        self.addCleanup(env.stop)
        self.data = plistlib.dumps(CONFIG)
        self.digest = catalog.firebase_digest(self.data, SETTINGS)
        _, self.inputs = self.plan(self.data)
        # Model the reserved source separately from the planner checkout.
        source = self.root / "GameJournal"
        source.mkdir()
        (source / "Catalog.swift").write_text("let route = Route.backend(token: CatalogAppCheck.token)")
        # Use the actual client bindings when testing a checkout that includes #175.
        client = plistlib.loads((ROOT / "GameJournal/Info.plist").read_bytes())
        self.template = client.get("LedgerCatalogFirebase", TEMPLATE)
        (source / "Info.plist").write_bytes(plistlib.dumps({"LedgerCatalogFirebase": self.template}))
        cwd = patch.object(Path, "cwd", return_value=self.root)
        cwd.start()
        self.addCleanup(cwd.stop)
        self.intent = {"version": "1.0", "build": "5", "sha": "a" * 40, "bundle": APP, "configuration": "Release",
                       "catalog": {"firebase_sha256": self.digest, "internal_only": True}}
        self.app = self.scratch / "GameJournal.xcarchive/Products/Applications/GameJournal.app"
        self.app.mkdir(parents=True)
        self.info = {"CFBundleIdentifier": APP, "CFBundleVersion": "5", "CFBundleShortVersionString": "1.0",
                     "CFBundleExecutable": SCHEME, "ITSAppUsesNonExemptEncryption": False,
                     "JournalCloudContainer": f"iCloud.{APP}",
                     "LedgerCatalogFirebase": {key: SETTINGS[value[2:-1]] for key, value in self.template.items()}}
        (self.app / "Info.plist").write_bytes(plistlib.dumps(self.info))
        (self.app / catalog.PLIST).write_bytes(plistlib.dumps(CONFIG, fmt=plistlib.FMT_BINARY))
        (self.app / SCHEME).write_bytes(BINARY)

    def plan(self, data):
        os.environ[PLIST_ENV] = base64.b64encode(data).decode()
        return catalog.plan_catalog()

    def test_required_config_and_digest_pinning(self):
        self.assertEqual(self.plan(self.data), (self.intent["catalog"], self.inputs))
        self.assertEqual(plistlib.loads(self.inputs), {"settings": SETTINGS, catalog.PLIST: self.data})
        self.assertNotIn(PLIST_ENV, os.environ)
        for release in ("true", "false"):
            with self.subTest(release=release), patch.dict(os.environ, TESTFLIGHT_INTERNAL_ONLY="false",
                                                           TESTFLIGHT_RELEASE_CANDIDATE=release, GITHUB_EVENT_NAME="schedule"):
                with self.assertRaises(ValueError):
                    catalog.plan_catalog()
                os.environ["LEDGER_CATALOG_APPROVED_SHA256"] = self.digest
                selection, _ = self.plan(self.data)
                self.assertEqual(selection, dict(self.intent["catalog"], internal_only=False))
                with self.assertRaisesRegex(ValueError, "approved rollout"):
                    self.plan(plistlib.dumps(dict(CONFIG, API_KEY="rotated-fixture")))

    def test_preview_registration_is_required_and_changes_approval(self):
        for value in ("", "$(LEDGER_FIREBASE_PREVIEW_APP_ID)", CONFIG["GOOGLE_APP_ID"], "1:99999:ios:abcd"):
            with self.subTest(value=value), patch.dict(os.environ, LEDGER_FIREBASE_PREVIEW_APP_ID=value):
                with self.assertRaises(ValueError):
                    self.plan(self.data)
        with patch.dict(os.environ, LEDGER_FIREBASE_PREVIEW_APP_ID="1:12345:ios:beef1234"):
            selection, _ = self.plan(self.data)
            self.assertNotEqual(selection["firebase_sha256"], self.digest)
            self.assertNotEqual(fingerprint(ROOT, [], ["Xcode"], "TEAM", selection),
                                fingerprint(ROOT, [], ["Xcode"], "TEAM", self.intent["catalog"]))
            with patch.dict(os.environ, TESTFLIGHT_INTERNAL_ONLY="false", LEDGER_CATALOG_APPROVED_SHA256=self.digest):
                with self.assertRaisesRegex(ValueError, "approved rollout"):
                    self.plan(self.data)

    def test_internal_only_dispatch_rejects_schedules_callers_and_candidates(self):
        for change in ({"GITHUB_EVENT_NAME": "schedule"}, {"GITHUB_WORKFLOW_REF": "other.yml"},
                       {"TESTFLIGHT_RELEASE_CANDIDATE": "true"}):
            with self.subTest(change=change), patch.dict(os.environ, change):
                with self.assertRaisesRegex(ValueError, "direct Production TestFlight"):
                    self.plan(self.data)

    def test_missing_mismatched_or_extra_config_fails_without_printing_values(self):
        for encoded in ("", "!", "bm90LXBsaXN0"):
            with patch.dict(os.environ, {PLIST_ENV: encoded}), self.assertRaises(ValueError):
                catalog.plan_catalog()
        for change in ({"BUNDLE_ID": APP + ".preview"}, {"GOOGLE_APP_ID": "1:12345:ios:bbbb"},
                       {"GCM_SENDER_ID": "99999"}, {"PROJECT_ID": "other"}, {"API_KEY": ""},
                       {"BGDB_API_KEY": "fixture-only"}, {"FIRAAppCheckDebugToken": "fixture-only"}):
            with self.subTest(change=change), self.assertRaises(ValueError) as caught:
                self.plan(plistlib.dumps(dict(CONFIG, **change)))
            self.assertNotIn("fixture-only", str(caught.exception))
        for name in SETTINGS:
            with self.subTest(name=name), patch.dict(os.environ, {name: ""}), self.assertRaises(ValueError):
                self.plan(self.data)

    def test_production_plan_rejects_debug_build_settings(self):
        settings = {"PRODUCT_BUNDLE_IDENTIFIER": APP, "MARKETING_VERSION": "1.0", "CURRENT_PROJECT_VERSION": "3"}
        for override in ({"SWIFT_ACTIVE_COMPILATION_CONDITIONS": "DEBUG"},
                         {"OTHER_SWIFT_FLAGS": "-DLEDGER_APP_CHECK_DEBUG"},
                         {"SWIFT_ACTIVE_COMPILATION_CONDITIONS": "FIREBASE_DEBUG"},
                         {"OTHER_SWIFT_FLAGS": "-D DEBUG"}, {}):
            response = json.dumps([{"target": SCHEME, "buildSettings": dict(settings, **override)}])
            with self.subTest(override=override), patch.object(catalog, "require_client"), \
                 patch.object(testflight, "command", side_effect=["inputs", "Xcode", "SDK", response]), \
                 patch.object(testflight, "fingerprint", return_value=("f" * 64, "Release")) as digest:
                if override:
                    with self.assertRaisesRegex(ValueError, "baseline"):
                        testflight.archive_inputs(self.intent["sha"], self.intent["catalog"])
                else:
                    plan = testflight.archive_inputs(self.intent["sha"], self.intent["catalog"])
                    self.assertEqual(plan["catalog"], self.intent["catalog"])
                    self.assertEqual(digest.call_args.args[-1], plan["catalog"])
                    self.assertEqual((plan["minimum"], plan["version"]), (3, "1.0"))

    def test_no_provider_key_or_debug_token_in_archived_or_exported_app_info(self):
        for field in ("BGDB_API_KEY", "FIRAAppCheckDebugToken", "FIREBASE_APP_CHECK_DEBUG_TOKEN"):
            with self.subTest(field=field), self.assertRaisesRegex(ValueError, "provider credentials"):
                testflight.verify_app(dict(self.info, **{field: "fixture-only"}), self.intent)

    def test_older_keyless_source_cannot_pass_client_check(self):
        source = self.root / "GameJournal"
        swift = source / "Catalog.swift"
        swift.write_text("// no backend")
        with self.assertRaisesRegex(ValueError, "authenticated catalog client"):
            catalog.require_client(self.root)
        swift.write_text("let route = Route.backend(token: CatalogAppCheck.token)")
        catalog.require_client(self.root)
        for template in ({}, dict(TEMPLATE, PreviewAppID=""), dict(TEMPLATE, PreviewAppID=TEMPLATE["ProductionAppID"])):
            (source / "Info.plist").write_bytes(plistlib.dumps({"LedgerCatalogFirebase": template}))
            with self.assertRaisesRegex(ValueError, "LedgerCatalogFirebase"):
                catalog.require_client(self.root)

    def copy_project(self):
        project = self.root / PROJECT / "project.pbxproj"
        project.parent.mkdir()
        shutil.copyfile(ROOT / PROJECT / project.name, project)
        return project

    def test_missing_config_blocks_archive_and_base_project_excludes_plist(self):
        settings = {"CURRENT_PROJECT_VERSION": "5"}
        with patch.dict(os.environ, {}, clear=True):
            with self.assertRaises(ValueError):
                catalog.plan_catalog()
            with self.assertRaises(ValueError):
                catalog.prepare_archive(dict(self.intent, catalog=None), settings, self.scratch)
            self.assertEqual(settings, {"CURRENT_PROJECT_VERSION": "5"})
        project = self.copy_project()
        with app_signing.temporary_app_settings(self.root, "Release", settings):
            objects = plistlib.loads(project.read_bytes())["objects"]
            release, = [obj["buildSettings"] for obj in objects.values()
                        if obj.get("buildSettings", {}).get("PRODUCT_BUNDLE_IDENTIFIER") == APP
                        and obj["name"] == "Release"]
            self.assertIn(catalog.PLIST, release["EXCLUDED_SOURCE_FILE_NAMES"].split())
            self.assertNotIn(catalog.PLIST, release.get("INCLUDED_SOURCE_FILE_NAMES", "").split())
            self.assertNotIn("LEDGER_LOCAL_CATALOG_DEBUG", release.get("SWIFT_ACTIVE_COMPILATION_CONDITIONS", "").split())

    def test_changed_preview_id_in_private_handoff_stops_before_build(self):
        inputs = plistlib.loads(self.inputs)
        inputs["settings"]["LEDGER_FIREBASE_PREVIEW_APP_ID"] = "1:12345:ios:eeee"
        (self.root / catalog.PREPARED).write_bytes(plistlib.dumps(inputs))
        settings = {}
        with self.assertRaisesRegex(ValueError, "reservation"):
            catalog.prepare_archive(self.intent, settings, self.scratch)
        self.assertEqual(settings, {})

    def test_plist_stays_out_of_intent_and_only_app_release_gets_resource_and_entitlements(self):
        path = self.root / testflight.INTENT
        testflight.save_plan(path, self.intent, "new", self.inputs)
        self.assertEqual(json.loads(path.read_text()), self.intent)
        for value in (*SETTINGS.values(), CONFIG["API_KEY"]):
            self.assertNotIn(value, path.read_text() + catalog.describe(self.intent))
        prepared = self.root / catalog.PREPARED
        self.assertEqual(prepared.stat().st_mode & 0o777, 0o600)
        settings = app_signing.signing_values("TEAM", "PROFILE", "5")
        with patch.dict(os.environ):
            for name in SETTINGS:
                os.environ.pop(name)
            resource = catalog.prepare_archive(self.intent, settings, self.scratch)
        self.assertFalse(prepared.exists())
        self.assertEqual(resource.read_bytes(), self.data)
        source = plistlib.loads((ROOT / "GameJournal/GameJournal.entitlements").read_bytes())
        self.assertEqual(plistlib.loads(Path(settings["CODE_SIGN_ENTITLEMENTS"]).read_bytes()),
                         {**source, catalog.ATTEST: "production"})
        project = self.copy_project()
        original = project.read_bytes()
        with app_signing.temporary_app_settings(self.root, "Release", settings, resource=resource):
            objects = plistlib.loads(project.read_bytes())["objects"]
            configured = [obj for obj in objects.values() if "LEDGER_FIREBASE_PROJECT_ID" in obj.get("buildSettings", {})]
            self.assertEqual([obj["name"] for obj in configured], ["Release"])
            release = configured[0]["buildSettings"]
            self.assertEqual(release["CURRENT_PROJECT_VERSION"], "5")
            self.assertEqual(release["PRODUCT_BUNDLE_IDENTIFIER"], APP)
            self.assertIn(catalog.PLIST, release["EXCLUDED_SOURCE_FILE_NAMES"].split())
            self.assertEqual(release["INCLUDED_SOURCE_FILE_NAMES"], f"$(inherited) {catalog.PLIST}")
            for name, value in SETTINGS.items():
                self.assertEqual([obj for obj in objects.values() if obj.get("buildSettings", {}).get(name) == value], configured)
            app, = [obj for obj in objects.values() if obj.get("productType") == app_signing.APP_TYPE]
            phases = [objects[phase] for phase in app["buildPhases"]]
            phase, = [obj for obj in phases if obj["isa"] == "PBXResourcesBuildPhase"]
            refs = [objects[objects[file]["fileRef"]] for file in phase["files"]]
            config, = [ref for ref in refs if Path(ref["path"]).name == catalog.PLIST]
            self.assertEqual(config["path"], catalog.PLIST)
            self.assertEqual(config["sourceTree"], "LEDGER_FIREBASE_APP_DIR")
            self.assertEqual(Path(release[config["sourceTree"]]) / config["path"], resource.resolve())
        self.assertEqual(project.read_bytes(), original)

    def test_internal_only_export_requires_signed_production_attestation_before_upload(self):
        export = self.scratch / "export"
        export.mkdir()
        ipa = export / "GameJournal.ipa"
        ipa.write_bytes(self.ipa(self.info).getvalue())
        (export / "ExportOptions.plist").write_bytes(plistlib.dumps({
            "method": "app-store-connect", "testFlightInternalTestingOnly": True,
        }))
        for change in ({catalog.ATTEST: "development"}, {catalog.ATTEST: ""}, {"get-task-allow": True},
                       {"com.apple.developer.team-identifier": "OTHER"},
                       {"application-identifier": f"TEAM.{APP}.preview"}, {}):
            with self.subTest(change=change), \
                 patch.object(nomac_candidate, "temporary_app_settings"), \
                 patch.object(nomac_candidate, "managed_settings", return_value={}), \
                 patch.object(nomac_candidate, "command", return_value=self.intent["sha"]), \
                 patch.object(catalog.subprocess, "run") as run, \
                 patch.object(testflight, "command", return_value="platform IOS\nsdk 27.0"), \
                 patch.object(catalog.subprocess, "check_output", return_value=plistlib.dumps({**SIGNED, **change})):
                (self.root / catalog.PREPARED).write_bytes(self.inputs)
                if change:
                    with self.assertRaisesRegex(ValueError, "signed production App Attest"):
                        nomac_candidate.archive(self.intent, self.scratch)
                    self.assertFalse(any("-exportArchive" in call.args[0] for call in run.call_args_list))
                else:
                    self.assertEqual(nomac_candidate.archive(self.intent, self.scratch), ipa)
                    self.assertIn("-exportArchive", run.call_args.args[0])
                    options = plistlib.loads((self.scratch / "ExportOptions.plist").read_bytes())
                    self.assertEqual(options["destination"], "export")
                    self.assertIs(options["testFlightInternalTestingOnly"], True)
                    self.assertIs(options["manageAppVersionAndBuildNumber"], False)

    def test_successful_export_without_internal_only_evidence_never_outputs_an_ipa(self):
        # The sender must receive no path when Xcode returned success but
        # omitted the restriction from its generated export record.
        (self.root / testflight.INTENT).write_text(json.dumps(dict(self.intent, fingerprint="a" * 64)))
        (self.root / catalog.PREPARED).write_bytes(self.inputs)

        def simulate(args, **kwargs):
            if "-exportArchive" in args:
                export = Path(args[args.index("-exportPath") + 1])
                export.mkdir()
                (export / "GameJournal.ipa").write_bytes(self.ipa(self.info).getvalue())
                (export / "ExportOptions.plist").write_bytes(plistlib.dumps({"method": "app-store-connect"}))

        with patch.dict(os.environ, GITHUB_REPOSITORY=testflight.REPOSITORY, GITHUB_REPOSITORY_ID="1457903488",
                        GITHUB_REF="refs/heads/main", GITHUB_JOB="upload", RUNNER_ENVIRONMENT="self-hosted"), \
             patch.object(sys, "argv", ["nomac_candidate.py", "archive"]), \
             patch.object(nomac_candidate, "temporary_app_settings"), \
             patch.object(nomac_candidate, "managed_settings", return_value={}), \
             patch.object(nomac_candidate, "command", return_value=self.intent["sha"]), \
             patch.object(nomac_candidate, "verify_archive"), \
             patch.object(catalog.subprocess, "run", side_effect=simulate), \
             self.assertRaisesRegex(ValueError, "did not confirm"):
            nomac_candidate.main()
        self.assertFalse((self.root / "GameJournal.ipa").exists())
        self.assertFalse(Path(self.env["GITHUB_OUTPUT"]).exists())

    def test_internal_export_must_be_confirmed_by_xcode_before_exposing_ipa(self):
        export = self.scratch / "export"
        export.mkdir()
        path = export / "ExportOptions.plist"
        # A correct input plist alone is insufficient, even for a successful export.
        (self.scratch / "ExportOptions.plist").write_bytes(
            plistlib.dumps(nomac_candidate.export_options("TEAM", self.intent)))
        for change in (None, {}, {"testFlightInternalTestingOnly": False}, {"testFlightInternalTestingOnly": 1},
                       {"testFlightInternalTestingOnly": "true"}, {"testFlightInternalTestingOnly": True, "method": "debugging"},
                       {"testFlightInternalTestingOnly": True, "destination": "upload"}):
            if change is not None:
                path.write_bytes(plistlib.dumps({"method": "app-store-connect", **change}))
            with self.subTest(change=change), self.assertRaisesRegex(ValueError, "did not confirm"):
                nomac_candidate.verify_export_audience(export, self.intent)
        path.write_bytes(plistlib.dumps({"method": "app-store-connect", "testFlightInternalTestingOnly": True}))
        nomac_candidate.verify_export_audience(export, self.intent)
        with self.assertRaisesRegex(ValueError, "did not confirm"):
            nomac_candidate.verify_export_audience(export, dict(self.intent, catalog=None))

    def test_export_checks_production_cloudkit_and_rejects_extra_firebase_resources_in_both_modes(self):
        for internal in (True, False):
            intent = dict(self.intent, catalog=dict(self.intent["catalog"], internal_only=internal))
            ipa = self.ipa(self.info)
            for change in ({"com.apple.developer.icloud-container-identifiers": [f"iCloud.{APP}.preview"]},
                           {"com.apple.developer.icloud-services": []},
                           {"com.apple.developer.icloud-container-environment": "Development"}):
                with self.subTest(internal=internal, change=change), \
                     patch.object(catalog.subprocess, "check_output", return_value=plistlib.dumps({**SIGNED, **change})), \
                     self.assertRaisesRegex(ValueError, "CloudKit"):
                    nomac_candidate.verify_ipa(ipa, intent)
            with zipfile.ZipFile(ipa, "a") as bundle:
                bundle.writestr("Payload/GameJournal.app/Resources/" + catalog.PLIST, self.data)
            with self.assertRaisesRegex(ValueError, "Firebase"):
                nomac_candidate.verify_ipa(ipa, intent)

    def test_signed_entitlement_reader_requests_xml_from_codesign(self):
        def read_entitlements(args, **kwargs):
            self.assertEqual(args, ["codesign", "--display", "--entitlements", "-", "--xml",
                                    str(self.app / SCHEME)])
            return plistlib.dumps(SIGNED)

        with patch.object(catalog.subprocess, "check_output", side_effect=read_entitlements):
            catalog.verify_catalog(self.app, self.info, self.intent)

    def test_unreadable_signed_entitlements_fail_closed(self):
        for raw in (b"", b"[Dict]\n", plistlib.dumps(["not a dictionary"])):
            with self.subTest(raw=raw), patch.object(catalog.subprocess, "check_output", return_value=raw):
                with self.assertRaisesRegex(ValueError, "entitlements .*plist"):
                    catalog.verify_catalog(self.app, self.info, self.intent)

    def test_missing_config_or_uncompiled_client_stops_before_signature_lookup(self):
        with patch.object(catalog.subprocess, "check_output") as signature:
            for value in (b"", plistlib.dumps(dict(CONFIG, BUNDLE_ID=APP + ".preview")), self.data):
                (self.app / catalog.PLIST).write_bytes(value)
                (self.app / SCHEME).write_bytes(b"keyless client")
                with self.assertRaises(ValueError):
                    catalog.verify_catalog(self.app, self.info, self.intent)
            (self.app / catalog.PLIST).unlink()
            with self.assertRaisesRegex(ValueError, "Missing production"):
                catalog.verify_catalog(self.app, self.info, self.intent)
            signature.assert_not_called()

    def test_duplicate_or_unexpected_firebase_plist_stops_archive_verification(self):
        nested = self.app / "Resources"
        nested.mkdir()
        (nested / catalog.PLIST).write_bytes(self.data)
        with patch.object(catalog.subprocess, "check_output", return_value=plistlib.dumps(SIGNED)) as signature:
            with self.assertRaisesRegex(ValueError, "exactly one"):
                catalog.verify_catalog(self.app, self.info, self.intent)
            (self.app / catalog.PLIST).unlink()
            with self.assertRaisesRegex(ValueError, "Firebase provenance"):
                catalog.verify_catalog(self.app, self.info, dict(self.intent, catalog=None))
            signature.assert_not_called()

    def ipa(self, info, config=CONFIG):
        ipa = io.BytesIO()
        with zipfile.ZipFile(ipa, "w") as bundle:
            prefix = "Payload/GameJournal.app/"
            bundle.writestr(prefix + "Info.plist", plistlib.dumps(info))
            bundle.writestr(prefix + catalog.PLIST, plistlib.dumps(config))
            bundle.writestr(prefix + SCHEME, BINARY)
        return ipa

    def test_bad_client_values_stop_testflight_upload_and_monday_send(self):
        monday = dict(self.intent, week="2026-12-14", catalog=dict(self.intent["catalog"], internal_only=False))
        resolved = self.info["LedgerCatalogFirebase"]
        missing = self.info.copy()
        del missing["LedgerCatalogFirebase"]
        cases = [missing, dict(self.info, CFBundleIdentifier=APP + ".preview"),
                 dict(self.info, LedgerCatalogFirebase="unresolved")]
        for field, placeholder in self.template.items():
            partial = resolved.copy()
            del partial[field]
            cases.append(dict(self.info, LedgerCatalogFirebase=partial))
            for value in ("", placeholder, 12345, "1:12345:ios:bbbb"):
                cases.append(dict(self.info, LedgerCatalogFirebase={**resolved, field: value}))
        for info in cases:
            with self.subTest(info=info), patch.object(nomac_candidate, "temporary_app_settings"), \
                 patch.object(nomac_candidate, "managed_settings", return_value={}), \
                 patch.object(nomac_candidate, "command", return_value=self.intent["sha"]), \
                 patch.object(catalog.subprocess, "run") as run, \
                 patch.object(testflight, "verify_archive_sdk"), \
                 patch.object(catalog.subprocess, "check_output", return_value=plistlib.dumps(SIGNED)) as signature:
                (self.app / "Info.plist").write_bytes(plistlib.dumps(info))
                (self.root / catalog.PREPARED).write_bytes(self.inputs)
                with self.assertRaises(ValueError):
                    nomac_candidate.archive(self.intent, self.scratch)
                self.assertFalse(any("-exportArchive" in call.args[0] for call in run.call_args_list))
                with self.assertRaises(ValueError):
                    nomac_candidate.verify_ipa(self.ipa(info), monday)
                signature.assert_not_called()

    def test_monday_checks_reexported_plist_and_signature_again_before_send(self):
        intent = dict(self.intent, week="2026-12-14", catalog=dict(self.intent["catalog"], internal_only=False))
        for config, signed in ((CONFIG, SIGNED), (dict(CONFIG, PROJECT_ID="other"), SIGNED),
                               (dict(CONFIG, GOOGLE_APP_ID=SETTINGS["LEDGER_FIREBASE_PREVIEW_APP_ID"]), SIGNED),
                               (dict(CONFIG, BUNDLE_ID=APP + ".preview"), SIGNED), (CONFIG, {})):
            ipa = self.ipa(self.info, config)
            with patch.object(catalog.subprocess, "check_output", return_value=plistlib.dumps(signed)):
                if config == CONFIG and signed == SIGNED:
                    nomac_candidate.verify_ipa(ipa, intent)
                else:
                    with self.assertRaises(ValueError):
                        nomac_candidate.verify_ipa(ipa, intent)
