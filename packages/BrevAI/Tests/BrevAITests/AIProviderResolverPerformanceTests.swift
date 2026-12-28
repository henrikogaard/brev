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

@testable import BrevAI
import Foundation
import Testing

@Suite("AIProviderBackendResolver per-provider memoization", .serialized)
struct AIProviderResolverPerformanceTests {
    private actor CountingSecretStore: AIProviderSecretStore {
        private var keys: [AIProviderID: String] = [:]
        private let delayNanoseconds: UInt64
        private(set) var readCount = 0

        init(delayNanoseconds: UInt64 = 0) {
            self.delayNanoseconds = delayNanoseconds
        }

        func apiKey(for providerID: AIProviderID) async throws -> String? {
            readCount += 1
            if delayNanoseconds > 0 {
                try? await Task.sleep(nanoseconds: delayNanoseconds)
            }
            return keys[providerID]
        }

        func setAPIKey(_ apiKey: String, for providerID: AIProviderID) async throws {
            keys[providerID] = apiKey
        }

        func deleteAPIKey(for providerID: AIProviderID) async throws {
            keys[providerID] = nil
        }

        func resetCount() {
            readCount = 0
        }
    }

    @Test("resolving 4 accounts sharing one configured provider queries Keychain once (including missing keys)")
    func memoizesKeychainReadPerProviderID() async throws {
        let defaults = try Self.makeDefaults()
        let provider = try #require(AIProviderConfiguration(
            id: AIProviderID("shared-openai"),
            kind: .customOpenAICompatible,
            displayName: "Shared Gateway",
            endpointURL: URL(string: "https://ai.example.test/v1"),
            modelID: "mail-model",
            isEnabled: true,
            isDefault: true,
            assignedAccountID: nil
        ))
        try AIProviderConfigurationStore(defaults: defaults).save([provider])

        let accountIDs = ["acct-1", "acct-2", "acct-3", "acct-4"]

        // Present key: 4 accounts -> 1 Keychain read.
        let secrets = CountingSecretStore()
        try await secrets.setAPIKey("sk-shared", for: provider.id)
        let resolver = AIProviderBackendResolver(defaults: defaults, secretStore: secrets)
        let backends = await resolver.backends(forAccountIDs: accountIDs, builtInBackends: [:])
        #expect(backends.count == 4)
        #expect(await secrets.readCount == 1)

        // Missing key: negative result is also memoized -> 1 Keychain read, not 4.
        let emptySecrets = CountingSecretStore()
        let emptyResolver = AIProviderBackendResolver(defaults: defaults, secretStore: emptySecrets)
        let emptyBackends = await emptyResolver.backends(forAccountIDs: accountIDs, builtInBackends: [:])
        #expect(emptyBackends.isEmpty)
        #expect(await emptySecrets.readCount == 1)
    }

    @Test("alternating Release benchmark: unmemoized per-account Keychain reads vs memoized multi-account resolution")
    func alternatingMultiAccountKeychainBenchmark() async throws {
        let defaults = try Self.makeDefaults()
        let provider = try #require(AIProviderConfiguration(
            id: AIProviderID("shared-provider"),
            kind: .customOpenAICompatible,
            displayName: "Shared AI",
            endpointURL: URL(string: "https://ai.example.test/v1"),
            modelID: "mail-model",
            isEnabled: true,
            isDefault: true,
            assignedAccountID: nil
        ))
        try AIProviderConfigurationStore(defaults: defaults).save([provider])
        let accountIDs = ["acct-1", "acct-2", "acct-3", "acct-4"]
        let clock = ContinuousClock()
        let delayNs: UInt64 = 5_000_000 // 5 ms simulated Keychain read

        func measurePerAccountUnmemoized() async throws -> (ms: Double, reads: Int) {
            let secrets = CountingSecretStore(delayNanoseconds: delayNs)
            try await secrets.setAPIKey("sk-bench", for: provider.id)
            let resolver = AIProviderBackendResolver(defaults: defaults, secretStore: secrets)
            let start = clock.now
            // Pre-change path resolved each account independently against Keychain.
            var resolved = 0
            for accountID in accountIDs {
                let single = await resolver.backends(forAccountIDs: [accountID], builtInBackends: [:])
                if single[accountID] != nil { resolved += 1 }
            }
            let elapsed = clock.now - start
            #expect(resolved == 4)
            return await (Self.milliseconds(elapsed), secrets.readCount)
        }

        func measureMemoizedBatch() async throws -> (ms: Double, reads: Int) {
            let secrets = CountingSecretStore(delayNanoseconds: delayNs)
            try await secrets.setAPIKey("sk-bench", for: provider.id)
            let resolver = AIProviderBackendResolver(defaults: defaults, secretStore: secrets)
            let start = clock.now
            let batch = await resolver.backends(forAccountIDs: accountIDs, builtInBackends: [:])
            let elapsed = clock.now - start
            #expect(batch.count == 4)
            return await (Self.milliseconds(elapsed), secrets.readCount)
        }

        _ = try await measurePerAccountUnmemoized()
        _ = try await measureMemoizedBatch()

        let runs = 7
        var unmemoMs: [Double] = []
        var memoMs: [Double] = []
        var unmemoReads = 0
        var memoReads = 0

        for run in 0 ..< runs {
            if run.isMultiple(of: 2) {
                let u = try await measurePerAccountUnmemoized()
                let m = try await measureMemoizedBatch()
                unmemoMs.append(u.ms)
                unmemoReads += u.reads
                memoMs.append(m.ms)
                memoReads += m.reads
            } else {
                let m = try await measureMemoizedBatch()
                let u = try await measurePerAccountUnmemoized()
                memoMs.append(m.ms)
                memoReads += m.reads
                unmemoMs.append(u.ms)
                unmemoReads += u.reads
            }
        }

        #expect(unmemoReads == runs * 4)
        #expect(memoReads == runs)
        let uMed = Self.median(unmemoMs)
        let mMed = Self.median(memoMs)
        print(
            String(
                format: "PERF ai.resolver.memoize runs=%d accounts=4 unmemo_ms_med=%.2f [%.2f..%.2f] memo_ms_med=%.2f [%.2f..%.2f] speedup=%.2fx reads_per_run=%d->%d",
                runs,
                uMed, unmemoMs.min() ?? 0, unmemoMs.max() ?? 0,
                mMed, memoMs.min() ?? 0, memoMs.max() ?? 0,
                uMed / max(mMed, 0.001),
                unmemoReads / runs,
                memoReads / runs
            )
        )
    }

    private static func makeDefaults() throws -> UserDefaults {
        let suiteName = "AIProviderResolverPerfTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }

    private static func milliseconds(_ duration: Duration) -> Double {
        let (sec, atto) = duration.components
        return Double(sec) * 1000.0 + Double(atto) / 1e15
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        let mid = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
    }
}
