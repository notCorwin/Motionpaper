#!/usr/bin/env python3
"""Verify release metadata, ReleaseNotes templates, and localization consistency."""

import argparse
import base64
import json
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys


VERSION_RE = re.compile(r"^(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\Z")
STRING_ENTRY_RE = re.compile(r'^\s*"((?:[^"\\]|\\.)+)"\s*=\s*"((?:[^"\\]|\\.)*)"\s*;\s*$')


class MetadataError(Exception):
    pass


def parse_strings_file(path: Path) -> dict[str, str]:
    if not path.is_file():
        raise MetadataError(f"missing localization file: {path}")
    plutil = shutil.which("plutil")
    if plutil:
        result = subprocess.run(
            [plutil, "-convert", "json", "-o", "-", str(path)],
            text=True, capture_output=True, check=False,
        )
        if result.returncode != 0:
            detail = result.stderr.strip() or result.stdout.strip()
            raise MetadataError(f"invalid .strings file {path}: {detail}")
        parsed = json.loads(result.stdout)
        if not isinstance(parsed, dict):
            raise MetadataError(f"localization file {path} did not decode to an object")
        return {str(k): str(v) for k, v in parsed.items()}

    # Portable fallback for non-macOS runners (e.g. ubuntu-latest).
    entries: dict[str, str] = {}
    for line_no, raw_line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        line = raw_line.strip()
        if not line or line.startswith("/*") or line.startswith("//") or line.startswith("*"):
            continue
        match = STRING_ENTRY_RE.match(line)
        if not match:
            raise MetadataError(f"invalid .strings entry at {path}:{line_no}: {raw_line}")
        key, value = match.group(1), match.group(2)
        if key in entries:
            raise MetadataError(f"duplicate localization key {key!r} in {path}")
        entries[key] = value
    return entries


def verify_repository(root: Path, expected_version: str | None = None) -> dict:
    info_path = root / "Support" / "Info.plist"
    if not info_path.is_file():
        raise MetadataError(f"missing Info.plist: {info_path}")
    with info_path.open("rb") as stream:
        info = plistlib.load(stream)

    short_version = info.get("CFBundleShortVersionString")
    bundle_version = info.get("CFBundleVersion")
    if not isinstance(short_version, str) or not VERSION_RE.fullmatch(short_version):
        raise MetadataError(f"invalid CFBundleShortVersionString: {short_version!r}")
    if bundle_version != short_version:
        raise MetadataError(f"CFBundleVersion ({bundle_version!r}) != CFBundleShortVersionString ({short_version!r})")

    if expected_version is not None:
        if not VERSION_RE.fullmatch(expected_version):
            raise MetadataError(f"invalid expected version: {expected_version!r}")
        if short_version != expected_version:
            raise MetadataError(
                f"Support/Info.plist version ({short_version}) does not match expected release version ({expected_version})"
            )

    localizations = info.get("CFBundleLocalizations")
    if not isinstance(localizations, list) or set(localizations) != {"en", "zh-Hans"}:
        raise MetadataError(f"CFBundleLocalizations must contain en and zh-Hans, got: {localizations!r}")

    public_key = info.get("MotionpaperUpdatePublicKey", "")
    if not isinstance(public_key, str):
        raise MetadataError("MotionpaperUpdatePublicKey must be a string")
    if public_key.strip():
        try:
            raw = base64.b64decode(public_key.strip(), validate=True)
        except ValueError as error:
            raise MetadataError("MotionpaperUpdatePublicKey is not valid base64") from error
        if len(raw) != 32:
            raise MetadataError("MotionpaperUpdatePublicKey must decode to 32 bytes")

    release_notes_dir = root / "Support" / "ReleaseNotes"
    template_path = release_notes_dir / "TEMPLATE.md"
    if not template_path.is_file() or not template_path.read_text(encoding="utf-8").strip():
        raise MetadataError(f"missing or empty release notes template: {template_path}")

    notes_version = expected_version or short_version
    notes_path = release_notes_dir / f"{notes_version}.md"
    if not notes_path.is_file() or not notes_path.read_text(encoding="utf-8").strip():
        raise MetadataError(f"missing or empty release notes for version {notes_version}: {notes_path}")

    en_strings = parse_strings_file(root / "Support" / "Localization" / "en.lproj" / "Localizable.strings")
    zh_strings = parse_strings_file(root / "Support" / "Localization" / "zh-Hans.lproj" / "Localizable.strings")
    missing_in_en = sorted(set(zh_strings) - set(en_strings))
    missing_in_zh = sorted(set(en_strings) - set(zh_strings))
    if missing_in_en or missing_in_zh:
        raise MetadataError(
            f"localization key mismatch (missing in en: {missing_in_en}, missing in zh-Hans: {missing_in_zh})"
        )
    empty_keys = [k for k, v in en_strings.items() if not v.strip()] + [
        k for k, v in zh_strings.items() if not v.strip()
    ]
    if empty_keys:
        raise MetadataError(f"empty localization values for keys: {sorted(set(empty_keys))}")

    return {
        "version": short_version,
        "releaseNotes": str(notes_path),
        "localizationKeys": len(en_strings),
    }


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--root", type=Path, default=Path(__file__).resolve().parents[1])
    parser.add_argument("--expected-version", default=None)
    args = parser.parse_args()
    summary = verify_repository(args.root, expected_version=args.expected_version)
    print(
        f"Verified release metadata for v{summary['version']} "
        f"({summary['localizationKeys']} localization keys)."
    )


if __name__ == "__main__":
    try:
        main()
    except (MetadataError, OSError, ValueError) as error:
        print(f"error: {error}", file=sys.stderr)
        sys.exit(1)
