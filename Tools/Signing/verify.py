"""Fail closed on incorrect PCC build settings or a mismatched signing product.

The app phase runs before CodeSign. A separate target waits for the signed
app, then checks what Xcode actually produced. Re-run on exported products
because exporting can replace both the profile and the signature.
"""
import argparse
import datetime
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys

BUNDLE = "app.pokelytics.rebuild"
PCC = "com.apple.developer.private-cloud-compute"
APP_ID = "application-identifier"
TEAM = "com.apple.developer.team-identifier"
PUSH = "aps-environment"
CONTAINERS = "com.apple.developer.icloud-container-identifiers"
SERVICES = "com.apple.developer.icloud-services"


def require(condition, reason):
    if not condition:
        raise ValueError(reason)


def check_cloud(entitlements, container, scope):
    if container:
        require(entitlements.get(PUSH) in ("development", "production")
                and entitlements.get(CONTAINERS) == [container]
                and entitlements.get(SERVICES) == ["CloudKit"],
                f"{scope} is missing the requested CloudKit container, service or push environment")
    else:
        require(not {PUSH, CONTAINERS, SERVICES}.intersection(entitlements),
                f"{scope} unexpectedly enables push or iCloud")


def check_settings(env):
    pcc = env["POKELYTICS_PCC"]
    sync = env["POKELYTICS_CLOUDKIT"]
    require(pcc in ("YES", "NO") and sync in ("YES", "NO"), "Use YES or NO for each capability")
    flags = env.get("SWIFT_ACTIVE_COMPILATION_CONDITIONS", "") + " " + env.get("OTHER_SWIFT_FLAGS", "")
    defines = set(re.findall(r"POKELYTICS_[A-Z_]+", flags))
    require(("POKELYTICS_PCC" in defines) == (pcc == "YES"), "Inconsistent PCC Swift condition")
    path = env.get("CODE_SIGN_ENTITLEMENTS", "")
    ent = plistlib.loads((Path(env["SRCROOT"]) / path).read_bytes()) if path else {}
    if pcc == "NO":
        require(PCC not in ent, "A local build must omit the PCC entitlement")
        return None
    require(int(env["SDK_VERSION"].split(".")[0]) >= 27, "PCC requires the iOS 27 SDK or later")
    require(env.get("PLATFORM_NAME") == "iphoneos" and env.get("CODE_SIGNING_ALLOWED") == "YES"
            and env.get("EXPANDED_CODE_SIGN_IDENTITY") not in (None, "", "-"),
            "PCC requires a signed iOS device build. Use POKELYTICS_PCC=NO for unsigned builds")
    require(env.get("PRODUCT_BUNDLE_IDENTIFIER") == BUNDLE and env.get("DEVELOPMENT_TEAM"),
            "PCC requires the exact Pokélytics App ID and development team")
    require("POKELYTICS_NO_FOUNDATION_MODELS" not in defines, "PCC cannot override forced offline mode")
    require(ent.get(PCC) is True, "PCC entitlement must be Boolean true")
    require(("POKELYTICS_CLOUDKIT" in defines) == (sync == "YES"), "Inconsistent CloudKit Swift condition")
    container = env.get("POKELYTICS_CONTAINER") if sync == "YES" else None
    if sync == "YES":
        require(container and container.startswith("iCloud."), "CloudKit requires a container identifier")
    check_cloud(ent, "$(POKELYTICS_CONTAINER)" if container else None, "Entitlements file")
    return {"team": env["DEVELOPMENT_TEAM"], "container": container}


def check_product(info, profile, signature, team, container):
    require(info.get("CFBundleIdentifier") == BUNDLE, "Unexpected product bundle identifier")
    require(info.get("PokelyticsCloudContainer") == container and
            ("remote-notification" in info.get("UIBackgroundModes", [])) == bool(container),
            "Unexpected cloud container or background mode")
    expiration = profile.get("ExpirationDate")
    require(isinstance(expiration, datetime.datetime) and
            expiration > datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None),
            "Missing or expired provisioning profile")
    require(team and team in profile.get("TeamIdentifier", []), "Unexpected provisioning team")
    allowed = profile["Entitlements"]
    # App ID prefixes can differ from team IDs. A wildcard is insufficient.
    require(allowed.get(APP_ID) in [prefix + "." + BUNDLE for prefix in profile.get("ApplicationIdentifierPrefix", [])],
            "An explicit provisioned Pokélytics App ID is required")
    require(signature.get(APP_ID) == allowed[APP_ID], "Signed App ID differs from the profile")
    for scope, value in [("Profile", allowed), ("Signature", signature)]:
        require(value.get(TEAM) == team, f"{scope} has the wrong team")
        require(value.get(PCC) is True, f"{scope} lacks Boolean true for {PCC}")
    check_cloud(signature, container, "Signature")
    if container:
        require(container in allowed.get(CONTAINERS, []) and "CloudKit" in allowed.get(SERVICES, [])
                and allowed.get(PUSH) == signature[PUSH], "Profile does not authorize the CloudKit settings")


def verify(app, team, container):
    subprocess.run(["/usr/bin/codesign", "--verify", "--strict", str(app)], check=True)
    profile = subprocess.check_output(["/usr/bin/security", "cms", "-D", "-i", str(app / "embedded.mobileprovision")])
    signature = subprocess.check_output(["/usr/bin/codesign", "-d", "--entitlements", "-", "--xml", str(app)])
    check_product(plistlib.loads((app / "Info.plist").read_bytes()), plistlib.loads(profile),
                  plistlib.loads(signature), team, container)
    print("Verified Pokélytics App ID, provisioning and signed PCC entitlements.")


def main():
    parser = argparse.ArgumentParser()
    actions = parser.add_subparsers(dest="action", required=True)
    actions.add_parser("settings")
    actions.add_parser("built")
    product = actions.add_parser("distribution")
    product.add_argument("app", type=Path)
    product.add_argument("--team", required=True)
    product.add_argument("--container", help="Expected iCloud container if sync is enabled")
    args = parser.parse_args()
    if args.action == "distribution":
        verify(args.app, args.team, args.container)
        return
    # Remember the app target's resolved settings, including overrides that
    # don't apply to the aggregate target. Never infer intent from the output.
    if args.action == "settings":
        expected = check_settings(os.environ)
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
