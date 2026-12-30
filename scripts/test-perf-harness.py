#!/usr/bin/env python3
"""Deterministic checks for the scripts/perf launch harness (#269)."""

import importlib.util
import json
from pathlib import Path
import plistlib
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parent
PERF = ROOT / "perf"


def load(name):
    spec = importlib.util.spec_from_file_location(name, PERF / f"{name}.py")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


STATS = load("launch_stats")
PROFILE = load("time_profile")


def log_line(pid, message, timestamp):
    return json.dumps({"processID": pid, "eventMessage": message, "timestamp": timestamp}) + "\n"


class LaunchStatsTests(unittest.TestCase):
    def test_first_marks_use_only_the_launched_pid_and_first_line(self):
        t0 = STATS.log_timestamp("2026-12-18 13:00:00.000000+0100")
        lines = [
            log_line(7, "ui.list finished surface=messageList", "2026-12-18 13:00:00.100000+0100"),
            "not json\n",
            log_line(42, "ui.list finished surface=messageList", "2026-12-18 13:00:00.735000+0100"),
            log_line(42, "ui.list finished surface=messageList", "2026-12-18 13:00:00.900000+0100"),
            log_line(7, "ui.list.visible", "2026-12-18 13:00:00.921000+0100"),
            log_line(42, "ui.list.visible", "2026-12-18 13:00:01.120000+0100"),
            log_line(42, "ui.list.visible", "2026-12-18 13:00:01.141000+0100"),
            log_line(42, "ui.startup.ready surface=workspace", "2026-12-18 13:00:01.456000+0100"),
        ]
        self.assertEqual(STATS.first_marks(lines, 42, t0), {"list_ms": 735, "ready_ms": 1456, "row_ms": 1120})

    def test_p95_only_from_twenty_samples(self):
        self.assertNotIn("p95", STATS.describe(list(range(1, 20))))
        self.assertEqual(STATS.describe(list(range(1, 21)))["p95"], 19)

    def test_summary_counts_missing_markers_per_metric(self):
        runs = [
            {"label": "a", "row_ms": value, "ready_ms": 50, "list_ms": 30, "rss_mb": None}
            for value in [*range(1, 22), None]
        ]
        metrics = STATS.summary(runs)["a"]
        self.assertEqual(metrics["row_ms"]["n"], 21)
        self.assertEqual(metrics["row_ms"]["missing"], 1)
        self.assertEqual(metrics["row_ms"]["p95"], 20)
        self.assertEqual(metrics["ready_ms"]["missing"], 0)
        self.assertEqual(metrics["rss_mb"], {"n": 0, "missing": 22})

    def test_sign_test_matches_exact_binomial(self):
        self.assertAlmostEqual(STATS.sign_test(13, 2), 0.0074, places=4)
        self.assertEqual(STATS.sign_test(5, 5), 1.0)
        self.assertEqual(STATS.sign_test(0, 0), 1.0)

    def test_compare_pairs_by_pair_number_and_drops_incomplete_pairs(self):
        runs = [
            {"label": "a", "pair": 1, "ready_ms": 1400, "list_ms": 700, "rss_mb": 1, "run": 1},
            {"label": "b", "pair": 1, "ready_ms": 1300, "list_ms": 700, "rss_mb": 1, "run": 1},
            {"label": "a", "pair": 2, "ready_ms": 1500, "list_ms": 700, "rss_mb": 1, "run": 2},
            {"label": "b", "pair": 2, "ready_ms": 1550, "list_ms": 700, "rss_mb": 1, "run": 2},
            {"label": "a", "pair": 3, "ready_ms": 1400, "list_ms": 700, "rss_mb": 1, "run": 3},
            {"label": "b", "pair": 3, "ready_ms": None, "list_ms": 700, "rss_mb": 1, "run": 3},
        ]
        result = STATS.compare(runs, "a", "b")
        self.assertEqual(result["pairs"], 2)
        self.assertEqual(result["base"]["missing"], 0)
        self.assertEqual(result["candidate"]["missing"], 1)
        self.assertEqual((result["candidate_faster"], result["candidate_slower"]), (1, 1))
        self.assertEqual(result["median_delta_ms"], -25)

    def test_compare_keeps_small_p_values_visible(self):
        runs = []
        for pair in range(1, 21):
            runs.append({"label": "a", "pair": pair, "ready_ms": 1400, "list_ms": 1, "rss_mb": 1, "run": pair})
            runs.append({"label": "b", "pair": pair, "ready_ms": 1200, "list_ms": 1, "rss_mb": 1, "run": pair})
        self.assertAlmostEqual(STATS.compare(runs, "a", "b")["sign_test_p"], 1.91e-06)

    def test_load_runs_reads_tsv_and_logs(self):
        with tempfile.TemporaryDirectory() as directory:
            out = Path(directory)
            (out / "logs").mkdir()
            (out / "logs" / "a-1.ndjson").write_text(
                log_line(9, "ui.startup.ready surface=workspace", "2026-12-18 12:00:01.250000+0000"))
            t0 = STATS.log_timestamp("2026-12-18 12:00:00.000000+0000")
            (out / "runs.tsv").write_text(
                "label\trun\tpair\tpid\tt0\trss_mb\tlog\n"
                f"a\t1\t1\t9\t{t0}\t260\tlogs/a-1.ndjson\n")
            [run] = STATS.load_runs(out)
        self.assertEqual((run["ready_ms"], run["list_ms"], run["rss_mb"]), (1250, None, 260))
        self.assertIsNone(run["row_ms"])


