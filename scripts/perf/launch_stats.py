#!/usr/bin/env python3
"""Summarize scripts/perf/launch-timing.sh output (#269).

usage:
  launch_stats.py summary <out-dir> [--json]
  launch_stats.py compare <out-dir> --base <label> --candidate <label> [--metric ready_ms] [--json]

Times are milliseconds from just before `open` to each first marker of the
launched PID. row_ms measures an attached, visible row in a Debug build.
p95 is nearest-rank and reported only for n >= 20, as in the live-run guide.
compare pairs runs by pair number and applies a two-sided exact sign test.
"""

import argparse
import csv
import datetime
import json
import math
from pathlib import Path
import statistics
import sys

MARKERS = {"list_ms": "ui.list finished", "ready_ms": "ui.startup.ready", "row_ms": "ui.list.visible"}
METRICS = tuple(MARKERS)


def log_timestamp(value):
    """Parses `log stream --style ndjson` timestamps such as 2026-12-18 13:45:01.123456+0100."""
    return datetime.datetime.strptime(value, "%Y-%m-%d %H:%M:%S.%f%z").timestamp()


def first_marks(lines, pid, t0):
    """Milliseconds from t0 to each marker's first line from pid."""
    marks = {}
    for line in lines:
        try:
            event = json.loads(line)
        except ValueError:
            continue
        if event.get("processID") != pid:
            continue
        message = event.get("eventMessage", "")
        for key, prefix in MARKERS.items():
            if key not in marks and message.startswith(prefix):
                marks[key] = round((log_timestamp(event["timestamp"]) - t0) * 1000)
    return marks


def load_runs(out_dir):
    out_dir = Path(out_dir)
    runs = []
    with open(out_dir / "runs.tsv", newline="") as handle:
        for row in csv.DictReader(handle, delimiter="\t"):
            pid = int(row["pid"])
            with open(out_dir / row["log"]) as log:
                marks = first_marks(log, pid, float(row["t0"]))
            runs.append({
                "label": row["label"],
                "run": int(row["run"]),
                "pair": int(row["pair"]),
                "rss_mb": int(row["rss_mb"]) if row["rss_mb"] else None,
                **{key: marks.get(key) for key in METRICS},
            })
    return runs


def nearest_rank(values, percent):
    ordered = sorted(values)
    return ordered[max(0, math.ceil(percent * len(ordered) / 100) - 1)]


def describe(values):
    total = len(values)
    values = [value for value in values if value is not None]
    result = {"n": len(values), "missing": total - len(values)}
    if not values:
        return result
    result.update(median=statistics.median(values), min=min(values), max=max(values))
    if len(values) >= 20:
        result["p95"] = nearest_rank(values, 95)
    return result


def summary(runs):
    labels = sorted({run["label"] for run in runs})
    return {
        label: {
            key: describe([run[key] for run in runs if run["label"] == label])
            for key in (*METRICS, "rss_mb")
        }
        for label in labels
    }


def sign_test(wins, losses):
    """Two-sided exact binomial p for wins against losses; ties are dropped first."""
    n = wins + losses
    if n == 0:
        return 1.0
    tail = sum(math.comb(n, k) for k in range(0, min(wins, losses) + 1)) / 2 ** n
    return min(1.0, 2 * tail)


def compare(runs, base, candidate, metric="ready_ms"):
    by_pair = {}
    for run in runs:
        if run["label"] in (base, candidate) and run[metric] is not None:
            by_pair.setdefault(run["pair"], {})[run["label"]] = run[metric]
    deltas = [pair[candidate] - pair[base] for pair in by_pair.values() if len(pair) == 2]
    faster = sum(delta < 0 for delta in deltas)
    slower = sum(delta > 0 for delta in deltas)
    return {
        "metric": metric,
        "pairs": len(deltas),
        "base": describe([run[metric] for run in runs if run["label"] == base]),
        "candidate": describe([run[metric] for run in runs if run["label"] == candidate]),
        "median_delta_ms": statistics.median(deltas) if deltas else None,
        "candidate_faster": faster,
        "candidate_slower": slower,
        "ties": len(deltas) - faster - slower,
        # Three significant figures: 20 of 20 pairs gives p ≈ 1.9e-06, not 0.
        "sign_test_p": float(f"{sign_test(faster, slower):.3g}"),
    }


def main(argv):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)
    s = sub.add_parser("summary")
    s.add_argument("out_dir")
    s.add_argument("--json", action="store_true")
    c = sub.add_parser("compare")
    c.add_argument("out_dir")
    c.add_argument("--base", required=True)
    c.add_argument("--candidate", required=True)
    c.add_argument("--metric", choices=METRICS, default="ready_ms")
    c.add_argument("--json", action="store_true")
    args = parser.parse_args(argv)

    runs = load_runs(args.out_dir)
    if args.command == "summary":
        result = summary(runs)
    else:
        result = compare(runs, args.base, args.candidate, args.metric)
    if args.json:
        print(json.dumps(result, indent=2, sort_keys=True))
        return 0
    if args.command == "summary":
        for label, metrics in result.items():
            for key, stats in metrics.items():
                fields = " ".join(f"{name}={value}" for name, value in stats.items())
                print(f"{label:<12} {key:<9} {fields}")
    else:
        for key, value in result.items():
            print(f"{key}: {value}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
