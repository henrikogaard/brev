#!/usr/bin/env python3
"""Main-thread summaries of an xctrace time-profile export (#269).

usage:
  time_profile.py metadata <export.xml> [--from MS] [--to MS] [--pattern REGEX] [--json]
  time_profile.py timeline <export.xml> [--bucket MS] [--to MS]
  time_profile.py top <export.xml> [--from MS] [--to MS] [--filter REGEX]
  time_profile.py callers <export.xml> PATTERN [--from MS] [--to MS]
  time_profile.py runs <export.xml> [--from MS] [--to MS] [--gap MS] [--json]

Times are milliseconds from the first sample in the export.
`metadata` measures Swift type-metadata lookup, the phase 1 gate.
`runs` groups consecutive main-thread samples into busy runs, a proxy for
long frames on hosts where the hitch tables stay empty.
"""

import argparse
import collections
import json
import re
import statistics
import sys
import xml.etree.ElementTree as ET

OWN = re.compile(r"Brev|MockBackend|MessageList|Mail[A-Z]")
METADATA = r"getTypeByMangled"


def samples(path):
    """Yields (ms since first sample, is main thread, frame names innermost first, weight ms)."""
    values = {}  # id -> (fmt, text)
    stacks = {}  # backtrace id -> frame names
    first = None
    for _, element in ET.iterparse(path, events=("end",)):
        tag = element.tag
        identifier = element.get("id")
        if tag == "frame":
            if identifier is not None:
                values[identifier] = (element.get("name") or element.get("addr") or "?", "")
            continue
        if tag in ("backtrace", "tagged-backtrace"):
            if identifier is not None:
                names = []
                for frame in element.iter("frame"):
                    reference = frame.get("ref")
                    names.append(values.get(reference, ("?", ""))[0] if reference is not None
                                 else frame.get("name") or frame.get("addr") or "?")
                stacks[identifier] = names
            continue
        if tag != "row":
            if identifier is not None:
                values[identifier] = (element.get("fmt", ""), element.text or "")
            continue

        def value(name):
            child = element.find(name)
            if child is None:
                return None
            reference = child.get("ref")
            return values.get(reference) if reference is not None else (child.get("fmt", ""), child.text or "")

        time_value = value("sample-time")
        thread_value = value("thread")
        if time_value is None or thread_value is None:
            element.clear()
            continue
        stack_element = element.find("tagged-backtrace")
        if stack_element is None:
            stack_element = element.find("backtrace")
        names = []
        if stack_element is not None:
            names = stacks.get(stack_element.get("ref") or stack_element.get("id"), [])
        weight = value("weight")
        t = int(time_value[1]) / 1e6
        if first is None:
            first = t
        yield (t - first, "Main Thread" in thread_value[0], names,
               int(weight[1]) / 1e6 if weight and weight[1] else 1.0)
        element.clear()


def main_samples(path, start=0.0, end=float("inf")):
    for t, main, names, weight in samples(path):
        if main and start <= t <= end:
            yield t, names, weight


def metadata(path, start, end, pattern=METADATA):
    matcher = re.compile(pattern)
    total = hit = 0.0
    for _, names, weight in main_samples(path, start, end):
        total += weight
        if any(matcher.search(name) for name in names):
            hit += weight
    return {"window_ms": [start, end if end != float("inf") else None],
            "main_thread_ms": round(total, 1), "metadata_ms": round(hit, 1)}


def busy_runs(times, weight, gap):
    runs = []
    start = previous = None
    for t in sorted(times):
        if start is None:
            start = previous = t
            continue
        if t - previous > gap:
            runs.append(previous - start + weight)
            start = t
        previous = t
    if start is not None:
        runs.append(previous - start + weight)
    return sorted(runs)


