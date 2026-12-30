import io
import json
from pathlib import Path
import plistlib
import tempfile
import unittest
from unittest.mock import patch

import cloudflight_guard as guard
import release

SHA = "a" * 40
TAG = "tf-1.3-beta.1"
REF = "refs/tags/" + TAG
TEAM = "ABCDE12345"


class ReleaseTests(unittest.TestCase):
    def setUp(self):
        self.env = dict(CI_WORKFLOW=guard.WORKFLOW, CI_XCODEBUILD_ACTION="archive",
                        CI_GIT_REF=REF, CI_TAG=TAG, CI_COMMIT=SHA, CI_START_CONDITION="push",
                        CI_PRODUCT_PLATFORM="iOS", CI_XCODE_SCHEME="Pokelytics", CI_TEAM_ID=TEAM,
                        CI_BUNDLE_ID=guard.BUNDLE, CI_BUILD_NUMBER="42", CI_XCODEBUILD_EXIT_CODE="0")
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)

    def test_tag_push_only(self):
        with patch.object(guard, "git", return_value=SHA), patch.object(guard, "prepare") as prepare, \
                patch.object(guard, "check_refs") as refs, patch.object(guard, "check_build") as build:
            for changes in ({"CI_START_CONDITION": "manual"}, {"CI_START_CONDITION": "manual_rebuild"},
                            {"CI_PULL_REQUEST_NUMBER": "1"}, {"CI_BRANCH": "testflight"},
                            {"CI_TAG": "v1.3-7"}, {"CI_TAG": ""}, {"CI_GIT_REF": "refs/heads/testflight"},
                            {"CI_TAG": "tf-1.3-beta.0", "CI_GIT_REF": "refs/tags/tf-1.3-beta.0"},
                            {"CI_PRODUCT_PLATFORM": "macOS"}, {"CI_WORKFLOW": "Other"},
                            {"CI_BUNDLE_ID": "unknown"}, {"CI_COMMIT": "b" * 40}):
                with self.subTest(changes=changes), self.assertRaises(ValueError):
                    guard.run("pre", {**self.env, **changes})
            prepare.assert_not_called()
            guard.run("pre", self.env)
            prepare.assert_called_once_with(guard.ROOT, TEAM)
            refs.assert_called_once_with(TAG, SHA)
            build.assert_called_once_with(SHA)

    def test_annotated_tag_must_peel_to_exact_live_tip(self):
        branch = SHA + "\trefs/heads/testflight\n"
        outer = "b" * 40 + "\t" + REF + "\n"
        peeled = SHA + "\t" + REF + "^{}"
        with patch.object(guard, "git", return_value=branch + outer + peeled) as run:
            guard.check_refs(TAG, SHA)
            run.return_value = branch + SHA + "\t" + REF
            guard.check_refs(TAG, SHA)
            for invalid in (branch + outer, outer + peeled, "c" * 40 + branch[40:] + outer + peeled, ""):
                run.return_value = invalid
                with self.assertRaises(ValueError):
                    guard.check_refs(TAG, SHA)

    def test_green_development_push_required(self):
        run = dict(head_sha=SHA, head_branch="development", event="push", conclusion="success")
        with patch.object(guard.urllib.request, "urlopen") as request:
            for override in ({}, {"head_sha": "c" * 40}, {"event": "pull_request"},
                             {"head_branch": "testflight"}, {"conclusion": "cancelled"}, {"conclusion": None}):
                request.return_value = io.StringIO(json.dumps({"workflow_runs": [{**run, **override}]}))
                if override:
                    with self.assertRaises(ValueError):
                        guard.check_build(SHA)
                else:
                    guard.check_build(SHA)

    def test_release_settings_are_isolated(self):
        guard.validate_project(guard.ROOT)
        (self.root / "Config").mkdir()
        with patch.object(guard, "validate_project"):
            with self.assertRaises(ValueError):
                guard.prepare(self.root, "bad team")
            guard.prepare(self.root, TEAM)
            file = self.root / "Config/LocalCloud.xcconfig"
            expected = f'#include "TestFlight.xcconfig"\nDEVELOPMENT_TEAM = {TEAM}\n'
            self.assertEqual(file.read_text(), expected)
            with self.assertRaises(FileExistsError):
                guard.prepare(self.root, "OTHER12345")
            self.assertEqual(file.read_text(), expected)

    def test_archives(self):
        for platform, scheme in guard.SCHEMES.items():
            archive = self.root / platform
            env = dict(self.env, CI_ARCHIVE_PATH=str(archive), CI_PRODUCT_PLATFORM=platform, CI_XCODE_SCHEME=scheme)
            app = archive / "Products/Applications" / (scheme + ".app")
            if platform == "macOS":
                app = app / "Contents"
            app.mkdir(parents=True)
            info = dict(CFBundleIdentifier=guard.BUNDLE, CFBundleShortVersionString="1.3", CFBundleVersion="7",
                        PokelyticsCloudContainer="iCloud." + guard.BUNDLE, PokelyticsCloudEnvironment="Production")
            for key in ("CFBundleShortVersionString", "CFBundleIdentifier", "PokelyticsCloudEnvironment",
                        "PokelyticsCloudContainer", "CFBundleVersion"):
                (app / "Info.plist").write_bytes(plistlib.dumps({**info, key: "wrong"}))
                with self.assertRaises(ValueError):
                    guard.verify_archive(self.root, env, "1.3")
            (app / "Info.plist").write_bytes(plistlib.dumps(info))
            with patch.object(guard.subprocess, "run") as run:
                env["CI_APP_STORE_SIGNED_APP_PATH"] = "/fixture/export"
                guard.verify_archive(self.root, env, "1.3")
                self.assertIn(platform.lower(), run.call_args.args[0])
                self.assertTrue(run.call_args.kwargs["check"])

    def test_promotion_never_rewrites_or_tags(self):
        with patch.object(release, "git") as git, patch.object(release, "check_build") as build:
            def answers(*args):
                if args[0] == "remote":
                    return guard.REMOTE
                if args[0] == "ls-remote":
                    return SHA + "\trefs/heads/testflight"
                if args[0] == "merge-base" or args[-1] == "origin/testflight":
                    return "b" * 40
                return SHA
            git.side_effect = answers
            release.promote(SHA, False)
            build.assert_called_once_with(SHA)
            self.assertNotIn("push", [call.args[0] for call in git.call_args_list])
            release.promote(SHA, True)
            git.assert_any_call("push", "origin", SHA + ":refs/heads/testflight")
            git.reset_mock()
            git.side_effect = lambda *args: "c" * 40 if args[0] == "merge-base" else answers(*args)
            with self.assertRaises(ValueError):
                release.promote(SHA, True)
            with self.assertRaises(ValueError):
                release.promote("d" * 40, True)
            self.assertNotIn("push", [call.args[0] for call in git.call_args_list])

    def test_release_pr(self):
        evidence = (f"Tag: {TAG}\nCommit: {SHA}\niOS build: 42\nmacOS build: 42\n"
                    f"Tester sign-off: https://github.com/{guard.REPO}/issues/123#issuecomment-456")
        pr = dict(base=dict(ref="main", sha="b" * 40), body=evidence,
                  head=dict(ref="testflight", sha=SHA, repo=dict(full_name=guard.REPO)))
        refs = {"HEAD^1": pr["base"]["sha"], "HEAD^2": SHA, "HEAD^{tree}": "same", SHA + "^{tree}": "same"}
        with patch.object(release, "git", side_effect=lambda _, rev: refs[rev]), patch.object(release, "check_refs") as check:
            release.validate_pr(pr)
            check.assert_called_once_with(TAG, SHA)
            for invalid in ("", evidence.replace(SHA, "c" * 40), evidence.replace("42", "TBD"),
                            evidence.replace(guard.REPO, "other/repo"), evidence + "\nTag: " + TAG):
                with self.assertRaises(ValueError):
                    release.validate_pr(dict(pr, body=invalid))
            for head in (dict(pr["head"], ref="development"), dict(pr["head"], repo={"full_name": "fork/repo"})):
                with self.assertRaises(ValueError):
                    release.validate_pr(dict(pr, head=head))
            refs["HEAD^{tree}"] = "changed"
            with self.assertRaises(ValueError):
                release.validate_pr(pr)
