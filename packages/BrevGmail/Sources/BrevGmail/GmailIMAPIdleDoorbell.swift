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

import BrevBackend
import Foundation
#if canImport(Network)
import Network
#endif

/// Emits lightweight wake signals whenever the remote Gmail mailbox changes.
public protocol GmailLiveWakeDoorbell: Sendable {
    /// Returns an `AsyncStream` that yields whenever a remote Inbox change is observed.
    func wakeEvents() -> AsyncStream<Void>
}

/// Live-sync cadence and optional IMAP `IDLE` doorbell configuration for `GmailAPIBackend`.
public struct GmailLiveSyncConfiguration: Sendable {
    /// Whether live foreground delta sync is enabled when subscribers are attached.
    public let isEnabled: Bool
    /// Active REST `history.list` polling interval when no IMAP `IDLE` doorbell is running.
    public let activePollInterval: TimeInterval
    /// Companion `history.list` sweep interval while an IMAP `IDLE` doorbell is connected.
    public let doorbellCompanionInterval: TimeInterval
    /// Coalescing window applied to bursts of doorbell wake signals before reconciling.
    public let wakeCoalesceDelay: TimeInterval
    /// Upper bound for exponential backoff after consecutive transient sync errors.
    public let maxBackoffInterval: TimeInterval
    /// Evaluates whether the user's fetch schedule permits automatic live sync.
    public let isAutomaticModeEnabled: @Sendable () -> Bool
    /// Evaluates whether the device-local opt-in Gmail IMAP `IDLE` doorbell is enabled.
    public let isInstantPushEnabled: @Sendable () -> Bool
    /// Builds a wake doorbell when opt-in instant Gmail push is active.
    public let doorbellFactory: (@Sendable () -> any GmailLiveWakeDoorbell)?
    /// Notification names observed to react immediately to schedule or opt-in toggles.
    public let preferenceChangeNotificationNames: [Notification.Name]

    /// Disables automatic live sync loops (default for isolated unit tests).
    public static let disabled = GmailLiveSyncConfiguration(
        isEnabled: false,
        activePollInterval: 20,
        doorbellCompanionInterval: 120,
        wakeCoalesceDelay: 0.5,
        maxBackoffInterval: 900,
        isAutomaticModeEnabled: { false },
        isInstantPushEnabled: { false },
        doorbellFactory: nil,
        preferenceChangeNotificationNames: []
    )

    /// Creates a live-sync configuration for connected Gmail accounts.
    public init(
        isEnabled: Bool,
        activePollInterval: TimeInterval = 20,
        doorbellCompanionInterval: TimeInterval = 120,
        wakeCoalesceDelay: TimeInterval = 0.5,
        maxBackoffInterval: TimeInterval = 900,
        isAutomaticModeEnabled: @escaping @Sendable () -> Bool,
        isInstantPushEnabled: @escaping @Sendable () -> Bool,
        doorbellFactory: (@Sendable () -> any GmailLiveWakeDoorbell)? = nil,
        preferenceChangeNotificationNames: [Notification.Name] = []
    ) {
        self.isEnabled = isEnabled
        self.activePollInterval = activePollInterval
        self.doorbellCompanionInterval = doorbellCompanionInterval
        self.wakeCoalesceDelay = wakeCoalesceDelay
        self.maxBackoffInterval = maxBackoffInterval
        self.isAutomaticModeEnabled = isAutomaticModeEnabled
        self.isInstantPushEnabled = isInstantPushEnabled
        self.doorbellFactory = doorbellFactory
        self.preferenceChangeNotificationNames = preferenceChangeNotificationNames
    }

    /// Standard live configuration used by `GmailAccountConnector`.
    ///
    /// Runs Mimestream-speed 20-second `history.list` delta sync while Automatic fetch
    /// is selected, and upgrades to ~1–2 second direct wake delivery via a read-only
    /// `imap.gmail.com:993` `IDLE` doorbell when the user explicitly opts in.
    public static func live(
        emailAddress: String,
        accessTokenProvider: any GmailAccessTokenProvider,
        defaults: UserDefaults = .standard
    ) -> GmailLiveSyncConfiguration {
        let userDefaultsBox = UnsafeSendableUserDefaults(defaults: defaults)
        return GmailLiveSyncConfiguration(
            isEnabled: true,
            activePollInterval: 20,
            doorbellCompanionInterval: 120,
            wakeCoalesceDelay: 0.5,
            maxBackoffInterval: 900,
            isAutomaticModeEnabled: {
                let raw = userDefaultsBox.defaults.string(forKey: "fetch.interval")
                return raw == nil || raw == "automatic"
            },
            isInstantPushEnabled: {
                GmailInstantPushPreference.isEnabled(in: userDefaultsBox.defaults)
            },
            doorbellFactory: {
                GmailIMAPIdleDoorbell(
                    emailAddress: emailAddress,
                    accessTokenProvider: accessTokenProvider
                )
            },
            preferenceChangeNotificationNames: [
                GmailInstantPushPreference.didChangeNotification,
                UserDefaults.didChangeNotification
            ]
        )
    }
}

