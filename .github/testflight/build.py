"""Validate the Git ref, test each target and produce transportable ad-hoc archives."""

import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import xml.etree.ElementTree as ET

VERSION = r"(?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){1,2}"
TAG = re.compile(rf"gha-tf-({VERSION})-beta\.([1-9][0-9]*)")
DESTINATIONS = {"iOS": "platform=iOS Simulator,name=iPhone 17,OS=latest",
                "macOS": "platform=macOS,arch=arm64"}


def require(ok, message):
    if not ok:
        raise ValueError(message)


def config(path):
    app = json.loads(path.read_text(encoding="utf-8"))
    require(set(app) == {"container", "bundleId", "schemes", "swiftTest", "branch", "buildOffset"},
            "Check app.json against an example profile")
    name = app["container"]
    require(isinstance(name, str) and not Path(name).is_absolute() and ".." not in Path(name).parts
            and name.endswith((".xcodeproj", ".xcworkspace")), "Expected a relative project/workspace")
    require(re.fullmatch(r"[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+", app["bundleId"]), "Invalid bundle ID")
    require(isinstance(app["schemes"], dict) and app["schemes"], "Set at least one scheme")
    for platform, scheme in app["schemes"].items():
        require(platform in DESTINATIONS and scheme and Path(scheme).name == scheme
                and "\n" not in scheme, "Invalid platform or scheme")
    require(type(app["swiftTest"]) is bool, "swiftTest must be boolean")
    require(type(app["buildOffset"]) is int and 0 <= app["buildOffset"] < 9999, "Invalid build offset")
    require(re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_./-]*", app["branch"]) and ".." not in app["branch"],
            "Set one literal release branch")
    return app


def static_checks(root, app):
    container = root / app["container"]
    require(container.resolve().is_relative_to(root.resolve()), "Container outside the repository")
    marker = "project.pbxproj" if container.suffix == ".xcodeproj" else "contents.xcworkspacedata"
    files = [container / marker]
    if app["swiftTest"]:
        files.append(root / "Package.swift")
    for path in files:
        require(path.is_file(), f"Missing {path}")
    for scheme in set(app["schemes"].values()):
        path = container / "xcshareddata/xcschemes" / (scheme + ".xcscheme")
        require(path.is_file(), f"Share and commit the scheme at {path}")
        tree = ET.parse(path)
        apps = tree.findall(".//BuildActionEntry[@buildForArchiving='YES']/BuildableReference")
        require(tree.find("./ArchiveAction[@buildConfiguration='Release']") is not None and
                any(x.get("BuildableName", "").endswith(".app") for x in apps),
                f"{scheme} needs an app enabled for Release archiving")
        tests = tree.findall("./TestAction/Testables/TestableReference")
        require(any(t.get("skipped") != "YES" for t in tests) or
                tree.find("./TestAction/TestPlans/TestPlanReference") is not None,
                f"{scheme} needs a test target or test plan")
        files.append(path)
    return files


def event_version(app, env):
    ref = env["GITHUB_REF"]
    if env["GITHUB_EVENT_NAME"] == "workflow_dispatch":
        require(ref == "refs/heads/" + app["branch"], "Select the configured release branch")
        require(env.get("MODE") in {"verify", "release"}, "Select verify or release")
        return None
    require(env["GITHUB_EVENT_NAME"] == "push" and ref.startswith("refs/tags/"), "Unexpected trigger")
    event = json.loads(Path(env["GITHUB_EVENT_PATH"]).read_text())
    require(event.get("created") is True and not event.get("deleted") and not event.get("forced"),
            "Only newly created tags may release")
    match = TAG.fullmatch(ref.removeprefix("refs/tags/"))
    require(match, "Use a tag such as gha-tf-2.1-beta.1")
    return match[1]


def check_commit(app, sha):
    head = subprocess.check_output(["git", "rev-parse", "HEAD"], text=True).strip()
    require(head == sha, "Unexpected checkout")
    subprocess.run(["git", "merge-base", "--is-ancestor", head, "refs/remotes/origin/" + app["branch"]],
                   check=True)


def build_number(offset, run_number):
    number = int(run_number) + offset
    require(int(run_number) > 0 and number <= 9999, "Choose a supported build counter before releasing")
    return str(number)


def xcode_args(app, platform):
    name = app["container"]
    return ["xcodebuild", "-project" if name.endswith(".xcodeproj") else "-workspace",
            name, "-scheme", app["schemes"][platform]]


def marketing_version(app):
    versions = set()
    for platform in app["schemes"]:
        args = xcode_args(app, platform) + ["-configuration", "Release", "-destination",
                                           "generic/platform=" + platform, "-showBuildSettings", "-json"]
        settings = json.loads(subprocess.check_output(args))
        matches = [x["buildSettings"] for x in settings
                   if x["buildSettings"].get("PRODUCT_TYPE") == "com.apple.product-type.application"
                   and x["buildSettings"].get("PRODUCT_BUNDLE_IDENTIFIER") == app["bundleId"]]
        require(len(matches) == 1, f"Expected one matching {platform} app. Check bundleId and scheme.")
        version = matches[0].get("MARKETING_VERSION", "")
        require(re.fullmatch(VERSION, version), f"Invalid {platform} marketing version")
        versions.add(version)
    require(len(versions) == 1, "Match marketing versions across selected platforms")
    return versions.pop()


