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
import BrevCalendar
import BrevDesign
@testable import BrevMail
import BrevThemes
import Foundation
import SnapshotTesting
import SwiftUI
import Testing

/// The leading column and the overview of the Mac's Calendar, Contacts and Tasks windows.
@Suite("Mac organizer snapshots", .serialized)
@MainActor
struct MacOrganizerSnapshotTests {
    @Test("the sidebar lists every calendar by account, and hiding one also hides its events")
    func calendars() async throws {
        let fixture = OrganizerFixture()
        let model = await fixture.calendarModel()
        #expect(model.sidebarSections.map(\.title) == ["Fastmail", "Google"])
        #expect(model.sidebarSections.last?.items.map(\.collection.displayName) == ["Family", "Holidays", "Work"])
        snapshot("calendars", size: CGSize(width: 220, height: 260)) {
            PIMSourceSidebar(title: "Calendars", sections: model.sidebarSections, mode: .visibility { _, _ in })
        }

        let work = try #require(model.sidebarSections.last?.items.last?.collection)
        let shown = model.visibleOccurrences.count
        model.selectedOccurrenceID = model.visibleOccurrences.first { $0.event.collectionID == work.id }?.id
        await model.setVisible(false, collection: work)
        #expect(model.visibleOccurrences.count < shown)
        #expect(!model.visibleOccurrences.contains { $0.event.collectionID == work.id })
        // The details of an event that no longer shows would be a dead end.
        #expect(model.selectedOccurrenceID == nil)
        // The choice is saved, and the calendar is still listed so it can come back.
        await model.load()
        #expect(model.sidebarSections.last?.items.last?.collection.isVisible == false)
        await model.setVisible(true, collection: work)
        #expect(model.visibleOccurrences.count == shown)
    }

    @Test("groups and lists show how much is in them, and a hidden one can't stay chosen")
    func groupsAndLists() async throws {
        let fixture = OrganizerFixture()
        let contacts = await fixture.contactsModel()
        #expect(contacts.sidebarSections.flatMap(\.items).compactMap(\.count) == [2, 3])
        contacts.selectedCollectionID = "friends"
        #expect(contacts.visibleContacts.count == 2)
        snapshot("groups", size: CGSize(width: 220, height: 200)) {
            PIMSourceSidebar(title: "Groups", sections: contacts.sidebarSections, mode: .filter(
                .constant("friends"), all: .init(title: "All contacts", symbol: "person.crop.circle", count: 6)
            ))
        }

        let tasks = await OrganizerFixture().tasksModel()
        // Completed tasks are not counted.
        #expect(tasks.sidebarSections.flatMap(\.items).compactMap(\.count) == [1, 3])
        snapshot("lists", size: CGSize(width: 220, height: 200)) {
            PIMSourceSidebar(title: "Lists", sections: tasks.sidebarSections, mode: .filter(
                .constant(nil), all: .init(title: "All tasks", symbol: "checklist", count: tasks.openTasks.count)
            ))
        }

        try await fixture.hide("friends", sourceID: "google-contacts")
        await contacts.load()
        #expect(contacts.selectedCollectionID == nil)
        #expect(contacts.sidebarSections.first?.items.map(\.id) == ["team"])
    }

    @Test("birthdays are found across the new year and on February 29")
    func birthdays() throws {
        func contact(_ name: String, _ month: Int, _ day: Int, label: String? = "birthday") -> PIMContact {
            var contact = OrganizerFixture.contact(name)
            contact.dates = [PIMContactDate(label: label, month: month, day: day)]
            return contact
        }
        func names(_ contacts: [PIMContact], _ year: Int, _ month: Int, _ day: Int) throws -> [String] {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = .gmt
            let now = try #require(calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 18)))
            return ContactPresentation.upcomingBirthdays(in: contacts, now: now, timeZone: .gmt).map(\.contact.displayName)
        }
        let people = [
            contact("January", 1, 9), contact("Today", 12, 27), contact("Far", 6, 1),
            contact("Wedding", 12, 28, label: "anniversary"), contact("Leap", 2, 29),
        ]
        #expect(try names(people, 2026, 12, 27) == ["Today", "January"])
        #expect(try names(people, 2027, 2, 20) == ["Leap"])
        #expect(try names(people, 2028, 2, 29) == ["Leap"])
        // In a leap year the day has passed on March 1.
        #expect(try names(people, 2028, 3, 1).isEmpty)
        #expect(try names(people, 2027, 3, 1) == ["Leap"])
    }

