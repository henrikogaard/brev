/*
 Brev - Mail Client for macOS and iOS
 Copyright (c) 2026 Brev contributors

 Permission is hereby granted, free of charge, to any person obtaining a copy
 of this software and associated documentation files (the "Software"), to deal
 in the Software without restriction, including without limitation the rights
 to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
 copies of the Software, and to permit persons to whom the Software is
 furnished to do so, subject to the conditions in the LICENSE file.
 */

@testable import BrevBackend
import Foundation
import Testing

// MARK: - Post-quantum TLS probe (opt-in, #401)

/// Drives Brev's real mail socket transports against local loopback TLS
/// servers so the server's handshake trace shows which key-exchange groups the
/// ClientHello offers and which group the server selected.
///
/// Skipped unless `BREV_PQ_TLS_PROBE=1`. CI never sets it, so CI needs no
/// OpenSSL 3.5+. The assertion that matters lives in the server trace, not here:
/// these tests only open the connection and attempt the handshake.
///
/// How to run (macOS 26+ or iOS 26+, OpenSSL 3.5+ such as Homebrew `openssl@4`):
///
/// 1. Make a throwaway self-signed certificate in a scratch directory:
///    `openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes
///    -keyout key.pem -out cert.pem -days 1 -subj /CN=localhost`
/// 2. Implicit TLS: `openssl s_server -accept 127.0.0.1:19993 -cert cert.pem
///    -key key.pem -groups X25519MLKEM768 -trace -www -naccept 1`
///    (use `-groups X25519:P-256` for a classical-only server).
/// 3. STARTTLS: run a second `s_server` on another port and put a plaintext
///    front in front of it that answers the IMAP or SMTP greeting and
///    `STARTTLS`, then relays raw bytes to that `s_server`.
/// 4. `BREV_PQ_TLS_PROBE=1 BREV_PQ_TLS_IMPLICIT_PORT=19993
///    BREV_PQ_TLS_IMAP_STARTTLS_PORT=19143 BREV_PQ_TLS_SMTP_STARTTLS_PORT=19587
///    swift test --package-path packages/BrevBackend --filter PostQuantumTLSProbe`
/// 5. In the `s_server` trace, read `supported_groups` and `key_share` in the
///    ClientHello and the `key_share` group in the ServerHello. `X25519MLKEM768`
///    is group 4588 (0x11EC).
///
/// The self-signed certificate fails Brev's trust evaluation after the
/// ServerHello, so each test expects the handshake to end in an error. The group
/// has already been chosen by then. Do not trust the throwaway certificate.
@Suite("PostQuantumTLSProbe")
struct PostQuantumTLSProbeTests {
    private static var host: String {
        ProcessInfo.processInfo.environment["BREV_PQ_TLS_HOST"] ?? "127.0.0.1"
    }

    private static func port(_ name: String) -> UInt16? {
        let environment = ProcessInfo.processInfo.environment
        guard environment["BREV_PQ_TLS_PROBE"] == "1", let raw = environment[name] else { return nil }
        return UInt16(raw)
    }

    private static var loginSyncEnabled: Bool {
        ProcessInfo.processInfo.environment["BREV_PQ_TLS_LOGIN_SYNC"] == "1"
    }

    @Test(
        "implicit TLS handshake reaches the probe server (IMAP 993)",
        .enabled(if: port("BREV_PQ_TLS_IMPLICIT_PORT") != nil)
    )
    func implicitTLS() async throws {
        let port = try #require(Self.port("BREV_PQ_TLS_IMPLICIT_PORT"))
        try await probeImplicitTLS(port: port, label: "IMAP implicit")
    }

    @Test(
        "implicit TLS handshake reaches the probe server (SMTP 465)",
        .enabled(if: port("BREV_PQ_TLS_IMPLICIT_SMTP_PORT") != nil)
    )
    func implicitSMTPProbe() async throws {
        let port = try #require(Self.port("BREV_PQ_TLS_IMPLICIT_SMTP_PORT"))
        try await probeImplicitTLS(port: port, label: "SMTP implicit")
    }

    @Test(
        "IMAP STARTTLS upgrade reaches the probe server",
        .enabled(if: port("BREV_PQ_TLS_IMAP_STARTTLS_PORT") != nil)
    )
    func imapStartTLS() async throws {
        let port = try #require(Self.port("BREV_PQ_TLS_IMAP_STARTTLS_PORT"))
        try await probeStartTLS(port: port, commands: ["a1 STARTTLS\r\n"], ready: "a1 OK")
    }

    @Test(
        "SMTP STARTTLS upgrade reaches the probe server",
        .enabled(if: port("BREV_PQ_TLS_SMTP_STARTTLS_PORT") != nil)
    )
    func smtpStartTLS() async throws {
        let port = try #require(Self.port("BREV_PQ_TLS_SMTP_STARTTLS_PORT"))
        try await probeStartTLS(port: port, commands: ["EHLO probe\r\n", "STARTTLS\r\n"], ready: "220 ")
    }

    @Test(
        "implicit TLS IMAP login and folder/inbox sync succeeds against a trusted test server",
        .enabled(if: loginSyncEnabled && port("BREV_PQ_TLS_TRUSTED_IMPLICIT_IMAP_PORT") != nil)
    )
    func trustedImplicitIMAPLoginSync() async throws {
        let port = try #require(Self.port("BREV_PQ_TLS_TRUSTED_IMPLICIT_IMAP_PORT"))
        try await runIMAPLoginAndSync(port: port, tlsMode: .implicit)
    }

