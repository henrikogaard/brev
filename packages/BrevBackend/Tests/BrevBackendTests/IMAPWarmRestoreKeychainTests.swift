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

@Suite("IMAP warm cache-first restore off Keychain", .serialized)
struct IMAPWarmRestoreKeychainTests {
    private actor DelayedCountingCredentialStore: MailCredentialStore {
        private var credentials: [String: MailAccountCredential]
        private let delayNanoseconds: UInt64
        private let temporarilyUnavailable: Bool
        private var gates: [CheckedContinuation<Void, Never>] = []
        private var blockUntilReleased: Bool
        private(set) var readCount = 0
        /// The reads that got an answer. Nobody can have waited for the others.
        private(set) var answeredCount = 0

        init(
            credentials: [String: MailAccountCredential] = [:],
            delayNanoseconds: UInt64 = 0,
            temporarilyUnavailable: Bool = false,
            blockUntilReleased: Bool = false
        ) {
            self.credentials = credentials
            self.delayNanoseconds = delayNanoseconds
            self.temporarilyUnavailable = temporarilyUnavailable
            self.blockUntilReleased = blockUntilReleased
        }

        func release() {
            blockUntilReleased = false
            gates.forEach { $0.resume() }
            gates = []
        }

        func credential(for credentialID: String) async -> MailAccountCredential? {
            readCount += 1
            if blockUntilReleased {
                await withCheckedContinuation { gates.append($0) }
            } else if delayNanoseconds > 0 {
                try? await Task.sleep(nanoseconds: delayNanoseconds)
            }
            answeredCount += 1
            return credentials[credentialID]
        }

        func setCredential(_ credential: MailAccountCredential, for credentialID: String) throws {
            credentials[credentialID] = credential
        }

        func clearCredential(for credentialID: String) {
            credentials.removeValue(forKey: credentialID)
        }

        func isTemporarilyUnavailable() async -> Bool {
            temporarilyUnavailable
        }
    }

    private actor ListFoldersCounter {
        private(set) var calls = 0
        private let delayNanoseconds: UInt64

        init(delayNanoseconds: UInt64 = 0) {
            self.delayNanoseconds = delayNanoseconds
        }

        func list() async throws -> [IMAPFolderListing] {
            calls += 1
            if delayNanoseconds > 0 {
                try? await Task.sleep(nanoseconds: delayNanoseconds)
            }
            return [IMAPFolderListing(path: "INBOX", displayName: "Inbox", delimiter: "/", flags: [], role: .inbox)]
        }
    }