    @Test("the detail pane gives an overview until something is selected")
    func overviews() async throws {
        let fixture = OrganizerFixture()
        let calendar = OrganizerFixture.calendar
        let events = await fixture.calendarModel()
        snapshot("calendar-overview", size: CGSize(width: 420, height: 460)) {
            CalendarDayOverview(
                day: events.selectedDay,
                events: events.events(onDay: events.selectedDay),
                upcoming: Array(events.visibleOccurrences.filter { $0.event.id.hasPrefix("later") }),
                collectionFor: { events.collection(for: $0) },
                now: OrganizerFixture.now,
                onNewEvent: {},
                onSelect: { _ in }
            )
        }
        let tasks = await OrganizerFixture().tasksModel()
        let counts = TasksOverview.Counts(tasks: tasks.visibleTasks, now: OrganizerFixture.now, calendar: calendar)
        let byDue: [Int] = [counts.overdue, counts.today, counts.upcoming, counts.undated]
        #expect(byDue == [1, 1, 1, 1])
        snapshot("tasks-overview", size: CGSize(width: 420, height: 280)) {
            TasksOverview(title: "All tasks", counts: counts, onNewTask: {})
        }
        let contacts = await OrganizerFixture().contactsModel()
        snapshot("contacts-overview", size: CGSize(width: 420, height: 320)) {
            ContactsOverview(
                title: "All contacts", count: contacts.visibleContacts.count,
                birthdays: ContactPresentation.upcomingBirthdays(
                    in: contacts.visibleContacts, now: OrganizerFixture.now, timeZone: .gmt
                ),
                now: OrganizerFixture.now,
                onNewContact: {},
                onSelect: { _ in }
            )
        }
    }

    @Test("the sidebar follows the window's width, and that is not saved as a choice")
    func sidebarFollowsWidth() async throws {
        let name = "MacOrganizerSnapshotTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let model = await OrganizerFixture().contactsModel()
        let host = NSHostingController(rootView: ContactsRootView(model: model)
            .brevTheme(.brevMonoLight)
            .brevPreferenceStore(defaults))
        let window = NSWindow(contentViewController: host)
        window.isReleasedWhenClosed = false
        window.setFrameOrigin(NSPoint(x: -4000, y: 0))
        window.orderBack(nil)
        defer { window.close() }
        func find(in view: NSView) -> NSSplitView? {
            (view as? NSSplitView) ?? view.subviews.lazy.compactMap(find).first
        }

        for width in [760, 1000, 760, 1000] as [CGFloat] {
            window.setContentSize(NSSize(width: width, height: 560))
            // Long enough for the columns to move and for the split view's own reports.
            for _ in 0 ..< 8 {
                try await Task.sleep(for: .milliseconds(100))
                window.layoutIfNeeded()
            }
            let columns = try #require(find(in: host.view)?.delegate as? NSSplitViewController)
            #expect(columns.splitViewItems.first?.isCollapsed == (width < 900))
            #expect(!defaults.bool(forKey: "organizerSidebarHidden"))
        }
    }

    @Test("Back and Escape return from an event to the week, and Escape clears a search first")
    func backFromEvent() async throws {
        let model = await OrganizerFixture().calendarModel()
        let event = try #require(model.visibleOccurrences.first { $0.event.id == "e2" }?.id)
        let window = organizerWindow(CalendarRootView(model: model))
        defer { window.close() }

        model.selectedOccurrenceID = event
        #expect(try await back(in: window).press())
        #expect(model.selectedOccurrenceID == nil)

        model.selectedOccurrenceID = event
        model.searchText = "review"
        try await settle(window)
        try pressEscape(in: window)
        #expect(model.selectedOccurrenceID == event)

        model.searchText = ""
        try await settle(window)
        try pressEscape(in: window)
        #expect(model.selectedOccurrenceID == nil)
    }

    @Test("Back also leaves a contact and a task")
    func backFromContactAndTask() async throws {
        let contacts = await OrganizerFixture().contactsModel()
        contacts.selectedContactID = "Ada Lovelace"
        let people = organizerWindow(ContactsRootView(model: contacts))
        defer { people.close() }
        #expect(try await back(in: people).press())
        #expect(contacts.selectedContactID == nil)

        let tasks = await OrganizerFixture().tasksModel()
        tasks.selectedTaskID = tasks.visibleTasks.first?.id
        let list = organizerWindow(TasksRootView(model: tasks))
        defer { list.close() }
        #expect(try await back(in: list).press())
        #expect(tasks.selectedTaskID == nil)
    }

