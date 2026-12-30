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
import BrevSettings
import Foundation
import Testing

@Suite("Mail UI responsiveness, WebKit residency, and compose latency budgets")
@MainActor
struct MailResponsivenessBudgetTests {
    @Test("120-message mega-thread windowing and WebKit residency stay within hard caps")
    func megaThreadWindowAndWebViewResidencyBudget() {
        let headers: [MessageHeader] = (0 ..< 120).map { idx in
            MessageHeader(
                id: "m-\(idx)",
                threadID: "mega",
                folderID: "inbox",
                from: Correspondent(name: "Participant \(idx % 7)", email: "p\(idx % 7)@example.org"),
                subject: "Mega-thread coordination",
                snippet: "Checkpoint \(idx)",
                date: Date(timeIntervalSince1970: 1_780_000_000 + Double(idx * 60))
            )
        }

        let clock = ContinuousClock()
        let start = clock.now
        let items = ThreadConversationWindowPolicy.windowItems(
            visibleHeaders: headers,
            order: .oldestFirst,
            expandedMessageIDs: [headers[119].id],
            selectedMessageID: headers[119].id,
            revealedExtraCount: 0,
            unfoldAll: false
        )
        let windowElapsed = clock.now - start

        // 2 starter anchors + 1 folded banner + 20 active recent cards = 23 mounted items (<< 120).
        #expect(items.count == 23)
        #expect(windowElapsed < .milliseconds(50))

        // Expanding 64 HTML cards in sequence never exceeds the 16-WebView residency cap
        // and preserves measured heights across LRU demotions.
        let pool = ThreadConversationRenderPool()
        var demotedIDs: Set<MessageHeader.ID> = []
        for idx in 0 ..< 64 {
            let id = "m-\(idx)"
            pool.recordMeasuredHeight(CGFloat(240 + idx), for: id)
            pool.registerActiveWebView(for: id) {
                demotedIDs.insert(id)
            }
            #expect(pool.activeWebViewCount <= ThreadConversationRenderPool.defaultActiveWebViewLimit)
        }
        #expect(pool.activeWebViewCount == ThreadConversationRenderPool.defaultActiveWebViewLimit)
        #expect(demotedIDs.count == 64 - ThreadConversationRenderPool.defaultActiveWebViewLimit)
        #expect(pool.measuredHeight(for: "m-0") == 240)
        #expect(pool.measuredHeight(for: "m-63") == 303)
    }

    @Test("ComposeQuoteEditGuard per-keystroke latency stays well within budget on a 120 KB quoted thread")
    func composeQuoteGuardKeystrokeBudget() {
        let marker = "On Dec 23, 2026, at 09:00, Release Bot <bot@example.org> wrote:"
        let quotedLines = (0 ..< 1600)
            .map { "> Line \($0): diagnostic log output and quoted discussion text for stress testing." }
            .joined(separator: "\n")
        let quoteTail = "\n\n\(marker)\n\(quotedLines)"
        let protection = ComposeQuoteProtection(marker: marker, edge: .bottom)

        let initialBuffer = NSMutableString(string: "Hi team,\n" + quoteTail)
        let initialRange = ComposeQuoteEditGuard.protectedRange(in: initialBuffer, protection: protection)
        #expect(initialRange != nil)
        let hintLength = initialRange?.length

        let clock = ContinuousClock()
        let start = clock.now
        for step in 0 ..< 200 {
            initialBuffer.insert("x", at: 9 + step)
            let range = ComposeQuoteEditGuard.protectedRange(
                in: initialBuffer,
                protection: protection,
                expectedLengthHint: hintLength
            )
            #expect(range?.length == hintLength)
        }
        let elapsed = clock.now - start
        #expect(elapsed < .milliseconds(150))
    }

    @Test("10k-header J/K selection and production tail-page adoption stay within budget")
    func tenThousandHeaderSelectionAndPaginationBudget() {
        let initialHeaders: [MessageHeader] = (0 ..< 10000).map { idx in
            MessageHeader(
                id: "INBOX:\(idx)",
                threadID: "t-\(idx)",
                folderID: "INBOX",
                from: Correspondent(email: "s\(idx % 50)@example.org"),
                subject: "Row \(idx)",
                snippet: "Preview \(idx)",
                date: Date(timeIntervalSince1970: 1_780_000_000 - Double(idx))
            )
        }
        let navigation = MailNavigationState(
            selectedFolderID: "INBOX",
            selectedMessageID: "INBOX:0",
            currentFolderHeaders: initialHeaders
        )
        #expect(navigation.selectedHeader?.id == "INBOX:0")

        let clock = ContinuousClock()
        let start = clock.now
        for step in 0 ..< 400 {
            let targetIndex = (step * 97) % initialHeaders.count
            navigation.selectedMessageID = "INBOX:\(targetIndex)"
            #expect(navigation.selectedHeader?.id == "INBOX:\(targetIndex)")
        }

        let appendedPage: [MessageHeader] = (10000 ..< 10200).map { idx in
            MessageHeader(
                id: "INBOX:\(idx)",
                threadID: "t-\(idx)",
                folderID: "INBOX",
                from: Correspondent(email: "s\(idx % 50)@example.org"),
                subject: "Row \(idx)",
                snippet: "Preview \(idx)",
                date: Date(timeIntervalSince1970: 1_780_000_000 - Double(idx))
            )
        }
        let extended = initialHeaders + appendedPage
        navigation.adoptAppendedHeaders(extended, after: initialHeaders)
        #expect(navigation.currentFolderHeaders.sharesRetainedBuffer(with: extended))
        navigation.selectedMessageID = "INBOX:10199"
        let elapsed = clock.now - start

        #expect(navigation.selectedHeader?.id == "INBOX:10199")
        #expect(elapsed < .milliseconds(250))
    }
}
