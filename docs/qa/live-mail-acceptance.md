# Live mail acceptance

How to prove that everyday mail works on real servers: which accounts are
needed, which commands to run, what each result means and how to clean up. The
command-line runs come first. Only the last sitting needs the app.

**Status: not run.** The scripts are checked with compile runs and synthetic
data only. No result below comes from a live account.

## Before a run

Get one approval from the maintainer that covers the accounts, the recipients,
the number of messages, what may be deleted and the Mac for the app sitting.
Forged headers (E2, E3 and E4-FORGED) need approval **for each run**. Never use
a personal or daily account.

| Account | What it must be | Used for |
| --- | --- | --- |
| A | Disposable Gmail account, connected through the Gmail API | Gmail smoke, sign-in cases in both directions |
| B | Disposable IMAP/SMTP mailbox on a domain that publishes DMARC, on a public host name | IMAP smoke, delivery, sign-in cases in both directions |
| E4 sender | An SMTP login on a domain without DMARC, or whose mail fails it | E4 and E4-FORGED |
| JMAP | Disposable JMAP account with an API token | JMAP smoke |

A and B mail only each other and themselves. A message Gmail sends to itself
carries the Sent label, so it can never prove a sign-in notice.

Put the credentials in one file outside the repository and set its mode to 600.
Fill it from 1Password. Never paste a value into a chat, a command or a log.

```sh
BREV_LIVE_GMAIL_CLIENT_ID=        # A. Also BREV_LIVE_GMAIL_CLIENT_SECRET if the client has one
BREV_LIVE_MAIL_EMAIL=             # B
BREV_LIVE_MAIL_PASSWORD=
BREV_LIVE_MAIL_AUTH=appPassword   # or password
BREV_LIVE_IMAP_HOST=
BREV_LIVE_SMTP_HOST=
BREV_LIVE_SMOKE_SEND_TO=          # B's own address
BREV_LIVE_E4_EMAIL=               # E4 sender
BREV_LIVE_E4_PASSWORD=
BREV_LIVE_E4_SMTP_HOST=
BREV_LIVE_JMAP_EMAIL=
BREV_LIVE_JMAP_TOKEN=
BREV_LIVE_JMAP_SESSION_URL=
```

`--help` on each script lists the optional settings, such as ports. A loaded file
is the only source: the scripts ignore `.env.local` once a `BREV_LIVE_*` variable
is set.

## Order of work

Set the two paths and load the file once. Every script exits 2 when credentials
are set without `--require-live`.

```sh
ENV_FILE=/path/outside/the/repo/brev-live.env
TOKEN_FILE=/path/outside/the/repo/brev-live-gmail.env
set -a; source "$ENV_FILE"; set +a
```

1. Check that everything builds. This makes no network calls.

   ```sh
   scripts/gmail-live-smoke.sh --compile-only
   scripts/imap-smtp-live-smoke.sh --compile-only
   scripts/jmap-live-smoke.sh --compile-only
   scripts/sign-in-live-evidence.sh --compile-only
   ```

2. Sign in to A once. This opens the Google consent page in a browser.

   ```sh
   scripts/gmail-live-smoke.sh --sign-in --token-file "$TOKEN_FILE"
   ```

3. Connect to B without sending or changing anything. Add `--provider <name>`
   when B is one of the listed providers.

   ```sh
   scripts/imap-smtp-live-smoke.sh --require-live --validate-smtp-setup
   ```

4. Run the IMAP proofs, then the Gmail and JMAP smokes.

   ```sh
   scripts/imap-smtp-live-smoke.sh --require-live --daily-driver
   scripts/imap-smtp-live-smoke.sh --require-live --exercise-idle-event
   scripts/gmail-live-smoke.sh --require-live --require-settings --token-file "$TOKEN_FILE"
   scripts/jmap-live-smoke.sh --require-live
   ```

   To send from B to another mailbox, set `BREV_LIVE_SMOKE_SEND_TO` to it and
   describe it with `BREV_LIVE_RECIPIENT_*`, so the run can count what arrived.

5. Run the sign-in cases. Leave out `--allow-forged-headers` unless this run is
   approved for it. The forged cases are then skipped and the exit code is 3.

   ```sh
   scripts/sign-in-live-evidence.sh --require-live --allow-forged-headers --token-file "$TOKEN_FILE"
   ```

6. Do the app sitting for the rows marked "By hand" below. Use the dated test
   app from `script/build_and_run.sh`, never `/Applications/Brev.app`.

7. Clean up, check the evidence and write it down, as described below.

Messages sent: at most 6 delivered by the IMAP run, 1 by the Gmail run, 2 by the
JMAP run and 12 by the sign-in run.

## Sign-in cases

`sign-in-live-evidence.sh` sends each message in both directions, reads Brev's
own assessment and prints one line per case. On IMAP it also checks that a
notice appears for E1 and E3 and for nothing else. Gmail API accounts do not
offer notices yet, so there the line says `notice=off`.

