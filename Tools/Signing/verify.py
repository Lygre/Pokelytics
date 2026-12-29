"""Verify local CloudKit, internal TestFlight and separately provisioned iOS PCC builds.

Both apps check settings before CodeSign. A separate iOS target verifies
the signed PCC app. Use cloud for Apple Development builds and testflight
for signed exports. Exporting can replace the profile and signature.
"""
import argparse
from contextlib import contextmanager
import datetime
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile

BUNDLE = "app.pokelytics.rebuild"
CONTAINER = "iCloud." + BUNDLE
PCC = "com.apple.developer.private-cloud-compute"
APP_ID = "application-identifier"
TEAM = "com.apple.developer.team-identifier"
PUSH = "aps-environment"
MAC_PUSH = "com.apple.developer.aps-environment"
MAC_APP_ID = "com.apple.application-identifier"
SANDBOX = "com.apple.security.app-sandbox"
USER_FILES = "com.apple.security.files.user-selected.read-write"
ENVIRONMENT = "com.apple.developer.icloud-container-environment"
CONTAINERS = "com.apple.developer.icloud-container-identifiers"
SERVICES = "com.apple.developer.icloud-services"


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def check_cloud(entitlements, container, scope, *, mac=False):
    push = MAC_PUSH if mac else PUSH
    if mac:
        require(entitlements.get(SANDBOX) is True and entitlements.get(USER_FILES) is True,
                f"{scope} must sandbox the Mac app and support user-selected files")
    require((PUSH if mac else MAC_PUSH) not in entitlements, f"{scope} uses the wrong platform's push key")
    if container:
        require(entitlements.get(push) in ("development", "production")
                and entitlements.get(CONTAINERS) == [container]
                and entitlements.get(SERVICES) == ["CloudKit"],
                f"{scope} is missing the requested CloudKit container, service or push environment")
    else:
        require(not {push, CONTAINERS, SERVICES, ENVIRONMENT}.intersection(entitlements),
                f"{scope} unexpectedly enables push or iCloud")


def check_settings(env):
    pcc = env["POKELYTICS_PCC"]
    sync = env["POKELYTICS_CLOUDKIT"]
    testflight = env.get("POKELYTICS_TESTFLIGHT", "NO")
    require(all(v in ("YES", "NO") for v in (pcc, sync, testflight)), "Use YES or NO for each capability")
    flags = env.get("SWIFT_ACTIVE_COMPILATION_CONDITIONS", "") + " " + env.get("OTHER_SWIFT_FLAGS", "")
    defines = set(re.findall(r"POKELYTICS_[A-Z_]+", flags))
    require(("POKELYTICS_PCC" in defines) == (pcc == "YES"), "Inconsistent PCC Swift condition")
    path = env.get("CODE_SIGN_ENTITLEMENTS", "")
    ent = plistlib.loads((Path(env["SRCROOT"]) / path).read_bytes()) if path else {}
    mac = env.get("PLATFORM_NAME") == "macosx"
    require(("POKELYTICS_CLOUDKIT" in defines) == (sync == "YES"), "Inconsistent CloudKit Swift condition")
    container = env.get("POKELYTICS_CONTAINER") if sync == "YES" else None
    if testflight == "YES":
        # Xcode Cloud may archive unsigned or ad hoc before it signs the export.
        require(env.get("ACTION") in ("archive", "install") and env.get("CONFIGURATION") == "Release"
                and env.get("PLATFORM_NAME") in ("iphoneos", "macosx"),
                "TestFlight settings require a Release device or native Mac archive")
        require(env.get("PRODUCT_BUNDLE_IDENTIFIER") == BUNDLE
                and re.fullmatch(r"[A-Z0-9]{10}", env.get("DEVELOPMENT_TEAM", ""))
                and env.get("CODE_SIGN_STYLE") == "Automatic",
                "TestFlight requires automatic signing with the Pokélytics App ID and team")
        require(container == CONTAINER and env.get("POKELYTICS_CLOUD_ENVIRONMENT") == "Production"
                and "POKELYTICS_UNSIGNED" not in defines and pcc == "NO",
                "TestFlight requires production CloudKit with PCC disabled")
    elif sync == "YES":
        require(container and re.fullmatch(r"iCloud\.[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*", container),
                "CloudKit requires a container identifier")
        require(env.get("POKELYTICS_CLOUD_ENVIRONMENT") in ("Development", "Production"),
                "Choose Development or Production for the iCloud environment")
        if env.get("CODE_SIGNING_ALLOWED") == "NO":
            require("POKELYTICS_UNSIGNED" in defines, "Unsigned builds must disable live sync")
        elif mac:
            require(env.get("DEVELOPMENT_TEAM") and env.get("EXPANDED_CODE_SIGN_IDENTITY") not in (None, "", "-"),
                    "Use Apple Development signing for Mac sync, or set POKELYTICS_CLOUDKIT=NO")
    check_cloud(ent, "$(POKELYTICS_CONTAINER)" if container else None, "Entitlements file", mac=mac)
    if pcc == "NO":
        require(PCC not in ent, "A PCC-disabled build must omit the PCC entitlement")
        return None
    require(int(env["SDK_VERSION"].split(".")[0]) >= 27, "PCC requires the iOS 27 SDK or later")
    require(env.get("PLATFORM_NAME") == "iphoneos" and env.get("CODE_SIGNING_ALLOWED") == "YES"
            and env.get("EXPANDED_CODE_SIGN_IDENTITY") not in (None, "", "-"),
            "PCC requires a signed iOS device build. Use POKELYTICS_PCC=NO for unsigned builds")
    require(env.get("PRODUCT_BUNDLE_IDENTIFIER") == BUNDLE and env.get("DEVELOPMENT_TEAM"),
            "PCC requires the exact Pokélytics App ID and development team")
    require("POKELYTICS_NO_FOUNDATION_MODELS" not in defines, "PCC cannot override forced offline mode")
    require(ent.get(PCC) is True, "PCC entitlement must be Boolean true")
    return {"team": env["DEVELOPMENT_TEAM"], "container": container}


