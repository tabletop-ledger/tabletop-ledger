"""Apply trusted archive overrides to the app only, not SwiftPM targets."""

from contextlib import contextmanager
import os
from pathlib import Path
import plistlib
import stat
import subprocess
import sys
import tempfile


PROJECT = "GameJournal.xcodeproj"
TARGET = "GameJournal"
APP_TYPE = "com.apple.product-type.application"
PREVIEW_BUNDLE = "app.luis.GameJournal.preview"
FIREBASE_PLIST = "GoogleService-Info.plist"
CATALOG_ENDPOINT = "https://tabletopledger.com/api/board-games"

# Firebase's default factory registers itself at load time and selects the
# debug provider on Simulator. Distributed builds set their own factory.
DISTRIBUTION_EXCLUSIONS = (
    "EXCLUDED_SOURCE_FILE_NAMES=$(inherited) FIRDefaultProviderFactory.m "
    "FIRAppCheckDebugProvider*.m GACAppCheckDebugProvider*.m AppCheckCoreDebugProvider*.swift"
)


def verify_catalog_binary(binary):
    if (CATALOG_ENDPOINT.encode() not in binary or b"X-Firebase-AppCheck" not in binary
            or b"https://api.luis.app/api/board-games" in binary
            or b"api.theboardgamedb.com" in binary or b"AppCheckDebugProvider" in binary):
        raise ValueError("Require the authenticated catalog client without direct or debug providers.")


def scoped_settings(project, configuration, values, resource=None):
    objects = project["objects"]
    root = objects[project["rootObject"]]
    targets = [objects[key] for key in root["targets"] if objects[key]["name"] == TARGET]
    if len(targets) != 1 or targets[0].get("isa") != "PBXNativeTarget" or targets[0].get("productType") != APP_TYPE:
        raise ValueError(f"Expected one native {TARGET} application target.")
    settings_list = objects[targets[0]["buildConfigurationList"]]
    configs = [objects[key] for key in settings_list["buildConfigurations"] if objects[key]["name"] == configuration]
    if len(configs) != 1:
        raise ValueError(f"Expected one {configuration} build configuration on {TARGET}.")
    settings = configs[0]["buildSettings"]
    if resource is not None:
        if resource.name != FIREBASE_PLIST or not resource.is_file() or resource.is_symlink():
            raise ValueError("Missing protected Firebase configuration.")
        require_firebase_client(objects, targets[0])
        # The app excludes this filename by default. Opt its existing resource
        # back in only for this archive, before Xcode copies and signs the app.
        values = dict(values, LEDGER_FIREBASE_APP_DIR=str(resource.parent.resolve()),
                      INCLUDED_SOURCE_FILE_NAMES=f"$(inherited) {FIREBASE_PLIST}")

    # Prevent an SDK-qualified app setting from overriding the scoped values.
    for name in list(settings):
        if name.split("[", 1)[0] in {*values, "PROVISIONING_PROFILE"}:
            del settings[name]
    settings.update(values)


def require_firebase_client(objects, target):
    """Attested archives must enable the existing Firebase resource exactly once."""
    products = {objects[key].get("productName") for key in target.get("packageProductDependencies", [])}
    if "FirebaseAppCheck" not in products:
        raise ValueError("The app must include the authenticated Firebase App Check catalog client.")
    phases = [objects[key] for key in target["buildPhases"] if objects[key]["isa"] == "PBXResourcesBuildPhase"]
    if len(phases) != 1:
        raise ValueError("Expected one Copy Bundle Resources phase on the app.")
    files = [objects[key] for key in phases[0]["files"]]
    refs = [objects[file["fileRef"]] for file in files if "fileRef" in file]
    sources = [(ref["path"], ref.get("sourceTree")) for ref in refs if Path(ref.get("path", "")).name == FIREBASE_PLIST]
    if sources != [(FIREBASE_PLIST, "LEDGER_FIREBASE_APP_DIR")]:
        raise ValueError("Expected the client's single Firebase resource in Copy Bundle Resources.")


def signing_values(team, profile, build):
    return {
        "DEVELOPMENT_TEAM": team,
        "CODE_SIGN_STYLE": "Manual",
        "CODE_SIGN_IDENTITY": "Apple Distribution",
        "PROVISIONING_PROFILE_SPECIFIER": profile,
        "CURRENT_PROJECT_VERSION": build,
    }


def replace_project(path, data, mode):
    with tempfile.NamedTemporaryFile(dir=path.parent, prefix=".signing-", delete=False) as file:
        try:
            file.write(data)
            file.flush()
            os.chmod(file.name, mode)
            os.replace(file.name, path)
        finally:
            Path(file.name).unlink(missing_ok=True)


@contextmanager
def temporary_app_settings(source, configuration, values, *, resource=None):
    """Only use the CI checkout, and restore the exact project on exit."""
    directory = Path(source) / PROJECT
    path = directory / "project.pbxproj"
    if directory.is_symlink() or path.is_symlink() or not path.is_file():
        raise ValueError("The archive must use a regular, checkout-local Xcode project.")
    original = path.read_bytes()
    mode = stat.S_IMODE(path.stat().st_mode)
    xml = subprocess.check_output(["plutil", "-convert", "xml1", "-o", "-", "--", "-"], input=original)
    project = plistlib.loads(xml)
    scoped_settings(project, configuration, values, resource)
    replace_project(path, plistlib.dumps(project, sort_keys=False), mode)
    try:
        yield
    finally:
        replace_project(path, original, mode)


def archive_preview(source, team, profile, build, bundle, archive, derived, catalog_dir):
    settings = dict(signing_values(team, profile, build), PRODUCT_BUNDLE_IDENTIFIER=bundle,
                    INFOPLIST_KEY_CFBundleDisplayName="Ledger Preview")
    catalog = Path(catalog_dir)
    if bundle != PREVIEW_BUNDLE:
        raise ValueError("The authenticated Preview catalog requires the dedicated Preview bundle.")
    resource = catalog / FIREBASE_PLIST
    settings.update(
        SWIFT_ACTIVE_COMPILATION_CONDITIONS="$(inherited)",
        CODE_SIGN_ENTITLEMENTS=str(catalog / "Preview.entitlements"),
        ICLOUD_CONTAINER_IDENTIFIER="iCloud." + bundle,
        INFOPLIST_FILE=str(catalog / "PreviewInfo.plist"),
    )
    with temporary_app_settings(source, "Release", settings, resource=resource):
        subprocess.run([
            "xcodebuild", "-quiet", "-project", str(Path(source) / PROJECT), "-scheme", TARGET,
            "-sdk", "iphoneos", "-destination", "generic/platform=iOS", "-configuration", "Release",
            "-derivedDataPath", derived, "-archivePath", archive, "-disableAutomaticPackageResolution", DISTRIBUTION_EXCLUSIONS, "archive",
        ], check=True)


if __name__ == "__main__":
    archive_preview(*sys.argv[1:])
