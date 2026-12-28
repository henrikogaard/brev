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

@testable import BrevAvatars
import Foundation
import Testing

@Suite("AvatarResolver domain-level BIMI and favicon deduplication", .serialized)
struct AvatarDomainDeduplicationTests {
    private struct MockResponse: Sendable {
        let data: Data
        let statusCode: Int
        let contentType: String
        let delayMicroseconds: UInt32
    }

    private final class DomainRequestRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private let routes: [String: MockResponse]
        private let defaultResponse: MockResponse
        private var recordedURLs: [URL] = []

        init(
            routes: [String: MockResponse] = [:],
            defaultResponse: MockResponse = MockResponse(
                data: Data(),
                statusCode: 404,
                contentType: "application/octet-stream",
                delayMicroseconds: 0
            )
        ) {
            self.routes = routes
            self.defaultResponse = defaultResponse
        }

        var urls: [URL] {
            lock.withLock { recordedURLs }
        }

        func response(for request: URLRequest) -> MockResponse {
            lock.withLock {
                if let url = request.url {
                    recordedURLs.append(url)
                    return routes[url.path] ?? defaultResponse
                }
                return defaultResponse
            }
        }
    }

    private final class DomainAvatarURLProtocol: URLProtocol {
        static var recorder: DomainRequestRecorder?

        override static func canInit(with _: URLRequest) -> Bool { true }
        override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            let mock = Self.recorder?.response(for: request)
                ?? MockResponse(data: Data(), statusCode: 404, contentType: "application/octet-stream", delayMicroseconds: 0)
            if mock.delayMicroseconds > 0 {
                usleep(mock.delayMicroseconds)
            }
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: mock.statusCode,
                httpVersion: nil,
                headerFields: ["Content-Type": mock.contentType]
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: mock.data)
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }

    private actor CountingBIMIResolver: AvatarBIMIRecordResolving {
        let logoURL: URL?
        private(set) var lookupCount = 0

        init(logoURL: URL?) {
            self.logoURL = logoURL
        }

        func logoURL(for _: String) async -> URL? {
            lookupCount += 1
            await Task.yield()
            return logoURL
        }
    }

    private actor CountingDMARCResolver: AvatarDMARCPolicyResolving {
        let policy: DMARCPolicy
        private(set) var lookupCount = 0

        init(policy: DMARCPolicy) {
            self.policy = policy
        }

        func policy(for _: String) async -> DMARCPolicy {
            lookupCount += 1
            await Task.yield()
            return policy
        }
    }

    private static func makeSession(recorder: DomainRequestRecorder) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        DomainAvatarURLProtocol.recorder = recorder
        configuration.protocolClasses = [DomainAvatarURLProtocol.self]
        return URLSession(configuration: configuration)
    }

    @Test("10 distinct senders on one domain share a single favicon lookup concurrently and sequentially")
    func faviconDomainDeduplicationAcrossSenders() async {
        let favicon = Data([0x00, 0x00, 0x01, 0x00, 0x01])
        let recorder = DomainRequestRecorder(routes: [
            "/apple-touch-icon.png": MockResponse(
                data: Data(),
                statusCode: 404,
                contentType: "text/plain",
                delayMicroseconds: 2000
            ),
            "/favicon.ico": MockResponse(
                data: favicon,
                statusCode: 200,
                contentType: "image/x-icon",
                delayMicroseconds: 2000
            )
        ])
        let resolver = AvatarResolver(
            preferences: AvatarPreferences(useContacts: false, useFavicon: true),
            urlSession: Self.makeSession(recorder: recorder),
            contactPhotoProvider: NoContactPhotoProvider()
        )

        // First 5 senders resolve concurrently (single-flight domain coalescing).
        let concurrentAvatars = await withTaskGroup(of: ResolvedAvatar.self) { group in
            for idx in 0 ..< 5 {
                group.addTask {
                    await resolver.resolve(email: "sender\(idx)@acme.test", displayName: "Sender \(idx)")
                }
            }
            var results: [ResolvedAvatar] = []
            for await avatar in group {
                results.append(avatar)
            }
            return results
        }
        #expect(concurrentAvatars.count == 5)
        #expect(concurrentAvatars.allSatisfy { $0.source == .favicon && $0.imageData == favicon })

        // Next 5 senders hit the cached domain entry with zero additional HTTP probes.
        for idx in 5 ..< 10 {
            let avatar = await resolver.resolve(email: "sender\(idx)@acme.test", displayName: "Sender \(idx)")
            #expect(avatar.source == .favicon)
            #expect(avatar.imageData == favicon)
        }

        // 20 probes -> 2 probes across 10 unique senders on acme.test.
        #expect(recorder.urls.map(\.absoluteString) == [
            "https://acme.test/apple-touch-icon.png",
            "https://acme.test/favicon.ico"
        ])
    }

    @Test("negative favicon domain misses are cached across senders and invalidated by clearCache")
    func negativeFaviconDomainMissCachingAndInvalidation() async {
        let recorder = DomainRequestRecorder()
        let resolver = AvatarResolver(
            preferences: AvatarPreferences(useContacts: false, useFavicon: true),
            urlSession: Self.makeSession(recorder: recorder),
            contactPhotoProvider: NoContactPhotoProvider()
        )

        for idx in 0 ..< 10 {
            let avatar = await resolver.resolve(email: "user\(idx)@missing.test", displayName: nil)
            #expect(avatar.source == .initials)
        }
        // 30 probes -> 3 probes for a domain with no favicon.
        #expect(recorder.urls.count == 3)

        await resolver.clearCache()
        let afterClear = await resolver.resolve(email: "user0@missing.test", displayName: nil)
        #expect(afterClear.source == .initials)
        #expect(recorder.urls.count == 6)
    }

    @Test("10 distinct senders on one domain share a single BIMI DNS, DMARC, and SVG fetch")
    func bimiDomainDeduplicationAcrossSenders() async {
        let svg = Data("""
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 32 32">
          <rect width="32" height="32"/>
        </svg>
        """.utf8)
        let logoURL = URL(string: "https://brand.company.test/logo.svg")!
        let recorder = DomainRequestRecorder(routes: [
            "/logo.svg": MockResponse(
                data: svg,
                statusCode: 200,
                contentType: "image/svg+xml",
                delayMicroseconds: 2000
            )
        ])
        let bimiResolver = CountingBIMIResolver(logoURL: logoURL)
        let dmarcResolver = CountingDMARCResolver(policy: .reject)
        let resolver = AvatarResolver(
            preferences: AvatarPreferences(useContacts: false, useBIMI: true),
            urlSession: Self.makeSession(recorder: recorder),
            contactPhotoProvider: NoContactPhotoProvider(),
            bimiRecordResolver: bimiResolver,
            dmarcPolicyResolver: dmarcResolver
        )

        let results = await withTaskGroup(of: ResolvedAvatar.self) { group in
            for idx in 0 ..< 10 {
                group.addTask {
                    await resolver.resolve(email: "team\(idx)@company.test", displayName: "Team \(idx)")
                }
            }
            var avatars: [ResolvedAvatar] = []
            for await avatar in group {
                avatars.append(avatar)
            }
            return avatars
        }

        #expect(results.count == 10)
        #expect(results.allSatisfy { $0.source == .bimi && $0.imageData == svg })
        #expect(await bimiResolver.lookupCount == 1)
        #expect(await dmarcResolver.lookupCount == 1)
        #expect(recorder.urls.map(\.absoluteString) == ["https://brand.company.test/logo.svg"])
    }

    @Test("alternating Release benchmark: 10 senders on shared domain with vs without domain coalescing")
    func alternatingSharedDomainBenchmark() async {
        let favicon = Data([0x00, 0x00, 0x01, 0x00, 0x01])
        let routes: [String: MockResponse] = [
            "/apple-touch-icon.png": MockResponse(
                data: Data(),
                statusCode: 404,
                contentType: "text/plain",
                delayMicroseconds: 2000
            ),
            "/favicon.ico": MockResponse(
                data: favicon,
                statusCode: 200,
                contentType: "image/x-icon",
                delayMicroseconds: 2000
            )
        ]
        let clock = ContinuousClock()

        func runUncoalescedPerSender() async -> (ms: Double, requests: Int) {
            let recorder = DomainRequestRecorder(routes: routes)
            let session = Self.makeSession(recorder: recorder)
            let start = clock.now
            // Pre-change behavior: each distinct email on the same domain ran its own favicon probe.
            for idx in 0 ..< 10 {
                let perSenderResolver = AvatarResolver(
                    preferences: AvatarPreferences(useContacts: false, useFavicon: true),
                    urlSession: session,
                    contactPhotoProvider: NoContactPhotoProvider()
                )
                let avatar = await perSenderResolver.resolve(email: "person\(idx)@shared.test", displayName: nil)
                #expect(avatar.source == .favicon)
            }
            let elapsed = clock.now - start
            return (Self.milliseconds(elapsed), recorder.urls.count)
        }

        func runDomainCoalesced() async -> (ms: Double, requests: Int) {
            let recorder = DomainRequestRecorder(routes: routes)
            let session = Self.makeSession(recorder: recorder)
            let resolver = AvatarResolver(
                preferences: AvatarPreferences(useContacts: false, useFavicon: true),
                urlSession: session,
                contactPhotoProvider: NoContactPhotoProvider()
            )
            let start = clock.now
            for idx in 0 ..< 10 {
                let avatar = await resolver.resolve(email: "person\(idx)@shared.test", displayName: nil)
                #expect(avatar.source == .favicon)
            }
            let elapsed = clock.now - start
            return (Self.milliseconds(elapsed), recorder.urls.count)
        }

        _ = await runUncoalescedPerSender()
        _ = await runDomainCoalesced()

        let runs = 7
        var uncoalescedMs: [Double] = []
        var coalescedMs: [Double] = []
        var uncoalescedRequests = 0
        var coalescedRequests = 0

        for run in 0 ..< runs {
            if run.isMultiple(of: 2) {
                let u = await runUncoalescedPerSender()
                let c = await runDomainCoalesced()
                uncoalescedMs.append(u.ms)
                uncoalescedRequests += u.requests
                coalescedMs.append(c.ms)
                coalescedRequests += c.requests
            } else {
                let c = await runDomainCoalesced()
                let u = await runUncoalescedPerSender()
                coalescedMs.append(c.ms)
                coalescedRequests += c.requests
                uncoalescedMs.append(u.ms)
                uncoalescedRequests += u.requests
            }
        }

        #expect(uncoalescedRequests == runs * 20)
        #expect(coalescedRequests == runs * 2)

        let uMed = Self.median(uncoalescedMs)
        let cMed = Self.median(coalescedMs)
        print(
            String(
                format: "PERF avatars.domain-coalesce runs=%d senders=10 uncoalesced_ms_med=%.2f [%.2f..%.2f] coalesced_ms_med=%.2f [%.2f..%.2f] speedup=%.2fx http_requests=%d->%d",
                runs,
                uMed, uncoalescedMs.min() ?? 0, uncoalescedMs.max() ?? 0,
                cMed, coalescedMs.min() ?? 0, coalescedMs.max() ?? 0,
                uMed / max(cMed, 0.001),
                uncoalescedRequests / runs,
                coalescedRequests / runs
            )
        )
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
