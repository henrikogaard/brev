# Live mail acceptance

How to prove that everyday mail works on real servers: which accounts are
needed, which commands to run, what each result means and how to clean up. The
command-line runs come first. Only the last sitting needs the app. Account A
also serves the test of Google Calendar, Contacts, Tasks and Drive.

**Status: run on one Gmail account on 2026-12-23.** The Gmail API, Gmail over
IMAP and SMTP, and Google Calendar, Contacts, Tasks and Drive pass. See [the
results](results/live-mail-2026-12-23.md). JMAP and the sign-in cases have not been
run. An ordinary IMAP server (B) was last tested on 2026-09-26, with older code, see
[account lifecycle](account-lifecycle-2026-09-26.md).

## Before a run

Get one approval from the maintainer that covers the accounts, the recipients,
the number of messages, what may be deleted and the Mac for the app sitting.
Forged headers (E2, E3 and E4-FORGED) need approval **for each run**. Never use
a personal or daily account.

| Account | What it must be | Used for |
| --- | --- | --- |
| A | Disposable Gmail account, connected through the Gmail API | Gmail smoke, sign-in cases in both directions, Calendar, Contacts, Tasks and Drive smoke |
| B | Disposable IMAP/SMTP mailbox on a domain that publishes DMARC, on a public host name | IMAP smoke, delivery, sign-in cases in both directions |
| E4 sender | An SMTP login on a domain without DMARC, or whose mail fails it | E4 and E4-FORGED |
| JMAP | Disposable JMAP account with an API token | JMAP smoke |

