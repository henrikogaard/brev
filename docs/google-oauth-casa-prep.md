# Google OAuth Verification & CASA Preparation Pack

This document prepares Brev for **Google OAuth App Verification** (Brand,
Sensitive, and Restricted Scopes) so public macOS and iOS users can sign in
with Google without the *"Google hasn't verified this app"* warning or the
100-user cap, which lasts for the lifetime of the project and can't be reset.
It also collects evidence for an **App Defense Alliance CASA** assessment, in
case Google asks for one.

> **CASA may not apply to Brev.** Google requires the assessment for an app
> that "has the ability to access data from or through a third-party server"
> ([restricted scope verification](https://developers.google.com/identity/protocols/oauth2/production-readiness/restricted-scope-verification),
> read 23 December 2026). Brev has no server and keeps mail on the device.
> Google's pages don't mention apps like that, or the optional AI provider a
> user can connect, so Google decides during verification. Describe both
> plainly in the submission. Don't hire or pay a lab until Google asks for an
> assessment and names the level.

> **Status:** Pre-submission preparation. Do **not** claim Google verification
> or CASA certification on `brevmail.eu/security` or in release notes until
> Google approves the OAuth submission and, if an assessment was required, the
> lab issues its Letter of Assessment (LOA).

---

## 1. Google Cloud Project & Scope Strategy

### Project hygiene

- Keep **separate Google Cloud projects** for development/testing and
  production distribution (per Google Cloud OAuth policy).
- Every OAuth client in the production project (**macOS Desktop** and **iOS
  native**) is evaluated together during verification. Remove any unused or
  experimental OAuth clients from the production project before submitting.
- Keep **Project Owner / Editor contacts** up to date in Google Cloud Console;
  Google Trust & Safety notices, and any CASA notices, go there, and missed
  deadlines suspend API access.
- Verify ownership of `brevmail.eu` in **Google Search Console** using an
  account that is an Owner/Editor on the production GCP project.

### Exact Google OAuth scopes in Brev

| Scope | Google tier | Requested when | Code reference | User-facing justification |
| --- | --- | --- | --- | --- |
| `openid`, `email` | Non-sensitive | Baseline Google sign-in | `GoogleOAuthFlow.swift` | Verify signed-in email address and stable OIDC subject (`sub`) via `openidconnect.googleapis.com/v1/userinfo`. |
| `https://mail.google.com/` | **Restricted** | Baseline Google sign-in | `GoogleOAuthFlow.swift`, `GmailAPIBackend.swift`, `GmailIMAPIdleDoorbell.swift` | Full mail client access: read, compose, send, organize labels, **permanently empty Trash and Spam** via `messages.batchDelete` (requires full mail scope), optional standards IMAP/SMTP XOAUTH2 fallback, and opt-in read-only IMAP `IDLE` wake doorbell. |
| `https://www.googleapis.com/auth/gmail.settings.basic` | **Restricted** | Incremental opt-in on first save | `GmailSettingsModels.swift`, `GmailSettingsService.swift` | Save Gmail Vacation Responder (Auto-Reply), Gmail server filters, and Block Sender rules when the user edits Settings → Auto-Reply / Rules or chooses Block Sender. |
| `https://www.googleapis.com/auth/calendar.readonly` | Sensitive | Incremental opt-in (read-only Calendar) | `PIMSource.swift`, `GoogleCalendarEventSync.swift` | Display the user's Google Calendars and events inside Brev's Calendar workspace and Meeting Prep briefs. |
| `https://www.googleapis.com/auth/calendar.events` | Sensitive | Incremental opt-in (Calendar editing) | `PIMSource.swift`, `GoogleCalendarEventWriter.swift` | Create, edit, reschedule, and delete Google Calendar events with ETag (`If-Match`) conflict protection when the user enables editing. |
| `https://www.googleapis.com/auth/contacts.readonly` | Sensitive | Incremental opt-in (read-only Contacts) | `PIMSource.swift`, `GooglePeopleContactSync.swift` | Display Google Contacts and autocomplete recipients inside Brev. |
| `https://www.googleapis.com/auth/contacts` | Sensitive | Incremental opt-in (Contacts editing) | `PIMSource.swift`, `GooglePeopleContactWriter.swift` | Create, edit, and delete Google Contacts (and contact photos when explicitly edited) when the user enables editing. |
| `https://www.googleapis.com/auth/tasks.readonly` | Sensitive | Incremental opt-in (read-only Tasks) | `PIMSource.swift`, `GoogleTaskSync.swift` | Display Google Tasks inside Brev's Tasks workspace and Today view. |
| `https://www.googleapis.com/auth/tasks` | Sensitive | Incremental opt-in (Tasks editing) | `PIMSource.swift`, `GoogleTaskWriter.swift` | Create, edit, complete, move, and delete Google Tasks when the user enables editing. |
| `https://www.googleapis.com/auth/drive.file` | Non-sensitive | Incremental opt-in on Drive attach/save | `GoogleDriveClient.swift`, `GoogleDriveFeature.swift` | Attach files explicitly selected via Google Picker or save attachments to Drive; never reads unselected Drive files. |

### Submission phasing option

Every scope configured on the production OAuth consent screen must be shown in
the verification YouTube video:

- **Option A (Recommended — single full submission):** Submit all scopes above
  in one verification pass. Avoids a follow-up scope re-review and keeps
  macOS/iOS Gmail + PIM + Drive unblocked from day one.
- **Option B (Core Gmail first):** Submit `openid`, `email`,
  `https://mail.google.com/`, and `gmail.settings.basic` first to clear the
  warning screen fastest; add Calendar/Contacts/Tasks/`drive.file` in a second
  scope-addition pass later (Google's FAQ confirms adding scopes later requires
  scope justification + video, *not* a second CASA assessment in the same year).

### Paste-ready scope justifications

Google asks for a justification of every sensitive and restricted scope. The
texts below are written for that form. Change them when the code changes. Google
states no character limit, so check the form; each text is under 900 characters.

**`https://mail.google.com/`**

> Brev is an email client for macOS and iOS. We request this scope at every
> Google sign-in, starting when the user adds a Gmail account. Brev uses it to
> sync, read, search, label, draft and send mail. It also deletes mail
> permanently: when the user confirms Empty Trash or Delete Junk Mail, or
> deletes messages already in Trash, Brev calls users.messages.batchDelete or
> users.messages.delete. gmail.modify does not allow this. IMAP and SMTP with
> OAuth also need this scope. Brev uses IMAP for optional instant push
> (read-only IDLE, off by default), and IMAP and SMTP if the user chooses that
> sign-in after the Gmail API sign-in fails. Brev syncs mail directly between
> the device and Google, with no Brev server. Message text goes to an AI
> provider or a local AI agent only if the user sets that up and uses it.
> Apple Handoff can pass an open draft to the user's other Apple devices.

**`gmail.settings.basic`**

> Brev lets Gmail users manage their auto-reply and mail filters and block a
> sender. We first request this scope when the user saves or turns off an
> auto-reply, saves or deletes a Gmail filter, or chooses Block Sender, and
> only after they confirm a prompt in the app. Later Google sign-ins to add
> another permission repeat it. Brev calls users.settings.updateVacation and
> users.settings.filters.create or delete. Block Sender creates a filter that
> moves new mail from that address to Trash. A filter can also forward mail,
> but only to an address the user enters. No narrower scope works: Google
> accepts only gmail.settings.basic for updating the vacation responder and
> creating filters. The settings go directly between the user's device and
> Google. We have no server that receives them.

**`calendar.readonly`**

> Brev has a calendar view. We first request this scope when the user connects
> Google Calendar and picks read-only access or editing. Later Google sign-ins
> to add another permission repeat it. Brev uses calendarList.list to show the
> user's calendars and events.list to show events, and keeps a copy on the
> device for offline use. We request it in both cases, because calendar.events
> does not give access to calendarList.list. calendar.events.readonly alone
> cannot list the user's calendars, and calendar.freebusy shows only busy
> times, not titles, places or guests. Brev reads calendar data directly from
> Google to the user's device. We have no server that receives it. Event
> details go to an AI provider, or to a local AI agent on the Mac, only if the
> user sets that up and uses it.

**`calendar.events`**

> We first request this scope when the user connects Google Calendar with
> editing, or turns on editing later. Connecting read-only does not add it.
> Later Google sign-ins to add another permission repeat access already
> granted. Brev creates, changes, moves and deletes events in the user's
> Google calendars, including guests, reminders and Google Meet links. Google
> notifies the guests. Read-only scopes cannot save changes.
> calendar.events.owned is for calendars the user owns, so editing a shared
> calendar where the user has write access would stop working. We do not
> request the full calendar scope, because Brev does not change calendars or
> sharing. Changes go directly from the device to Google. We have no server
> that receives them. If the user moves an event to a calendar at another
> provider, Brev sends it there.

**`contacts.readonly`**

> Brev shows the user's Google Contacts and suggests recipients when they
> write an email. We first request this scope when the user connects Google
> Contacts and picks read-only access or editing. Later Google sign-ins to add
> another permission repeat it. Brev reads contacts with
> people.connections.list and groups with contactGroups.list and keeps a copy
> on the device for offline use. Google accepts only contacts or
> contacts.readonly for these methods, and contacts.readonly is the narrower
> one. With read-only access, users see their contacts in Brev without giving
> Brev permission to change them. Brev reads contact data directly from Google
> to the user's device. We have no server that receives it.

**`contacts`**

> We first request this scope when the user connects Google Contacts with
> editing, or turns on editing later. Connecting read-only adds
> contacts.readonly, not this scope. Later Google sign-ins to add another
> permission repeat access already granted. Brev creates, updates and deletes
> contacts, changes which groups a contact is in, and sets or removes a
> contact photo, when the user does so in the app. contacts.readonly cannot
> save changes, and Google accepts only the contacts scope for creating a
> contact. Changes go directly from the user's device to Google. We have no
> server that receives them.

**`tasks.readonly`**

> Brev shows the user's Google Tasks. We first request this scope when the
> user connects Google Tasks and picks read-only access or editing. Later
> Google sign-ins to add another permission repeat it. Brev reads the task
> lists and tasks and keeps a copy on the device for offline use. For reading
> tasks Google accepts only tasks or tasks.readonly, and tasks.readonly is the
> narrower one. With read-only access, users see their tasks without giving
> Brev permission to change them. Brev reads task data directly from Google to
> the user's device. We have no server that receives it. Task details go to an
> AI provider, or to a local AI agent on the Mac, only if the user sets that
> up and uses it.

**`tasks`**

> We first request this scope when the user connects Google Tasks with
> editing, or turns on editing later. Connecting read-only adds
> tasks.readonly, not this scope. Later Google sign-ins to add another
> permission repeat access already granted. Brev creates, edits, completes and
> deletes tasks, and moves a task to another list, in the user's Google task
> lists. tasks.readonly cannot save changes, and Google accepts only the tasks
> scope for creating a task. Changes go directly from the user's device to
> Google. We have no server that receives them.

A reviewer may suggest `calendar.calendarlist.readonly` with
`calendar.events.readonly` instead of `calendar.readonly`. Google's reference
pages say that they cover the two calls Brev makes to read calendars. Moving to them needs
a code change and a new consent from users who have already connected a calendar.

---

## 2. Brand Verification & Privacy Policy Requirements

Check every item before clicking **Submit for Verification** in GCP Console:

- [x] **Operator name settled:** The homepage, terms and privacy policy name
      Ogard Labs AS. The consent screen has no field for a company name; it
      shows the app name `Brev`. Google requires brand verification again when
      the app name, logo, homepage link or privacy policy link changes, and may
      review other changes to the project.
- [ ] **Support and contact addresses:** The user support email is shown to
      everyone who signs in. Google accepts only the address of the signed-in
      account or a Google Group that account manages, so an alias such as
      `privacy@brevmail.eu` can't be selected. The developer contact is free text
      and receives Google's notices about the review.
- [ ] **Homepage (`https://brevmail.eu`):** Publicly accessible without login,
      accurately describes Brev (macOS/iOS mail, calendar, contacts, tasks),
      says why Brev asks for Google user data
      ([Google's rule](https://support.google.com/cloud/answer/13807376)), and
      links prominently to `https://brevmail.eu/privacy`.
- [ ] **Privacy Policy (`https://brevmail.eu/privacy`):**
  - Hosted on the same verified domain (`brevmail.eu`) and matches the exact URL
    entered on the OAuth consent screen.
  - Updated to match current `PRIVACY.md` (including the **Google API Services
    User Data Policy / Limited Use** section, explicit AI/ML non-training
    clause with Google's word "non-personalized"
    ([Google's rule](https://support.google.com/cloud/answer/13806988)), exact scopes table, and `oauth2.googleapis.com/revoke` account
    removal disclosure).
- [ ] **Google Sign-in branding:** Any button initiating Google sign-in uses
      the official `GoogleMark` asset and follows Google's Sign-In branding
      guidelines (`packages/BrevMail/Sources/BrevMail/Resources/BrevBrandAssets.xcassets/GoogleMark.imageset`).
- [ ] **In-product disclosures:** Onboarding and Settings clearly disclose
      permissions before triggering incremental consent (`gmail.settings.basic`,
      PIM read/write, `drive.file`) and keep AI and local MCP/ACP off by
      default.

---

## 3. YouTube Demo Video Shot-List (Unlisted English Video)

Google requires the consent flow in English, the client ID visible in the
browser address bar and every requested scope in use. Brev has separate OAuth
clients for macOS and iOS, and Google asks to see how data is accessed on
**each** client. Record the steps below on macOS, then repeat steps 1 to 3 on
iPhone and show the iOS client ID. Each later consent screen repeats the scopes
the account has already granted, so say in the video which one is new. The app
calls the spam command **Delete Junk Mail**:

1. **App identity & login launch (0:00–0:20):** Open Brev (macOS), open Add
   Account → Sign in with Google.
2. **OAuth consent URL & client ID visibility (0:20–0:55):** Ensure the system
   browser address bar is fully visible showing `accounts.google.com/o/oauth2/v2/auth`,
   the exact production `client_id`, `code_challenge_method=S256`, and
   `scope=openid email https://mail.google.com/`. Complete sign-in and consent.
3. **Core Gmail features (`https://mail.google.com/`) (0:55–2:00):**
   - Inbox sync and thread reading (show messages loading directly from Gmail).
   - Compose & send a test message, apply a label, archive, move to Trash.
   - Open Trash or Spam and trigger **Empty Trash / Empty Spam** (explicitly
     demonstrates permanent delete via `messages.batchDelete`, justifying
     `https://mail.google.com/` under Google's minimum-scope policy).
4. **Gmail Settings incremental scope (`gmail.settings.basic`) (2:00–2:35):**
   - Open Settings → Accounts → the account → Auto-Reply (or Rules / Block
     Sender), trigger the in-product consent prompt, show the incremental
     OAuth URL requesting `gmail.settings.basic`, approve, and save a vacation
     responder or filter.
5. **Google PIM incremental scopes (if in submission) (2:35–3:30):**
   - Settings → Accounts → the account: connect Calendar, Contacts, and Tasks
     (showing read-only vs editing choice and the OAuth consent URL with
     `calendar.*`, `contacts.*`, `tasks.*`).
   - Show an event, contact, and task synced and one edit saved back.
6. **Google Drive Picker (`drive.file`, if in submission) (3:30–4:00):**
   - In Compose, choose Attach from Google Drive, show the `drive.file` consent
     prompt, pick a single file in Google Picker, and show it attached.
7. **Sign-out & data deletion (4:00–4:30):**
   - Open Settings → Accounts → Remove Google account. Explain that Brev wipes
     local SQLite records, pending queues, and Keychain tokens and sends a
     revocation POST to `https://oauth2.googleapis.com/revoke`.

---

## 4. Cryptography & Transport Inventory (for a CASA Lab Review)

Authorized CASA labs (such as TAC Security) commonly ask for a complete list of
cryptography and transport controls across the app and supporting web hosts.

| Surface | Protocol / Algorithm | Implementation & Policy |
| --- | --- | --- |
| **HTTPS APIs (Gmail, Graph, JMAP, Google PIM/OAuth, Drive, BYOK AI)** | TLS 1.2 / TLS 1.3 via Apple `URLSession` (ATS enforced; no `NSAllowsArbitraryLoads`); hybrid post-quantum `X25519MLKEM768` offered by OS defaults on macOS 26+ / iOS 26+ | `BrevGmail`, `BrevMicrosoftGraph`, `BrevJMAP`, `BrevBackend`, `BrevAI`; strict HTTPS URL validation, cross-origin `Authorization`/`Cookie` header stripping on redirects, no HTTP downgrade. |
| **IMAP / SMTP / ManageSieve** | Implicit TLS or STARTTLS via `Network.framework` (`NWProtocolTLS`) / `URLSessionStreamTask`; rejects untrusted certificates and refuses `plain` (no-TLS) autodiscovery results | `IMAPSessionClient.swift`, `SMTPSessionClient.swift`, `MozillaAutoconfig.swift`; opt-in loopback probe `PostQuantumTLSProbeTests`. |
| **Remote message HTML assets** | Blocked by default (`^https?://`); when user allows remote content, **HTTPS only** (`^http://` `WKContentRuleList` + ATS), `WKWebsiteDataStore.nonPersistent()`, `no-referrer`, JS disabled | `HTMLBodyWebView.swift`, `MessageRemoteContentDetector.swift`, `MessageLinkSchemePolicy.swift`. |
| **OAuth 2.0 authentication** | Authorization Code + PKCE S256 (`SHA256` via `CryptoKit`, 32-byte `SecRandomCopyBytes` verifier) + random UUID CSRF `state`; macOS ephemeral `127.0.0.1` loopback / iOS reversed client ID; OpenID UserInfo subject (`sub`) + `email_verified` verification; RFC 7009 token revocation (`POST /revoke` body only) | `GoogleOAuthFlow.swift`, `GoogleOAuthLoopbackReceiver.swift`, `GoogleOAuthTokenRevoker.swift`, `PKCECodePair.swift`. **Note on macOS Desktop credential:** Google Desktop OAuth clients require a Google-generated non-confidential `client_secret` in token/refresh exchanges; Brev injects it at build time via Xcode build settings (never committed to git) and relies on PKCE + `state` + loopback + user consent + Keychain storage rather than client confidentiality. |
| **Credential storage** | macOS / iOS Keychain (`Security.framework`, `KeychainTokenStore`, `KeychainMailCredentialStore`) | Secrets never written to `UserDefaults`, SQLite, logs, crash reports, iCloud sync, or `.brevbackup`. |
| **Local mail & memory encryption at rest** | **Layer A:** OS protection (iOS `FileProtectionType.completeUntilFirstUserAuthentication` via `BrevStoreProtection`; macOS FileVault + App Sandbox). **Layer B:** AES-256-GCM (`CryptoKit.AES.GCM`) in versioned `BRV1` envelope (4B magic + 12B random nonce + ciphertext + 16B auth tag) with 256-bit random key in device-only Keychain (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`) | `LocalStoreCipher.swift` wired across `SQLiteSyncStore`, `SQLiteGmailAccountStore`, `SQLiteJMAPAccountStore`, `SQLiteMicrosoftGraphAccountStore`, and `AgentMemoryStore` (`agent-memory.brv1`). Fails closed on auth-tag/key errors. |
| **Outbound S/MIME (opt-in)** | macOS `CMSEncoder`; iOS `PureSwiftCMSEncoder` (RFC 8551 / 5652 DER: SHA-256 detached `SignedData` RSA/ECDSA, AES-256-CBC + RSA PKCS#1 `EnvelopedData`); fail-closed (never silently downgrades to plaintext) | `packages/BrevCrypto/`, `OutboundMessageSecurityPolicy`. OpenPGP retired (`scripts/test-openpgp-retired.sh`). |
| **App distribution & updates** | Apple Developer ID signing + notarization + Hardened Runtime; Sparkle 2 updates signed with EdDSA (`SUPublicEDKey`); downloaded local AI models verified with streaming `CryptoKit.SHA256` against pinned immutable commit digests | `docs/release.md`, `LocalModelDownloadManager.swift`. |
| **Local MCP & ACP IPC (macOS, opt-in)** | MCP: `AF_UNIX` domain socket (`0600` socket inside `0700` bundle-isolated directory) + same-UID `getpeereid` verification on both ends. ACP: an XPC service inside the app bundle that only Brev can connect to; it starts the AI app the user chose, over stdio, in a sandbox profile. **Zero TCP/UDP ports**; the app's own macOS App Sandbox stays enabled | `LocalMCPUnixSocketServer`, `apps/macOS/BrevMCPHelper`, `apps/macOS/BrevAgentHelper`, `packages/BrevAI/Sources/BrevAgentKit`. |
| **Web properties (`brevmail.eu`)** | TLS 1.2 & TLS 1.3 only (TLS 1.0 & TLS 1.1 rejected at nginx/edge); HSTS, `X-Content-Type-Options: nosniff`, `X-Frame-Options: DENY`, `Referrer-Policy: strict-origin-when-cross-origin`, CSP | `henrikogaard/brev-site` (`nginx.conf`, static HTML/CSS/JS only; no user logins, no mail data, no cookies). |

---

## 5. CASA AL1 (48 OWASP ASVS Requirements) Readiness Map

CASA AL1 evaluates 6 domains across 48 requirements. Because Brev has **no
Brev-operated backend server, user database, password auth, cookies, or admin
panel**, server-account controls are cleanly documented as **N/A** (similar to
other local-only native mail clients).

| CASA Domain | Applicable Controls & Brev Evidence | N/A Controls (No Brev Backend) |
| --- | --- | --- |
| **1. Authentication** | OAuth 2.0 + PKCE S256 + `state` (`GoogleOAuthFlow.swift`, `GoogleOAuthFlowTests.swift`); token-bound OpenID UserInfo identity check (`sub` + `email_verified`); Keychain-only credential storage (`KeychainTokenStore.swift`); no hardcoded credentials in git (build-time Xcode settings). | Brev-owned user passwords, password complexity/rotation, credential stuffing, MFA/OTP auth server, password recovery flows. |
| **2. Session Management** | OAuth tokens never placed in URL query strings (`OAuthFormEncoding.swift`, `GoogleOAuthTokenRevoker.swift`); single-flight token refresh (`OAuthTokenRefresher.swift`); sign-out deletes local SQLite, mutation queues, Keychain tokens, and calls `POST https://oauth2.googleapis.com/revoke` (`GmailAccountConnector.swift`, `IMAPAccountProvisioning.swift`); reader `WKWebView` uses `.nonPersistent()` store. | Server-side session cookies, cookie flags (`HttpOnly`/`SameSite`), server session timeout/invalidation tables. |
| **3. Access Control** | Least-privilege incremental scopes (PIM, Gmail Settings, Drive off until user confirms); CSRF `state` + ephemeral loopback `127.0.0.1` binding (`GoogleOAuthLoopbackReceiver.swift`); macOS App Sandbox + `0600` `AF_UNIX` + `getpeereid` for opt-in MCP/ACP with per-call approval and `send_message`/`delete_message` excluded (`docs/design/ai-and-agents.md`). | Multi-tenant server RBAC, server admin panels, backend IDOR across users. |
| **4. Communications** | TLS 1.2/1.3 everywhere via ATS + `URLSession`/`Network.framework`; untrusted certs rejected; autodiscovery rejects `plain` sockets (`MozillaAutoconfig.swift`); remote HTML images blocked by default and HTTPS-only when allowed (`HTMLBodyWebView.swift`); `brevmail.eu` rejects TLS 1.0/1.1. | Internal service-to-service mTLS in cloud clusters. |
| **5. Data Validation & Malicious Input** | Parameterized SQLite prepared statements across all stores (`SQLiteSyncStore`, `SQLiteGmailAccountStore`, etc.); strict RFC 3986 path encoding on Gmail IDs (`GmailAPITransport.swift`); JS disabled + locked navigation + `MessageLinkSchemePolicy` + sanitized `cid:` in `HTMLBodyWebView`; `MessageAttachmentDownloadFilenamePolicy` path-traversal sanitization; XXE-safe `XMLParser`; bounded IMAP/SMTP stream limits (`MailTransportLimits.swift`); `<<<UNTRUSTED_EMAIL_CONTENT>>>` AI prompt-injection boundaries (`AISafetyPolicy.swift`). | Server-side SSRF, web upload handlers, backend template injection. |
| **6. Configuration & Data Protection** | Zero telemetry mechanically enforced (`scripts/privacy-audit.sh`, `scripts/test-telemetry-artifacts.sh`, `scripts/test-remote-push-retired.sh`); no secrets or raw token bodies in errors/logs (`GoogleOAuthFlowError`, `OAuthRefreshError`, `privacy-audit.sh`); AES-256-GCM Layer B SQLite & memory encryption (`LocalStoreCipher.swift`); Hardened Runtime + Developer ID notarization; pinned Swift/SPM dependencies (`Package.resolved`). | Cloud IAM/VPC/S3 bucket policies, production server debug endpoints. |

---

## 6. Manual Execution Checklist (Maintainer)

1. **Check the public pages:**
   - The first version is live: brev #519 and brev-site #5, merged 23 December 2026.
   - The homepage paragraph about Google access must be live before you press **Verify branding**.
   - Verify live endpoints return HTTP 200 with TLS 1.2/1.3 only and security headers:
     - `https://brevmail.eu/`
     - `https://brevmail.eu/privacy`
     - `https://brevmail.eu/security`
     - `https://brevmail.eu/.well-known/security.txt`
2. **Prepare GCP production project:**
   - Verify `brevmail.eu` in Google Search Console.
   - Configure OAuth Consent Screen: App name (`Brev`), logo, homepage (`https://brevmail.eu`), privacy policy (`https://brevmail.eu/privacy`), terms (`https://brevmail.eu/terms`), authorized domain (`brevmail.eu`), support/developer contact emails, and chosen scopes.
   - Confirm only production macOS Desktop and iOS OAuth clients exist in the production GCP project.
3. **Record & upload unlisted YouTube demo video** following Section 3 above.
4. **Submit OAuth App Verification** in Google Cloud Console (Brand + Sensitive + Restricted Scopes).
5. **Only if Google asks for it:** complete the ADA-CASA assessment at the level Google names:
   - Engage an ADA-authorized lab (e.g., TAC Security or another lab from `https://appdefensealliance.dev/authorized-labs`).
   - Supply the lab's questionnaire + Section 4 Cryptography Inventory + Section 5 Evidence Map + Burp/OWASP scan results for `brevmail.eu` and app builds.
   - Remediate any findings and confirm the lab sends the **Letter of Assessment (LOA)** to Google.
6. **Post-approval follow-up:**
   - Confirm Google sign-in no longer displays *"Google hasn't verified this app"* on both macOS and iOS release builds.
   - Update `https://brevmail.eu/security` with the Google OAuth approval date and, if Brev was assessed, the CASA level, lab name, date, and passed/N/A count.
   - If Brev was assessed, set a reminder 10 months after the LOA date. Google requires a new assessment at least every 12 months.
