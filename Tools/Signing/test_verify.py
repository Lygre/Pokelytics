"""Negative tests use constructed values, never Apple servers or user profiles."""
import copy
import datetime
from pathlib import Path
import plistlib
import tempfile
import unittest
from unittest.mock import patch

import verify as gate

TEAM = "TESTTEAM01"
ROOT = Path(__file__).resolve().parents[2]
CONTAINER = "iCloud.example.fixture"


def settings(sync=False, pcc=True):
    paths = {(False, False): "", (True, False): "App/Pokelytics.entitlements",
             (True, True): "Config/CloudKitPCC.entitlements", (False, True): "Config/PCC.entitlements"}
    return {
        "SRCROOT": str(ROOT), "PRODUCT_BUNDLE_IDENTIFIER": gate.BUNDLE, "DEVELOPMENT_TEAM": TEAM,
        "POKELYTICS_CLOUDKIT": "YES" if sync else "NO", "POKELYTICS_PCC": "YES" if pcc else "NO",
        "POKELYTICS_CLOUD_ENVIRONMENT": "Development",
        "POKELYTICS_CONTAINER": CONTAINER, "CODE_SIGN_ENTITLEMENTS": paths[sync, pcc],
        "SDK_VERSION": "27.0", "CODE_SIGNING_ALLOWED": "YES", "PLATFORM_NAME": "iphoneos",
        "EXPANDED_CODE_SIGN_IDENTITY": "fixture",
        "SWIFT_ACTIVE_COMPILATION_CONDITIONS": " ".join(["POKELYTICS_CLOUDKIT" if sync else "",
                                                         "POKELYTICS_PCC" if pcc else ""]),
    }


def fixture(sync=False):
    info = {"CFBundleIdentifier": gate.BUNDLE}
    entitlement = {gate.TEAM: TEAM, gate.APP_ID: "TESTPREFIX." + gate.BUNDLE, gate.PCC: True}
    if sync:
        entitlement.update({gate.PUSH: "production", gate.SERVICES: ["CloudKit"], gate.CONTAINERS: [CONTAINER]})
        info.update({"PokelyticsCloudContainer": CONTAINER, "UIBackgroundModes": ["remote-notification"]})
    profile = {"ExpirationDate": datetime.datetime(2099, 1, 1), "TeamIdentifier": [TEAM],
               "ApplicationIdentifierPrefix": ["TESTPREFIX"], "Entitlements": copy.deepcopy(entitlement)}
    return info, profile, entitlement


