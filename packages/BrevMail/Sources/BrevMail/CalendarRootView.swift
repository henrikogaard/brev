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
            onDismiss: onDismiss
        ) {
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
        .modifier(PIMSearchableModifier(
            text: Bindable(model).searchText,
            prompt: String(
                localized: "Search events",
                bundle: .module
            ),
            isEnabled: showsSearch
        ))
        .task { await model.load() }
        #if os(macOS)
            .onChange(of: shouldShowNoSourcesInDetail, initial: true) { _, shouldShow in
                columnVisibility = shouldShow ? .detailOnly : .doubleColumn
            }
        #endif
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
                if newValue != nil {
                    preferredCompactColumn = .detail
                }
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
    }

    /// Search is available only while a source can provide events.
    private var showsSearch: Bool {
        model.hasSources
    }

    private var shouldShowNoSourcesInDetail: Bool {
        #if os(macOS)
        !model.isLoading && !model.hasSources
        #else
        false
        #endif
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
                            await editing.discardConflict(conflict)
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
        }
        #if os(iOS)
        .navigationTitle(iOSNavigationTitle)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar { toolbarContent }
        #if os(iOS)
            .navigationSplitViewColumnWidth(min: 300, ideal: 460, max: 760)
        #endif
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
            #if os(macOS)
            EmptyView()
            #else
            PIMNoSourcesView(
                kind: .calendar,
                symbol: "calendar.badge.plus",
                onOpenSettings: onOpenSettings
            )
            #endif
        } else if model.days.isEmpty, model.viewMode == .agenda {
            noEvents
        } else {
            switch model.viewMode {
            case .agenda:
                CalendarAgendaView(
                    days: model.days,
                    collectionFor: { model.collection(for: $0) },
                    selectedOccurrenceID: Bindable(model)
                        .selectedOccurrenceID
                )
            case .day:
                CalendarDayView(
                    day: model.selectedDay,
                    allDayEvents: model.allDayEvents(
                        onDay: model.selectedDay
                    ),
                    placements: model.timedLanes(onDay: model.selectedDay),
                    collectionFor: { model.collection(for: $0) },
                    selectedOccurrenceID: Bindable(model)
                        .selectedOccurrenceID
                )
            case .week:
                CalendarWeekView(
                    days: model.selectedWeekDays,
                    allDayFor: { model.allDayEvents(onDay: $0) },
                    lanesFor: { model.timedLanes(onDay: $0) },
                    collectionFor: { model.collection(for: $0) },
                    selectedOccurrenceID: Bindable(model)
                        .selectedOccurrenceID,
                    onSelectDay: { day in
                        model.selectDay(day)
                        model.viewMode = .day
                    }
                )
            case .month:
                CalendarMonthView(
                    weeks: model.selectedMonthWeeks,
                    eventsFor: { model.events(onDay: $0) },
                    collectionFor: { model.collection(for: $0) },
                    selectedOccurrenceID: Bindable(model)
                        .selectedOccurrenceID,
                    onSelectDay: { day in
                        model.selectDay(day)
                        model.viewMode = .day
                    }
                )
            }
        }
    }

    // MARK: - Detail column

    @ViewBuilder
    private var detailColumn: some View {
        if shouldShowNoSourcesInDetail {
            PIMNoSourcesView(
                kind: .calendar,
                symbol: "calendar.badge.plus",
                onOpenSettings: onOpenSettings
            )
        } else if let occurrence = model.selectedOccurrence {
            let event = occurrence.event
            CalendarEventDetailView(
                event: event,
                occurrence: occurrence,
                collection: model.collection(for: event),
                source: model.source(for: event),
                onEdit: editAction(for: occurrence),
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
        } else if hasSelectableEvents {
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
            .background(theme.bgPrimary.color)
        } else {
            #if os(iOS)
            // The agenda can be entirely hidden on the inner display.
            noEvents.toolbar {
                if columnVisibility == .detailOnly {
                    ToolbarItem(placement: .bottomBar) { syncButton }
                }
            }
            #else
            theme.bgPrimary.color.ignoresSafeArea()
            #endif
        }
    }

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

    private var hasSelectableEvents: Bool {
        model.hasSources && !model.events.isEmpty
    }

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
        .background(theme.bgPrimary.color)
    }

    /// The Edit action for the detail pane — present only while the
    /// event's collection is writable.
    private func editAction(
        for occurrence: PIMEventOccurrence
    ) -> (() -> Void)? {
        guard let editing, editing.canEdit(occurrence.event) else { return nil }
        return {
            Task { await presentEditor(for: occurrence) }
        }
    }

    /// The Delete action for the detail pane — same writability gate.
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
        editorRequest = .edit(occurrence)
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

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        #if os(iOS)
        iOSToolbarContent
        #else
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

    private var showsAddEvent: Bool {
        guard let editing else { return false }
        return editing.canAuthor && editing.defaultTarget != nil
    }

    /// Layout menu and range title up top, Today / previous / next / sync in
    /// the bottom bar and + trailing, as in iOS Calendar (audit P2).
    @ToolbarContentBuilder
    private var iOSToolbarContent: some ToolbarContent {
        if model.hasSources {
            ToolbarItem(placement: .topBarLeading) {
                layoutMenu
            }
            if model.showsDateNavigation {
                ToolbarItem(placement: .principal) {
                    Text(model.rangeTitle)
                        .brevFont(.headline)
                        .foregroundStyle(theme.textPrimary.color)
                        .lineLimit(2)
                        .minimumScaleFactor(0.7)
                        .multilineTextAlignment(.center)
                        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                        .accessibilityAddTraits(.isHeader)
                }
            }
        }
        if model.hasSources, showsAddEvent {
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
            ToolbarItemGroup(placement: .bottomBar) {
                if model.showsDateNavigation {
                    Button {
                        model.goToToday()
                    } label: {
                        Text("Today", bundle: .module)
                            .frame(minHeight: CalendarNavigationPresentation.minimumControlSize)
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
                Spacer()
                syncButton
            }
        }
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
            Text(model.viewMode.title)
                .frame(minHeight: CalendarNavigationPresentation.minimumControlSize)
        }
        .menuIndicator(.visible)
        .accessibilityLabel(
            String(localized: "Calendar layout", bundle: .module)
        )
        .accessibilityValue(model.viewMode.title)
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

    private var syncButton: some View {
        Button {
            Task { await syncNowWithReplay() }
        } label: {
            Group {
                if model.syncingSourceIDs.isEmpty {
                    Image(systemName: "arrow.triangle.2.circlepath")
                } else {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            .frame(
                minWidth: CalendarNavigationPresentation.minimumControlSize,
                minHeight: CalendarNavigationPresentation.minimumControlSize
            )
            .contentShape(Rectangle())
        }
        .disabled(!model.canSyncAny)
        .accessibilityLabel(
            String(localized: "Sync calendars now", bundle: .module)
        )
    }
    #endif

    // MARK: - Navigation header (macOS)

    #if os(macOS)

    /// In-view replacement for `.principal`/`.primaryAction` toolbar items:
    /// on macOS sidebar toolbars only propagate to the window titlebar when
    /// the column content is a `List`, so grid modes (ScrollView) dropped
    /// every toolbar item and the mode picker became unreachable. Rendering
    /// the controls inline keeps them visible in every mode and layout on
    /// both platforms.
    private var navigationHeader: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: BrevSpacing.md) {
                layoutPicker.pickerStyle(.segmented).fixedSize()
                if model.showsDateNavigation {
                    dateControls
                    rangeTitle.fixedSize()
                }
                Spacer(minLength: 0)
                calendarActions
            }
            VStack(alignment: .leading, spacing: BrevSpacing.sm) {
                HStack(spacing: BrevSpacing.sm) {
                    layoutPicker.pickerStyle(.menu).fixedSize()
                    Spacer(minLength: 0)
                    calendarActions
                }
                if model.showsDateNavigation {
                    HStack(spacing: BrevSpacing.sm) {
                        dateControls
                        rangeTitle
                    }
                }
            }
        }
        .padding(.horizontal, BrevSpacing.md)
        .padding(.vertical, BrevSpacing.sm)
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
        if let editing,
           editing.canAuthor, editing.defaultTarget != nil {
            Button {
                Task { await presentNewEvent() }
            } label: {
                Image(systemName: "plus")
            }
            .accessibilityLabel(
                String(localized: "newEvent.lower", bundle: .module)
            )
        }
        Button {
            Task { await syncNowWithReplay() }
        } label: {
            if model.syncingSourceIDs.isEmpty {
                Image(systemName: "arrow.triangle.2.circlepath")
            } else {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .disabled(!model.canSyncAny)
        .accessibilityLabel(
            String(localized: "Sync calendars now", bundle: .module)
        )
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
