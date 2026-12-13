# Release Runbook

This runbook turns a verified local build into a shareable macOS beta
or an internal iOS TestFlight build.
It intentionally keeps signing, notarization, and Sparkle private keys
on Henrik's release machine. CI may build unsigned artifacts, but it
must not receive Developer ID certificates, App Store Connect API keys,
or Sparkle EdDSA private keys unless a later ADR explicitly changes the
release model.

## Automated releases (ADR-0080)

ADR-0080 replaced the "keys stay on the release machine" rule. Signing
material now lives in GitHub Actions repository secrets scoped to the
`release-signing` environment, and two workflows produce signed builds:

- **Stable** — `.github/workflows/release.yml` runs on pushes of `vX.Y.Z`
  tags. It archives and exports `Brev.app` (`eu.brevmail.brev`), notarizes
  and staples `Brev-X.Y.Z.dmg`, creates the GitHub Release for the tag
  (fails rather than clobbering an existing release), and merges the new
  item into `appcast.xml` on the `gh-pages` branch.
- **Nightly** — `.github/workflows/nightly.yml` runs at `47 23 * * *`
  UTC (00:47 CET / 01:47 CEST) plus manual dispatch. A `plan` job refuses
  non-`main` refs, selects the newest commit on `main` with a successful
  Build run (main's head can carry only cancelled runs when `build.yml`'s
  cancel-in-progress fires), skips the run when that commit matches the
  one recorded in the `nightly` pre-release body
  (`<!-- brev-nightly-commit: SHA -->`), and requires the selected
  commit's Build run to exist. The build produces `Brev Nightly.app`
  (`eu.brevmail.brev.nightly`, version `X.Y.Z-nightly.YYYYMMDD`), force-moves
  the `nightly` tag, replaces the assets on the rolling `nightly`
  pre-release, and merges the item into `appcast-nightly.xml` (capped at
  14 items). A `nightly-retry.yml` watchdog re-runs the nightly's failed
  jobs at +40/+80 minutes when the macOS build job failed without ever
  acquiring a runner (zero steps, no runner ID), bounded to three total
  attempts. Because the dated DMG asset is deleted each night, older
  appcast items point at dead URLs — accepted; only the newest item's
  download works.

Both feeds are served by GitHub Pages from the `gh-pages` branch root at
`https://henrikogaard.github.io/brev/`. The workflows create an orphan
`gh-pages` branch with `.nojekyll` on first run; enable Pages from that
branch once (repo Settings → Pages → Deploy from a branch → `gh-pages`
`/`).

To recover a failed existing tag using the current workflow, dispatch Release
on `main` and select that tag. Re-running the old failed run uses its original
workflow and environment, so it does not pick up a workflow repair:

```sh
gh workflow run release.yml --ref main -f tag=v0.2.0
```

The workflow checks out `refs/tags/<tag>`, validates the `vX.Y.Z` format, and
checks main ancestry plus a successful Build for the checked-out tag SHA.
The signing action is loaded from the immutable running workflow revision, so
widget-profile and signing repairs apply even when the product tag is older.
It refuses to overwrite an existing GitHub Release. The tag is not moved.
The `release-signing` environment replaced the failing `release` environment
on 2026-10-07; keep the original intact until recovery is verified.

Everything below this section is the **manual fallback** for cutting a
release locally when CI signing is unavailable or a release must be
rebuilt by hand. The scripts it uses (`release-archive.sh`,
`release-dmg.sh`, `release-appcast.sh`) are the same ones the workflows
call; pass `--ring stable|nightly`, `--version`, and `--build-number`.

### One-time setup for automated releases

For Microsoft sign-in, store the public Entra application ID in the repository
secret `BREV_MICROSOFT_OAUTH_CLIENT_ID` on `henrikogaard/brev`. Both stable
and nightly workflows pass it to the archive step. `release-archive.sh` forwards it
as an Xcode build setting so an earlier generated project cannot retain a stale
ID. No Microsoft client secret is needed.