private struct UnsafeSendableUserDefaults: @unchecked Sendable {
    let defaults: UserDefaults
}

final class LiveSyncFlagBox: @unchecked Sendable {
    private let lock = NSLock()
    private var flag: Bool

    init(_ initial: Bool) {
        flag = initial
    }

    var value: Bool {
        lock.withLock { flag }
    }

    func set(_ newValue: Bool) {
        lock.withLock { flag = newValue }
    }
}

/// Pure IMAP response helpers used by `GmailIMAPIdleDoorbell`.
public enum GmailIMAPIdleResponseParser {
    /// Parsed tagged IMAP command completion status.
    public enum TaggedStatus: Equatable, Sendable {
        case ok
        case no
        case bad
    }

    /// Encodes the RFC 7628 / Google SASL XOAUTH2 initial client response.
    public static func xoauth2InitialResponse(email: String, accessToken: String) -> String {
        let raw = "user=\(email)\u{01}auth=Bearer \(accessToken)\u{01}\u{01}"
        return Data(raw.utf8).base64EncodedString()
    }

    /// Returns whether an IMAP line is an untagged mailbox-change notice during `IDLE`.
    public static func isMailboxChangeNotice(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("* ") else { return false }
        let parts = trimmed.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
        guard parts.count >= 3, parts[0] == "*", UInt64(parts[1]) != nil else { return false }
        let verb = parts[2].uppercased()
        return verb == "EXISTS" || verb == "EXPUNGE" || verb == "FETCH"
    }

    /// Returns whether the server issued an IMAP `+` continuation prompt (e.g. `+ idling`).
    public static func isIdleContinuation(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("+")
    }

    /// Parses a tagged completion response (`<tag> OK|NO|BAD ...`) if `line` matches `tag`.
    public static func taggedStatus(for line: String, tag: String) -> TaggedStatus? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = "\(tag) "
        guard trimmed.hasPrefix(prefix) else { return nil }
        let remainder = trimmed.dropFirst(prefix.count)
        let verb = remainder.split(separator: " ", maxSplits: 1).first?.uppercased()
        switch verb {
        case "OK": return .ok
        case "NO": return .no
        case "BAD": return .bad
        default: return nil
        }
    }

    /// Returns whether a server rejection indicates IMAP access is disabled for the account.
    public static func indicatesIMAPDisabled(_ line: String) -> Bool {
        let lower = line.lowercased()
        return lower.contains("imap access is disabled")
            || lower.contains("imap is disabled")
            || lower.contains("your domain administrator has disabled imap")
            || lower.contains("not enabled for imap")
    }
}

/// Direct, strictly read-only `imap.gmail.com:993` `IDLE` wake doorbell.
///
/// Reuses the account's existing `https://mail.google.com/` OAuth access token via
/// SASL `XOAUTH2`, issues read-only `EXAMINE INBOX`, and listens for untagged
/// `EXISTS`/`EXPUNGE`/`FETCH` lines to trigger immediate Gmail REST `history.list`
/// reconciliation without any intermediary server.
public final class GmailIMAPIdleDoorbell: GmailLiveWakeDoorbell, @unchecked Sendable {
    private static let host = "imap.gmail.com"
    private static let port: UInt16 = 993
    /// Refresh `IDLE` every 14 minutes (well under RFC 2177's 29-minute server timeout).
    private static let idleRefreshSeconds: UInt64 = 14 * 60
    private static let initialBackoffSeconds: UInt64 = 2
    private static let maxBackoffSeconds: UInt64 = 60

    private let emailAddress: String
    private let accessTokenProvider: any GmailAccessTokenProvider

    /// Creates a direct Gmail IMAP `IDLE` wake doorbell for one account.
    public init(
        emailAddress: String,
        accessTokenProvider: any GmailAccessTokenProvider
    ) {
        self.emailAddress = emailAddress
        self.accessTokenProvider = accessTokenProvider
    }