TRACE = """<?xml version="1.0"?>
<trace-query-result><node>
<row><sample-time id="1">0</sample-time><thread id="2" fmt="Main Thread 0x1"/><weight id="3">1000000</weight>
<tagged-backtrace id="4"><frame id="5" name="swift_getTypeByMangledNameInContext"/><frame id="6" name="BrevMailRootView.body.getter"/></tagged-backtrace></row>
<row><sample-time>1000000</sample-time><thread ref="2"/><weight ref="3"/><tagged-backtrace ref="4"/></row>
<row><sample-time>2000000</sample-time><thread ref="2"/><weight ref="3"/>
<tagged-backtrace id="7"><frame ref="6"/></tagged-backtrace></row>
<row><sample-time>2000000</sample-time><thread id="8" fmt="Worker 0x2"/><weight ref="3"/><tagged-backtrace ref="4"/></row>
<row><sample-time>20000000</sample-time><thread ref="2"/><weight ref="3"/><tagged-backtrace ref="7"/></row>
</node></trace-query-result>
"""


class TimeProfileTests(unittest.TestCase):
    def setUp(self):
        handle = tempfile.NamedTemporaryFile("w", suffix=".xml", delete=False)
        handle.write(TRACE)
        handle.close()
        self.path = handle.name

    def tearDown(self):
        Path(self.path).unlink()

    def test_metadata_counts_main_thread_samples_through_references(self):
        self.assertEqual(PROFILE.metadata(self.path, 0, float("inf")),
                         {"window_ms": [0, None], "main_thread_ms": 4.0, "metadata_ms": 2.0})
        self.assertEqual(PROFILE.metadata(self.path, 1.5, 30)["metadata_ms"], 0.0)

    def test_runs_split_on_gaps(self):
        result = PROFILE.runs(self.path, 0, float("inf"), 2.5)
        self.assertEqual(result["runs"], 2)
        self.assertEqual(result["max_ms"], 3.0)


class GuardTests(unittest.TestCase):
    def fixture_app(self, directory, identifier):
        app = Path(directory) / "Fixture.app"
        (app / "Contents" / "MacOS").mkdir(parents=True)
        with open(app / "Contents" / "Info.plist", "wb") as handle:
            plistlib.dump({"CFBundleIdentifier": identifier, "CFBundleExecutable": "Fixture"}, handle)
        return app

    def test_scripts_refuse_apps_that_are_not_isolated_mocks(self):
        for identifier in ("eu.brevmail.brev", "eu.brevmail.brev.test.d20261218"):
            with tempfile.TemporaryDirectory() as directory:
                app = self.fixture_app(directory, identifier)
                out = Path(directory) / "out"
                for command in (
                    ["bash", str(PERF / "launch-timing.sh"), "--out", str(out), "--runs", "1", f"a={app}"],
                    ["bash", str(PERF / "profile-launch.sh"), "--out", str(out), str(app)],
                ):
                    result = subprocess.run(command, capture_output=True, text=True)
                    self.assertEqual(result.returncode, 2, command)
                    self.assertIn("not an isolated-mock test build", result.stderr)
                    self.assertFalse(out.exists())

    def test_shell_scripts_parse(self):
        for script in sorted(PERF.glob("*.sh")):
            subprocess.run(["bash", "-n", str(script)], check=True)


if __name__ == "__main__":
    unittest.main()
