import json
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts/ci"))
import app_review as review


class AppReviewTests(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.summary = Path(scratch.name) / "summary"
        env = patch.dict(os.environ, LEDGER_CATALOG_APPROVED_SHA256="a" * 64,
                         GITHUB_STEP_SUMMARY=str(self.summary), GITHUB_OUTPUT=str(self.summary) + ".out",
                         REVIEW_ENABLED="true")
        env.start()
        self.addCleanup(env.stop)
        self.intent = dict(version="1.2", build="42", week="2026-12-14", bundle=review.tf.APP,
                           configuration="Release", sha="b" * 40, fingerprint="c" * 64,
                           catalog=dict(firebase_sha256="a" * 64, internal_only=False))
        self.intents = Mock()
        self.intents.get.return_value = self.intent
        self.store = Mock(app="123")
        self.store.selected_build.return_value = "build"
        self.store.matches_version.return_value = True
        self.build = dict(version="42", processingState="VALID", buildAudienceType="APP_STORE_ELIGIBLE",
                          expired=False, usesNonExemptEncryption=False)
        self.store.builds.return_value = [dict(id="build", attributes=self.build)]
        self.version = dict(platform="IOS", versionString="1.2", appVersionState="PREPARE_FOR_SUBMISSION",
                            releaseType="MANUAL")
        self.locale = dict(locale="en-US", description="Testing", supportUrl="https://example.org",
                           whatsNew="New <feature>")
        self.rows = {
            "apps/123/appStoreVersions": [dict(id="version", attributes=self.version)],
            "appStoreVersions/version/appStoreVersionLocalizations": [dict(attributes=self.locale)],
            "reviewSubmissions": [],
        }
        self.store.list.side_effect = lambda path, params=None: self.rows[path]
        self.store.write.side_effect = self.write
        contact = dict(contactFirstName="Test", contactLastName="Fixture", contactPhone="000",
                       contactEmail="test@example.org", demoAccountRequired=False)
        request = patch.object(review.tf, "request", return_value=json.dumps(dict(data=dict(attributes=contact))))
        request.start()
        self.addCleanup(request.stop)

    def write(self, path, data, method="POST"):
        if path == "reviewSubmissions":
            self.assertFalse(self.rows[path])
            self.rows[path].append(dict(id="r", attributes=dict(state="READY_FOR_REVIEW")))
            return '{"data":{"id":"r"}}'
        if path == "reviewSubmissionItems":
            self.rows["reviewSubmissions/r/items"] = [dict(relationships=data["relationships"])]
        elif path == "appStoreVersions/version":
            self.assertEqual(method, "PATCH")
            self.version.update(data["attributes"])
        else:
            self.assertEqual((method, path, data["attributes"]), ("PATCH", "reviewSubmissions/r", {"submitted": True}))
            self.assertEqual(self.version["releaseType"], "AFTER_APPROVAL")
            self.rows["reviewSubmissions"][0]["attributes"]["state"] = "WAITING_FOR_REVIEW"

    def capture_preflight_digest(self):
        os.environ["APPROVED_DIGEST"] = review.digest(review.snapshot(self.store, self.intent))

    def test_read_only_then_automated_submission_then_retry(self):
        intent = review.reservation(self.intents, "42")
        review.run(self.store, intent, "preflight")
        self.store.write.assert_not_called()
        self.assertIn("New &lt;feature&gt;", self.summary.read_text())
        self.capture_preflight_digest()
        review.run(self.store, intent, "submit")
        review.run(self.store, intent, "submit")
        self.assertEqual(self.store.write.call_count, 4)
        self.assertIn("Submission confirmed", self.summary.read_text())
        self.assertNotIn("Verified live", self.summary.read_text())

    def test_scheduled_preflight_uses_exact_confirmed_reservation(self):
        env = {"GITHUB_EVENT_NAME": "schedule", "REVIEW_CANDIDATE_INTENT": json.dumps(self.intent),
               "REVIEW_BUILD": ""}
        intent = review.review_intent(self.intents, env, "preflight")
        self.assertEqual(intent, self.intent)
        review.run(self.store, intent, "preflight")
        self.store.write.assert_not_called()
        output = Path(os.environ["GITHUB_OUTPUT"]).read_text()
        self.assertIn("build=42\n", output)
        self.assertIn("digest=", output)
        env["REVIEW_CANDIDATE_INTENT"] = json.dumps(dict(self.intent, sha="d" * 40))
        with self.assertRaisesRegex(ValueError, "differs from"):
            review.review_intent(self.intents, env, "preflight")
        env["REVIEW_CANDIDATE_INTENT"] = ""
        with self.assertRaises(ValueError):
            review.review_intent(self.intents, env, "preflight")
        self.store.write.assert_not_called()

    def test_scheduled_submit_and_manual_status_use_explicit_build(self):
        for event, mode in (("schedule", "submit"), ("workflow_dispatch", "preflight"),
                            ("workflow_dispatch", "submit")):
            with self.subTest(event=event, mode=mode):
                self.assertEqual(review.review_intent(self.intents, {
                    "GITHUB_EVENT_NAME": event, "REVIEW_BUILD": "42"
                }, mode), self.intent)
        self.store.write.assert_not_called()

    def test_missing_metadata_and_ineligible_builds(self):
        for obj, field, value in ((self.locale, "whatsNew", " "), (self.locale, "description", None),
                                  (self.build, "processingState", "FAILED"),
                                  (self.build, "buildAudienceType", "INTERNAL_ONLY"),
                                  (self.build, "usesNonExemptEncryption", None), (self.build, "expired", True)):
            with self.subTest(field=field), patch.dict(obj, {field: value}), self.assertRaises(ValueError):
                review.snapshot(self.store, self.intent)
        self.store.selected_build.return_value = "other"
        with self.assertRaises(ValueError):
            review.snapshot(self.store, self.intent)
        self.store.write.assert_not_called()

    def test_unapproved_catalog_or_missing_receipt(self):
        with patch.dict(os.environ, LEDGER_CATALOG_APPROVED_SHA256=""), self.assertRaises(ValueError):
            review.reservation(self.intents, "42")
        self.intents.get.side_effect = [self.intent, None]
        with self.assertRaises(ValueError):
            review.reservation(self.intents, "42")

    def test_disabled_submission_fails_closed_but_preflight_is_read_only(self):
        self.capture_preflight_digest()
        for value in (None, "", "false", "TRUE", "1"):
            with self.subTest(value=value), patch.dict(os.environ):
                if value is None:
                    os.environ.pop("REVIEW_ENABLED", None)
                else:
                    os.environ["REVIEW_ENABLED"] = value
                review.run(self.store, self.intent, "preflight")
                with self.assertRaisesRegex(ValueError, "submission is disabled"):
                    review.run(self.store, self.intent, "submit")
        self.store.write.assert_not_called()

    def test_changed_notes_or_missing_preflight_digest_prevents_submission(self):
        self.capture_preflight_digest()
        with patch.dict(os.environ, APPROVED_DIGEST=""), self.assertRaises(ValueError):
            review.run(self.store, self.intent, "submit")
        self.locale["whatsNew"] = "Changed"
        with self.assertRaises(ValueError):
            review.run(self.store, self.intent, "submit")
        self.store.write.assert_not_called()

    def test_other_review_and_resume_exact_draft(self):
        self.rows["reviewSubmissions"] = [dict(id="r", attributes=dict(state="IN_REVIEW"))]
        item = dict(type="appStoreVersions", id="other")
        self.rows["reviewSubmissions/r/items"] = [dict(relationships=dict(appStoreVersion=dict(data=item)))]
        with self.assertRaises(ValueError):
            review.snapshot(self.store, self.intent)
        self.store.write.assert_not_called()
        item["id"] = "version"
        self.rows["reviewSubmissions"][0]["attributes"]["state"] = "READY_FOR_REVIEW"
        self.capture_preflight_digest()
        review.run(self.store, self.intent, "submit")
        self.assertEqual(self.store.write.call_count, 2)

    @patch.object(review, "storefront_matches")
    def test_approval_and_storefront_are_distinct(self, lookup):
        self.version["appVersionState"] = "PENDING_APPLE_RELEASE"
        review.run(self.store, self.intent, "preflight")
        lookup.assert_not_called()
        self.version["appVersionState"] = "READY_FOR_DISTRIBUTION"
        lookup.return_value = False
        review.run(self.store, self.intent, "preflight")
        self.assertNotIn("Verified live", self.summary.read_text())
        lookup.return_value = True
        review.run(self.store, self.intent, "preflight")
        self.assertIn("Verified live", self.summary.read_text())
        self.store.write.assert_not_called()