    @Test("warm IMAP restore serves cached inbox before Keychain read or IMAP LIST completes")
    func warmRestoreServesCachedInboxBeforeKeychainRead() async throws {
        let account = Self.makeAccount()
        let configuration = Self.makeConfiguration(for: account)
        let credential = Self.makeCredential()
        let accountStore = InMemoryAccountStore(accounts: [account], current: account)
        let configurationStore = InMemoryIMAPAccountConfigurationStore()
        await configurationStore.setConfiguration(configuration)
        let credentialStore = DelayedCountingCredentialStore(
            credentials: [configuration.credentialID: credential],
            blockUntilReleased: true
        )
        let folderCache = InMemoryIMAPFolderSnapshotCache()
        let headerCache = InMemoryIMAPMailboxHeaderCache()
        let inbox = Folder(id: "INBOX", name: "Inbox", role: .inbox)
        await folderCache.setSnapshot(
            IMAPFolderCacheSnapshot(folders: [inbox], folderDelimitersByID: ["INBOX": "/"]),
            accountID: account.id
        )
        await headerCache.setHeaders([Self.makeHeader(uid: 1)], accountID: account.id, folderID: "INBOX")

        let counter = ListFoldersCounter()
        let connector = IMAPAccountConnector(
            accountStore: accountStore,
            configurationStore: configurationStore,
            credentialStore: credentialStore,
            listFolders: { _, _ in try await counter.list() },
            folderCache: folderCache,
            headerCache: headerCache
        )

        // Every Keychain read stays blocked until it is released below, so coming back at all
        // proves that restore did not wait for one. The background reconnect may have begun its own.
        let backend = try #require(try await connector.restore(account))
        let listCallsAtReturn = await counter.calls
        let folders = try await backend.folders()
        let page = try await backend.messages(in: inbox, pageToken: nil)

        #expect(listCallsAtReturn == 0)
        #expect(folders == [inbox])
        #expect(page.headers.map(\.id) == ["INBOX:1"])

        // Releasing Keychain allows background reconnect to complete cleanly.
        await credentialStore.release()
        for _ in 0 ..< 1000 {
            if await counter.calls >= 1 { break }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        #expect(await counter.calls >= 1)
        #expect(await credentialStore.readCount == 1)
        await backend.disconnect()
    }

    @Test("warm IMAP restore keeps cache readable when credential is missing or Keychain is locked")
    func warmRestorePreservesCacheOnMissingOrLockedKeychain() async throws {
        let account = Self.makeAccount()
        let configuration = Self.makeConfiguration(for: account)
        let inbox = Folder(id: "INBOX", name: "Inbox", role: .inbox)

        for isLocked in [false, true] {
            let accountStore = InMemoryAccountStore(accounts: [account], current: account)
            let configurationStore = InMemoryIMAPAccountConfigurationStore()
            await configurationStore.setConfiguration(configuration)
            let credentialStore = DelayedCountingCredentialStore(
                credentials: [:],
                temporarilyUnavailable: isLocked
            )
            let folderCache = InMemoryIMAPFolderSnapshotCache()
            let headerCache = InMemoryIMAPMailboxHeaderCache()
            await folderCache.setSnapshot(
                IMAPFolderCacheSnapshot(folders: [inbox], folderDelimitersByID: ["INBOX": "/"]),
                accountID: account.id
            )
            await headerCache.setHeaders([Self.makeHeader(uid: 7)], accountID: account.id, folderID: "INBOX")

            let connector = IMAPAccountConnector(
                accountStore: accountStore,
                configurationStore: configurationStore,
                credentialStore: credentialStore,
                listFolders: { _, _ in [] },
                folderCache: folderCache,
                headerCache: headerCache
            )

            let backend = try #require(try await connector.restore(account))
            #expect(try await backend.folders() == [inbox])
            #expect(try await backend.messages(in: inbox, pageToken: nil).headers.map(\.id) == ["INBOX:7"])

            // Wait for background reconnect to record sync health.
            let sourceID = MailSourceID(accountID: account.id, mailboxID: account.id)
            var recorded = false
            for _ in 0 ..< 1000 {
                let health = await backend.syncHealth(for: sourceID)
                if health.lastErrorDescription != nil || health.state == .authenticationRequired {
                    if isLocked {
                        #expect(health.state != .authenticationRequired)
                    } else {
                        #expect(health.state == .authenticationRequired)
                    }
                    recorded = true
                    break
                }
                try await Task.sleep(nanoseconds: 5_000_000)
            }
            #expect(recorded)
            await backend.disconnect()
        }
    }

    @Test("alternating benchmark: cold blocking restore vs warm cache-first IMAP restore", .timeLimit(.minutes(1)))
    func alternatingWarmVsBlockingIMAPRestoreBenchmark() async throws {
        let account = Self.makeAccount()
        let configuration = Self.makeConfiguration(for: account)
        let credential = Self.makeCredential()
        let inbox = Folder(id: "INBOX", name: "Inbox", role: .inbox)
        let cachedHeaders = (1 ... 50).map { Self.makeHeader(uid: $0) }
        let clock = ContinuousClock()
        let runs = 7

        func measure(warm: Bool) async throws -> (ms: Double, keyReadsAtMount: Int, listCallsAtMount: Int) {
            let accountStore = InMemoryAccountStore(accounts: [account], current: account)
            let configurationStore = InMemoryIMAPAccountConfigurationStore()
            await configurationStore.setConfiguration(configuration)
            // The background reconnect can begin its own Keychain read at any moment. The warm restore gets
            // no answer until it has been measured, so coming back at all proves that it did not wait for one.
            let credentialStore = DelayedCountingCredentialStore(
                credentials: [configuration.credentialID: credential],
                delayNanoseconds: 10_000_000,
                blockUntilReleased: warm
            )
            let folderCache = InMemoryIMAPFolderSnapshotCache()
            let headerCache = InMemoryIMAPMailboxHeaderCache()
            if warm {
                await folderCache.setSnapshot(
                    IMAPFolderCacheSnapshot(folders: [inbox], folderDelimitersByID: ["INBOX": "/"]),
                    accountID: account.id
                )
                await headerCache.setHeaders(cachedHeaders, accountID: account.id, folderID: "INBOX")
            }
            let counter = ListFoldersCounter(delayNanoseconds: 10_000_000)
            let connector = IMAPAccountConnector(
                accountStore: accountStore,
                configurationStore: configurationStore,
                credentialStore: credentialStore,
                listFolders: { _, _ in try await counter.list() },
                listMessages: { _, _, _, _, _ in IMAPMessageListingPage(messages: []) },
                folderCache: folderCache,
                headerCache: headerCache
            )

            let start = clock.now
            let backend = try #require(try await connector.restore(account))
            let keyReadsAtMount = await credentialStore.answeredCount
            let listCallsAtMount = await counter.calls
            if warm {
                let page = try await backend.messages(in: inbox, pageToken: nil)
                #expect(page.headers.count == 50)
            } else {
                #expect(try await !backend.folders().isEmpty)
            }
            let elapsed = clock.now - start
            await credentialStore.release()
            await backend.disconnect()
            let (sec, atto) = elapsed.components
            let ms = Double(sec) * 1000.0 + Double(atto) / 1e15
            return (ms, keyReadsAtMount, listCallsAtMount)
        }

        var blockingMs: [Double] = []
        var warmMs: [Double] = []
        var blockingKeyReads = 0
        var warmKeyReads = 0
        var blockingListCalls = 0
        var warmListCalls = 0

        for run in 0 ..< runs {
            if run.isMultiple(of: 2) {
                let b = try await measure(warm: false)
                let w = try await measure(warm: true)
                blockingMs.append(b.ms)
                warmMs.append(w.ms)
                blockingKeyReads += b.keyReadsAtMount
                warmKeyReads += w.keyReadsAtMount
                blockingListCalls += b.listCallsAtMount
                warmListCalls += w.listCallsAtMount
            } else {
                let w = try await measure(warm: true)
                let b = try await measure(warm: false)
                warmMs.append(w.ms)
                blockingMs.append(b.ms)
                warmKeyReads += w.keyReadsAtMount
                blockingKeyReads += b.keyReadsAtMount
                warmListCalls += w.listCallsAtMount
                blockingListCalls += b.listCallsAtMount
            }
        }

        #expect(blockingKeyReads == runs)
        #expect(warmKeyReads == 0)
        #expect(blockingListCalls == runs)
        #expect(warmListCalls == 0)

        let bMed = Self.median(blockingMs)
        let wMed = Self.median(warmMs)
        print(
            String(
                format: "PERF imap.warm-restore runs=%d blocking_ms_med=%.2f [%.2f..%.2f] warm_ms_med=%.2f [%.2f..%.2f] speedup=%.1fx key_reads=%d->%d list_calls=%d->%d",
                runs,
                bMed,
                blockingMs.min() ?? 0,
                blockingMs.max() ?? 0,
                wMed,
                warmMs.min() ?? 0,
                warmMs.max() ?? 0,
                bMed / max(wMed, 0.001),
                blockingKeyReads,
                warmKeyReads,
                blockingListCalls,
                warmListCalls
            )
        )
    }

    private static func makeAccount() -> BrevAccount {
        BrevAccount(
            id: "imap-smtp:warm@example.org",
            displayName: "Warm",
            emailAddress: "warm@example.org"
        )
    }

    private static func makeConfiguration(for account: BrevAccount) -> IMAPAccountConfiguration {
        IMAPAccountConfiguration(
            accountID: account.id,
            emailAddress: account.emailAddress,
            displayName: account.displayName,
            incoming: MailServerSettings(
                kind: .imap,
                host: "imap.example.org",
                port: 993,
                tlsMode: .implicit,
                authentication: .password
            ),
            outgoing: MailServerSettings(
                kind: .smtp,
                host: "smtp.example.org",
                port: 465,
                tlsMode: .implicit,
                authentication: .password
            ),
            credentialID: account.id
        )
    }

    private static func makeCredential() -> MailAccountCredential {
        MailAccountCredential(
            incomingUsername: "warm@example.org",
            outgoingUsername: "warm@example.org",
            secret: "app-password",
            authentication: .password
        )
    }

    private static func makeHeader(uid: Int) -> MessageHeader {
        MessageHeader(
            id: "INBOX:\(uid)",
            threadID: "<t-\(uid)@example.org>",
            folderID: "INBOX",
            from: Correspondent(email: "sender@example.org"),
            to: [Correspondent(email: "warm@example.org")],
            subject: "Warm subject \(uid)",
            snippet: "Warm snippet \(uid)",
            date: Date(timeIntervalSince1970: TimeInterval(1_780_000_000 + uid * 60)),
            messageID: "<m-\(uid)@example.org>"
        )
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        let mid = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
    }
}
