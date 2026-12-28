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
@testable import BrevMail
@preconcurrency import CoreSpotlight
import Darwin
import Foundation
import Testing

@Suite("Spotlight launch deferral and SignInCodeDetector pre-screen performance", .serialized)
struct SpotlightLaunchPerformanceTests {
    private actor RecordingSpotlightClient: SpotlightIndexClient {
        private(set) var indexedBatches: [[String]] = []
        private(set) var deleteAllCalls = 0
        private(set) var deletedDomains: [[String]] = []

        var allItemIDs: [String] {
            indexedBatches.flatMap { $0 }
        }

        func indexSearchableItems(_ items: [CSSearchableItem]) async throws {
            indexedBatches.append(items.map(\.uniqueIdentifier))
        }

        func deleteSearchableItems(withIdentifiers _: [String]) async throws {}

        func deleteSearchableItems(withDomainIdentifiers domainIdentifiers: [String]) async throws {
            deletedDomains.append(domainIdentifiers)
        }

        func deleteAllSearchableItems() async throws {
            deleteAllCalls += 1
        }
    }

    private static let inboxFolder = Folder(id: "INBOX", name: "Inbox", role: .inbox)

    private static func makeHeader(
        id: String,
        subject: String = "Weekly project sync",
        snippet: String = "Notes from the architecture review are ready."
    ) -> MessageHeader {
        MessageHeader(
            id: id,
            threadID: "t-\(id)",
            folderID: "INBOX",
            from: Correspondent(name: "Alice", email: "alice@example.org"),
            to: [Correspondent(name: "Henrik", email: "henrik@example.org")],
            subject: subject,
            snippet: snippet,
            date: Date(timeIntervalSince1970: 1_760_000_000)
        )
    }

    /// Time that passes only when a test says so.
    private actor ManualTime {
        private(set) var delays: [Duration] = []
        private var sleepers: [AsyncStream<Void>.Continuation] = []

        func sleep(_ delay: Duration) async throws {
            delays.append(delay)
            let (time, sleeper) = AsyncStream.makeStream(of: Void.self)
            sleepers.append(sleeper)
            for await _ in time {}
            try Task.checkCancellation()
        }

        func pass() {
            sleepers.forEach { $0.finish() }
            sleepers = []
        }
    }

    private static func makeIndexer(client: RecordingSpotlightClient, time: ManualTime) -> CoreSpotlightIndexer {
        CoreSpotlightIndexer(
            client: client,
            isEnabled: { true },
            isMockMode: { false },
            batchSize: 50,
            launchDeferral: .seconds(3600),
            debounceDuration: .seconds(1),
            sleep: { try await time.sleep($0) }
        )
    }

