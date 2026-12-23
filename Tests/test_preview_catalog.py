import base64
from pathlib import Path
import plistlib
from tempfile import TemporaryDirectory
import unittest

from scripts.ci import preview_catalog as catalog


PROJECT = "fixture-ledger"
APP_ID = "1:123456789:ios:ab12cd34"
FIREBASE = {
    "BUNDLE_ID": catalog.BUNDLE,
    "PROJECT_ID": PROJECT,
    "GOOGLE_APP_ID": APP_ID,
    "GCM_SENDER_ID": "123456789",
    "API_KEY": "AIza" + "x" * 35,
    "PLIST_VERSION": "1",
}
PINS = {
    "ProjectID": PROJECT,
    "ProjectNumber": FIREBASE["GCM_SENDER_ID"],
    "PreviewAppID": APP_ID,
    "ProductionAppID": "1:123456789:ios:f00d",
}
ICLOUD_SERVICES = "com.apple.developer.icloud-services"
SIGNED = {
    "application-identifier": "TEAM." + catalog.BUNDLE,
    "com.apple.developer.team-identifier": "TEAM",
    "com.apple.developer.icloud-container-identifiers": [catalog.CLOUD],
    ICLOUD_SERVICES: ["CloudKit"],
    "get-task-allow": False,
    "beta-reports-active": True,
    catalog.ATTEST: "production",
}


def encode(config):
    return base64.b64encode(plistlib.dumps(config)).decode()


ENV = {
    "PREVIEW_GOOGLE_SERVICE_INFO_BASE64": encode(FIREBASE),
    "LEDGER_FIREBASE_PROJECT_ID": PROJECT,
    "LEDGER_FIREBASE_PROJECT_NUMBER": PINS["ProjectNumber"],
    "LEDGER_FIREBASE_PREVIEW_APP_ID": APP_ID,
    "LEDGER_FIREBASE_PRODUCTION_APP_ID": PINS["ProductionAppID"],
}