class SigningGateTests(unittest.TestCase):
    def test_four_build_variants(self):
        for sync in (True, False):
            for pcc in (True, False):
                env = settings(sync, pcc)
                expected = {"team": TEAM, "container": CONTAINER if sync else None}
                self.assertEqual(gate.check_settings(env), expected if pcc else None)
                path = env["CODE_SIGN_ENTITLEMENTS"]
                ent = plistlib.loads((ROOT / path).read_bytes()) if path else {}
                gate.check_cloud(ent, "$(POKELYTICS_CONTAINER)" if sync else None, "Fixture")
                if pcc:
                    gate.check_product(*fixture(sync), **expected)

    def test_ineligible_builds_cannot_opt_in(self):
        for key, value in [("SDK_VERSION", "26.4"), ("CODE_SIGNING_ALLOWED", "NO"),
                           ("EXPANDED_CODE_SIGN_IDENTITY", "-"), ("PLATFORM_NAME", "iphonesimulator"),
                           ("PRODUCT_BUNDLE_IDENTIFIER", "other"), ("DEVELOPMENT_TEAM", ""),
                           ("CODE_SIGN_ENTITLEMENTS", "App/Pokelytics.entitlements"),
                           ("CODE_SIGN_ENTITLEMENTS", "Config/CloudKitPCC.entitlements"),
                           ("SWIFT_ACTIVE_COMPILATION_CONDITIONS", "DEBUG"),
                           ("OTHER_SWIFT_FLAGS", "-DPOKELYTICS_NO_FOUNDATION_MODELS")]:
            with self.subTest(key=key, value=value), self.assertRaises(ValueError):
                gate.check_settings({**settings(), key: value})

    def test_local_build_preserves_offline_and_rejects_injected_pcc(self):
        env = {**settings(False, False), "SDK_VERSION": "18.5", "CODE_SIGNING_ALLOWED": "NO",
               "OTHER_SWIFT_FLAGS": "-D POKELYTICS_NO_FOUNDATION_MODELS"}
        self.assertIsNone(gate.check_settings(env))
        with self.assertRaises(ValueError):
            gate.check_settings({**env, "OTHER_SWIFT_FLAGS": "-DPOKELYTICS_PCC"})
        with self.assertRaises(ValueError):
            gate.check_settings({**env, "CODE_SIGN_ENTITLEMENTS": "Config/PCC.entitlements"})

    def test_profile_and_signature_must_both_authorize_boolean_true(self):
        for value in (False, "true", 1, [True], None):
            for where in ("profile", "signature"):
                info, profile, signed = fixture()
                ent = profile["Entitlements"] if where == "profile" else signed
                if value is None:
                    del ent[gate.PCC]
                else:
                    ent[gate.PCC] = value
                with self.subTest(where=where, value=value), self.assertRaises(ValueError):
                    gate.check_product(info, profile, signed, TEAM, None)

    def test_ownership_profile_and_signature_mismatch(self):
        for where, key, value in [
            ("profile", "ExpirationDate", datetime.datetime(2001, 1, 1)),
            ("profile", "TeamIdentifier", ["OTHERTEAM1"]),
            ("profile", "ApplicationIdentifierPrefix", ["OTHERTEAM1"]),
            ("allowed", gate.APP_ID, "TESTPREFIX.*"),
            ("allowed", gate.TEAM, "OTHERTEAM1"),
            ("signed", gate.APP_ID, "OTHERTEAM1." + gate.BUNDLE),
            ("signed", gate.TEAM, "OTHERTEAM1"),
            ("signed", gate.PUSH, "production"),
            ("info", "CFBundleIdentifier", "wrong.bundle"),
            ("info", "UIBackgroundModes", ["remote-notification"])
        ]:
            info, profile, signed = fixture()
            data = {"profile": profile, "allowed": profile["Entitlements"], "signed": signed, "info": info}
            data[where][key] = value
            with self.subTest(where=where, key=key), self.assertRaises(ValueError):
                gate.check_product(info, profile, signed, TEAM, None)

    def test_container_must_be_provisioned(self):
        info, profile, signed = fixture(True)
        profile["Entitlements"][gate.CONTAINERS] = ["iCloud.other"]
        with self.assertRaises(ValueError):
            gate.check_product(info, profile, signed, TEAM, CONTAINER)


def development_fixture(mac):
    info, profile, signed = fixture(sync=True)
    info["PokelyticsCloudEnvironment"] = "Development"
    if mac:
        del info["UIBackgroundModes"]
        signed[gate.MAC_APP_ID] = signed.pop(gate.APP_ID)
        del signed[gate.PUSH]
    del signed[gate.PCC]
    signed[gate.MAC_PUSH if mac else gate.PUSH] = "development"
    profile["Entitlements"] = copy.deepcopy(signed)
    if mac:
        signed.update({gate.SANDBOX: True, gate.USER_FILES: True})
    return info, profile, signed