    /// Waits for something that runs in the background, for a long time on a busy machine.
    private static func wait(until isDone: () async -> Bool) async throws {
        for _ in 0 ..< 6000 {
            if await isDone() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("It never happened.")
    }

    @Test("pages that load during launch reach Spotlight as one batch, after the launch window")
    func launchDeferralAndPaginationCoalescing() async throws {
        let spy = RecordingSpotlightClient()
        let time = ManualTime()
        let indexer = Self.makeIndexer(client: spy, time: time)
        for page in [1 ... 20, 11 ... 35, 36 ... 50] {
            await indexer.scheduleIndexCachedHeaders(
                page.map { Self.makeHeader(id: "msg-\($0)") }, accountID: "imap:a@example.org",
                folders: [Self.inboxFolder]
            )
        }

        // A page that is replaced before it starts to wait never does.
        try await Self.wait { await !time.delays.isEmpty }
        #expect(await time.delays.allSatisfy { $0 > .seconds(3000) })
        #expect(await spy.indexedBatches.isEmpty)

        try await Self.wait {
            await time.pass()
            return await !spy.indexedBatches.isEmpty
        }
        #expect(await spy.indexedBatches.map(\.count) == [50])
    }

    @Test("message removal, account purge, and global purge cancel pending scheduled donations")
    func removalAndPurgeCancelPendingDonations() async throws {
        let spy = RecordingSpotlightClient()
        let time = ManualTime()
        let indexer = Self.makeIndexer(client: spy, time: time)
        let headers = [Self.makeHeader(id: "keep-1"), Self.makeHeader(id: "drop-1")]
        await indexer.scheduleIndexCachedHeaders(headers, accountID: "acct-keep", folders: [Self.inboxFolder])
        await indexer.scheduleIndexCachedHeaders(headers, accountID: "acct-purge", folders: [Self.inboxFolder])

        await indexer.removeMessages(accountID: "acct-keep", folderID: "INBOX", messageIDs: ["drop-1"])
        await indexer.purgeAccount(accountID: "acct-purge")

        try await Self.wait {
            await time.pass()
            return await !spy.indexedBatches.isEmpty
        }
        // Gives the purged account a chance to show up.
        try await Task.sleep(for: .milliseconds(60))

        let decoded = await spy.allItemIDs.compactMap(CoreSpotlightItemIdentifier.init(uniqueIdentifier:))
        #expect(decoded.count == 1)
        #expect(decoded.first?.accountID == "acct-keep")
        #expect(decoded.first?.messageID == "keep-1")

        // Global purge cancels newly scheduled donations before flush.
        let spyAll = RecordingSpotlightClient()
        let timeAll = ManualTime()
        let indexerAll = Self.makeIndexer(client: spyAll, time: timeAll)
        await indexerAll.scheduleIndexCachedHeaders(headers, accountID: "acct-1", folders: [Self.inboxFolder])
        await indexerAll.purgeAll()
        for _ in 0 ..< 10 {
            await timeAll.pass()
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await spyAll.indexedBatches.isEmpty)
        #expect(await spyAll.deleteAllCalls == 1)
    }

    @Test("fast UTF-8 pre-screen preserves exact redaction and detection edge cases")
    func preScreenParityEdgeCases() {
        // Ordinary text without digits or scheme separators fast-rejects.
        #expect(!SignInCodeDetector.mayContainCandidate("Weekly planning meeting"))
        #expect(!SignInCodeDetector.mayContainCandidate("See you tomorrow afternoon."))

        // Split across subject + snippet still redacts via combined check.
        let split = CoreSpotlightIndexer.redactedSubjectAndSnippet(
            subject: "Your verification code is",
            snippet: "482910"
        )
        #expect(split.snippet == "••••••")

        // Forbidden bracket in subject must not prevent snippet redaction.
        let bracketedSubject = CoreSpotlightIndexer.redactedSubjectAndSnippet(
            subject: "[Auth] Account login",
            snippet: "Verification code: 482910"
        )
        #expect(bracketedSubject.subject == "[Auth] Account login")
        #expect(bracketedSubject.snippet?.contains("482910") == false)

        // Unicode control characters and full-width digit collisions stay rejected.
        #expect(SignInCodeDetector.detect(in: "Verification code: 123456\u{202E}") == nil)
        #expect(
            SignInCodeDetector.detect(
                in: "Verification code: １２３４５６\nSign in: https://login.example.test/session"
            ) == nil
        )
        #expect(
            SignInCodeDetector.detect(in: "Sign in: https://login.example.test/session")
                == .link(destination: "https://login.example.test/session", host: "login.example.test")
        )
    }

    @Test("alternating Release CPU benchmark: 2,000 headers legacy regex redaction vs UTF-8 pre-screen")
    func alternatingRedactionCPUBenchmark() {
        let corpus: [(subject: String, snippet: String)] = (0 ..< 2000).map { idx in
            switch idx % 20 {
            case 0:
                return ("Your verification code is \(100_000 + idx)", "Enter verification code \(100_000 + idx) to sign in.")
            case 1:
                return ("Order confirmation #\(5000 + idx)", "Total amount 129.00 NOK, shipping date 2026-10-15.")
            case 2:
                return ("Project notes Q3", "Updated roadmap for the upcoming release milestone.")
            case 3:
                return (
                    "Sign in to login.example.test",
                    "Sign in to login.example.test: https://login.example.test/magic?t=\(idx)"
                )
            default:
                return (
                    "Re: Architecture discussion and follow-up notes",
                    "Thanks for sending over the summary, let us review the open points before Friday."
                )
            }
        }

        // Exact parity check between legacy unconditional regex path and optimized path.
        let legacyBaseline = corpus.map { LegacySpotlightRedactor.redactedSubjectAndSnippet(
            subject: $0.subject,
            snippet: $0.snippet
        ) }
        let optimizedBaseline = corpus.map { CoreSpotlightIndexer.redactedSubjectAndSnippet(
            subject: $0.subject,
            snippet: $0.snippet
        ) }
        for index in corpus.indices {
            #expect(optimizedBaseline[index].subject == legacyBaseline[index].subject)
            #expect(optimizedBaseline[index].snippet == legacyBaseline[index].snippet)
        }

        func runLegacy() -> Double {
            let start = Self.threadCPUMilliseconds()
            var nonEmpty = 0
            for entry in corpus {
                let result = LegacySpotlightRedactor.redactedSubjectAndSnippet(subject: entry.subject, snippet: entry.snippet)
                if result.snippet != nil { nonEmpty &+= 1 }
            }
            let elapsed = Self.threadCPUMilliseconds() - start
            #expect(nonEmpty == corpus.count)
            return elapsed
        }

        func runOptimized() -> Double {
            let start = Self.threadCPUMilliseconds()
            var nonEmpty = 0
            for entry in corpus {
                let result = CoreSpotlightIndexer.redactedSubjectAndSnippet(subject: entry.subject, snippet: entry.snippet)
                if result.snippet != nil { nonEmpty &+= 1 }
            }
            let elapsed = Self.threadCPUMilliseconds() - start
            #expect(nonEmpty == corpus.count)
            return elapsed
        }

        _ = runLegacy()
        _ = runOptimized()

        let runs = 7
        var legacySamples: [Double] = []
        var optimizedSamples: [Double] = []
        for run in 0 ..< runs {
            if run.isMultiple(of: 2) {
                legacySamples.append(runLegacy())
                optimizedSamples.append(runOptimized())
            } else {
                optimizedSamples.append(runOptimized())
                legacySamples.append(runLegacy())
            }
        }

        let legacyMed = Self.median(legacySamples)
        let optimizedMed = Self.median(optimizedSamples)
        print(
            String(
                format: "PERF mail.spotlight.redaction runs=%d headers=%d legacy_cpu_ms_med=%.3f [%.3f..%.3f] optimized_cpu_ms_med=%.3f [%.3f..%.3f] speedup=%.2fx",
                runs,
                corpus.count,
                legacyMed, legacySamples.min() ?? 0, legacySamples.max() ?? 0,
                optimizedMed, optimizedSamples.min() ?? 0, optimizedSamples.max() ?? 0,
                legacyMed / max(optimizedMed, 0.0001)
            )
        )
        #expect(optimizedMed < legacyMed)
    }

    private static func threadCPUMilliseconds() -> Double {
        var ts = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
        return Double(ts.tv_sec) * 1000.0 + Double(ts.tv_nsec) / 1_000_000.0
    }

    private static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        let mid = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[mid - 1] + sorted[mid]) / 2 : sorted[mid]
    }
}

