# Brev

Brev is a SwiftUI mail client for macOS and iOS. Use the tools pinned in
`.mise.toml`, Tuist and Swift Package Manager. Target `main` and use Conventional
Commits. Keep related steps in one PR.

## Design and implementation

- Find the relevant subsystem in [the design index](docs/design/README.md).
  Update its document when architecture, privacy or protocols change.
- App targets live in `apps/macOS` and `apps/iOS`. Share UI through
  `packages/BrevDesign`. Keep provider adapters in their own packages.
- Follow [the backend contract](docs/design/architecture.md). Views use
  `BrevBackend` domain models and `backend.capabilities`. Keep concrete provider
  checks, SDKs, Realm and SQLite types out of views.
- Use `@Environment(\.brevTheme)` tokens. Only structural `Color.clear` is
  exempt from the literal color ban.
- Localize user-facing strings through String Catalogs. Use the app bundle in
  app targets and `.module` in packages. See [UI conventions](docs/design/design-system-and-ui.md).
- Start Swift files under `apps` and `packages` with the MIT header from
  `file-header-template.txt`. Document public types and methods.

## Privacy and test isolation

- No telemetry libraries. Never commit credentials, mailbox data, signing
  material or private diagnostics.
- Every new external call requires explicit opt-in or clear onboarding consent.
  Update [PRIVACY.md](PRIVACY.md) and the [external network calls ledger](docs/design/privacy-and-security.md)
  and run `scripts/privacy-audit.sh`. Use `scripts/test-telemetry-artifacts.sh`
  to check for telemetry regressions.
- Use [isolated test modes](docs/design/platform-release-and-qa.md) and the
  dated `Brev Test (YYYY-MM-DD).app` identity from `script/build_and_run.sh`.
  Never produce, replace or stop `/Applications/Brev.app` during verification.
- Only an explicit request to rebuild the live app authorizes
  `script/build_and_run.sh --install-run --release-main --live` on a clean
  checkout matching `origin/main`. Keep mocks out of the live app.

## Verification and release

- Run checks on the designated remote Apple build host. Choose the affected
  package or target, e.g. `swift test --package-path packages/BrevBackend`,
  `tuist generate`, `tuist build BrevMacOS` or `tuist build BrevIOS`.
- Use `scripts/lint.sh` for Swift changes. It checks formatting too.
  For install or build environment changes, run `scripts/test-build-run-env.sh`.
- Verify new and changed views in a rendered build and cover them with snapshot
  tests. Register new macOS pixel suites in the pre-26 skip list and, on
  supported hosts, in the `snapshot-macos` job’s `-only-testing` list in
  `.github/workflows/build.yml`.
- Report live-provider and device results only from actual checks. Update QA
  reports when new evidence changes the result. Update the project board only
  on request. The maintainer moves issues to Done after QA and acceptance.
- Update `CHANGELOG.md` under Unreleased for user-visible or release-facing
  changes. Reserve `WORKLOG.md` for durable decisions or handoffs.
- For an explicitly requested iOS beta, follow [iOS TestFlight](docs/release.md#ios-testflight).
  Confirm What to Test notes before running `scripts/release-ios-beta.sh`
  once on the release Mac mini. Report the script’s `Done` line. macOS
  Sparkle releases require separate authorization.
