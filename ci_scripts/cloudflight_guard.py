"""Self-contained Xcode Cloud hook. Installed next to the app's shared project."""

import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import xml.etree.ElementTree as ET

VERSION = r"(?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){1,2}"
TAG = re.compile(rf"tf-({VERSION})-beta\.([1-9][0-9]*)")
PLATFORMS = ("iOS", "macOS", "tvOS", "visionOS")


def require(ok, message):
    if not ok:
        raise ValueError(message)


def config(path):
    data = json.loads(path.read_text(encoding="utf-8"))
    keys = {"container", "workflow", "bundle_id", "platforms", "manual_branches", "swift_test"}
    require(isinstance(data, dict) and set(data) == keys,
            "Expected settings " + ", ".join(sorted(keys)))
    name = data["container"]
    require(isinstance(name, str) and Path(name).name == name
            and name.endswith((".xcodeproj", ".xcworkspace")), "Use a sibling Xcode project or workspace")
    require(isinstance(data["workflow"], str) and data["workflow"].strip(), "Missing workflow name")
    require(isinstance(data["bundle_id"], str) and re.fullmatch(
        r"[a-zA-Z0-9-]+(?:\.[a-zA-Z0-9-]+)+", data["bundle_id"]), "Invalid app bundle ID")
    require(isinstance(data["platforms"], dict) and data["platforms"], "Specify at least one platform")
    for platform, scheme in data["platforms"].items():
        require(platform in PLATFORMS and isinstance(scheme, str) and scheme.strip()
                and Path(scheme).name == scheme, "Invalid platform or scheme")
    branches = data["manual_branches"]
    require(isinstance(branches, list) and branches and all(
        isinstance(b, str) and re.fullmatch(r"[A-Za-z0-9_][A-Za-z0-9_./-]*", b) and ".." not in b
        for b in branches), "List the exact branches allowed for manual runs")
    require(type(data["swift_test"]) is bool, "swift_test must be a boolean")
    return data


def check_project(root, cfg):
    container = root / cfg["container"]
    is_project = container.suffix == ".xcodeproj"
    marker = container / ("project.pbxproj" if is_project else "contents.xcworkspacedata")
    require(marker.is_file(), f"Missing {marker}")
    required = [marker]
    if cfg["swift_test"]:
        required.append(root / "Package.swift")
        require(required[-1].is_file(), "swift_test requires Package.swift beside the project")
    for scheme in sorted(set(cfg["platforms"].values())):
        file = container / "xcshareddata" / "xcschemes" / (scheme + ".xcscheme")
        require(file.is_file(), f"Share and commit the scheme at {file}")
        tree = ET.parse(file)
        require(tree.find("./ArchiveAction[@buildConfiguration='Release']") is not None,
                f"{scheme} needs a Release archive action")
        apps = tree.findall(".//BuildActionEntry[@buildForArchiving='YES']/BuildableReference")
        require(any(item.get("BuildableName", "").endswith(".app") for item in apps),
                f"{scheme} has no archivable app")
        tests = tree.findall("./TestAction/Testables/TestableReference")
        require(any(t.get("skipped") != "YES" for t in tests)
                or tree.find("./TestAction/TestPlans/TestPlanReference") is not None,
                f"{scheme} needs enabled tests or a test plan")
        required.append(file)
    return required


def validate_text(body, name):
    require(body.strip() and len(body) <= 4000 and "\x00" not in body,
            f"{name} needs 1–4000 characters of tester guidance")


def check_notes(root):
    folder = root / "TestFlight"
    files = sorted(folder.glob("WhatToTest*.txt"))
    require(folder / "WhatToTest.en-US.txt" in files, "Missing WhatToTest.en-US.txt")
    for path in files:
        require(not path.is_symlink() and not folder.is_symlink(), "Use regular files for release notes")
        require(re.fullmatch(r"WhatToTest\.[a-z]{2,3}(?:-[A-Za-z0-9]{2,8})*\.txt", path.name),
                f"Invalid locale filename {path.name}")
        validate_text(path.read_text(encoding="utf-8"), path.name)
    return files