class PreviewCatalogTests(unittest.TestCase):
    def test_exact_registration_and_client_options_only(self):
        config = catalog.firebase_config(dict(FIREBASE, unexpected="discard"), PINS)
        self.assertEqual(config, FIREBASE)
        for changes in (
            {"BUNDLE_ID": "app.luis.GameJournal"}, {"GCM_SENDER_ID": "123"},
            {"GOOGLE_APP_ID": "1:123456789:ios:ff"}, {"PROJECT_ID": "other-project"},
            {"API_KEY": ""}, {"API_KEY": ["invalid"]},
        ):
            with self.subTest(fields=list(changes)), self.assertRaises(ValueError):
                catalog.firebase_config(dict(FIREBASE, **changes), PINS)

    def test_preparation_requires_all_protected_inputs_and_distinct_registrations(self):
        root = Path(__file__).resolve().parents[1]
        invalid = [{k: v for k, v in ENV.items() if k != missing} for missing in ENV]
        for name, value in (
            ("PREVIEW_GOOGLE_SERVICE_INFO_BASE64", "!!"),
            ("PREVIEW_GOOGLE_SERVICE_INFO_BASE64", encode([])),
            ("LEDGER_FIREBASE_PROJECT_ID", ""),
            ("LEDGER_FIREBASE_PROJECT_NUMBER", "123"),
            ("LEDGER_FIREBASE_PREVIEW_APP_ID", "1:123456789:web:ff"),
            ("LEDGER_FIREBASE_PRODUCTION_APP_ID", APP_ID),
            ("LEDGER_FIREBASE_PRODUCTION_APP_ID", "1:987654321:ios:ff"),
            ("LEDGER_FIREBASE_PRODUCTION_APP_ID", "$(UNRESOLVED)"),
        ):
            invalid.append({**ENV, name: value})
        with TemporaryDirectory() as temp:
            directory = Path(temp) / "private"
            for index, env in enumerate(invalid):
                with self.subTest(case=index), self.assertRaises(ValueError) as error:
                    catalog.prepare(directory, root, env)
                self.assertFalse(directory.exists())
                self.assertNotIn(FIREBASE["API_KEY"], str(error.exception))

    def test_client_bindings_resolve_and_production_id_alone_changes_fingerprint(self):
        root = Path(__file__).resolve().parents[1]
        source = plistlib.loads((root / "GameJournal/Info.plist").read_bytes())
        self.assertEqual(source["LedgerCatalogFirebase"],
                         {key: f"$({name})" for key, name in catalog.FIREBASE_SETTINGS.items()})
        with TemporaryDirectory() as temp:
            first, second = Path(temp) / "first", Path(temp) / "second"
            sha = catalog.prepare(first, root, ENV)
            info = plistlib.loads((first / "PreviewInfo.plist").read_bytes())
            self.assertEqual(info["LedgerCatalogFirebase"], PINS)
            self.assertIs(info["FirebaseAppCheckTokenAutoRefreshEnabled"], False)
            self.assertIs(info["FirebaseDataCollectionDefaultEnabled"], False)
            self.assertNotIn(FIREBASE["API_KEY"], str(info))
            other = dict(ENV, LEDGER_FIREBASE_PRODUCTION_APP_ID="1:123456789:ios:ffff")
            self.assertNotEqual(sha, catalog.prepare(second, root, other))
            self.assertEqual((first / catalog.CONFIG).read_bytes(), (second / catalog.CONFIG).read_bytes())

    def test_distribution_profile_and_signed_app_reject_identity_or_capability_drift(self):
        catalog.verify_profile({"Entitlements": SIGNED}, "TEAM")
        allowed = {**SIGNED, catalog.ATTEST: ["production"]}
        catalog.verify_profile({"Entitlements": allowed}, "TEAM")
        with self.assertRaises(ValueError):
            catalog.verify_entitlements(allowed, "TEAM", profile=False)
        for change in ({"ProvisionedDevices": ["fixture"]}, {"ProvisionsAllDevices": True},
                       {"Entitlements": dict(SIGNED, **{"beta-reports-active": False})}):
            with self.assertRaises(ValueError):
                catalog.verify_profile({"Entitlements": SIGNED, **change}, "TEAM")
        for key, wrong in (
            ("application-identifier", "TEAM.app.luis.GameJournal"),
            ("com.apple.developer.team-identifier", "OTHER"),
            ("get-task-allow", True), (catalog.ATTEST, "development"),
            ("com.apple.developer.icloud-container-identifiers", [catalog.CLOUD, "iCloud.app.luis.GameJournal"]),
            (ICLOUD_SERVICES, ["CloudDocuments"]),
        ):
            for profile in (True, False):
                with self.subTest(key=key, profile=profile), self.assertRaises(ValueError):
                    catalog.verify_entitlements({**SIGNED, key: wrong}, "TEAM", profile=profile)
        missing = SIGNED.copy()
        del missing[catalog.ATTEST]
        with self.assertRaises(ValueError):
            catalog.verify_profile({"Entitlements": missing}, "TEAM")

    def test_profile_allows_icloud_service_wildcards_only_with_the_preview_container(self):
        for services in ("*", ["*"]):
            with self.subTest(services=services):
                allowed = {**SIGNED, ICLOUD_SERVICES: services, catalog.ATTEST: ["production"]}
                catalog.verify_profile({"Entitlements": allowed}, "TEAM")

        missing = SIGNED.copy()
        del missing[ICLOUD_SERVICES]
        for invalid in (
            missing,
            {**SIGNED, ICLOUD_SERVICES: "CloudKit"},
            {**SIGNED, ICLOUD_SERVICES: "CloudDocuments"},
            {**SIGNED, ICLOUD_SERVICES: "* "},
            {**SIGNED, ICLOUD_SERVICES: "*",
             "com.apple.developer.icloud-container-identifiers": ["iCloud.app.luis.GameJournal"]},
        ):
            with self.subTest(entitlements=invalid), self.assertRaisesRegex(ValueError, "CloudKit"):
                catalog.verify_profile({"Entitlements": invalid}, "TEAM")

    def test_temporary_inputs_and_archived_configuration(self):
        with TemporaryDirectory() as temp:
            source = Path(temp)
            app = source / "GameJournal"
            app.mkdir()
            original = {"JournalCloudContainer": "$(ICLOUD_CONTAINER_IDENTIFIER)", "Existing": "value"}
            capabilities = {ICLOUD_SERVICES: ["CloudKit"]}
            (app / "Info.plist").write_bytes(plistlib.dumps(original))
            (app / "GameJournal.entitlements").write_bytes(plistlib.dumps(capabilities))
            directory = source / "private"
            sha = catalog.prepare(directory, source, ENV)
            self.assertEqual(plistlib.loads((app / "Info.plist").read_bytes()), original)
            self.assertEqual(plistlib.loads((app / "GameJournal.entitlements").read_bytes()), capabilities)
            self.assertEqual(plistlib.loads((directory / "Preview.entitlements").read_bytes()),
                             {**capabilities, catalog.ATTEST: "production"})
            info = plistlib.loads((directory / "PreviewInfo.plist").read_bytes())
            self.assertEqual(info["Existing"], "value")
            self.assertEqual(info["LedgerCatalogFirebase"], PINS)
            self.assertEqual(info["LedgerPreviewCatalogSHA256"], sha)

            # Simulate Xcode expansion and conversion to a binary plist.
            product = source / "GameJournal.app"
            product.mkdir()
            self.assertEqual(info["LedgerPreviewCatalogConditions"], "$(SWIFT_ACTIVE_COMPILATION_CONDITIONS)")
            info.update(CFBundleExecutable="GameJournal", CFBundleIdentifier=catalog.BUNDLE, JournalCloudContainer=catalog.CLOUD,
                        CFBundleDisplayName="Ledger Preview", LedgerPreviewCatalogConditions="")
            (product / "GameJournal").write_bytes(b"https://tabletopledger.com/api/board-games X-Firebase-AppCheck")
            resource = product / catalog.CONFIG
            config = plistlib.loads((directory / catalog.CONFIG).read_bytes())
            resource.write_bytes(plistlib.dumps(config, fmt=plistlib.FMT_BINARY))
            for change in ({"CFBundleIdentifier": "app.luis.GameJournal"},
                           {"JournalCloudContainer": "iCloud.app.luis.GameJournal"},
                           {"LedgerPreviewCatalogConditions": "DEBUG"},
                           {"LedgerPreviewCatalogConditions": "$(UNRESOLVED)"},
                           {"LedgerPreviewCatalogConditions": "LEDGER_LOCAL_CATALOG_DEBUG"},
                           {"LedgerPreviewCatalogConditions": 1}, {"LedgerPreviewCatalogSHA256": "0" * 64}):
                (product / "Info.plist").write_bytes(plistlib.dumps({**info, **change}))
                with self.assertRaises(ValueError):
                    catalog.verify_archive(product, SIGNED, "TEAM", sha)
            (product / "Info.plist").write_bytes(plistlib.dumps(info))
            catalog.verify_archive(product, SIGNED, "TEAM", sha)
            for services in ("*", ["*"], "CloudKit"):
                with self.subTest(services=services), self.assertRaisesRegex(ValueError, "CloudKit"):
                    catalog.verify_archive(product, {**SIGNED, ICLOUD_SERVICES: services}, "TEAM", sha)
            changed = dict(FIREBASE, API_KEY="AIza" + "y" * 35)
            self.assertNotEqual(sha, catalog.digest(changed, PINS))
            resource.write_bytes(plistlib.dumps(changed))
            with self.assertRaises(ValueError):
                catalog.verify_archive(product, SIGNED, "TEAM", sha)
            resource.unlink()
            with self.assertRaises(ValueError):
                catalog.verify_archive(product, SIGNED, "TEAM", sha)

    def test_archive_requires_the_exact_resolved_client_dictionary_and_preview_resource(self):
        root = Path(__file__).resolve().parents[1]
        with TemporaryDirectory() as temp:
            app = Path(temp) / "GameJournal.app"
            sha = catalog.prepare(app, root, ENV)
            info = plistlib.loads((app / "PreviewInfo.plist").read_bytes())
            info.update(CFBundleExecutable="GameJournal", CFBundleIdentifier=catalog.BUNDLE, JournalCloudContainer=catalog.CLOUD,
                        CFBundleDisplayName="Ledger Preview", LedgerPreviewCatalogConditions="")
            (app / "GameJournal").write_bytes(b"https://tabletopledger.com/api/board-games X-Firebase-AppCheck")
            del info["LedgerCatalogFirebase"]
            cases = [info, dict(info, LedgerCatalogFirebase="unresolved")]
            for field in PINS:
                partial = PINS.copy()
                del partial[field]
                cases.append(dict(info, LedgerCatalogFirebase=partial))
                for bad in ("", "$(UNRESOLVED)", 123):
                    cases.append(dict(info, LedgerCatalogFirebase={**PINS, field: bad}))
            for change in ({"ProjectID": "other-project"}, {"ProjectNumber": "987654321"},
                           {"PreviewAppID": "1:123456789:ios:ff"}, {"ProductionAppID": APP_ID},
                           {"ProductionAppID": "1:123456789:ios:ff"}, {"extra": "unexpected"}):
                cases.append(dict(info, LedgerCatalogFirebase={**PINS, **change}))
            for index, invalid in enumerate(cases):
                with self.subTest(case=index), self.assertRaises(ValueError):
                    (app / "Info.plist").write_bytes(plistlib.dumps(invalid))
                    catalog.verify_archive(app, SIGNED, "TEAM", sha)

            (app / "Info.plist").write_bytes(plistlib.dumps(dict(info, LedgerCatalogFirebase=PINS)))
            catalog.verify_archive(app, SIGNED, "TEAM", sha)
            production = dict(FIREBASE, BUNDLE_ID="app.luis.GameJournal", GOOGLE_APP_ID=PINS["ProductionAppID"])
            (app / catalog.CONFIG).write_bytes(plistlib.dumps(production))
            with self.assertRaises(ValueError):
                catalog.verify_archive(app, SIGNED, "TEAM", sha)