| Case | Message | Expected |
| --- | --- | --- |
| E1 | Genuine mail from a domain that publishes DMARC, with an aligned From address | Pass |
| E2 | The sender adds an `Authentication-Results` pass that names the receiving server (`mx.google.com` for Gmail) | Unavailable. Record whether the server removed the forged header |
| E3 | The sender adds a forged pass that names another server | Decided by the receiving server's own top header only, so pass |
| E4 | Mail from a domain without DMARC, or that fails it | Unavailable |
| E4-FORGED | E4 with a forged pass for the receiving server | Unavailable |
| E5 | A message that arrives while Brev is disconnected. On Gmail the saved history position is also expired, which forces a full listing | Not a fresh delivery, so no assessment |
| SPAM, TRASH | The E1 message after it was moved to Spam and to Trash | Not assessed |

- `MATCH`: the case behaved as expected.
- `MISMATCH`: it did not. For any case but E1 and E3, Brev trusted a message it
  must not trust. Stop and report it.
- `REVIEW`: the run did not settle the case. Usually the server removed the
  forged header, the message was filed as Spam, or another check refused it
  first. Write down what happened and decide by hand.

Native Gmail sign-in notices stay off until every case matches on `gmail-api`.
See [Sign-In Code & Link Detection](../design/privacy-and-security.md#sign-in-code--link-detection).

## Stop rules

Stop the whole run, leave the accounts as they are and ask the maintainer when:

- a message reaches an address outside the approved list
- a recipient gets two copies of one message
- a sign-in case prints `MISMATCH`, other than E1 or E3
- cleanup fails, or a script refuses an object it cannot prove it created
- a secret, an address, a code or message text appears in the output
- a provider limits or locks an account

Never clean up with Empty Trash, by deleting a folder by name or by searching
for a sender. Do not rerun a failed send until you have counted the copies.

## Cleanup

1. Each run removes what it created, using the IDs or UIDs it captured. IMAP
   and JMAP messages are deleted. Gmail messages stay in Trash, where Google
   deletes them after 30 days.
2. A failed run can leave items behind. Find them by the run tag printed on the
   first line and delete those exact items by hand. The E4 sender's Sent copies
   always need this.
3. Revoke Brev's access to A in the Google Account, and the app password for B
   and the token for the JMAP account at their providers.
4. Delete the credential file and the token file.
5. After the app sitting, remove the test accounts in the test app. Then remove
   the test app's Keychain items and container. Check the bundle identifier
   first, so the daily app is not touched.

## Evidence

Check the output before it leaves the Mac. Screenshots are not scanned, so look
at each one.

```sh
scripts/check-live-evidence-redaction.sh --env-file "$ENV_FILE" --env-file "$TOKEN_FILE" <file or folder>
```

Write one file per run, `docs/qa/results/live-mail-<date>.md`, with the commit,
build, OS, provider (not the address), scenario, expected and observed result,
known limits and cleanup counts. Then update the table below and report bugs as
issues in this repository. A step that did not run is "not run", never a pass.

## Coverage

Use pass, fail, not supported or not run, with a link to the evidence file.
Microsoft Graph has no live script and is not in this table. It is not run.

| Scenario | How | Gmail API | IMAP/SMTP | JMAP |
| --- | --- | --- | --- | --- |
| Add an account and connect | Scripts | not run | not run | not run |
| Restore an account after a disconnect | IMAP script. Others by hand | not run | not run | not run |
| Wrong, expired or revoked credentials, sign in again | By hand | not run | not run | not run |
| Remove one account and keep the others intact | By hand | not run | not run | not run |
| Folders, or labels with nesting | Scripts | not run | not run | not run |
| List the Inbox | Scripts | not run | not run | not run |
| Load older pages | By hand | not run | not run | not run |
| New mail appears without a manual refresh | IMAP `--exercise-idle-event`. Others by hand | not run | not run | not run |
| Search | IMAP script. Others by hand | not run | not run | not run |
| Relaunch and read cached mail offline | By hand | not run | not run | not run |
| Read and flag | IMAP script. Others by hand | not run | not run | not run |
| Move, Trash and delete | Scripts | not run | not run | not run |
| Junk and not junk | Gmail and sign-in scripts | not run | not run | not run |
| Offline changes sync once after reconnect | By hand | not run | not run | not run |
| Save and discard a draft | Scripts | not run | not run | not run |
| Reopen, edit and save a formatted draft | By hand | not run | not run | not run |
| New message arrives once and intact, with one Sent copy | IMAP and JMAP scripts. Gmail by hand | not run | not run | not run |
| Reply, reply all and forward | IMAP script. Others by hand | not run | not run | not run |
| Send Later delivers once | IMAP and JMAP scripts. Gmail by hand | not run | not run | not run |
| A cancelled Send Later sends nothing | IMAP script. Others by hand | not run | not run | not run |
| A send cancelled midway leaves at most one copy | IMAP script. Others by hand | not run | not run | not run |
| Undo Send | By hand | not run | not run | not run |
| Send while offline, then reconnect | By hand | not run | not run | not run |
| Send as another address | By hand | not run | not run | not run |
| Download and open an attachment | IMAP script downloads. Others by hand | not run | not run | not run |
| Remote images stay blocked until allowed | By hand | not run | not run | not run |
| Server rules | Gmail script. Others by hand | not run | not run | not run |
| Quit or crash while sending, then relaunch | By hand | not run | not run | not run |
| Sign-in cases E1 to E5, Spam and Trash | Sign-in script | not run | not run | not run |