    private func organizerWindow(_ view: some View) -> NSWindow {
        let window = NSWindow(contentViewController: NSHostingController(rootView: view.brevTheme(.brevMonoLight)))
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 1300, height: 800))
        window.setFrameOrigin(NSPoint(x: -4000, y: 0))
        window.orderBack(nil)
        return window
    }

    /// Long enough for the columns and the pane to follow the model.
    private func settle(_ window: NSWindow) async throws {
        for _ in 0 ..< 6 {
            try await Task.sleep(for: .milliseconds(100))
            window.layoutIfNeeded()
        }
    }

    private func pressEscape(in window: NSWindow) throws {
        let event = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: "\u{1b}", charactersIgnoringModifiers: "\u{1b}",
            isARepeat: false, keyCode: 53
        ))
        _ = window.performKeyEquivalent(with: event)
    }

    private func back(in window: NSWindow) async throws -> MailHostedControl {
        try await MailHostedControl.element(
            in: window, containing: String(localized: "Back", bundle: .module), role: .button
        )
    }

    private func snapshot(
        _ name: String,
        size: CGSize,
        testName: String = #function,
        @ViewBuilder _ content: () -> some View
    ) {
        for theme in [BrevTheme.brevMonoLight, .brevMonoDark] {
            let view = content()
                .frame(width: size.width, height: size.height)
                .background(theme.bgPrimary.color)
                .brevTheme(theme)
                .environment(\.colorScheme, theme.mode.colorScheme)
                .environment(\.calendar, OrganizerFixture.calendar)
                .environment(\.locale, Locale(identifier: "en_US"))
            assertSnapshot(
                of: organizerImage(of: NSHostingController(rootView: view), size: size),
                as: .image(precision: 0.99, perceptualPrecision: 0.98),
                named: "\(name)-\(theme.mode == .dark ? "dark" : "light")",
                record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil,
                testName: testName
            )
        }
    }
}

