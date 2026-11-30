"""Contract tests for scripts/verify-release-metadata.py."""

import base64
import importlib.util
from pathlib import Path
import plistlib
import tempfile
import unittest


spec = importlib.util.spec_from_file_location(
    "verify_release_metadata",
    Path(__file__).with_name("verify-release-metadata.py"),
)
metadata = importlib.util.module_from_spec(spec)
spec.loader.exec_module(metadata)


class VerifyReleaseMetadataTests(unittest.TestCase):
    def make_repo(self, root: Path, version="1.2.3", bundle_version=None,
                  en_strings='"a" = "A";\n', zh_strings='"a" = "甲";\n',
                  public_key="", include_notes=True, include_template=True):
        support = root / "Support"
        notes = support / "ReleaseNotes"
        en_dir = support / "Localization" / "en.lproj"
        zh_dir = support / "Localization" / "zh-Hans.lproj"
        for directory in (notes, en_dir, zh_dir):
            directory.mkdir(parents=True, exist_ok=True)
        with (support / "Info.plist").open("wb") as stream:
            plistlib.dump({
                "CFBundleDevelopmentRegion": "en",
                "CFBundleLocalizations": ["en", "zh-Hans"],
                "CFBundleShortVersionString": version,
                "CFBundleVersion": bundle_version or version,
                "MotionpaperUpdatePublicKey": public_key,
            }, stream)
        if include_template:
            (notes / "TEMPLATE.md").write_text("# Template\n", encoding="utf-8")
        if include_notes:
            (notes / f"{version}.md").write_text("Release notes\n", encoding="utf-8")
        (en_dir / "Localizable.strings").write_text(en_strings, encoding="utf-8")
        (zh_dir / "Localizable.strings").write_text(zh_strings, encoding="utf-8")

    def test_actual_repository_passes_metadata_checks(self):
        repo_root = Path(__file__).resolve().parents[1]
        summary = metadata.verify_repository(repo_root)
        self.assertEqual(summary["version"], "1.1.0")
        self.assertGreater(summary["localizationKeys"], 30)

    def test_expected_version_mismatch_is_rejected(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self.make_repo(root, version="1.2.3")
            summary = metadata.verify_repository(root, expected_version="1.2.3")
            self.assertEqual(summary["version"], "1.2.3")
            with self.assertRaisesRegex(metadata.MetadataError, "does not match expected"):
                metadata.verify_repository(root, expected_version="1.2.4")

    def test_missing_release_notes_or_template_is_rejected(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self.make_repo(root, include_notes=False)
            with self.assertRaisesRegex(metadata.MetadataError, "release notes"):
                metadata.verify_repository(root)
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self.make_repo(root, include_template=False)
            with self.assertRaisesRegex(metadata.MetadataError, "template"):
                metadata.verify_repository(root)

    def test_localization_key_mismatch_and_invalid_public_key_are_rejected(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self.make_repo(root, en_strings='"a" = "A";\n"b" = "B";\n', zh_strings='"a" = "甲";\n')
            with self.assertRaisesRegex(metadata.MetadataError, "localization key mismatch"):
                metadata.verify_repository(root)
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            self.make_repo(root, public_key="not-32-bytes")
            with self.assertRaisesRegex(metadata.MetadataError, "MotionpaperUpdatePublicKey"):
                metadata.verify_repository(root)
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            valid_key = base64.b64encode(b"\x01" * 32).decode("ascii")
            self.make_repo(root, public_key=valid_key)
            self.assertEqual(metadata.verify_repository(root)["version"], "1.2.3")


if __name__ == "__main__":
    unittest.main()