/// Pre-change unconditional 3-pass regex redactor kept strictly inside this test
/// file to benchmark exact before/after CPU cost in alternating Release runs.
private enum LegacySpotlightRedactor {
    private static let maxContentDescriptionLength = 500
    private static let redactedCodePlaceholder = "••••••"

    private static let forbiddenBracketRegex = try! NSRegularExpression(pattern: #"[<>\[\]{}]"#, options: [.caseInsensitive])
    private static let excludedContextRegex = try! NSRegularExpression(
        pattern: #"\b(?:order|order\s+number|ordre\w*|bestilling\w*|invoice|faktura\w*|price|pris|amount|beløp|phone|telefon\w*|date|dato|unsubscribe|avmeld\w*|meld\s+av)\b"#,
        options: [.caseInsensitive]
    )
    private static let tokenRegex = try! NSRegularExpression(pattern: #"[\p{L}\p{N}_]+"#, options: [.caseInsensitive])
    private static let linkRegex = try! NSRegularExpression(
        pattern: #"\b[a-z][a-z0-9+.-]*://[^\s]+"#,
        options: [.caseInsensitive]
    )

    static func redactedSubjectAndSnippet(
        subject: String,
        snippet: String
    ) -> (subject: String, snippet: String?) {
        var safeSubject = subject.trimmingCharacters(in: .whitespacesAndNewlines)
        var safeSnippet = snippet.trimmingCharacters(in: .whitespacesAndNewlines)

        let candidates: [SignInCandidate] = [
            legacyDetect(in: safeSubject),
            legacyDetect(in: safeSnippet),
            legacyDetect(in: "\(safeSubject)\n\(safeSnippet)")
        ].compactMap { $0 }

        for candidate in candidates {
            switch candidate {
            case .code(let code):
                safeSubject = safeSubject.replacingOccurrences(of: code, with: redactedCodePlaceholder)
                safeSnippet = safeSnippet.replacingOccurrences(of: code, with: redactedCodePlaceholder)
            case .link(let destination, _):
                safeSubject = safeSubject.replacingOccurrences(of: destination, with: "")
                safeSnippet = safeSnippet.replacingOccurrences(of: destination, with: "")
            }
        }

        safeSubject = safeSubject.trimmingCharacters(in: .whitespacesAndNewlines)
        safeSnippet = safeSnippet.trimmingCharacters(in: .whitespacesAndNewlines)
        if safeSnippet.count > maxContentDescriptionLength {
            safeSnippet = String(safeSnippet.prefix(maxContentDescriptionLength))
        }
        return (safeSubject, safeSnippet.isEmpty ? nil : safeSnippet)
    }

    private static func legacyDetect(in text: String) -> SignInCandidate? {
        guard text.utf8.count <= 65536,
              !text.unicodeScalars.contains(where: { scalar in
                  CharacterSet.controlCharacters.contains(scalar)
                      && scalar != "\n" && scalar != "\r" && scalar != "\t"
              }),
              forbiddenBracketRegex.firstMatch(in: text, range: NSRange(text.startIndex ..< text.endIndex, in: text)) == nil,
              excludedContextRegex.firstMatch(in: text, range: NSRange(text.startIndex ..< text.endIndex, in: text)) == nil
        else { return nil }

        let fullRange = NSRange(text.startIndex ..< text.endIndex, in: text)
        let tokens = tokenRegex.matches(in: text, range: fullRange)
            .compactMap { Range($0.range, in: text) }
            .filter { text[$0].contains(where: \.isNumber) }
        guard tokens.count <= 128 else { return nil }
        let links = linkRegex.matches(in: text, range: fullRange)
        if tokens.isEmpty, links.isEmpty {
            return nil
        }
        return SignInCodeDetector.detect(in: text)
    }
}
