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

#if os(macOS)
import AppKit
import BrevAI
import BrevBackend
import BrevCalendar
import BrevDesign
@testable import BrevMail
import BrevThemes
import SnapshotTesting
import SwiftUI
import Testing

/// Assistant sidebar destination with grounded conversation cards (#294).
/// Set `RECORD_SNAPSHOTS=YES` to record or refresh the baseline.
@Suite("Assistant destination snapshots")
@MainActor
struct AssistantDestinationSnapshotTests {
    private struct SnapshotAI: AIBackend {
        let identifier = "snapshot-local"
        let displayName = "On this Mac"
        let transparencyLabel = "On this Mac"

        func generateReply(to messages: [AIMessage], instruction: String?) async throws -> AIResponse {
            AIResponse(text: "")
        }

        func shortcut(_ action: AIShortcutAction, on text: String) async throws -> AIResponse {
            AIResponse(text: "")
        }
    }

    @Test("Assistant empty state renders centered hero, 2x2 starter cards, and inline composer", arguments: ["light", "dark"])
    func assistantEmptyState(_ mode: String) {
        let theme = mode == "dark" ? BrevTheme.brevMonoDark : .brevMonoLight
        let source = MailSourceID(accountID: "acct", mailboxID: "box")
        let view = AssistantDestinationView(
            sourceID: source,
            aiBackend: SnapshotAI(),
            search: { _, _ in [] },
            onOpenCard: { _ in },
            onReplyCard: { _ in },
            preloadedTurns: []
        )
        .frame(width: 720, height: 680)
        .background(theme.bgPrimary.color)
        .brevTheme(theme)
        .environment(\.colorScheme, theme.mode.colorScheme)
        .environment(\.locale, Locale(identifier: "en_US"))

        let host = NSHostingController(rootView: view)
        host.view.appearance = NSAppearance(named: mode == "dark" ? .darkAqua : .aqua)
        assertSnapshot(
            of: organizerImage(of: host, size: CGSize(width: 720, height: 680)),
            as: .image(precision: 0.99, perceptualPrecision: 0.98),
            named: "assistant-empty-hero-" + mode,
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    @Test("Assistant renders grouped grounded cards and action chips", arguments: ["light", "dark"])
    func assistantAnswerCards(_ mode: String) {
        let theme = mode == "dark" ? BrevTheme.brevMonoDark : .brevMonoLight
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 12, hour: 15, minute: 0))!
        let source = MailSourceID(accountID: "acct", mailboxID: "box")

        let citations: [MailboxChatCitation] = [
            MailboxChatCitation(
                id: "m1",
                folderID: "inbox",
                sourceID: source,
                subject: "Q4 roadmap: final review before Thursday",
                date: now.addingTimeInterval(-3600),
                senderName: "Maya Okafor",
                senderEmail: "maya@northwind.example",
                snippet: "Can you sign off on section 2 before the partner call?",
                isRead: false,
                isFlagged: true,
                isAnswered: false
            ),
            MailboxChatCitation(
                id: "m2",
                folderID: "inbox",
                sourceID: source,
                subject: "Design notes from Monday",
                date: now.addingTimeInterval(-6 * 3600),
                senderName: "Daniel Reyes",
                senderEmail: "daniel@example.com",
                snippet: "Shared the revised typography scale for review.",
                isRead: true,
                isFlagged: false,
                isAnswered: true
            ),
            MailboxChatCitation(
                id: "m3",
                folderID: "inbox",
                sourceID: source,
                subject: "Weekly workspace digest",
                date: now.addingTimeInterval(-12 * 3600),
                senderName: "Linear",
                senderEmail: "notifications@linear.app",
                snippet: "14 issues completed across Core and Mobile.",
                isRead: false,
                isFlagged: false,
                isAnswered: false
            ),
        ]

        let turns: [MailboxChatTurnKind] = [
            .user("What needs me today?"),
            .answer(
                text: "Maya needs your sign-off on the Q4 roadmap today, and Daniel shared Monday's design notes.",
                citations: citations,
                providerLabel: "On this Mac"
            ),
        ]

        let view = AssistantDestinationView(
            sourceID: source,
            aiBackend: SnapshotAI(),
            search: { _, _ in [] },
            onOpenCard: { _ in },
            onReplyCard: { _ in },
            preloadedTurns: turns
        )
        .frame(width: 720, height: 680)
        .background(theme.bgPrimary.color)
        .brevTheme(theme)
        .environment(\.colorScheme, theme.mode.colorScheme)
        .environment(\.locale, Locale(identifier: "en_US"))

        let host = NSHostingController(rootView: view)
        host.view.appearance = NSAppearance(named: mode == "dark" ? .darkAqua : .aqua)
        assertSnapshot(
            of: organizerImage(of: host, size: CGSize(width: 720, height: 680)),
            as: .image(precision: 0.99, perceptualPrecision: 0.98),
            named: "assistant-cards-" + mode,
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    @Test("Assistant renders multi-sender archive confirmation review card", arguments: ["light", "dark"])
    func assistantArchiveReviewCard(_ mode: String) {
        let theme = mode == "dark" ? BrevTheme.brevMonoDark : .brevMonoLight
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 12, hour: 9, minute: 30))!
        let source = MailSourceID(accountID: "acct", mailboxID: "box")
        let folders = [
            Folder(id: "inbox", name: "Inbox", role: .inbox),
            Folder(id: "archive", name: "Archive", role: .archive),
        ]
        let card1 = AssistantConversationCard(
            messageID: "m1",
            folderID: "inbox",
            sourceID: source,
            senderName: "Linear",
            senderEmail: "notifications@linear.app",
            subject: "Weekly workspace digest",
            snippet: "14 issues completed.",
            date: now.addingTimeInterval(-3600),
            section: .updatesAndNewsletters,
            tags: [],
            citation: MailboxChatCitation(
                id: "m1",
                folderID: "inbox",
                sourceID: source,
                subject: "Weekly workspace digest",
                date: now.addingTimeInterval(-3600),
                senderName: "Linear",
                senderEmail: "notifications@linear.app",
                snippet: "14 issues completed.",
                isRead: false,
                isFlagged: false,
                isAnswered: false
            )
        )
        let card2 = AssistantConversationCard(
            messageID: "m2",
            folderID: "inbox",
            sourceID: source,
            senderName: "GitHub",
            senderEmail: "notifications@github.com",
            subject: "Release notes v2.4",
            snippet: "New features shipped.",
            date: now.addingTimeInterval(-7200),
            section: .updatesAndNewsletters,
            tags: [],
            citation: MailboxChatCitation(
                id: "m2",
                folderID: "inbox",
                sourceID: source,
                subject: "Release notes v2.4",
                date: now.addingTimeInterval(-7200),
                senderName: "GitHub",
                senderEmail: "notifications@github.com",
                snippet: "New features shipped.",
                isRead: true,
                isFlagged: false,
                isAnswered: false
            )
        )
        let planned = MailboxActionAgentPlanner().planArchive(cards: [card1, card2], folders: folders)
        guard case .planned(let plan) = planned else {
            Issue.record("Expected planned archive review")
            return
        }
        let turns: [MailboxChatTurnKind] = [
            .actionReview(plan, providerLabel: MailboxChatProviderLabelPolicy.actionPlanner()),
        ]
        let view = AssistantDestinationView(
            sourceID: source,
            aiBackend: SnapshotAI(),
            actionFolders: folders,
            search: { _, _ in [] },
            onOpenCard: { _ in },
            onReplyCard: { _ in },
            preloadedTurns: turns
        )
        .frame(width: 720, height: 340)
        .background(theme.bgPrimary.color)
        .brevTheme(theme)
        .environment(\.colorScheme, theme.mode.colorScheme)
        .environment(\.locale, Locale(identifier: "en_US"))

        let host = NSHostingController(rootView: view)
        host.view.appearance = NSAppearance(named: mode == "dark" ? .darkAqua : .aqua)
        assertSnapshot(
            of: organizerImage(of: host, size: CGSize(width: 720, height: 340)),
            as: .image(precision: 0.99, perceptualPrecision: 0.98),
            named: "assistant-archive-review-" + mode,
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    @Test("Assistant empty state surfaces Today's radar strip when proactive signals exist", arguments: ["light", "dark"])
    func assistantWithProactiveRadar(_ mode: String) {
        let theme = mode == "dark" ? BrevTheme.brevMonoDark : .brevMonoLight
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 13, minute: 30))!
        let h14 = calendar.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 14, minute: 0))!
        let h15 = calendar.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 15, minute: 0))!
        let source = MailSourceID(accountID: "acct", mailboxID: "box")

        let event1 = PIMEvent(id: "e1", sourceID: "s1", collectionID: "work", providerItemKey: "e1",
                              summary: "Product Sync", start: h14, end: h15)
        let event2 = PIMEvent(id: "e2", sourceID: "s2", collectionID: "personal", providerItemKey: "e2",
                              summary: "Product Sync", start: h14, end: h15)
        let conflict = CalendarConflict(
            kind: .duplicateBooking,
            primary: PIMEventOccurrence(id: "e1", event: event1, originalStart: h14, start: h14, end: h15, occurrenceIndex: nil),
            secondary: PIMEventOccurrence(
                id: "e2",
                event: event2,
                originalStart: h14,
                start: h14,
                end: h15,
                occurrenceIndex: nil
            ),
            overlapInterval: DateInterval(start: h14, end: h15)
        )
        let alertHeader = MessageHeader(
            id: "suno-1",
            threadID: "t-suno",
            folderID: "inbox",
            from: Correspondent(name: "Suno", email: "billing@suno.com"),
            subject: "Payment of $12.50 failed again",
            snippet: "Card declined.",
            date: now.addingTimeInterval(-3600)
        )
        let otpHeader = MessageHeader(
            id: "otp-1",
            threadID: "t-otp",
            folderID: "inbox",
            from: Correspondent(name: "Aurora", email: "noreply@aurora.example"),
            subject: "Your verification code",
            snippet: "Expired sign-in code",
            date: now.addingTimeInterval(-7200)
        )
        let briefing = TodayProactiveBriefing(
            schedule: ProactiveScheduleBriefing(todayEvents: [], conflicts: [conflict], dueTasks: []),
            alerts: [ProactiveAlertItem(sourceID: source, header: alertHeader, kind: .billingFailure, severity: .high)],
            quickSweep: QuickSweepSummary(
                expiredSignInItems: [QuickSweepMessageRef(sourceID: source, header: otpHeader, category: .expiredSignIn)],
                resolvedAlertItems: [],
                unreadPromotionItems: []
            ),
            memoryContext: [],
            generatedAt: now
        )

        let view = AssistantDestinationView(
            sourceID: source,
            aiBackend: SnapshotAI(),
            search: { _, _ in [] },
            onOpenCard: { _ in },
            onReplyCard: { _ in },
            proactiveBriefing: briefing,
            preloadedTurns: []
        )
        .frame(width: 720, height: 760)
        .background(theme.bgPrimary.color)
        .brevTheme(theme)
        .environment(\.colorScheme, theme.mode.colorScheme)
        .environment(\.locale, Locale(identifier: "en_US"))

        let host = NSHostingController(rootView: view)
        host.view.appearance = NSAppearance(named: mode == "dark" ? .darkAqua : .aqua)
        assertSnapshot(
            of: organizerImage(of: host, size: CGSize(width: 720, height: 760)),
            as: .image(precision: 0.99, perceptualPrecision: 0.98),
            named: "assistant-proactive-radar-" + mode,
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    @Test("Assistant renders inline cleanup, memory, and draft approval cards", arguments: ["light", "dark"])
    func assistantAgentApprovalCards(_ mode: String) {
        let theme = mode == "dark" ? BrevTheme.brevMonoDark : .brevMonoLight
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 15, minute: 0))!
        let source = MailSourceID(accountID: "acct", mailboxID: "box")

        let spamHeader = MessageHeader(
            id: "spam-1",
            threadID: "t-spam-1",
            folderID: "inbox",
            from: Correspondent(name: "Promo Deals", email: "deals@promo.example"),
            subject: "Flash Sale 80% off today",
            snippet: "Unsubscribe anytime",
            date: now.addingTimeInterval(-1800)
        )
        let cleanupPlan = MailboxToolCleanupPlan(
            id: UUID(uuidString: "11111111-2222-3333-4444-555555555555")!,
            accountID: "acct",
            mode: .moveToSpam,
            senderEmail: "deals@promo.example",
            senderDomain: "promo.example",
            targetFolder: Folder(id: "spam", name: "Spam", role: .spam),
            matchedStates: [
                MailboxToolMatchedMessageState(header: spamHeader),
                MailboxToolMatchedMessageState(header: MessageHeader(
                    id: "spam-2",
                    threadID: "t-spam-2",
                    folderID: "inbox",
                    from: Correspondent(name: "Promo Deals", email: "deals@promo.example"),
                    subject: "Last chance: weekend coupon",
                    snippet: "Limited time offer",
                    date: now.addingTimeInterval(-7200)
                )),
            ],
            folderCounts: ["Inbox": 2],
            sampleMessages: [
                MailboxToolMessageSummary(
                    id: "spam-1",
                    threadID: "t-spam-1",
                    folderID: "inbox",
                    from: "Promo Deals <deals@promo.example>",
                    to: ["me@brev.example"],
                    subject: "Flash Sale 80% off today",
                    snippet: "Unsubscribe anytime",
                    date: now.addingTimeInterval(-1800),
                    isRead: false,
                    isFlagged: false,
                    hasAttachments: false
                ),
            ],
            alsoBlockSender: true,
            canBlockSender: true,
            requiredConfirmationPhrase: nil
        )
        let memoryProposal = MailboxAgentMemoryProposal(
            id: UUID(uuidString: "66666666-7777-8888-9999-aaaaaaaaaaaa")!,
            fact: "Prefer concise Norwegian replies for local clients",
            category: .identityAndStyle
        )
        let draftProposal = MailboxAgentDraftProposal(
            id: UUID(uuidString: "bbbbbbbb-cccc-dddd-eeee-ffffffffffff")!,
            accountID: "acct",
            to: ["maya@northwind.example"],
            subject: "Re: Q4 roadmap sign-off",
            bodyText: "Hi Maya,\n\nLooks good — approved from my side.\n\nBest,\nHenrik",
            inReplyToMessageID: "m1"
        )
        let turns: [MailboxChatTurnKind] = [
            .cleanupReview(cleanupPlan, providerLabel: "Claude"),
            .memoryReview(memoryProposal, providerLabel: "Claude"),
            .draftReview(draftProposal, providerLabel: "Claude"),
        ]
        let view = AssistantDestinationView(
            sourceID: source,
            aiBackend: SnapshotAI(),
            search: { _, _ in [] },
            onOpenCard: { _ in },
            onReplyCard: { _ in },
            preloadedTurns: turns
        )
        .frame(width: 720, height: 860)
        .background(theme.bgPrimary.color)
        .brevTheme(theme)
        .environment(\.colorScheme, theme.mode.colorScheme)
        .environment(\.locale, Locale(identifier: "en_US"))

        let host = NSHostingController(rootView: view)
        host.view.appearance = NSAppearance(named: mode == "dark" ? .darkAqua : .aqua)
        assertSnapshot(
            of: organizerImage(of: host, size: CGSize(width: 720, height: 860)),
            as: .image(precision: 0.99, perceptualPrecision: 0.98),
            named: "assistant-agent-approval-cards-" + mode,
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }
}
#endif
