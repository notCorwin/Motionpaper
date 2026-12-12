#!/usr/bin/env python3
"""Verify playback startup, automatic retries, and localized app windows."""

from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os
from pathlib import Path
import platform
import plistlib
import shutil
import subprocess
import sys
import tempfile
import time
import uuid


WALLPAPER = "/System/Library/PrivateFrameworks/Wallpaper.framework/Versions/A/Wallpaper"
ACQUIRE_DELAY_SECONDS = 0.6
RETRY_DELAY_SECONDS = 3


def run(*arguments):
    subprocess.run(arguments, check=True, capture_output=True, text=True, timeout=30)


def fixture_cache_directory():
    configured = os.environ.get("MOTIONPAPER_FIXTURE_CACHE_DIR")
    if configured:
        return Path(configured).expanduser().resolve()
    build_dir = Path(__file__).resolve().parents[1] / ".build"
    if build_dir.is_dir():
        return build_dir / "verification-fixtures"
    return None


def compile_fixture(directory):
    framework = directory / "Wallpaper.framework/Versions/A/Wallpaper"
    framework.parent.mkdir(parents=True)
    fixture = Path(__file__).parent / "fixtures/WallpaperAssertion.swift"
    cache_dir = fixture_cache_directory()
    if cache_dir is not None:
        swift_version = subprocess.run(
            ("xcrun", "swiftc", "--version"), check=True, capture_output=True, text=True, timeout=30
        ).stdout
        key = hashlib.sha256(
            fixture.read_bytes() + f"|{swift_version}|{platform.machine()}|swift".encode("utf-8")
        ).hexdigest()[:24]
        cached = cache_dir / f"Wallpaper-swift-{key}.dylib"
        if cached.is_file():
            shutil.copy2(cached, framework)
            return directory
        cache_dir.mkdir(parents=True, exist_ok=True)
        temporary = cache_dir / f"{cached.name}.{os.getpid()}.{uuid.uuid4().hex}.tmp"
        try:
            run(
                "xcrun", "swiftc", "-swift-version", "6", "-parse-as-library", "-emit-library",
                "-module-name", "Wallpaper", str(fixture), "-Xlinker", "-install_name",
                "-Xlinker", WALLPAPER, "-o", str(temporary),
            )
            os.replace(temporary, cached)
        finally:
            if temporary.exists():
                temporary.unlink(missing_ok=True)
        shutil.copy2(cached, framework)
        return directory
    run(
        "xcrun", "swiftc", "-swift-version", "6", "-parse-as-library", "-emit-library",
        "-module-name", "Wallpaper", str(fixture), "-Xlinker", "-install_name",
        "-Xlinker", WALLPAPER, "-o", str(framework),
    )
    return directory


def make_application(root, binary, scenario):
    application = root / f"Motionpaper-{scenario}.app"
    contents = application / "Contents"
    executable = contents / "MacOS/Motionpaper"
    executable.parent.mkdir(parents=True)
    shutil.copy2(binary, executable)
    resources = contents / "Resources"
    resources.mkdir()
    repo_root = Path(__file__).resolve().parents[1]
    shutil.copy2(repo_root / "assets/AppIcon.png", resources / "AppIcon.png")
    for locale in ("en.lproj", "zh-Hans.lproj"):
        shutil.copytree(repo_root / "Support/Localization" / locale, resources / locale)
    with (contents / "Info.plist").open("wb") as stream:
        plistlib.dump(
            {
                "CFBundleDevelopmentRegion": "en",
                "CFBundleLocalizations": ["en", "zh-Hans"],
                "CFBundleIdentifier": f"local.motionpaper.playback-test.{uuid.uuid4().hex}",
                "CFBundleExecutable": "Motionpaper",
                "CFBundleName": "Motionpaper",
                "CFBundleIconFile": "AppIcon.png",
                "CFBundlePackageType": "APPL",
                "LSUIElement": True,
                "CFBundleShortVersionString": "1.0.0",
                "MotionpaperRepositoryURL": "https://github.com/notCorwin/Motionpaper",
            },
            stream,
        )
    return executable.absolute()


