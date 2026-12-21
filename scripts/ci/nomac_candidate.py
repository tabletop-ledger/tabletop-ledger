"""Managed production archive and receipt steps for TestFlight and Monday. Neither needs the App Store API key."""

import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile
import zipfile

import production_catalog as catalog
import posthog_symbols
from app_signing import temporary_app_settings
from testflight import (INTENT, output, report, require_delivery_runner, run_archive_command,
                        validate_candidate, validate_daily, verify_app, verify_archive)
from testflight_inputs import APP, SCHEME, archive_arguments, command


def managed_settings(intent, team):
    # Resolve NoMac's xcconfig for the application. Applying it globally to the
    # archive can force the app provisioning profile onto SwiftPM resource bundles.
    settings = json.loads(command("xcodebuild", *archive_arguments(intent["configuration"]),
                                  "-xcconfig", os.environ["NOMAC_XCCONFIG"], "-showBuildSettings", "-json"))
    app, = [row["buildSettings"] for row in settings if row["target"] == SCHEME]
    if (app["PRODUCT_BUNDLE_IDENTIFIER"] != APP or app["MARKETING_VERSION"] != intent["version"]
            or app["DEVELOPMENT_TEAM"] != team):
        raise ValueError("NoMac signing settings do not match the production team, bundle and reserved version.")
    signing = {key: app[key] for key in ("DEVELOPMENT_TEAM", "CODE_SIGN_IDENTITY", "CODE_SIGN_STYLE",
                                         "PROVISIONING_PROFILE_SPECIFIER", "PROVISIONING_PROFILE") if app.get(key)}
    # NoMac's suggested number is independent of our shared production sequence.
    return dict(signing, CURRENT_PROJECT_VERSION=intent["build"])


def export_options(team, intent):
    options = plistlib.loads(Path(os.environ["NOMAC_EXPORT_OPTIONS"]).read_bytes())
    if (options.get("method") not in ("app-store-connect", "app-store") or options.get("teamID", team) != team
            or set(options.get("provisioningProfiles", {})) - {APP}):
        raise ValueError("Require NoMac App Store export options for the production team and bundle only.")
    # The pinned sender accepts an IPA, not export settings. Xcode alone
    # controls the audience, even if the managed template defaults to regular.
    return dict(options, teamID=team, destination="export", manageAppVersionAndBuildNumber=False,
                iCloudContainerEnvironment="Production", testFlightInternalTestingOnly=catalog.internal_only(intent))


def verify_export_audience(export, intent):
    # Read Xcode's output beside the IPA, never our input plist. Do not hand
    # off an internal build if the exporter omitted or ignored the restriction.
    internal = catalog.internal_only(intent)
    record = export / "ExportOptions.plist"
    if not record.exists() and not internal:
        return
    if record.is_file() and not record.is_symlink():
        options = plistlib.loads(record.read_bytes())
        if (options.get("method") in ("app-store-connect", "app-store")
                and options.get("destination", "export") == "export"
                and options.get("testFlightInternalTestingOnly", False) is internal):
            return
    raise ValueError("Xcode did not confirm the planned TestFlight Internal Only option in the local export. "
                     "Do not upload this IPA. Check the NoMac Xcode version and export options.")


def verify_ipa(ipa, intent):
    with zipfile.ZipFile(ipa) as bundle:
        names = bundle.namelist()
        apps = [name for name in names if re.fullmatch(r"Payload/[^/]+\.app/Info\.plist", name)]
        if len(apps) != 1:
            raise ValueError("Expected one application in the exported production IPA.")
        info = plistlib.loads(bundle.read(apps[0]))
        verify_app(info, intent)
        # Export can re-sign the app. Check the actual executable for both
        # audiences, and count every plist before reading the sole allowed one.
        root = Path(apps[0]).parent
        configs = [name for name in names if Path(name).name == catalog.PLIST]
        if configs != ([str(root / catalog.PLIST)] if intent.get("catalog") else []):
            raise ValueError("Unexpected or missing Firebase configuration in the exported IPA.")
        executable = str(root / SCHEME)
        if names.count(executable) != 1:
            raise ValueError("Expected exactly one exported production executable.")
        with tempfile.TemporaryDirectory() as directory:
            app = Path(directory)
            for name in [executable, *configs]:
                (app / Path(name).name).write_bytes(bundle.read(name))
            catalog.verify_catalog(app, info, intent, exported=True)


