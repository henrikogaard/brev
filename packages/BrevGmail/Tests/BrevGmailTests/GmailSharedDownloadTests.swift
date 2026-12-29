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
@testable import BrevGmail
import Foundation
import Testing

@Suite("Shared Gmail message downloads")
struct GmailSharedDownloadTests {
    private static let accountID = "gmail-api:shared-download"

    private actor ControlledBodyTransport: GmailAPITransporting {
        private var fetchCount = 0
        private var stoppedCount = 0
        private var gateContinuations: [UUID: CheckedContinuation<Void, Error>] = [:]
        private var firstFetchArrived: CheckedContinuation<Void, Never>?
        private var isGated: Bool

        init(isGated: Bool) {
            self.isGated = isGated
        }

        func getMessageCallCount() -> Int {
            fetchCount
        }

        func stoppedFetchCount() -> Int {
            stoppedCount
        }

        func waitUntilFirstFetchStarts() async {
            if fetchCount > 0 { return }
            await withCheckedContinuation { continuation in
                firstFetchArrived = continuation
            }
        }

        func releaseGate() {
            isGated = false
            let pending = Array(gateContinuations.values)
            gateContinuations.removeAll()
            for continuation in pending {
                continuation.resume()
            }
        }

        private func cancelWaiter(_ id: UUID) {
            if let continuation = gateContinuations.removeValue(forKey: id) {
                continuation.resume(throwing: CancellationError())
            }
        }

        private func waitForGate(id: UUID) async throws {
            guard isGated else { return }
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if !isGated || Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    gateContinuations[id] = continuation
                }
            }
        }

        func profile() async throws -> GmailProfile {
            GmailProfile(emailAddress: "body@example.org", historyID: "1")
        }

        func listLabels() async throws -> [GmailLabel] {
            [GmailLabel(id: "INBOX", name: "Inbox", type: "system")]
        }

        func listMessages(
            labelID _: String?,
            query _: String?,
            pageToken _: String?,
            maxResults _: Int
        ) async throws -> GmailMessagePage {
            GmailMessagePage()
        }

        func getMessage(messageID: String, format _: GmailMessageFormat) async throws -> GmailMessage {
            fetchCount += 1
            if let waiter = firstFetchArrived {
                firstFetchArrived = nil
                waiter.resume()
            }
            if isGated {
                let id = UUID()
                do {
                    try await withTaskCancellationHandler {
                        try await self.waitForGate(id: id)
                    } onCancel: {
                        Task { await self.cancelWaiter(id) }
                    }
                } catch {
                    stoppedCount += 1
                    throw error
                }
            }
            let encoded = Data("Hello coalesced body for \(messageID)".utf8)
                .base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
            return GmailMessage(
                id: messageID,
                threadID: "t-\(messageID)",
                labelIDs: ["INBOX"],
                snippet: "Hello",
                internalDate: "1780000000000",
                payload: GmailMessagePart(
                    mimeType: "text/plain",
                    body: GmailMessageBody(data: encoded)
                )
            )
        }

        func getAttachment(messageID: String, attachmentID: String) async throws -> GmailAttachment {
            GmailAttachment(id: attachmentID, messageID: messageID, data: "")
        }
    }

    /// A connected account with one message whose text is not on this device yet.
    private func openAccount(_ transport: ControlledBodyTransport) async throws -> GmailAPIBackend {
        let store = InMemoryGmailAccountStore()
        let account = BrevAccount(
            id: Self.accountID,
            displayName: "Shared download",
            emailAddress: "body@example.org",
            backendIdentifier: BrevAccount.gmailAPIBackendIdentifier,
            backendDisplayName: BrevAccount.gmailAPIBackendDisplayName
        )
        try await store.replaceSnapshot(GmailAccountSnapshot(
            accountID: account.id,
            state: GmailAccountState(accountID: account.id, emailAddress: account.emailAddress, historyID: "1"),
            labels: [GmailLabel(id: "INBOX", name: "Inbox", type: "system")],
            messages: [GmailMessage(id: "m-remote", threadID: "t-1", labelIDs: ["INBOX"])]
        ))
        let backend = GmailAPIBackend(account: account, transport: transport, store: store)
        try await backend.connect()
        return backend
    }

    @Test("two opens of a message share one download, also when the first one leaves", .timeLimit(.minutes(1)))
    func sharesOneDownload() async throws {
        let transport = ControlledBodyTransport(isGated: true)
        let backend = try await openAccount(transport)

        let first = Task { try await backend.body(for: "m-remote") }
        await transport.waitUntilFirstFetchStarts()
        let second = Task { try await backend.body(for: "m-remote") }
        while backend.downloadCallerCount(messageID: "m-remote") < 2 {
            try await Task.sleep(for: .milliseconds(1))
        }

        first.cancel()
        await #expect(throws: CancellationError.self) {
            _ = try await first.value
        }

        await transport.releaseGate()
        #expect(try await second.value.plainText == "Hello coalesced body for m-remote")
        #expect(await transport.getMessageCallCount() == 1)
        await backend.disconnect()
    }

    /// The reader can move on while Brev still looks for a copy on this device.
    @Test("a message left before its download was waited for is not downloaded any further", .timeLimit(.minutes(1)))
    func stopsForACallerThatLeftEarly() async throws {
        let transport = ControlledBodyTransport(isGated: true)
        let backend = try await openAccount(transport)

        let left = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await backend.body(for: "m-remote")
        }
        await #expect(throws: CancellationError.self) {
            _ = try await left.value
        }
        while await transport.stoppedFetchCount() == 0 {
            try await Task.sleep(for: .milliseconds(1))
        }

        await transport.releaseGate()
        #expect(try await backend.body(for: "m-remote").plainText == "Hello coalesced body for m-remote")
        #expect(await transport.getMessageCallCount() == 2)
        await backend.disconnect()
    }

    /// Going back to a message right after leaving it must not get the download that is being stopped.
    @Test("a message opened again while its download stops gets a new one")
    func opensAgainWhileStopping() async throws {
        for _ in 0 ..< 150 {
            let transport = ControlledBodyTransport(isGated: true)
            let backend = try await openAccount(transport)
            let left = Task { try await backend.body(for: "m-remote") }
            await transport.waitUntilFirstFetchStarts()

            async let leaving: Void = { left.cancel() }()
            let again = Task { try await backend.body(for: "m-remote") }
            await leaving
            _ = await left.result
            await transport.releaseGate()

            #expect(try await again.value.plainText == "Hello coalesced body for m-remote")
            await backend.disconnect()
        }
    }
}