    public func wakeEvents() -> AsyncStream<Void> {
        AsyncStream { continuation in
            #if canImport(Network)
            let task = Task { [emailAddress, accessTokenProvider] in
                await Self.runLoop(
                    emailAddress: emailAddress,
                    accessTokenProvider: accessTokenProvider,
                    continuation: continuation
                )
                continuation.finish()
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
            #else
            continuation.finish()
            #endif
        }
    }

    #if canImport(Network)
    private enum SessionOutcome {
        case retryableDisconnect
        case permanentlyDisabled
    }

    private static func runLoop(
        emailAddress: String,
        accessTokenProvider: any GmailAccessTokenProvider,
        continuation: AsyncStream<Void>.Continuation
    ) async {
        var backoffSeconds = initialBackoffSeconds
        while !Task.isCancelled {
            let result = await runSingleSession(
                emailAddress: emailAddress,
                accessTokenProvider: accessTokenProvider,
                onWake: { continuation.yield(()) }
            )
            if result.didConnect {
                backoffSeconds = initialBackoffSeconds
            }
            if result.outcome == .permanentlyDisabled || Task.isCancelled {
                return
            }
            do {
                try await Task.sleep(for: .seconds(backoffSeconds))
            } catch {
                return
            }
            backoffSeconds = min(backoffSeconds * 2, maxBackoffSeconds)
        }
    }

    private static func runSingleSession(
        emailAddress: String,
        accessTokenProvider: any GmailAccessTokenProvider,
        onWake: @Sendable () -> Void
    ) async -> (outcome: SessionOutcome, didConnect: Bool) {
        guard let token = try? await accessTokenProvider.accessToken(), !token.isEmpty else {
            return (.retryableDisconnect, false)
        }
        guard let port = NWEndpoint.Port(rawValue: Self.port) else {
            return (.permanentlyDisabled, false)
        }
        let connection = NWConnection(
            host: NWEndpoint.Host(Self.host),
            port: port,
            using: .tls
        )
        let transport = IMAPDoorbellTransport(connection: connection)
        defer { transport.close() }

        var didConnect = false
        do {
            try await withTimeout(seconds: 20, onTimeout: { transport.close() }) {
                try await transport.start()
                // Consume server greeting (`* OK Gimap ready ...`).
                _ = try await transport.readLine()
            }

            // Authenticate using existing Google OAuth token (never logged).
            let authPayload = GmailIMAPIdleResponseParser.xoauth2InitialResponse(
                email: emailAddress,
                accessToken: token
            )
            let authStatus = try await withTimeout(seconds: 20, onTimeout: { transport.close() }) {
                try await transport.writeLine("A1 AUTHENTICATE XOAUTH2 \(authPayload)")
                return try await readUntilTagged(tag: "A1", transport: transport)
            }
            switch authStatus.status {
            case .ok:
                break
            case .no, .bad:
                if GmailIMAPIdleResponseParser.indicatesIMAPDisabled(authStatus.line) {
                    return (.permanentlyDisabled, false)
                }
                return (.retryableDisconnect, false)
            }

            // Strictly read-only EXAMINE never alters `\Recent` or mailbox flags.
            let examineStatus = try await withTimeout(seconds: 20, onTimeout: { transport.close() }) {
                try await transport.writeLine("A2 EXAMINE INBOX")
                return try await readUntilTagged(tag: "A2", transport: transport)
            }
            guard examineStatus.status == .ok else {
                if GmailIMAPIdleResponseParser.indicatesIMAPDisabled(examineStatus.line) {
                    return (.permanentlyDisabled, false)
                }
                return (.retryableDisconnect, false)
            }

            didConnect = true

            var idleCounter = 3
            while !Task.isCancelled {
                let tag = "A\(idleCounter)"
                idleCounter += 1
                let enteredIdle = try await withTimeout(seconds: 15, onTimeout: { transport.close() }) {
                    try await transport.writeLine("\(tag) IDLE")
                    return try await waitForIdleContinuation(tag: tag, transport: transport)
                }
                guard enteredIdle else { return (.retryableDisconnect, didConnect) }

                // Keep a single active reader on `transport`; a timed `DONE` writer
                // cleanly terminates IDLE before RFC 2177's 29-minute server timeout.
                let doneTask = Task {
                    do {
                        try await Task.sleep(for: .seconds(Self.idleRefreshSeconds))
                        try await transport.writeLine("DONE")
                    } catch {
                        // Cancelled or socket already closed.
                    }
                }
                defer { doneTask.cancel() }

                while !Task.isCancelled {
                    let line = try await transport.readLine()
                    if GmailIMAPIdleResponseParser.isMailboxChangeNotice(line) {
                        onWake()
                    } else if let status = GmailIMAPIdleResponseParser.taggedStatus(for: line, tag: tag) {
                        doneTask.cancel()
                        guard status == .ok else { return (.retryableDisconnect, didConnect) }
                        break
                    } else if line.trimmingCharacters(in: .whitespacesAndNewlines).uppercased().hasPrefix("* BYE") {
                        doneTask.cancel()
                        return (.retryableDisconnect, didConnect)
                    }
                }
                doneTask.cancel()
            }
            return (.retryableDisconnect, didConnect)
        } catch {
            return (.retryableDisconnect, didConnect)
        }
    }

    private static func withTimeout<T: Sendable>(
        seconds: UInt64,
        onTimeout: @escaping @Sendable () -> Void,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        let timer = Task {
            do {
                try await Task.sleep(for: .seconds(seconds))
                onTimeout()
            } catch {
                // Operation finished before timeout.
            }
        }
        defer { timer.cancel() }
        return try await operation()
    }

    private static func readUntilTagged(
        tag: String,
        transport: IMAPDoorbellTransport
    ) async throws -> (status: GmailIMAPIdleResponseParser.TaggedStatus, line: String) {
        while !Task.isCancelled {
            let line = try await transport.readLine()
            // Gmail sends a `+ <base64>` error challenge before `A1 NO` on failed XOAUTH2;
            // respond with an empty line so the server finishes with its tagged rejection.
            if tag == "A1", GmailIMAPIdleResponseParser.isIdleContinuation(line) {
                try await transport.writeLine("")
                continue
            }
            if let status = GmailIMAPIdleResponseParser.taggedStatus(for: line, tag: tag) {
                return (status, line)
            }
        }
        throw CancellationError()
    }

    private static func waitForIdleContinuation(
        tag: String,
        transport: IMAPDoorbellTransport
    ) async throws -> Bool {
        while !Task.isCancelled {
            let line = try await transport.readLine()
            if GmailIMAPIdleResponseParser.isIdleContinuation(line) {
                return true
            }
            if GmailIMAPIdleResponseParser.taggedStatus(for: line, tag: tag) != nil {
                return false
            }
        }
        return false
    }

    /// Minimal single-reader line-buffered async wrapper around a single `NWConnection`.
    private final class IMAPDoorbellTransport: @unchecked Sendable {
        private let connection: NWConnection
        private let queue = DispatchQueue(label: "eu.brevmail.gmail.imap-idle-doorbell")
        private let lock = NSLock()
        private var buffer = Data()
        private var isClosed = false

        init(connection: NWConnection) {
            self.connection = connection
        }

        func start() async throws {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    let resumed = OneShotGate()
                    connection.stateUpdateHandler = { state in
                        switch state {
                        case .ready:
                            if resumed.claim() { continuation.resume() }
                        case .failed(let error):
                            if resumed.claim() { continuation.resume(throwing: error) }
                        case .cancelled:
                            if resumed.claim() { continuation.resume(throwing: CancellationError()) }
                        default:
                            break
                        }
                    }
                    connection.start(queue: queue)
                }
            } onCancel: {
                self.close()
            }
        }

