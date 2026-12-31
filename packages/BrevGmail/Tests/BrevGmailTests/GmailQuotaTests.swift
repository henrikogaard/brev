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

@Suite("Gmail quota")
struct GmailQuotaTests {
    @Test("each request costs what Google's list says", arguments: [
        ("GET", "/users/me/profile", nil, 1),
        ("GET", "/users/me/history", nil, 2),
        ("GET", "/users/me/labels", nil, 1),
        ("GET", "/users/me/labels/INBOX", nil, 1),
        ("POST", "/users/me/labels", nil, 5),
        ("GET", "/users/me/messages", nil, 5),
        ("GET", "/users/me/messages/1", "metadata", 20),
        ("GET", "/users/me/messages/1", "full", 60),
        ("GET", "/users/me/messages/1", nil, 60),
        ("GET", "/users/me/messages/1/attachments/a", nil, 20),
        ("POST", "/users/me/messages/1/modify", nil, 5),
        ("POST", "/users/me/messages/1/trash", nil, 20),
        ("POST", "/users/me/messages/1/untrash", nil, 5),
        ("DELETE", "/users/me/messages/1", nil, 10),
        ("POST", "/users/me/messages/batchModify", nil, 50),
        ("POST", "/users/me/messages/send", nil, 100),
        ("GET", "/users/me/threads/1", "metadata", 40),
        ("GET", "/users/me/drafts", nil, 5),
        ("GET", "/users/me/drafts/1", "metadata", 20),
        ("PUT", "/users/me/drafts/1", nil, 15),
        ("POST", "/users/me/drafts", nil, 10),
        ("POST", "/users/me/drafts/send", nil, 100),
        ("GET", "/users/me/settings/sendAs", nil, 1)
    ] as [(String, String, String?, Int)])
    func costs(method: String, path: String, format: String?, units: Int) throws {
        let request = try GmailAPIRequest(
            method: #require(GmailAPIRequest.Method(rawValue: method)), path: path,
            queryItems: format.map { [URLQueryItem(name: "format", value: $0)] } ?? []
        )
        #expect(GmailQuotaCost.units(for: request) == units)
    }

    @Test("a long background fetch never spends more than its share of a minute")
    func backgroundIsPaced() async throws {
        let clock = QuotaClock()
        let transport = Self.transport(clock: clock)
        let ids = (0 ..< 400).map { "m\($0)" }

        let result = try await GmailRequestPriority.$current.withValue(.background) {
            try await transport.getMessages(
                messageIDs: ids, format: .metadata, metadataHeaders: [], maxConcurrentRequests: 10
            )
        }

        #expect(result.values.allSatisfy { (try? $0.get()) != nil })
        // 400 messages cost 8,000 units, so they need three minutes at 3,600 a minute.
        #expect(clock.elapsed >= 120)
        #expect(clock.elapsed < 180)
        #expect(clock.largestMinute(cost: 500) <= GmailQuotaWindow.backgroundCeiling)
        #expect(transport.retryAvailableAt == nil)
    }

    @Test("opening a message doesn't wait for a background fetch")
    func openingGoesAhead() async throws {
        let clock = QuotaClock()
        let transport = Self.transport(clock: clock)
        _ = try await GmailRequestPriority.$current.withValue(.background) {
            try await transport.getMessages(
                messageIDs: (0 ..< 175).map { "m\($0)" }, format: .metadata, metadataHeaders: [], maxConcurrentRequests: 10
            )
        }
        #expect(transport.spentQuotaUnits == 3500)
        let before = clock.elapsed

        _ = try await transport.getMessage(messageID: "open", format: .full)

        #expect(clock.elapsed == before)
        #expect(transport.spentQuotaUnits == 3560)
    }

    @Test("the first 250 messages of a new account need no wait for quota")
    func firstSyncIsNotPaced() async throws {
        let clock = QuotaClock()
        let transport = Self.transport(clock: clock)
        _ = try await transport.getMessages(
            messageIDs: (0 ..< 250).map { "m\($0)" }, format: .metadata, metadataHeaders: [], maxConcurrentRequests: 10
        )
        #expect(clock.elapsed < 10)
    }

    @Test("a clock that stands still can't stop a request")
    func frozenClock() async throws {
        let transport = GmailAPITransport(
            accessTokenProvider: QuotaTokenProvider(), httpExecutor: Self.executor(clock: nil),
            now: { Date(timeIntervalSince1970: 1_800_000_000) }, sleep: { _ in }
        )
        let result = try await GmailRequestPriority.$current.withValue(.background) {
            try await transport.getMessages(
                messageIDs: (0 ..< 400).map { "m\($0)" }, format: .metadata, metadataHeaders: [], maxConcurrentRequests: 10
            )
        }
        #expect(result.count == 400)
    }

    @Test("a refusal is explained without Google's own words", arguments: [
        GmailAPIError.quotaExceeded(reason: .rateLimitExceeded, retryAfter: nil),
        .quotaExceeded(reason: .userRateLimitExceeded, retryAfter: 30),
        .quotaExceeded(reason: .dailyLimitExceeded, retryAfter: nil),
        .retryable(statusCode: 429, retryAfter: nil)
    ])
    func plainWords(error: GmailAPIError) {
        #expect(!error.localizedDescription.contains("Exceeded"))
        #expect(!error.localizedDescription.contains("429"))
    }

    private static func transport(clock: QuotaClock) -> GmailAPITransport {
        GmailAPITransport(
            accessTokenProvider: QuotaTokenProvider(), httpExecutor: executor(clock: clock),
            now: { clock.now }, sleep: { clock.advance(by: Double($0) / 1_000_000_000) }
        )
    }

    private static func executor(clock: QuotaClock?) -> BatchScriptedExecutor {
        BatchScriptedExecutor { request in
            guard request.url?.path == "/batch/gmail/v1" else { return .json(GmailBatchFetchTests.messageJSON("one")) }
            clock?.noteBatch()
            return .batch(GmailBatchFetchTests.batchIDs(in: request).enumerated().map { index, id in
                GmailBatchFetchTests.part(id: "response-item-\(index)", status: 200, body: GmailBatchFetchTests.messageJSON(id))
            })
        }
    }
}

private struct QuotaTokenProvider: GmailAccessTokenProvider {
    func accessToken() async throws -> String { "token" }
}

/// A clock that only sleeping moves, so a wait of minutes takes no time.
private final class QuotaClock: @unchecked Sendable {
    private let lock = NSLock()
    private var seconds: TimeInterval = 0
    private var batches: [TimeInterval] = []

    var elapsed: TimeInterval { lock.withLock { seconds } }
    var now: Date { Date(timeIntervalSince1970: 1_800_000_000 + elapsed) }

    func advance(by interval: TimeInterval) { lock.withLock { seconds += interval } }
    func noteBatch() { lock.withLock { batches.append(seconds) } }

    /// The most units that batches of `cost` have spent within any minute.
    func largestMinute(cost: Int) -> Int {
        // A date can't tell apart what is less than a microsecond away, so the minute ends a little early.
        lock.withLock { batches.map { start in batches.filter { $0 >= start && $0 < start + 59.99 }.count * cost }.max() ?? 0 }
    }
}