Use the same ID for the Devin repository-scoped secret
`secret:repo:henrikogaard/brev:BREV_MICROSOFT_OAUTH_CLIENT_ID`. Export
`BREV_MICROSOFT_OAUTH_CLIENT_ID` before direct `tuist generate` invocations for
either platform, and pass `BREV_MICROSOFT_OAUTH_CLIENT_ID="$BREV_MICROSOFT_OAUTH_CLIENT_ID"`
explicitly to `xcodebuild`. The local Tuist generation check produced an empty
setting despite the exported environment value; do not rely on generation alone.
Local test builds read it from the ignored `.env.local` and forward the build
setting through `script/build_and_run.sh`; see `.env.example` for the Entra registration
settings. Verify `BREVMicrosoftOAuthClientID` in the built app's Info.plist and
the enabled Sign in with Microsoft 365 button in Add Account. A missing ID disables sign-in;
an organization requiring admin consent may show an approval screen at sign-in.

Developer portal (once):

1. Create an App ID `eu.brevmail.brev.nightly` with the same capabilities
   as `eu.brevmail.brev`, including the iCloud key-value storage
   capability.
2. Create a Developer ID provisioning profile named
   `Brev Nightly Developer ID Distribution` for that App ID and download
   it (the stable profile `Brev Developer ID Distribution` already exists
   per the manual flow below).
3. For the widget extension (ADR-0083), enable App Groups with
   `group.eu.brevmail.brev` on both app App IDs, create App IDs
   `eu.brevmail.brev.macos.widgets` and
   `eu.brevmail.brev.nightly.macos.widgets` with the same group, then
   regenerate the app profiles and create Developer ID profiles named
   `Brev Stable Widgets Developer ID CI Distribution` and
   `Brev Nightly Widgets Developer ID CI Distribution`.
4. Generate a Sparkle EdDSA keypair once on the release machine with
   `Tuist/.build/artifacts/sparkle/Sparkle/bin/generate_keys`; export the
   private key with `generate_keys -x` (base64 private-key export) and
   keep the printed public key.

GitHub (once):

```bash
# Secrets (release-signing environment scope is enforced by the workflows)
gh secret set --env release-signing BREV_DEVELOPER_ID_P12_BASE64 \
  --body "$(base64 -i dev-id-cert.p12 | tr -d '\n')"
gh secret set --env release-signing BREV_DEVELOPER_ID_P12_PASSWORD --body "<p12 password>"
gh secret set --env release-signing BREV_MACOS_PROFILE_STABLE_BASE64 \
  --body "$(base64 -i 'Brev Developer ID Distribution.mobileprovision' | tr -d '\n')"
gh secret set --env release-signing BREV_MACOS_PROFILE_NIGHTLY_BASE64 \
  --body "$(base64 -i 'Brev Nightly Developer ID Distribution.mobileprovision' | tr -d '\n')"
gh secret set --env release-signing BREV_MACOS_WIDGET_PROFILE_STABLE_BASE64 \
  --body "$(base64 -i 'Brev Stable Widgets Developer ID CI Distribution.provisionprofile' | tr -d '\n')"
gh secret set --env release-signing BREV_MACOS_WIDGET_PROFILE_NIGHTLY_BASE64 \
  --body "$(base64 -i 'Brev Nightly Widgets Developer ID CI Distribution.provisionprofile' | tr -d '\n')"
gh secret set --env release-signing BREV_ASC_KEY_ID --body "<App Store Connect key id>"
gh secret set --env release-signing BREV_ASC_ISSUER_ID --body "<issuer id>"
gh secret set --env release-signing BREV_ASC_KEY_P8_BASE64 \
  --body "$(base64 -i AuthKey.p8 | tr -d '\n')"
gh secret set --env release-signing BREV_SPARKLE_PRIVATE_ED_KEY --body "<generate_keys -x output>"

# Public key is a variable, not a secret — it ships inside the app bundle.
gh variable set --env release-signing BREV_SPARKLE_PUBLIC_ED_KEY --body "<44-char base64 key>"
```

Then create the `release-signing` environment (repo Settings → Environments →
New environment → `release-signing`) so secrets resolve only for the two release
workflows. Operator notes:

