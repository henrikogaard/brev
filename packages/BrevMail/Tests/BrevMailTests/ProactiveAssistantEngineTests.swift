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
import BrevDesign
@testable import BrevMail
import BrevSettings
import Foundation
import Testing

@Suite("ProactiveAssistantEngine & Today briefing")
struct ProactiveAssistantEngineTests {
    private static let source = MailSourceID(accountID: "acct-main", mailboxID: "default")
    private static let now: Date = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 13, minute: 50))!
    }()

    private static var utcCalendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        return cal
    }

    private static func header(
        _ id: String,
        fromName: String?,
        fromEmail: String,
        subject: String,
        snippet: String = "",
        minutesAgo: Double,
        isRead: Bool = false,
        isFlagged: Bool = false
    ) -> MessageHeader {
        MessageHeader(
            id: id,
            threadID: "t-\(id)",
            folderID: "inbox",
            from: Correspondent(name: fromName, email: fromEmail),
            to: [Correspondent(name: "Henrik", email: "henrik@ogard.no")],
            subject: subject,
            snippet: snippet,
            date: now.addingTimeInterval(-minutesAgo * 60),
            isRead: isRead,
            isFlagged: isFlagged
        )
    }

    @Test("automated Norwegian and platform notices stay out of Waiting on you while real people stay in")
    func automatedNoticesExcludedFromWaitingOnYou() {
        let headers = [
            Self.header("human-mikkel", fromName: "Mikkel fra Effektlageret", fromEmail: "mikkel@effektlageret.no",
                        subject: "Julegaver Til Alle", snippet: "Find dem i mailen her", minutesAgo: 50),
            Self.header("human-firma", fromName: "Firmafabrikk1", fromEmail: "post@firmafabrikk1.no",
                        subject: "Re: Your payment information for Firmafabrikk1 AS", snippet: "Thanks Henrik!", minutesAgo: 120),
            Self.header("auto-finn", fromName: "FINN", fromEmail: "alerts@finn.no",
                        subject: "Nye annonser: guideline", snippet: "Hei Henrik! Du har 2 nye treff i søket", minutesAgo: 611),
            Self.header("auto-apple", fromName: "Apple", fromEmail: "no_reply@email.apple.com",
                        subject: "Fakturaen din fra Apple", snippet: "Faktura 11. desember 2026", minutesAgo: 661),
            Self.header("auto-asc", fromName: "App Store Connect", fromEmail: "no_reply@email.apple.com",
                        subject: "App Store Connect: Version 1.0.0 (18) for Fellesly has completed processing.",
                        snippet: "Dear Henrik, The following build has completed processing", minutesAgo: 2),
            Self.header("auto-testflight", fromName: "Henrik Ogard via TestFlight", fromEmail: "no_reply@email.apple.com",
                        subject: "Fellesly 1.0.0 (18) for iOS is now available to test.",
                        snippet: "Fellesly 1.0.0 (18) is ready to test on iOS.", minutesAgo: 2),
            Self.header("auto-aurora", fromName: "Aurora", fromEmail: "auth@aurora.example",
                        subject: "Confirm signing out a session: your Aurora code",
                        snippet: "Use this code to confirm signing out a session: 174920", minutesAgo: 6),
        ]

        let digest = TodayDigestBuilder.build(
            inbox: [(Self.source, headers)],
            sent: [],
            myAddresses: ["henrik@ogard.no"],
            now: Self.now,
            classify: { header, id in
                InboxClassificationPolicy.classification(for: header, sourceID: id, overrideStore: .empty).category
            }
        )

        let waitingIDs = Set(digest.waitingOnYou.map(\.header.id))
        #expect(waitingIDs.contains("human-mikkel"))
        #expect(waitingIDs.contains("human-firma"))
        #expect(!waitingIDs.contains("auto-finn"))
        #expect(!waitingIDs.contains("auto-apple"))
        #expect(!waitingIDs.contains("auto-asc"))
        #expect(!waitingIDs.contains("auto-testflight"))
        #expect(!waitingIDs.contains("auto-aurora"))
    }

    @Test("detects billing and ops alerts, folds Warning+Resolved pairs, and buckets expired sign-in codes for Quick Sweep")
    func alertsPairFoldingAndQuickSweep() {
        let headers = [
            Self.header("suno-fail", fromName: "Suno", fromEmail: "billing@suno.com",
                        subject: "Betaling av 12,50 USD til Suno mislyktes igjen",
                        snippet: "Vi kan ikke belaste kredittkortet du oppga.", minutesAgo: 343),
            Self.header("prod01-backup", fromName: "Ogard Cloud Services", fromEmail: "ops@ogard.no",
                        subject: "Prod01: appbackup krever oppfølging",
                        snippet: "Coolify Hello! Appbackup feilet, er eldre enn 28 timer", minutesAgo: 770),
            Self.header("catchlog-warn", fromName: "Catchlog", fromEmail: "noreply@catchlog.no",
                        subject: "[Catchlog] Warning: Database backups",
                        snippet: "Database backups: Latest S3 snapshot is awaiting upload", minutesAgo: 482),
            Self.header("catchlog-resolved", fromName: "Catchlog", fromEmail: "noreply@catchlog.no",
                        subject: "[Catchlog] Resolved: Database backups",
                        snippet: "Database backups is back to normal: Latest S3 snapshot succeeded", minutesAgo: 121),
            Self.header("otp-expired-1", fromName: "Aurora", fromEmail: "noreply@aurora.example",
                        subject: "Your Aurora verification code is 491028",
                        snippet: "Use 491028 to verify your login", minutesAgo: 45),
            Self.header("otp-fresh", fromName: "Aurora", fromEmail: "noreply@aurora.example",
                        subject: "Your Aurora verification code is 174920",
                        snippet: "Use 174920 to confirm signing in", minutesAgo: 4),
            Self.header("otp-flagged", fromName: "Aurora", fromEmail: "noreply@aurora.example",
                        subject: "Your Aurora verification code is 883210",
                        snippet: "Use 883210 to verify", minutesAgo: 90, isFlagged: true),
            Self.header("promo-unread", fromName: "Deals", fromEmail: "offers@store.example",
                        subject: "50% weekend sale!", snippet: "Limited offer — unsubscribe anytime", minutesAgo: 180)
        ]

        let briefing = ProactiveAssistantEngine.buildBriefing(
            inbox: [(Self.source, headers)],
            calendarSnapshot: .empty,
            memoryEntries: [],
            vipSenders: [],
            myAddresses: ["henrik@ogard.no"],
            now: Self.now,
            calendar: Self.utcCalendar,
            classify: { header, id in
                InboxClassificationPolicy.classification(for: header, sourceID: id, overrideStore: .empty).category
            }
        )

        // Suno failed payment + Prod01 backup failure are surfaced; Catchlog Warning+Resolved pair is folded out.
        let alertIDs = briefing.alerts.map(\.header.id)
        #expect(alertIDs.contains("suno-fail"))
        #expect(alertIDs.contains("prod01-backup"))
        #expect(!alertIDs.contains("catchlog-warn"))
        #expect(!alertIDs.contains("catchlog-resolved"))
        #expect(briefing.alerts.first(where: { $0.header.id == "suno-fail" })?.kind == .billingFailure)
        #expect(briefing.alerts.first(where: { $0.header.id == "prod01-backup" })?.kind == .opsFailure)

        // Quick Sweep includes expired unflagged OTP, both folded Catchlog alerts, and unread promo; excludes fresh/flagged OTP.
        #expect(briefing.quickSweep.expiredSignInItems.map(\.header.id) == ["otp-expired-1"])
        #expect(Set(briefing.quickSweep.resolvedAlertItems.map(\.header.id)) == ["catchlog-warn", "catchlog-resolved"])
        #expect(briefing.quickSweep.unreadPromotionItems.map(\.header.id) == ["promo-unread"])
        #expect(briefing.quickSweep.totalCount == 4)
        #expect(briefing.quickSweep.compactSummaryLine() != nil)
    }

    @Test("projects today's schedule, detects overlaps and duplicate bookings, and lists due tasks")
    func scheduleConflictsAndDueTasks() {
        let dayStart = Self.utcCalendar.startOfDay(for: Self.now)
        let h14 = dayStart.addingTimeInterval(14 * 3600)
        let h15 = dayStart.addingTimeInterval(15 * 3600)
        let h1430 = dayStart.addingTimeInterval(14.5 * 3600)
        let h1530 = dayStart.addingTimeInterval(15.5 * 3600)
        let h16 = dayStart.addingTimeInterval(16 * 3600)
        let h17 = dayStart.addingTimeInterval(17 * 3600)

        let events = [
            PIMEvent(id: "e1", sourceID: "s1", collectionID: "work", providerItemKey: "e1",
                     summary: "Product Sync", start: h14, end: h15),
            PIMEvent(id: "e2", sourceID: "s1", collectionID: "work", providerItemKey: "e2",
                     summary: "Design Review", start: h1430, end: h1530),
            PIMEvent(id: "dup1", sourceID: "s1", collectionID: "work", providerItemKey: "dup1",
                     uid: "dup-uid", summary: "Board Prep", start: h16, end: h17),
            PIMEvent(id: "dup2", sourceID: "s2", collectionID: "personal", providerItemKey: "dup2",
                     uid: "dup-uid", summary: "Board Prep", start: h16, end: h17),
        ]
        let tasks = [
            PIMTask(id: "t-overdue", sourceID: "s1", collectionID: "tasks-work", providerItemKey: "t-overdue",
                    title: "Approve Q4 budget", due: Self.now.addingTimeInterval(-3600), status: .needsAction),
            PIMTask(id: "t-done", sourceID: "s1", collectionID: "tasks-work", providerItemKey: "t-done",
                    title: "Completed item", due: Self.now, status: .completed),
        ]
        let snapshot = MailboxToolCalendarSnapshot(
            events: events,
            tasks: tasks,
            calendarNamesByCollectionID: ["work": "Work", "personal": "Personal"],
            taskListNamesByCollectionID: ["tasks-work": "Work Tasks"],
            userEmails: ["henrik@ogard.no"]
        )

        let briefing = ProactiveAssistantEngine.buildBriefing(
            inbox: [],
            calendarSnapshot: snapshot,
            memoryEntries: [],
            vipSenders: [],
            myAddresses: ["henrik@ogard.no"],
            now: Self.now,
            calendar: Self.utcCalendar,
            classify: { _, _ in .primary }
        )

        #expect(briefing.schedule.overlapCount == 1)
        #expect(briefing.schedule.duplicateBookingCount == 1)
        #expect(briefing.schedule.todayEvents.count == 4)
        #expect(briefing.schedule.dueTasks.map(\.id) == ["t-overdue"])
        #expect(briefing.schedule.dueTasks.first?.isOverdue == true)
    }

    @Test("excludes tomorrow's calendar overlaps and duplicates from Today's schedule conflicts")
    func excludesTomorrowsConflictsFromToday() {
        let dayStart = Self.utcCalendar.startOfDay(for: Self.now)
        let tomorrow10 = dayStart.addingTimeInterval(86400 + 10 * 3600)
        let tomorrow1030 = dayStart.addingTimeInterval(86400 + 10.5 * 3600)
        let tomorrow11 = dayStart.addingTimeInterval(86400 + 11 * 3600)
        let tomorrow1130 = dayStart.addingTimeInterval(86400 + 11.5 * 3600)

        let tomorrowEvents = [
            PIMEvent(
                id: "tom-ov1",
                sourceID: "s1",
                collectionID: "work",
                providerItemKey: "tom-ov1",
                summary: "Tomorrow Sync A",
                start: tomorrow10,
                end: tomorrow11
            ),
            PIMEvent(
                id: "tom-ov2",
                sourceID: "s1",
                collectionID: "work",
                providerItemKey: "tom-ov2",
                summary: "Tomorrow Sync B",
                start: tomorrow1030,
                end: tomorrow1130
            ),
            PIMEvent(
                id: "tom-dup1",
                sourceID: "s1",
                collectionID: "work",
                providerItemKey: "tom-dup1",
                uid: "tom-dup-uid",
                summary: "Tomorrow Review",
                start: tomorrow11,
                end: tomorrow1130
            ),
            PIMEvent(
                id: "tom-dup2",
                sourceID: "s2",
                collectionID: "personal",
                providerItemKey: "tom-dup2",
                uid: "tom-dup-uid",
                summary: "Tomorrow Review",
                start: tomorrow11,
                end: tomorrow1130
            ),
        ]
        let snapshot = MailboxToolCalendarSnapshot(
            events: tomorrowEvents,
            tasks: [],
            calendarNamesByCollectionID: ["work": "Work", "personal": "Personal"],
            taskListNamesByCollectionID: [:],
            userEmails: ["henrik@ogard.no"]
        )

        let briefing = ProactiveAssistantEngine.buildBriefing(
            inbox: [],
            calendarSnapshot: snapshot,
            memoryEntries: [],
            vipSenders: [],
            myAddresses: ["henrik@ogard.no"],
            now: Self.now,
            calendar: Self.utcCalendar,
            classify: { _, _ in .primary }
        )

        #expect(briefing.schedule.todayEvents.isEmpty)
        #expect(briefing.schedule.conflicts.isEmpty)
        #expect(briefing.schedule.overlapCount == 0)
        #expect(briefing.schedule.duplicateBookingCount == 0)
        let summary = briefing.deterministicFactSummary(waitingOnYouCount: 0, youreWaitingOnCount: 0)
        #expect(!summary.contains("Calendar overlaps today"))
        #expect(!summary.contains("Duplicate calendar bookings today"))

        // Tomorrow-only incoming invite colliding with a daily recurring meeting must neither
        // appear in Today's inviteCollisions nor mark Today's occurrence with hasConflict == true;
        // tasks due at exactly tomorrow 00:00 (dayEnd) must be excluded by the half-open day bound.
        let dayEnd = dayStart.addingTimeInterval(86400)
        let dailyStandup = PIMEvent(
            id: "daily-standup",
            sourceID: "s1",
            collectionID: "work",
            providerItemKey: "daily-standup",
            summary: "Daily Standup",
            start: dayStart.addingTimeInterval(15 * 3600),
            end: dayStart.addingTimeInterval(16 * 3600),
            recurrenceDescriptor: PIMRecurrenceDescriptor(
                rrules: ["FREQ=DAILY;COUNT=4"],
                startBasis: .zoned("UTC")
            )
        )
        let tomorrowInvite = ICSParser.ParsedEvent(
            uid: "tom-invite-1",
            summary: "Tomorrow Client Call",
            description: nil,
            location: nil,
            start: dayEnd.addingTimeInterval(15.25 * 3600),
            end: dayEnd.addingTimeInterval(16 * 3600),
            isAllDay: false,
            organizer: nil,
            attendees: []
        )
        let inviteHeader = Self.header(
            "m-tom-invite",
            fromName: "Client",
            fromEmail: "client@example.com",
            subject: "Invitation: Tomorrow Client Call",
            minutesAgo: 5
        )
        let taskDueTodayLastSecond = PIMTask(
            id: "t-today-end",
            sourceID: "s1",
            collectionID: "tasks-work",
            providerItemKey: "t-today-end",
            title: "Finish today's checklist",
            due: dayEnd.addingTimeInterval(-1),
            status: .needsAction
        )
        let taskDueTomorrowMidnight = PIMTask(
            id: "t-tomorrow-midnight",
            sourceID: "s1",
            collectionID: "tasks-work",
            providerItemKey: "t-tomorrow-midnight",
            title: "Tomorrow midnight task",
            due: dayEnd,
            status: .needsAction
        )
        let recurringSnapshot = MailboxToolCalendarSnapshot(
            events: [dailyStandup],
            tasks: [taskDueTodayLastSecond, taskDueTomorrowMidnight],
            calendarNamesByCollectionID: ["work": "Work"],
            taskListNamesByCollectionID: ["tasks-work": "Work Tasks"],
            userEmails: ["henrik@ogard.no"]
        )
        let recurringBriefing = ProactiveAssistantEngine.buildBriefing(
            inbox: [],
            calendarSnapshot: recurringSnapshot,
            memoryEntries: [],
            vipSenders: [],
            myAddresses: ["henrik@ogard.no"],
            now: Self.now,
            calendar: Self.utcCalendar,
            incomingInvites: [
                ProactiveIncomingInvite(
                    sourceID: Self.source,
                    header: inviteHeader,
                    parsedEvent: tomorrowInvite
                )
            ],
            classify: { _, _ in .primary }
        )
        #expect(recurringBriefing.schedule.inviteCollisions.isEmpty)
        #expect(recurringBriefing.schedule.todayEvents.count == 1)
        #expect(recurringBriefing.schedule.todayEvents.first?.hasConflict == false)
        #expect(recurringBriefing.schedule.dueTasks.map(\.id) == ["t-today-end"])
    }

    @Test("prioritizes VIPs and AgentMemoryStore key people ahead of ordinary senders and surfaces active memory highlights")
    func vipAndMemoryPrioritization() {
        let ordinary = TodayDigest.Row(
            sourceID: Self.source,
            header: Self.header(
                "m-new",
                fromName: "Alex",
                fromEmail: "alex@example.org",
                subject: "Quick question",
                minutesAgo: 10
            ),
            person: Correspondent(name: "Alex", email: "alex@example.org")
        )
        let memoryPerson = TodayDigest.Row(
            sourceID: Self.source,
            header: Self.header(
                "m-mem",
                fromName: "Mikkel",
                fromEmail: "mikkel@effektlageret.no",
                subject: "Order ready",
                minutesAgo: 120
            ),
            person: Correspondent(name: "Mikkel", email: "mikkel@effektlageret.no")
        )
        let vipPerson = TodayDigest.Row(
            sourceID: Self.source,
            header: Self.header("m-vip", fromName: "Far", fromEmail: "far@ogard.no", subject: "Kvittering", minutesAgo: 300),
            person: Correspondent(name: "Far", email: "far@ogard.no")
        )

        let memories = [
            AgentMemoryEntry(category: .keyPeople, fact: "Mikkel at Effektlageret handles our company gifts"),
            AgentMemoryEntry(category: .activeProjects, fact: "Shipping Fellesly 1.0 on TestFlight", isPinned: true),
            AgentMemoryEntry(category: .schedulingPreferences, fact: "No meetings before 10:00", isPinned: true),
        ]

        let sorted = ProactiveAssistantEngine.prioritizedWaitingRows(
            [ordinary, memoryPerson, vipPerson],
            vipSenders: ["far@ogard.no"],
            memoryEntries: memories
        )
        #expect(sorted.map(\.header.id) == ["m-vip", "m-mem", "m-new"])

        let briefing = ProactiveAssistantEngine.buildBriefing(
            inbox: [],
            calendarSnapshot: .empty,
            memoryEntries: memories,
            vipSenders: ["far@ogard.no"],
            myAddresses: ["henrik@ogard.no"],
            now: Self.now,
            calendar: Self.utcCalendar,
            classify: { _, _ in .primary }
        )
        #expect(briefing.memoryContext.count == 2)
        #expect(briefing.memoryContext.contains(where: { $0.fact.contains("Fellesly 1.0") }))
    }

    @Test("ProactiveDailyBriefGenerator fails closed for cloud backends or opt-out, and runs only for zero-network on-device AI")
    func dailyBriefGeneratorGateAndCaching() async {
        let cloudAI = StubBriefAIBackend(isOnDeviceZeroNetwork: false, replyText: "Cloud should never run")
        let onDeviceAI = StubBriefAIBackend(
            isOnDeviceZeroNetwork: true,
            replyText: "You have 1 failed payment and 2 people waiting."
        )
        let headers = [
            Self.header("suno", fromName: "Suno", fromEmail: "billing@suno.com",
                        subject: "Payment failed — update at https://billing.suno.com/auth?token=secret918273",
                        snippet: "Card declined", minutesAgo: 60)
        ]
        let briefing = ProactiveAssistantEngine.buildBriefing(
            inbox: [(Self.source, headers)],
            calendarSnapshot: .empty,
            memoryEntries: [],
            vipSenders: [],
            myAddresses: ["henrik@ogard.no"],
            now: Self.now,
            calendar: Self.utcCalendar,
            classify: { header, id in
                InboxClassificationPolicy.classification(for: header, sourceID: id, overrideStore: .empty).category
            }
        )

        let generator = ProactiveDailyBriefGenerator()
        // 1. Disabled proactive triage -> nil, 0 calls.
        let disabled = await generator.generateBrief(
            for: briefing,
            waitingOnYouCount: 2,
            youreWaitingOnCount: 1,
            aiBackend: onDeviceAI,
            settings: AIWriterSettings(isEnabled: true, consentGiven: true, proactiveOnDeviceTriageEnabled: false)
        )
        #expect(disabled == nil)
        #expect(await onDeviceAI.callCount == 0)

        // 2. Cloud backend even when opted in -> nil, 0 calls (fail closed!).
        let cloud = await generator.generateBrief(
            for: briefing,
            waitingOnYouCount: 2,
            youreWaitingOnCount: 1,
            aiBackend: cloudAI,
            settings: AIWriterSettings(isEnabled: true, consentGiven: true, proactiveOnDeviceTriageEnabled: true)
        )
        #expect(cloud == nil)
        #expect(await cloudAI.callCount == 0)

        // 3. Zero-network on-device backend + opted in -> generates once and caches on repeat.
        let first = await generator.generateBrief(
            for: briefing,
            waitingOnYouCount: 2,
            youreWaitingOnCount: 1,
            aiBackend: onDeviceAI,
            settings: AIWriterSettings(isEnabled: true, consentGiven: true, proactiveOnDeviceTriageEnabled: true)
        )
        #expect(first == "You have 1 failed payment and 2 people waiting.")
        #expect(await onDeviceAI.callCount == 1)
        let capturedPrompt = await onDeviceAI.lastPrompt ?? ""
        #expect(!capturedPrompt.contains("918273"))

        let cached = await generator.generateBrief(
            for: briefing,
            waitingOnYouCount: 2,
            youreWaitingOnCount: 1,
            aiBackend: onDeviceAI,
            settings: AIWriterSettings(isEnabled: true, consentGiven: true, proactiveOnDeviceTriageEnabled: true)
        )
        #expect(cached == first)
        #expect(await onDeviceAI.callCount == 1)
    }

    @Test("alert pairing scopes by MailSourceID, cancelled tasks are excluded, and invite collisions surface")
    func crossAccountAlertIsolationCancelledTasksAndInviteCollisions() throws {
        let sourceA = MailSourceID(accountID: "acct-a", mailboxID: "default")
        let sourceB = MailSourceID(accountID: "acct-b", mailboxID: "default")

        let warningA = Self.header(
            "warn-a",
            fromName: "Catchlog",
            fromEmail: "noreply@catchlog.no",
            subject: "[Catchlog] Warning: Database backups",
            snippet: "Backup overdue",
            minutesAgo: 120
        )
        let resolvedB = Self.header(
            "res-b",
            fromName: "Catchlog",
            fromEmail: "noreply@catchlog.no",
            subject: "[Catchlog] Resolved: Database backups",
            snippet: "Back to normal",
            minutesAgo: 30
        )

        let existingStart = Self.now.addingTimeInterval(3600)
        let existingEnd = existingStart.addingTimeInterval(3600)
        let busyEvent = PIMEvent(
            id: "ev-busy",
            sourceID: "cal-work",
            collectionID: "work",
            providerItemKey: "ev-busy",
            summary: "Product Review",
            start: existingStart,
            end: existingEnd
        )
        let openTask = PIMTask(
            id: "task-open",
            sourceID: "tasks-1",
            collectionID: "list-1",
            providerItemKey: "task-open",
            title: "Active due task",
            due: Self.now.addingTimeInterval(1800),
            status: .needsAction
        )
        let cancelledTask = PIMTask(
            id: "task-cancelled",
            sourceID: "tasks-1",
            collectionID: "list-1",
            providerItemKey: "task-cancelled",
            title: "Cancelled task should hide",
            due: Self.now.addingTimeInterval(1800),
            status: .cancelled
        )
        let calendarSnapshot = MailboxToolCalendarSnapshot(
            events: [busyEvent],
            tasks: [openTask, cancelledTask],
            calendarNamesByCollectionID: ["work": "Work"],
            taskListNamesByCollectionID: ["list-1": "Tasks"],
            userEmails: ["henrik@ogard.no"]
        )

        let inviteHeader = Self.header(
            "inv-msg",
            fromName: "Maya",
            fromEmail: "maya@partner.example",
            subject: "Invitation: Partner Sync",
            snippet: "Let's meet",
            minutesAgo: 20
        )
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        let icsText = """
        BEGIN:VCALENDAR
        VERSION:2.0
        BEGIN:VEVENT
        UID:partner-sync-1@example.com
        SUMMARY:Partner Sync
        DTSTART:\(formatter.string(from: existingStart.addingTimeInterval(900)))
        DTEND:\(formatter.string(from: existingEnd.addingTimeInterval(900)))
        END:VEVENT
        END:VCALENDAR
        """
        let parsedInvite = try #require(ICSParser.parseFirstEvent(from: icsText))

        let briefing = ProactiveAssistantEngine.buildBriefing(
            inbox: [(sourceA, [warningA, inviteHeader]), (sourceB, [resolvedB])],
            calendarSnapshot: calendarSnapshot,
            memoryEntries: [],
            vipSenders: [],
            myAddresses: ["henrik@ogard.no"],
            now: Self.now,
            calendar: Self.utcCalendar,
            incomingInvites: [
                ProactiveIncomingInvite(sourceID: sourceA, header: inviteHeader, parsedEvent: parsedInvite)
            ],
            classify: { _, _ in .primary }
        )

        // M3: Account B's Resolved notice must NOT suppress Account A's Warning alert.
        #expect(briefing.alerts.map(\.header.id) == ["warn-a"])
        // L1: Cancelled task is excluded from dueTasks.
        #expect(briefing.schedule.dueTasks.map(\.id) == ["task-open"])
        // M5: Incoming invite colliding with busy event is surfaced.
        #expect(briefing.schedule.inviteCollisions.count == 1)
        #expect(briefing.schedule.inviteCollisions.first?.inviteTitle == "Partner Sync")
        #expect(briefing.schedule.todayEvents.first?.hasConflict == true)
    }

    @Test("handles floating all-day events accurately across non-UTC time zones (Los Angeles and Oslo)")
    func floatingAllDayEventsAcrossNonUTCTimeZones() throws {
        func parseAllDay(_ uid: String, summary: String, startDate: String, endDate: String) throws -> PIMEvent {
            let ics = """
            BEGIN:VCALENDAR
            VERSION:2.0
            BEGIN:VEVENT
            UID:\(uid)
            SUMMARY:\(summary)
            DTSTART;VALUE=DATE:\(startDate)
            DTEND;VALUE=DATE:\(endDate)
            END:VEVENT
            END:VCALENDAR
            """
            let parsed = try #require(ICSParser.parseFirstEvent(from: ics))
            return PIMEvent(
                id: uid,
                sourceID: "s1",
                collectionID: "work",
                providerItemKey: uid,
                uid: uid,
                summary: parsed.summary,
                start: parsed.start,
                end: parsed.end,
                isAllDay: parsed.isAllDay
            )
        }

        let dec11 = try parseAllDay("allday-11", summary: "Dec 11 Offsite", startDate: "20261211", endDate: "20261212")
        let dec12 = try parseAllDay("allday-12", summary: "Dec 12 Holiday", startDate: "20261212", endDate: "20261213")
        let dec13 = try parseAllDay("allday-13", summary: "Dec 13 Summit", startDate: "20261213", endDate: "20261214")
        let multiDay = try parseAllDay("allday-span", summary: "Dec 11–13 Conference", startDate: "20261211", endDate: "20261214")
        let recurringAllDay = PIMEvent(
            id: "allday-recurring",
            sourceID: "s1",
            collectionID: "work",
            providerItemKey: "allday-recurring",
            uid: "allday-recurring",
            summary: "Daily Floating Check",
            start: dec11.start,
            end: dec11.end,
            isAllDay: true,
            recurrenceDescriptor: PIMRecurrenceDescriptor(
                rrules: ["FREQ=DAILY;COUNT=4"],
                startBasis: .dateOnly
            )
        )
        let snapshot = MailboxToolCalendarSnapshot(
            events: [dec11, dec12, dec13, multiDay, recurringAllDay],
            tasks: [],
            calendarNamesByCollectionID: ["work": "Work"],
            taskListNamesByCollectionID: [:],
            userEmails: ["henrik@ogard.no"]
        )

        var laCalendar = Calendar(identifier: .gregorian)
        laCalendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let laNoon = try #require(laCalendar.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 12, minute: 0)))
        let laEvening = try #require(laCalendar.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 17, minute: 0)))

        for localNow in [laNoon, laEvening] {
            let briefing = ProactiveAssistantEngine.buildBriefing(
                inbox: [],
                calendarSnapshot: snapshot,
                memoryEntries: [],
                vipSenders: [],
                myAddresses: ["henrik@ogard.no"],
                now: localNow,
                calendar: laCalendar,
                classify: { _, _ in .primary }
            )
            let eventIDs = Set(briefing.schedule.todayEvents.map(\.eventID))
            #expect(eventIDs == ["allday-12", "allday-span", "allday-recurring"])
            let recurringStart = briefing.schedule.todayEvents.first(where: { $0.eventID == "allday-recurring" })?.start
            #expect(recurringStart == dec12.start)
        }

        var osloCalendar = Calendar(identifier: .gregorian)
        osloCalendar.timeZone = try #require(TimeZone(identifier: "Europe/Oslo"))
        let osloEarly = try #require(osloCalendar.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 0, minute: 30)))

        let osloBriefing = ProactiveAssistantEngine.buildBriefing(
            inbox: [],
            calendarSnapshot: snapshot,
            memoryEntries: [],
            vipSenders: [],
            myAddresses: ["henrik@ogard.no"],
            now: osloEarly,
            calendar: osloCalendar,
            classify: { _, _ in .primary }
        )
        let osloIDs = Set(osloBriefing.schedule.todayEvents.map(\.eventID))
        #expect(osloIDs == ["allday-12", "allday-span", "allday-recurring"])
        #expect(!osloIDs.contains("allday-11"))
        #expect(!osloIDs.contains("allday-13"))
    }

    @Test("handles floating date-only tasks accurately across non-UTC time zones without false overdue or day bleed")
    func floatingDateOnlyTasksAcrossNonUTCTimeZones() throws {
        func makeVTodoTask(id: String, title: String, dateToken: String, legacyFlagOnly: Bool = false) throws -> PIMTask {
            let ics = """
            BEGIN:VCALENDAR
            VERSION:2.0
            BEGIN:VTODO
            UID:\(id)
            SUMMARY:\(title)
            DUE;VALUE=DATE:\(dateToken)
            STATUS:NEEDS-ACTION
            END:VTODO
            END:VCALENDAR
            """
            let parsed = try #require(ICSParser.parseTasks(from: ics).first)
            return PIMTask(
                id: id,
                sourceID: "s1",
                collectionID: "tasks-work",
                providerItemKey: id,
                uid: parsed.uid,
                title: parsed.summary,
                due: parsed.due,
                dueIsDateOnly: legacyFlagOnly ? false : parsed.dueIsDateOnly,
                status: .needsAction,
                rawPayload: ics
            )
        }

        let dueDec11 = try makeVTodoTask(id: "date-dec11", title: "Yesterday floating task", dateToken: "20261211")
        let dueDec12 = try makeVTodoTask(id: "date-dec12", title: "Today floating task", dateToken: "20261212")
        let dueDec13 = try makeVTodoTask(id: "date-dec13", title: "Tomorrow floating task", dateToken: "20261213")
        let legacyDec13 = try makeVTodoTask(
            id: "date-dec13-legacy",
            title: "Tomorrow legacy cached task",
            dateToken: "20261213",
            legacyFlagOnly: true
        )
        let googleDec13 = PIMTask(
            id: "date-dec13-google",
            sourceID: "s1",
            collectionID: "tasks-work",
            providerItemKey: "date-dec13-google",
            title: "Tomorrow Google task",
            due: dueDec13.due,
            dueIsDateOnly: true,
            status: .needsAction,
            rawPayload: #"{"id":"date-dec13-google","title":"Tomorrow Google task","due":"2026-12-13T00:00:00.000Z"}"#
        )
        // Genuine timed task at 16:00 PST on Dec 12 (= 2026-12-13 00:00:00 UTC) must remain timed.
        let timed1600PST = PIMTask(
            id: "timed-1600-pst",
            sourceID: "s1",
            collectionID: "tasks-work",
            providerItemKey: "timed-1600-pst",
            title: "4 PM PST deadline",
            due: dueDec13.due,
            dueIsDateOnly: false,
            status: .needsAction
        )

        let snapshot = MailboxToolCalendarSnapshot(
            events: [],
            tasks: [dueDec11, dueDec12, dueDec13, legacyDec13, googleDec13, timed1600PST],
            calendarNamesByCollectionID: [:],
            taskListNamesByCollectionID: ["tasks-work": "Work Tasks"],
            userEmails: ["henrik@ogard.no"]
        )

        var laCalendar = Calendar(identifier: .gregorian)
        laCalendar.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))
        let laNoon = try #require(laCalendar.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 12, minute: 0)))
        let laFourPM = try #require(laCalendar.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 16, minute: 0)))
        let laFivePM = try #require(laCalendar.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 17, minute: 0)))

        for (localNow, expectTimedOverdue) in [(laNoon, false), (laFourPM, false), (laFivePM, true)] {
            let briefing = ProactiveAssistantEngine.buildBriefing(
                inbox: [],
                calendarSnapshot: snapshot,
                memoryEntries: [],
                vipSenders: [],
                myAddresses: ["henrik@ogard.no"],
                now: localNow,
                calendar: laCalendar,
                classify: { _, _ in .primary }
            )
            let byID = Dictionary(uniqueKeysWithValues: briefing.schedule.dueTasks.map { ($0.id, $0) })
            #expect(Set(byID.keys) == ["date-dec11", "date-dec12", "timed-1600-pst"])
            #expect(byID["date-dec11"]?.isOverdue == true)
            #expect(byID["date-dec12"]?.isOverdue == false)
            #expect(byID["date-dec12"]?.dueIsDateOnly == true)
            #expect(byID["timed-1600-pst"]?.isOverdue == expectTimedOverdue)
            #expect(byID["timed-1600-pst"]?.dueIsDateOnly == false)
            #expect(byID["date-dec13"] == nil)
            #expect(byID["date-dec13-legacy"] == nil)
            #expect(byID["date-dec13-google"] == nil)

            if let todayDateOnlyItem = byID["date-dec12"] {
                let formatted = TodayPageView.taskDueText(
                    todayDateOnlyItem,
                    now: localNow,
                    locale: Locale(identifier: "en_US"),
                    calendar: laCalendar
                )
                #expect(formatted?.contains("12") == true)
            }
        }

        var osloCalendar = Calendar(identifier: .gregorian)
        osloCalendar.timeZone = try #require(TimeZone(identifier: "Europe/Oslo"))
        let osloEarly = try #require(osloCalendar.date(from: DateComponents(year: 2026, month: 12, day: 12, hour: 0, minute: 30)))

        let osloBriefing = ProactiveAssistantEngine.buildBriefing(
            inbox: [],
            calendarSnapshot: snapshot,
            memoryEntries: [],
            vipSenders: [],
            myAddresses: ["henrik@ogard.no"],
            now: osloEarly,
            calendar: osloCalendar,
            classify: { _, _ in .primary }
        )
        let osloByID = Dictionary(uniqueKeysWithValues: osloBriefing.schedule.dueTasks.map { ($0.id, $0) })
        #expect(osloByID["date-dec11"]?.isOverdue == true)
        #expect(osloByID["date-dec12"]?.isOverdue == false)
        #expect(osloByID["date-dec13"] == nil)
        #expect(osloByID["date-dec13-legacy"] == nil)
        #expect(osloByID["date-dec13-google"] == nil)
    }

    @Test("PIM event/task store writes notify briefing invalidation keys independently of mail counts")
    @MainActor
    func pimStoreNotificationsAndBriefingRefreshKeys() async throws {
        let rootDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("brev-pim-notify-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: rootDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: rootDir) }

        let localData = FilePIMSourceLocalDataStore(rootURL: rootDir)
        let eventStore = JSONPIMEventStore(localDataStore: localData)
        let taskStore = JSONPIMTaskStore(localDataStore: localData)

        let eventCounter = NotificationCounter()
        let taskCounter = NotificationCounter()
        let eventToken = NotificationCenter.default.addObserver(
            forName: .pimEventsCacheDidChange,
            object: nil,
            queue: nil
        ) { _ in eventCounter.increment() }
        let taskToken = NotificationCenter.default.addObserver(
            forName: .pimTasksCacheDidChange,
            object: nil,
            queue: nil
        ) { _ in taskCounter.increment() }
        defer {
            NotificationCenter.default.removeObserver(eventToken)
            NotificationCenter.default.removeObserver(taskToken)
        }

        let event = PIMEvent(
            id: "ev-1",
            sourceID: "src-cal",
            collectionID: "cal-1",
            providerItemKey: "ev-1",
            summary: "Design Sync",
            start: Self.now,
            end: Self.now.addingTimeInterval(1800),
            isAllDay: false,
            status: .confirmed
        )
        try await eventStore.saveEvents([event], for: "src-cal", collectionID: "cal-1")
        #expect(eventCounter.value >= 1)
        let afterSaveEvents = eventCounter.value
        try await eventStore.deleteEvents(for: "src-cal", collectionID: "cal-1")
        #expect(eventCounter.value > afterSaveEvents)

        let task = PIMTask(
            id: "task-1",
            sourceID: "src-task",
            collectionID: "list-1",
            providerItemKey: "task-1",
            title: "Ship release",
            due: Self.now,
            status: .needsAction
        )
        try await taskStore.saveTasks([task], for: "src-task", collectionID: "list-1")
        #expect(taskCounter.value >= 1)
        let afterSaveTasks = taskCounter.value
        try await taskStore.deleteTasks(for: "src-task", collectionID: "list-1")
        #expect(taskCounter.value > afterSaveTasks)

        let assistantKey0 = BrevMailRootView.proactiveBriefingRefreshKey([], quickSweepRevision: 0, pimRevision: 0)
        let assistantKey1 = BrevMailRootView.proactiveBriefingRefreshKey([], quickSweepRevision: 0, pimRevision: 1)
        #expect(assistantKey0 != assistantKey1)
        #if os(macOS)
        let todayKey0 = BrevMailRootView.todayRefreshKey([], quickSweepRevision: 0, pimRevision: 0)
        let todayKey1 = BrevMailRootView.todayRefreshKey([], quickSweepRevision: 0, pimRevision: 1)
        #expect(todayKey0 != todayKey1)
        #endif
    }

    @Test("ProactiveDailyBriefGenerator clear() rejects stale in-flight results and resets cache")
    func dailyBriefGeneratorRejectsInFlightResultAfterOptOutClear() async {
        let gate = AsyncResumeGate()
        let slowOnDevice = GatedStubBriefAIBackend(
            gate: gate,
            replyText: "Stale brief generated before opt-out."
        )
        let headers = [
            Self.header("suno", fromName: "Suno", fromEmail: "billing@suno.com",
                        subject: "Payment failed", snippet: "Card declined", minutesAgo: 30)
        ]
        let briefing = ProactiveAssistantEngine.buildBriefing(
            inbox: [(Self.source, headers)],
            calendarSnapshot: .empty,
            memoryEntries: [],
            vipSenders: [],
            myAddresses: ["henrik@ogard.no"],
            now: Self.now,
            calendar: Self.utcCalendar,
            classify: { header, id in
                InboxClassificationPolicy.classification(for: header, sourceID: id, overrideStore: .empty).category
            }
        )
        let generator = ProactiveDailyBriefGenerator()
        let optIn = AIWriterSettings(isEnabled: true, consentGiven: true, proactiveOnDeviceTriageEnabled: true)

        let inFlight = Task {
            await generator.generateBrief(
                for: briefing,
                waitingOnYouCount: 1,
                youreWaitingOnCount: 0,
                aiBackend: slowOnDevice,
                settings: optIn
            )
        }
        await gate.waitUntilEntered()
        await generator.clear()
        await gate.release()

        let staleResult = await inFlight.value
        #expect(staleResult == nil)
        #expect(await slowOnDevice.callCount == 1)

        // Because the stale result was not cached, re-enabling opt-in performs a fresh generation.
        await gate.setAutoRelease(true)
        let freshResult = await generator.generateBrief(
            for: briefing,
            waitingOnYouCount: 1,
            youreWaitingOnCount: 0,
            aiBackend: slowOnDevice,
            settings: optIn
        )
        #expect(freshResult == "Stale brief generated before opt-out.")
        #expect(await slowOnDevice.callCount == 2)
    }

    @Test("Today and proactive briefing refresh keys invalidate across local midnight clock advance")
    @MainActor
    func briefingRefreshKeysInvalidateAtLocalDayBoundary() {
        var oslo = Calendar(identifier: .gregorian)
        oslo.timeZone = TimeZone(identifier: "Europe/Oslo")!
        let beforeMidnight = oslo.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 23, minute: 59, second: 30))!
        let afterMidnight = oslo.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 0, minute: 0, second: 5))!

        let day1 = BrevMailRootView.briefingDayBucket(for: beforeMidnight, calendar: oslo)
        let day2 = BrevMailRootView.briefingDayBucket(for: afterMidnight, calendar: oslo)
        #expect(day1 != day2)
        #expect(BrevMailRootView.secondsUntilNextLocalDay(from: beforeMidnight, calendar: oslo) == 31)

        let proactiveDay1 = BrevMailRootView.proactiveBriefingRefreshKey([], dayBucket: day1)
        let proactiveDay2 = BrevMailRootView.proactiveBriefingRefreshKey([], dayBucket: day2)
        #expect(proactiveDay1 != proactiveDay2)
        #if os(macOS)
        let todayDay1 = BrevMailRootView.todayRefreshKey([], dayBucket: day1)
        let todayDay2 = BrevMailRootView.todayRefreshKey([], dayBucket: day2)
        #expect(todayDay1 != todayDay2)
        #endif
    }

    @Test("extractCachedIncomingInvite parses cached text/calendar invite.ics attachments without network")
    func extractCachedIncomingInviteReadsCachedICSAttachments() async throws {
        let now = Date(timeIntervalSince1970: 1_770_019_200) // 2026-02-02 08:00 UTC
        let sourceID = MailSourceID(accountID: "acc-1", mailboxID: "me")
        let header = MessageHeader(
            id: "msg-ics-att",
            threadID: "thr-ics-att",
            folderID: "INBOX",
            from: Correspondent(name: "Sarah", email: "sarah@example.com"),
            to: [Correspondent(name: "Henrik", email: "henrik@ogard.no")],
            subject: "Invitation: Architecture Review",
            snippet: "Please see attached invite.ics",
            date: now.addingTimeInterval(-300),
            isRead: false,
            isFlagged: false,
            hasAttachments: true
        )
        let icsPayload = """
        BEGIN:VCALENDAR
        VERSION:2.0
        METHOD:REQUEST
        BEGIN:VEVENT
        UID:invite-att-1@example.com
        DTSTART:20260202T100000Z
        DTEND:20260202T110000Z
        SUMMARY:Architecture Review
        END:VEVENT
        END:VCALENDAR
        """
        let icsData = try #require(icsPayload.data(using: .utf8))
        let pdfAttachment = Attachment(
            id: "att-pdf",
            name: "agenda.pdf",
            mimeType: "application/pdf",
            sizeBytes: 2048,
            resource: "r-pdf"
        )
        let icsAttachment = Attachment(
            id: "att-ics",
            name: "invite.ics",
            mimeType: "text/calendar; method=REQUEST",
            sizeBytes: icsData.count,
            resource: "r-ics"
        )
        let body = MessageBody(
            messageID: header.id,
            html: nil,
            plainText: "Please join us for the architecture review.",
            attachments: [pdfAttachment, icsAttachment]
        )

        let lookedUpIDs = NotificationCounter()
        let extracted = await ProactiveAssistantEngine.extractCachedIncomingInvite(
            header: header,
            body: body,
            sourceID: sourceID,
            cachedAttachmentData: { attachment in
                lookedUpIDs.increment()
                return attachment.id == icsAttachment.id ? icsData : nil
            }
        )

        let invite = try #require(extracted)
        #expect(invite.header.id == header.id)
        #expect(invite.sourceID == sourceID)
        #expect(invite.parsedEvent.summary == "Architecture Review")
        // Non-calendar attachments like agenda.pdf must never be fetched during invite scanning.
        #expect(lookedUpIDs.value == 1)

        // Uncached attachment miss returns nil gracefully without erroring.
        let uncached = await ProactiveAssistantEngine.extractCachedIncomingInvite(
            header: header,
            body: body,
            sourceID: sourceID,
            cachedAttachmentData: { _ in nil }
        )
        #expect(uncached == nil)
    }

    @Test("TodayDigestLoader builds calendar, task, and memory briefing when all mail reads fail or no sources exist")
    func todayDigestLoaderBuildsBriefingWithoutMailSources() async throws {
        let dayStart = Self.utcCalendar.startOfDay(for: Self.now)
        let eventA = PIMEvent(
            id: "ev-a",
            sourceID: "s1",
            collectionID: "work",
            providerItemKey: "ev-a",
            summary: "Design Review",
            start: dayStart.addingTimeInterval(13 * 3600),
            end: dayStart.addingTimeInterval(14 * 3600)
        )
        let eventB = PIMEvent(
            id: "ev-b",
            sourceID: "s1",
            collectionID: "work",
            providerItemKey: "ev-b",
            summary: "Vendor Sync",
            start: dayStart.addingTimeInterval(13.5 * 3600),
            end: dayStart.addingTimeInterval(14.5 * 3600)
        )
        let dueTask = PIMTask(
            id: "task-due",
            sourceID: "s1",
            collectionID: "tasks-work",
            providerItemKey: "task-due",
            title: "Approve release notes",
            due: Self.now.addingTimeInterval(3600),
            status: .needsAction
        )
        let snapshot = MailboxToolCalendarSnapshot(
            events: [eventA, eventB],
            tasks: [dueTask],
            calendarNamesByCollectionID: ["work": "Work"],
            taskListNamesByCollectionID: ["tasks-work": "Work Tasks"],
            userEmails: ["henrik@ogard.no"]
        )
        let memoryEntry = AgentMemoryEntry(
            category: .schedulingPreferences,
            fact: "Keep afternoons free for design reviews",
            isPinned: true
        )
        let failingSource = MailSourceID(accountID: "acct-offline", mailboxID: "inbox")

        let failedMailDigest = try #require(await TodayDigestLoader.load(
            sources: [failingSource],
            addresses: ["henrik@ogard.no"],
            now: Self.now,
            reminders: [],
            memoryEntries: [memoryEntry],
            calendarSnapshot: snapshot,
            calendar: Self.utcCalendar,
            read: { _ in nil },
            publish: { _ in }
        ))
        #expect(failedMailDigest.incomplete == true)
        #expect(failedMailDigest.briefing.schedule.todayEvents.count == 2)
        #expect(failedMailDigest.briefing.schedule.overlapCount == 1)
        #expect(failedMailDigest.briefing.schedule.dueTasks.map(\.id) == ["task-due"])
        #expect(failedMailDigest.briefing.memoryContext.count == 1)

        let noSourcesDigest = try #require(await TodayDigestLoader.load(
            sources: [],
            addresses: ["henrik@ogard.no"],
            now: Self.now,
            reminders: [],
            memoryEntries: [memoryEntry],
            calendarSnapshot: snapshot,
            calendar: Self.utcCalendar,
            read: { _ in nil },
            publish: { _ in }
        ))
        #expect(noSourcesDigest.incomplete == false)
        #expect(noSourcesDigest.briefing.schedule.todayEvents.count == 2)
        #expect(noSourcesDigest.briefing.schedule.overlapCount == 1)
        #expect(noSourcesDigest.briefing.schedule.dueTasks.map(\.id) == ["task-due"])
        #expect(noSourcesDigest.briefing.memoryContext.count == 1)
    }

    @Test("QuickSweepOutcomeToastPolicy warns explicitly when moved messages lack provider undo receipts")
    func quickSweepOutcomeToastWarnsWhenUndoUnavailable() throws {
        let normal = QuickSweepOutcomeToastPolicy.toast(
            movedCount: 4,
            missingDestinationCount: 0,
            providerFailureCount: 0,
            missingUndoCount: 0,
            firstProviderError: nil
        )
        #expect(normal == nil)

        let missingUndo = try #require(QuickSweepOutcomeToastPolicy.toast(
            movedCount: 3,
            missingDestinationCount: 0,
            providerFailureCount: 0,
            missingUndoCount: 3,
            firstProviderError: nil
        ))
        #expect(missingUndo.tone == .warning)
        #expect(missingUndo.message == "Cleaned up 3 messages. This cannot be undone.")

        let partialFailureAndMissingUndo = try #require(QuickSweepOutcomeToastPolicy.toast(
            movedCount: 2,
            missingDestinationCount: 0,
            providerFailureCount: 1,
            missingUndoCount: 2,
            firstProviderError: "timeout"
        ))
        #expect(partialFailureAndMissingUndo.tone == .warning)
        #expect(partialFailureAndMissingUndo.message.hasSuffix("This cannot be undone."))

        let someCannotBeUndone = try #require(QuickSweepOutcomeToastPolicy.toast(
            movedCount: 5,
            missingDestinationCount: 0,
            providerFailureCount: 0,
            missingUndoCount: 2,
            firstProviderError: nil
        ))
        #expect(someCannotBeUndone.message == "Cleaned up 5 messages. 2 of them can't be undone.")
    }
}

