# Performance Budgets

Warm-cache performance budgets for the macOS mail workspace (#304). These are
release-gate targets measured with network off the cached-inbox critical path.

See also: `docs/qa/performance-diagnostics.md` for signpost capture and privacy
rules.

## Measurement Conditions

- Apple Silicon Mac, macOS release or profiling build.
- Warm local database with headers already cached.
- Network disconnected or not required to render the first cached inbox page.
- Default fixture mailbox: **10k headers**; repeat spot checks on **100k**
  headers before major releases.
- Record only summarized durations and memory — never message content.

## Budget Table

| Metric | Target | Hard limit | Unit | Notes |
| --- | ---: | ---: | --- | --- |
| `cached_inbox_usable_ms` | 800 | 1500 | ms | First interactive inbox after selecting a warm folder |
| `cached_inbox_query_ms` | 200 | 400 | ms | Local header query / first page |
| `cached_thread_open_ms` | 300 | 600 | ms | Open a cached thread body |
| `list_scroll_frame_p95_ms` | 16 | 32 | ms | 95th percentile frame time while scrolling a warm list |
| `idle_resident_memory_mb` | 600 | 900 | MB | Resident memory after 60s idle with warm 10k-header mailbox |

Optional extended responsiveness & scale budgets (validated by `scripts/performance-budget-gate.sh` whenever included in the results JSON, and exercised on every PR via Swift package budget suites in `BrevBackend`, `BrevSyncEngine`, `BrevGmail`, and `BrevMail`):

| Metric | Target | Hard limit | Unit | Notes |
| --- | ---: | ---: | --- | --- |
| `fts5_100k_search_p95_ms` | 15 | 50 | ms | In-memory / WAL FTS5 local search across 100k cached headers |
| `compose_quote_guard_edit_p95_ms` | 1 | 5 | ms | Per-keystroke quote-boundary check on long quoted replies |
| `mega_thread_window_open_ms` | 15 | 50 | ms | Initial window projection for 100+ message conversations |
| `mega_thread_active_webviews_max` | 16 | 16 | count | Maximum concurrent live `WKWebView` cards in an expanded mega-thread |
| `warm_selection_lookup_10k_p95_ms` | 1 | 5 | ms | `J`/`K` message selection lookup & tail-page append on 10k headers |

The hard limits are enforced by `scripts/performance-budget-gate.sh`.

### Sign-off

- **Signed off 2026-12-19 (Henrik):** Confirmed the targets and hard limits above as written (`800/1500 ms` usable inbox, `200/400 ms` query, `300/600 ms` thread open, `16/32 ms` scroll frame p95, `600/900 MB` idle RSS) against the latest 10k Release `-O` Dovecot measurements (`cached_inbox_usable_ms` p95 `1,429 ms` on 2026-12-19, `cached_inbox_query_ms` `1–3 ms`, `cached_thread_open_ms` p95 `155 ms`, `idle_resident_memory_mb` p95 `267.3 MB`; `list_scroll_frame_p95_ms` remains unmeasured on the headless mini, with scroll busy-run proxy p95 `19 ms`). The follow-up 10k/50k/100k Dovecot run on `main` `f8a984c7` (`docs/qa/results/performance-live-2026-12-19-dovecot.json`) subsequently measured 10k S1 p95 `1,262 ms`, S2 query p95 `1.0 ms`, S6 thread open p95 `157.0 ms`, and S9 idle RSS p95 `210.4 MB`.

## Running the Gate

### Policy self-test (no live app required)

```sh
scripts/performance-budget-gate.sh --self-test
```

The `performance-budget` job runs this policy check on Linux with Bash and
Python. It checks synthetic values, including missing and invalid measurements.
The Swift performance fixtures run separately in the macOS `BrevBackend` and
`BrevSyncEngine` jobs. Live app measurements require the procedure below.

### Live measurement pass

1. Capture signposts using `docs/qa/performance-diagnostics.md`, or follow
   the scenario script in `docs/qa/performance-live-run.md`.
2. Summarize the warm-cache scenarios into JSON, by hand or with
   `scripts/performance-summarize-trace.py <log export> --scroll-p95-ms N --memory-mb N`:

```json
{
  "cached_inbox_usable_ms": 720,
  "cached_inbox_query_ms": 180,
  "cached_thread_open_ms": 260,
  "list_scroll_frame_p95_ms": 14,
  "idle_resident_memory_mb": 540
}
```

3. Evaluate the gate:

```sh
BREV_PERF_RESULTS_JSON=/tmp/brev-perf.json scripts/performance-budget-gate.sh
```

The script exits non-zero on missing measurements or hard-limit violations.

## Release Integration

- Optional during beta: `scripts/beta-readiness.sh --perf` runs the policy
  self-test only.
- Before declaring a release blocking: run the live measurement pass on a 10k
  fixture mailbox and archive the redacted JSON under `docs/qa/results/`.

## Fixture Mailbox Sizes

| Size | Purpose |
| --- | --- |
| 10k headers | Default CI/local gate |
| 100k headers | Pre-release regression spot check for large mailboxes |

Synthetic fixtures should be generated from local cache/import tooling rather
than real user mail. Do not commit provider data.

## Measurement harness

For release evaluation, write a JSON object keyed by metric raw values and run:

```bash
BREV_PERF_RESULTS_JSON=/tmp/brev-perf-results.json scripts/performance-budget-gate.sh
```

A sample/template harness lives at `scripts/performance-measure-template.sh`.

## Synthetic header storage comparison

The ADR-0087 baseline suite compares a full JSON snapshot read with a bounded
50-header SQLite query over identical synthetic 10k/50k fixtures:

```sh
swift test --package-path packages/BrevSyncEngine --filter IMAPHeaderReadBaselineTests
```

Use `-c release` for an optimized comparison on an authorized test machine.
The suite prints four alternating-order `PERF header-read.sample` records
and one median summary per fixture. Fixture creation is excluded. SQLite
open, query and combined times are separate; JSON time includes construction
of a fresh cache and its complete snapshot read.

`cold=store-reopen` means fresh cache objects and database connections. The
OS page cache is uncontrolled. This is not a process-cold app launch, a live
folder-open trace or a test of migration overhead. Assertions verify page
contents and legacy metadata, not speed inequalities on shared CI runners.
Keep the commit, build mode, environment and complete samples with any timing
comparison. These results do not replace the live measurement gate above.