    @Test(
        "STARTTLS IMAP login and folder/inbox sync succeeds against a trusted test server",
        .enabled(if: loginSyncEnabled && port("BREV_PQ_TLS_TRUSTED_STARTTLS_IMAP_PORT") != nil)
    )
    func trustedStartTLSIMAPLoginSync() async throws {
        let port = try #require(Self.port("BREV_PQ_TLS_TRUSTED_STARTTLS_IMAP_PORT"))
        try await runIMAPLoginAndSync(port: port, tlsMode: .startTLS)
    }

    @Test(
        "implicit TLS SMTP credential validation succeeds against a trusted test server",
        .enabled(if: loginSyncEnabled && port("BREV_PQ_TLS_TRUSTED_IMPLICIT_SMTP_PORT") != nil)
    )
    func trustedImplicitSMTPValidate() async throws {
        let port = try #require(Self.port("BREV_PQ_TLS_TRUSTED_IMPLICIT_SMTP_PORT"))
        try await runSMTPValidate(port: port, tlsMode: .implicit)
    }

    @Test(
        "STARTTLS SMTP credential validation succeeds against a trusted test server",
        .enabled(if: loginSyncEnabled && port("BREV_PQ_TLS_TRUSTED_STARTTLS_SMTP_PORT") != nil)
    )
    func trustedStartTLSSMTPValidate() async throws {
        let port = try #require(Self.port("BREV_PQ_TLS_TRUSTED_STARTTLS_SMTP_PORT"))
        try await runSMTPValidate(port: port, tlsMode: .startTLS)
    }

    private func probeImplicitTLS(port: UInt16, label: String) async throws {
        let socket = MailSocketConnectionFactory.make(host: Self.host, port: port, tlsMode: .implicit)
        defer { Task { await socket.close() } }
        let error = await #expect(throws: MailSocketError.self) { try await socket.connect() }
        print("PQ probe \(label): handshake ended with \(String(describing: error))")
        // After the 30 s connect timeout, the error names the rejected certificate.
        let plainTimeout = MailSocketError.connectionFailed(
            NWConnectionSocketTransport.timeoutReason(lastWaitingError: nil)
        )
        #expect(error != plainTimeout)
    }

    /// Reads the greeting, sends each plaintext command, checks that the last
    /// reply starts with `ready`, then upgrades the same stream to TLS.
    private func probeStartTLS(port: UInt16, commands: [String], ready: String) async throws {
        let socket = MailSocketConnectionFactory.make(host: Self.host, port: port, tlsMode: .starttls)
        defer { Task { await socket.close() } }
        try await socket.connect()
        _ = try await socket.read(maxLength: 4096)
        var reply = ""
        for command in commands {
            try await socket.write(Data(command.utf8))
            reply = try await String(decoding: socket.read(maxLength: 4096), as: UTF8.self)
        }
        #expect(reply.hasPrefix(ready))
        let transport = try #require(socket as? URLSessionStreamSocketTransport)
        // A rejected certificate must end in an error. Before #401 the upgrade waited forever.
        let error = await #expect(throws: MailSocketError.self) { try await transport.upgradeToTLS() }
        print("PQ probe STARTTLS: handshake ended with \(String(describing: error))")
    }

    private func runIMAPLoginAndSync(port: UInt16, tlsMode: MailServerTLSMode) async throws {
        let config = Self.accountConfiguration(imapPort: port, imapTLS: tlsMode, smtpPort: 465, smtpTLS: .implicit)
        let credential = Self.testCredential()
        let client = IMAPSessionClient(
            transport: NetworkIMAPSessionTransport(),
            responseTimeoutNanoseconds: 15_000_000_000
        )
        let folders = try await client.loginAndListFolders(configuration: config, credential: credential)
        #expect(folders.contains { $0.path.caseInsensitiveCompare("INBOX") == .orderedSame })
        let page = try await client.loginAndListMessages(
            configuration: config,
            credential: credential,
            folderPath: "INBOX",
            limit: 10
        )
        #expect(!page.messages.isEmpty)
        await client.disconnect()
    }

    private func runSMTPValidate(port: UInt16, tlsMode: MailServerTLSMode) async throws {
        let config = Self.accountConfiguration(imapPort: 993, imapTLS: .implicit, smtpPort: port, smtpTLS: tlsMode)
        let credential = Self.testCredential()
        let client = SMTPSessionClient(
            transport: NetworkSMTPSessionTransport(),
            responseTimeoutNanoseconds: 15_000_000_000
        )
        try await client.loginAndValidateCredentials(configuration: config, credential: credential)
    }

    private static func accountConfiguration(
        imapPort: UInt16,
        imapTLS: MailServerTLSMode,
        smtpPort: UInt16,
        smtpTLS: MailServerTLSMode
    ) -> IMAPAccountConfiguration {
        IMAPAccountConfiguration(
            accountID: "pq-tls-probe",
            emailAddress: "probe@brev.test",
            displayName: "PQ Probe",
            incoming: MailServerSettings(kind: .imap, host: host, port: imapPort, tlsMode: imapTLS),
            outgoing: MailServerSettings(kind: .smtp, host: host, port: smtpPort, tlsMode: smtpTLS),
            credentialID: "pq-tls-probe"
        )
    }

    private static func testCredential() -> MailAccountCredential {
        MailAccountCredential(
            incomingUsername: "probe@brev.test",
            outgoingUsername: "probe@brev.test",
            secret: "probe-test-secret",
            authentication: .password
        )
    }
}
