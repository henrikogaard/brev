# Performance Live Run (issue #28 §5)

Operator script for the live measurements that the deterministic harness in
`docs/qa/performance-baseline-2026-09.md` cannot produce: cold/warm folder
selection, list scrolling, sidebar resizing, search latency, CPU and memory on
a real multi-mailbox workspace. Budget definitions live in
`docs/qa/performance-budgets.md`; signpost names and privacy rules in
`docs/qa/performance-diagnostics.md`.

Total operator time: about 30 minutes. Nothing here uploads anything; the
unified log export contains timings, counts and path names only.

## 0. Preconditions

- Apple Silicon Mac on mains power, no other heavy apps running.
- A test build (`script/build_and_run.sh --live`) signed into the accounts you
  use daily. Never the release `Brev.app`.
- At least two accounts, one folder with 10k+ cached headers (Inbox or
  All Mail), and the header cache already warm (open the folder once and wait
  for paging to settle before starting the clock).
- Instruments installed (ships with Xcode).

Write down: date, commit (`git rev-parse --short HEAD`), macOS version,
account count and provider kinds (IMAP / Gmail — no addresses), and the header
count of the large folder (Settings › Storage, or the footer stats row).

## 1. Start capture

Before launching the test app, record `run_start=$(date '+%Y-%m-%d %H:%M:%S')`.
After launch, select its exact PID from `ps -axo pid=,command=`; verify that
`ps -p "$pid" -o command=` names the test app executable, not a build script,
SwiftPM test helper, or WebKit process. Do not pick the first substring match.
Use a new PID/start pair for every relaunch; never concatenate different runs.

Terminal 1 — live log, leave running for the current process:

```sh
log stream --info --style compact --predicate "subsystem == \"eu.brevmail.brev\" AND category == \"Performance\" AND processIdentifier == $pid"
```

Terminal 2 — CPU sampler, leave running (records `%CPU` and RSS in MB once a
second; PID is the test build):

```sh
while sleep 1; do ps -o %cpu=,rss= -p "$pid" | awk '{printf "%s cpu=%s rss_mb=%.0f\n", strftime("%H:%M:%S"), $1, $2/1024}'; done | tee /tmp/brev-cpu.log
```

Instruments — File › New › **Blank**, add **Points of Interest**,
**Core Animation FPS** (or **Animation Hitches** on macOS 14+), **Time
Profiler** and **Allocations**. Target the test build process. Press Record.

## 2. Scenarios

Run each step once, wait for the list/reader to settle, then move on. Note
the wall-clock time at the start of each step so log lines can be attributed.

| Step | Action | What it measures |
| --- | --- | --- |
| S1 cold launch | Capture launch-to-first-usable-inbox with Instruments launch recording; keep cache warm but process cold. Repeat at least 20 launches with a new PID/start pair each time | Externally measured launch p95 → `cached_inbox_usable_ms`; `ui.startup.ready` remains separate session-restore/workspace diagnostics, not launch timing |
| S2 warm selection | Select a different folder, then re-select the large folder; repeat at least 20× | Warm `ui.list` diagnostics and `cached_inbox_query_ms`; **not** launch-to-usable |
| S3 scroll | Two-finger scroll from top to bottom of the large folder at a steady pace, then back, ~20 s each way | Core Animation FPS / hitches → `list_scroll_frame_p95_ms` |
| S4 load more | Scroll to the end until three more pages load | `mail.messages.page path=server`, `mail.threads.resolve update=incremental` |
| S5 sidebar resize | Drag the sidebar divider slowly narrower and wider for ~15 s while the large folder is shown | Frame time in Instruments; `Message List Presentation Build` signpost count should stay near zero |
| S6 open messages | Open at least 20 cached messages, equally split between plain text and HTML with images/attachments; preserve first/reused WebKit observations separately | `ui.body.visible` → `cached_thread_open_ms`; fetch and render remain separate diagnostics |
| S7 search | Search the current folder for a common word; then All Mailboxes; then repeat the same search (cache-warm) | `ui.search`, `mail.search path=…`, `mail.search.cacheRead` |
| S8 unified inbox | Switch to the unified inbox, reload, scroll one screen | `Unified Inbox Reload`, `Unified Inbox Presentation Build` |
| S9 idle | Leave the app in the foreground on the large folder for 60 s without touching it | Last `rss_mb` value in `/tmp/brev-cpu.log` → `idle_resident_memory_mb`; `%cpu` should be ≈0 |
| S10 background | Close the main window, with "Check mail when the window is closed" on, wait for two refresh ticks | `%cpu` between ticks; `mail.headers.cacheFlush` after each tick |

Stop Instruments after S10.

## 3. Read the numbers

Export the log for the session window:

```sh
scripts/collect-performance-trace.sh --pid "$pid" --start "$run_start" \
  --output /tmp/brev-performance.log
```

From Instruments:

- **Scroll p95**: Core Animation FPS track → select the S3 region → the
  summary shows frame durations; read the 95th percentile (or convert hitch
  duration if using Animation Hitches). Typical values: 8–16 ms on Apple
  Silicon.
- **Sidebar resize**: same track over the S5 region; note the worst frame and
  whether Time Profiler's heaviest stack is in `MessageListView` /
  `BrevMailRootView` body evaluation (layout) or in `BrevBackend` (which would
  mean a derivation is being recomputed on resize and is a bug).
- **CPU**: from `/tmp/brev-cpu.log`, note the peak `%cpu` during S3/S4 and the
  steady value during S9/S10.

