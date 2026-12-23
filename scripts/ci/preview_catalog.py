"""Prepare and verify the authenticated catalog for the protected iPhone Preview job."""

import base64
import hashlib
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys


if __package__:
    from .app_signing import verify_catalog_binary
else:
    from app_signing import verify_catalog_binary


BUNDLE = "app.luis.GameJournal.preview"
CLOUD = "iCloud." + BUNDLE
ATTEST = "com.apple.developer.devicecheck.appattest-environment"
CONFIG = "GoogleService-Info.plist"
FIREBASE_SETTINGS = {
    "ProjectID": "LEDGER_FIREBASE_PROJECT_ID",
    "ProjectNumber": "LEDGER_FIREBASE_PROJECT_NUMBER",
    "PreviewAppID": "LEDGER_FIREBASE_PREVIEW_APP_ID",
    "ProductionAppID": "LEDGER_FIREBASE_PRODUCTION_APP_ID",
}


def read_plist(data):
    try:
        value = plistlib.loads(data)
    except Exception:
        # Parser diagnostics can include input, including the Firebase client key.
        raise ValueError("Invalid Preview property list.") from None
    if not isinstance(value, dict):
        raise ValueError("Expected a Preview property list dictionary.")
    return value


def firebase_config(config, pins):
    if (not isinstance(pins, dict) or pins.keys() != FIREBASE_SETTINGS.keys()
            or not all(isinstance(value, str) for value in pins.values())):
        raise ValueError("Require all four LedgerCatalogFirebase strings.")
    number = pins["ProjectNumber"]
    if (not re.fullmatch(r"[a-z][a-z0-9-]{4,28}[a-z0-9]", pins["ProjectID"])
            or not re.fullmatch(r"[1-9][0-9]*", number)
            or pins["PreviewAppID"] == pins["ProductionAppID"]
            or not all(re.fullmatch(rf"1:{number}:ios:[a-f0-9]+", pins[field])
                       for field in ("PreviewAppID", "ProductionAppID"))):
        raise ValueError("Require a shared Firebase project and distinct Preview and production iOS registrations.")
    expected = {
        "BUNDLE_ID": BUNDLE,
        "PROJECT_ID": pins["ProjectID"],
        "GOOGLE_APP_ID": pins["PreviewAppID"],
        "GCM_SENDER_ID": number,
    }
    if any(config.get(key) != value for key, value in expected.items()):
        raise ValueError("Firebase configuration must match the exact Preview app and project.")
    key = config.get("API_KEY")
    if not isinstance(key, str) or not re.fullmatch(r"AIza[A-Za-z0-9_-]{35}", key):
        raise ValueError("Missing or invalid Firebase client API key.")
    # Package only the Firebase client options used for App Check. Never copy
    # arbitrary extra plist fields (e.g. provider credentials or debug settings).
    return dict(expected, API_KEY=key, PLIST_VERSION="1")


def digest(config, pins):
    # Bind both registrations, even though only the Preview one is in Google's plist.
    # Xcode may convert the resource from XML to binary.
    inputs = {"LedgerCatalogFirebase": pins, CONFIG: config}
    return hashlib.sha256(plistlib.dumps(inputs, sort_keys=True)).hexdigest()


def prepare(directory, source, env):
    pins = {field: env.get(name, "") for field, name in FIREBASE_SETTINGS.items()}
    try:
        raw = base64.b64decode(env.get("PREVIEW_GOOGLE_SERVICE_INFO_BASE64", "").strip(), validate=True)
    except ValueError:
        raise ValueError("Invalid base64 for the Preview Firebase configuration.") from None
    config = firebase_config(read_plist(raw), pins)
    app = source / "GameJournal"
    info_path = app / "Info.plist"
    entitlements_path = app / "GameJournal.entitlements"
    if any(path.is_symlink() for path in (source, app, info_path, entitlements_path)):
        raise ValueError("Use regular app inputs from the reviewed checkout.")
    info = read_plist(info_path.read_bytes())
    entitlements = read_plist(entitlements_path.read_bytes())
    entitlements[ATTEST] = "production"
    sha = digest(config, pins)
    info["LedgerCatalogFirebase"] = pins
    info["LedgerPreviewCatalogConditions"] = "$(SWIFT_ACTIVE_COMPILATION_CONDITIONS)"
    info["LedgerPreviewCatalogSHA256"] = sha
    directory.mkdir(mode=0o700)
    (directory / CONFIG).write_bytes(plistlib.dumps(config))
    (directory / "Preview.entitlements").write_bytes(plistlib.dumps(entitlements))
    (directory / "PreviewInfo.plist").write_bytes(plistlib.dumps(info))
    return sha