def archive(intent, scratch):
    if command("git", "rev-parse", "HEAD") != intent["sha"]:
        raise ValueError("The checkout does not match the reserved production archive commit.")
    team = os.environ["APPLE_TEAM_ID"]
    if not team or os.environ.get("NOMAC_TEAM_ID") != team:
        raise ValueError("Check the NoMac production team against APPLE_TEAM_ID before signing.")
    if not os.environ.get("NOMAC_XCCONFIG") or not os.environ.get("NOMAC_EXPORT_OPTIONS"):
        raise ValueError("Check the NoMac signing step for the production xcconfig and export options.")
    template = export_options(team, intent)
    options = scratch / "ExportOptions.plist"
    archive_path = scratch / "GameJournal.xcarchive"
    config = intent["configuration"]
    settings = managed_settings(intent, team)
    if os.environ.get("POSTHOG_UPLOAD_DSYM") == "true":
        settings["DEBUG_INFORMATION_FORMAT"] = "dwarf-with-dsym"
    resource = catalog.prepare_archive(intent, settings, scratch)
    with temporary_app_settings(Path.cwd(), config, settings, resource=resource):
        run_archive_command([
            "xcodebuild", "-quiet", *archive_arguments(config), "-archivePath", str(archive_path),
            "-derivedDataPath", str(scratch / "DerivedData"), "archive",
        ], "NoMac archive failed. Check the production signing setup and Xcode diagnostics.")
    verify_archive(archive_path, intent)
    options.write_bytes(plistlib.dumps(template))
    export = scratch / "export"
    run_archive_command([
        "xcodebuild", "-quiet", "-exportArchive", "-archivePath", str(archive_path),
        "-exportOptionsPlist", str(options), "-exportPath", str(export),
    ], "NoMac export failed. Check the production App Store export settings.")
    ipas = list(export.glob("*.ipa"))
    if len(ipas) != 1:
        raise ValueError("Expected exactly one exported production IPA.")
    verify_export_audience(export, intent)
    verify_ipa(ipas[0], intent)
    return ipas[0]


def acknowledge(intent):
    env = os.environ
    if (not env.get("SENT_UPLOAD_ID") or env.get("SENT_STATE") not in ("processing", "on_testflight")
            or (env.get("SENT_BUNDLE"), env.get("SENT_VERSION"), env.get("SENT_BUILD"))
            != (APP, intent["version"], intent["build"])):
        raise ValueError("NoMac did not confirm the exact reserved upload. Check NoMac and App Store Connect "
                         "before retrying.")
    # The receipt artifact contains the unchanged intent. A NoMac upload ID
    # cannot be used in Apple's build relationship.
    report(f"Uploaded {APP} {intent['version']} ({intent['build']}). NoMac acknowledged the send "
           f"({env['SENT_STATE']}). Apple processing still needs verification.")


def main():
    release = require_delivery_runner()
    runner = Path(os.environ["RUNNER_TEMP"])
    intent = json.loads((runner / INTENT).read_text())
    if release:
        validate_candidate(intent)
    else:
        validate_daily(intent)
    if sys.argv[1:] == ["archive"]:
        with tempfile.TemporaryDirectory(prefix="production-", dir=runner) as scratch:
            ipa = archive(intent, Path(scratch))
            fields = {"ipa": ipa.replace(runner / "GameJournal.ipa")}
            if os.environ.get("POSTHOG_UPLOAD_DSYM") == "true":
                try:
                    fields["dsym-stage"] = posthog_symbols.stage(
                        Path(scratch) / "GameJournal.xcarchive", fields["ipa"], runner,
                    )
                except (OSError, ValueError, subprocess.SubprocessError, zipfile.BadZipFile):
                    print("::warning::A matching production app dSYM could not be staged for PostHog.")
            output(**fields)
    elif sys.argv[1:] == ["acknowledge"]:
        acknowledge(intent)
    else:
        raise ValueError("Expected archive or acknowledge.")


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as error:
        sys.exit(f"{error.cmd[0]} exited with status {error.returncode}.")
    except (KeyError, ValueError, RuntimeError, zipfile.BadZipFile) as error:
        report(f"Production delivery stopped. {error}")
        sys.exit(str(error))
