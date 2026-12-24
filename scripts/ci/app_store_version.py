"""Propose a patch bump for the production iOS version approved by Apple."""

import base64
from itertools import count
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
from urllib.parse import urlencode

from testflight import AppStore, GITHUB, MARKETING_VERSION, APPROVED_VERSION_STATES, output, request
from testflight_inputs import APP, PROJECT, SCHEME


REPOSITORY = "tabletop-ledger/tabletop-ledger"
PROJECT_FILE = f"{PROJECT}/project.pbxproj"
APPROVED_STATES = APPROVED_VERSION_STATES


class WorkflowError(ValueError):
    pass


class ProjectError(WorkflowError):
    pass


def parse_project(contents):
    try:
        result = subprocess.run(["plutil", "-convert", "json", "-o", "-", "--", "-"],
                                input=contents, capture_output=True, check=True)
        return json.loads(result.stdout)
    except (OSError, ValueError, subprocess.CalledProcessError):
        raise ProjectError("Could not parse the Xcode project.") from None


def production_project(contents):
    project = parse_project(contents)
    try:
        objects = project["objects"]
        targets = [objects[key] for key in objects[project["rootObject"]]["targets"]]
        target, = [row for row in targets if row["name"] == SCHEME
                   and row.get("productType") == "com.apple.product-type.application"]
        identifiers = [key for key in objects[target["buildConfigurationList"]]["buildConfigurations"]
                       if objects[key]["name"] in ("Debug", "Release")]
        configurations = [objects[key] for key in identifiers]
        if sorted(config["name"] for config in configurations) != ["Debug", "Release"]:
            raise ValueError
        settings = [config["buildSettings"] for config in configurations]
        if any(entry.get("PRODUCT_BUNDLE_IDENTIFIER") != APP for entry in settings):
            raise ValueError
        debug, release = (entry["MARKETING_VERSION"] for entry in settings)
        if debug != release or not MARKETING_VERSION.fullmatch(debug):
            raise ValueError
    except (AttributeError, KeyError, TypeError, ValueError):
        raise ProjectError(f"Expected matching Debug and Release marketing versions for {APP}.") from None
    return project, identifiers, debug


def next_patch(version):
    parts = [int(part) for part in version.split(".")]
    major, minor, patch = (parts + [0, 0])[:3]
    return f"{major}.{minor}.{patch + 1}"


def bumped_project(contents, approved, target):
    project, identifiers, current = production_project(contents)
    if current != approved:
        return None
    updated = contents.decode("utf-8")
    for identifier in identifiers:
        # Preserve the project formatting and verify the parsed result below.
        setting = re.compile(
            rf"(^[ \t]*{re.escape(identifier)}(?:[ \t]*/\*[^\n]*?\*/)?\s*=\s*\{{"
            rf"\s*isa\s*=\s*XCBuildConfiguration\s*;.*?\bMARKETING_VERSION\s*=\s*)"
            rf'("?){re.escape(approved)}\2(?=\s*;)', re.MULTILINE | re.DOTALL,
        )
        updated, matches = setting.subn(lambda match: f"{match[1]}{match[2]}{target}{match[2]}", updated)
        if matches != 1:
            raise ProjectError("Could not locate the two production MARKETING_VERSION assignments.")
        project["objects"][identifier]["buildSettings"]["MARKETING_VERSION"] = target
    result = updated.encode("utf-8")
    if parse_project(result) != project:
        raise ProjectError("The patch changed unexpected Xcode project settings.")
    return result


def app_store_state(store, version):
    versions = store.list(f"apps/{store.app}/appStoreVersions", {
        "filter[platform]": "IOS", "filter[versionString]": version,
    })
    states = []
    for row in versions:
        attributes = row["attributes"]
        if attributes["platform"] == "IOS" and attributes["versionString"] == version:
            states.append(attributes.get("appVersionState") or attributes.get("appStoreState"))
    if not states:
        return None
    if len(states) != 1 or not isinstance(states[0], str) or not re.fullmatch(r"[A-Z_]+", states[0]):
        raise WorkflowError("App Store Connect returned an invalid or ambiguous state for the current iOS version.")
    return states[0]


def api_failure(service, error):
    # The shared HTTP helper reports a status without including response bodies.
    status = re.search(r"HTTP \d{3}(?=\.$)", str(error)) if isinstance(error, RuntimeError) else None
    return f"{service} failed ({status[0]})." if status else f"{service} failed."


def read_approval_state(version):
    key_id = os.environ.get("ASC_KEY_ID", "")
    issuer = os.environ.get("ASC_ISSUER_ID")
    private_key = os.environ.pop("ASC_PRIVATE_KEY", "")
    if not re.fullmatch(r"[A-Z0-9]+", key_id) or not issuer or not private_key:
        raise WorkflowError("Configure the App Store Connect lookup key in app-store-version-check.")
    try:
        with tempfile.TemporaryDirectory(prefix="asc-version-", dir=os.environ["RUNNER_TEMP"]) as directory:
            key = Path(directory) / "AuthKey.p8"
            key.write_text(private_key)
            key.chmod(0o600)
            return app_store_state(AppStore(key, key_id, issuer), version)
    except WorkflowError:
        raise
    except (KeyError, TypeError, ValueError, RuntimeError, OSError, subprocess.CalledProcessError) as error:
        raise WorkflowError(api_failure("App Store Connect version lookup", error)) from None