- Configure the environment with required reviewers and/or deployment
  branch rules restricted to `main` and `v*` tags, so a stray tag push
  from a fork clone cannot spend the secrets.
- The Stable job refuses tags whose commit is not reachable from
  `origin/main` or whose Build workflow run has not passed, so a bad tag
  fails fast before any signing material is touched.

Cutting a stable release is then: update `CHANGELOG.md` with a
`## [X.Y.Z]` section (the tag workflow fails loudly without it), tag
`vX.Y.Z`, push — the workflow does the rest.

## Release Inputs

- Apple Developer Program membership for Henrik's team.
- Developer ID Application certificate:
  `Developer ID Application: Henrik O. Gaard (<TEAM_ID>)`.
- App Store Connect API key with notarization permission.
- Sparkle 2 tooling available on the release machine, including
  `generate_appcast`.
- Sparkle 2 EdDSA public key exported to
  `BREV_SPARKLE_PUBLIC_ED_KEY` for the release archive build.
- Sparkle 2 EdDSA private key stored on the release machine only.
- A clean checkout of the release commit.
- Final `CHANGELOG.md` entry under the release version.
- Updated `PRIVACY.md` and `docs/design/privacy-and-security.md` network-calls ledger.
- Passing desktop smoke checklist in `docs/qa/desktop-smoke.md`.

## Local Secrets

Keep these out of Git and out of CI logs:

- Apple signing certificates and private keys.
- `BREV_MACOS_PROVISIONING_PROFILE_SPECIFIER` for the macOS Developer ID
  provisioning profile used by the release app. The profile itself is
  installed on the release machine, not committed.
- App Store Connect API key ID, issuer ID, and `.p8` private key
  (`BREV_ASC_KEY_ID`, `BREV_ASC_ISSUER_ID`, `BREV_ASC_KEY_PATH`).
- Sparkle EdDSA private key.
- Any release server credentials for `updates.brevmail.eu`.

The Sparkle public EdDSA key is intentionally not secret. It may be
passed as `BREV_SPARKLE_PUBLIC_ED_KEY` during release builds and is
embedded in the app bundle. The private EdDSA key never leaves the
release machine.

Use local environment files or Keychain-backed tooling. Do not store
release secrets in `.env.example`, workflow YAML, shell history, or
checked-in scripts.

## Version Preparation

1. Choose the release version using ADR-0009 semantic versioning.
2. Move relevant `CHANGELOG.md` entries from `Unreleased` to the new
   version section.
3. Set `BREV_BUILD_NUMBER` in the release machine's `.env.local` to a positive
   integer greater than every previously built or shipped app. The archive
   script requires this explicit value and passes it as `CFBundleVersion` so it
   cannot silently fall back to the repository's development default.
4. Confirm the app marketing version and explicit release build number match
   the chosen release.
5. Confirm `PRIVACY.md` lists every external network call.
6. Confirm `docs/qa/desktop-smoke.md` passes in mock mode and live
   mode.
7. Commit the release-prep changes with a conventional commit, for
   example `chore(release): prepare 1.0.0-beta.1`.

## Verification Gate

Run from repo root:

```bash
scripts/beta-readiness.sh
scripts/desktop-smoke-mock.sh
scripts/privacy-audit.sh
scripts/release-preflight.sh
./script/build_and_run.sh --preflight --live
```

Expected:

- All commands exit `0`.
- `scripts/beta-readiness.sh` is the discoverable local beta gate. Use
  `scripts/beta-readiness.sh --full` for workspace preparation plus
  mock smoke, and `scripts/beta-readiness.sh --release-machine` after
  release artifacts exist on the signing/notarization machine.
- `scripts/release-preflight.sh` may report signing, notarization, or
  Sparkle warnings on non-release machines. On Henrik's release
  machine, run it with `--strict` before archiving.
- Live preflight reports `preflight: live OAuth configuration ready`.

For the final macOS beta packaging evidence pass on Henrik's release
machine, use the bundled closeout collector:

