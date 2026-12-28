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
@testable import BrevJMAP
import CryptoKit
import Darwin
import Foundation
import Testing

@Suite("JMAPAccountConnector bootstrap performance", .serialized)
struct JMAPConnectorBootstrapTests {
    private final class CountingKeyProvider: LocalStoreKeyProviding, @unchecked Sendable {
        let isPersistent = true
        private let key = SymmetricKey(size: .bits256)
        private let lock = NSLock()
        private(set) var callCount = 0
        private(set) var mainThreadCallCount = 0

        func symmetricKey() throws -> SymmetricKey {
            lock.withLock {
                callCount += 1
                if Thread.isMainThread {
                    mainThreadCallCount += 1
                }
            }
            return key
        }
    }

    private final class SpyBox: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var factoryCallCount = 0
        private(set) var mainThreadFactoryCallCount = 0

        func recordFactoryCall() {
            lock.withLock {
                factoryCallCount += 1
                if Thread.isMainThread {
                    mainThreadFactoryCallCount += 1
                }
            }
        }
    }

    private actor StubTokenStore: TokenStore {
        private var tokens: [String: Token] = [:]
        func token(for accountID: String) -> Token? { tokens[accountID] }
        func setToken(_ token: Token, for accountID: String) throws { tokens[accountID] = token }
        func clearToken(for accountID: String) { tokens.removeValue(forKey: accountID) }
    }

    @Test("standard connector defers SQLite open and Keychain key lookup off the main thread")
    @MainActor
    func standardConnectorDefersStoreAndKeychainOffMainThread() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("brev-jmap-bootstrap-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent("jmap-cache.sqlite")
        // Seed an existing v1 database on disk (matching every launch after first run)
        // so reopening triggers `LocalStoreKeyRecovery` -> `cipher.keyFingerprint()` -> `symmetricKey()`.
        let seedProvider = CountingKeyProvider()
        _ = try SQLiteJMAPAccountStore(
            databaseURL: dbURL,
            cipher: LocalStoreCipher(keyProvider: seedProvider)
        )

        let keyProvider = CountingKeyProvider()
        let spy = SpyBox()
        let configStore = InMemoryJMAPAccountConfigurationStore()
        let tokenStore = StubTokenStore()

        let connector = JMAPAccountConnector.standard(
            configurationStore: configStore,
            tokenStore: tokenStore,
            transport: URLSessionJMAPHTTPTransport.shared,
            accountStore: nil,
            defaultStoreFactory: {
                spy.recordFactoryCall()
                return try? SQLiteJMAPAccountStore(
                    databaseURL: dbURL,
                    cipher: LocalStoreCipher(keyProvider: keyProvider)
                )
            }
        )

        #expect(spy.factoryCallCount == 0)
        #expect(keyProvider.callCount == 0)
        #expect(keyProvider.mainThreadCallCount == 0)

        // First actual JMAP operation resolves the store lazily off the main thread.
        try await connector.remove(accountID: "jmap:unused@example.org")
        #expect(spy.factoryCallCount == 1)
        #expect(spy.mainThreadFactoryCallCount == 0)
        #expect(keyProvider.callCount >= 1)
        #expect(keyProvider.mainThreadCallCount == 0)

        // Subsequent operations reuse the memoized store instance without reopening SQLite.
        try await connector.remove(accountID: "jmap:other@example.org")
        #expect(spy.factoryCallCount == 1)
    }

    @Test("alternating benchmark: eager SQLite+Keychain init vs lazy JMAPAccountConnector bootstrap")
    @MainActor
    func benchmarkEagerVersusLazyBootstrap() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("brev-jmap-bench-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let runs = 7
        var eagerCPUUs: [Double] = []
        var lazyCPUUs: [Double] = []
        var eagerKeyCalls = 0
        var lazyKeyCalls = 0

        for run in 0 ..< runs {
            let dbURL = dir.appendingPathComponent("bench-\(run).sqlite")
            // Pre-create an existing v1 database (every launch after the first run),
            // where eager open invokes LocalStoreKeyRecovery -> Keychain symmetricKey().
            let seedKey = CountingKeyProvider()
            _ = try SQLiteJMAPAccountStore(
                databaseURL: dbURL,
                cipher: LocalStoreCipher(keyProvider: seedKey)
            )
            let eagerKey = CountingKeyProvider()
            let lazyKey = CountingKeyProvider()

            func measureEager() -> Double {
                let start = Self.threadCPUNanoseconds()
                let store = try? SQLiteJMAPAccountStore(
                    databaseURL: dbURL,
                    cipher: LocalStoreCipher(keyProvider: eagerKey)
                )
                _ = JMAPAccountConnector(
                    configurationStore: InMemoryJMAPAccountConfigurationStore(),
                    tokenStore: StubTokenStore(),
                    accountStore: store
                )
                return Double(Self.threadCPUNanoseconds() - start) / 1000.0
            }

            func measureLazy() -> Double {
                let start = Self.threadCPUNanoseconds()
                _ = JMAPAccountConnector.standard(
                    configurationStore: InMemoryJMAPAccountConfigurationStore(),
                    tokenStore: StubTokenStore(),
                    transport: URLSessionJMAPHTTPTransport.shared,
                    accountStore: nil,
                    defaultStoreFactory: {
                        try? SQLiteJMAPAccountStore(
                            databaseURL: dbURL,
                            cipher: LocalStoreCipher(keyProvider: lazyKey)
                        )
                    }
                )
                return Double(Self.threadCPUNanoseconds() - start) / 1000.0
            }

            if run.isMultiple(of: 2) {
                eagerCPUUs.append(measureEager())
                lazyCPUUs.append(measureLazy())
            } else {
                lazyCPUUs.append(measureLazy())
                eagerCPUUs.append(measureEager())
            }
            eagerKeyCalls += eagerKey.mainThreadCallCount
            lazyKeyCalls += lazyKey.mainThreadCallCount
        }

        let eagerSorted = eagerCPUUs.sorted()
        let lazySorted = lazyCPUUs.sorted()
        let eagerMed = eagerSorted[runs / 2]
        let lazyMed = lazySorted[runs / 2]
        print(
            String(
                format: "PERF jmap.bootstrap runs=%d eager_cpu_us_med=%.1f [%.1f..%.1f] lazy_cpu_us_med=%.1f [%.1f..%.1f] eager_main_key_calls=%d lazy_main_key_calls=%d",
                runs,
                eagerMed, eagerSorted.first ?? 0, eagerSorted.last ?? 0,
                lazyMed, lazySorted.first ?? 0, lazySorted.last ?? 0,
                eagerKeyCalls, lazyKeyCalls
            )
        )
        #expect(eagerKeyCalls == runs)
        #expect(lazyKeyCalls == 0)
    }

    private static func threadCPUNanoseconds() -> UInt64 {
        var ts = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
        return UInt64(ts.tv_sec) * 1_000_000_000 + UInt64(ts.tv_nsec)
    }
}