private final class NotificationCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func increment() {
        lock.withLock { count += 1 }
    }

    var value: Int {
        lock.withLock { count }
    }
}

private actor AsyncResumeGate {
    private var entered = false
    private var released = false
    private var autoRelease = false
    private var enterWaiter: CheckedContinuation<Void, Never>?
    private var releaseWaiter: CheckedContinuation<Void, Never>?

    func setAutoRelease(_ value: Bool) {
        autoRelease = value
    }

    func enterAndWait() async {
        entered = true
        enterWaiter?.resume()
        enterWaiter = nil
        if autoRelease || released { return }
        await withCheckedContinuation { continuation in
            releaseWaiter = continuation
        }
    }

    func waitUntilEntered() async {
        if entered { return }
        await withCheckedContinuation { continuation in
            enterWaiter = continuation
        }
    }

    func release() {
        released = true
        releaseWaiter?.resume()
        releaseWaiter = nil
    }
}

private actor GatedStubBriefAIBackend: AIBackend {
    nonisolated let identifier = "gated-stub-brief"
    nonisolated let displayName = "Gated On-Device AI"
    nonisolated let transparencyLabel = "On this Mac"
    nonisolated let isOnDeviceZeroNetwork = true
    private let gate: AsyncResumeGate
    private let replyText: String
    private(set) var callCount = 0

    init(gate: AsyncResumeGate, replyText: String) {
        self.gate = gate
        self.replyText = replyText
    }

    func generateReply(to _: [AIMessage], instruction _: String?) async throws -> AIResponse {
        callCount += 1
        await gate.enterAndWait()
        return AIResponse(text: replyText)
    }

    func shortcut(_: AIShortcutAction, on text: String) async throws -> AIResponse {
        AIResponse(text: text)
    }
}

private actor StubBriefAIBackend: AIBackend {
    nonisolated let identifier = "stub-brief"
    nonisolated let displayName = "Stub Brief AI"
    nonisolated let transparencyLabel = "On this Mac"
    nonisolated let isOnDeviceZeroNetwork: Bool
    private let replyText: String
    private(set) var callCount = 0
    private(set) var lastPrompt: String?

    init(isOnDeviceZeroNetwork: Bool, replyText: String) {
        self.isOnDeviceZeroNetwork = isOnDeviceZeroNetwork
        self.replyText = replyText
    }

    func generateReply(to messages: [AIMessage], instruction _: String?) async throws -> AIResponse {
        callCount += 1
        lastPrompt = messages.map(\.content).joined(separator: "\n")
        return AIResponse(text: replyText)
    }

    func shortcut(_: AIShortcutAction, on text: String) async throws -> AIResponse {
        AIResponse(text: text)
    }
}