```bash
scripts/release-machine-closeout.sh --app-path /Applications/Brev.app
```

It writes command transcripts and a GitHub-ready summary under
`docs/qa/results/release-machine-$(date +%F)/`, including issue update
snippets for #96, #97, #98, #99, and the umbrella #6. Review logs for
secrets before posting them, and leave project cards in `In review`
until maintainer QA accepts the release artifact.

## iOS TestFlight

The App Store Connect record is **Brev Mail** (`6789346666`) with bundle
identifier `eu.brevmail.brev.ios`. Internal builds use Apple team
`45AD7E7G5G`; confirm that team is signed in under Xcode Accounts before
archiving.

### One command

`scripts/release-ios-beta.sh` runs every step below on the release Mac mini
(`macmini-agent`) and uploads the result. Each release is an explicit request
from Henrik. That request authorizes one run. Confirm the notes with him first.

```bash
ssh macmini-agent 'cd ~/Dev/Repos/.worktrees/brev/release && \
  scripts/release-ios-beta.sh --notes "What to test"'
```

The script refuses a checkout with local changes, moves it to `origin/main`
(detached), runs the gates, archives with the next build number, checks the
archive, uploads it, waits for App Store Connect to process it and sets the
"What to Test" notes. It ends with a `Done` line. An upload does not mean
testers have the build: processing takes 5 to 20 minutes, and an external
group waits for Beta App Review.

Options:

- `--dry-run` runs the gates, archives, signs and exports to a local `.ipa`.
  It uploads nothing and leaves the build counter alone. Use it to prove a
  machine is set up.
- `--internal-only` uploads with `testFlightInternalTestingOnly`. Without it
  the build uses the external export policy and the script first runs the
  Release-only demo mailbox guard, so the same build can later go to
  `Public Beta`.
- `--current-checkout` builds the checked-out commit instead of `origin/main`.

Settings and state live outside the repository in `~/.brev-ios-release`
(mode `700`):

- `release.env`:

  ```bash
  ASC_KEY_ID=XXXXXXXXXX
  ASC_ISSUER_ID=00000000-0000-0000-0000-000000000000
  ASC_KEY_PATH=~/.catchlog-release/AuthKey.p8
  # Leave these two out on a Mac that signs with the login keychain.
  SIGNING_KEYCHAIN=~/Library/Keychains/catchlog-release.keychain-db
  SIGNING_KEYCHAIN_PASSWORD_FILE=~/.catchlog-release/keychain-password
  # Optional: add each external-capable build to this group and submit it
  # for Beta App Review.
  TESTFLIGHT_EXTERNAL_GROUP=
  # The iOS provider settings from .env.example.
  BREV_GOOGLE_OAUTH_IOS_CLIENT_ID=
  BREV_MICROSOFT_OAUTH_CLIENT_ID=
  BREV_GOOGLE_API_KEY=
  BREV_GOOGLE_APP_ID=
  ```

  The App Store Connect key and the signing keychain are the ones the
  Catchlog beta pipeline already keeps on that machine. `release.env` points
  at them; it does not copy them. The Google callback scheme and redirect URI
  are derived from the client ID unless `release.env` sets them.
- `build-number`: the last build number used. Every real run takes the next
  one, starting at 100. A manual upload after that needs a higher number.
- `last-release.json`: version, build number and commit of the last upload.
- `release.lock`: keeps two releases from building at once.

The machine also needs Xcode with an iOS simulator runtime, `mise` (for the
pinned Tuist) and Node 22 for `scripts/testflight-distribute.mjs`.

There is no GitHub Actions button for this. Brev is a public repository, and a
self-hosted runner on the release machine would let a pull request from a fork
run code next to the signing keys.

If the follow-up fails after the upload, do not rerun the release: the build
is already in App Store Connect. Check its processing state there and set the
notes by hand.

### By hand

The steps the script runs, for a machine without `~/.brev-ios-release` or for
debugging one of them.

Run the focused configuration gates and generate the workspace:

```bash
scripts/test-apple-team-config.sh
scripts/test-ios-privacy-manifest.sh
scripts/test-testflight-export-options.sh
mise exec -- tuist generate
```