/// Two accounts with calendars, and one with contacts and tasks, in memory.
@MainActor
final class OrganizerFixture {
    /// A Thursday morning.
    static let now = Date(timeIntervalSince1970: 1_779_957_000)
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        calendar.locale = Locale(identifier: "en_US")
        return calendar
    }()

    private let stores = OrganizerStores()
    private lazy var coordinator = PIMSourceCoordinator(
        store: stores, credentials: InMemoryCalDAVCredentialStore(), localData: stores, now: { Self.now }
    )
    private lazy var collections = PIMCollectionService(
        coordinator: coordinator, store: stores, credentials: InMemoryCalDAVCredentialStore(), now: { Self.now }
    )

    func hide(_ id: String, sourceID: String) async throws {
        try await collections.setVisible(false, collectionID: id, sourceID: sourceID)
    }

    func calendarModel() async -> CalendarBrowsingModel {
        await stores.save(Self.source("google", "Google", .calendar, .google))
        await stores.save(Self.source("dav", "Fastmail", .calendar, .calDAV))
        await stores.saveCollections([
            Self.collection("work", "google", .calendar, "Work", "#4A7FB5"),
            Self.collection("family", "google", .calendar, "Family", "#36B392"),
            Self.collection("holidays", "google", .calendar, "Holidays", "#E0A030", isVisible: false, isReadOnly: true),
        ], for: "google")
        await stores.saveCollections([Self.collection("club", "dav", .calendar, "Sailing club", nil)], for: "dav")
        await stores.setEvents([
            Self.event("e1", "google", "work", "Standup", hour: 9, minutes: 30),
            Self.event("e2", "google", "work", "Design review", hour: 11, minutes: 60, location: "Oslo office"),
            Self.event("e3", "google", "family", "Dentist with Mia", hour: 15, minutes: 45),
            Self.event("later1", "dav", "club", "Spring launch", hour: 24 + 17, minutes: 120, location: "Harbour"),
            Self.event("later2", "google", "work", "Planning", hour: 4 * 24 + 10, minutes: 60),
            Self.event("h1", "google", "holidays", "Whit Monday", hour: 4 * 24, minutes: 1440),
        ])
        let model = CalendarBrowsingModel(
            coordinator: coordinator,
            collectionService: collections,
            eventSyncService: PIMEventSyncService(
                coordinator: coordinator, collectionStore: stores, eventStore: stores, cursorStore: stores,
                credentials: InMemoryCalDAVCredentialStore(), now: { Self.now }
            ),
            now: { Self.now },
            calendar: Self.calendar
        )
        await model.load()
        return model
    }

    func contactsModel() async -> ContactsBrowsingModel {
        await stores.save(Self.source("google-contacts", "Google", .contacts, .google))
        await stores.saveCollections([
            Self.collection("friends", "google-contacts", .contacts, "Friends", nil),
            Self.collection("team", "google-contacts", .contacts, "Team", nil),
        ], for: "google-contacts")
        var people = ["Ada Lovelace", "Alan Turing", "Bo Nilsen", "Carol Shaw", "Edsger Dijkstra", "Åse Berg"].map(Self.contact)
        people[0].groupKeys = ["friends", "team"]
        people[1].groupKeys = ["team"]
        people[2].groupKeys = ["friends"]
        people[3].groupKeys = ["team"]
        people[1].organization = "National Physical Laboratory"
        people[2].dates = [PIMContactDate(label: "birthday", month: 5, day: 29)]
        people[3].dates = [PIMContactDate(label: "birthday", year: 1955, month: 6, day: 12)]
        await stores.setContacts(people)
        let model = ContactsBrowsingModel(
            coordinator: coordinator,
            collectionService: collections,
            contactSyncService: PIMContactSyncService(
                coordinator: coordinator, collectionStore: stores, contactStore: stores, cursorStore: stores,
                credentials: InMemoryCalDAVCredentialStore(), now: { Self.now }
            ),
            now: { Self.now }
        )
        await model.load()
        return model
    }

    func tasksModel() async -> TasksBrowsingModel {
        await stores.save(Self.source("google-tasks", "Google", .tasks, .google))
        await stores.saveCollections([
            Self.collection("shopping", "google-tasks", .tasks, "Shopping", "#E0A030"),
            Self.collection("todo", "google-tasks", .tasks, "To do", "#4A7FB5"),
        ], for: "google-tasks")
        await stores.setTasks([
            Self.task("Send the budget", "todo", dueInDays: -2),
            Self.task("Call the plumber", "todo", dueInDays: 0),
            Self.task("Book the cabin", "todo", dueInDays: 9),
            Self.task("Batteries", "shopping", dueInDays: nil),
            Self.task("Renew passport", "todo", dueInDays: -5, isDone: true),
        ])
        let model = TasksBrowsingModel(
            coordinator: coordinator,
            collectionService: collections,
            taskSyncService: PIMTaskSyncService(
                coordinator: coordinator, collectionStore: stores, taskStore: stores, cursorStore: stores,
                credentials: InMemoryCalDAVCredentialStore(), now: { Self.now }
            ),
            now: { Self.now }
        )
        await model.load()
        return model
    }

    static func contact(_ name: String) -> PIMContact {
        let parts = name.split(separator: " ").map(String.init)
        return PIMContact(
            id: name, sourceID: "google-contacts", collectionID: nil, providerItemKey: name, displayName: name,
            givenName: parts.first, familyName: parts.count > 1 ? parts.last : nil,
            emails: [PIMContactField(label: "work", value: "\(parts[0].lowercased())@example.org")], syncedAt: now
        )
    }

    private static func source(
        _ id: String, _ name: String, _ kind: PIMSourceKind, _ provider: PIMSourceProvider
    ) -> PIMSource {
        PIMSource(
            id: id, kind: kind, provider: provider, displayName: name, syncEnabled: true, status: .ready,
            createdAt: now, updatedAt: now
        )
    }

    private static func collection(
        _ id: String, _ sourceID: String, _ kind: PIMSourceKind, _ name: String, _ color: String?,
        isVisible: Bool = true, isReadOnly: Bool = false
    ) -> PIMCollection {
        PIMCollection(
            id: id, sourceID: sourceID, kind: kind, displayName: name, colorHex: color, isReadOnly: isReadOnly,
            providerKey: id, isVisible: isVisible, updatedAt: now
        )
    }

    private static func event(
        _ id: String, _ sourceID: String, _ collectionID: String, _ title: String, hour: Int, minutes: Int,
        location: String? = nil
    ) -> PIMEvent {
        let start = calendar.startOfDay(for: now).addingTimeInterval(TimeInterval(hour * 3600))
        return PIMEvent(
            id: id, sourceID: sourceID, collectionID: collectionID, providerItemKey: id, summary: title,
            location: location, start: start, end: start.addingTimeInterval(TimeInterval(minutes * 60)), syncedAt: now
        )
    }

    private static func task(_ title: String, _ list: String, dueInDays: Int?, isDone: Bool = false) -> PIMTask {
        PIMTask(
            id: title, sourceID: "google-tasks", collectionID: list, providerItemKey: title, title: title,
            due: dueInDays.map { calendar.startOfDay(for: now).addingTimeInterval(TimeInterval($0 * 86400)) },
            dueIsDateOnly: dueInDays != nil, status: isDone ? .completed : .needsAction, syncedAt: now
        )
    }
}