def runs(path, start, end, gap):
    times, weight = [], 1.0
    for t, _, sample_weight in main_samples(path, start, end):
        times.append(t)
        weight = sample_weight
    found = busy_runs(times, weight, gap)
    result = {"runs": len(found), "busy_ms": round(sum(found), 1)}
    if found:
        result.update({
            "median_ms": round(statistics.median(found), 1),
            "p95_ms": round(found[max(0, -(-95 * len(found) // 100) - 1)], 1),
            "max_ms": round(found[-1], 1),
            "over_16_7": sum(run > 16.7 for run in found),
            "over_33_3": sum(run > 33.3 for run in found),
        })
    return result


def timeline(path, bucket, end):
    busy = collections.Counter()
    meta = collections.Counter()
    owners = collections.defaultdict(collections.Counter)
    for t, names, weight in main_samples(path, 0, end):
        index = int(t // bucket)
        busy[index] += weight
        if any(METADATA in name for name in names):
            meta[index] += weight
        owner = next((n for n in names if OWN.search(n) and "BrevAppMain" not in n), "(no Brev frame)")
        owners[index][owner[:110]] += weight
    for index in sorted(busy):
        top = " ; ".join(f"{name} {ms:.0f}" for name, ms in owners[index].most_common(2))
        print(f"{int(index * bucket):6d}ms busy={busy[index]:5.0f} meta={meta[index]:5.0f} | {top}")


def top(path, start, end, filter_pattern):
    matcher = re.compile(filter_pattern) if filter_pattern else None
    inclusive, own = collections.Counter(), collections.Counter()
    total = 0.0
    for _, names, weight in main_samples(path, start, end):
        total += weight
        if names:
            own[names[0]] += weight
        for name in set(names):
            if matcher is None or matcher.search(name):
                inclusive[name] += weight
    print(f"main-thread ms in window: {total:.0f}")
    print("== inclusive ==")
    for name, ms in inclusive.most_common(40):
        print(f"{ms:8.0f}  {name[:170]}")
    print("== self ==")
    for name, ms in own.most_common(20):
        print(f"{ms:8.0f}  {name[:170]}")


def callers(path, pattern, start, end):
    matcher = re.compile(pattern)
    count = 0
    own = collections.Counter()
    for _, names, weight in main_samples(path, start, end):
        if not any(matcher.search(name) for name in names):
            continue
        count += weight
        for name in set(names):
            if OWN.search(name) and "BrevAppMain" not in name:
                own[name[:150]] += weight
    print(f"main-thread ms with {pattern}: {count:.0f}")
    for name, ms in own.most_common(25):
        print(f"{ms:6.0f}  {name}")


def main(argv):
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)

    def window(p):
        p.add_argument("export")
        p.add_argument("--from", dest="start", type=float, default=0.0)
        p.add_argument("--to", dest="end", type=float, default=float("inf"))

    m = sub.add_parser("metadata")
    window(m)
    m.add_argument("--pattern", default=METADATA)
    m.add_argument("--json", action="store_true")
    t = sub.add_parser("timeline")
    t.add_argument("export")
    t.add_argument("--bucket", type=float, default=100.0)
    t.add_argument("--to", dest="end", type=float, default=4000.0)
    o = sub.add_parser("top")
    window(o)
    o.add_argument("--filter")
    c = sub.add_parser("callers")
    window(c)
    c.add_argument("pattern")
    r = sub.add_parser("runs")
    window(r)
    r.add_argument("--gap", type=float, default=2.5)
    r.add_argument("--json", action="store_true")
    args = parser.parse_args(argv)

    if args.command == "metadata":
        result = metadata(args.export, args.start, args.end, args.pattern)
    elif args.command == "runs":
        result = runs(args.export, args.start, args.end, args.gap)
    elif args.command == "timeline":
        timeline(args.export, args.bucket, args.end)
        return 0
    elif args.command == "top":
        top(args.export, args.start, args.end, args.filter)
        return 0
    else:
        callers(args.export, args.pattern, args.start, args.end)
        return 0
    if args.json:
        print(json.dumps(result, indent=2, sort_keys=True))
    else:
        print(" ".join(f"{key}={value}" for key, value in result.items()))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