Before archiving an iOS build, run the Release mailbox regressions.
They constrain the simulator's main-thread stack to the phone's 1 MiB budget
at launch and when opening the reader across a simulated hinge in both
orientations. Debug builds and the normal simulator stack missed the launch
crash in internal builds 5 and 6. After TestFlight processing, check a cold
launch on a physical phone and fold and unfold on a Duo.

```bash
destination="$(scripts/ios-simulator-destination.sh)"
(cd packages/BrevMail && xcodebuild -scheme BrevMail \
  -configuration Release ENABLE_TESTABILITY=YES \
  -destination "$destination" -skipMacroValidation \
  -parallel-testing-enabled NO \
  -only-testing:BrevMailTests/BrevMailRootLaunchTests test)
```

Create the signed archive with automatic provisioning:

Record the source commit and confirm the latest version/build in App Store
Connect first. Pass explicit `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION`
overrides; the repository's fallback values are not a release counter.
Supply the existing iOS provider settings through a private `-xcconfig` file:
`BREV_GOOGLE_OAUTH_IOS_CLIENT_ID`, `BREV_GOOGLE_OAUTH_IOS_CALLBACK_SCHEME`,
`BREV_GOOGLE_OAUTH_IOS_REDIRECT_URI`, and `BREV_MICROSOFT_OAUTH_CLIENT_ID`, plus
the Google Drive API key/app ID when configured. Exporting these before Tuist
generation alone does not prove they reach the archive. Use the iOS Google
client registered for `eu.brevmail.brev.ios`; do not include the macOS client
secret. Verify configured presence and callback consistency in the archived
app's Info.plist without printing credentials.

```bash
mkdir -p build/testflight
xcodebuild archive \
  -workspace Brev.xcworkspace \
  -scheme BrevIOS \
  -configuration Release \
  -destination 'generic/platform=iOS' \
  -archivePath build/testflight/BrevIOS.xcarchive \
  -allowProvisioningUpdates
```

Before upload, confirm the archive version/build, bundle identifier, and
bundled app privacy manifest:

```bash
plutil -p build/testflight/BrevIOS.xcarchive/Info.plist
test -f \
  build/testflight/BrevIOS.xcarchive/Products/Applications/BrevIOS.app/PrivacyInfo.xcprivacy
codesign --verify --deep --strict \
  build/testflight/BrevIOS.xcarchive/Products/Applications/BrevIOS.app
```

Upload the archive to App Store Connect:

```bash
xcodebuild -exportArchive \
  -archivePath build/testflight/BrevIOS.xcarchive \
  -exportPath build/testflight/upload \
  -exportOptionsPlist scripts/export-options-testflight-internal.plist \
  -allowProvisioningUpdates

```

The internal export options preserve the repository version/build and set
`testFlightInternalTestingOnly=true`. Builds uploaded with that flag cannot
later be used for external TestFlight or App Store distribution.

For an external beta release candidate, first prove the Release-only demo
mailbox guard and use the external export policy:

```bash
swift test -c release --package-path packages/BrevMail \
  --filter AppSessionFactoryTests.releaseBuildIgnoresInjectedDemoRequest

xcodebuild -exportArchive \
  -archivePath build/testflight/BrevIOS.xcarchive \
  -exportPath build/testflight/external-upload \
  -exportOptionsPlist scripts/export-options-testflight-external.plist \
  -allowProvisioningUpdates
```

The external `Public Beta` group has a public link configured for anyone at
<https://testflight.apple.com/join/zY1HCUcx>. TestFlight does not accept new
testers while the group has no approved build. Add only a Release archive that
passes the guard above, then complete Beta App Review before announcing that
the link is operational.

After upload, wait for App Store Connect processing and resolve encryption
compliance when prompted. Keep internal-only exports in an internal testing
group; add external release candidates to `Public Beta` for Beta App Review.
Missing third-party dSYMs do not necessarily block an internal upload, but
treat them as a release-quality issue before public submission.

## Local Test vs Daily-Driver Builds