        func writeLine(_ line: String) async throws {
            let payload = Data("\(line)\r\n".utf8)
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                connection.send(content: payload, completion: .contentProcessed { error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume()
                    }
                })
            }
        }

        /// Reads the next CRLF-delimited line from the connection.
        func readLine() async throws -> String {
            if let existing = popBufferedLine() {
                return existing
            }
            while !Task.isCancelled {
                let chunk = try await receiveChunk()
                if chunk.isEmpty {
                    throw URLError(.networkConnectionLost)
                }
                lock.withLock { buffer.append(chunk) }
                if let line = popBufferedLine() {
                    return line
                }
            }
            throw CancellationError()
        }

        func close() {
            let shouldCancel = lock.withLock { () -> Bool in
                guard !isClosed else { return false }
                isClosed = true
                return true
            }
            if shouldCancel {
                connection.cancel()
            }
        }

        private func popBufferedLine() -> String? {
            lock.withLock {
                guard let newlineIndex = buffer.firstIndex(of: 0x0A) else { return nil }
                let lineData = buffer[..<newlineIndex]
                buffer.removeSubrange(...newlineIndex)
                let raw = String(decoding: lineData, as: UTF8.self)
                return raw.hasSuffix("\r") ? String(raw.dropLast()) : raw
            }
        }

        private func receiveChunk() async throws -> Data {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
                    let gate = OneShotGate()
                    connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, isComplete, error in
                        guard gate.claim() else { return }
                        if let error {
                            continuation.resume(throwing: error)
                        } else if let data, !data.isEmpty {
                            continuation.resume(returning: data)
                        } else if isComplete {
                            continuation.resume(returning: Data())
                        } else {
                            continuation.resume(throwing: URLError(.networkConnectionLost))
                        }
                    }
                }
            } onCancel: {
                self.close()
            }
        }
    }

    private final class OneShotGate: @unchecked Sendable {
        private let lock = NSLock()
        private var claimed = false

        func claim() -> Bool {
            lock.withLock {
                guard !claimed else { return false }
                claimed = true
                return true
            }
        }
    }
    #endif
}
