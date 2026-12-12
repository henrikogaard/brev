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

import BrevAI
import BrevBackend
import BrevCalendar
@testable import BrevMail
import BrevSettings
import Foundation
import Testing

@Suite("Smart mailbox workflows: voice compose, meeting prep, commitments, invoices, rules & calendar-aware summary (Slice 7)")
struct SmartMailboxWorkflowsTests {
    @Test("ComposeVoiceStyleContext loads local .identityAndStyle memory + redacted recipient Sent samples with zero network")
    func voiceMatchedComposeContextRedactsSecrets() async throws {
        let memoryStore = AgentMemoryStore(fileURL: nil, cipher: .ephemeral())
        _ = try await memoryStore.remember(
            "Write concise Norwegian replies signed 'Hilsen Henrik'",
            category: .identityAndStyle
        )

        let now = Date()
        let sentHeaders: [MessageHeader] = [
            MessageHeader(
                id: "s0",
                threadID: "t0",
                folderID: "sent",
                from: Correspondent(name: "Henrik", email: "henrik@ogard.no"),
                to: [Correspondent(name: "Mikkel", email: "mikkel@effektlageret.no")],
                subject: "Re: Verification",
                snippet: "Your verification code is 482913 — https://auth.example/verify?token=secret",
                date: now.addingTimeInterval(60)
            ),
            MessageHeader(
                id: "s1",
                threadID: "t1",
                folderID: "sent",
                from: Correspondent(name: "Henrik", email: "henrik@ogard.no"),
                to: [Correspondent(name: "Mikkel", email: "mikkel@effektlageret.no")],
                subject: "Re: Julegaver",
                snippet: "Hei Mikkel! Supert, da tar vi det på tirsdag. Hilsen Henrik",
                date: now
            ),
            MessageHeader(
                id: "s2",
                threadID: "t2",
                folderID: "sent",
                from: Correspondent(name: "Henrik", email: "henrik@ogard.no"),
                to: [Correspondent(name: "Other", email: "other@example.com")],
                subject: "Hello",
                snippet: "Thanks for the update.",
                date: now.addingTimeInterval(-3600)
            ),
        ]

        let voice = await ComposeVoiceStyleContext.loadLocal(
            recipientEmails: ["mikkel@effektlageret.no"],
            memoryStore: memoryStore,
            cachedSentHeaders: sentHeaders
        )
        #expect(voice.styleFacts.count == 1)
        #expect(voice.recentSentSamples.first?.contains("Hei Mikkel") == true)
        // OTP code & verification link in Sent sample must be excluded/redacted before reaching any AI prompt.
        #expect(voice.recentSentSamples.allSatisfy { !$0.contains("482913") && !$0.contains("token=secret") })

        let incoming = MessageHeader(
            id: "m1",
            threadID: "t1",
            folderID: "inbox",
            from: Correspondent(name: "Mikkel", email: "mikkel@effektlageret.no"),
            subject: "Julegaver til alle",
            snippet: "Kan du bekrefte antallet?",
            date: now
        )
        let context = try #require(ComposeAIGenerativeContext.replyDraft(
            replyingTo: incoming,
            draftBody: "",
            guidance: "Confirm 12 boxes",
            voiceStyle: voice
        ))
        #expect(context.messages.first?.role == .system)
        #expect(context.messages.first?.content.contains("Hilsen Henrik") == true)
    }

    @Test("MeetingPrepBriefBuilder links attendee threads, open tasks, and conflict notes while excluding Trash/Spam")
    func meetingPrepLinksThreadsAndTasks() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let start = cal.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 14, minute: 0))!
        let end = start.addingTimeInterval(3600)

        let event = PIMEvent(
            id: "ev-1",
            sourceID: "cal-work",
            collectionID: "work",
            providerItemKey: "ev-1",
            summary: "Q4 Roadmap Sync",
            start: start,
            end: end,
            attendees: [PIMEventPerson(name: "Maya", email: "maya@northwind.example")]
        )
        let occurrence = PIMEventOccurrence(
            id: "ev-1",
            event: event,
            originalStart: start,
            start: start,
            end: end,
            occurrenceIndex: nil
        )
        let goodMsg = MessageHeader(
            id: "m-good",
            threadID: "t-good",
            folderID: "inbox",
            from: Correspondent(name: "Maya", email: "maya@northwind.example"),
            subject: "Agenda for Q4 Roadmap",
            snippet: "Let's finalize section 2.",
            date: start.addingTimeInterval(-7200)
        )
        let trashMsg = MessageHeader(
            id: "m-trash",
            threadID: "t-trash",
            folderID: "trash",
            from: Correspondent(name: "Maya", email: "maya@northwind.example"),
            subject: "Deleted draft",
            snippet: "Ignore",
            date: start.addingTimeInterval(-3600)
        )
        let task = PIMTask(
            id: "task-1",
            sourceID: "tasks-work",
            collectionID: "tasks",
            providerItemKey: "task-1",
            title: "Send Q4 roadmap numbers to Maya",
            status: .needsAction
        )

        let brief = MeetingPrepBriefBuilder.build(
            for: occurrence,
            cachedHeaders: [goodMsg, trashMsg],
            excludedFolderIDs: ["trash", "spam"],
            tasks: [task],
            userEmails: ["henrik@ogard.no"]
        )
        #expect(brief.relatedMessages.map(\.id) == ["m-good"])
        #expect(brief.openTasks.map(\.id) == ["task-1"])
        #expect(brief.oneLineSummary.contains("1 recent thread"))
        #expect(brief.oneLineSummary.contains("1 open task"))
    }

    @Test(
        "CommitmentExtractor detects English and Norwegian promises/asks, resolves relative dates, and builds FollowUpReminders"
    )
    func commitmentExtractionEnglishAndNorwegian() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        // Monday 2026-12-14 10:00 UTC
        let monday = cal.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 10, minute: 0))!

        let sentHeader = MessageHeader(
            id: "sent-1",
            threadID: "t-1",
            folderID: "sent",
            from: Correspondent(name: "Henrik", email: "henrik@ogard.no"),
            to: [Correspondent(name: "Maya", email: "maya@northwind.example")],
            subject: "Contract",
            snippet: "I'll send the signed contract by Friday afternoon.",
            date: monday
        )
        let promised = CommitmentExtractor.extract(
            from: sentHeader,
            sourceID: MailSourceID(accountID: "a1", mailboxID: "m1"),
            isFromUser: true,
            calendar: cal
        )
        #expect(promised.count == 1)
        #expect(promised[0].direction == .promisedByMe)
        let due = try #require(promised[0].suggestedDueDate)
        #expect(cal.component(.weekday, from: due) == 6) // Friday

        let reminder = promised[0].toFollowUpReminder(now: monday)
        #expect(reminder.messageID == "sent-1")
        #expect(reminder.dueAt == due)

        let norwegianAsk = MessageHeader(
            id: "in-nb-1",
            threadID: "t-2",
            folderID: "inbox",
            from: Correspondent(name: "Anders", email: "anders@example.no"),
            subject: "Tilbud",
            snippet: "Kan du sende oppdatert prisliste i morgen?",
            date: monday
        )
        let asked = CommitmentExtractor.extract(from: norwegianAsk, isFromUser: false, calendar: cal)
        #expect(asked.count == 1)
        #expect(asked[0].direction == .requestedFromMe)
        let tomorrowDue = try #require(asked[0].suggestedDueDate)
        #expect(cal.component(.day, from: tomorrowDue) == 15)
    }

    @Test(
        "InvoiceRadar ranks payment failures ahead of due invoices and receipts, extracts amounts, and proposes reversible filing"
    )
    func invoiceRadarAndReceiptFiling() throws {
        let now = Date()
        let failed = MessageHeader(
            id: "inv-fail",
            threadID: "t-f",
            folderID: "inbox",
            from: Correspondent(name: "Suno", email: "billing@suno.com"),
            subject: "Betaling av 12,50 USD til Suno mislyktes igjen",
            snippet: "Vi kan ikke belaste kredittkortet du oppga.",
            date: now
        )
        let invoice = MessageHeader(
            id: "inv-due",
            threadID: "t-i",
            folderID: "inbox",
            from: Correspondent(name: "Apple", email: "no_reply@email.apple.com"),
            subject: "Fakturaen din fra Apple",
            snippet: "Totalt beløp: 199 kr forfallsdato neste uke.",
            date: now.addingTimeInterval(-600)
        )
        let receipt = MessageHeader(
            id: "inv-rcpt",
            threadID: "t-r",
            folderID: "inbox",
            from: Correspondent(name: "GitHub", email: "noreply@github.com"),
            subject: "Payment receipt for $20.00",
            snippet: "Thank you for your payment.",
            date: now.addingTimeInterval(-1200)
        )

        let items = InvoiceRadar.scan(headers: [receipt, invoice, failed])
        #expect(items.map(\.category) == [.paymentFailed, .invoiceDue, .receipt])
        #expect(items[0].amountText?.contains("12,50 USD") == true)
        #expect(items[1].amountText?.contains("199 kr") == true)
        #expect(items[2].amountText?.contains("$20.00") == true)

        let folders = [
            Folder(id: "inbox", name: "Inbox", role: .inbox),
            Folder(id: "receipts", name: "Kvitteringer", role: .custom),
            Folder(id: "archive", name: "Archive", role: .archive),
        ]
        let filing = try #require(InvoiceRadar.proposeReceiptFiling(items: items, folders: folders))
        #expect(filing.targetFolder.id == "receipts")
        #expect(filing.items.map(\.id) == ["inv-rcpt"])
    }

    @Test("MailboxAutomationProposalBuilder blocks destructive delete/forward rules and persists confirmed rules & smart views")
    func ruleAndSmartMailboxProposals() throws {
        let suite = "AutomationProposals-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        #expect(throws: MailboxAutomationProposalError.destructiveActionNotAllowed) {
            _ = try MailboxAutomationProposalBuilder.buildRuleProposal(
                name: "Auto-delete spam",
                senderContains: "promo@example.com",
                actions: [.delete]
            )
        }
        #expect(throws: MailboxAutomationProposalError.destructiveActionNotAllowed) {
            _ = try MailboxAutomationProposalBuilder.buildRuleProposal(
                name: "Auto-forward secrets",
                senderContains: "bank@example.com",
                actions: [.forward(to: "attacker@evil.example")]
            )
        }

        let safeRule = try MailboxAutomationProposalBuilder.buildRuleProposal(
            name: "Quiet newsletters",
            senderContains: "newsletter@acme.example",
            actions: [.markRead, .archive],
            matchingCachedCount: 7
        )
        // Must not persist before explicit save.
        #expect(LocalRulesSettings.load(from: defaults).rules.isEmpty)
        try MailboxAutomationProposalBuilder.saveConfirmedRule(safeRule, defaults: defaults)
        #expect(LocalRulesSettings.load(from: defaults).rules.map(\.name) == ["Quiet newsletters"])

        let smartProposal = try MailboxAutomationProposalBuilder.buildSmartMailboxProposal(
            name: "Unread Invoices",
            text: "invoice",
            hasAttachment: true,
            isUnread: true,
            matchingCachedCount: 4
        )
        #expect(SmartMailboxSettings.load(from: defaults).mailboxes.isEmpty)
        MailboxAutomationProposalBuilder.saveConfirmedSmartMailbox(smartProposal, defaults: defaults)
        #expect(SmartMailboxSettings.load(from: defaults).mailboxes.map(\.name) == ["Unread Invoices"])
    }

    @Test("ThreadAISummaryContextBuilder enriches Catch Me Up + Next Step prompt with calendar & commitment context")
    func calendarAwareThreadSummaryContext() throws {
        let header = MessageHeader(
            id: "m1",
            threadID: "t1",
            folderID: "inbox",
            from: Correspondent(name: "Maya", email: "maya@northwind.example"),
            subject: "Q4 review",
            snippet: "Can we review the metrics tomorrow?",
            date: Date()
        )
        let calContext = ThreadCalendarSummaryContext(
            upcomingMeetingLines: ["Q4 Roadmap Sync with Maya at 14:00"],
            conflictNotes: ["Overlaps with Product Standup"],
            commitmentSummaries: ["Send Q4 numbers by Friday"]
        )
        let summaryContext = try #require(ThreadAISummaryContextBuilder.context(
            headers: [header],
            bodies: [:],
            calendarContext: calContext
        ))
        #expect(summaryContext.instruction.contains("upcoming meeting"))
        #expect(summaryContext.messages.first?.content.contains("Q4 Roadmap Sync") == true)
        #expect(summaryContext.messages.first?.content.contains("Overlaps with Product Standup") == true)
    }
}