The default desktop workflow is always a dated, isolated test app:

```bash
script/build_and_run.sh --install-run --mock
# /Applications/Brev Test (YYYY-MM-DD).app
```

`--live`, `--verify`, logging, telemetry, and debugger modes retain the same
test identity unless the explicit release gate below is present. Test builds
use a date-isolated bundle identifier such as
`eu.brevmail.brev.test.d20260826`, may use mock mail or smoke
accounts, and never replace or stop `/Applications/Brev.app`. Mock mode is
passed only to the launched test process; it is never published globally with
`launchctl`, so a later Finder launch of Brev cannot inherit placeholder mail.

Replacing the daily-driver app requires Henrik's explicit approval and this
exact release-main gate:

```bash
script/build_and_run.sh --install-run --release-main --live
```

The script fetches `origin/main` and refuses the operation unless the checkout
is clean and exactly at current `origin/main` (a `main` branch or detached
checkout is accepted). Release-main mode rejects `--mock`, uses the production
bundle identity `eu.brevmail.brev`, and is the only local path allowed to
produce or replace `/Applications/Brev.app`.

## Archive Build

Use the dedicated script, which validates environment variables before
running Tuist:

```bash
# Set required env vars in .env.local first (see Local Secrets above),
# including BREV_MACOS_PROVISIONING_PROFILE_SPECIFIER.
scripts/release-archive.sh
```

This produces `build/release/BrevMail.xcarchive`. Use `--dry-run` to
verify env vars without starting a build. The script enables hardened runtime
for the Developer ID archive, which is required by Apple's notarization
service.

Default Debug builds use `Resources/BrevMacOS.entitlements`. Release builds
use `Resources/BrevMacOSRelease.entitlements` for distribution-backed
capabilities such as opt-in iCloud preference sync. Neither file requests mail
remote-push capability under ADR-0037.

After a real archive, verify that the signed app does not embed a retired APNS
entitlement:

```bash
codesign -d --entitlements :- \
  build/release/BrevMail.xcarchive/Products/Applications/Brev.app
```

Expected: no `aps-environment` or `com.apple.developer.aps-environment` key.

## DMG Creation and Notarization

```bash
scripts/release-dmg.sh
```

This exports the archive with the explicit Developer ID provisioning profile,
creates and signs the DMG, submits it for notarization, staples the ticket,
verifies Gatekeeper, and writes a SHA-256 checksum. Use `--skip-notarize` on
non-release machines to package without Developer ID signing.

Both the styled `create-dmg` path and the `hdiutil` fallback package a clean
staging directory: only the app and an `Applications` shortcut pointing to
`/Applications`. Xcode export logs/plists stay outside the image.
Artifact verification mounts the image read-only and rejects missing or
incorrect shortcuts and unexpected visible files before publication.

Output:
- `build/release/BrevMail.dmg`
- `build/release/BrevMail.dmg.sha256`

Verify the release artifact bundle before publication:

```bash
scripts/release-artifact-verify.sh
```

## Installed-Build Smoke

After DMG creation, test on a clean macOS user account:

```bash
scripts/release-smoke.sh --installed
```

This runs the automated installed-app verification gate
(`scripts/release-installed-verify.sh`) and then prints the remaining
manual checklist. Follow each step, then record results in
`docs/smoke-checklist-results-$(date +%Y-%m-%d)-installed.md`.

## Sparkle Appcast

Sparkle is the direct-download update path described in ADR-0009.
The macOS app links Sparkle only in the direct-download target and
uses Settings -> Updates for cadence, beta channel opt-in, and manual
checks. Development builds keep `BREV_SPARKLE_PUBLIC_ED_KEY` set to a
placeholder, which disables runtime update checks until the release
machine injects the real public key.

1. Confirm the release build has the real public key:
   ```bash
   BREV_SPARKLE_PUBLIC_ED_KEY="$SPARKLE_PUBLIC_ED_KEY" \
     scripts/release-preflight.sh --strict
   ```
