"""Stage and upload only the dSYM from the exact exported production binary."""

import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import zipfile

APP_NAME = "GameJournal"
DSYM_NAME = APP_NAME + ".app.dSYM"
DWARF = Path("Contents/Resources/DWARF") / APP_NAME


def uuids(path):
    result = subprocess.check_output(
        ["xcrun", "dwarfdump", "--uuid", str(path)],
        text=True, stderr=subprocess.DEVNULL, timeout=15,
    )
    matches = re.findall(r"(?m)^UUID: ([a-fA-F0-9-]{36}) \(([a-zA-Z0-9_]+)\) ", result)
    return {(uuid.lower(), arch) for uuid, arch in matches}


def stage(archive, ipa, runner):
    dsym = archive / "dSYMs" / DSYM_NAME
    dwarf, metadata = dsym / DWARF, dsym / "Contents/Info.plist"
    if not all(path.is_file() and not path.is_symlink() and path.resolve().is_relative_to(archive.resolve())
               for path in (dwarf, metadata)):
        raise ValueError("Missing archive app dSYM")
    with tempfile.TemporaryDirectory(dir=runner) as directory, zipfile.ZipFile(ipa) as package:
        [name] = [name for name in package.namelist()
                  if re.fullmatch(r"Payload/[^/]+\.app/" + APP_NAME, name)]
        executable = Path(directory) / APP_NAME
        with package.open(name) as source, executable.open("wb") as destination:
            shutil.copyfileobj(source, destination)
        binary_ids = uuids(executable)
        if not binary_ids or binary_ids != uuids(dwarf):
            raise ValueError("Exported Mach-O and dSYM UUIDs differ")
    output = Path(tempfile.mkdtemp(prefix="posthog-dsym-", dir=runner))
    target = output / DSYM_NAME
    (target / DWARF).parent.mkdir(parents=True)
    shutil.copyfile(dwarf, target / DWARF)
    shutil.copyfile(metadata, target / "Contents/Info.plist")
    return output


def upload(root):
    runner = Path(os.environ["RUNNER_TEMP"]).resolve()
    if root.parent.resolve() != runner or not root.name.startswith("posthog-dsym-") or root.is_symlink():
        raise ValueError("Expected a stage in the runner's temporary directory")
    bundle = root / DSYM_NAME
    if list(root.iterdir()) != [bundle] or bundle.is_symlink() or not (bundle / DWARF).is_file():
        raise ValueError("Expected only the app dSYM in the stage")
    # Use the job's short-lived workload identity, never personal API keys.
    env = dict(os.environ)
    env.pop("HOG_PERSONAL_API_KEY", None)
    subprocess.run(["hog", "error-tracking", "upload", "--kind", "dsym", str(root)], env=env, check=True, timeout=120)


if __name__ == "__main__":
    try:
        upload(Path(sys.argv[1]))
    except (KeyError, OSError, ValueError, subprocess.SubprocessError):
        sys.exit("PostHog dSYM upload did not complete; check the symbol stage and workload identity.")