class CloudKitTests(unittest.TestCase):
    def test_mac_preflight_uses_real_entitlement_files(self):
        for sync in (False, True):
            name = "MacCloudKit" if sync else "Mac"
            env = {**settings(sync, False), "PLATFORM_NAME": "macosx",
                   "CODE_SIGN_ENTITLEMENTS": f"Config/{name}.entitlements"}
            self.assertIsNone(gate.check_settings(env))
            if sync:
                for key, value in [("EXPANDED_CODE_SIGN_IDENTITY", "-"), ("DEVELOPMENT_TEAM", ""),
                                   ("POKELYTICS_CONTAINER", "$(CONTAINER)"),
                                   ("POKELYTICS_CLOUD_ENVIRONMENT", "Release"),
                                   ("CODE_SIGN_ENTITLEMENTS", "App/Pokelytics.entitlements"),
                                   ("POKELYTICS_PCC", "YES"), ("SWIFT_ACTIVE_COMPILATION_CONDITIONS", "")]:
                    with self.subTest(key=key), self.assertRaises(ValueError):
                        gate.check_settings({**env, key: value})
                env["CODE_SIGNING_ALLOWED"] = "NO"
                with self.assertRaises(ValueError):
                    gate.check_settings(env)
                env["SWIFT_ACTIVE_COMPILATION_CONDITIONS"] += " POKELYTICS_UNSIGNED"
                self.assertIsNone(gate.check_settings(env))

    def test_mac_preflight_omits_ios_manifest(self):
        import os
        env = {**settings(False, False), "PLATFORM_NAME": "macosx",
               "CODE_SIGN_ENTITLEMENTS": "Config/Mac.entitlements"}
        with patch.dict(os.environ, env, clear=True), patch("sys.argv", ["verify.py", "settings"]):
            gate.main()

    def test_mac_offline_product(self):
        info = {"CFBundleIdentifier": gate.BUNDLE}
        signed = plistlib.loads((ROOT / "Config/Mac.entitlements").read_bytes())
        gate.check_offline_mac(info, signed)
        for key, value in [(gate.SANDBOX, False), (gate.USER_FILES, 1), (gate.MAC_PUSH, "development"),
                           (gate.PUSH, "development"), (gate.SERVICES, ["CloudKit"]),
                           (gate.CONTAINERS, [CONTAINER]), (gate.PCC, True)]:
            with self.subTest(key=key), self.assertRaises(ValueError):
                gate.check_offline_mac(info, {**signed, key: value})

    def test_development_profile_and_environment(self):
        for mac in (False, True):
            info, profile, signed = development_fixture(mac)
            # A profile may authorize more than the signed application claims.
            profile["Entitlements"][gate.PCC] = True
            profile["Entitlements"][gate.SERVICES] = "*"
            profile["Entitlements"][gate.ENVIRONMENT] = ["Development", "Production"]
            gate.check_product(info, profile, signed, TEAM, CONTAINER, mac=mac, development=True)
            signed[gate.ENVIRONMENT] = "Development"
            gate.check_product(info, profile, signed, TEAM, CONTAINER, mac=mac, development=True)
            for where, key, value in [
                ("info", "UIBackgroundModes", ["remote-notification"] if mac else []),
                ("info", "PokelyticsCloudContainer", "iCloud.other"),
                ("info", "PokelyticsCloudEnvironment", "Production"),
                ("allowed", gate.CONTAINERS, ["iCloud.other"]),
                ("allowed", gate.ENVIRONMENT, ["Production"]),
                ("allowed", gate.SERVICES, ["CloudDocuments"]),
                ("signed", gate.SERVICES, "*"),
                ("allowed", gate.MAC_APP_ID if mac else gate.APP_ID, "TESTPREFIX.*"),
                ("signed", gate.PCC, True), ("signed", gate.ENVIRONMENT, "Production"),
                ("signed", gate.MAC_PUSH if mac else gate.PUSH, "production"),
                ("signed", gate.PUSH if mac else gate.MAC_PUSH, "development"),
                ("signed", gate.SERVICES, []), ("signed", gate.CONTAINERS, [CONTAINER, "iCloud.second"])
            ]:
                info, profile, signed = development_fixture(mac)
                data = {"info": info, "allowed": profile["Entitlements"], "signed": signed}
                data[where][key] = value
                with self.subTest(mac=mac, where=where, key=key), self.assertRaises(ValueError):
                    gate.check_product(info, profile, signed, TEAM, CONTAINER, mac=mac, development=True)


def production_fixture(mac):
    info, profile, signed = development_fixture(mac)
    info.update(PokelyticsCloudEnvironment="Production", CFBundleShortVersionString="1.3", CFBundleVersion="8")
    signed[gate.ENVIRONMENT] = "Production"
    signed[gate.MAC_PUSH if mac else gate.PUSH] = "production"
    profile["Entitlements"].update(signed)
    profile["Entitlements"][gate.ENVIRONMENT] = ["Production"]
    return info, profile, signed