2. Generate release notes HTML from `CHANGELOG.md`.
3. Sign the DMG and generate the appcast with Sparkle's EdDSA key:
   ```bash
   generate_appcast \
     --ed-key-file "$SPARKLE_PRIVATE_KEY_PATH" \
     "$PWD/build/release"
   ```
4. Upload the DMG, release notes, and generated appcast to
   `updates.brevmail.eu`.
5. Validate the appcast URL from a clean installed copy with
   Settings -> Updates -> Check for Updates.

Never commit the Sparkle private key. Only the public key belongs in
the app bundle. Publish stable releases to
`https://updates.brevmail.eu/appcast.xml`; publish beta releases to
`https://updates.brevmail.eu/appcast-beta.xml` only after opting the
build/release notes into the beta channel.

### Local Test Appcast QA

Use a throwaway Sparkle EdDSA key when validating the updater before a
real release. The app only accepts `BREV_LOCAL_APPCAST_URL` values that
point at loopback hosts (`localhost`, `127.0.0.0/8`, or `::1`), so this
cannot redirect production users to an arbitrary external feed.

1. Generate a temporary EdDSA keypair:
   ```bash
   cat >/tmp/brev-sparkle-keys.swift <<'SWIFT'
   import CryptoKit
   import Foundation

   let privateKey = Curve25519.Signing.PrivateKey()
   print(Data(privateKey.rawRepresentation).base64EncodedString())
   print(Data(privateKey.publicKey.rawRepresentation).base64EncodedString())
   SWIFT

   swift /tmp/brev-sparkle-keys.swift >/tmp/brev-sparkle-keys.txt
   export SPARKLE_PRIVATE_KEY="$(sed -n '1p' /tmp/brev-sparkle-keys.txt)"
   export SPARKLE_PUBLIC_KEY="$(sed -n '2p' /tmp/brev-sparkle-keys.txt)"
   printf '%s' "$SPARKLE_PRIVATE_KEY" >/tmp/brev-sparkle-private.key
   ```
2. Build or copy a debug app, inject the temporary public key into the
   app under test, and create a separate higher-version update archive:
   ```bash
   rm -rf /tmp/brev-sparkle-qa
   mkdir -p /tmp/brev-sparkle-qa/feed

   ditto .codex/build/macos/DerivedData/Build/Products/Debug/Brev.app \
     /tmp/brev-sparkle-qa/current/Brev.app
   /usr/libexec/PlistBuddy -c "Set :SUPublicEDKey $SPARKLE_PUBLIC_KEY" \
     /tmp/brev-sparkle-qa/current/Brev.app/Contents/Info.plist
   /usr/libexec/PlistBuddy -c "Add :BRLocalAppcastURL string http://127.0.0.1:8765/appcast.xml" \
     /tmp/brev-sparkle-qa/current/Brev.app/Contents/Info.plist
   codesign --force --deep --sign - /tmp/brev-sparkle-qa/current/Brev.app

   ditto /tmp/brev-sparkle-qa/current/Brev.app \
     /tmp/brev-sparkle-qa/update/Brev.app
   /usr/libexec/PlistBuddy -c "Set :CFBundleVersion 99945" \
     /tmp/brev-sparkle-qa/update/Brev.app/Contents/Info.plist
   /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString 0.45-local" \
     /tmp/brev-sparkle-qa/update/Brev.app/Contents/Info.plist
   codesign --force --deep --sign - /tmp/brev-sparkle-qa/update/Brev.app

   ditto -c -k --keepParent /tmp/brev-sparkle-qa/update/Brev.app \
     /tmp/brev-sparkle-qa/feed/Brev-0.45-local.zip
   ```
3. Generate the signed appcast and serve it locally:
   ```bash
   Tuist/.build/artifacts/sparkle/Sparkle/bin/generate_appcast \
     --ed-key-file /tmp/brev-sparkle-private.key \
     --download-url-prefix "http://127.0.0.1:8765/" \
     /tmp/brev-sparkle-qa/feed

   python3 -m http.server 8765 --directory /tmp/brev-sparkle-qa/feed
   ```
