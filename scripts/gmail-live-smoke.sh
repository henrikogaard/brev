#!/usr/bin/env bash
# Opt-in live Gmail smoke runner for a disposable Gmail account.
# No network calls are made unless BREV_LIVE_GMAIL_REFRESH_TOKEN and
# BREV_LIVE_GMAIL_CLIENT_ID are set.

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"

usage() {
  cat <<'EOF'
usage: scripts/gmail-live-smoke.sh [--require-live] [--require-settings] [--compile-only] [--token-file <path>]
       scripts/gmail-live-smoke.sh --sign-in --token-file <path>

Runs the native Gmail API backend against a disposable live Gmail account
through the production wiring (GmailAccountConnector.standard + provision).
Missing credentials produce a clean skip and exit 0; --require-live makes that
exit 2. Each step prints PASS, FAIL or SKIP; any FAIL exits 1.

Required:
  BREV_LIVE_GMAIL_REFRESH_TOKEN   refresh token (see --sign-in)
  BREV_LIVE_GMAIL_CLIENT_ID       Google OAuth client ID the token was issued to

Optional:
  BREV_LIVE_GMAIL_CLIENT_SECRET   client secret, when the OAuth client needs one

Steps: folders and labels, send-as list, nested label create/rename/individual
delete, send to self, draft save/delete, report junk and not junk, move to
Trash, server rules (including a sender filter), and a read of the vacation
responder (never written). Server rules need the gmail.settings.basic scope;
without it those steps print SKIP, or FAIL with --require-settings.
The run uses a unique "Brev Smoke" tag. Cleanup only targets confirmed IDs.
Unverified objects are left alone. The sent message ends in Trash on success.
Empty Trash, Empty Spam, Block Sender and cascading label deletion stay offline.

--sign-in runs a loopback OAuth flow (PKCE, offline access, consent prompt) in
your browser and writes BREV_LIVE_GMAIL_REFRESH_TOKEN=... to --token-file with
mode 600. It never prints the token. It reads BREV_LIVE_GMAIL_CLIENT_ID and
BREV_LIVE_GMAIL_CLIENT_SECRET from the environment. Pass the same file with
--token-file in a later run, or source it into .env.local.

--compile-only builds the generated runner and makes no network calls.

Examples:
  scripts/gmail-live-smoke.sh --sign-in --token-file ~/.brev-gmail-smoke.env
  scripts/gmail-live-smoke.sh --require-live --token-file ~/.brev-gmail-smoke.env
  scripts/gmail-live-smoke.sh --compile-only
EOF
}

require_live=0
require_settings=0
compile_only=0
sign_in=0
token_file=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --require-live)
      require_live=1
      shift
      ;;
    --require-settings)
      require_settings=1
      shift
      ;;
    --compile-only)
      compile_only=1
      shift
      ;;
    --sign-in)
      sign_in=1
      shift
      ;;
    --token-file)
      if [[ $# -lt 2 || -z "$2" ]]; then
        echo "gmail-live-smoke: --token-file needs a path" >&2
        exit 2
      fi
      token_file="$2"
      shift 2
      ;;
    -h | --help)
      usage
      exit 0
      ;;
    *)
      echo "gmail-live-smoke: unknown argument: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

if [[ $compile_only -eq 1 && $sign_in -eq 1 ]]; then
  echo "gmail-live-smoke: --compile-only cannot be combined with --sign-in" >&2
  exit 2
fi

if [[ $compile_only -eq 0 && -f "$ROOT/.env.local" ]]; then
  set -a
  # shellcheck disable=SC1091
  source "$ROOT/.env.local"
  set +a
fi

if [[ $sign_in -eq 1 ]]; then
  if [[ -z "$token_file" ]]; then
    echo "gmail-live-smoke: --sign-in needs --token-file <path>" >&2
    exit 2
  fi
  if [[ -z "${BREV_LIVE_GMAIL_CLIENT_ID:-}" ]]; then
    echo "gmail-live-smoke: --sign-in needs BREV_LIVE_GMAIL_CLIENT_ID (and BREV_LIVE_GMAIL_CLIENT_SECRET if the client has one)" >&2
    exit 2
  fi
  SIGN_IN_DIR="$(mktemp -d "${TMPDIR:-/tmp}/brev-gmail-sign-in.XXXXXX")"
  trap 'rm -rf "$SIGN_IN_DIR"' EXIT
  cat >"$SIGN_IN_DIR/sign_in.py" <<'PY_EOF'