For budget query/open values, capture a **separate controlled cached run**
containing only S2 and S6 after startup has settled. Record a fresh
`cached_start` immediately before those steps; export immediately after them
with the same PID and `--start "$cached_start"` to `/tmp/brev-cached.log`.
Do not use `--cached-workload` on the mixed exploratory trace, network/cold
workloads, or mock data as readiness evidence. Keep plain-text/HTML and
first/reused renderer notes in the result's accompanying report.

Summarize to budget JSON (per-event count/median/nearest-rank p95/max are
under `_detail`). Logged budget metrics require at least 20 successful samples;
smaller samples remain diagnostic and are flagged `limited_sample`. This floor
prevents a one- or two-sample “p95”; it is not a statistical-confidence claim.
The collector header preserves PID/start attribution. Old unscoped exports
still produce diagnostic detail but cannot emit passing budget values.
Missing measurements remain absent, so the gate fails as incomplete:

```sh
scripts/performance-summarize-trace.py /tmp/brev-cached.log \
  --cached-workload \
  --inbox-usable-ms <externally measured launch-to-usable p95 from S1> \
  --scroll-p95-ms <from Instruments> \
  --memory-mb <last rss_mb from S9> \
  --output /tmp/brev-perf-results.json
BREV_PERF_RESULTS_JSON=/tmp/brev-perf-results.json scripts/performance-budget-gate.sh
```

Never substitute a warm list reload, workspace load, body fetch, or HTML import
duration for end-to-end usable/visible timing. The script does not do so.
For simulator logs, use that simulator's `log show` with the same PID/start
predicate; do not reuse host PIDs. Physical-iPhone and live-mailbox readiness
still require their own measurements.

## 4. Record

Copy `/tmp/brev-perf-results.json` to
`docs/qa/results/performance-live-<YYYY-MM-DD>.json` and add a short section
to `docs/qa/performance-baseline-2026-09.md` under **Live measurements** with
the preconditions from step 0, the gate verdict, the S5 finding (layout vs
backend), and the S9/S10 CPU values. Leave the Instruments `.trace` out of the
repository; it can contain symbolicated paths.

## 5. What to do with the result

| Observation | Meaning | Next step |
| --- | --- | --- |
| `cached_inbox_query_ms` over target, `mail.threads.resolve hit=false` on every selection | Resolver state is being dropped between selections | Check `clearLocalCaches` callers |
| `mail.imap.sessionQueueWait` p95 over ~200 ms during S4/S7 | Foreground work queued behind background sync on the single IMAP session | Justifies the deferred second command session |
| Scroll p95 over 16 ms with `Message List Presentation Build` firing per frame | Presentation cache misses — headers buffer identity not stable | Inspect the `@State headers` path in `MessageListView` |
| S5 heaviest stack in `BrevBackend` | Sidebar resize triggers backend derivation | Bug; file it with the stack |
| S10 `%cpu` steady above 1–2 % | Background cadence or IDLE loop is busy | Check `BackgroundMailCoordinator` tick interval |
| `idle_resident_memory_mb` over 600 with one 10k folder | Header snapshots or presentation caches retained per folder | Allocations track → largest live category |

## 6. Mock launch harness (UI side only)

`scripts/perf/` measures launch work in isolated-mock test builds, without a
mail server or network. It is how the
[launch restructure plan](../specs/2026-12-18-message-list-launch-restructure-plan.md)
iterates. It does not replace S1: only the fixture run above gives
`cached_inbox_usable_ms`. Every script refuses a bundle that is not an
isolated mock, and outputs go to a new private directory.

```sh
script/build_and_run.sh --isolated-mock --optimized --build-only   # mock code with -O, WMO
scripts/perf/launch-timing.sh --out "$OUT/ab" --runs 15 main=<A.app> change=<B.app>
scripts/perf/launch_stats.py compare "$OUT/ab" --base main --candidate change
scripts/perf/profile-launch.sh --out "$OUT/tp" <app>
scripts/perf/time_profile.py metadata "$OUT/tp/time-profile.xml" --to 1500
scripts/perf/scroll-proxy.sh --out "$OUT/scroll" <app>               # needs cua-driver
scripts/perf/time_profile.py runs "$OUT/scroll/time-profile.xml"
```

- `launch-timing.sh` times `open` to the first `ui.list finished` and
  `ui.startup.ready` lines of the launched PID, with 10k mock messages by
  default. In Debug builds it also enables `BREV_PERF_FIRST_ROW`. Use
  `--metric row_ms` to compare the first main-queue callback with an attached
  list row in the visible area (`ui.list.visible`). This approximates layout
  readiness. Actual frame presentation and successful input need separate
  checks. Older builds and empty lists leave that measurement blank.
  Summary and comparison output report observed (`n`) and `missing` counts
  for each metric. Percentiles use observed samples only. Check missing
  counts before interpreting slow launches or comparing two builds.
  With two apps it runs them in pairs and alternates which goes first.
  Each app first gets one unrecorded warm-up launch, because a new copy's
  first launch also pays for its container and registration. Compare two
  separate builds rather than two copies of one build.
- Treat a paired difference under about 25 ms with caution. Two builds of the
  same commit differed by a median of 0.5–25 ms in A/A checks (sign test
  p ≥ 0.75).
- `launch_stats.py compare` reports the paired median difference and a
  two-sided exact sign test. p95 appears only from 20 runs.
- `profile-launch.sh` can fail with "ambiguous" when several builds share the
  app's name. Profile a build before making the next one, or remove the others.
- `time_profile.py metadata` gives main-thread time in Swift type-metadata
  lookup. `runs` gives main-thread busy runs, a proxy for long frames where the
  Animation Hitches tables stay empty. It is not a frame time.
- Record content-free numbers only. Leave traces and logs out of the
  repository.
