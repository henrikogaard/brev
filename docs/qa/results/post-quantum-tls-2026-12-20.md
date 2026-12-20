# Post-Quantum TLS Loopback Capture & Negotiation Evidence (#401)

- **Date:** 2026-12-20
- **Source:** `chore/backlog-qa-closeout` on `main` `73ef107c` (`PostQuantumTLSProbeTests.swift`)
- **Host:** `macmini-devbox` (Apple Silicon, macOS 27.0, Xcode 27.2, Homebrew OpenSSL 4.1.0 — fallback while `studio-devbox` ran another session's heavy job)
- **Transports exercised:**
  - Implicit TLS (IMAP 993 / SMTP 465): `NWConnectionSocketTransport` (Network.framework `NWProtocolTLS`)
  - STARTTLS (IMAP 143 / SMTP 587): `URLSessionStreamSocketTransport` (`URLSessionStreamTask.startSecureConnection()`)
- **Methodology:** Local loopback OpenSSL 4.1.0 `s_server -trace` behind a raw TCP wire-capture harness writing standard libpcap `.pcap` captures and parsing TLS `ClientHello` (`supported_groups` ext `0x000a`, `key_share` ext `0x0033`) and `ServerHello` (`key_share` ext `0x0033`) directly from the wire bytes. Driven by `BREV_PQ_TLS_PROBE=1 swift test --package-path packages/BrevBackend --filter PostQuantumTLSProbe` (4/4 probe tests passed in both PQ and classical modes). All ephemeral certificates, keys, and `.pcap` files remained local and were deleted after capture.

## 1. Post-quantum server (`openssl s_server -groups X25519MLKEM768`)

| Path | Transport | ClientHello `supported_groups` (order) | ClientHello `key_share` | ServerHello `key_share` selected | Cipher | Handshake result (untrusted test cert) |
|---|---|---|---|---|---|---|
| IMAP implicit (`993`) | `NWConnectionSocketTransport` | GREASE, `X25519MLKEM768 (0x11ec)`, `x25519`, `P-256`, `P-384`, `P-521` | `X25519MLKEM768 (0x11ec)` (1,216 B), `x25519` (32 B) | **`X25519MLKEM768 (0x11ec)`** (1,120 B) | `TLS_AES_256_GCM_SHA384` (`0x1302`) | Rejected untrusted cert cleanly (`NWError -9813`) |
| SMTP implicit (`465`) | `NWConnectionSocketTransport` | GREASE, `X25519MLKEM768 (0x11ec)`, `x25519`, `P-256`, `P-384`, `P-521` | `X25519MLKEM768 (0x11ec)` (1,216 B), `x25519` (32 B) | **`X25519MLKEM768 (0x11ec)`** (1,120 B) | `TLS_AES_256_GCM_SHA384` (`0x1302`) | Rejected untrusted cert cleanly (`NWError -9813`) |
| IMAP STARTTLS (`143`) | `URLSessionStreamSocketTransport` | GREASE, `X25519MLKEM768 (0x11ec)`, `x25519`, `P-256`, `P-384`, `P-521` | `X25519MLKEM768 (0x11ec)` (1,216 B), `x25519` (32 B) | **`X25519MLKEM768 (0x11ec)`** (1,120 B) | `TLS_AES_256_GCM_SHA384` (`0x1302`) | Completed upgrade and failed closed on untrusted cert |
| SMTP STARTTLS (`587`) | `URLSessionStreamSocketTransport` | GREASE, `X25519MLKEM768 (0x11ec)`, `x25519`, `P-256`, `P-384`, `P-521` | `X25519MLKEM768 (0x11ec)` (1,216 B), `x25519` (32 B) | **`X25519MLKEM768 (0x11ec)`** (1,120 B) | `TLS_AES_256_GCM_SHA384` (`0x1302`) | Completed upgrade and failed closed on untrusted cert |

## 2. Classical-only server (`openssl s_server -groups X25519:P-256`)

| Path | Transport | ClientHello offers `X25519MLKEM768` + `x25519` | ServerHello `key_share` selected | Cipher |
|---|---|---|---|---|
| IMAP implicit (`993`) | `NWConnectionSocketTransport` | Yes (`0x11ec` 1,216 B + `0x001d` 32 B) | **`x25519 (0x001d)`** (32 B, no HRR) | `TLS_AES_256_GCM_SHA384` (`0x1302`) |
| SMTP implicit (`465`) | `NWConnectionSocketTransport` | Yes (`0x11ec` 1,216 B + `0x001d` 32 B) | **`x25519 (0x001d)`** (32 B, no HRR) | `TLS_AES_256_GCM_SHA384` (`0x1302`) |
| IMAP STARTTLS (`143`) | `URLSessionStreamSocketTransport` | Yes (`0x11ec` 1,216 B + `0x001d` 32 B) | **`x25519 (0x001d)`** (32 B, no HRR) | `TLS_AES_256_GCM_SHA384` (`0x1302`) |
| SMTP STARTTLS (`587`) | `URLSessionStreamSocketTransport` | Yes (`0x11ec` 1,216 B + `0x001d` 32 B) | **`x25519 (0x001d)`** (32 B, no HRR) | `TLS_AES_256_GCM_SHA384` (`0x1302`) |

## 3. iOS 27.2 Simulator loopback capture & trusted login/sync (`studio-devbox`)

- **Date:** 2026-12-20
- **Source:** `main` `d564e0bd` (`PostQuantumTLSProbeTests.swift`)
- **Host & Simulator:** `studio-devbox` (Apple Silicon, macOS 27.3, Xcode 27.2, `iPhone 18 Pro` iOS 27.2 Simulator `arm64-apple-ios17.0-simulator`, Homebrew OpenSSL 4.1.1)
- **Methodology:**
  - **Untrusted PQ wire capture:** `TEST_RUNNER_BREV_PQ_TLS_PROBE=1` against local loopback OpenSSL 4.1.1 (`-groups X25519MLKEM768`) on all 4 ports (`993`, `465`, `143`, `587`).
  - **Trusted login/sync passes (classical & PQ):** Installed an ephemeral loopback CA into the iOS Simulator keychain only (`xcrun simctl keychain <UDID> add-root-cert`, zero macOS host keychain edits) and ran `TEST_RUNNER_BREV_PQ_TLS_PROBE=1 TEST_RUNNER_BREV_PQ_TLS_LOGIN_SYNC=1` across `trustedImplicitIMAPLoginSync`, `trustedStartTLSIMAPLoginSync`, `trustedImplicitSMTPValidate`, and `trustedStartTLSSMTPValidate`. Reset the simulator keychain immediately afterward (`xcrun simctl keychain <UDID> reset`) and deleted all ephemeral keys, certs, and `.pcap` captures.

| Pass / Server Groups | Path | Transport | ClientHello `supported_groups` + `key_share` | ServerHello `key_share` selected | Cipher | Protocol result |
|---|---|---|---|---|---|---|
| Untrusted PQ (`X25519MLKEM768`) | IMAP implicit (`993`) | `NWConnectionSocketTransport` | GREASE, `X25519MLKEM768 (0x11ec)` (1,216 B), `x25519 (0x001d)` (32 B), P-256/384/521 | **`X25519MLKEM768 (0x11ec)`** (1,120 B) | `TLS_AES_256_GCM_SHA384` (`0x1302`) | Failed closed on untrusted cert (`4/4` pass) |
| Untrusted PQ (`X25519MLKEM768`) | SMTP implicit (`465`) | `NWConnectionSocketTransport` | Same (`0x11ec` + `0x001d`) | **`X25519MLKEM768 (0x11ec)`** (1,120 B) | `TLS_AES_256_GCM_SHA384` (`0x1302`) | Failed closed on untrusted cert (`4/4` pass) |
| Untrusted PQ (`X25519MLKEM768`) | IMAP STARTTLS (`143`) | `URLSessionStreamSocketTransport` | Same (`0x11ec` + `0x001d`) | **`X25519MLKEM768 (0x11ec)`** (1,120 B) | `TLS_AES_256_GCM_SHA384` (`0x1302`) | Upgraded + failed closed on untrusted cert (`4/4` pass) |
| Untrusted PQ (`X25519MLKEM768`) | SMTP STARTTLS (`587`) | `URLSessionStreamSocketTransport` | Same (`0x11ec` + `0x001d`) | **`X25519MLKEM768 (0x11ec)`** (1,120 B) | `TLS_AES_256_GCM_SHA384` (`0x1302`) | Upgraded + failed closed on untrusted cert (`4/4` pass) |
| Trusted Classical (`X25519:P-256`) | IMAP implicit (`993`) | `NWConnectionSocketTransport` | Offers `0x11ec` + `0x001d` | **`x25519 (0x001d)`** (32 B, no HRR) | `TLS_AES_256_GCM_SHA384` (`0x1302`) | **Pass** (0.183 s): `LOGIN`, `LIST`, `SELECT`, `FETCH` (`ENVELOPE`) synced inbox |
| Trusted Classical (`X25519:P-256`) | IMAP STARTTLS (`143`) | `URLSessionStreamSocketTransport` | Offers `0x11ec` + `0x001d` | **`x25519 (0x001d)`** (32 B, no HRR) | `TLS_AES_256_GCM_SHA384` (`0x1302`) | **Pass** (0.209 s): `STARTTLS`, `LOGIN`, `LIST`, `SELECT`, `FETCH` synced inbox |
| Trusted Classical (`X25519:P-256`) | SMTP implicit (`465`) | `NWConnectionSocketTransport` | Offers `0x11ec` + `0x001d` | **`x25519 (0x001d)`** (32 B, no HRR) | `TLS_AES_256_GCM_SHA384` (`0x1302`) | **Pass** (0.100 s): `EHLO` + `AUTH PLAIN` credential validation |
| Trusted Classical (`X25519:P-256`) | SMTP STARTTLS (`587`) | `URLSessionStreamSocketTransport` | Offers `0x11ec` + `0x001d` | **`x25519 (0x001d)`** (32 B, no HRR) | `TLS_AES_256_GCM_SHA384` (`0x1302`) | **Pass** (0.143 s): `EHLO` + `STARTTLS` + `AUTH PLAIN` validation |
| Trusted PQ (`X25519MLKEM768`) | IMAP implicit (`993`) & STARTTLS (`143`) | `NWConnectionSocketTransport` / `URLSessionStreamSocketTransport` | Offers `0x11ec` + `0x001d` | **`X25519MLKEM768 (0x11ec)`** (1,120 B) | `TLS_AES_256_GCM_SHA384` (`0x1302`) | **Pass** (`4/4` suite): full `LOGIN`, `LIST`, `SELECT`, `FETCH` inbox sync |
| Trusted PQ (`X25519MLKEM768`) | SMTP implicit (`465`) & STARTTLS (`587`) | `NWConnectionSocketTransport` / `URLSessionStreamSocketTransport` | Offers `0x11ec` + `0x001d` | **`X25519MLKEM768 (0x11ec)`** (1,120 B) | `TLS_AES_256_GCM_SHA384` (`0x1302`) | **Pass** (`4/4` suite): `EHLO` + `AUTH PLAIN` credential validation |

## 4. Existing transport suites & status

- `swift test --package-path packages/BrevBackend` (GitHub Actions CI `test (BrevBackend)` on `main` `d564e0bd`, plus local `studio-devbox`/`macmini-devbox` runs): all `NetworkIMAPSessionTransport`, `NetworkSMTPSessionTransport`, `IMAPSessionClient`, `SMTPSessionClient`, and `PostQuantumTLSProbeTests` suites pass.
- **Status on #401:** All 9/9 acceptance items (macOS implicit TLS + STARTTLS PQ captures, PQ negotiation, trusted classical `-groups X25519:P-256` login/sync on both paths, iOS 27.2 Simulator implicit TLS + STARTTLS PQ and trusted passes, SDK visibility note, privacy doc, S/MIME correction, and `CHANGELOG.md`/`WORKLOG.md`) are verified.
