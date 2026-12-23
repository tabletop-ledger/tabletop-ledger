"""Check the live PR and maintain its internal iPhone preview comment."""

import argparse
import json
import os
import re
import subprocess


COMMENT_MARKER = "<!-- tabletop-ledger-iphone-preview -->"


def verify_revision():
    pr_number = os.environ["PREVIEW_PR_NUMBER"]
    sha = os.environ["PREVIEW_HEAD_SHA"]
    default_branch = os.environ["PREVIEW_DEFAULT_BRANCH"]
    if (
        os.environ["GITHUB_EVENT_NAME"] != "workflow_dispatch"
        or not default_branch
        or os.environ["GITHUB_REF"] != f"refs/heads/{default_branch}"
    ):
        raise ValueError("Dispatch the workflow from the protected default branch.")
    if not re.fullmatch(r"[1-9][0-9]*", pr_number) or not re.fullmatch(r"[0-9a-f]{40}", sha):
        raise ValueError("Provide a PR number and its full lowercase head SHA.")

    repo = os.environ["GITHUB_REPOSITORY"]
    pr = json.loads(subprocess.check_output(
        ["gh", "api", f"repos/{repo}/pulls/{pr_number}"], text=True
    ))
    repository_id = os.environ["GITHUB_REPOSITORY_ID"]
    head = pr["head"]
    base = pr["base"]
    if any(str((branch["repo"] or {}).get("id")) != repository_id for branch in (head, base)):
        raise ValueError("iPhone previews require a same-repository PR.")
    if pr["state"] != "open" or base["ref"] != default_branch or head["sha"] != sha:
        raise ValueError("The approved SHA must be the current head of an open PR to the default branch.")
    print(f"Verified PR #{pr_number} at {sha}.", flush=True)
    return repo, pr_number, sha


def preview_comment(pr_number, sha):
    version = os.environ["PREVIEW_VERSION"]
    build = os.environ["PREVIEW_BUILD"]
    run_url = os.environ["PREVIEW_RUN_URL"]
    app_id = os.environ["PREVIEW_APP_ID"]
    build_id = os.environ["PREVIEW_TESTFLIGHT_BUILD_ID"]
    digest = os.environ.get("PREVIEW_CATALOG_SHA256", "")
    if re.fullmatch(r"[a-f0-9]{64}", digest):
        catalog = f"`Authenticated catalog` · Firebase config SHA-256 `{digest}`."
    else:
        raise ValueError("Invalid Preview catalog provenance.")
    builds_url = f"https://appstoreconnect.apple.com/apps/{app_id}/testflight/ios"
    build_link = f"[TestFlight build]({builds_url}/{build_id}) · " if build_id else ""
    return (
        f"{COMMENT_MARKER}\n"
        "### Internal iPhone preview\n\n"
        f"Uploaded **Ledger Preview {version} ({build})** for PR #{pr_number} at `{sha}`.\n\n"
        f"{catalog}\n\n"
        f"{build_link}[TestFlight build list]({builds_url}) · [Signed build run]({run_url})\n\n"
        "On your iPhone, accept the internal testing invitation with the Apple Account "
        "added to the preview group. Open **TestFlight** and select **Ledger Preview**. "
        f"Install version **{version} ({build})** after Apple finishes processing the build. "
        "Use **Previous Builds** to choose it if TestFlight offers another build. "
        "Check the PR head SHA above before testing."
    )


def upsert_comment(repo, pr_number, body):
    comments_url = f"repos/{repo}/issues/{pr_number}/comments"
    pages = json.loads(subprocess.check_output(
        ["gh", "api", "--paginate", "--slurp", f"{comments_url}?per_page=100"], text=True
    ))
    for page in pages:
        for comment in page:
            author = (comment.get("user") or {}).get("login")
            if author == "github-actions[bot]" and (comment.get("body") or "").startswith(COMMENT_MARKER + "\n"):
                subprocess.run([
                    "gh", "api", "--method", "PATCH", f"repos/{repo}/issues/comments/{comment['id']}",
                    "-f", f"body={body}",
                ], check=True, stdout=subprocess.DEVNULL)
                return
    subprocess.run(
        ["gh", "api", "--method", "POST", comments_url, "-f", f"body={body}"],
        check=True, stdout=subprocess.DEVNULL,
    )


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("operation", choices=("verify", "comment"))
    args = parser.parse_args()
    try:
        repo, pr_number, sha = verify_revision()
        if args.operation == "comment":
            upsert_comment(repo, pr_number, preview_comment(pr_number, sha))
    except (ValueError, KeyError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"iPhone preview: {error}\n")


if __name__ == "__main__":
    main()