def test(app, team):
    if app["swiftTest"]:
        subprocess.run(["swift", "test"], check=True)
    for platform in app["schemes"]:
        subprocess.run(xcode_args(app, platform) + [f"DEVELOPMENT_TEAM={team}", "-destination", DESTINATIONS[platform],
                       "-configuration", "Debug", "-parallel-testing-enabled", "NO",
                       "CODE_SIGN_IDENTITY=-", "AD_HOC_CODE_SIGNING_ALLOWED=YES", "test"], check=True)


def inspect(path, app, platform, version, number):
    apps = list((path / "Products/Applications").glob("*.app"))
    require(len(apps) == 1, "Expected exactly one archived app")
    mac = platform == "macOS"
    info = apps[0] / ("Contents/Info.plist" if mac else "Info.plist")
    with info.open("rb") as fh:
        data = plistlib.load(fh)
    for key, expected in (("CFBundleIdentifier", app["bundleId"]), ("CFBundleVersion", number),
                          ("CFBundleShortVersionString", version),
                          ("DTPlatformName", "macosx" if mac else "iphoneos")):
        require(data.get(key) == expected, f"{platform} archive has unexpected {key}")
    if data.get("ITSAppUsesNonExemptEncryption") is not False:
        print("Review export compliance in App Store Connect if prompted.")
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(apps[0])], check=True)
    if mac:
        entitlements = subprocess.check_output(["codesign", "-d", "--entitlements", "-", "--xml", str(apps[0])])
        require(plistlib.loads(entitlements).get("com.apple.security.app-sandbox") is True,
                "Enable App Sandbox on the Mac target")


def archive(app, platform, version, number, temp, team):
    path = temp / (platform + ".xcarchive")
    args = xcode_args(app, platform) + [
        "-configuration", "Release", "-destination", "generic/platform=" + platform,
        "-archivePath", str(path), "CODE_SIGN_IDENTITY=-", "AD_HOC_CODE_SIGNING_ALLOWED=YES",
        "CODE_SIGN_STYLE=Automatic", f"CURRENT_PROJECT_VERSION={number}", f"DEVELOPMENT_TEAM={team}", "archive"]
    # Do not log command arguments, which contain the team identifier.
    if subprocess.run(args).returncode:
        raise ValueError(f"{platform} archive failed. Review the Xcode log.")
    inspect(path, app, platform, version, number)
    tar = temp / (platform + ".tar")
    subprocess.run(["tar", "-cf", str(tar), "-C", str(temp), path.name], check=True)
    digest = hashlib.sha256()
    with tar.open("rb") as f:
        for block in iter(lambda: f.read(1024 * 1024), b""):
            digest.update(block)
    return digest.hexdigest()


def run(env):
    root = Path.cwd()
    app = config(root / ".github/testflight/app.json")
    expected = event_version(app, env)
    check_commit(app, env["GITHUB_SHA"])
    static_checks(root, app)
    team = env.get("APPLE_TEAM_ID", "").strip()
    require(re.fullmatch("[A-Z0-9]{10}", team), "Set the APPLE_TEAM_ID repository secret")
    number = build_number(app["buildOffset"], env["GITHUB_RUN_NUMBER"])
    subprocess.run(["xcodebuild", "-version"], check=True)
    version = marketing_version(app)
    require(not expected or version == expected, f"Tag requests {expected} but project builds {version}")
    test(app, team)
    temp = Path(env["RUNNER_TEMP"]) / "archives"
    temp.mkdir(mode=0o700)
    digests = {p: archive(app, p, version, number, temp, team) for p in app["schemes"]}
    with Path(env["GITHUB_OUTPUT"]).open("a") as out:
        print(f"version={version}\nbuild={number}\nplatforms={json.dumps(list(digests))}", file=out)
        print(f"digests={json.dumps(digests)}\nattempt={env['GITHUB_RUN_ATTEMPT']}", file=out)
    with Path(env["GITHUB_STEP_SUMMARY"]).open("a") as out:
        print(f"### Tested and archived {version} ({number})\n\n{', '.join(digests)}", file=out)
        if env.get("MODE") == "verify":
            print("\nVerification only. No upload was requested.", file=out)


if __name__ == "__main__":
    try:
        run(os.environ)
    except subprocess.CalledProcessError as error:
        sys.exit(f"Build command failed with status {error.returncode}. Review the test and build logs.")
    except (ValueError, KeyError, OSError, ET.ParseError,
            plistlib.InvalidFileException) as exc:
        sys.exit(f"Build stopped. {exc}")