/// Every store the organizers read, in one place.
private actor OrganizerStores: PIMSourceStore, PIMSourceLocalDataStore, PIMCollectionStore, PIMEventStore,
    PIMContactStore, PIMTaskStore, PIMSyncCursorStore, PIMContactSyncCursorStore {
    private var sources: [PIMSource] = []
    private var collections: [PIMSource.ID: [PIMCollection]] = [:]
    private var events: [PIMEvent] = []
    private var contacts: [PIMContact] = []
    private var tasks: [PIMTask] = []

    func setEvents(_ value: [PIMEvent]) { events = value }
    func setContacts(_ value: [PIMContact]) { contacts = value }
    func setTasks(_ value: [PIMTask]) { tasks = value }

    func allSources() -> [PIMSource] { sources }
    func save(_ source: PIMSource) {
        sources.removeAll { $0.id == source.id }
        sources.append(source)
    }

    func deleteSource(id: PIMSource.ID) { sources.removeAll { $0.id == id } }

    func deleteSyncAndDraftData(for _: PIMSource.ID) {}
    func deleteCachedContent(for _: PIMSource.ID) {}
    func markCacheDisconnected(for _: PIMSource.ID) {}

    func collections(for sourceID: PIMSource.ID) -> [PIMCollection] { collections[sourceID] ?? [] }
    func saveCollections(_ value: [PIMCollection], for sourceID: PIMSource.ID) { collections[sourceID] = value }
    func deleteCollections(for sourceID: PIMSource.ID) { collections[sourceID] = nil }

    func events(for sourceID: PIMSource.ID) -> [PIMEvent] { events.filter { $0.sourceID == sourceID } }
    func events(for sourceID: PIMSource.ID, collectionID: PIMCollection.ID) -> [PIMEvent] {
        events.filter { $0.sourceID == sourceID && $0.collectionID == collectionID }
    }

    func saveEvents(_: [PIMEvent], for _: PIMSource.ID, collectionID _: PIMCollection.ID) {}
    func deleteEvents(for _: PIMSource.ID, collectionID _: PIMCollection.ID) {}

    func contacts(for sourceID: PIMSource.ID) -> [PIMContact] { contacts.filter { $0.sourceID == sourceID } }
    func saveContacts(_: [PIMContact], for _: PIMSource.ID) {}
    func deleteContacts(for _: PIMSource.ID) {}

    func tasks(for sourceID: PIMSource.ID) -> [PIMTask] { tasks.filter { $0.sourceID == sourceID } }
    func tasks(for sourceID: PIMSource.ID, collectionID: PIMCollection.ID) -> [PIMTask] {
        tasks.filter { $0.sourceID == sourceID && $0.collectionID == collectionID }
    }

    func saveTasks(_: [PIMTask], for _: PIMSource.ID, collectionID _: PIMCollection.ID) {}
    func deleteTasks(for _: PIMSource.ID, collectionID _: PIMCollection.ID) {}

    func cursor(for _: PIMSource.ID, collectionID _: PIMCollection.ID) -> PIMSyncCursor? { nil }
    func saveCursor(_: PIMSyncCursor, for _: PIMSource.ID) {}
    func deleteCursor(for _: PIMSource.ID, collectionID _: PIMCollection.ID) {}

    func cursor(for _: PIMSource.ID, scope _: String) -> PIMContactSyncCursor? { nil }
    func saveCursor(_: PIMContactSyncCursor, for _: PIMSource.ID) {}
    func deleteCursor(for _: PIMSource.ID, scope _: String) {}
}
#endif
