# Google integration configuration

Brev uses one Google Cloud project with platform-specific native OAuth clients.
Enable Gmail, Google Calendar, People, Google Tasks, Google Drive, and Google
Picker APIs in that project. API enablement, consent declarations, account
consent, and live feature verification are separate steps.

## Feature scopes

Keep existing mail scopes. Declare these scopes under Google Auth Platform →
Data Access. Brev requests them incrementally after a feature's explicit opt-in.

- `https://www.googleapis.com/auth/calendar.readonly`
- `https://www.googleapis.com/auth/calendar.events`
- `https://www.googleapis.com/auth/contacts.readonly`
- `https://www.googleapis.com/auth/contacts`
- `https://www.googleapis.com/auth/tasks.readonly`
- `https://www.googleapis.com/auth/tasks`
- `https://www.googleapis.com/auth/drive.file`

Declaring scopes does not update existing account grants. Use the source's
Re-authorize with Google action, enable editing when needed, and Refresh
Collections before testing writes. Branding verification is separate from
sensitive/restricted data-access verification.

## Drive build values

Brev opens Google's file chooser through the sign-in page with the platform's
own OAuth client, so choosing Drive files needs no API key. Google Picker API
and Google Drive API must be enabled in the OAuth clients' Cloud project. Do not
broaden OAuth access beyond `drive.file` to repair a chooser failure.

Brev 0.3.0 and earlier show the chooser inside the app and need the two values
below. Keep the API key restricted to Google Picker API and Google Drive API
until those versions are retired.

Set these values in the ignored `.env.local`, with file permissions `600`:

```dotenv
BREV_GOOGLE_API_KEY=<restricted-picker-api-key>
BREV_GOOGLE_APP_ID=<numeric-cloud-project-number>
```

The app ID is the Cloud project number, not the project ID or OAuth client ID.
Keep the existing platform-specific OAuth values. Use `BREV_ENV_FILE` to select
the canonical checkout's ignored configuration from an isolated worktree.
`script/build_and_run.sh --print-config` reports presence only. The local build
script loads these values and overrides stale generated settings. The API key
uses a protected temporary xcconfig rather than command-line arguments.

Add the same two names as GitHub Actions secrets in the `release` environment.
Both archive workflows pass them to `scripts/release-archive.sh`. Adding secrets
alone does not update an existing binary; rebuild after the wiring is merged.
For direct iOS xcodebuild invocations, provide the key through a temporary
mode-600 xcconfig and the project number as a build-setting override. The
Info.plist entries on both platforms expand the settings the app reads.

A separate build agent such as Devin needs its own protected environment values
if it builds this feature. GitHub Actions secrets are not inherited by agent
workspaces. Do not put values in prompts, knowledge files, logs, or tracked files.

## Verification

- Run `scripts/test-build-run-env.sh` and
  `scripts/test-developer-id-release-config.sh`.
- Build the test app and check that both bundle entries match the configured
  values without printing them. Never replace the daily-driver app for QA.
- Run Google Calendar/Contacts lifecycle and CRUD checks in the PIM parity
  matrix. Exercise Tasks separately when enabled.
- For #14, verify opt-in, file/folder picker, attach as bytes/link, Workspace
  export choice, save/upload, cancel, denial/revoke, offline, and source removal
  on macOS and iOS. Use disposable fixtures and redact evidence.
- Keep #11/#14 open until their acceptance evidence and maintainer acceptance
  are recorded; #3 depends on #11.

## Gmail live smoke

`scripts/gmail-live-smoke.sh` runs the native Gmail backend against a disposable
Gmail account through the production wiring (`GmailAccountConnector.standard`
and `provision`). It sends mail, so use a dedicated test account. It covers
labels (including a nested label), send, drafts, junk, Trash, server rules
and a read of the vacation responder. `--daily-driver` adds a day of mail, from
arrival to account removal, as listed in
[live mail acceptance](live-mail-acceptance.md#coverage).

- Set `BREV_LIVE_GMAIL_CLIENT_ID` and `BREV_LIVE_GMAIL_REFRESH_TOKEN`, plus
  `BREV_LIVE_GMAIL_CLIENT_SECRET` when the OAuth client has one. Without the
  first two the script prints a skip line and exits 0; `--require-live` makes
  that exit 2. With them it refuses to run without `--require-live`.
- Get the refresh token once with
  `scripts/gmail-live-smoke.sh --sign-in --token-file <path>`. It opens the
  consent page, requests Brev's Gmail grant plus `gmail.settings.basic`, and
  writes the token to the file with mode 600 without printing it. Later runs
  read it with `--token-file <path>`. `--with-pim` also asks for the feature
  scopes above, so one sign-in covers the next test too.
- Server rules need `gmail.settings.basic`. Without it they
  print SKIP, or FAIL with `--require-settings`.
- The Inbox message must match both the Gmail ID returned by Send and the
  run's unique subject. Only that message goes through Spam, Inbox and Trash.
  It remains in Trash on success. Empty Trash, Empty Spam and label cascade
  deletion are covered only by offline tests.
- `--daily-driver` sends 5 more messages to the account itself, files 53 small
  ones over IMAP without sending them, and deletes them all for good at the end.
  A second Gmail client reads every result back. It can only delete messages
  that appeared after the run began and carry the run's unique tag.
- Cleanup uses the IDs of drafts, individual labels and filters created during
  this run. The sender filter must have a new ID matching both the creation
  response and the unique matching rule. The full Block Sender action stays
  offline because it also moves matching Inbox messages to Spam.
  A failed or ambiguous operation can leave fixtures behind. Never clear a
  mailbox or delete by name to compensate. Keep addresses, tokens and bodies
  out of QA evidence.
- `--compile-only` builds the generated runner without reading credential files
  or accessing Gmail. `scripts/test-gmail-live-smoke.sh` exercises the opt-in
  and targeting rules with synthetic data.

## Calendar, Contacts, Tasks and Drive live smoke

`scripts/google-pim-live-smoke.sh --require-live --token-file <path>` runs
Brev's sync, write and offline services and its Drive client against the same
account and with the same variables as the Gmail smoke. The steps and what they
prove are listed in [Live mail acceptance](live-mail-acceptance.md#calendar-contacts-tasks-and-drive).

- Sign in with `scripts/gmail-live-smoke.sh --sign-in --with-pim --token-file
  <path>` first. A service whose scopes are missing fails and is left out.
- Every request passes `GooglePIMSmokeScope`. A create must carry the run tag,
  an event must have no guests, and only an item whose ID Google returned to
  this run can be changed or deleted. Cleanup deletes those IDs one by one, also
  after a failed step or Ctrl-C. Then it counts what still has the run tag.
- Events are more than a year away and have no reminders.
- A run that is killed, or a create whose answer never came, can leave items
  behind. Find them by the run tag on the first line and delete those exact
  items by hand.
- `scripts/test-google-pim-live-smoke.sh` checks the opt-in and the scope with
  synthetic data. `--compile-only` builds the runner without credentials.

References: [Google Picker setup](https://developers.google.com/workspace/drive/picker/guides/web-picker),
[OAuth consent configuration](https://developers.google.com/workspace/guides/configure-oauth-consent),
[Calendar, Contacts & Tasks design](../design/calendar-contacts-tasks.md).