def check_product(info, profile, signature, team, container, *, mac=False, development=False, testflight=False):
    require(not (development and testflight), "Choose one signing environment")
    app_id = MAC_APP_ID if mac else APP_ID
    push = MAC_PUSH if mac else PUSH
    require(info.get("CFBundleIdentifier") == BUNDLE, "Unexpected product bundle identifier")
    require(info.get("PokelyticsCloudContainer") == container and
            ("remote-notification" in info.get("UIBackgroundModes", [])) == (bool(container) and not mac),
            "Unexpected cloud container or background mode")
    expiration = profile.get("ExpirationDate")
    require(isinstance(expiration, datetime.datetime) and
            expiration > datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None),
            "Missing or expired provisioning profile")
    require(team and team in profile.get("TeamIdentifier", []), "Unexpected provisioning team")
    allowed = profile["Entitlements"]
    # App ID prefixes can differ from team IDs. A wildcard is insufficient.
    require(allowed.get(app_id) in [prefix + "." + BUNDLE for prefix in profile.get("ApplicationIdentifierPrefix", [])],
            "An explicit provisioned Pokélytics App ID is required")
    require(signature.get(app_id) == allowed[app_id], "Signed App ID differs from the profile")
    for scope, value in [("Profile", allowed), ("Signature", signature)]:
        require(value.get(TEAM) == team, f"{scope} has the wrong team")
        if not (development or testflight):
            require(value.get(PCC) is True, f"{scope} lacks Boolean true for {PCC}")
    check_cloud(signature, container, "Signature", mac=mac)
    if container:
        # Apple can authorize all iCloud services in a profile. The signature
        # must still claim exactly CloudKit and the selected container.
        services = allowed.get(SERVICES)
        cloudkit = services == "*" or (isinstance(services, list) and "CloudKit" in services)
        containers = allowed.get(CONTAINERS)
        require(isinstance(containers, list) and container in containers and cloudkit
                and allowed.get(push) == signature[push], "Profile does not authorize the CloudKit settings")
    if development or testflight:
        require(PCC not in signature, "The sync build must omit PCC")
        expected = "Production" if testflight else "Development"
        environments = allowed.get(ENVIRONMENT)
        if testflight or environments is not None:
            require(environments == expected or
                    (isinstance(environments, list) and expected in environments),
                    f"Profile does not authorize the {expected} database")
        # CloudKit uses Development when a development signature omits the environment.
        require(container and info.get("PokelyticsCloudEnvironment") == expected
                and signature.get(ENVIRONMENT, "Development") == expected
                and signature[push] == expected.lower(), f"Expected {expected} CloudKit and push environments")
    if testflight:
        require("ProvisionedDevices" not in profile and not profile.get("ProvisionsAllDevices"),
                "Use an App Store Connect distribution profile for TestFlight")
        require(all(signature.get(key, False) is False for key in
                    ("get-task-allow", "com.apple.security.get-task-allow")),
                "A TestFlight app must disable debugging")


def signed_values(app, mac, *, distribution_team=None):
    base = app / "Contents" if mac else app
    command = ["/usr/bin/codesign", "--verify", "--strict"]
    if distribution_team is not None:
        require(re.fullmatch(r"[A-Z0-9]{10}", distribution_team), "Invalid team ID")
        command.append(f'-R=anchor apple generic and certificate leaf[subject.OU] = "{distribution_team}"')
    subprocess.run([*command, str(app)], check=True)
    signature = subprocess.check_output(["/usr/bin/codesign", "-d", "--entitlements", "-", "--xml", str(app)])
    return plistlib.loads((base / "Info.plist").read_bytes()), plistlib.loads(signature)


def check_offline_mac(info, signature):
    require(info.get("CFBundleIdentifier") == BUNDLE, "Unexpected product bundle identifier")
    require("PokelyticsCloudContainer" not in info and "PokelyticsCloudEnvironment" not in info,
            "Unexpected CloudKit settings in the Mac app")
    check_cloud(signature, None, "Signature", mac=True)
    require(PCC not in signature, "The offline Mac app must omit PCC")