4. In another terminal, launch the lower-version app built with the
   same temporary public key and local appcast URL:
   ```bash
   open -F -n /tmp/brev-sparkle-qa/current/Brev.app
   ```
5. Open Brev -> Check for Updates... or Settings -> Updates -> Check
   for Updates. The manual check should contact the local appcast and
   offer the synthetic update. If you need to launch the app executable
   directly instead of using `open`, `BREV_LOCAL_APPCAST_URL` may be
   supplied as an environment variable instead of injecting
   `BRLocalAppcastURL` into `Info.plist`. Record the result in the
   issue or release QA notes.

## Clean-Machine Install Test

Run on a clean macOS user account or clean VM:

- [ ] Download the notarized DMG.
- [ ] Mount the DMG.
- [ ] Drag Brev into Applications.
- [ ] Launch without Gatekeeper warnings.
- [ ] Run through the mock smoke checklist if a mock build was shipped.
- [ ] Run through the live OAuth and mailbox smoke checklist.
- [ ] Quit and relaunch to verify session restore.
- [ ] Sign out and verify the app returns to login.

## GitHub Release

1. Tag the release commit:
   ```bash
   git tag -a "v<version>" -m "Brev <version>"
   git push origin "v<version>"
   ```
2. Create a GitHub Release with:
   - notarized DMG
   - SHA-256 checksum
   - release notes rendered from `CHANGELOG.md`
   - known issues from the smoke checklist
   Use `docs/releases/macos-beta-github-release-draft.md` as the
   starting release body, and replace every `<...>` placeholder with
   release-machine evidence before publishing. After the DMG exists,
   generate the filled release body with:
   ```bash
   scripts/release-draft-fill.sh --version "<version>" \
     --dmg-path build/release/BrevMail.dmg
   ```
   The fill step reads the artifact's `.sha256` file and verifies that the
   generated body contains both the exact digest and the versioned
   `Brev-<version>.dmg` asset name. Re-run the verifier with the artifact
   cross-check before publishing:
   ```bash
   scripts/release-draft-verify.sh \
     --draft build/release/github-release-<version>.md \
     --dmg-path build/release/BrevMail.dmg \
     --version "<version>"
   ```
3. Mark prereleases as prerelease until the daily-driver gate is met.

## Release-machine Evidence Runner

To collect all release-machine closure evidence in one pass (archive,
DMG, artifact verification, installed-app verification, release-draft
gate), run:

```bash
scripts/release-machine-closeout.sh --app-path /Applications/Brev.app
```

This writes per-step logs and a summary under
`docs/qa/results/release-machine-<date>/`.

## Rollback

Direct-download rollback is manual because Brev has no telemetry-based
rollout controls. Feeds live on the `gh-pages` branch, so rollback is a
git edit plus push:

1. Check out `gh-pages`, remove the bad `<item>` from `appcast.xml` (or
   `appcast-nightly.xml`), commit, and push. For a Nightly, deleting the
   `nightly` release's assets also pulls the download.
2. Re-publish the previous known-good appcast entry if the bad item was
   the newest.
3. Update the GitHub Release notes to mark the broken build as pulled.
4. If the public key is compromised, rotate the Sparkle EdDSA keypair,
   ship a manually downloaded recovery DMG signed with Developer ID,
   and document the required reinstall path in release notes.
5. Open a public issue describing the failure and the fixed version.
6. Ship a patch release as soon as the root cause is fixed and verified.

For App Store builds, use App Store Connect phased-release controls if
available. If a submitted build is already live and harmful, submit a
fixed patch build and document the workaround in the release notes.

## Future Automation

Done under ADR-0080: `release.yml` and `nightly.yml` automate signing,
notarization, DMG packaging, GitHub Releases, and appcast publication
through `release-archive.sh`, `release-dmg.sh`, and
`release-appcast.sh`. What remains intentionally manual:

- Rotating the Developer ID certificate, provisioning profiles, and
  Sparkle keypair, then updating the GitHub secrets.
- Cutting the `CHANGELOG.md` section and pushing the `vX.Y.Z` tag.
- The installed-build smoke pass before announcing a Stable release.
