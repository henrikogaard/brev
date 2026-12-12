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
