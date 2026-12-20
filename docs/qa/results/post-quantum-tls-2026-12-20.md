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

## 3. Existing transport suites & remaining gaps

- `swift test --package-path packages/BrevBackend`: 1,313/1,316 passed over headless SSH (all `NetworkIMAPSessionTransport`, `NetworkSMTPSessionTransport`, `IMAPSessionClient`, `SMTPSessionClient`, and `PostQuantumTLSProbeTests` suites passed; the 3 failures were macOS login-keychain tests hitting `errSecInteractionNotAllowed` `-25308` on a locked SSH keychain).
- **Still open on #401:**
  - Full authenticated IMAP/SMTP login + sync against a trusted-certificate classical-only server (`-groups X25519:P-256`) and PQ server (requires console CA trust or an external CA-signed classical IMAP/SMTP fixture).
  - Repeating the implicit TLS and STARTTLS probes once on an iOS 26+ simulator or device.
