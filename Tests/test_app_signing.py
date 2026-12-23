import copy
from pathlib import Path
import plistlib
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

from scripts.ci import app_signing


PROJECT = {
    "rootObject": "root",
    "objects": {
        "root": {"targets": ["app", "other"], "buildConfigurationList": "project-configs"},
        "app": {"name": "GameJournal", "isa": "PBXNativeTarget",
                "productType": "com.apple.product-type.application", "buildConfigurationList": "app-configs"},
        "other": {"name": "PostHog_PostHog", "buildConfigurationList": "package-configs"},
        "app-configs": {"buildConfigurations": ["app-debug", "app-release"]},
        "project-configs": {"buildConfigurations": ["project-release"]},
        "package-configs": {"buildConfigurations": ["package-release"]},
        "app-debug": {"name": "Debug", "buildSettings": {}},
        "app-release": {"name": "Release", "buildSettings": {
            "PROVISIONING_PROFILE_SPECIFIER[sdk=iphoneos*]": "Old profile",
            "CODE_SIGN_ENTITLEMENTS": "Existing.entitlements",
        }},
        "project-release": {"name": "Release", "buildSettings": {}},
        "package-release": {"name": "Release", "buildSettings": {}},
    },
}


class ScopedSigningTests(unittest.TestCase):
    def setUp(self):
        self.temp = TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.path = self.root / app_signing.PROJECT / "project.pbxproj"
        self.path.parent.mkdir()
        self.original = b"original OpenStep project\n"
        self.path.write_bytes(self.original)
        load = patch.object(app_signing.subprocess, "check_output", return_value=plistlib.dumps(PROJECT))
        load.start()
        self.addCleanup(load.stop)

    def test_distribution_excludes_debug_providers_and_direct_access(self):
        client = b"https://tabletopledger.com/api/board-games X-Firebase-AppCheck"
        app_signing.verify_catalog_binary(client)
        for forbidden in (b"https://api.luis.app/api/board-games", b"api.theboardgamedb.com",
                          b"FIRAppCheckDebugProviderFactory", b"GACAppCheckDebugProvider"):
            with self.subTest(forbidden=forbidden), self.assertRaises(ValueError):
                app_signing.verify_catalog_binary(client + forbidden)

    def test_scopes_archive_signing_to_app_release_and_keeps_entitlements(self):
        baseline = copy.deepcopy(PROJECT["objects"])
        values = app_signing.signing_values("TEAM", "PROFILE", "42")
        with app_signing.temporary_app_settings(self.root, "Release", values):
            contents = plistlib.loads(self.path.read_bytes())["objects"]
            release = contents.pop("app-release")["buildSettings"]
            baseline.pop("app-release")
            self.assertEqual(release, dict(values, CODE_SIGN_ENTITLEMENTS="Existing.entitlements"))
            self.assertEqual(contents, baseline)
        self.assertEqual(self.path.read_bytes(), self.original)

    def test_preview_keeps_identity_and_signing_off_command_line_and_restores_on_failure(self):
        def fail(arguments, **kwargs):
            self.assertFalse(any(arg.startswith(("PROVISIONING_", "CODE_SIGN_", "PRODUCT_BUNDLE_IDENTIFIER=")) for arg in arguments))
            current = plistlib.loads(self.path.read_bytes())["objects"]["app-release"]["buildSettings"]
            self.assertEqual(current["PRODUCT_BUNDLE_IDENTIFIER"], app_signing.PREVIEW_BUNDLE)
            self.assertEqual(current["PROVISIONING_PROFILE_SPECIFIER"], "PROFILE")
            self.assertEqual(current["CODE_SIGN_ENTITLEMENTS"], str(self.root / "Preview.entitlements"))
            raise RuntimeError("fixture failure")

        resource = self.root / "GoogleService-Info.plist"
        resource.write_bytes(plistlib.dumps({}))
        with patch.object(app_signing.subprocess, "check_output", return_value=plistlib.dumps(self.firebase_project())), \
             patch.object(app_signing.subprocess, "run", side_effect=fail), self.assertRaisesRegex(RuntimeError, "fixture failure"):
            app_signing.archive_preview(self.root, "TEAM", "PROFILE", "42", app_signing.PREVIEW_BUNDLE,
                                        "unused", "unused", self.root)
        self.assertEqual(self.path.read_bytes(), self.original)

    def firebase_project(self):
        fixture = copy.deepcopy(PROJECT)
        objects = fixture["objects"]
        objects["app"].update(packageProductDependencies=["firebase"], buildPhases=["resources"])
        objects["firebase"] = {"productName": "FirebaseAppCheck"}
        objects["resources"] = {"isa": "PBXResourcesBuildPhase", "files": ["asset", "config"]}
        objects["asset"] = {"fileRef": "icon"}
        objects["icon"] = {"path": "Assets.xcassets"}
        objects["config"] = {"fileRef": "plist"}
        objects["plist"] = {"path": "GoogleService-Info.plist", "sourceTree": "LEDGER_FIREBASE_APP_DIR"}
        return fixture

    def test_attested_archive_rejects_duplicate_or_misdirected_firebase_resources(self):
        resource = self.root / "GoogleService-Info.plist"
        resource.write_bytes(plistlib.dumps({}))
        project = self.firebase_project()
        objects = project["objects"]
        objects["extra"] = {"fileRef": "absolute"}
        objects["absolute"] = {"path": str(resource.resolve()), "sourceTree": "<absolute>"}
        for files in (["config", "config"], ["config", "extra"], ["extra"]):
            with self.subTest(files=files), self.assertRaisesRegex(ValueError, "single Firebase resource"):
                objects["resources"]["files"] = files
                app_signing.scoped_settings(project, "Release", {}, resource)

    def test_attested_preview_scopes_the_settings_and_resource_and_restores_the_project(self):
        fixture = self.firebase_project()
        objects = fixture["objects"]
        release = objects["app-release"]["buildSettings"]
        release["EXCLUDED_SOURCE_FILE_NAMES"] = "$(inherited) GoogleService-Info.plist"
        release["LEDGER_FIREBASE_APP_DIR[sdk=iphoneos*]"] = "STALE"
        release["INCLUDED_SOURCE_FILE_NAMES[sdk=iphoneos*]"] = "STALE"
        release["SWIFT_ACTIVE_COMPILATION_CONDITIONS[sdk=iphoneos*]"] = "STALE"
        release["CODE_SIGN_ENTITLEMENTS[sdk=iphoneos*]"] = "Old.entitlements"
        directory = self.root / "private"
        directory.mkdir()
        resource = directory / "GoogleService-Info.plist"
        resource.write_bytes(plistlib.dumps({}))

        def inspect(arguments, **kwargs):
            current = plistlib.loads(self.path.read_bytes())["objects"]
            settings = current["app-release"]["buildSettings"]
            self.assertEqual(settings["SWIFT_ACTIVE_COMPILATION_CONDITIONS"],
                             "$(inherited)")
            self.assertNotIn("SWIFT_ACTIVE_COMPILATION_CONDITIONS[sdk=iphoneos*]", settings)
            self.assertNotIn("CODE_SIGN_ENTITLEMENTS[sdk=iphoneos*]", settings)
            self.assertEqual(settings["ICLOUD_CONTAINER_IDENTIFIER"], "iCloud.app.luis.GameJournal.preview")
            self.assertEqual(settings["CODE_SIGN_ENTITLEMENTS"], str(directory / "Preview.entitlements"))
            self.assertEqual(settings["INFOPLIST_FILE"], str(directory / "PreviewInfo.plist"))
            self.assertEqual(settings["PROVISIONING_PROFILE_SPECIFIER"], "PROFILE")
            for name in ("app-debug", "package-release", "project-release"):
                self.assertEqual(current[name], objects[name])
            self.assertEqual(current["resources"], objects["resources"])
            self.assertNotIn("LEDGER_FIREBASE_APP_DIR[sdk=iphoneos*]", settings)
            self.assertNotIn("INCLUDED_SOURCE_FILE_NAMES[sdk=iphoneos*]", settings)
            self.assertEqual(settings["INCLUDED_SOURCE_FILE_NAMES"], "$(inherited) GoogleService-Info.plist")
            reference = current[current["config"]["fileRef"]]
            self.assertEqual(Path(settings[reference["sourceTree"]]) / reference["path"], resource.resolve())
            self.assertIn(app_signing.DISTRIBUTION_EXCLUSIONS, arguments)
            self.assertFalse(any("SWIFT_ACTIVE_COMPILATION_CONDITIONS" in arg for arg in arguments))

        with patch.object(app_signing.subprocess, "check_output", return_value=plistlib.dumps(fixture)), \
             patch.object(app_signing.subprocess, "run", side_effect=inspect) as build:
            app_signing.archive_preview(self.root, "TEAM", "PROFILE", "42", "app.luis.GameJournal.preview",
                                        "unused", "unused", directory)
            build.assert_called_once()
        self.assertEqual(self.path.read_bytes(), self.original)

    def test_rejects_non_preview_bundle_or_incomplete_catalog_source(self):
        def archive(bundle):
            app_signing.archive_preview(self.root, "TEAM", "PROFILE", "42", bundle, "unused", "unused", self.root)

        fixture = self.firebase_project()
        objects = fixture["objects"]
        objects["resources"]["files"].remove("config")
        with patch.object(app_signing.subprocess, "run") as build:
            with self.assertRaisesRegex(ValueError, "dedicated Preview bundle"):
                archive("app.luis.GameJournal")
            with self.assertRaisesRegex(ValueError, "Missing protected"):
                archive(app_signing.PREVIEW_BUNDLE)
            (self.root / "GoogleService-Info.plist").write_bytes(plistlib.dumps({}))
            with patch.object(app_signing.subprocess, "check_output", return_value=plistlib.dumps(fixture)):
                with self.assertRaisesRegex(ValueError, "Firebase resource"):
                    archive(app_signing.PREVIEW_BUNDLE)
            objects["app"]["packageProductDependencies"] = []
            objects["resources"]["files"].append("config")
            with patch.object(app_signing.subprocess, "check_output", return_value=plistlib.dumps(fixture)):
                with self.assertRaisesRegex(ValueError, "App Check"):
                    archive(app_signing.PREVIEW_BUNDLE)
            build.assert_not_called()
        self.assertEqual(self.path.read_bytes(), self.original)

    def test_refuses_a_symlinked_project_file(self):
        outside = self.root / "not-a-project"
        outside.write_bytes(b"never change")
        self.path.unlink()
        self.path.symlink_to(outside)
        with self.assertRaisesRegex(ValueError, "checkout-local"):
            with app_signing.temporary_app_settings(self.root, "Release", {}):
                self.fail("must not attempt to sign")
        self.assertEqual(outside.read_bytes(), b"never change")