@contextmanager
def exported_app(path, mac):
    """Find the signed export without installing or executing it."""
    suffix = ".pkg" if mac else ".ipa"
    if path.is_dir() and path.suffix != ".app":
        candidates = [item for item in path.iterdir() if item.suffix in (suffix, ".app")]
        require(len(candidates) == 1, "Expected exactly one signed export in the directory")
        path = candidates[0]
    if path.suffix == ".app" and path.is_dir():
        yield path
        return
    require(path.is_file() and path.suffix == suffix, f"Expected a signed .app or {suffix} export")
    with tempfile.TemporaryDirectory() as temporary:
        root = Path(temporary) / "export"
        if mac:
            subprocess.run(["/usr/sbin/pkgutil", "--expand-full", str(path), str(root)], check=True)
            apps = [app for app in root.rglob("*.app")
                    if not any(p.suffix == ".app" for p in app.relative_to(root).parents)]
        else:
            subprocess.run(["/usr/bin/ditto", "-x", "-k", str(path), str(root)], check=True)
            apps = list((root / "Payload").glob("*.app"))
        require(len(apps) == 1 and apps[0].is_dir(), "Expected a single exported application")
        yield apps[0]


def verify(app, team, container, *, mac=False, development=False, testflight=False, version=None, build=None):
    info, signature = signed_values(app, mac, distribution_team=team if testflight else None)
    embedded = app / ("Contents/embedded.provisionprofile" if mac else "embedded.mobileprovision")
    profile = subprocess.check_output(["/usr/bin/security", "cms", "-D", "-i", str(embedded)])
    check_product(info, plistlib.loads(profile), signature, team, container, mac=mac,
                  development=development, testflight=testflight)
    if testflight:
        require(version is None or info["CFBundleShortVersionString"] == version, "Wrong exported version")
        require(build is None or info["CFBundleVersion"] == build, "Wrong exported build number")
        print(f'Verified production CloudKit and push for {info["CFBundleIdentifier"]} '
              f'{info["CFBundleShortVersionString"]} ({info["CFBundleVersion"]}) with PCC disabled.')
        return
    capability = "development CloudKit" if development else "PCC"
    print(f"Verified Pokélytics App ID, provisioning and signed {capability} entitlements.")


def main():
    parser = argparse.ArgumentParser()
    actions = parser.add_subparsers(dest="action", required=True)
    actions.add_parser("settings")
    actions.add_parser("built")
    product = actions.add_parser("distribution")
    product.add_argument("app", type=Path)
    product.add_argument("--team", required=True)
    product.add_argument("--container", help="Expected iCloud container if sync is enabled")
    cloud = actions.add_parser("cloud", help="Check a local Apple Development build with sync and no PCC")
    testflight = actions.add_parser("testflight", help="Check a signed TestFlight export with production sync")
    for action in (cloud, testflight):
        action.add_argument("app", type=Path)
        action.add_argument("--team", required=True)
        action.add_argument("--platform", choices=("macos", "ios"), required=True)
        action.add_argument("--container", default=CONTAINER)
    testflight.add_argument("--version", help="Expected marketing version")
    testflight.add_argument("--build", help="Expected build number after export")
    offline = actions.add_parser("offline-mac", help="Check a signed local-only native Mac build")
    offline.add_argument("app", type=Path)
    args = parser.parse_args()
    if args.action == "offline-mac":
        check_offline_mac(*signed_values(args.app, mac=True))
        print("Verified the Mac sandbox, user-selected files and absence of CloudKit, push and PCC.")
        return
    if args.action == "cloud":
        verify(args.app, args.team, args.container, mac=args.platform == "macos", development=True)
        return
    if args.action == "testflight":
        mac = args.platform == "macos"
        with exported_app(args.app, mac) as app:
            verify(app, args.team, args.container, mac=mac, testflight=True, version=args.version, build=args.build)
        return
    if args.action == "distribution":
        verify(args.app, args.team, args.container)
        return
    # Remember the app target's resolved settings, including overrides that
    # don't apply to the aggregate target. Never infer intent from the output.
    if args.action == "settings":
        expected = check_settings(os.environ)
        if os.environ.get("PLATFORM_NAME") == "macosx":
            return
        if expected is not None:
            expected["app"] = str(Path(os.environ["TARGET_BUILD_DIR"]) / os.environ["FULL_PRODUCT_NAME"])
        Path(os.environ["SCRIPT_OUTPUT_FILE_0"]).write_text(json.dumps(expected))
    else:
        expected = json.loads(Path(os.environ["SCRIPT_INPUT_FILE_0"]).read_text())
        if expected is not None:
            verify(Path(expected.pop("app")), **expected)


if __name__ == "__main__":
    try:
        main()
    except (KeyError, OSError, ValueError, TypeError, plistlib.InvalidFileException, subprocess.CalledProcessError) as error:
        sys.exit(f"error: Pokélytics signing check failed. {error}")
