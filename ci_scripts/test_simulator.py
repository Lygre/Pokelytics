"""Exercise the journey launcher without starting Xcode or a simulator."""
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


class SimulatorTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        tools = self.root / "Tools"
        tools.mkdir()
        self.launch = tools / "test-simulator.sh"
        shutil.copy(Path(__file__).resolve().parents[1] / "Tools" / self.launch.name, self.launch)

        def command(name, body):
            path = self.root / name
            path.write_text("#!/bin/sh\n" + body + "\n")
            path.chmod(0o755)

        command("Tools/run-journeys.sh", 'echo "$@"')
        command("xcodebuild", "cat destinations")
        command("xcrun", "cat inventory")
        (self.root / "destinations").write_text("""
Available destinations for the "Pokelytics" scheme:
    { platform:iOS Simulator, id:AAA, OS:26.3.1, name:My compact phone }
    { platform:iOS Simulator, id:BBB, OS:26.4, name:iPhone misleading label }
    { platform:iOS Simulator, id:CCC, OS:18.2, name:iPhone SE }
    { platform:iOS Simulator, id:DDD, OS:26.5, name:iPhone stale }
Ineligible destinations for the "Pokelytics" scheme:
    { platform:iOS Simulator, id:EEE, OS:27.0, name:iPhone beta }
""")
        devices = [{"udid": udid, "isAvailable": True,
                    "deviceTypeIdentifier": "com.apple.CoreSimulator.SimDeviceType." + family}
                   for udid, family in [("AAA", "iPhone-SE"), ("BBB", "iPad-mini"),
                                        ("CCC", "iPhone-SE"), ("EEE", "iPhone-17")]]
        (self.root / "inventory").write_text(json.dumps({"devices": {"iOS": devices}}))

    def select(self, family, device=""):
        env = dict(os.environ, PATH=str(self.root) + os.pathsep + os.environ["PATH"],
                   POKELYTICS_SIMULATOR_ID=device)
        return subprocess.run([self.launch, family, "smoke"], cwd=self.root, env=env,
                              capture_output=True, text=True)

    def test_custom_names_and_case_insensitive_ids(self):
        for family, udid in [("iPhone", "AAA"), ("iPad", "BBB")]:
            with self.subTest(family=family):
                run = self.select(family, udid.lower())
                self.assertEqual(run.returncode, 0, run.stderr)
                self.assertEqual(run.stdout.strip(), f"{family} smoke platform=iOS Simulator,id={udid}")

    def test_reject_ineligible_missing_and_wrong_family_devices(self):
        for udid in ["BBB", "DDD", "EEE"]:
            with self.subTest(udid=udid):
                self.assertNotEqual(self.select("iPhone", udid).returncode, 0)

    def test_latest_eligible_device_uses_its_type(self):
        self.assertIn("id=AAA", self.select("iPhone").stdout)