For the step that moves a repeating event, make a second calendar named exactly
`Brev Smoke` in account A by hand. Brev's own access cannot create calendars.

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
   scripts/google-pim-live-smoke.sh --compile-only
   scripts/imap-smtp-live-smoke.sh --compile-only
   scripts/jmap-live-smoke.sh --compile-only
   scripts/sign-in-live-evidence.sh --compile-only
   ```

2. Sign in to A once. This opens the Google consent page in a browser. With
   `--with-pim` the same sign-in covers Calendar, Contacts, Tasks and Drive.
   Check every box on the page.

   ```sh
   scripts/gmail-live-smoke.sh --sign-in --with-pim --token-file "$TOKEN_FILE"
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
   scripts/gmail-live-smoke.sh --require-live --daily-driver --require-settings --token-file "$TOKEN_FILE"
   scripts/jmap-live-smoke.sh --require-live
   ```

   To send from B to another mailbox, set `BREV_LIVE_SMOKE_SEND_TO` to it and
   describe it with `BREV_LIVE_RECIPIENT_*`, so the run can count what arrived.

5. Run the sign-in cases. Leave out `--allow-forged-headers` unless this run is
   approved for it. The forged cases are then skipped and the exit code is 3.

   ```sh
   scripts/sign-in-live-evidence.sh --require-live --allow-forged-headers --token-file "$TOKEN_FILE"
   ```

6. Run the test of Calendar, Contacts, Tasks and Drive. It sends no mail. Allow
   15 to 30 minutes, since Google's contact feed is slow, and do not start it
   from a shell with a shorter time limit. Ctrl-C stops the steps and cleans up.

   ```sh
   scripts/google-pim-live-smoke.sh --require-live --token-file "$TOKEN_FILE"
   ```

7. Do the app sitting for the rows marked "By hand" below. Use the dated test
   app from `script/build_and_run.sh`, never `/Applications/Brev.app`.

8. Clean up, check the evidence and write it down, as described below.

Messages sent: at most 6 by the IMAP run, 6 by the Gmail run (1 without
`--daily-driver`), 2 by the JMAP run and 12 by the sign-in run.

## With one Gmail account only

Account A alone covers most of the Gmail API and IMAP/SMTP columns below: the
IMAP script can sign in to imap.gmail.com and smtp.gmail.com with the same
refresh token. Turn on "Show in IMAP" for All Mail in Gmail's label settings, or
the IMAP run stops at the start. Set `TOKEN_FILE` as above, export
`BREV_LIVE_GMAIL_CLIENT_ID`, and leave the `BREV_LIVE_MAIL_*` and `BREV_LIVE_SMOKE_SEND_TO` values of B unset.

```sh
scripts/gmail-live-smoke.sh --sign-in --with-pim --token-file "$TOKEN_FILE"
scripts/gmail-live-smoke.sh --require-live --daily-driver --require-settings --token-file "$TOKEN_FILE"
BREV_LIVE_MAIL_AUTH=oauth scripts/imap-smtp-live-smoke.sh --require-live --daily-driver --token-file "$TOKEN_FILE"
scripts/google-pim-live-smoke.sh --require-live --token-file "$TOKEN_FILE"
```

Each mail run sends at most 6 messages, all to the account itself, and prints
the count. Nothing else is sent, so the runs send at most 12.

- A failed step does not stop the steps after it, and cleanup always runs. Any
  `FAIL` makes the exit code non-zero. The IMAP run stops early only when Gmail
  refuses another connection. The exit code is then 3.
- Gmail differs from other IMAP servers, and the IMAP run expects that only on
  imap.gmail.com: mail to oneself is one message with the Inbox and Sent labels,
  removing a message from a folder only archives it, and searches lag. The run
  deletes its messages through Trash and then looks for them in All Mail.
- A pass here is evidence for Gmail over IMAP. B is still needed for a server
  with ordinary folders and a separate Sent copy.
- `FACT` lines record what Gmail does, not whether Brev is right. Copy them to
  the evidence file: what `messages.trash` does to a draft, how a draft shows an
  attached message, and whether a discarded draft stays in All Mail over IMAP.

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
   and JMAP messages are deleted, and so are those of the Gmail `--daily-driver`
   steps. The Gmail messages of the other steps and of the sign-in run stay in
   Trash, where Google deletes them after 30 days. Calendar, Contacts, Tasks and
   Drive items are deleted. Google can keep deleted events and contacts in its
   own trash for a while.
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
"Gmail script" means `gmail-live-smoke.sh --daily-driver`. The scripts test the
backend. How the app shows the result still needs the app sitting. The maintainer
accepted automated tests for the rows marked "By hand". The result file lists them.
The IMAP/SMTP column is Gmail over IMAP.

| Scenario | How | Gmail API | IMAP/SMTP | JMAP |
| --- | --- | --- | --- | --- |
| Add an account and connect | Scripts | [pass](results/live-mail-2026-12-23.md) | [pass](results/live-mail-2026-12-23.md) | not run |
| Restore an account after a disconnect | Gmail and IMAP scripts. JMAP by hand | [pass](results/live-mail-2026-12-23.md) | [pass](results/live-mail-2026-12-23.md) | not run |
| Wrong, expired or revoked credentials, sign in again | Gmail script. IMAP script for expired and revoked Google sign-ins. Others by hand | [pass](results/live-mail-2026-12-23.md) | [pass](results/live-mail-2026-12-23.md) | not run |
| Remove one account and keep the others intact | Gmail script, next to a local mock account. Others by hand | [pass](results/live-mail-2026-12-23.md) | not run | not run |
| Folders, or labels with nesting | Scripts | [pass](results/live-mail-2026-12-23.md) | [pass](results/live-mail-2026-12-23.md) | not run |
| List the Inbox | Scripts | [pass](results/live-mail-2026-12-23.md) | [pass](results/live-mail-2026-12-23.md) | not run |
| Load older pages | Gmail script. Others by hand | [pass](results/live-mail-2026-12-23.md) | not run | not run |
| New mail appears without a manual refresh | Gmail script and IMAP `--exercise-idle-event`. JMAP by hand | [pass](results/live-mail-2026-12-23.md) | [pass](results/live-mail-2026-12-23.md) | not run |
| Search | Gmail and IMAP scripts. JMAP by hand | [pass](results/live-mail-2026-12-23.md) | [pass](results/live-mail-2026-12-23.md) | not run |
| Relaunch and read cached mail offline | Gmail script. Others by hand | [pass](results/live-mail-2026-12-23.md) | not run | not run |
| Read and flag | Gmail and IMAP scripts. JMAP by hand | [pass](results/live-mail-2026-12-23.md) | [pass](results/live-mail-2026-12-23.md) | not run |
| Move, Trash and delete | Scripts | [pass](results/live-mail-2026-12-23.md) | [pass](results/live-mail-2026-12-23.md) | not run |
| Junk and not junk | Gmail and sign-in scripts | [pass](results/live-mail-2026-12-23.md) | not run | not run |
| Offline changes sync once after reconnect | Gmail script. Others by hand | [pass](results/live-mail-2026-12-23.md) | not run | not run |
| Save and discard a draft | Scripts | [pass](results/live-mail-2026-12-23.md) | [pass](results/live-mail-2026-12-23.md) | not run |
| Reopen, edit and save a formatted draft | Gmail script. Others by hand | [pass](results/live-mail-2026-12-23.md) | not run | not run |
| New message arrives once and intact, with one Sent copy | Scripts | [pass](results/live-mail-2026-12-23.md) | [pass](results/live-mail-2026-12-23.md) | not run |
| Reply, reply all and forward | Gmail and IMAP scripts. JMAP by hand | [pass](results/live-mail-2026-12-23.md) | [pass](results/live-mail-2026-12-23.md) | not run |
| Send Later delivers once | Scripts | [pass](results/live-mail-2026-12-23.md) | [pass](results/live-mail-2026-12-23.md) | not run |
| A cancelled Send Later sends nothing | Gmail and IMAP scripts. JMAP by hand | [pass](results/live-mail-2026-12-23.md) | [pass](results/live-mail-2026-12-23.md) | not run |
| A send cancelled midway leaves at most one copy | IMAP script. Others by hand | not run | [pass](results/live-mail-2026-12-23.md) | not run |
| Undo Send | By hand | [pass on 2026-12-17](https://github.com/henrikogaard/brev/issues/284#issuecomment-7811473091) | not run | not run |
| Send while offline, then reconnect | By hand | not run | not run | not run |
| Send as another address | By hand | not run | not run | not run |
| Download an attachment | Gmail and IMAP scripts. JMAP by hand | [pass](results/live-mail-2026-12-23.md) | [pass](results/live-mail-2026-12-23.md) | not run |
| Open and save an attachment | By hand | not run | not run | not run |
| Remote images stay blocked until allowed | By hand | not run | not run | not run |
| Server rules | Gmail script. Others by hand | [pass](results/live-mail-2026-12-23.md) | not run | not run |
| Quit or crash while sending, then relaunch | By hand | not run | not run | not run |
| Sign-in cases E1 to E5, Spam and Trash | Sign-in script | not run | not run | not run |

## Calendar, Contacts, Tasks and Drive

`google-pim-live-smoke.sh` drives Brev's own sync, write and offline services
and reads every result back from Google. It does not open the app, so it proves
the services on a consumer account, not the macOS and iOS screens. The rows
refer to the [parity matrix](pim-parity-matrix.md).

A FAIL is an answer about Google as often as a bug in Brev. Write down the
`NOTE` lines too: they say what Google does where its documentation is silent.

| Step | Matrix row | Result |
| --- | --- | --- |
| The account granted the scopes, connect and first sync, for each service | 1.2 | [pass](results/live-mail-2026-12-23.md) |
| An expired access token is renewed. A rejected one keeps the cache | 1.4, without the restart | [pass](results/live-mail-2026-12-23.md) |
| Create an event. An edit keeps the color and other fields Brev does not show | 2.4, 2.5 | [pass](results/live-mail-2026-12-23.md) |
| A change made elsewhere arrives with an incremental sync, for each service | 2.5, 3.5 | [pass](results/live-mail-2026-12-23.md) |
| A save over a newer version is refused, for each service | 2.9, 3.7 | [pass](results/live-mail-2026-12-23.md) |
| An event deleted elsewhere is not brought back. The `NOTE` has Google's answers | 2.10 | [pass](results/live-mail-2026-12-23.md) |
| Create, move and delete an all-day event | 2.4, 2.10 | [pass](results/live-mail-2026-12-23.md) |
| A repeating event keeps its changed and deleted date through an edit and a move to another calendar. After a new time, Brev shows the dates that Google has | 2.6 | [pass](results/live-mail-2026-12-23.md) |
| Offline create, edit and delete survive a restart and give one result | – | [pass](results/live-mail-2026-12-23.md) |
| An offline edit does not overwrite a newer version, and Retry saves it | 2.9 | [pass](results/live-mail-2026-12-23.md) |
| A create whose answer was lost gives one event. A contact or task is held for the user | – | [pass](results/live-mail-2026-12-23.md) |
| Create and edit a contact, with a custom field that Brev does not show | 3.4, 3.5 | [pass](results/live-mail-2026-12-23.md) |
| Set and remove a contact photo, each followed by an edit with the new ETag | 3.5 | [pass](results/live-mail-2026-12-23.md) |
| Put a contact in a group and take it out | 3.6 | [pass](results/live-mail-2026-12-23.md) |
| Delete a contact | 3.8 | [pass](results/live-mail-2026-12-23.md) |
| A task keeps notes, due date, parent and position through an edit, check-off and reopening | – | [pass](results/live-mail-2026-12-23.md) |
| Drive upload with progress, download, existing name, Replace, no network, deleted file | – | [pass](results/live-mail-2026-12-23.md) |
| A Drive file linked to an event stays through an edit | – | [pass](results/live-mail-2026-12-23.md) |
| A full sync after a lost cursor keeps every item | 4.6 | [pass](results/live-mail-2026-12-23.md) |
| Removing a source sends no changes, and connecting again brings the data back | 1.9, 6.4 | [pass](results/live-mail-2026-12-23.md) |

Not covered: guests and RSVP, which need a second account. Reconnect after a
revoked sign-in and a declined scope, which need the consent page. The Drive
picker, export and saving attachments, which need the app. CalDAV, CardDAV and
Google Workspace.