class TestFlightTests(unittest.TestCase):
    def test_archive_preserves_sync_until_distribution_signing(self):
        for mac in (False, True):
            env = {**settings(True, False), "POKELYTICS_TESTFLIGHT": "YES", "ACTION": "install",
                   "POKELYTICS_CONTAINER": gate.CONTAINER, "POKELYTICS_CLOUD_ENVIRONMENT": "Production",
                   "CODE_SIGN_STYLE": "Automatic", "CONFIGURATION": "Release", "EXPANDED_CODE_SIGN_IDENTITY": "-"}
            if mac:
                env.update(PLATFORM_NAME="macosx", CODE_SIGN_ENTITLEMENTS="Config/MacCloudKit.entitlements")
            for signing in ("YES", "NO"):
                self.assertIsNone(gate.check_settings({**env, "CODE_SIGNING_ALLOWED": signing}))
            for key, value in [
                ("POKELYTICS_CONTAINER", CONTAINER), ("POKELYTICS_CLOUD_ENVIRONMENT", "Development"),
                ("OTHER_SWIFT_FLAGS", "-DPOKELYTICS_UNSIGNED"), ("CODE_SIGN_STYLE", "Manual"),
                ("DEVELOPMENT_TEAM", ""), ("PRODUCT_BUNDLE_IDENTIFIER", "bad.app"),
                ("POKELYTICS_PCC", "YES"), ("ACTION", "build"), ("CONFIGURATION", "Debug"),
                ("PLATFORM_NAME", "iphonesimulator"), ("POKELYTICS_CLOUDKIT", "NO")
            ]:
                with self.subTest(mac=mac, key=key), self.assertRaises(ValueError):
                    gate.check_settings({**env, key: value})

    def test_production_exports_require_profile_and_signed_capabilities(self):
        for mac in (False, True):
            info, profile, signed = production_fixture(mac)
            gate.check_product(info, profile, signed, TEAM, CONTAINER, mac=mac, testflight=True)
            profile["Entitlements"][gate.ENVIRONMENT] = "Production"
            gate.check_product(info, profile, signed, TEAM, CONTAINER, mac=mac, testflight=True)
            with self.assertRaises(ValueError):
                gate.check_product(info, profile, signed, TEAM, CONTAINER, mac=mac, development=True)
            push = gate.MAC_PUSH if mac else gate.PUSH
            for where, key, value in [
                ("info", "PokelyticsCloudEnvironment", "Development"),
                ("info", "PokelyticsCloudContainer", "iCloud.wrong"),
                ("profile", "ProvisionedDevices", ["test"]), ("profile", "ProvisionsAllDevices", True),
                ("allowed", gate.ENVIRONMENT, ["Development"]), ("allowed", gate.ENVIRONMENT, None),
                ("allowed", gate.CONTAINERS, ["iCloud.other"]), ("allowed", push, "development"),
                ("signed", gate.PCC, True), ("signed", gate.ENVIRONMENT, "Development"),
                ("signed", gate.ENVIRONMENT, None), ("signed", push, "development"),
                ("signed", "com.apple.security.get-task-allow" if mac else "get-task-allow", True),
                ("signed", gate.CONTAINERS, [CONTAINER, "iCloud.other"]), ("signed", gate.TEAM, "OTHERTEAM1")
            ]:
                info, profile, signed = production_fixture(mac)
                data = {"info": info, "profile": profile, "allowed": profile["Entitlements"], "signed": signed}
                if value is None:
                    del data[where][key]
                else:
                    data[where][key] = value
                with self.subTest(mac=mac, where=where, key=key), self.assertRaises(ValueError):
                    gate.check_product(info, profile, signed, TEAM, CONTAINER, mac=mac, testflight=True)

    def test_export_verification_pins_the_signed_build(self):
        for mac in (False, True):
            info, profile, signed = production_fixture(mac)
            with patch.object(gate, "signed_values", return_value=(info, signed)) as signature, \
                    patch("subprocess.check_output", return_value=plistlib.dumps(profile)), patch("builtins.print"):
                app = Path("Export.app")
                gate.verify(app, TEAM, CONTAINER, mac=mac, testflight=True, version="1.3", build="8")
                signature.assert_called_once_with(app, mac, distribution_team=TEAM)
                for version, build in [("1.2", "8"), ("1.3", "9")]:
                    with self.assertRaises(ValueError):
                        gate.verify(app, TEAM, CONTAINER, mac=mac, testflight=True, version=version, build=build)

    def test_unpack_one_export_without_installing(self):
        for mac in (False, True):
            def unpack(args, check):
                self.assertTrue(check)
                self.assertIn("--expand-full" if mac else "-x", args)
                (Path(args[-1]) / "Payload" / "Export.app").mkdir(parents=True)

            with tempfile.TemporaryDirectory() as tmp, patch("subprocess.run", side_effect=unpack):
                root = Path(tmp)
                (root / ("Export.pkg" if mac else "Export.ipa")).touch()
                with gate.exported_app(root, mac) as app:
                    self.assertTrue(app.is_dir())
                self.assertFalse(app.exists())
                (root / "Other.app").mkdir()
                with self.assertRaises(ValueError), gate.exported_app(root, mac):
                    self.fail("Ambiguous exports must fail")
