import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "scripts/ci"))
import posthog_symbols as symbols


class SymbolTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.runner = Path(temp.name).resolve()
        self.archive = self.runner / "Example.xcarchive"
        self.dsym = self.archive / "dSYMs" / symbols.DSYM_NAME
        self.dwarf = self.dsym / symbols.DWARF
        self.dwarf.parent.mkdir(parents=True)
        self.dwarf.write_bytes(b"synthetic symbols")
        (self.dsym / "Contents/Info.plist").write_bytes(b"metadata")
        (self.dsym / "Source.swift").write_bytes(b"must not be uploaded")
        self.ipa = self.runner / "Example.ipa"
        with zipfile.ZipFile(self.ipa, "w") as package:
            package.writestr("Payload/GameJournal.app/GameJournal", b"exported executable")

    def test_stage_and_upload_only_verified_symbol_bundle(self):
        with patch.object(symbols, "uuids", return_value={("matching-uuid", "arm64")}) as uuids:
            stage = symbols.stage(self.archive, self.ipa, self.runner)
        self.assertEqual(uuids.call_count, 2)
        self.assertEqual(list(stage.iterdir()), [stage / symbols.DSYM_NAME])
        self.assertFalse((stage / symbols.DSYM_NAME / "Source.swift").exists())
        with patch.dict(os.environ, RUNNER_TEMP=str(self.runner), HOG_PERSONAL_API_KEY="synthetic"), \
             patch.object(symbols.subprocess, "run") as hog:
            symbols.upload(stage)
        self.assertEqual(hog.call_args.args[0], ["hog", "error-tracking", "upload", "--kind", "dsym", str(stage)])
        self.assertNotIn("HOG_PERSONAL_API_KEY", hog.call_args.kwargs["env"])

    def test_wrong_or_missing_uuid_cannot_stage(self):
        for uuid in (set(), {("different-uuid", "arm64")}):
            with patch.object(symbols, "uuids", side_effect=[{("matching-uuid", "arm64")}, uuid]):
                with self.assertRaises(ValueError):
                    symbols.stage(self.archive, self.ipa, self.runner)
        self.assertFalse(list(self.runner.glob("posthog-dsym-*")))

    def test_missing_bundle_does_not_invoke_hog(self):
        with patch.dict(os.environ, RUNNER_TEMP=str(self.runner)), \
             patch.object(symbols.subprocess, "run") as hog:
            with self.assertRaises(ValueError):
                symbols.upload(self.archive)
        hog.assert_not_called()
