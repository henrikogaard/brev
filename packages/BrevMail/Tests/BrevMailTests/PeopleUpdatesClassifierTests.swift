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
import BrevDesign
@testable import BrevMail
import Foundation
import Testing

@Suite("People and Updates classification and bundling")
@MainActor
struct PeopleUpdatesClassifierTests {
    private static let source = MailSourceID(accountID: "acct", mailboxID: "box")
    private static let now = Date(timeIntervalSince1970: 1_794_500_000)

    private static func header(
        id: String,
        fromName: String? = "Maya",
        fromEmail: String = "maya@example.com",
        subject: String = "Coffee tomorrow?",
        snippet: String = "Are you free at 10?",
        minutesAgo: Double = 0,
        isRead: Bool = false,
        labels: [String] = []
    ) -> MessageHeader {
        MessageHeader(
            id: id,
            threadID: id,
            folderID: "inbox",
            from: Correspondent(name: fromName, email: fromEmail),
            subject: subject,
            snippet: snippet,
            date: now.addingTimeInterval(-minutesAgo * 60),
            isRead: isRead,
            labels: labels
        )
    }

    private static func isolatedOverrideStore() -> (InboxSenderCategoryOverrideStore, () -> Void) {
        let suite = "PeopleUpdatesClassifierTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        return (
            InboxSenderCategoryOverrideStore(defaults: defaults),
            { defaults.removePersistentDomain(forName: suite) }
        )
    }

    @Test("Gmail Social, Promotions, Updates and Forums categories route to Updates", arguments: [
        "\\CATEGORY_SOCIAL", "\\CATEGORY_PROMOTIONS", "\\CATEGORY_UPDATES", "CATEGORY_FORUMS"
    ])
    func providerCategoriesRouteToUpdates(label: String) {
        let (store, cleanup) = Self.isolatedOverrideStore()
        defer { cleanup() }
        let message = Self.header(id: "g1", labels: ["\\Inbox", label])
        let result = PeopleUpdatesClassifier.classify(header: message, senderOverrideStore: store)
        #expect(result.bucket == .updates)
        let normalized = label.hasPrefix("\\") ? String(label.dropFirst()) : label
        #expect(result.signal == .providerCategory(normalized))
    }

    @Test("Gmail Primary adds no signal, and a sender override still wins over a provider category")
    func providerPrimaryFallsThroughAndOverrideWins() {
        let (store, cleanup) = Self.isolatedOverrideStore()
        defer { cleanup() }
        let person = Self.header(id: "g2", labels: ["\\Inbox", "\\CATEGORY_PERSONAL"])
        #expect(PeopleUpdatesClassifier.classify(header: person, senderOverrideStore: store).signal == .directPerson)
        let code = Self.header(
            id: "g3", fromEmail: "no-reply@bank.example", subject: "Your code",
            labels: ["CATEGORY_PERSONAL"]
        )
        #expect(PeopleUpdatesClassifier.classify(header: code, senderOverrideStore: store).bucket == .updates)

        let promo = Self.header(id: "g4", fromEmail: "friend@example.com", labels: ["CATEGORY_PROMOTIONS"])
        store.set(.people, forSenderEmail: "friend@example.com")
        let overridden = PeopleUpdatesClassifier.classify(header: promo, senderOverrideStore: store)
        #expect(overridden.bucket == .people)
        #expect(overridden.signal == .senderOverride(.people))
    }

    @Test("Classifier routes List-Unsubscribe, bulk precedence, no-reply, and transactional mail to Updates")
    func classifiesUpdateSignals() {
        let (store, cleanup) = Self.isolatedOverrideStore()
        defer { cleanup() }

        let listMessage = Self.header(id: "m1", fromName: "Maya", fromEmail: "maya@digest.example", subject: "Weekly notes")
        let listResult = PeopleUpdatesClassifier.classify(
            header: listMessage,
            signals: PeopleUpdatesHeaderSignals(hasListUnsubscribe: true),
            repliedSenderEmails: [],
            senderOverrideStore: store
        )
        #expect(listResult.bucket == .updates)
        #expect(listResult.signal == .listUnsubscribeHeader)

        let bulkResult = PeopleUpdatesClassifier.classify(
            header: Self.header(id: "m2", fromName: "Team", fromEmail: "team@example.com", subject: "Status"),
            signals: PeopleUpdatesHeaderSignals(isBulkPrecedence: true),
            repliedSenderEmails: [],
            senderOverrideStore: store
        )
        #expect(bulkResult.bucket == .updates)
        #expect(bulkResult.signal == .bulkPrecedence)

        let noReplyResult = PeopleUpdatesClassifier.classify(
            header: Self.header(id: "m3", fromName: "Linear", fromEmail: "no-reply@linear.app", subject: "Assigned to you"),
            repliedSenderEmails: [],
            senderOverrideStore: store
        )
        #expect(noReplyResult.bucket == .updates)
        #expect(noReplyResult.signal == .automatedSenderAddress)

        let receiptResult = PeopleUpdatesClassifier.classify(
            header: Self.header(
                id: "m4",
                fromName: "Acme Store",
                fromEmail: "orders@acme.example",
                subject: "Your receipt for order #42"
            ),
            repliedSenderEmails: [],
            senderOverrideStore: store
        )
        #expect(receiptResult.bucket == .updates)

        let vercelResult = PeopleUpdatesClassifier.classify(
            header: Self.header(
                id: "m5",
                fromName: "Vercel",
                fromEmail: "deployments@vercel.com",
                subject: "Production deployment succeeded",
                snippet: "harbour-data deployed from main with no build warnings."
            ),
            repliedSenderEmails: [],
            senderOverrideStore: store
        )
        #expect(vercelResult.bucket == .updates)
        #expect(vercelResult.signal == .automatedSenderAddress)

        let ciSubjectResult = PeopleUpdatesClassifier.classify(
            header: Self.header(
                id: "m6",
                fromName: "Buildkite",
                fromEmail: "hello@buildkite.example",
                subject: "Build failed on main",
                snippet: "Pipeline failed in integration step."
            ),
            repliedSenderEmails: [],
            senderOverrideStore: store
        )
        #expect(ciSubjectResult.bucket == .updates)
    }

    @Test("Classifier keeps direct people and senders the user has written to in People")
    func classifiesDirectAndRepliedSendersAsPeople() {
        let (store, cleanup) = Self.isolatedOverrideStore()
        defer { cleanup() }

        let human = Self.header(id: "m1", fromName: "Daniel", fromEmail: "daniel@example.com", subject: "Lunch?")
        let directResult = PeopleUpdatesClassifier.classify(
            header: human,
            repliedSenderEmails: [],
            senderOverrideStore: store
        )
        #expect(directResult.bucket == .people)
        #expect(directResult.signal == .directPerson)

        // Human names whose suffix matches short role tokens (e.g. "ci", "bot") stay in People.
        for (name, email) in [("Staci", "staci@example.com"), ("Abbot", "abbot@example.com")] {
            let result = PeopleUpdatesClassifier.classify(
                header: Self.header(id: email, fromName: name, fromEmail: email, subject: "Quick question"),
                repliedSenderEmails: [],
                senderOverrideStore: store
            )
            #expect(result.bucket == .people)
            #expect(result.signal == .directPerson)
        }

        // Even if the subject mentions "invoice", a sender I have written to stays in People.
        let replied = Self.header(id: "m2", fromName: "Sara", fromEmail: "sara@studio.example", subject: "Re: invoice question")
        let repliedResult = PeopleUpdatesClassifier.classify(
            header: replied,
            repliedSenderEmails: ["sara@studio.example"],
            senderOverrideStore: store
        )
        #expect(repliedResult.bucket == .people)
        #expect(repliedResult.signal == .repliedToSender)
    }

    @Test("People tab keeps date section headers while Updates tab stays sender-bundled")
    func peopleTabUsesDateSectionHeaders() {
        #expect(PeopleUpdatesListLayoutPolicy.usesDateSectionHeaders(
            showsPeopleUpdatesBar: true,
            activeTab: .people,
            groupByDate: true
        ))
        #expect(PeopleUpdatesListLayoutPolicy.usesDateSectionHeaders(
            showsPeopleUpdatesBar: true,
            activeTab: .all,
            groupByDate: true
        ))
        #expect(!PeopleUpdatesListLayoutPolicy.usesDateSectionHeaders(
            showsPeopleUpdatesBar: true,
            activeTab: .updates,
            groupByDate: true
        ))
        #expect(!PeopleUpdatesListLayoutPolicy.usesDateSectionHeaders(
            showsPeopleUpdatesBar: true,
            activeTab: .people,
            groupByDate: false
        ))
    }

    @Test("Collapsed People date sections are excluded from both bulk selectable headers and visible row IDs (#370)")
    func collapsedPeopleDateSectionExcludedFromBulkSelectAndVisibleRows() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let referenceDate = calendar.date(from: DateComponents(year: 2026, month: 11, day: 12, hour: 15, minute: 0))!

        let todayMsg = MessageHeader(
            id: "today-1",
            threadID: "t-today",
            folderID: "inbox",
            from: Correspondent(name: "Maya", email: "maya@example.com"),
            subject: "Today's check-in",
            snippet: "Quick sync at 4?",
            date: referenceDate.addingTimeInterval(-1800)
        )
        let yesterdayMsg = MessageHeader(
            id: "yesterday-1",
            threadID: "t-yesterday",
            folderID: "inbox",
            from: Correspondent(name: "Daniel", email: "daniel@example.com"),
            subject: "Yesterday's notes",
            snippet: "Following up on Monday.",
            date: referenceDate.addingTimeInterval(-86400)
        )
        let snapshot = MessageListPresentationSnapshot(
            headers: [todayMsg, yesterdayMsg],
            pinnedMessageIDs: [],
            groupByDate: true,
            collapsedDateSectionIDs: ["Yesterday"],
            referenceDate: referenceDate,
            calendar: calendar,
            sourceHeaders: [todayMsg, yesterdayMsg],
            filteredUngroupedHeaders: [todayMsg, yesterdayMsg],
            navigationHeaders: [todayMsg, yesterdayMsg],
            sourceID: Self.source,
            groupsThreads: true
        )

        // People tab: both bulk Select All projection and visible date-section rows exclude collapsed Yesterday.
        let peopleSelectable = PeopleUpdatesListLayoutPolicy.selectableHeaders(
            in: snapshot,
            showsPeopleUpdatesBar: true,
            activeTab: .people,
            groupByDate: true,
            sourceID: Self.source,
            expandedUpdateBundleIDs: []
        )
        let expectedVisibleIDs = snapshot.dateSections.flatMap(\.visibleHeaders).map(\.id)
        #expect(expectedVisibleIDs == ["today-1"])
        #expect(peopleSelectable.map(\.id) == expectedVisibleIDs)

        // All tab: matches the exact same collapsed-section visibility.
        let allSelectable = PeopleUpdatesListLayoutPolicy.selectableHeaders(
            in: snapshot,
            showsPeopleUpdatesBar: true,
            activeTab: .all,
            groupByDate: true,
            sourceID: Self.source,
            expandedUpdateBundleIDs: []
        )
        #expect(allSelectable.map(\.id) == ["today-1"])

        // Updates tab: preserves the sender-bundle projection rather than date sections.
        let update1 = Self.header(id: "u1", fromName: "Linear", fromEmail: "notifications@linear.app", subject: "One")
        let update2 = Self.header(id: "u2", fromName: "Linear", fromEmail: "notifications@linear.app", subject: "Two")
        let updateSolo = Self.header(id: "u3", fromName: "Vercel", fromEmail: "deployments@vercel.com", subject: "Deploy")
        let updatesSnapshot = MessageListPresentationSnapshot(
            headers: [update1, update2, updateSolo],
            pinnedMessageIDs: [],
            groupByDate: true,
            collapsedDateSectionIDs: ["Today"],
            referenceDate: Self.now,
            calendar: calendar,
            sourceHeaders: [update1, update2, updateSolo],
            filteredUngroupedHeaders: [update1, update2, updateSolo],
            navigationHeaders: [update1, update2, updateSolo],
            sourceID: Self.source,
            groupsThreads: true
        )
        let updatesSelectableCollapsed = PeopleUpdatesListLayoutPolicy.selectableHeaders(
            in: updatesSnapshot,
            showsPeopleUpdatesBar: true,
            activeTab: .updates,
            groupByDate: true,
            sourceID: Self.source,
            expandedUpdateBundleIDs: []
        )
        #expect(updatesSelectableCollapsed.map(\.id) == ["u3"])

        let updatesSelectableExpanded = PeopleUpdatesListLayoutPolicy.selectableHeaders(
            in: updatesSnapshot,
            showsPeopleUpdatesBar: true,
            activeTab: .updates,
            groupByDate: true,
            sourceID: Self.source,
            expandedUpdateBundleIDs: ["notifications@linear.app"]
        )
        #expect(updatesSelectableExpanded.map(\.id) == ["u1", "u2", "u3"])
    }

    @Test(
        "Collapsing Yesterday preserves selected inline children inside an expanded Today thread while pruning Yesterday (#370)"
    )
    func collapsingDateSectionPreservesVisibleInlineChildrenAndPrunesCollapsedSection() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let referenceDate = calendar.date(from: DateComponents(year: 2026, month: 11, day: 12, hour: 15, minute: 0))!

        let todayParent = MessageHeader(
            id: "today-parent",
            threadID: "t-today",
            folderID: "inbox",
            from: Correspondent(name: "Maya", email: "maya@example.com"),
            subject: "Re: Q4 Launch",
            snippet: "Latest reply today.",
            date: referenceDate.addingTimeInterval(-1800)
        )
        let todayChild = MessageHeader(
            id: "today-child",
            threadID: "t-today",
            folderID: "inbox",
            from: Correspondent(name: "Daniel", email: "daniel@example.com"),
            subject: "Q4 Launch",
            snippet: "Original message earlier today.",
            date: referenceDate.addingTimeInterval(-7200)
        )
        let yesterdayParent = MessageHeader(
            id: "yesterday-parent",
            threadID: "t-yesterday",
            folderID: "inbox",
            from: Correspondent(name: "Ingrid", email: "ingrid@northwind.example"),
            subject: "Re: Stavanger rollout",
            snippet: "Latest reply yesterday.",
            date: referenceDate.addingTimeInterval(-86400)
        )
        let yesterdayChild = MessageHeader(
            id: "yesterday-child",
            threadID: "t-yesterday",
            folderID: "inbox",
            from: Correspondent(name: "Marte", email: "marte@northwind.example"),
            subject: "Stavanger rollout",
            snippet: "Earlier message yesterday.",
            date: referenceDate.addingTimeInterval(-90000)
        )

        let allHeaders = [todayParent, todayChild, yesterdayParent, yesterdayChild]
        let collapsedYesterdaySnapshot = MessageListPresentationSnapshot(
            headers: [todayParent, yesterdayParent],
            pinnedMessageIDs: [],
            groupByDate: true,
            collapsedDateSectionIDs: ["Yesterday"],
            referenceDate: referenceDate,
            calendar: calendar,
            sourceHeaders: allHeaders,
            filteredUngroupedHeaders: allHeaders,
            navigationHeaders: allHeaders,
            sourceID: Self.source,
            groupsThreads: true
        )

        var bulkSelection: Set<MessageHeader.ID> = [
            "today-parent",
            "today-child",
            "yesterday-parent",
            "yesterday-child",
        ]
        let visibleBulkIDs = PeopleUpdatesListLayoutPolicy.visibleBulkRowIDs(
            in: collapsedYesterdaySnapshot,
            showsPeopleUpdatesBar: true,
            activeTab: .people,
            groupByDate: true,
            sourceID: Self.source,
            expandedUpdateBundleIDs: [],
            allowsInlineThreading: true,
            groupsThreads: true,
            expandedThreadIDs: ["t-today", "t-yesterday"]
        )
        bulkSelection.formIntersection(visibleBulkIDs)

        // Today's expanded parent + inline child stay selected; Yesterday's parent + child are pruned.
        #expect(bulkSelection == Set(["today-parent", "today-child"]))

        // Keyboard selection unit stays top-level rows only.
        let keyboardRows = PeopleUpdatesListLayoutPolicy.selectableHeaders(
            in: collapsedYesterdaySnapshot,
            showsPeopleUpdatesBar: true,
            activeTab: .people,
            groupByDate: true,
            sourceID: Self.source,
            expandedUpdateBundleIDs: []
        )
        #expect(keyboardRows.map(\.id) == ["today-parent"])
    }

    @Test("bulk actions on a closed conversation reach its older messages in the same folder")
    func bulkActionsReachTheWholeClosedConversation() {
        func message(_ id: String, thread: String, folder: String = "inbox", age: TimeInterval) -> MessageHeader {
            MessageHeader(
                id: id, threadID: thread, folderID: folder,
                from: Correspondent(name: "Maya", email: "maya@example.com"),
                subject: "Cabin weekend", snippet: "", date: Date(timeIntervalSince1970: 1_700_000_000 - age)
            )
        }
        let newest = message("newest", thread: "cabin", age: 0)
        let older = message("older", thread: "cabin", age: 60)
        let sent = message("sent", thread: "cabin", folder: "sent", age: 120)
        let other = message("other", thread: "other", age: 180)
        let all = [newest, older, sent, other]
        let snapshot = MessageListPresentationSnapshot(
            headers: [newest, other], pinnedMessageIDs: [], groupByDate: false, collapsedDateSectionIDs: [],
            sourceHeaders: all, filteredUngroupedHeaders: all, navigationHeaders: all,
            sourceID: Self.source, groupsThreads: true
        )
        func targets(_ selection: Set<String>, grouped: Bool = true, open: Set<String> = []) -> Set<String> {
            PeopleUpdatesListLayoutPolicy.bulkTargetIDs(
                for: selection, in: snapshot, groupsThreads: grouped, expandedThreadIDs: open
            )
        }

        #expect(targets(["newest"]) == ["newest", "older"])
        #expect(targets(["newest"], open: ["cabin"]) == ["newest"])
        #expect(targets(["newest"], grouped: false) == ["newest"])
        #expect(targets(["other"]) == ["other"])
        // A message that is gone stays in, so the action can say that the selection changed.
        #expect(targets(["missing"]) == ["missing"])
    }

    @Test("Sender overrides persist across reloads and take precedence over heuristics")
    func senderOverridesPersistAndWin() {
        let suite = "PeopleUpdatesOverride-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = InboxSenderCategoryOverrideStore(defaults: defaults)
        store.set(.people, forSenderEmail: "No-Reply@Linear.app")

        let reloaded = InboxSenderCategoryOverrideStore(defaults: defaults)
        let linear = Self.header(id: "m1", fromName: "Linear", fromEmail: "no-reply@linear.app", subject: "Notification")
        let movedToPeople = PeopleUpdatesClassifier.classify(
            header: linear,
            signals: PeopleUpdatesHeaderSignals(hasListUnsubscribe: true),
            repliedSenderEmails: [],
            senderOverrideStore: reloaded
        )
        #expect(movedToPeople.bucket == .people)
        #expect(movedToPeople.signal == .senderOverride(.people))

        reloaded.set(.updates, forSenderEmail: "daniel@example.com")
        let movedToUpdates = PeopleUpdatesClassifier.classify(
            header: Self.header(id: "m2", fromName: "Daniel", fromEmail: "daniel@example.com", subject: "Hello"),
            repliedSenderEmails: ["daniel@example.com"],
            senderOverrideStore: reloaded
        )
        #expect(movedToUpdates.bucket == .updates)
        #expect(movedToUpdates.signal == .senderOverride(.updates))
    }

    @Test("Updates bundler groups multiple messages per sender and speaks a summary")
    func updatesBundlerGroupsBySender() {
        let h1 = Self.header(
            id: "m1",
            fromName: "Linear",
            fromEmail: "notifications@linear.app",
            subject: "Issue #1",
            minutesAgo: 5,
            isRead: false
        )
        let h2 = Self.header(
            id: "m2",
            fromName: "Linear",
            fromEmail: "notifications@linear.app",
            subject: "Issue #2",
            minutesAgo: 30,
            isRead: false
        )
        let h3 = Self.header(
            id: "m3",
            fromName: "GitHub",
            fromEmail: "notifications@github.com",
            subject: "PR review",
            minutesAgo: 15,
            isRead: true
        )

        let bundles = UpdatesSenderBundler.bundle([h1, h2, h3], sourceID: Self.source)
        #expect(bundles.count == 2)
        #expect(bundles[0].senderName == "Linear")
        #expect(bundles[0].headers.map(\.id) == ["m1", "m2"])
        #expect(bundles[0].unreadCount == 2)
        #expect(bundles[0].newText(locale: Locale(identifier: "en")) == "2 new")
        #expect(bundles[0].spokenSummary(locale: Locale(identifier: "en")) == "Linear, 2 messages, 2 new, Issue #1")
        #expect(bundles[1].newText(locale: Locale(identifier: "en")) == nil)
        #expect(bundles[1].senderName == "GitHub")
        #expect(bundles[1].headers.map(\.id) == ["m3"])
    }

    @Test("Counts on MockBackend inbox split People, Updates, and All accurately")
    func mockMailboxCounts() async throws {
        let (store, cleanup) = Self.isolatedOverrideStore()
        defer { cleanup() }

        let backend = MockBackend()
        let folders = try await backend.folders()
        let inbox = try #require(folders.first { $0.role == .inbox })
        let headers = try await backend.messages(in: inbox, pageToken: nil).headers

        let counts = PeopleUpdatesCounts.compute(
            headers: headers,
            repliedSenderEmails: [],
            senderOverrideStore: store
        )
        #expect(counts.allCount == headers.count)
        #expect(counts.peopleCount + counts.updatesCount == counts.allCount)
        #expect(counts.peopleCount > 0)
        #expect(counts.updatesCount > 0)
    }

    @Test("Subscriptions catalog groups List-Unsubscribe senders and archives all with Undo")
    func subscriptionsCatalogAndArchiveAllWithUndo() async throws {
        let backend = MockBackend()
        let folders = try await backend.folders()
        let inbox = try #require(folders.first { $0.role == .inbox })
        let archive = try #require(folders.first { $0.role == .archive })
        let sourceID = MailSourceID(accountID: backend.account.id, mailboxID: backend.account.id)

        let h1 = Self.header(
            id: "m7",
            fromName: "Coastal Post",
            fromEmail: "news@example.org",
            subject: "Edition 1",
            minutesAgo: 10
        )
        let h2 = Self.header(
            id: "newsletter-1",
            fromName: "Coastal Post",
            fromEmail: "news@example.org",
            subject: "Edition 2",
            minutesAgo: 60
        )
        let b1 = try await backend.body(for: "m7", sourceID: sourceID)
        let b2 = try await backend.body(for: "newsletter-1", sourceID: sourceID)

        let groups = SubscriptionsCatalogBuilder.build(
            candidates: [
                SubscriptionsCandidate(sourceID: sourceID, header: h1, listUnsubscribe: b1.listUnsubscribe),
                SubscriptionsCandidate(sourceID: sourceID, header: h2, listUnsubscribe: b2.listUnsubscribe),
            ]
        )

        #expect(groups.count == 1)
        #expect(groups[0].senderEmail == "news@example.org")
        #expect(groups[0].messageCount == 2)
        #expect(groups[0].lastReceived == h1.date)
        #expect(groups[0].unsubscribeOptions.requiresExplicitConfirmation)
        #expect(UnsubscribeQuestion(senderName: groups[0].senderName, options: groups[0].unsubscribeOptions) != nil)

        // Verify real cross-folder Archive all + Undo on MockBackend
        let inboxHeaders = try await backend.messages(in: inbox, pageToken: nil).headers
        let target1 = try #require(inboxHeaders.first)
        let customFolder = folders.first { $0.role == .custom }
        var groupedHeaders = [target1]
        if let customFolder,
           let customHeader = try await backend.messages(in: customFolder, pageToken: nil).headers.first {
            groupedHeaders.append(customHeader)
        }
        let senderGroup = SubscriptionSenderGroup(
            id: "\(sourceID.accountID):\(sourceID.mailboxID):\(target1.from.email.lowercased())",
            sourceID: sourceID,
            senderName: target1.from.displayName,
            senderEmail: target1.from.email.lowercased(),
            headers: groupedHeaders,
            lastReceived: target1.date,
            unsubscribeOptions: groups[0].unsubscribeOptions
        )
        let undoQueue = UndoQueue(timeout: 30)
        let archived = await SubscriptionsActions.archiveAllMessages(
            in: senderGroup,
            folders: folders,
            backend: backend,
            undoQueue: undoQueue
        )
        #expect(archived)
        let afterArchive = try await backend.messages(in: inbox, pageToken: nil).headers
        #expect(!afterArchive.contains { $0.id == target1.id })

        let undone = await undoQueue.undo()?.value ?? false
        #expect(undone)
        let afterUndo = try await backend.messages(in: inbox, pageToken: nil).headers
        #expect(afterUndo.contains { $0.id == target1.id })

        // Verify failure returns false when no archive folder exists
        let failed = await SubscriptionsActions.archiveAllMessages(
            in: senderGroup,
            folders: [inbox],
            backend: backend,
            undoQueue: undoQueue
        )
        #expect(!failed)
    }

    @Test("Subscriptions leaves out a sender once all their mail is archived, also in a folder under Archive")
    func subscriptionsHidesArchivedSenders() throws {
        let folders = [
            Folder(id: "inbox", name: "Inbox", role: .inbox),
            Folder(id: "letters", name: "Letters", role: .custom),
            Folder(id: "archive", name: "Archive", role: .archive),
            Folder(id: "archive-old", name: "Old", role: .custom, parentID: "archive"),
            Folder(id: "archive-old-2025", name: "2025", role: .custom, parentID: "archive-old"),
        ]
        let scope = try #require(SubscriptionsArchiveScope(folders: folders, capabilities: []))
        #expect(!scope.isArchived(folderID: "inbox"))
        #expect(!scope.isArchived(folderID: "letters"))
        #expect(scope.isArchived(folderID: "archive"))
        #expect(scope.isArchived(folderID: "archive-old-2025"))
        #expect(SubscriptionsArchiveScope(folders: [folders[0]], capabilities: []) == nil)

        let options = ListUnsubscribeOptions.parse(listUnsubscribe: "<https://news.example/leave>", listUnsubscribePost: nil)
        func candidate(_ id: String, from email: String, isArchived: Bool) -> SubscriptionsCandidate {
            SubscriptionsCandidate(
                sourceID: Self.source, header: Self.header(id: id, fromEmail: email),
                listUnsubscribe: options, isArchived: isArchived
            )
        }
        let groups = SubscriptionsCatalogBuilder.build(candidates: [
            candidate("a1", from: "all@archived.example", isArchived: true),
            candidate("a2", from: "all@archived.example", isArchived: true),
            candidate("b1", from: "some@archived.example", isArchived: true),
            candidate("b2", from: "some@archived.example", isArchived: false),
        ])
        #expect(groups.map(\.senderEmail) == ["some@archived.example"])
    }

    @Test("On Gmail, mail is archived when it has left Inbox, whatever stars and labels it keeps")
    func gmailArchiveScope() throws {
        let scope = try #require(SubscriptionsArchiveScope(folders: [
            Folder(id: "INBOX", name: "Inbox", role: .inbox),
            Folder(id: "STARRED", name: "Starred", role: .starred),
            Folder(id: "IMPORTANT", name: "Important", role: .custom),
            Folder(id: "ALL_MAIL", name: "All Mail", role: .allMail),
        ], capabilities: [.labels]))
        #expect(!scope.isArchived(folderID: "INBOX"))
        #expect(["STARRED", "IMPORTANT", "ALL_MAIL"].allSatisfy { scope.isArchived(folderID: $0) })
    }

    @Test("Undo of Archive all hands the sender back, and archived mail stays where it was filed")
    func undoReturnsSubscriptionSender() async throws {
        let backend = MockBackend()
        let folders = try await backend.folders()
        let inbox = try #require(folders.first { $0.role == .inbox })
        let sourceID = MailSourceID(accountID: backend.account.id, mailboxID: backend.account.id)
        let target = try #require(try await backend.messages(in: inbox, pageToken: nil).headers.first)
        let filedFolder = try #require(folders.first { $0.id == "archive-newsletters" })
        let filed = try #require(try await backend.messages(in: filedFolder, pageToken: nil).headers.first)
        let group = SubscriptionSenderGroup(
            id: "sender", sourceID: sourceID, senderName: "Sender", senderEmail: target.from.email,
            headers: [target, filed], lastReceived: target.date,
            unsubscribeOptions: ListUnsubscribeOptions.parse(
                listUnsubscribe: "<https://news.example/leave>", listUnsubscribePost: nil
            )
        )
        let undoQueue = UndoQueue(timeout: 30)
        var returned: [SubscriptionSenderGroup] = []
        #expect(await SubscriptionsActions.archiveAllMessages(
            in: group, folders: folders, backend: backend, undoQueue: undoQueue, onUndone: { returned.append($0) }
        ))
        #expect(returned.isEmpty)
        #expect(try await backend.messages(in: filedFolder, pageToken: nil).headers.contains { $0.id == filed.id })
        #expect(await undoQueue.undo()?.value == true)
        #expect(returned.map(\.id) == ["sender"])
        #expect(try await backend.messages(in: inbox, pageToken: nil).headers
            .contains { $0.id == returned.first?.headers.first?.id })
    }

    private static func subscription(_ id: String, minutesAgo: Double) -> SubscriptionSenderGroup {
        let header = header(id: id, minutesAgo: minutesAgo)
        return SubscriptionSenderGroup(
            id: id, sourceID: source, senderName: id, senderEmail: "\(id)@news.example",
            headers: [header], lastReceived: header.date,
            unsubscribeOptions: ListUnsubscribeOptions.parse(
                listUnsubscribe: "<https://news.example/leave>", listUnsubscribePost: nil
            )
        )
    }

    @Test("A sender that Undo brought back is listed each time the page loads until the catalog finds it")
    func restoredSubscriptionWaitsForCache() {
        let first = Self.subscription("first", minutesAgo: 1)
        let second = Self.subscription("second", minutesAgo: 5)
        var restorations = SubscriptionRestorations()
        restorations.add(first)
        #expect(restorations.revision == 1)
        // The page can close and open many times before the mail is cached, and then before its text is.
        #expect(restorations.merge(into: [second], cachedIDs: [Self.source: ["second"]]) == [first, second])
        #expect(restorations.merge(into: [second], cachedIDs: [Self.source: ["second"]]) == [first, second])
        #expect(restorations.merge(into: [second], cachedIDs: [Self.source: ["first", "second"]]) == [first, second])
        #expect(restorations.merge(into: [first, second], cachedIDs: [Self.source: ["first", "second"]]) == [first, second])
        #expect(restorations.merge(into: [second], cachedIDs: [Self.source: ["second"]]) == [second])
    }

    @Test("A restored sender doesn't come back after their mail is archived or deleted, or in another mailbox")
    func restoredSubscriptionIsForgotten() {
        let first = Self.subscription("first", minutesAgo: 1)
        var movedInInbox = SubscriptionRestorations()
        movedInInbox.add(first)
        #expect(movedInInbox.merge(into: [], cachedIDs: [Self.source: ["first"]]) == [first])
        #expect(movedInInbox.merge(into: [], cachedIDs: [Self.source: []]).isEmpty)
        #expect(movedInInbox.merge(into: [], cachedIDs: [Self.source: ["first"]]).isEmpty)

        var archivedAgain = SubscriptionRestorations()
        archivedAgain.add(first)
        archivedAgain.remove(id: first.id)
        #expect(archivedAgain.merge(into: [], cachedIDs: [Self.source: []]).isEmpty)

        var hiddenMailbox = SubscriptionRestorations()
        hiddenMailbox.add(first)
        #expect(hiddenMailbox.merge(into: [], cachedIDs: [:]).isEmpty)
        #expect(hiddenMailbox.merge(into: [], cachedIDs: [Self.source: []]) == [first])
    }

    @Test("Undo gives a header its new ID and leaves other headers alone")
    func headerTakesRestoredID() {
        let header = Self.header(id: "INBOX:4", subject: "News")
        let restored = header.remapped(using: ["INBOX:4": "INBOX:9"])
        #expect(restored.id == "INBOX:9")
        #expect(restored.threadID == "INBOX:9")
        #expect(restored.subject == "News")
        #expect(header.remapped(using: ["INBOX:5": "INBOX:9"]) == header)
    }

    @Test("Simultaneously initialized override stores merge writes across windows without clobbering")
    func overrideStoreMergesAcrossWindows() throws {
        let suite = "PeopleUpdatesCrossWindow-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let windowOne = InboxSenderCategoryOverrideStore(defaults: defaults)
        let windowTwo = InboxSenderCategoryOverrideStore(defaults: defaults)

        windowOne.set(.updates, forSenderEmail: "maya@company.com")
        windowTwo.set(.people, forSenderEmail: "notifications@linear.app")

        let fresh = InboxSenderCategoryOverrideStore(defaults: defaults)
        #expect(fresh.bucket(forSenderEmail: "maya@company.com") == .updates)
        #expect(fresh.bucket(forSenderEmail: "notifications@linear.app") == .people)
    }

    @Test("Updates bundler retains multiple messages from the same thread when built from ungrouped headers")
    func updatesBundlerIncludesAllThreadedMessages() {
        let m1 = MessageHeader(
            id: "u1",
            threadID: "shared-thread",
            folderID: "inbox",
            from: Correspondent(name: "Linear", email: "notifications@linear.app"),
            to: [],
            subject: "Issue #1 updated",
            snippet: "Assigned to you",
            date: Date().addingTimeInterval(-60),
            isRead: false,
            isFlagged: false,
            hasAttachments: false
        )
        let m2 = MessageHeader(
            id: "u2",
            threadID: "shared-thread",
            folderID: "inbox",
            from: Correspondent(name: "Linear", email: "notifications@linear.app"),
            to: [],
            subject: "Re: Issue #1 updated",
            snippet: "New comment",
            date: Date().addingTimeInterval(-120),
            isRead: false,
            isFlagged: false,
            hasAttachments: false
        )
        let bundles = UpdatesSenderBundler.bundle([m1, m2], sourceID: nil)
        #expect(bundles.count == 1)
        #expect(bundles[0].headers.map(\.id) == ["u1", "u2"])
    }

    @Test("Mixed People and Updates thread keeps People sibling out of Updates bundles")
    func mixedThreadKeepsPeopleOutOfUpdatesBundles() {
        let bulkNotice = MessageHeader(
            id: "u1",
            threadID: "mixed-thread",
            folderID: "inbox",
            from: Correspondent(name: "Alex", email: "alex@example.org"),
            to: [],
            subject: "Monthly release digest",
            snippet: "Changes this month",
            date: Date().addingTimeInterval(-3600),
            isRead: false,
            isFlagged: false,
            hasAttachments: false
        )
        let personalFollowUp = MessageHeader(
            id: "p1",
            threadID: "mixed-thread",
            folderID: "inbox",
            from: Correspondent(name: "Alex", email: "alex@example.org"),
            to: [],
            subject: "Re: Monthly release digest",
            snippet: "Can we chat at 3pm?",
            date: Date().addingTimeInterval(-60),
            isRead: false,
            isFlagged: false,
            hasAttachments: false
        )
        let allHeaders = [personalFollowUp, bulkNotice]
        let updatesOnly = [bulkNotice]
        let navHeaders = MessageListNavigationHeaders.headers(from: updatesOnly, threadContext: allHeaders)
        // Reader context retains the People reply, but filteredUngroupedHeaders must not.
        #expect(navHeaders.map(\.id).contains("p1"))

        let snapshot = MessageListPresentationSnapshot(
            headers: updatesOnly,
            pinnedMessageIDs: [],
            groupByDate: false,
            collapsedDateSectionIDs: [],
            sourceHeaders: allHeaders,
            filteredUngroupedHeaders: updatesOnly,
            navigationHeaders: navHeaders,
            groupsThreads: true
        )
        let bundles = UpdatesSenderBundler.bundle(snapshot.filteredUngroupedHeaders, sourceID: Self.source)
        #expect(bundles.count == 1)
        #expect(bundles[0].headers.map(\.id) == ["u1"])
    }

    @Test("Updates selectableHeaders excludes collapsed multi-message bundles and includes expanded rows")
    func updatesSelectableHeadersMatchesRenderedBundleRows() {
        let m1 = MessageHeader(
            id: "u1",
            threadID: "shared-thread",
            folderID: "inbox",
            from: Correspondent(name: "Linear", email: "notifications@linear.app"),
            to: [],
            subject: "Issue #1",
            snippet: "Update 1",
            date: Date().addingTimeInterval(-60),
            isRead: false,
            isFlagged: false,
            hasAttachments: false
        )
        let m2 = MessageHeader(
            id: "u2",
            threadID: "shared-thread",
            folderID: "inbox",
            from: Correspondent(name: "Linear", email: "notifications@linear.app"),
            to: [],
            subject: "Re: Issue #1",
            snippet: "Update 2",
            date: Date().addingTimeInterval(-120),
            isRead: false,
            isFlagged: false,
            hasAttachments: false
        )
        let single = MessageHeader(
            id: "u3",
            threadID: "solo-thread",
            folderID: "inbox",
            from: Correspondent(name: "GitHub", email: "notifications@github.com"),
            to: [],
            subject: "Release",
            snippet: "v2",
            date: Date().addingTimeInterval(-180),
            isRead: false,
            isFlagged: false,
            hasAttachments: false
        )
        let headers = [m1, m2, single]

        // Collapsed multi-message bundle hides u1 & u2 from selectable rows; single u3 stays selectable.
        let collapsed = UpdatesSenderBundler.selectableHeaders(
            from: headers,
            sourceID: Self.source,
            expandedBundleIDs: []
        )
        #expect(collapsed.map(\.id) == ["u3"])

        // Expanding Linear's bundle exposes both u1 and u2 in exact rendered order (newest first, no duplicates).
        let expanded = UpdatesSenderBundler.selectableHeaders(
            from: headers,
            sourceID: Self.source,
            expandedBundleIDs: ["notifications@linear.app"]
        )
        #expect(expanded.map(\.id) == ["u1", "u2", "u3"])
    }

    @MainActor
    @Test("Updates keyboard arrow and paging navigation clear stale reader expansion while keeping bulk selection")
    func updatesKeyboardSelectionClearsReaderExpansionPreference() {
        let newer = MessageHeader(
            id: "u1",
            threadID: "shared-thread",
            folderID: "inbox",
            from: Correspondent(name: "Linear", email: "notifications@linear.app"),
            to: [],
            subject: "Re: Issue #1",
            snippet: "Latest update",
            date: Date().addingTimeInterval(-60),
            isRead: false,
            isFlagged: false,
            hasAttachments: false
        )
        let older = MessageHeader(
            id: "u2",
            threadID: "shared-thread",
            folderID: "inbox",
            from: Correspondent(name: "Linear", email: "notifications@linear.app"),
            to: [],
            subject: "Issue #1",
            snippet: "Earlier update",
            date: Date().addingTimeInterval(-120),
            isRead: true,
            isFlagged: false,
            hasAttachments: false
        )
        let rows = [newer, older]
        let navigation = MailNavigationState()

        // Arrow path: explicit older-reply expansion is cleared when moving Up to the newer message.
        navigation.selectMessage(older, from: rows, expandsSelectedMessage: true)
        navigation.bulkSelection = [older.id]
        #expect(navigation.readerExpansionSelectionID == older.id)

        UpdatesSenderBundler.applyKeyboardSelection(delta: -1, rows: rows, navigation: navigation)
        #expect(navigation.selectedMessageID == newer.id)
        #expect(navigation.readerExpansionSelectionID == nil)
        #expect(navigation.bulkSelection == Set([older.id]))

        // Paging / Home path: explicit older-reply expansion is also cleared on moveToStart/pageUp.
        navigation.selectMessage(older, from: rows, expandsSelectedMessage: true)
        navigation.bulkSelection = [newer.id]
        #expect(navigation.readerExpansionSelectionID == older.id)

        UpdatesSenderBundler.applyKeyboardSelection(command: .moveToStart, rows: rows, navigation: navigation)
        #expect(navigation.selectedMessageID == newer.id)
        #expect(navigation.readerExpansionSelectionID == nil)
        #expect(navigation.bulkSelection == Set([newer.id]))
    }

    @Test("People, Updates, and Subscriptions strings have Norwegian localizations")
    func norwegianCopy() throws {
        let catalog = try LocalizationCatalogTestSupport.loadCatalogStrings()
        let requiredKeys = [
            "Subscriptions",
            "Unsubscribe",
            "Archive All",
            "Move Sender to People",
            "Move Sender to Updates",
            "No subscriptions found",
            "%lld messages",
            "%lld new",
        ]
        for key in requiredKeys {
            let entry = try #require(catalog[key] as? [String: Any], "Missing catalog key \(key)")
            let localizations = try #require(entry["localizations"] as? [String: Any])
            let nb = try #require(localizations["nb"] as? [String: Any])
            let unitValue = (nb["stringUnit"] as? [String: Any])?["value"] as? String
            let hasVariations = (nb["variations"] as? [String: Any]) != nil
            #expect((unitValue?.isEmpty == false) || hasVariations, "Missing nb localization for \(key)")
        }
    }

    @Test("Updates bundles and selectable headers rank woken snoozes by effective wake date")
    func updatesBundlesRespectWakeDateOverrides() {
        let monday = Date(timeIntervalSince1970: 1_700_000_000)
        let thursday = monday.addingTimeInterval(3 * 86400)
        let friday = monday.addingTimeInterval(4 * 86400)

        let wokenMonday = MessageHeader(
            id: "news-monday",
            threadID: "t-mon",
            folderID: "inbox",
            from: Correspondent(name: "Monday Digest", email: "monday@news.example"),
            subject: "Monday edition",
            snippet: "Snoozed until Friday",
            date: monday
        )
        let newerThursday = MessageHeader(
            id: "news-thursday",
            threadID: "t-thu",
            folderID: "inbox",
            from: Correspondent(name: "Thursday Digest", email: "thursday@news.example"),
            subject: "Thursday edition",
            snippet: "Arrived Thursday",
            date: thursday
        )

        let overrides = ["news-monday": friday]
        let bundles = UpdatesSenderBundler.bundle(
            [wokenMonday, newerThursday],
            sourceID: Self.source,
            effectiveDateOverrides: overrides
        )
        #expect(bundles.map(\.senderEmail) == ["monday@news.example", "thursday@news.example"])

        let selectable = UpdatesSenderBundler.selectableHeaders(
            from: [wokenMonday, newerThursday],
            sourceID: Self.source,
            expandedBundleIDs: [],
            effectiveDateOverrides: overrides
        )
        #expect(selectable.map(\.id) == ["news-monday", "news-thursday"])
    }

    @Test("Batch override snapshot matches per-message classification and powers PeopleUpdatesCounts")
    func batchOverrideSnapshotMatchesSingleClassification() {
        let (store, cleanup) = Self.isolatedOverrideStore()
        defer { cleanup() }

        store.set(.people, forSenderEmail: "alerts@linear.app")
        store.set(.updates, forSenderEmail: "maya@example.com")

        let headers = [
            Self.header(id: "h1", fromName: "Linear", fromEmail: "alerts@linear.app", subject: "Issue updated"),
            Self.header(id: "h2", fromName: "Maya", fromEmail: "maya@example.com", subject: "Lunch?"),
            Self.header(id: "h3", fromName: "Sam", fromEmail: "sam@example.com", subject: "Slides"),
        ]

        let snapshot = store.overridesSnapshot()
        for header in headers {
            let single = PeopleUpdatesClassifier.classify(header: header, senderOverrideStore: store)
            let batched = PeopleUpdatesClassifier.classify(header: header, overridesSnapshot: snapshot)
            #expect(batched == single)
        }

        let counts = PeopleUpdatesCounts.compute(headers: headers, senderOverrideStore: store)
        #expect(counts == PeopleUpdatesCounts(peopleCount: 2, updatesCount: 1, allCount: 3))
    }

    @Test("Unified reader reconciliation and rendering share a projection per key and source buffer")
    func unifiedNavigationItemsCacheReusesCachedProjection() {
        let cache = UnifiedInboxPresentationSnapshotCache()
        let sourceA = MailSourceID(accountID: "acct-a", mailboxID: "box-a")
        let sourceB = MailSourceID(accountID: "acct-b", mailboxID: "box-b")
        let inbox = Folder(id: "inbox", name: "Inbox", role: .inbox)
        let items = [
            UnifiedInboxItem(
                sourceID: sourceA,
                folder: inbox,
                header: Self.header(id: "a-1", fromEmail: "a@example.test"),
                sourceTitle: "Work",
                sourceSubtitle: "a@example.test",
                archiveFolder: nil
            ),
            UnifiedInboxItem(
                sourceID: sourceB,
                folder: inbox,
                header: Self.header(id: "b-1", fromEmail: "b@example.test"),
                sourceTitle: "Personal",
                sourceSubtitle: "b@example.test",
                archiveFolder: nil
            ),
        ]
        let key = UnifiedInboxPresentationSnapshotCache.Key(
            pinnedMessageIDsRaw: "",
            groupByDate: true,
            collapsedDateSectionIDs: [],
            groupByThread: true,
            activeInboxCategory: .all,
            inboxClassificationModeRaw: "",
            workflowVisibilityMode: .active,
            workflowState: .defaults,
            mailboxFilter: .none,
            savedSearchText: "",
            savedSearchQuery: nil,
            mailboxSortOrder: .newestFirst,
            snoozeWakePromotionEligible: false,
            temporalInvalidationKey: MailboxListTemporalInvalidationKey(
                expiredSnoozeCount: 0,
                lastWeekIncludedCount: 0
            ),
            calendarDay: Self.now,
            calendarIdentifier: .gregorian,
            calendarTimeZoneIdentifier: "UTC",
            localeIdentifier: "en_US_POSIX"
        )

        var builds = 0
        func snapshot(_ key: UnifiedInboxPresentationSnapshotCache.Key, _ source: [UnifiedInboxItem])
            -> UnifiedInboxPresentationSnapshot {
            cache.snapshot(for: key, items: source) {
                builds += 1
                return UnifiedInboxPresentationSnapshot(
                    visibleItems: source, pinnedMessageIDs: [], groupByDate: key.groupByDate,
                    collapsedDateSectionIDs: [], referenceDate: Self.now, sourceItems: source
                )
            }
        }

        let headersA = snapshot(key, items).navigationHeaders(for: sourceA)
        let rendered = snapshot(key, items)
        #expect(rendered.visibleItems.count == 2)
        #expect(headersA.map(\.id) == ["a-1"])
        #expect(headersA.sharesRetainedBuffer(with: rendered.navigationHeaders(for: sourceA)))
        #expect(rendered.navigationHeaders(for: sourceB).map(\.id) == ["b-1"])
        #expect(builds == 1)

        let nextPage = Array(items.dropFirst())
        #expect(snapshot(key, nextPage).navigationHeaders(for: sourceA).isEmpty)
        #expect(snapshot(key, nextPage).visibleItems.count == 1)
        #expect(builds == 2)

        var differentKey = key
        differentKey.inboxCategoryOverrideRevision += 1
        _ = snapshot(differentKey, nextPage).navigationHeaders(for: sourceB)
        #expect(builds == 3)
    }
}
