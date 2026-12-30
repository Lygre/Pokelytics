"""Protect the two archive actions in Xcode Cloud's internal TestFlight workflow."""
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import urllib.request
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
REPO = "Lygre/Pokelytics"
REMOTE = f"https://github.com/{REPO}.git"
WORKFLOW = "TestFlight Release"
SCHEMES = {"iOS": "Pokelytics", "macOS": "PokelyticsMac"}
BUNDLE = "app.pokelytics.rebuild"
VERSION = r"(?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){1,2}"
TAG = re.compile(rf"tf-({VERSION})-beta\.([1-9][0-9]*)")


def require(ok, message):
    if not ok:
        raise ValueError(message)


def git(*args):
    return subprocess.check_output(["git", *args], cwd=ROOT, text=True, timeout=60).strip()


def check_refs(tag, sha):
    # CI_BRANCH is unavailable for a tag. Inspect the live branch and peel
    # annotated tags explicitly, including in shallow Xcode Cloud checkouts.
    ref = "refs/tags/" + tag
    result = git("ls-remote", REMOTE, "refs/heads/testflight", ref, ref + "^{}")
    refs = {name: value for value, name in (line.split() for line in result.splitlines())}
    require(refs.get("refs/heads/testflight") == sha and refs.get(ref + "^{}", refs.get(ref)) == sha,
            "The published tag and the current testflight tip must both match the checkout")


def check_build(sha):
    # This is a public repository. Never forward cloud signing credentials.
    url = (f"https://api.github.com/repos/{REPO}/actions/workflows/verify.yml/runs"
           f"?event=push&branch=development&head_sha={sha}&per_page=1")
    with urllib.request.urlopen(url, timeout=30) as response:
        runs = json.load(response)["workflow_runs"]
    require(runs and runs[0]["head_sha"] == sha and runs[0]["head_branch"] == "development"
            and runs[0]["event"] == "push" and runs[0]["conclusion"] == "success",
            "Verify rebuild must pass on this exact development commit")


def validate_project(root):
    for scheme in SCHEMES.values():
        file = root / "Pokelytics.xcodeproj/xcshareddata/xcschemes" / (scheme + ".xcscheme")
        tree = ET.parse(file)
        require(tree.find("./ArchiveAction[@buildConfiguration='Release']") is not None,
                f"{scheme} must archive Release")
        apps = tree.findall(".//BuildActionEntry[@buildForArchiving='YES']/BuildableReference")
        require(any(node.get("BuildableName") == scheme + ".app" for node in apps),
                f"Missing archivable {scheme}.app")
    notes = root / "TestFlight/WhatToTest.en-US.txt"
    body = notes.read_text(encoding="utf-8")
    require(not notes.is_symlink() and body.strip() and len(body) <= 4000 and "\x00" not in body,
            "Missing or invalid TestFlight notes")


def prepare(root, team):
    require(re.fullmatch("[A-Z0-9]{10}", team), "Invalid signing team")
    validate_project(root)
    # Refuse to replace a developer's local signing overrides.
    with (root / "Config/LocalCloud.xcconfig").open("x", encoding="utf-8") as config:
        config.write(f'#include "TestFlight.xcconfig"\nDEVELOPMENT_TEAM = {team}\n')


def verify_archive(root, env, version):
    require(env["CI_XCODEBUILD_EXIT_CODE"] == "0", "Archive failed")
    path = Path(env["CI_ARCHIVE_PATH"])
    apps = list((path / "Products/Applications").glob("*.app"))
    platform = env["CI_PRODUCT_PLATFORM"]
    mac = platform == "macOS"
    require(len(apps) == 1 and apps[0].name == SCHEMES[platform] + ".app", "Wrong archive product")
    info = plistlib.loads((apps[0] / ("Contents/Info.plist" if mac else "Info.plist")).read_bytes())
    require(info.get("CFBundleIdentifier") == BUNDLE and info.get("CFBundleShortVersionString") == version,
            "Archive bundle identifier or marketing version does not match the release")
    require(info.get("PokelyticsCloudContainer") == "iCloud." + BUNDLE
            and info.get("PokelyticsCloudEnvironment") == "Production",
            "A production CloudKit configuration is required")
    require(re.fullmatch(r"[0-9]+(?:\.[0-9]+){0,2}", str(info.get("CFBundleVersion", ""))),
            "Missing archive build number")
    # The archive itself can be unsigned. Inspect the exported product when
    # available, and record the final distributed build IDs at sign-off.
    signed = env.get("CI_APP_STORE_SIGNED_APP_PATH")
    if signed:
        subprocess.run([sys.executable, "-I", str(root / "Tools/Signing/verify.py"), "testflight", signed,
                        "--platform", platform.lower(), "--team", env["CI_TEAM_ID"], "--version", version],
                       check=True)
    else:
        print("Signed export unavailable in this action. Verify distribution entitlements before approval.")
    print(f"Checked {platform} {version} archive for {env['CI_COMMIT']} in build {env['CI_BUILD_NUMBER']}")


def run(phase, env):
    if env.get("CI_XCODEBUILD_ACTION") != "archive":
        return
    tag = env.get("CI_TAG", "")
    ref = env.get("CI_GIT_REF", "")
    if env.get("CI_WORKFLOW") != WORKFLOW:
        require(not (tag.startswith("tf-") or ref.startswith("refs/tags/tf-")
                     or env.get("CLOUDFLIGHT_RELEASE") == "1"), "Unexpected release workflow")
        return
    match = TAG.fullmatch(tag)
    require(match and ref == "refs/tags/" + tag and env.get("CI_START_CONDITION") == "push"
            and not env.get("CI_PULL_REQUEST_NUMBER") and not env.get("CI_BRANCH"),
            "Release archives require a new tf-<version>-beta.<number> tag push")
    require(env["CI_BUNDLE_ID"] == BUNDLE and env["CI_PRODUCT_PLATFORM"] in SCHEMES
            and env["CI_XCODE_SCHEME"] == SCHEMES[env["CI_PRODUCT_PLATFORM"]], "Wrong product or scheme")
    sha = env["CI_COMMIT"]
    require(re.fullmatch("[0-9a-f]{40}", sha) and git("rev-parse", "HEAD") == sha, "Checkout mismatch")
    check_refs(tag, sha)
    if phase == "pre":
        check_build(sha)
        prepare(ROOT, env["CI_TEAM_ID"])
    elif phase == "post":
        verify_archive(ROOT, env, match[1])
    else:
        raise ValueError("Expected pre or post")


if __name__ == "__main__":
    try:
        run(sys.argv[1], os.environ)
    except (ValueError, KeyError, OSError, TypeError, ET.ParseError, plistlib.InvalidFileException,
            subprocess.SubprocessError) as error:
        sys.exit(f"Internal TestFlight archive stopped. {error}")
