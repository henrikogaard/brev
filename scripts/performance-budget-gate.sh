#!/usr/bin/env bash
# performance-budget-gate.sh — Evaluate warm-cache performance budgets (#304).

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

mode="evaluate"

usage() {
  cat <<'EOF'
usage: scripts/performance-budget-gate.sh [--self-test]

Modes:
  (default)   Evaluate BREV_PERF_RESULTS_JSON when set; otherwise require the file.
  --self-test Run the deterministic budget policy self-check (safe on any dev machine).

Environment:
  BREV_PERF_RESULTS_JSON   JSON object keyed by budget metric raw values.
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --self-test)
      mode="self-test"
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "performance-budget-gate.sh: unknown argument: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

run_policy_self_test() {
  python3 - <<'PY'
import math

required_budgets = {
    "cached_inbox_usable_ms": 1500,
    "cached_inbox_query_ms": 400,
    "cached_thread_open_ms": 600,
    "list_scroll_frame_p95_ms": 32,
    "idle_resident_memory_mb": 900,
}

optional_budgets = {
    "fts5_100k_search_p95_ms": 50,
    "compose_quote_guard_edit_p95_ms": 5,
    "mega_thread_window_open_ms": 50,
    "mega_thread_active_webviews_max": 16,
    "warm_selection_lookup_10k_p95_ms": 5,
}

def violations(data):
    failures = []
    for key, limit in required_budgets.items():
        if key not in data:
            failures.append(f"missing measurement: {key}")
            continue
        value = data[key]
        if isinstance(value, bool) or not isinstance(value, (int, float)) or not math.isfinite(value) or value < 0 or value > limit:
            failures.append(f"{key}={value} exceeds hard limit {limit}")
    for key, limit in optional_budgets.items():
        if key not in data:
            continue
        value = data[key]
        if isinstance(value, bool) or not isinstance(value, (int, float)) or not math.isfinite(value) or value < 0 or value > limit:
            failures.append(f"{key}={value} exceeds hard limit {limit}")
    return failures

sample = {key: limit - 1 for key, limit in required_budgets.items()}
assert violations(sample) == []
extended_sample = {
    **sample,
    **{key: limit - 1 for key, limit in optional_budgets.items()},
}
assert violations(extended_sample) == []
assert violations({**sample, "cached_inbox_query_ms": 401})
assert violations({**extended_sample, "fts5_100k_search_p95_ms": 51})
assert violations({**extended_sample, "mega_thread_active_webviews_max": 17})
assert violations({**extended_sample, "compose_quote_guard_edit_p95_ms": 6})
assert violations({**extended_sample, "warm_selection_lookup_10k_p95_ms": 6})
for invalid in (-1, float("nan"), float("inf"), float("-inf"), True, None, "1"):
    assert violations({**sample, "cached_inbox_query_ms": invalid})
    assert violations({**extended_sample, "fts5_100k_search_p95_ms": invalid})
assert violations({key: value for key, value in sample.items() if key != "idle_resident_memory_mb"})
print("performance-budget-gate.sh: policy self-check OK")
PY
}

if [[ "$mode" == "self-test" ]]; then
  echo "==> performance budget policy self-check"
  run_policy_self_test
  exit 0
fi

results_path="${BREV_PERF_RESULTS_JSON:-}"
if [[ -z "$results_path" ]]; then
  echo "performance-budget-gate.sh: BREV_PERF_RESULTS_JSON is required for evaluation" >&2
  echo "Use --self-test for policy-only checks or provide summarized measurements." >&2
  exit 1
fi

if [[ ! -f "$results_path" ]]; then
  echo "performance-budget-gate.sh: missing results file: $results_path" >&2
  exit 1
fi

python3 - "$results_path" <<'PY'
import json
import math
import sys

path = sys.argv[1]
with open(path, "r", encoding="utf-8") as handle:
    data = json.load(handle)

required_budgets = {
    "cached_inbox_usable_ms": 1500,
    "cached_inbox_query_ms": 400,
    "cached_thread_open_ms": 600,
    "list_scroll_frame_p95_ms": 32,
    "idle_resident_memory_mb": 900,
}

optional_budgets = {
    "fts5_100k_search_p95_ms": 50,
    "compose_quote_guard_edit_p95_ms": 5,
    "mega_thread_window_open_ms": 50,
    "mega_thread_active_webviews_max": 16,
    "warm_selection_lookup_10k_p95_ms": 5,
}

violations = []
for key, limit in required_budgets.items():
    if key not in data:
        violations.append(f"missing measurement: {key}")
        continue
    value = data[key]
    if isinstance(value, bool) or not isinstance(value, (int, float)) or not math.isfinite(value) or value < 0:
        violations.append(f"invalid measurement: {key}={value!r} (expected finite nonnegative number)")
    elif value > limit:
        violations.append(f"{key}={value} exceeds hard limit {limit}")

for key, limit in optional_budgets.items():
    if key not in data:
        continue
    value = data[key]
    if isinstance(value, bool) or not isinstance(value, (int, float)) or not math.isfinite(value) or value < 0:
        violations.append(f"invalid measurement: {key}={value!r} (expected finite nonnegative number)")
    elif value > limit:
        violations.append(f"{key}={value} exceeds hard limit {limit}")

if violations:
    print("performance-budget-gate.sh: budget violations:")
    for item in violations:
        print(f"  - {item}")
    sys.exit(1)

print("performance-budget-gate.sh: all budgets within hard limits")
PY
