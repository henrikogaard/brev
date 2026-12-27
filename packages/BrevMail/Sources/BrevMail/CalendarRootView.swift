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
import BrevCalendar
import BrevDesign
import BrevSettings
import BrevThemes
import Observation
import SwiftUI

/// The Calendar browsing surface (ADR-0072, issue #6).
///
/// A two-column split: the leading column switches between the agenda
/// list and the day/week/month grids (all sharing selection and the
/// date anchor), and the read-only event detail sits on the trailing
/// side. On iOS the split collapses into a push navigation. All content
/// comes from the local sync cache — the view never issues provider
/// requests on its own; the only provider-adjacent actions are the
/// explicit Sync Now toolbar item and, when an editing model is wired
/// (issue #7), the New Event / Edit / Delete affordances that run
/// through CalendarEditingModel.
public struct CalendarRootView: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.calendar) private var calendar

    @State private var model: CalendarBrowsingModel
    /// Event authoring; nil keeps the surface read-only.
    @State private var editing: CalendarEditingModel?
    @Environment(\.brevWorkspace) private var workspace
    /// Dismisses the hosting surface (iOS presents the view in a full-screen
    /// cover); nil hides the Done affordance.
    private let onDismiss: (() -> Void)?
    /// Opens the Settings pane that connects sources from the empty state;
    /// nil (default) shows no button.
    private let onOpenSettings: ((SettingsSection) -> Void)?
    @State private var columnVisibility = NavigationSplitViewVisibility
        .doubleColumn
    /// Drives iOS push navigation onto the detail column on selection.
    @State private var preferredCompactColumn = NavigationSplitViewColumn
        .sidebar
    /// The sheet request: a new event anchored at a date, or an edit
    /// of the cached event.
    @State private var editorRequest: EditorRequest?
    @State private var eventSaveRequest: EventSaveRequest?
    @State private var resolvedDriveSaveTargets:
        Set<CalendarDriveSaveEligibility.Resolved> = []

    private struct DriveSaveEligibilityInput: Hashable {
        let event: PIMEvent?
        let source: PIMSource?
        let collection: PIMCollection?
    }

    /// Identifiable sheet payload for the event editor.
    private enum EditorRequest: Identifiable {
        case create(start: Date)
        case edit(PIMEventOccurrence)

        var id: String {
            switch self {
            case .create(let start):
                "create-\(start.timeIntervalSince1970)"
            case .edit(let occurrence):
                "edit-\(occurrence.id)"
            }
        }
    }

    private struct EventSaveRequest: Identifiable {
        let eventID: PIMEvent.ID
        let sourceID: PIMSource.ID
        let attachment: PIMEventAttachment
        let accountID: BrevAccount.ID
        let feature: GoogleDriveFeature
        let resolved: CalendarDriveSaveEligibility.Resolved

        var id: String {
            "\(eventID)-\(sourceID)-\(attachment.url)-\(attachment.title ?? "")"
        }
    }

    /// - Parameter model: The browsing model; the app shell builds it
    ///   over the session's PIM services.
    /// - Parameter editing: The authoring model; pass nil (default) for
    ///   a read-only calendar.
    /// - Parameter onDismiss: Dismiss action for a host that presents the
    ///   view modally; nil (default) shows no Done button.
    /// - Parameter onOpenSettings: Opens the given Settings pane from the
    ///   "no sources" empty state; nil (default) shows no button.
    public init(
        model: CalendarBrowsingModel,
        editing: CalendarEditingModel? = nil,
        onDismiss: (() -> Void)? = nil,
        onOpenSettings: ((SettingsSection) -> Void)? = nil
    ) {
        _model = State(initialValue: model)
        _editing = State(initialValue: editing)
        self.onDismiss = onDismiss
        self.onOpenSettings = onOpenSettings
    }

    public var body: some View {
        PIMNavigation(
            columnVisibility: $columnVisibility,
            preferredCompactColumn: $preferredCompactColumn,
            layout: model.viewMode == .agenda ? .agenda : .calendarGrid,
            hasSources: model.hasSources,
            searchText: Bindable(model).searchText,
            searchPrompt: String(localized: "Search events", bundle: .module),
            onDismiss: onDismiss,
            selection: Binding(get: { model.selectedOccurrence?.id }, set: { model.selectedOccurrenceID = $0 })
        ) {
            #if os(macOS)
            PIMSourceSidebar(
                title: String(localized: "Calendars", bundle: .module),
                sections: model.sidebarSections,
                mode: .visibility { collection, isVisible in
                    Task { await model.setVisible(isVisible, collection: collection) }
                }
            )
            #endif
        } list: {
            leadingColumn
            #if os(macOS)
            .navigationTitle(
                String(localized: "Calendar", bundle: .module)
            )
            #endif
        } detail: {
            detailColumn
        }
        #if os(macOS)
        // Window minimum for the macOS host; on iOS the full-screen
        // cover must fit the phone's bounds, and a min-width wider than
        // the screen pushes the nav bar offscreen-left.
        .frame(minWidth: 760, minHeight: 480)
        #endif
        .task { await model.load() }
        .task { await editing?.load() }
        .task { await model.observeSourceChanges() }
        .task { await editing?.observeSourceChanges() }
        .task {
            await editing?.observeOfflineQueueChanges {
                await model.load()
            }
        }
        .task(id: driveSaveEligibilityInput) {
            await resolveDriveSaveTargets()
        }
        .onChange(of: model.selectedOccurrenceID, initial: true) { _, newValue in
            preferredCompactColumn = newValue == nil ? .sidebar : .detail
            if let eventSaveRequest,
               model.selectedOccurrence?.event.id
               != eventSaveRequest.eventID {
                self.eventSaveRequest = nil
            }
        }
        .onChange(
            of: driveSaveEligibilityInput
        ) { _, _ in
            guard let request = eventSaveRequest,
                  isCurrent(request)
            else {
                eventSaveRequest = nil
                return
            }
        }
        .onChange(of: editorRequest != nil || eventSaveRequest != nil) { _, editing in
            workspace?.route.isEditing = editing
        }
        .sheet(item: $editorRequest) { request in
            if let editing {
                editorSheet(for: request, editing: editing)
                    .pimEditorSheetAppearance(theme)
            }
        }
        .sheet(item: $eventSaveRequest) { request in
            let browsingModel = model
            GoogleDriveEventSaveSheet(
                attachment: request.attachment,
                accountID: request.accountID,
                feature: request.feature,
                sourceIsValid: {
                    guard let currentEvent = browsingModel.event(
                        id: request.eventID
                    ),
                        browsingModel.selectedOccurrence?.event.id
                        == request.eventID,
                        let currentCollection = browsingModel.collection(
                            for: currentEvent
                        ),
                        let currentSource = browsingModel.source(for: currentEvent)
                    else { return false }
                    return request.resolved.isCurrent(CalendarDriveSaveState(
                        event: currentEvent,
                        collection: currentCollection,
                        source: currentSource
                    )) && currentCollection.sourceID == currentSource.id
                        && currentCollection.id == request.resolved.collectionID
                        && currentSource.id == request.sourceID
                        && currentSource.linkedAccountID == request.accountID
                        && currentEvent.sourceID == request.resolved.sourceID
                        && currentEvent.collectionID
                        == request.resolved.collectionID
                        && currentEvent.attachments.contains(request.attachment)
                }
            )
            .pimEditorSheetAppearance(theme)
        }
        .modifier(CalendarClockModifier())
    }

    // MARK: - Leading column

    private var leadingColumn: some View {
        VStack(spacing: 0) {
            if !model.staleSources.isEmpty || model.hasRetainedCache {
                staleBanner
            }
            if let editing {
                PIMOfflineQueueBanner(
                    pendingCount: editing.pendingWriteCount,
                    conflicts: editing.conflicts,
                    onRetryPending: {
                        Task {
                            await editing.replayPendingWrites()
                            await model.load()
                        }
                    },
                    onRetryConflict: { conflict in
                        Task {
                            await editing.retryConflict(conflict)
                            await model.load()
                        }
                    },
                    onDiscardConflict: { conflict in
                        Task {
                            await editing.discardConflict(conflict, restoringWith: model.eventSyncService)
                            await model.load()
                        }
                    }
                )
            }
            if let lastError = model.lastError {
                errorBanner(lastError)
            }
            if let lastError = editing?.lastError {
                errorBanner(lastError)
            }
            if let deepLinkNotice = model.deepLinkNotice {
                errorBanner(deepLinkNotice) { model.dismissDeepLinkNotice() }
            }
            #if os(macOS)
            if model.hasSources {
                navigationHeader
            }
            #endif
            content
            #if os(iOS)
            if model.hasSources, model.showsDateNavigation {
                dateControls
            }
            #endif
        }
        #if os(iOS)
        .navigationTitle(iOSNavigationTitle)
        .centerCalendarTitle()
        #endif
        .toolbar { toolbarContent }
    }

    private var occurrenceSelection: Binding<PIMEventOccurrence.ID?> {
        Bindable(model).selectedOccurrenceID.showingPIMDetail(in: $preferredCompactColumn)
    }

    @ViewBuilder
    private var content: some View {
        if model.isLoading, model.events.isEmpty {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .accessibilityLabel(
                    String(localized: "Loading events", bundle: .module)
                )
        } else if !model.hasSources {
            PIMNoSourcesView(
                kind: .calendar,
                symbol: "calendar.badge.plus",
                onOpenSettings: onOpenSettings
            )
        } else if model.days.isEmpty, model.viewMode == .agenda {
            noEvents
        } else {
            switch model.viewMode {
            case .agenda:
                CalendarAgendaView(
                    days: model.days,
                    collectionFor: { model.collection(for: $0) },
                    selectedOccurrenceID: occurrenceSelection
                )
            case .day:
                CalendarDayView(
                    day: model.selectedDay,
                    allDayEvents: model.allDayEvents(
                        onDay: model.selectedDay
                    ),
                    placements: model.timedLanes(onDay: model.selectedDay),
                    collectionFor: { model.collection(for: $0) },
                    selectedOccurrenceID: occurrenceSelection
                )
            case .week:
                CalendarWeekView(
                    days: model.selectedWeekDays,
                    allDayFor: { model.allDayEvents(onDay: $0) },
                    lanesFor: { model.timedLanes(onDay: $0) },
                    collectionFor: { model.collection(for: $0) },
                    selectedOccurrenceID: occurrenceSelection,
                    onSelectDay: { day in
                        model.selectDay(day)
                        model.viewMode = .day
                    },
                    selectedDay: model.selectedDay,
                    onFocusDay: model.selectDay
                )
            case .month:
                CalendarMonthView(
                    weeks: model.selectedMonthWeeks,
                    eventsFor: { model.events(onDay: $0) },
                    collectionFor: { model.collection(for: $0) },
                    selectedOccurrenceID: occurrenceSelection,
                    onSelectDay: { day in
                        model.selectDay(day)
                        #if os(macOS)
                        model.viewMode = .day
                        #endif
                    },
                    selectedDay: model.selectedDay,
                    onShowDay: { model.viewMode = .day }
                )
            }
        }
    }

    // MARK: - Detail column

    @ViewBuilder
    private var detailColumn: some View {
        if let occurrence = model.selectedOccurrence {
            let event = occurrence.event
            let source = model.source(for: event)
            let collection = model.collection(for: event)
            PIMDetailEditor(
                source: source,
                collection: collection,
                canAuthor: editing?.canAuthor == true,
                canEdit: editing?.canEdit(event) == true,
                openEditor: { await presentEditor(for: occurrence) }
            ) { onEdit in
                CalendarEventDetailView(
                    event: event,
                    occurrence: occurrence,
                    collection: collection,
                    source: source,
                    onEdit: onEdit,
                    onDelete: deleteAction(for: occurrence),
                    onSaveAttachment: saveAction(for: event),
                    eligibleSaveAttachments: Set(
                        resolvedDriveSaveTargets
                            .filter { $0.eventID == event.id }
                            .map(\.attachment)
                    ),
                    isRecurring: editing?.needsScopeChoice(for: event)
                        ?? false,
                    laterOccurrenceReadOnly: false,
                    seriesCoverageLimited: model.incompleteSeriesReason(
                        for: event
                    ) != nil,
                    isPendingSync: editing?.isPendingSync(event.id) ?? false,
                    recurringDeleteScopes: editing?.availableScopes(for: event)
                        ?? CalendarRecurringEditScope.allCases
                )
            }
            .id(occurrence.id)
        } else {
            #if os(macOS)
            CalendarDayOverview(
                day: model.selectedDay,
                // The agenda already lists the days beside this pane.
                events: model.viewMode == .agenda ? nil : model.events(onDay: model.selectedDay),
                upcoming: model.viewMode == .agenda ? [] : Array(model.visibleOccurrences.lazy.filter { occurrence in
                    CalendarEventPresentation.dayStart(for: occurrence, calendar: calendar)
                        .map { $0 > model.selectedDay } ?? false
                }.prefix(3)),
                collectionFor: { model.collection(for: $0) },
                onNewEvent: canAddEvent ? { _ = Task { await presentNewEvent() } } : nil,
                onSelect: { model.selectedOccurrenceID = $0 }
            )
            #else
            emptyDetail
            #endif
        }
    }

    private var canAddEvent: Bool {
        guard let editing else { return false }
        return editing.canAuthor && editing.defaultTarget != nil
    }

    #if os(iOS)
    @ViewBuilder
    private var emptyDetail: some View {
        if hasSelectableEvents {
            ContentUnavailableView(
                String(localized: "No event selected", bundle: .module),
                systemImage: "calendar",
                description: Text(String(
                    localized: "Select an event to see its details.",
                    bundle: .module
                ))
            )
            .foregroundStyle(theme.textSecondary.color)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(BrevWindowSurfaceBackground(role: .content).ignoresSafeArea())
        } else {
            // The agenda can be entirely hidden on the inner display.
            noEvents.toolbar {
                if columnVisibility == .detailOnly {
                    ToolbarItem(placement: .primaryAction) { syncButton }
                }
            }
        }
    }
    #endif

    private func saveAction(
        for event: PIMEvent
    ) -> ((PIMEventAttachment) -> Void)? {
        guard let feature = editing?.driveFeature else { return nil }
        let attachments = resolvedDriveSaveTargets.filter {
            $0.eventID == event.id
        }
        guard !attachments.isEmpty else { return nil }
        return { attachment in
            Task { @MainActor in
                guard let resolved = await CalendarDriveSaveEligibility.resolve(
                    eventID: event.id,
                    attachment: attachment,
                    feature: feature,
                    state: { currentDriveSaveState(eventID: event.id) }
                ),
                    attachments.contains(resolved),
                    resolvedDriveSaveTargets.contains(resolved),
                    let current = model.event(id: event.id),
                    currentDriveSaveState(eventID: event.id)?.event == current
                else { return }
                eventSaveRequest = EventSaveRequest(
                    eventID: event.id,
                    sourceID: resolved.sourceID,
                    attachment: attachment,
                    accountID: resolved.accountID,
                    feature: feature,
                    resolved: resolved
                )
            }
        }
    }

    private var driveSaveEligibilityInput: DriveSaveEligibilityInput {
        guard let event = model.selectedOccurrence?.event else {
            return DriveSaveEligibilityInput(
                event: nil,
                source: nil,
                collection: nil
            )
        }
        return DriveSaveEligibilityInput(
            event: event,
            source: model.source(for: event),
            collection: model.collection(for: event)
        )
    }

    @MainActor
    private func resolveDriveSaveTargets() async {
        resolvedDriveSaveTargets = []
        guard let feature = editing?.driveFeature else { return }
        let input = driveSaveEligibilityInput
        guard let inputEvent = input.event,
              input.source != nil,
              input.collection != nil
        else { return }
        var resolvedTargets = Set<CalendarDriveSaveEligibility.Resolved>()
        for attachment in inputEvent.attachments {
            guard !Task.isCancelled,
                  driveSaveEligibilityInput == input
            else { return }
            if let resolved = await CalendarDriveSaveEligibility.resolve(
                eventID: inputEvent.id,
                attachment: attachment,
                feature: feature,
                state: { currentDriveSaveState(eventID: inputEvent.id) }
            ) {
                guard !Task.isCancelled,
                      driveSaveEligibilityInput == input
                else { return }
                resolvedTargets.insert(resolved)
            }
        }
        guard !Task.isCancelled,
              driveSaveEligibilityInput == input
        else { return }
        resolvedDriveSaveTargets = resolvedTargets
    }

    @MainActor
    private func currentDriveSaveState(
        eventID: PIMEvent.ID
    ) -> CalendarDriveSaveState? {
        guard model.selectedOccurrence?.event.id == eventID,
              let event = model.event(id: eventID),
              let collection = model.collection(for: event),
              let source = model.source(for: event),
              source.id == event.sourceID,
              collection.id == event.collectionID,
              collection.sourceID == source.id
        else { return nil }
        return CalendarDriveSaveState(
            event: event,
            collection: collection,
            source: source
        )
    }

    @MainActor
    private func isCurrent(_ request: EventSaveRequest) -> Bool {
        guard let current = currentDriveSaveState(eventID: request.eventID) else {
            return false
        }
        return request.resolved.isCurrent(current)
            && current.source.id == request.sourceID
            && current.source.linkedAccountID == request.accountID
            && current.event.attachments.contains(request.attachment)
            && current.collection.id == request.resolved.collectionID
            && request.resolved.attachment == request.attachment
    }

    #if os(iOS)
    private var hasSelectableEvents: Bool {
        model.hasSources && !model.events.isEmpty
    }
    #endif

    // MARK: - Banners

    /// Kept-cache warning: a failed/disconnected/auth-required source
    /// still renders its last snapshot, flagged so the data's age is
    /// never ambiguous (ADR-0072 staleness contract).
    private var staleBanner: some View {
        HStack(spacing: BrevSpacing.sm) {
            Image(systemName: "exclamationmark.triangle")
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                Text(String(
                    localized: "Showing cached data",
                    bundle: .module
                ))
                .brevFont(.subheadline)
                if let lastSyncAt = model.lastSyncAt {
                    Text(String(
                        localized:
                        "Last updated \(lastSyncAt.formatted(.relative(presentation: .named)))",
                        bundle: .module
                    ))
                    .brevFont(.caption)
                }
            }
            Spacer(minLength: BrevSpacing.sm)
        }
        .foregroundStyle(theme.warning.color)
        .padding(.horizontal, BrevSpacing.md)
        .padding(.vertical, BrevSpacing.sm)
        .background(theme.bgSecondary.color)
        .accessibilityElement(children: .combine)
    }

    private func errorBanner(
        _ message: String,
        onDismiss: (() -> Void)? = nil
    ) -> some View {
        HStack(spacing: BrevSpacing.sm) {
            Image(systemName: "exclamationmark.circle")
                .accessibilityHidden(true)
            Text(message)
                .brevFont(.caption)
            Spacer(minLength: BrevSpacing.sm)
            if let onDismiss {
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .brevFont(.caption)
                }
                .buttonStyle(.borderless)
                .help(String(localized: "Dismiss", bundle: .module))
                .accessibilityLabel(String(localized: "Dismiss", bundle: .module))
            }
        }
        .foregroundStyle(theme.danger.color)
        .padding(.horizontal, BrevSpacing.md)
        .padding(.vertical, BrevSpacing.sm)
        .background(theme.bgSecondary.color)
        // A dismissable banner keeps its button reachable on its own.
        .accessibilityElement(children: onDismiss == nil ? .combine : .contain)
    }

    // MARK: - Empty state + toolbar

    private var noEvents: some View {
        let message = model.searchText.isEmpty
            ? String(
                localized: "Synced events will appear here. Use Sync Now to refresh the cache.",
                bundle: .module
            )
            : String(localized: "No events match your search.", bundle: .module)
        return ContentUnavailableView(
            String(localized: "No events", bundle: .module),
            systemImage: "calendar",
            description: Text(message)
        )
        .foregroundStyle(theme.textSecondary.color)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(BrevWindowSurfaceBackground(role: .content).ignoresSafeArea())
    }

    /// Delete requires an existing grant, even when Edit can request one.
    private func deleteAction(
        for occurrence: PIMEventOccurrence
    ) -> ((CalendarRecurringEditScope?) -> Void)? {
        guard let editing, editing.canEdit(occurrence.event) else { return nil }
        return { scope in
            Task { await delete(occurrence, scope: scope) }
        }
    }

    /// Refreshes writable targets before presenting so the picker never
    /// offers a stale (or misses a newly enabled) calendar.
    private func presentEditor(for occurrence: PIMEventOccurrence) async {
        await editing?.load()
        guard !Task.isCancelled, let current = model.selectedOccurrence,
              current.id == occurrence.id, editing?.canEdit(current.event) == true else { return }
        editorRequest = .edit(current)
    }

    private func presentNewEvent() async {
        await editing?.load()
        // New events anchor at 9:00 on the selected day — a sane
        // default the date pickers adjust from.
        let anchor = Calendar.current.date(
            bySettingHour: 9,
            minute: 0,
            second: 0,
            of: model.selectedDay
        ) ?? model.selectedDay
        editorRequest = .create(start: anchor)
    }

    private func delete(
        _ occurrence: PIMEventOccurrence,
        scope: CalendarRecurringEditScope?
    ) async {
        do {
            try await editing?.delete(
                occurrence.event,
                occurrence: occurrence,
                scope: scope
            )
            model.selectedOccurrenceID = nil
            await model.load()
        } catch {
            // The editing model carries the displayable error.
        }
    }

    @ViewBuilder
    private func editorSheet(
        for request: EditorRequest,
        editing: CalendarEditingModel
    ) -> some View {
        let onSaved: () async -> Void = {
            await editing.load()
            await model.load()
        }
        switch request {
        case .create(let start):
            CalendarEventEditorView(
                editing: editing,
                start: start,
                onSaved: onSaved
            )
        case .edit(let occurrence):
            CalendarEventEditorView(
                editing: editing,
                occurrence: occurrence,
                onSaved: onSaved
            )
        }
    }

    private func syncNowWithReplay() async {
        await editing?.replayPendingWrites()
        await model.syncAll()
    }

    private var syncButton: some View {
        PIMSyncButton(
            label: String(localized: "Sync calendars now", bundle: .module),
            canSync: model.canSyncAny, syncing: !model.syncingSourceIDs.isEmpty,
            action: syncNowWithReplay
        )
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        #if os(iOS)
        iOSToolbarContent
        #else
        if model.hasSources {
            ToolbarItemGroup(placement: .primaryAction) { calendarActions }
                .macFlatToolbarItems()
        }
        if let onDismiss {
            ToolbarItem(placement: .cancellationAction) {
                Button(String(localized: "Done", bundle: .module), action: onDismiss)
            }
        }
        #endif
    }

    // MARK: - iOS chrome

    #if os(iOS)
    /// The range title (month, week or day) while a date layout is active;
    /// the surface name for the agenda.
    private var iOSNavigationTitle: String {
        model.hasSources && model.showsDateNavigation
            ? model.rangeTitle
            : String(localized: "Calendar", bundle: .module)
    }

    private var compactRangeTitle: String {
        switch model.viewMode {
        case .week:
            let days = model.selectedWeekDays
            guard let start = days.first, let end = days.last else { return model.rangeTitle }
            var style = Date.IntervalFormatStyle().month(.abbreviated).day()
            style.timeZone = calendar.timeZone
            style.calendar = calendar
            style.locale = calendar.locale ?? .current
            return (start ..< end).formatted(style)
        case .day:
            return model.selectedDay.formatted(CalendarGridLayout.displayStyle(
                .dateTime.weekday(.abbreviated).day().month(.abbreviated), calendar: calendar
            ))
        case .month:
            return model.selectedDay.formatted(CalendarGridLayout.displayStyle(
                .dateTime.month(.abbreviated).year(), calendar: calendar
            ))
        case .agenda:
            return model.rangeTitle.replacingOccurrences(of: " – ", with: "–")
        }
    }

    /// Keep sync beside the add action, as in Contacts and Tasks.
    @ToolbarContentBuilder
    private var iOSToolbarContent: some ToolbarContent {
        if model.hasSources {
            ToolbarItem(placement: .principal) { layoutMenu }
        }
        if model.hasSources, canAddEvent {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await presentNewEvent() }
                } label: {
                    Image(systemName: "plus")
                        .frame(
                            minWidth: CalendarNavigationPresentation.minimumControlSize,
                            minHeight: CalendarNavigationPresentation.minimumControlSize
                        )
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(
                    String(localized: "newEvent.lower", bundle: .module)
                )
            }
        }
        if model.hasSources {
            PIMSyncItem(prominent: true) { syncButton }
        }
    }

    /// A floating bottom toolbar can obscure an event just above the mode switcher.
    private var dateControls: some View {
        HStack(spacing: BrevSpacing.sm) {
            Button {
                model.goToToday()
            } label: {
                Text("Today", bundle: .module)
                    .frame(minHeight: CalendarNavigationPresentation.minimumControlSize)
                    .padding(.horizontal, BrevSpacing.sm)
                    .contentShape(Rectangle())
            }
            Spacer()
            stepButton(
                systemName: "chevron.left",
                label: CalendarNavigationPresentation.previousLabel(for: model.viewMode),
                action: model.goToPrevious
            )
            stepButton(
                systemName: "chevron.right",
                label: CalendarNavigationPresentation.nextLabel(for: model.viewMode),
                action: model.goToNext
            )
        }
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        .padding(.horizontal, BrevSpacing.md)
        .background(BrevWindowSurfaceBackground(role: .content))
    }

    /// The Day / Week / Month / Agenda picker, shown as a menu so it keeps
    /// its width at any Dynamic Type size.
    private var layoutMenu: some View {
        Menu {
            Picker(
                String(localized: "Layout", bundle: .module),
                selection: Bindable(model).viewMode
            ) {
                ForEach(CalendarBrowsingModel.ViewMode.allCases, id: \.self) { mode in
                    Text(mode.title).tag(mode)
                }
            }
        } label: {
            VStack(spacing: 0) {
                Text(compactRangeTitle)
                    .brevFont(.headline)
                    .foregroundStyle(theme.textPrimary.color)
                    .minimumScaleFactor(0.72)
                HStack(spacing: BrevSpacing.xs) {
                    Text(model.viewMode.title)
                    Image(systemName: "chevron.down").imageScale(.small)
                }
                .brevFont(.caption)
                .foregroundStyle(theme.textSecondary.color)
            }
            .fontWeight(.semibold)
            .lineLimit(1)
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
            .frame(minHeight: CalendarNavigationPresentation.minimumControlSize)
            .fixedSize(horizontal: false, vertical: true)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .accessibilityLabel(
            String(localized: "Calendar layout", bundle: .module)
        )
        .accessibilityValue("\(model.viewMode.title), \(model.rangeTitle)")
    }

    private func stepButton(
        systemName: String,
        label: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .frame(
                    minWidth: CalendarNavigationPresentation.minimumControlSize,
                    minHeight: CalendarNavigationPresentation.minimumControlSize
                )
                .contentShape(Rectangle())
        }
        .accessibilityLabel(label)
    }

    #endif

    // MARK: - Navigation header (macOS)

    #if os(macOS)

    private var navigationHeader: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: BrevSpacing.md) {
                layoutPicker.pickerStyle(.segmented).fixedSize()
                if model.showsDateNavigation {
                    dateControls
                    rangeTitle.fixedSize()
                }
                Spacer(minLength: 0)
            }
            HStack(spacing: BrevSpacing.sm) {
                layoutPicker.pickerStyle(.menu).fixedSize()
                if model.showsDateNavigation {
                    dateControls
                    rangeTitle.fixedSize()
                }
                Spacer(minLength: 0)
            }
            VStack(alignment: .leading, spacing: BrevSpacing.sm) {
                layoutPicker.pickerStyle(.menu).fixedSize()
                if model.showsDateNavigation {
                    HStack(spacing: BrevSpacing.sm) {
                        dateControls
                        rangeTitle
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, BrevSpacing.lg)
        .padding(.bottom, BrevSpacing.sm)
    }

    private var rangeTitle: some View {
        Text(model.rangeTitle)
            .brevFont(.subheadline, desktopSize: 15)
            .fontWeight(.semibold)
            .foregroundStyle(theme.textPrimary.color)
            .lineLimit(2)
    }

    private var dateControls: some View {
        HStack(spacing: BrevSpacing.xxs) {
            Button {
                model.goToPrevious()
            } label: {
                Image(systemName: "chevron.left")
            }
            .accessibilityLabel(
                String(localized: "Previous", bundle: .module)
            )
            Button {
                model.goToToday()
            } label: {
                Text(String(localized: "Today", bundle: .module))
            }
            Button {
                model.goToNext()
            } label: {
                Image(systemName: "chevron.right")
            }
            .accessibilityLabel(
                String(localized: "Next", bundle: .module)
            )
        }
        .fixedSize()
    }

    @ViewBuilder
    private var calendarActions: some View {
        if canAddEvent {
            Button {
                Task { await presentNewEvent() }
            } label: {
                Label(String(localized: "New Event", bundle: .module), systemImage: "plus")
            }
            .help(String(localized: "New Event", bundle: .module))
            .accessibilityLabel(String(localized: "newEvent.lower", bundle: .module))
        }
        syncButton
    }

    private var layoutPicker: some View {
        Picker(
            String(localized: "Layout", bundle: .module),
            selection: Bindable(model).viewMode
        ) {
            ForEach(
                CalendarBrowsingModel.ViewMode.allCases,
                id: \.self
            ) { mode in
                Text(mode.title).tag(mode)
            }
        }
        .labelsHidden()
        .accessibilityLabel(String(localized: "Calendar layout", bundle: .module))
    }
    #endif
}

#if os(iOS)
private extension View {
    /// Keep the range in the same place when a longer month or Dynamic Type would move it beside Search.
    @ViewBuilder
    func centerCalendarTitle() -> some View {
        #if compiler(>=6.4.2)
        if #available(iOS 27.2, *) {
            toolbarTitleAlignment(.center)
        } else {
            self
        }
        #else
        self
        #endif
    }
}
#endif