def verify_entitlements(values, team, *, profile):
    if (not team or values.get("application-identifier") != f"{team}.{BUNDLE}"
            or values.get("com.apple.developer.team-identifier") != team
            or values.get("get-task-allow", False) is not False):
        raise ValueError("Expected the Preview distribution identity and team.")
    environment = values.get(ATTEST)
    # A profile can list allowed values. The signed app must select production.
    if profile and isinstance(environment, list):
        environment = "production" if "production" in environment else None
    if environment != "production":
        raise ValueError("Preview needs production App Attest authorization and signing.")
    containers = values.get("com.apple.developer.icloud-container-identifiers")
    services = values.get("com.apple.developer.icloud-services")
    # Apple can encode a profile's wildcard as a scalar instead of a list.
    if profile and services == "*":
        services = ["*"]
    if (containers != [CLOUD] or not isinstance(services, list)
            or not ("CloudKit" in services or (profile and "*" in services))):
        raise ValueError("Expected the dedicated Preview CloudKit container and service.")


def verify_profile(profile, team):
    entitlements = profile.get("Entitlements")
    if (profile.get("ProvisionedDevices") or profile.get("ProvisionsAllDevices")
            or not isinstance(entitlements, dict) or entitlements.get("beta-reports-active") is not True):
        raise ValueError("Use an App Store Connect Preview profile for TestFlight.")
    verify_entitlements(entitlements, team, profile=True)


def verify_archive(app, signed, team, expected_digest):
    verify_entitlements(signed, team, profile=False)
    info = read_plist((app / "Info.plist").read_bytes())
    conditions = info.get("LedgerPreviewCatalogConditions")
    flags = set(conditions.split()) if isinstance(conditions, str) else set()
    if not isinstance(conditions, str) or "$" in conditions or flags.intersection({"DEBUG", "LEDGER_LOCAL_CATALOG_DEBUG"}):
        raise ValueError("Expected a non-debug Preview Release build.")
    if (info.get("CFBundleIdentifier") != BUNDLE or info.get("JournalCloudContainer") != CLOUD
            or info.get("CFBundleDisplayName") != "Ledger Preview"
            or info.get("LedgerPreviewCatalogSHA256") != expected_digest):
        raise ValueError("Archived Preview identity, container or catalog settings do not match.")
    if info.get("CFBundleExecutable") != "GameJournal":
        raise ValueError("Unexpected Preview executable.")
    verify_catalog_binary((app / "GameJournal").read_bytes())
    resource = app / CONFIG
    if not resource.is_file() or resource.is_symlink() or list(app.rglob(CONFIG)) != [resource]:
        raise ValueError("Require exactly one bundled Preview GoogleService-Info.plist.")
    pins = info.get("LedgerCatalogFirebase")
    config = read_plist(resource.read_bytes())
    if firebase_config(config, pins) != config or digest(config, pins) != expected_digest:
        raise ValueError("Archived Firebase configuration does not match the protected Preview input.")


def main():
    operation = sys.argv[1]
    if operation == "prepare":
        directory = Path(os.environ["RUNNER_TEMP"]) / "tabletop-ledger-preview-catalog"
        sha = prepare(directory, Path("preview-source"), os.environ)
        with open(os.environ["GITHUB_OUTPUT"], "a") as output:
            print(f"sha256={sha}", file=output)
    elif operation == "profile":
        verify_profile(read_plist(Path(sys.argv[2]).read_bytes()), os.environ["PREVIEW_TEAM_ID"])
    elif operation == "verify":
        app = Path(sys.argv[2])
        signed = subprocess.check_output(
            ["codesign", "--display", "--entitlements", "-", "--xml", str(app)], stderr=subprocess.PIPE
        )
        verify_archive(app, read_plist(signed), os.environ["PREVIEW_TEAM_ID"], os.environ["PREVIEW_CATALOG_SHA256"])
    else:
        raise ValueError("Expected prepare, profile or verify.")


if __name__ == "__main__":
    try:
        main()
    except ValueError as error:
        sys.exit(f"Preview catalog: {error}")
    except (OSError, KeyError, TypeError, subprocess.CalledProcessError):
        sys.exit("Preview catalog: missing configuration, profile or signed app data.")
