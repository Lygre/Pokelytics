"""Fast-forward a verified development SHA or validate a release pull request."""
import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import sys

from cloudflight_guard import REPO, TAG, check_build, check_refs, git, require


def validate_pr(pr):
    head = pr["head"]
    sha = head["sha"]
    require(pr["base"]["ref"] == "main" and head["repo"]["full_name"] == REPO and head["ref"] == "testflight",
            "Only this repository's testflight branch can release to main")
    require(git("rev-parse", "HEAD^1") == pr["base"]["sha"] and git("rev-parse", "HEAD^2") == sha,
            "Expected GitHub's test merge of the current PR")
    require(git("rev-parse", "HEAD^{tree}") == git("rev-parse", sha + "^{tree}"),
            "The merge would change the tested files")
    body = (pr.get("body") or "").replace("\r", "")
    fields = {}
    for name in ("Tag", "Commit", "iOS build", "macOS build", "Tester sign-off"):
        values = re.findall(r"^" + name + r":[ \t]*(\S[^\n]*)$", body, re.MULTILINE)
        require(len(values) == 1, "Supply one release PR field for " + name)
        fields[name] = values[0].strip()
    tag = fields["Tag"]
    require(TAG.fullmatch(tag) and fields["Commit"] == sha, "Invalid tag or stale release evidence")
    for name in ("iOS build", "macOS build"):
        require(re.fullmatch("[1-9][0-9]*", fields[name]), f"Missing {name} number")
    require(fields["Tester sign-off"].startswith("https://github.com/" + REPO + "/")
            and re.fullmatch(r"(issues|pull)/[0-9]+(?:#issuecomment-[0-9]+)?", fields["Tester sign-off"].split(REPO + "/", 1)[1]),
            "Link the tester's sign-off on this repository")
    check_refs(tag, sha)
    print(f"Release {tag} preserves the exact tested tree from {sha}")


def promote(sha, publish):
    require(re.fullmatch("[0-9a-f]{40}", sha), "Supply the reviewed full commit SHA")
    require(git("remote", "get-url", "--push", "origin") in
            (f"https://github.com/{REPO}.git", f"git@github.com:{REPO}.git"), "Unexpected origin")
    git("fetch", "--no-tags", "origin", "refs/heads/development:refs/remotes/origin/development",
        "refs/heads/testflight:refs/remotes/origin/testflight")
    require(sha == git("rev-parse", "origin/development"), "Development moved. Review the new candidate")
    # A rebase of testflight onto a descendant is an exact fast-forward.
    # Never rewrite a shared ref or disturb another developer's checkout.
    require(git("merge-base", "origin/testflight", sha) == git("rev-parse", "origin/testflight"),
            "TestFlight diverged. Reconcile changes via development")
    check_build(sha)
    print(f"Verified development candidate {sha}")
    if publish:
        git("push", "origin", sha + ":refs/heads/testflight")
        require(git("ls-remote", "origin", "refs/heads/testflight").split()[0] == sha,
                "Could not confirm the promoted SHA")
        print("Updated testflight. No tag created.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    actions = parser.add_subparsers(dest="action", required=True)
    actions.add_parser("check-pr")
    promote_cmd = actions.add_parser("promote")
    promote_cmd.add_argument("sha")
    promote_cmd.add_argument("--publish", action="store_true", help="Update testflight after all checks")
    args = parser.parse_args()
    if args.action == "check-pr":
        validate_pr(json.loads(Path(os.environ["GITHUB_EVENT_PATH"]).read_text())["pull_request"])
    else:
        promote(args.sha, args.publish)


if __name__ == "__main__":
    try:
        main()
    except (KeyError, ValueError, OSError, subprocess.SubprocessError) as error:
        sys.exit(f"Release stopped. {error}")
