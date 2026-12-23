import copy
import json
import os
import unittest
from unittest.mock import patch

from scripts.ci import iphone_preview


class IPhonePreviewTests(unittest.TestCase):
    def setUp(self):
        self.sha = "a" * 40
        self.repo = "example/ledger"
        env = patch.dict(os.environ, {
            "PREVIEW_PR_NUMBER": "24",
            "PREVIEW_HEAD_SHA": self.sha,
            "PREVIEW_DEFAULT_BRANCH": "main",
            "GITHUB_EVENT_NAME": "workflow_dispatch",
            "GITHUB_REF": "refs/heads/main",
            "GITHUB_REPOSITORY": self.repo,
            "GITHUB_REPOSITORY_ID": "42",
        })
        env.start()
        self.addCleanup(env.stop)
        self.pr = {
            "state": "open",
            "head": {"sha": self.sha, "repo": {"id": 42}},
            "base": {"ref": "main", "repo": {"id": 42}},
        }

    @patch.object(iphone_preview.subprocess, "check_output")
    def test_gate_accepts_only_the_requested_open_same_repo_head(self, api):
        api.return_value = json.dumps(self.pr)
        self.assertEqual(iphone_preview.verify_revision(), (self.repo, "24", self.sha))
        api.assert_called_once_with(["gh", "api", f"repos/{self.repo}/pulls/24"], text=True)

        for changes in (
            {"head": {"repo": {"id": 43}}},
            {"head": {"repo": None}},
            {"head": {"sha": "b" * 40}},
            {"base": {"ref": "other"}},
            {"state": "closed"},
        ):
            with self.subTest(changes=changes), self.assertRaises(ValueError):
                pr = copy.deepcopy(self.pr)
                for key, value in changes.items():
                    if isinstance(value, dict):
                        pr[key].update(value)
                    else:
                        pr[key] = value
                api.return_value = json.dumps(pr)
                iphone_preview.verify_revision()

    @patch.object(iphone_preview.subprocess, "check_output")
    def test_gate_rejects_untrusted_workflow_and_malformed_inputs_before_calling_api(self, api):
        for changes in (
            {"GITHUB_REF": "refs/heads/feature"},
            {"GITHUB_EVENT_NAME": "pull_request"},
            {"PREVIEW_PR_NUMBER": "24/../../issues"},
            {"PREVIEW_HEAD_SHA": self.sha[:7]},
        ):
            with self.subTest(changes=changes), patch.dict(os.environ, changes), self.assertRaises(ValueError):
                iphone_preview.verify_revision()
        api.assert_not_called()

    @patch.object(iphone_preview.subprocess, "run")
    @patch.object(iphone_preview.subprocess, "check_output")
    def test_comment_updates_the_bot_comment_on_later_pages(self, api, write):
        marker = iphone_preview.COMMENT_MARKER + "\n"
        api.return_value = json.dumps([
            [{"id": 1, "user": {"login": "contributor"}, "body": marker + "Copied marker"}],
            [{"id": 2, "user": {"login": "github-actions[bot]"}, "body": marker + "Old build"}],
        ])
        iphone_preview.upsert_comment(self.repo, "24", marker + "New build")
        write.assert_called_once_with([
            "gh", "api", "--method", "PATCH", f"repos/{self.repo}/issues/comments/2",
            "-f", f"body={marker}New build",
        ], check=True, stdout=iphone_preview.subprocess.DEVNULL)

    def test_attested_comment_includes_only_validated_config_provenance(self):
        with patch.dict(os.environ, {
            "PREVIEW_CATALOG_SHA256": "f" * 64,
            "PREVIEW_VERSION": "1.0", "PREVIEW_BUILD": "3", "PREVIEW_RUN_URL": "https://example.test/",
            "PREVIEW_APP_ID": "123", "PREVIEW_TESTFLIGHT_BUILD_ID": "",
            "PREVIEW_GOOGLE_SERVICE_INFO_BASE64": "synthetic-private-config",
        }):
            body = iphone_preview.preview_comment("24", self.sha)
            self.assertIn("Authenticated catalog", body)
            self.assertIn("f" * 64, body)
            self.assertNotIn("synthetic-private-config", body)
            for value in ("", "unexpected", "f" * 64 + "\nmore"):
                with patch.dict(os.environ, {"PREVIEW_CATALOG_SHA256": value}), self.assertRaises(ValueError):
                    iphone_preview.preview_comment("24", self.sha)

    @patch.object(iphone_preview.subprocess, "run")
    @patch.object(iphone_preview.subprocess, "check_output", return_value="[[]]")
    def test_first_comment_links_the_numbered_upload_while_apple_processes_it(self, api, write):
        run_url = f"https://github.com/{self.repo}/actions/runs/123/attempts/2"
        with patch.dict(os.environ, {
            "PREVIEW_CATALOG_SHA256": "f" * 64, "PREVIEW_VERSION": "0.1.0",
            "PREVIEW_BUILD": "1.1.2",
            "PREVIEW_RUN_URL": run_url,
            "PREVIEW_APP_ID": "1234567890",
            "PREVIEW_TESTFLIGHT_BUILD_ID": "",
        }):
            body = iphone_preview.preview_comment("24", self.sha)
        self.assertIn(f"**Ledger Preview 0.1.0 (1.1.2)** for PR #24 at `{self.sha}`", body)
        self.assertIn(run_url, body)
        self.assertIn("f" * 64, body)
        self.assertIn("https://appstoreconnect.apple.com/apps/1234567890/testflight/ios", body)
        iphone_preview.upsert_comment(self.repo, "24", body)
        write.assert_called_once_with([
            "gh", "api", "--method", "POST", f"repos/{self.repo}/issues/24/comments", "-f", f"body={body}",
        ], check=True, stdout=iphone_preview.subprocess.DEVNULL)
