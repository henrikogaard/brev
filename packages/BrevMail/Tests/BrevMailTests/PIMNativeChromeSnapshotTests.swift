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

#if canImport(UIKit)
import BrevBackend
import BrevCalendar
import BrevDesign
@testable import BrevMail
import BrevSettings
import BrevThemes
import SnapshotTesting
import SwiftUI
import Testing
import UIKit

/// iPhone snapshots for the native PIM chrome (audit findings P1, P3, P4):
/// the month grid with event dots, the day grid, the task editor form sheet,
/// task rows and the "no sources" empty state, in light, dark and AX3.
@Suite("PIM native chrome snapshots")
@MainActor
struct PIMNativeChromeSnapshotTests {
    // MARK: - Fixtures

    private static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = Locale(identifier: "en_US")
        calendar.firstWeekday = 2
        return calendar
    }

    /// 2026-10-10 (a Saturday), the "today" of every fixture.
    private static let today = calendar.date(from: DateComponents(year: 2026, month: 10, day: 10, hour: 12))!

    private static func date(day: Int, hour: Int, minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 10, day: day, hour: hour, minute: minute))!
    }

    private static func event(
        _ id: String,
        _ summary: String,
        day: Int,
        hour: Int,
        minutes: Int = 60,
        location: String? = nil
    ) -> PIMEvent {
        let start = date(day: day, hour: hour)
        return PIMEvent(
            id: id,
            sourceID: "s1",
            collectionID: "c1",
            providerItemKey: id,
            summary: summary,
            location: location,
            start: start,
            end: start.addingTimeInterval(TimeInterval(minutes * 60)),
            syncedAt: today
        )
    }

    private static let events: [PIMEvent] = [
        event("e1", "Team sync", day: 10, hour: 14),
        event("e2", "Standup", day: 14, hour: 9, minutes: 30),
        event("e3", "Berth schema design review", day: 14, hour: 10, minutes: 90, location: "Harbour office"),
        event("e4", "Lunch with Alex", day: 14, hour: 12, location: "Cafe Fjord"),
        event("e5", "Dentist", day: 14, hour: 15),
        event("e6", "Sprint retro", day: 14, hour: 16, minutes: 60),
        event("e7", "Planning", day: 12, hour: 9),
        event("e8", "Workshop", day: 20, hour: 9, minutes: 180)
    ]

    private static let collection = PIMCollection(
        id: "c1",
        sourceID: "s1",
        kind: .calendar,
        displayName: "Work",
        colorHex: "#4A7FB5",
        isReadOnly: false,
        isPrimary: true,
        supportsSyncToken: true,
        providerKey: "c1",
        providerVersion: nil,
        isVisible: true,
        updatedAt: today
    )

    /// Raw (non-projected) occurrence rows — the grid API takes
    /// `PIMEventOccurrence` (ADR-0089).
    private static func occurrence(
        _ event: PIMEvent
    ) -> PIMEventOccurrence {
        PIMEventOccurrence(
            id: event.id,
            event: event,
            originalStart: event.start,
            start: event.start,
            end: event.end,
            occurrenceIndex: nil
        )
    }

    private static func eventsOn(_ day: Date) -> [PIMEventOccurrence] {
        events.filter { event in
            guard let start = event.start else { return false }
            return calendar.isDate(start, inSameDayAs: day)
        }
        .map(occurrence)
    }

    private static func task(
        _ id: String,
        _ title: String,
        due: Date? = nil,
        notes: String? = nil,
        status: PIMTaskStatus = .needsAction
    ) -> PIMTask {
        PIMTask(
            id: id,
            sourceID: "s1",
            collectionID: "c1",
            providerItemKey: id,
            title: title,
            notes: notes,
            due: due,
            status: status,
            syncedAt: today
        )
    }

    // MARK: - Snapshot plumbing

    enum Variant: String, CaseIterable {
        case light
        case dark
        case ax3

        var traits: UITraitCollection {
            switch self {
            case .light:
                UITraitCollection(traitsFrom: [.init(displayScale: 2), .init(userInterfaceStyle: .light)])
            case .dark:
                UITraitCollection(traitsFrom: [.init(displayScale: 2), .init(userInterfaceStyle: .dark)])
            case .ax3:
                UITraitCollection(traitsFrom: [
                    .init(displayScale: 2),
                    .init(userInterfaceStyle: .light),
                    .init(preferredContentSizeCategory: .accessibilityExtraLarge)
                ])
            }
        }

        var theme: BrevTheme {
            self == .dark ? .graphite : .paper
        }
    }

    private static func snapshot(
        _ view: some View,
        variant: Variant,
        named name: String,
        testName: String = #function,
        line: UInt = #line
    ) {
        let host = UIHostingController(
            rootView: view
                .brevTheme(variant.theme)
                .environment(\.locale, Locale(identifier: "en_US"))
                .environment(\.calendar, calendar)
                .background(variant.theme.bgPrimary.color.ignoresSafeArea())
        )
        assertSnapshot(
            of: host,
            as: .image(on: .iPhone13Pro, traits: variant.traits),
            named: "\(name)-\(variant.rawValue)",
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil,
            testName: testName,
            line: line
        )
    }

    @Test("Agenda aligns times and stacks at accessibility sizes", arguments: Variant.allCases)
    func agenda(variant: Variant) throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        if variant == .dark {
            defaults.set(CalendarClockFormat.twentyFourHour.rawValue, forKey: CalendarClockFormat.key)
        }
        let day = Self.date(day: 14, hour: 12)
        Self.snapshot(
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    CalendarAgendaHeader(day: day, now: day)
                    ForEach(Self.eventsOn(day)) { occurrence in
                        CalendarEventRowView(occurrence: occurrence, collection: Self.collection)
                    }
                }
                .padding(BrevSpacing.md)
            }
            .environment(\.dynamicTypeSize, variant == .ax3 ? .accessibility3 : .large)
            .modifier(CalendarClockModifier())
            .defaultAppStorage(defaults),
            variant: variant,
            named: "agenda"
        )
    }

    @Test("Main navigation shows the active section and all four destinations", arguments: Variant.allCases)
    func workspace(variant: Variant) {
        Self.snapshot(
            VStack(spacing: BrevSpacing.lg) {
                BrevSectionSwitcher(selection: .constant(.calendar))
                    .frame(width: 320)
                BrevSectionSwitcher(selection: .constant(.mail))
                    .frame(width: 320)
            }
            .environment(\.dynamicTypeSize, variant == .ax3 ? .accessibility3 : .large),
            variant: variant, named: "switcher"
        )
    }

    @Test("New Message sits beside the dock, and rows fade out under both", arguments: Variant.allCases)
    func composeBesideDock(variant: Variant) {
        Self.snapshot(
            Self.dockedRows(placement: .bottom)
                .environment(\.dynamicTypeSize, variant == .ax3 ? .accessibility3 : .large),
            variant: variant, named: "compose-dock"
        )
    }

    @Test("An iPad centers the dock with New Message beside it, or keeps the sections in the left column",
          arguments: [false, true])
    func composeBesideWideDock(landscape: Bool) {
        let size = landscape ? CGSize(width: 1194, height: 420) : CGSize(width: 834, height: 420)
        let host = UIHostingController(
            rootView: Self.dockedRows(placement: landscape ? .column : .bottom)
                .brevTheme(.paper)
                .background(BrevTheme.paper.bgPrimary.color.ignoresSafeArea())
        )
        host.overrideUserInterfaceStyle = .light
        assertSnapshot(
            of: host, as: .image(size: size, traits: .init(displayScale: 2)),
            named: landscape ? "column" : "wide",
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }

    private static func dockedRows(placement: WorkspaceDockPlacement) -> some View {
        HStack(spacing: 0) {
            List(0 ..< 30, id: \.self) { row in
                Text(verbatim: "Mailbox \(row + 1)").listRowBackground(Color.clear)
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .workspaceColumnDock(visible: true)
            if placement == .column {
                Divider()
                Color.clear.frame(width: 850)
            }
        }
        .workspaceDock(
            selection: .constant(.mail), placement: placement,
            action: WorkspaceDockAction(title: "Compose", symbol: "square.and.pencil", isEnabled: true, perform: {})
        )
    }

    @Test("Mailbox and organizer toolbars keep one bottom edge for all four modes")
    func workspacePositions() {
        for section in BrevSection.switcher {
            let view = Group {
                switch section {
                case .mail:
                    let account = BrevAccount(id: "work", displayName: "Work", emailAddress: "work@example.org")
                    let source = MailSourceSection(
                        id: MailSourceID(accountID: account.id, mailboxID: "inbox"),
                        account: account,
                        mailbox: Mailbox(id: "inbox", email: account.emailAddress, displayName: "Work"),
                        folders: [Folder(id: "in", name: "Inbox", role: .inbox, unreadCount: 3)]
                    )
                    NavigationStack {
                        FolderSidebar(navigation: MailNavigationState(), folders: [], sourceSections: [source],
                                      onManageProfiles: {}, onOpenSettings: {})
                            .mailboxStatus("Up to date")
                            .navigationTitle("Mailboxes")
                            .navigationBarTitleDisplayMode(.inline)
                    }
                case .calendar: CalendarRootView(model: CalendarBrowsingModel(), onOpenSettings: { _ in })
                case .contacts: ContactsRootView(model: ContactsBrowsingModel(), onOpenSettings: { _ in })
                case .tasks: TasksRootView(model: TasksBrowsingModel(), onOpenSettings: { _ in })
                }
            }
            .workspaceDock(
                selection: .constant(section), placement: .bottom,
                action: section == .mail
                    ? WorkspaceDockAction(title: "Compose", symbol: "square.and.pencil", isEnabled: true, perform: {})
                    : nil
            )
            .brevTheme(.brevMonoLight)
            // Render each selection from the same phone viewport, including
            // the Mailboxes toolbar and the shared switcher.
            let host = UIHostingController(rootView: view)
            host.overrideUserInterfaceStyle = .light
            assertSnapshot(of: host, as: .image(on: .iPhone13Pro, traits: .init(displayScale: 2)),
                           named: "dock-\(section.symbol)",
                           record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil)
        }
    }

    // MARK: - Calendar grids (P3)

    @Test("the compact month grid shows event dots and a today marker", arguments: Variant.allCases)
    func monthGrid(variant: Variant) {
        let weeks = CalendarGridLayout.monthWeeks(containing: Self.today, calendar: Self.calendar)
        let view = CalendarMonthView(
            weeks: weeks,
            eventsFor: { Self.eventsOn($0) },
            collectionFor: { _ in Self.collection },
            selectedOccurrenceID: .constant(nil),
            selectedDay: Self.date(day: 14, hour: 0),
            now: Self.today
        )
        Self.snapshot(view, variant: variant, named: "month")
    }

    @Test("Week shows readable columns around the selected day", arguments: Variant.allCases)
    func weekGrid(variant: Variant) {
        let day = Self.date(day: 14, hour: 0)
        let view = CalendarWeekView(
            days: CalendarGridLayout.weekDays(containing: day, calendar: Self.calendar),
            allDayFor: { _ in [] },
            lanesFor: { CalendarGridLayout.timedLanes(Self.eventsOn($0), onDay: $0, calendar: Self.calendar) },
            collectionFor: { _ in Self.collection },
            selectedOccurrenceID: .constant(nil),
            selectedDay: day,
            now: Self.today
        )
        Self.snapshot(view, variant: variant, named: "week")
    }

    @Test("the day grid labels blocks and scales its hours", arguments: Variant.allCases)
    func dayGrid(variant: Variant) {
        let day = Self.date(day: 14, hour: 0)
        let view = CalendarDayView(
            day: day,
            allDayEvents: [],
            placements: CalendarGridLayout.timedLanes(Self.eventsOn(day), onDay: day, calendar: Self.calendar),
            collectionFor: { _ in Self.collection },
            selectedOccurrenceID: .constant(nil)
        )
        Self.snapshot(view, variant: variant, named: "day")
    }

    // MARK: - Tasks (P4)

    @Test("task rows expose a 44 pt toggle, overdue text and notes", arguments: Variant.allCases)
    func taskRows(variant: Variant) {
        let rows = VStack(spacing: 0) {
            TaskRowView(
                task: Self.task(
                    "t1",
                    "Send invoice to Harbour Logistics",
                    due: Self.date(day: 5, hour: 12),
                    notes: "Overdue since last week"
                ),
                onToggleCompleted: { _ in },
                now: Self.today
            )
            TaskRowView(
                task: Self.task("t2", "Renew passport", due: Self.date(day: 15, hour: 12)),
                onToggleCompleted: { _ in },
                now: Self.today
            )
            TaskRowView(
                task: Self.task("t3", "Buy milk", status: .completed),
                onToggleCompleted: { _ in },
                now: Self.today
            )
        }
        .padding(.horizontal, 16)
        .frame(maxHeight: .infinity, alignment: .top)
        Self.snapshot(rows, variant: variant, named: "task-rows")
    }

    @Test("Task actions wrap below a long title", arguments: Variant.allCases)
    func taskDetail(variant: Variant) {
        Self.snapshot(TaskDetailView(
            task: Self.task("t1", "Confirm the revised launch date with Harbour Logistics",
                            due: Self.date(day: 15, hour: 12), notes: "Check the delivery window."),
            onEdit: {}, onDelete: {}
        ), variant: variant, named: "task-detail")
    }

    @Test("Flat Duo keeps the switcher outside the full-height directory and reader")
    func flatDirectory() {
        let size = CGSize(width: 867, height: 629)
        let flat = MailPaneHingeLayoutPolicy.workspaceObservation(
            windowSafeArea: CGRect(origin: .zero, size: size),
            windowDivisionRect: CGRect(x: 455.5, y: 0, width: 40, height: 669), isActive: false
        )
        directorySnapshot(observation: flat, named: "flat", dock: .systemEdge)
    }

    @Test("On a flat portrait Duo the contact directory slides over a continuous reader")
    func portraitDirectory() {
        let flat = MailPaneHingeLayoutPolicy.workspaceObservation(
            windowSafeArea: CGRect(x: 0, y: 0, width: 669, height: 951),
            windowDivisionRect: CGRect(x: 0, y: 455.5, width: 669, height: 40), isActive: false
        )
        directorySnapshot(observation: flat, named: "drawer", dock: .bottom)
    }

    @Test("Connected Contacts shares a canvas across tablet and hinge panes", arguments: [false, true])
    func directory(hinge: Bool) {
        let size = hinge ? CGSize(width: 669, height: 951) : CGSize(width: 1024, height: 768)
        let division = hinge ? CGRect(x: 332, y: 0, width: 5, height: size.height) : nil
        directorySnapshot(
            observation: HingeDivisionObservation(containerSize: size, divisionRect: division),
            named: hinge ? "duo" : "ipad", dock: hinge ? nil : .column
        )
    }

    private func directorySnapshot(
        observation: HingeDivisionObservation, named: String, dock: WorkspaceDockPlacement?, testName: String = #function
    ) {
        let size = observation.containerSize
        let contacts = ["Anders Vik", "Anna Lind", "Elias Hall", "Ingrid Dahl", "Jonas Ryland"].map { name in
            PIMContact(id: name, sourceID: "s1", collectionID: "people", providerItemKey: name,
                       displayName: name, organization: "Studio North", syncedAt: Self.today)
        }
        let selected = contacts[3]
        let theme = observation.organizerDivision == nil ? BrevTheme.carbon : .graphite
        let view = PIMNavigation(
            columnVisibility: .constant(.doubleColumn),
            preferredCompactColumn: .constant(observation.isFlatPortrait ? .sidebar : .detail),
            layout: .contacts, hasSources: true, searchText: .constant(""), searchPrompt: "Search contacts", onDismiss: nil,
            selection: .constant(selected.id)
        ) {
            EmptyView()
        } list: {
            ContactsListView(sections: [.init(id: "people", letter: "A", contacts: contacts)],
                             selectedContactID: .constant(selected.id))
                .navigationTitle("Contacts")
        } detail: {
            ContactDetailView(contact: selected, onEdit: {}, onDelete: {})
        }
        .environment(\.organizerHinge, observation)
        .workspaceDock(selection: dock == nil ? nil : .constant(.contacts), placement: dock ?? .bottom)
        .brevTheme(theme)
        .tint(theme.accent.color)
        let host = UIHostingController(rootView: view)
        host.overrideUserInterfaceStyle = .dark
        let traits = UITraitCollection(traitsFrom: [
            .init(displayScale: 2), .init(horizontalSizeClass: .regular),
            .init(userInterfaceStyle: .dark)
        ])
        let gutter: CGFloat = dock == .systemEdge ? 84 : 0
        let config = ViewImageConfig(
            safeArea: UIEdgeInsets(top: 0, left: 0, bottom: 0, right: gutter),
            size: CGSize(width: size.width + gutter, height: size.height), traits: traits
        )
        assertSnapshot(
            of: host, as: .image(on: config, traits: traits), named: named,
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil,
            testName: testName
        )
    }

    @Test("contact initials and full names stay legible", arguments: Variant.allCases)
    func contactRow(variant: Variant) {
        let contact = PIMContact(
            id: "c1", sourceID: "s1", collectionID: "people", providerItemKey: "c1",
            displayName: "Marte Solheim", organization: "Harbour Logistics", syncedAt: Self.today
        )
        let row = ContactRowView(contact: contact)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        Self.snapshot(row, variant: variant, named: "contact-row")
    }

    // MARK: - Empty states (P1)

    @Test("the no-sources state offers a button to Settings", arguments: Variant.allCases)
    func noSources(variant: Variant) {
        let view = PIMNoSourcesView(kind: .calendar, symbol: "calendar.badge.plus", onOpenSettings: { _ in })
        Self.snapshot(view, variant: variant, named: "no-sources-calendar")
    }
}
#endif