def launch_case(root, binary, fixture_directory, scenario, should_fail, retry=False):
    executable = make_application(root, binary, scenario)
    verification_directory = root / f"verification-{scenario}"
    log = root / f"assertions-{scenario}.log"
    environment = dict(os.environ)
    environment.pop("MOTIONPAPER_ASSERTION_ACQUIRE_FAIL", None)
    environment.pop("MOTIONPAPER_ASSERTION_ACQUIRE_FAIL_ONCE", None)
    environment.update(
        DYLD_FRAMEWORK_PATH=str(fixture_directory),
        MOTIONPAPER_ASSERTION_ACQUIRE_DELAY_SECONDS=str(ACQUIRE_DELAY_SECONDS),
        MOTIONPAPER_ASSERTION_RELEASE_LOG=str(log),
        MOTIONPAPER_VERIFICATION_DIRECTORY=str(verification_directory),
    )
    if should_fail:
        environment["MOTIONPAPER_ASSERTION_ACQUIRE_FAIL"] = "1"
    if retry:
        environment["MOTIONPAPER_ASSERTION_ACQUIRE_FAIL_ONCE"] = "1"

    process_started_monotonic = time.clock_gettime(time.CLOCK_MONOTONIC)
    arguments = [str(executable), "--background", "--verify-playback-launch"]
    if retry:
        arguments.append("--verify-playback-retry")
    process = subprocess.Popen(arguments, env=environment, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                               text=True)
    try:
        stdout, stderr = process.communicate(timeout=20)
    except subprocess.TimeoutExpired as error:
        process.kill()
        stdout, stderr = process.communicate()
        raise RuntimeError(f"{scenario} app did not terminate within 20 seconds\n{stdout}\n{stderr}") from error
    if process.returncode != 0:
        raise RuntimeError(f"{scenario} app exited {process.returncode}\n{stdout}\n{stderr}")

    report_path = verification_directory / "verification.json"
    if not report_path.is_file():
        raise RuntimeError(f"{scenario} app did not write {report_path}\n{stdout}\n{stderr}")
    report = json.loads(report_path.read_text(encoding="utf-8"))
    if report.get("phase") != "terminated" or report.get("pid") != process.pid:
        raise RuntimeError(f"Unexpected {scenario} termination report: {report}")
    if report.get("shutdownState") != "disabled":
        raise RuntimeError(f"{scenario} app did not shut down playback: {report}")

    events = [line.split() for line in log.read_text(encoding="utf-8").splitlines()] if log.exists() else []
    if should_fail:
        if not str(report.get("state", "")).startswith("retrying("):
            raise RuntimeError(f"Delayed fixture failure was not reflected in the report: {report}")
        if [event[0] for event in events] != ["failed"]:
            raise RuntimeError(f"Expected only a failed acquisition event, got: {events}")
        return report

    if report.get("state") != "enabled":
        raise RuntimeError(f"Delayed fixture success did not reach enabled playback: {report}")
    expected_events = ["failed", "acquired", "released"] if retry else ["acquired", "released"]
    if [event[0] for event in events] != expected_events:
        raise RuntimeError(f"Expected {expected_events}, got: {events}")
    acquired = events[1] if retry else events[0]
    acquired_monotonic = float(acquired[1])
    if acquired_monotonic - process_started_monotonic < max(0.2, ACQUIRE_DELAY_SECONDS - 0.25):
        raise RuntimeError(f"Fixture acquisition was not delayed as requested: {events[0]}")
    if retry and acquired_monotonic - float(events[0][1]) < ACQUIRE_DELAY_SECONDS + RETRY_DELAY_SECONDS - 0.4:
        raise RuntimeError(f"Playback retried before the automatic delay elapsed: {events}")

    return report


def verify_window(root, binary, fixture_directory, language):
    executable = make_application(root, binary, f"window-{language}")
    output = root / f"window-{language}"
    environment = dict(os.environ, DYLD_FRAMEWORK_PATH=str(fixture_directory),
                       MOTIONPAPER_VERIFICATION_DIRECTORY=str(output))
    environment.pop("MOTIONPAPER_ASSERTION_ACQUIRE_FAIL", None)
    environment.pop("MOTIONPAPER_ASSERTION_ACQUIRE_FAIL_ONCE", None)
    environment.pop("MOTIONPAPER_ASSERTION_ACQUIRE_DELAY_SECONDS", None)
    run_result = subprocess.run([str(executable), "-AppleLanguages", f"({language})", "--verify-ui"],
                                env=environment, capture_output=True, text=True, timeout=20)
    if run_result.returncode != 0:
        raise RuntimeError(f"{language} window verification failed: {run_result.stderr}")
    report = json.loads((output / "verification.json").read_text())
    background_action = "转入后台运行" if language == "zh-Hans" else "Run in Background"
    if (report.get("phase") != "terminated" or report.get("shutdownState") != "disabled"
            or not report.get("mainWindowVerified") or background_action not in report.get("controls", [])):
        raise RuntimeError(f"Unexpected {language} window report: {report}")


def main():
    if len(sys.argv) != 2:
        raise SystemExit(f"Usage: {Path(sys.argv[0]).name} <debug-Motionpaper-binary>")
    binary = Path(sys.argv[1]).resolve(strict=True)
    with tempfile.TemporaryDirectory(prefix="motionpaper-playback-") as temporary:
        root = Path(temporary).absolute()
        fixture_directory = compile_fixture(root / "fixture")
        with ThreadPoolExecutor(max_workers=5) as executor:
            success_future = executor.submit(
                launch_case, root, binary, fixture_directory, "success", False
            )
            failure_future = executor.submit(
                launch_case, root, binary, fixture_directory, "failure", True
            )
            retry_future = executor.submit(
                launch_case, root, binary, fixture_directory, "retry", False, True
            )
            window_futures = [
                executor.submit(verify_window, root, binary, fixture_directory, language)
                for language in ("zh-Hans", "en")
            ]
            success = success_future.result()
            failure = failure_future.result()
            retry_future.result()
            for future in window_futures:
                future.result()
    print("Verified delayed acquisition, failure, automatic retry and shutdown of playback.")
    print("Verified English and Simplified Chinese windows.")
    print(f"Reports: success={success['phase']}/{success['state']}, failure={failure['phase']}/{failure['state']}")


if __name__ == "__main__":
    main()
