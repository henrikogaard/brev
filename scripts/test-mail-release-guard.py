"""Check that only the PR Release guard narrows the BrevMail test target."""

import json
import os
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory
import unittest


PACKAGE = Path(__file__).resolve().parents[1] / "packages/BrevMail"


def manifest(event="pull_request", attempt="1", guard="1"):
    env = dict(os.environ, GITHUB_EVENT_NAME=event, GITHUB_RUN_ATTEMPT=attempt,
               BREV_CI_RELEASE_GUARD=guard)
    # Don't take the build lock from a concurrent BrevMail test run.
    with TemporaryDirectory() as scratch:
        return json.loads(subprocess.check_output(
            ["swift", "package", "--scratch-path", scratch, "dump-package"], cwd=PACKAGE, env=env
        ))


class ReleaseGuardTests(unittest.TestCase):
    def test_only_test_directory_changes(self):
        normal = manifest(guard="")
        focused = manifest()
        tests = next(t for t in focused["targets"] if t["name"] == "BrevMailTests")
        self.assertEqual(tests["path"], "Tests/BrevMailTests/ReleaseGuard")
        self.assertEqual(tests["exclude"], [])
        self.assertTrue((PACKAGE / tests["path"] / "AppSessionFactoryTests.swift").is_file())
        tests.update(path="Tests/BrevMailTests", exclude=["__Snapshots__"])
        self.assertEqual(focused, normal)

    def test_full_target_on_main_reruns_and_unknown_inputs(self):
        normal = manifest(guard="")
        for event, attempt in [("push", "1"), ("pull_request", "2"), ("", "1"), ("pull_request", "")]:
            with self.subTest(event=event, attempt=attempt):
                self.assertEqual(manifest(event, attempt), normal)


if __name__ == "__main__":
    unittest.main()