class Repository:
    def __init__(self, reader, writer=None):
        self.reader = reader
        self.writer = writer

    def api(self, path, *, data=None, **params):
        token = self.reader if data is None else self.writer
        if not token:
            raise WorkflowError("The required GitHub token is unavailable.")
        query = f"?{urlencode(params)}" if params else ""
        try:
            return json.loads(request(f"{GITHUB}/repos/{REPOSITORY}/{path}{query}", token, data))
        except (OSError, ValueError, RuntimeError) as error:
            raise WorkflowError(api_failure(f"GitHub API call to {path}", error)) from None

    def project(self, ref):
        file = self.api(f"contents/{PROJECT_FILE}", ref=ref)
        if file["type"] != "file" or file["encoding"] != "base64":
            raise WorkflowError("GitHub did not return the requested Xcode project file.")
        return base64.b64decode("".join(file["content"].splitlines()), validate=True)

    def main_tip(self):
        return self.api("git/ref/heads/main")["object"]["sha"]

    def equivalent_pr(self, branch, target):
        for page in count(1):
            pulls = self.api("pulls", state="open", base="main", per_page=100, page=page)
            if not isinstance(pulls, list):
                raise WorkflowError("GitHub returned an invalid open pull request list.")
            for pull in pulls:
                head = pull["head"]
                if head["label"] == f"{REPOSITORY.split('/')[0]}:{branch}":
                    return pull["number"]
                contents = self.project(head["sha"])
                try:
                    _, _, version = production_project(contents)
                except ProjectError:
                    continue
                if version == target:
                    return pull["number"]
            if len(pulls) < 100:
                return None

    def version_commit(self, main, contents, title):
        base = self.api(f"git/commits/{main}")["tree"]["sha"]
        tree = self.api("git/trees", data={"base_tree": base, "tree": [{
            "path": PROJECT_FILE, "type": "blob", "mode": "100644", "content": contents.decode("utf-8"),
        }]})["sha"]
        return self.api("git/commits", data={"message": title, "tree": tree, "parents": [main]})["sha"]


def bump_branch(target):
    return f"automation/app-store-version-{target}"


def already_proposed(repo, branch, target):
    number = repo.equivalent_pr(branch, target)
    if number is None:
        return False
    print(f"PR #{number} already proposes {target} or uses its automation branch.")
    return True


def check(repo):
    _, _, current = production_project(repo.project("main"))
    state = read_approval_state(current)
    if state not in APPROVED_STATES:
        print(f"Version {current} on main has no matching approved iOS release ({state or 'version missing'}).")
        return
    target = next_patch(current)
    if not already_proposed(repo, bump_branch(target), target):
        print(f"Apple approved {APP} {current} ({state}). Proposing {target}.")
        output(approved=current)


def propose(repo, approved):
    if not MARKETING_VERSION.fullmatch(approved):
        raise WorkflowError("The approval check did not supply a valid marketing version.")
    target = next_patch(approved)
    main = repo.main_tip()
    updated = bumped_project(repo.project(main), approved, target)
    if updated is None:
        print(f"The marketing version on main changed after the approval check for {approved}.")
        return
    branch = bump_branch(target)
    if already_proposed(repo, branch, target):
        return

    ref = f"refs/heads/{branch}"
    refs = repo.api(f"git/matching-refs/heads/{branch}")
    existing = next((row["object"]["sha"] for row in refs if row["ref"] == ref), None)
    title = f"Bump marketing version to {target}"
    if existing:
        # A previous run may have published the branch before PR creation failed.
        comparison = repo.api(f"compare/{main}...{existing}")
        base = comparison["merge_base_commit"]["sha"]
        files = [(file["filename"], file["status"]) for file in comparison["files"]]
        if (comparison["ahead_by"] != 1 or files != [(PROJECT_FILE, "modified")]
                or repo.project(existing) != bumped_project(repo.project(base), approved, target)):
            raise WorkflowError(f"The existing {branch} branch does not contain the expected patch bump.")

    if repo.main_tip() != main:
        print("Main advanced during the run. The next check will evaluate the new tip.")
        return
    if not existing:
        commit = repo.version_commit(main, updated, title)
        repo.api("git/refs", data={"ref": ref, "sha": commit})
        if repo.main_tip() != main:
            print("Main advanced after the branch was created. The next check will evaluate the new tip.")
            return
    pull = repo.api("pulls", data={
        "title": title, "head": branch, "base": "main",
        "body": f"Apple approved production iOS version {approved} for `{APP}`.\n\n"
                f"Update the app's Debug and Release marketing version to {target}.",
    })
    print(f"Opened PR #{pull['number']} for {target}.")


def main():
    if (os.environ.get("RUNNER_ENVIRONMENT") != "github-hosted"
            or os.environ.get("GITHUB_REPOSITORY") != REPOSITORY
            or os.environ.get("GITHUB_REF") != "refs/heads/main"):
        raise WorkflowError("Run this workflow on the production repository's hosted main branch.")
    repo = Repository(os.environ.get("GH_TOKEN"), os.environ.get("VERSION_PR_TOKEN"))
    if sys.argv[1:] == ["check"]:
        check(repo)
    elif sys.argv[1:] == ["propose"]:
        propose(repo, os.environ.get("APPROVED_VERSION", ""))
    else:
        raise WorkflowError("Expected check or propose.")


if __name__ == "__main__":
    try:
        main()
    except WorkflowError as error:
        sys.exit(str(error))
    except (KeyError, TypeError, ValueError):
        sys.exit("The version workflow received an invalid API response.")
