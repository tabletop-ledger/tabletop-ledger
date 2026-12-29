"""Preflight and opt-in automated review of an already selected Monday production candidate."""
import hashlib
import html
import json
import os
from pathlib import Path
import re
import sys
import tempfile
from urllib.request import urlopen

import testflight as tf


def require(condition, message):
    if not condition:
        raise ValueError(message)


def reservation(intents, number):
    require(re.fullmatch(r"[1-9][0-9]{0,3}", number), "Enter the existing Monday build number.")
    intent = intents.get(number)
    require(intent and intent == intents.get(number, receipt=True),
            "Missing or inconsistent Monday upload receipt. Check the original delivery run.")
    tf.validate_candidate(intent)
    require(intent.get("catalog") and intent["catalog"].get("internal_only") is False,
            "Review requires the approved production catalog and an unrestricted build.")
    return intent


def review_intent(intents, env, mode):
    # A scheduled preflight must use the reservation from this workflow's
    # successful candidate job, not the newest Apple build or a guessed number.
    if env.get("GITHUB_EVENT_NAME") == "schedule" and mode == "preflight":
        candidate = json.loads(env.get("REVIEW_CANDIDATE_INTENT", ""))
        require(isinstance(candidate, dict) and isinstance(candidate.get("build"), str),
                "Missing scheduled Monday candidate reservation.")
        intent = reservation(intents, candidate["build"])
        require(intent == candidate, "Scheduled candidate differs from its reserved upload receipt.")
        return intent
    return reservation(intents, env.get("REVIEW_BUILD", ""))


def check_candidate(store, intent):
    build = tf.matching_build(store, intent)
    require(build and build.get("id"), "Cannot find the reserved Apple build.")
    versions = [row for row in store.list(f"apps/{store.app}/appStoreVersions", {"filter[platform]": "IOS"})
                if row["attributes"]["platform"] == "IOS"
                and row["attributes"]["versionString"] == intent["version"]]
    require(len(versions) == 1 and store.selected_build(versions[0]) == build["id"],
            "Check the exact iOS version and selected build in Distribution.")
    return build, versions[0]


def storefront_matches(app, intent):
    # Distribution state alone doesn't establish availability in a storefront.
    require(re.fullmatch(r"[0-9]+", app), "Invalid Apple app ID.")
    with urlopen(f"https://itunes.apple.com/lookup?id={app}&country=us", timeout=30) as response:
        rows = json.load(response)["results"]
    return (len(rows) == 1 and str(rows[0]["trackId"]) == app
            and rows[0]["bundleId"] == tf.APP and rows[0]["version"] == intent["version"])


def active_review(store, version_id):
    rows = store.list("reviewSubmissions", {"filter[app]": store.app, "filter[platform]": "IOS"})
    active = [row for row in rows if row["attributes"]["state"] not in ("COMPLETE", "CANCELED")]
    if not active:
        return None
    require(len(active) == 1, "Resolve multiple active iOS submissions in App Review.")
    review = active[0]
    items = list(store.list(f"reviewSubmissions/{review['id']}/items", {"include": "appStoreVersion"}))
    expected = {"type": "appStoreVersions", "id": version_id}
    require(len(items) == 1 and items[0]["relationships"].get("appStoreVersion", {}).get("data") == expected,
            "Another or incomplete review exists. Inspect its items and resolve it before retrying.")
    return review


def metadata(store, version_id):
    path = f"appStoreVersions/{version_id}"
    notes = {}
    for row in store.list(f"{path}/appStoreVersionLocalizations"):
        attrs = row["attributes"]
        for field in ("locale", "description", "supportUrl", "whatsNew"):
            require((attrs.get(field) or "").strip(), f"Complete {field} for every iOS localization.")
        notes[attrs["locale"]] = attrs["whatsNew"]
    require(notes, "Add localized release notes and metadata.")
    fields = ["contactFirstName", "contactLastName", "contactEmail", "contactPhone"]
    query = tf.urlencode({"fields[appStoreReviewDetails]": ",".join(fields + ["demoAccountRequired"])})
    url = f"{tf.ASC}/v1/{path}/appStoreReviewDetail?{query}"
    detail = json.loads(tf.request(url, store.token()))["data"]
    contact = detail["attributes"] if detail else {}
    require(all((contact.get(field) or "").strip() for field in fields),
            "Complete the App Review contact.")
    require(contact.get("demoAccountRequired") is False,
            "Review demo account requirements manually before submission.")
    return notes


def snapshot(store, intent):
    build, version = check_candidate(store, intent)
    attrs = version["attributes"]
    state = attrs.get("appVersionState") or attrs.get("appStoreState")
    if state in ("READY_FOR_DISTRIBUTION", "READY_FOR_SALE"):
        return ("Verified live in the US App Store" if storefront_matches(store.app, intent)
                else "Ready for distribution. US storefront release unverified")
    if state in ("PENDING_APPLE_RELEASE", "PENDING_DEVELOPER_RELEASE", "PROCESSING_FOR_DISTRIBUTION",
                 "PROCESSING_FOR_APP_STORE"):
        return f"Apple approved ({state}). Check release settings. Live release unverified"

    review = active_review(store, version["id"])
    if review:
        status = review["attributes"]["state"]
        if status in ("WAITING_FOR_REVIEW", "IN_REVIEW"):
            return f"Submission confirmed ({status}, release mode {attrs.get('releaseType')}). Live release unverified"
        require(status == "READY_FOR_REVIEW", f"Resolve App Review state {status} in Distribution.")
    require(state in ("PREPARE_FOR_SUBMISSION", "READY_FOR_REVIEW"),
            f"Resolve iOS version state {state} in Distribution before submitting.")
    tf.check_audience(build, intent)
    require(build["attributes"].get("processingState") == "VALID"
            and build["attributes"].get("usesNonExemptEncryption") is False,
            "Check Apple processing and export compliance.")
    require(attrs.get("releaseType") in ("MANUAL", "AFTER_APPROVAL"),
            "Resolve the scheduled or unknown release mode before submitting.")
    return {
        "intent": intent, "app": store.app, "version": version["id"], "build": build["id"],
        "notes": metadata(store, version["id"]), "review": review and review["id"],
        "release": attrs["releaseType"],
    }