def trigger(cfg, env):
    """Return the requested marketing version, or None for a manual branch run."""
    require(not env.get("CI_PULL_REQUEST_NUMBER"), "Pull requests cannot release")
    source = env.get("CI_START_CONDITION")
    manual = source in {"manual", "manual_rebuild"}
    require(manual or source == "push", "Only release tags or manual runs are allowed")
    ref = env.get("CI_GIT_REF", "")
    tag = env.get("CI_TAG") or (ref[10:] if ref.startswith("refs/tags/") else "")
    branch = env.get("CI_BRANCH") or (ref[11:] if ref.startswith("refs/heads/") else "")
    if tag:
        match = TAG.fullmatch(tag)
        require(match and not branch and (not ref or ref == f"refs/tags/{tag}"),
                "Expected one unambiguous tag like tf-2.1-beta.1")
        return match[1]
    require(manual and branch in cfg["manual_branches"] and (not ref or ref == f"refs/heads/{branch}"),
            "Use a release tag or start manually from a configured branch")
    return None


def verify_archive(cfg, env, expected):
    path = Path(env["CI_ARCHIVE_PATH"])
    apps = list((path / "Products" / "Applications").glob("*.app"))
    require(len(apps) == 1, "Expected one application in the Xcode archive")
    plist = apps[0] / ("Contents/Info.plist" if env["CI_PRODUCT_PLATFORM"] == "macOS" else "Info.plist")
    with plist.open("rb") as f:
        app = plistlib.load(f)
    require(app.get("CFBundleIdentifier") == cfg["bundle_id"], "Archived bundle ID mismatch")
    version = app.get("CFBundleShortVersionString", "")
    require(isinstance(version, str) and re.fullmatch(VERSION, version), "Invalid marketing version")
    require(expected is None or expected == version, f"Tag expects {expected}, archived {version}")
    build = str(app.get("CFBundleVersion", ""))
    require(re.fullmatch(r"[0-9]+(?:\.[0-9]+){0,2}", build), "Invalid archive build number")
    if app.get("ITSAppUsesNonExemptEncryption") is not False:
        print("Check export compliance in App Store Connect before distribution.")
    # Xcode Cloud can renumber the exported build. Never patch a signed plist.
    print(f"Verified {env['CI_PRODUCT_PLATFORM']} archive {version} ({build}). "
          f"Cloud run {env['CI_BUILD_NUMBER']} / {env['CI_BUILD_ID']}. Check distribution separately.")


def run(phase, root, env):
    action = env.get("CI_XCODEBUILD_ACTION")
    if action != "archive":
        return
    cfg = config(root / "ci_scripts" / "cloudflight.json")
    if env.get("CI_WORKFLOW") != cfg["workflow"]:
        # Keep other workflows independent. Catch accidentally renamed release workflows on tags.
        if (env.get("CLOUDFLIGHT_RELEASE") == "1"
                or env.get("CI_TAG", "").startswith("tf-")
                or env.get("CI_GIT_REF", "").startswith("refs/tags/tf-")):
            raise ValueError("Check the release workflow name in cloudflight.json")
        return
    require(env.get("CI_BUNDLE_ID") == cfg["bundle_id"], "Wrong Xcode Cloud product")
    platform = env.get("CI_PRODUCT_PLATFORM")
    require(platform in cfg["platforms"] and env.get("CI_XCODE_SCHEME") == cfg["platforms"][platform],
            "Unexpected archive platform or scheme")
    expected = trigger(cfg, env)
    if phase == "pre":
        check_project(root, cfg)
        check_notes(root)
        if cfg["swift_test"]:
            print("Running host Swift package tests before archiving", flush=True)
            subprocess.run(["xcrun", "--sdk", "macosx", "swift", "test"], cwd=root, check=True)
    elif phase == "post":
        require(env.get("CI_XCODEBUILD_EXIT_CODE") == "0", "Archive failed. See the Xcode build log.")
        verify_archive(cfg, env, expected)
    else:
        raise ValueError("Expected pre or post")


if __name__ == "__main__":
    try:
        run(sys.argv[1], Path(__file__).resolve().parents[1], os.environ)
    except (ValueError, OSError, KeyError, ET.ParseError, plistlib.InvalidFileException,
            subprocess.CalledProcessError) as error:
        sys.exit(f"CloudFlight stopped the archive. {error}")