"""Loopback OAuth sign-in for the Gmail live smoke. Never prints the token."""
import base64
import hashlib
import http.server
import json
import os
import secrets
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

token_file = sys.argv[1]
client_id = os.environ["BREV_LIVE_GMAIL_CLIENT_ID"].strip()
client_secret = os.environ.get("BREV_LIVE_GMAIL_CLIENT_SECRET", "").strip()
# Brev's normal Gmail grant (GoogleOAuthFlow baseline) plus the settings scope.
scopes = " ".join([
    "openid",
    "email",
    "https://mail.google.com/",
    "https://www.googleapis.com/auth/gmail.settings.basic",
])

verifier = secrets.token_urlsafe(64)
challenge = base64.urlsafe_b64encode(hashlib.sha256(verifier.encode()).digest()).rstrip(b"=").decode()
state = secrets.token_urlsafe(16)
result = {}


class Callback(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        query = urllib.parse.parse_qs(urllib.parse.urlparse(self.path).query)
        if query.get("state", [None])[0] == state:
            result["code"] = query.get("code", [None])[0]
            result["error"] = query.get("error", [None])[0]
        self.send_response(200)
        self.send_header("Content-Type", "text/plain; charset=utf-8")
        self.end_headers()
        self.wfile.write(b"Brev Gmail smoke sign-in: done. You can close this tab.")

    def log_message(self, *args):
        pass


server = http.server.HTTPServer(("127.0.0.1", 0), Callback)
server.timeout = 1
redirect_uri = "http://127.0.0.1:%d" % server.server_address[1]
url = "https://accounts.google.com/o/oauth2/v2/auth?" + urllib.parse.urlencode({
    "client_id": client_id,
    "redirect_uri": redirect_uri,
    "response_type": "code",
    "scope": scopes,
    "code_challenge": challenge,
    "code_challenge_method": "S256",
    "state": state,
    "access_type": "offline",
    "prompt": "consent",
})
print("gmail-live-smoke: opening the Google consent page in your browser")
if subprocess.run(["/usr/bin/open", url], check=False).returncode != 0:
    print("gmail-live-smoke: could not open a browser; open this URL yourself:")
    print(url)

deadline = time.time() + 900
while "code" not in result and time.time() < deadline:
    server.handle_request()
server.server_close()
if not result.get("code"):
    print("gmail-live-smoke: sign-in failed: %s" % (result.get("error") or "timed out"), file=sys.stderr)
    sys.exit(1)

form = {
    "code": result["code"],
    "client_id": client_id,
    "redirect_uri": redirect_uri,
    "grant_type": "authorization_code",
    "code_verifier": verifier,
}
if client_secret:
    form["client_secret"] = client_secret
try:
    with urllib.request.urlopen(
        urllib.request.Request("https://oauth2.googleapis.com/token", data=urllib.parse.urlencode(form).encode()),
        timeout=30,
    ) as response:
        token = json.load(response)
except urllib.error.HTTPError as error:
    print("gmail-live-smoke: token exchange failed (HTTP %d)" % error.code, file=sys.stderr)
    sys.exit(1)

refresh_token = token.get("refresh_token")
if not refresh_token:
    print("gmail-live-smoke: Google returned no refresh token", file=sys.stderr)
    sys.exit(1)
granted = set(token.get("scope", "").split())
for needed in ("https://mail.google.com/", "https://www.googleapis.com/auth/gmail.settings.basic"):
    if needed not in granted:
        print("gmail-live-smoke: warning: scope not granted: " + needed, file=sys.stderr)

descriptor = os.open(token_file, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
os.fchmod(descriptor, 0o600)
with os.fdopen(descriptor, "w") as handle:
    handle.write("BREV_LIVE_GMAIL_REFRESH_TOKEN=%s\n" % refresh_token)
print("gmail-live-smoke: refresh token written to %s (mode 600)" % token_file)
PY_EOF
  exec python3 -I "$SIGN_IN_DIR/sign_in.py" "$token_file"
fi

if [[ $compile_only -eq 0 && -n "$token_file" && -f "$token_file" ]]; then
  set -a
  # shellcheck disable=SC1090
  source "$token_file"
  set +a
fi

if [[ $compile_only -eq 0 ]]; then
  missing=()
  [[ -z "${BREV_LIVE_GMAIL_REFRESH_TOKEN:-}" ]] && missing+=(BREV_LIVE_GMAIL_REFRESH_TOKEN)
  [[ -z "${BREV_LIVE_GMAIL_CLIENT_ID:-}" ]] && missing+=(BREV_LIVE_GMAIL_CLIENT_ID)
  if [[ ${#missing[@]} -gt 0 ]]; then
    echo "gmail-live-smoke: skipped; set BREV_LIVE_GMAIL_REFRESH_TOKEN and BREV_LIVE_GMAIL_CLIENT_ID to run live Gmail smoke (see --sign-in)."
    echo "gmail-live-smoke: missing: ${missing[*]}"
    if [[ $require_live -eq 1 ]]; then
      exit 2
    fi
    exit 0
  fi
  # The production token refresher reads the client secret from this variable.
  if [[ -n "${BREV_LIVE_GMAIL_CLIENT_SECRET:-}" ]]; then
    export BREV_GOOGLE_OAUTH_CLIENT_SECRET="$BREV_LIVE_GMAIL_CLIENT_SECRET"
  fi
  if [[ $require_settings -eq 1 ]]; then
    export BREV_LIVE_GMAIL_REQUIRE_SETTINGS=1
  fi
fi

WORK_DIR="$(mktemp -d "${TMPDIR:-/tmp}/brev-gmail-live-smoke.XXXXXX")"
CACHE_DIR="${TMPDIR:-/tmp}/brev-gmail-live-smoke-cache"
trap 'rm -rf "$WORK_DIR"' EXIT

mkdir -p "$WORK_DIR/Sources/BrevGmailLiveSmoke" "$CACHE_DIR"
cp "$ROOT/scripts/LiveSmokeScope.swift" "$WORK_DIR/Sources/BrevGmailLiveSmoke/"

cat >"$WORK_DIR/Package.swift" <<EOF
// swift-tools-version: 5.10

import PackageDescription

let package = Package(
    name: "BrevGmailLiveSmoke",
    platforms: [
        .macOS(.v14)
    ],
    dependencies: [
        .package(path: "$ROOT/packages/BrevBackend"),
        .package(path: "$ROOT/packages/BrevGmail")
    ],
    targets: [
        .executableTarget(
            name: "BrevGmailLiveSmoke",
            dependencies: [
                .product(name: "BrevBackend", package: "BrevBackend"),
                .product(name: "BrevGmail", package: "BrevGmail")
            ]
        )
    ]
)
EOF

cat >"$WORK_DIR/Sources/BrevGmailLiveSmoke/main.swift" <<'EOF'
import BrevBackend
import BrevGmail
import Foundation

let settingsScope = "https://www.googleapis.com/auth/gmail.settings.basic"

struct SmokeError: Error, LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

/// Prints step results and keeps credentials and addresses out of the output.
final class Reporter: @unchecked Sendable {
    var failures = 0
    var secrets: [String] = []

    func sanitize(_ text: String) -> String {
        var output = text
        for secret in secrets where !secret.isEmpty {
            output = output.replacingOccurrences(of: secret, with: "<redacted>")
        }
        return output.replacingOccurrences(
            of: "[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+",
            with: "<email>",
            options: .regularExpression
        )
    }

    func pass(_ step: String) { print("PASS \(step)") }
    func skip(_ step: String, _ reason: String) { print("SKIP \(step): \(reason)") }

    func fail(_ step: String, _ message: String) {
        failures += 1
        print("FAIL \(step): \(sanitize(message))")
    }

    func fail(_ step: String, _ error: Error) {
        let detail = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        fail(step, "\(type(of: error)): \(detail)")
    }
}

actor MemoryTokenStore: TokenStore {
    private var tokens: [String: Token] = [:]

    func token(for accountID: String) async -> Token? { tokens[accountID] }
    func setToken(_ token: Token, for accountID: String) async throws { tokens[accountID] = token }
    func clearToken(for accountID: String) async { tokens[accountID] = nil }
}

struct HTTPResult {
    let status: Int
    let data: Data

    var json: [String: Any] {
        (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }
}

func http(_ request: URLRequest) async throws -> HTTPResult {
    let (data, response) = try await URLSession.shared.data(for: request)
    return HTTPResult(status: (response as? HTTPURLResponse)?.statusCode ?? -1, data: data)
}

func formEncode(_ items: [String: String]) -> Data {
    let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )
    let pairs = items.sorted { $0.key < $1.key }.map { key, value in
        "\(key)=\(value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? "")"
    }
    return Data(pairs.joined(separator: "&").utf8)
}

func poll(_ seconds: TimeInterval, every interval: TimeInterval = 3, _ check: () async throws -> Bool) async throws -> Bool {
    let deadline = Date().addingTimeInterval(seconds)
    while true {
        if try await check() { return true }
        if Date() >= deadline { return false }
        try await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000))
    }
}

func run() async -> Int32 {
    let env = ProcessInfo.processInfo.environment
    let reporter = Reporter()
    let clientID = env["BREV_LIVE_GMAIL_CLIENT_ID"] ?? ""
    let clientSecret = env["BREV_LIVE_GMAIL_CLIENT_SECRET"] ?? ""
    let refreshToken = env["BREV_LIVE_GMAIL_REFRESH_TOKEN"] ?? ""
    let requireSettings = env["BREV_LIVE_GMAIL_REQUIRE_SETTINGS"] == "1"
    reporter.secrets = [refreshToken, clientSecret]

    let hex = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    let tag = "Brev Smoke \(hex)"
    let workDir = FileManager.default.temporaryDirectory.appendingPathComponent("brev-gmail-live-smoke-run-\(hex)")
    let processDomain = ProcessInfo.processInfo.processName
    // The production connector keeps its offline mutation queue in UserDefaults.standard.
    UserDefaults.standard.removePersistentDomain(forName: processDomain)
    defer {
        UserDefaults.standard.removePersistentDomain(forName: processDomain)
        try? FileManager.default.removeItem(at: workDir)
    }
    print("Run tag: \(tag)")

    // Fresh access token, granted scopes and identity, as the sign-in flow would hand over.
    var accessToken = ""
    var email = ""
    var subject = ""
    var grantedScopes = Set<String>()
    var expiresAt = Date()
    do {
        var form = [
            "grant_type": "refresh_token",
            "client_id": clientID,
            "refresh_token": refreshToken
        ]
        if !clientSecret.isEmpty { form["client_secret"] = clientSecret }
        var tokenRequest = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        tokenRequest.httpMethod = "POST"
        tokenRequest.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        tokenRequest.httpBody = formEncode(form)
        let refreshed = try await http(tokenRequest)
        guard refreshed.status == 200, let token = refreshed.json["access_token"] as? String else {
            let code = refreshed.json["error"] as? String ?? "unknown"
            throw SmokeError("Google rejected the refresh token (HTTP \(refreshed.status), \(code))")
        }
        accessToken = token
        reporter.secrets.append(token)
        expiresAt = Date().addingTimeInterval(TimeInterval(refreshed.json["expires_in"] as? Int ?? 3000))
        grantedScopes = Set((refreshed.json["scope"] as? String ?? "").split(separator: " ").map(String.init))

        var infoRequest = URLRequest(url: URL(string: "https://openidconnect.googleapis.com/v1/userinfo")!)
        infoRequest.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let info = try await http(infoRequest)
        guard info.status == 200, let sub = info.json["sub"] as? String, let address = info.json["email"] as? String else {
            throw SmokeError("Google user info failed (HTTP \(info.status))")
        }
        subject = sub
        email = address
        reporter.secrets.append(address)
        reporter.pass("refresh access token")
    } catch {
        reporter.fail("refresh access token", error)
        return 1
    }

    let connector = GmailAccountConnector.standard(
        applicationSupportURL: workDir,
        configurationStore: InMemoryGmailAccountConfigurationStore(),
        tokenStore: MemoryTokenStore(),
        googleClientID: clientID,
        relatedConversationConsent: nil,
        attachmentIndexConsent: nil,
        storeCipher: .processEphemeral
    )
    let connected: GmailConnectedAccount
    do {
        connected = try await connector.provision(GoogleOAuthResult(
            accessToken: accessToken,
            refreshToken: refreshToken,
            email: email,
            expiresAt: expiresAt,
            subject: subject,
            grantedScopes: grantedScopes
        ))
        reporter.pass("connect through GmailAccountConnector.standard")
    } catch {
        reporter.fail("connect through GmailAccountConnector.standard", error)
        return 1
    }
    let backend = connected.backend
    let source = MailSourceID(accountID: connected.account.id, mailboxID: connected.account.id)

    func gmailRaw(_ method: String, _ path: String) async throws -> HTTPResult {
        var request = URLRequest(url: URL(string: "https://gmail.googleapis.com/gmail/v1/users/me" + path)!)
        request.httpMethod = method
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        return try await http(request)
    }

    func serverLabels() async throws -> [(id: String, name: String)] {
        let response = try await gmailRaw("GET", "/labels")
        guard response.status == 200 else { throw SmokeError("labels.list answered HTTP \(response.status)") }
        let labels = response.json["labels"] as? [[String: Any]] ?? []
        return labels.compactMap { label in
            guard let id = label["id"] as? String, let name = label["name"] as? String else { return nil }
            return (id, name)
        }
    }

    func serverMessageLabelIDs(_ messageID: String) async throws -> Set<String> {
        let response = try await gmailRaw("GET", "/messages/\(messageID)?format=minimal")
        guard response.status == 200 else { throw SmokeError("messages.get answered HTTP \(response.status)") }
        return Set(response.json["labelIds"] as? [String] ?? [])
    }

    @discardableResult
    func step(_ name: String, _ body: () async throws -> Void) async -> Bool {
        do {
            try await body()
            reporter.pass(name)
            return true
        } catch {
            reporter.fail(name, error)
            return false
        }
    }

    var parentFolderID: String?
    var childFolderID: String?
    var draftLocalID: String?
    var draftRemoteID: String?
    var messageID: String?
    let mailSubject = "\(tag) mail"
    let filterAddress = "brev-smoke-\(hex)@example.invalid"
    let blockAddress = "brev-smoke-block-\(hex)@example.invalid"
    var folders: [Folder] = []

    // 1. Folders and labels load.
    await step("folders and labels load") {
        folders = try await backend.folders()
        guard folders.contains(where: { $0.role == .inbox }) else { throw SmokeError("no Inbox folder") }
        let labels = try await backend.labelCatalog(for: source)
        guard !labels.isEmpty else { throw SmokeError("label catalog is empty") }
    }
    let inbox = folders.first { $0.role == .inbox }
    let trash = folders.first { $0.role == .trash }

    // 2. Send-as list.
    await step("send-as list is not empty") {
        guard try await !backend.listAliases().isEmpty else { throw SmokeError("no send-as aliases") }
    }

    // 3. Folder-level rename/delete can cascade to labels this run never created.
    let created = await step("labels: create top-level and nested") {
        let parent = try await backend.createFolder(name: tag, parentID: nil)
        parentFolderID = parent.id
        let child = try await backend.createFolder(name: "Child", parentID: parent.id)
        childFolderID = child.id
        let labels = try await serverLabels()
        guard labels.contains(where: { $0.id == parent.id && $0.name == tag }),
              labels.contains(where: { $0.id == child.id && $0.name == "\(tag)/Child" }) else {
            throw SmokeError("Gmail does not list the created labels")
        }
    }
    if created, let childID = childFolderID, let parentID = parentFolderID {
        await step("labels: rename nested") {
            _ = try await backend.renameLabel(id: childID, name: "Renamed", sourceID: source)
            guard try await serverLabels().contains(where: { $0.id == childID && $0.name == "\(tag)/Renamed" }) else {
                throw SmokeError("Gmail does not show the renamed label")
            }
        }
        await step("labels: delete nested and parent by ID") {
            try await backend.deleteLabel(id: childID, sourceID: source)
            childFolderID = nil
            try await backend.deleteLabel(id: parentID, sourceID: source)
            parentFolderID = nil
            guard try await !serverLabels().contains(where: { $0.id == childID || $0.id == parentID }) else {
                throw SmokeError("a label of this run is still on the server")
            }
        }
    } else {
        reporter.skip("labels: rename and delete", "labels were not created")
    }

    // 4. Send to the account's own address and wait for Inbox delivery.
    if let inbox {
        await step("send to self arrives in Inbox") {
            var draft = Draft(id: UUID().uuidString, to: [Correspondent(email: email)], subject: mailSubject)
            draft.htmlBody = "<p>Brev live smoke \(hex)</p>"
            let result = try await backend.send(draft: draft)
            guard let sentID = result.sentMessageID, !sentID.isEmpty else { throw SmokeError("send returned no message ID") }
            let arrived = try await poll(90) {
                try await backend.refresh(folder: inbox)
                let page = try await backend.messages(in: inbox, pageToken: nil)
                return page.headers.contains {
                    GmailSmokeScope.isDelivery(id: $0.id, subject: $0.subject, sentID: sentID, expectedSubject: mailSubject)
                }
            }
            guard arrived else { throw SmokeError("message not in Inbox after 90 s") }
            messageID = sentID
        }
    } else {
        reporter.fail("send to self arrives in Inbox", "no Inbox folder")
    }

    // 5. Draft save and delete.
    await step("draft: save then delete") {
        var draft = Draft(id: UUID().uuidString, to: [Correspondent(email: email)], subject: "\(tag) draft")
        draft.htmlBody = "<p>Brev live smoke draft \(hex)</p>"
        let saved = try await backend.save(draft: draft)
        draftLocalID = saved.id
        guard let remoteID = saved.remoteID else { throw SmokeError("saved draft has no remote ID") }
        draftRemoteID = remoteID
        guard try await gmailRaw("GET", "/drafts/\(remoteID)").status == 200 else {
            throw SmokeError("Gmail does not list the saved draft")
        }
        try await backend.discard(draftID: saved.id)
        draftLocalID = nil
        guard try await gmailRaw("GET", "/drafts/\(remoteID)").status == 404 else {
            throw SmokeError("the draft still exists after delete")
        }
        draftRemoteID = nil
    }

    // 6 and 7. Junk, not junk, Trash.
    if let messageID {
        await step("report junk moves the message to Spam") {
            try await backend.setJunk(true, for: [messageID])
            let moved = try await poll(30, every: 2) {
                let labels = try await serverMessageLabelIDs(messageID)
                return labels.contains("SPAM") && !labels.contains("INBOX")
            }
            guard moved else { throw SmokeError("message is not in Spam") }
        }
        await step("not junk returns the message to Inbox") {
            try await backend.setJunk(false, for: [messageID])
            let moved = try await poll(30, every: 2) {
                let labels = try await serverMessageLabelIDs(messageID)
                return labels.contains("INBOX") && !labels.contains("SPAM")
            }
            guard moved else { throw SmokeError("message is not back in Inbox") }
        }
        if let trash {
            await step("move to Trash") {
                try await backend.move(messageIDs: [messageID], to: trash)
                let moved = try await poll(30, every: 2) { try await serverMessageLabelIDs(messageID).contains("TRASH") }
                guard moved else { throw SmokeError("message is not in Trash") }
            }
        } else {
            reporter.fail("move to Trash", "no Trash folder")
        }
    } else {
        for name in ["report junk moves the message to Spam", "not junk returns the message to Inbox", "move to Trash"] {
            reporter.skip(name, "the sent message never reached Inbox")
        }
    }

    // 8 and 9. Exercise the sender filter without moving existing mail to Spam.
    let rules = backend.extensionService(ServerRuleManaging.self)
    var pendingRuleIDs = Set<String>()
    let ruleStepNames = [
        "rules: list", "rules: create filter and list it", "rules: delete filter",
        "sender filter: create and list", "sender filter: delete"
    ]
    if !grantedScopes.contains(settingsScope) {
        for name in ruleStepNames {
            if requireSettings {
                reporter.fail(name, "the grant lacks gmail.settings.basic")
            } else {
                reporter.skip(name, "the grant lacks gmail.settings.basic")
            }
        }
    } else if let rules {
        func deleteRule(_ id: String) async throws {
            try await rules.deleteServerRule(id: id, sourceID: source)
            pendingRuleIDs.remove(id)
            guard try await !rules.serverRules(for: source).contains(where: { $0.id == id }) else {
                throw SmokeError("the filter is still listed")
            }
        }
        var existingIDs: Set<String>?
        await step("rules: list") { existingIDs = try await Set(rules.serverRules(for: source).map(\.id)) }
        var createdRuleID: String?
        await step("rules: create filter and list it") {
            let newID = UUID().uuidString
            guard let existingIDs, !existingIDs.contains(newID) else { throw SmokeScopeError.unverifiedTarget }
            let saved = try await rules.saveServerRule(
                ServerRule(
                    id: newID, name: tag, isEnabled: true,
                    conditions: [.senderContains(filterAddress)], actions: [.archive]
                ),
                sourceID: source
            )
            guard !saved.id.isEmpty, !existingIDs.contains(saved.id) else { throw SmokeScopeError.unverifiedTarget }
            pendingRuleIDs.insert(saved.id)
            createdRuleID = saved.id
            guard try await rules.serverRules(for: source).contains(where: {
                $0.id == saved.id && $0.conditions == [.senderContains(filterAddress)] && $0.actions == [.archive]
            }) else {
                throw SmokeError("the created filter is not listed")
            }
        }
        if let createdRuleID {
            await step("rules: delete filter") { try await deleteRule(createdRuleID) }
        } else {
            reporter.skip("rules: delete filter", "no filter was created")
        }
        var blockRuleID: String?
        await step("sender filter: create and list") {
            let before = try await Set(rules.serverRules(for: source).map(\.id))
            let newID = UUID().uuidString
            guard !before.contains(newID) else { throw SmokeScopeError.unverifiedTarget }
            let saved = try await rules.saveServerRule(
                ServerRule(
                    id: newID, name: tag, isEnabled: true,
                    conditions: [.senderContains(blockAddress)], actions: [.archive, .delete]
                ),
                sourceID: source
            )
            let matching = try await rules.serverRules(for: source).filter {
                $0.conditions == [.senderContains(blockAddress)] && $0.actions == [.archive, .delete]
            }.map(\.id)
            let id = try GmailSmokeScope.newBlockID(existing: before, matching: matching)
            guard id == saved.id else { throw SmokeScopeError.unverifiedTarget }
            pendingRuleIDs.insert(id)
            blockRuleID = id
        }
        if let blockRuleID {
            await step("sender filter: delete") { try await deleteRule(blockRuleID) }
        } else {
            reporter.skip("sender filter: delete", "no sender filter was confirmed")
        }
    } else {
        reporter.fail("rules: list", "the backend offers no server rule service")
    }

    // 10. Vacation responder: read only.
    if let autoReply = backend.extensionService(AutoReplyManaging.self) {
        await step("vacation responder: read") {
            _ = try await autoReply.vacationResponderSettings(for: source)
        }
    } else {
        reporter.fail("vacation responder: read", "the backend offers no auto-reply service")
    }

    // Cleanup only IDs captured by this run. Never rediscover targets by name or sender.
    var cleanupFailed = false
    func cleanup(_ name: String, _ body: () async throws -> Void) async {
        do { try await body() } catch {
            cleanupFailed = true
            reporter.fail("cleanup \(name)", error)
        }
    }
    if let draftLocalID {
        await cleanup("draft") { try await backend.discard(draftID: draftLocalID) }
    } else if let draftRemoteID {
        await cleanup("draft") { _ = try await gmailRaw("DELETE", "/drafts/\(draftRemoteID)") }
    }
    if let rules {
        for id in pendingRuleIDs {
            await cleanup("filter") { try await rules.deleteServerRule(id: id, sourceID: source) }
        }
    }
    for id in [childFolderID, parentFolderID].compactMap({ $0 }) {
        await cleanup("label") { try await backend.deleteLabel(id: id, sourceID: source) }
    }
    await backend.disconnect()
    if !cleanupFailed { reporter.pass("cleanup") }

    if reporter.failures == 0 {
        print("gmail-live-smoke: OK")
        return 0
    }
    print("gmail-live-smoke: \(reporter.failures) step(s) failed")
    return 1
}

exit(await run())
EOF

if [[ $compile_only -eq 1 ]]; then
  swift build \
    --package-path "$WORK_DIR" \
    --scratch-path "$CACHE_DIR"
  echo "gmail-live-smoke: compile check OK"
else
  swift run \
    --package-path "$WORK_DIR" \
    --scratch-path "$CACHE_DIR" \
    BrevGmailLiveSmoke
fi