def digest(candidate):
    return hashlib.sha256(json.dumps(candidate, sort_keys=True).encode()).hexdigest()


def submit(store, candidate):
    version = {"type": "appStoreVersions", "id": candidate["version"]}
    review_id = candidate["review"]
    if not review_id:
        created = store.write("reviewSubmissions", {
            "type": "reviewSubmissions", "attributes": {"platform": "IOS"},
            "relationships": {"app": {"data": {"type": "apps", "id": store.app}}},
        })
        review_id = json.loads(created)["data"]["id"]
        store.write("reviewSubmissionItems", {
            "type": "reviewSubmissionItems",
            "relationships": {
                "reviewSubmission": {"data": {"type": "reviewSubmissions", "id": review_id}},
                "appStoreVersion": {"data": version},
            },
        })
    expected = dict(candidate, review=review_id)
    require(snapshot(store, candidate["intent"]) == expected, "Review items or candidate changed. Recheck.")
    if candidate["release"] != "AFTER_APPROVAL":
        store.write(f"appStoreVersions/{version['id']}",
                    dict(version, attributes={"releaseType": "AFTER_APPROVAL"}), method="PATCH")
        expected["release"] = "AFTER_APPROVAL"
        require(snapshot(store, candidate["intent"]) == expected, "Automatic release or candidate unconfirmed.")
    store.write(f"reviewSubmissions/{review_id}", {
        "type": "reviewSubmissions", "id": review_id, "attributes": {"submitted": True},
    }, method="PATCH")
    _, current = check_candidate(store, candidate["intent"])
    review = active_review(store, version["id"])
    require(current["attributes"].get("releaseType") == "AFTER_APPROVAL" and review
            and review["id"] == review_id and review["attributes"]["state"] in ("WAITING_FOR_REVIEW", "IN_REVIEW"),
            "Submission unconfirmed. Run read-only preflight again before retrying.")
    tf.report("Submission confirmed for automatic release after Apple approval. Live release unverified.")


def run(store, intent, mode):
    candidate = snapshot(store, intent)
    if isinstance(candidate, str):
        tf.report_release(store, intent, candidate)
        return
    if mode == "preflight":
        tf.report_release(store, intent, "Read-only preflight passed. When submission is requested and enabled, "
                          "the protected job rechecks this candidate before submitting for automatic release")
        with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as summary:
            for locale, notes in sorted(candidate["notes"].items()):
                print(f"\n<pre>{html.escape(locale)}\n{html.escape(notes)}</pre>", file=summary)
        tf.output(digest=digest(candidate), build=intent["build"])
        return
    require(mode == "submit" and os.environ.get("APPROVED_DIGEST") == digest(candidate),
            "Candidate or release notes changed. Repeat preflight before submitting.")
    require(os.environ.get("REVIEW_ENABLED") == "true",
            "Protected App Review submission is disabled. Set REVIEW_ENABLED=true as a repository Actions variable.")
    submit(store, candidate)


def main(mode):
    env = os.environ
    require(mode in ("preflight", "submit") and env.get("GITHUB_JOB") == mode
            and env.get("GITHUB_EVENT_NAME") in ("schedule", "workflow_dispatch")
            and env.get("GITHUB_REPOSITORY_ID") == "1457903488"
            and env.get("GITHUB_REF") == "refs/heads/main"
            and env.get("GITHUB_WORKFLOW_REF") == f"{tf.REPOSITORY}/{tf.RELEASE_WORKFLOW}@refs/heads/main"
            and env.get("RUNNER_ENVIRONMENT") == "github-hosted", "Use the scheduled or dispatched Monday release on main.")
    intents = tf.Intents(tf.REPOSITORY, env["GITHUB_REPOSITORY_ID"], env["GH_TOKEN"])
    intent = review_intent(intents, env, mode)
    require(all(env.get(name) for name in ("ASC_PRIVATE_KEY", "ASC_KEY_ID", "ASC_ISSUER_ID")),
            "Configure the designated environment's App Store Connect access.")
    with tempfile.TemporaryDirectory(dir=env["RUNNER_TEMP"]) as scratch:
        key = Path(scratch) / "review.p8"
        key.write_text(env.pop("ASC_PRIVATE_KEY"))
        key.chmod(0o600)
        run(tf.AppStore(key, env["ASC_KEY_ID"], env["ASC_ISSUER_ID"]), intent, mode)


if __name__ == "__main__":
    try:
        main(sys.argv[1])
    except (ValueError, RuntimeError, KeyError, OSError) as error:
        reason = str(error) if isinstance(error, (ValueError, tf.RequestError)) else "Lookup failed."
        tf.report(f"Review check stopped. {reason} Inspect App Review, metadata and release mode before retrying.")
        sys.exit(1)
