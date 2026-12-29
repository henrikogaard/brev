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

import BrevCalendar
import BrevDesign
import BrevSettings
import BrevThemes
import SwiftUI

/// The Tasks browsing surface (ADR-0072, issue #12).
///
/// A two-column split: the date- or list-grouped task list (searchable,
/// list-filterable, completion-toggleable) on the leading side and the
/// read-only task detail on the trailing side. On iOS the split
/// collapses into push navigation. All content comes from the local
/// sync cache — the view never issues provider requests on its own;
/// the only provider-adjacent actions are the explicit Sync Now
/// toolbar item and, when an editing model is wired, the New Task /
/// Edit / Delete / complete affordances that run through
/// TasksEditingModel.
public struct TasksRootView: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.calendar) private var calendar

    @State private var model: TasksBrowsingModel
    /// Task authoring; nil keeps the surface read-only.
    @State private var editing: TasksEditingModel?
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
    /// The sheet request: a new task, or an edit of the cached one.
    @State private var editorRequest: EditorRequest?
    @State private var changingCompletion = false
    @State private var lastCompletion: (before: PIMTask, after: PIMTask, fromDetail: Bool)?

    /// Identifiable sheet payload for the task editor.
    private enum EditorRequest: Identifiable {
        case create
        case edit(PIMTask)

        var id: String {
            switch self {
            case .create: "create"
            case .edit(let task): "edit-\(task.rowID)"
            }
        }
    }

    /// - Parameter model: The browsing model; the app shell builds it
    ///   over the session's PIM services.
    /// - Parameter editing: The authoring model; pass nil (default) for
    ///   a read-only task list.
    /// - Parameter onDismiss: Dismiss action for a host that presents the
    ///   view modally; nil (default) shows no Done button.
    /// - Parameter onOpenSettings: Opens the given Settings pane from the
    ///   "no sources" empty state; nil (default) shows no button.
    public init(
        model: TasksBrowsingModel,
        editing: TasksEditingModel? = nil,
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
            layout: .tasks,
            hasSources: model.hasSources,
            searchText: Bindable(model).searchText,
            searchPrompt: String(localized: "Search tasks", bundle: .module),
            onDismiss: onDismiss,
            selection: Bindable(model).selectedTaskID
        ) {
            #if os(macOS)
            PIMSourceSidebar(
                title: String(localized: "Lists", bundle: .module),
                sections: model.sidebarSections,
                mode: .filter(Bindable(model).selectedCollectionID, all: .init(
                    title: String(localized: "All tasks", bundle: .module),
                    symbol: "checklist",
                    count: model.openTasks.count
                ))
            )
            #endif
        } list: {
            listColumn
                .navigationTitle(navigationTitle)
        } detail: {
            detailColumn
        }
        #if os(macOS)
        // Window minimum for the macOS host; on iOS the full-screen
        // cover must fit the phone's bounds, and a min-width wider than
        // the screen pushes the nav bar offscreen-left.
        .frame(minWidth: 760, minHeight: 480)
        #endif
        .modifier(CalendarClockModifier())
        .task { await model.load() }
        .task { await editing?.load() }
        .task { await model.observeSourceChanges() }
        .task { await editing?.observeSourceChanges() }
        .task {
            await editing?.observeOfflineQueueChanges {
                await model.load()
            }
        }
        .onChange(of: model.selectedTaskID, initial: true) { _, newValue in
            if newValue != nil {
                preferredCompactColumn = .detail
            }
        }
        .onChange(of: editorRequest != nil) { _, editing in
            workspace?.route.isEditing = editing
        }
        .sheet(item: $editorRequest) { request in
            if let editing {
                editorSheet(for: request, editing: editing)
                    .pimEditorSheetAppearance(theme)
            }
        }
    }

    // MARK: - List column

    private var listColumn: some View {
        VStack(spacing: 0) {
            notices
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
                            await editing.discardConflict(conflict, restoringWith: model.taskSyncService)
                            await model.load()
                        }
                    }
                )
            }
            #if os(macOS)
            if model.hasSources {
                PIMListHeader(title: listTitle, count: model.visibleTasks.count { !$0.isCompleted }) { viewOptions }
            }
            #endif
            TimelineView(.everyMinute) { context in
                content(at: context.date)
            }
            completionUndo(fromDetail: false)
        }
        .toolbar {
            if model.hasSources { toolbarContent.macFlatToolbarItems() }
            #if os(macOS)
            if let onDismiss {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Done", bundle: .module), action: onDismiss)
                }
            }
            #endif
        }
    }

    @ViewBuilder
    private func content(at now: Date) -> some View {
        let sections = model.sections(at: now, calendar: calendar)
        if model.isLoading, model.tasks.isEmpty {
            PIMLoadingState(title: String(localized: "loading.tasks", defaultValue: "Loading tasks…", bundle: .module))
        } else if !model.hasSources {
            PIMNoSourcesView(
                kind: .tasks,
                symbol: "checklist",
                onOpenSettings: onOpenSettings
            )
        } else if sections.isEmpty {
            PIMEmptyState(
                symbol: "checklist",
                title: String(localized: "No open tasks", bundle: .module),
                message: model.selectedCollectionID == nil
                    ? nil : String(localized: "This list is empty.", bundle: .module),
                searchText: model.searchText,
                newTitle: canAddTask ? String(localized: "New Task", bundle: .module) : nil,
                onNew: { Task { await presentNewTask() } },
                onSync: model.canSyncAny ? { Task { await syncNowWithReplay() } } : nil
            )
        } else {
            TasksListView(
                sections: sections,
                selectedTaskID: Bindable(model).selectedTaskID.showingPIMDetail(in: $preferredCompactColumn),
                onToggleCompleted: { task in Task { await changeCompletion(task) } },
                canEdit: { editing?.canEdit($0) == true },
                listTitle: { origin(of: $0) },
                now: now
            )
            #if os(iOS)
            .refreshable { await syncNowWithReplay() }
            #endif
        }
    }

    /// Where a task is saved, when that is not the same for every row.
    private func origin(of task: PIMTask) -> String? {
        if model.groupsByList {
            return Set(model.allCollections.map(\.sourceID)).count > 1 ? model.source(for: task)?.displayName : nil
        }
        return model.selectedCollectionID == nil && model.allCollections.count > 1 ? model.listTitle(for: task) : nil
    }

    @ViewBuilder
    private func completionUndo(fromDetail: Bool) -> some View {
        if let change = lastCompletion, change.fromDetail == fromDetail,
           model.task(id: change.after.rowID) == change.after, editing?.canEdit(change.after) == true {
            let title = change.after.title ?? String(localized: "Untitled task", bundle: .module)
            BrevToast(
                message: change.after.isCompleted
                    ? String(localized: "Completed task “\(title)”", bundle: .module)
                    : String(localized: "Reopened task “\(title)”", bundle: .module),
                actionTitle: String(localized: "Undo", bundle: .module),
                onAction: { Task { await changeCompletion(change.after, restoring: change.before) } },
                onDismiss: { lastCompletion = nil }
            )
            .disabled(changingCompletion)
            .padding(BrevSpacing.sm)
        }
    }

    private func changeCompletion(_ task: PIMTask, restoring previous: PIMTask? = nil, fromDetail: Bool = false) async {
        guard let editing, !editing.isSaving, !changingCompletion,
              editing.canEdit(task), model.task(id: task.rowID) == task else { return }
        changingCompletion = true
        defer { changingCompletion = false }
        do {
            if let previous {
                _ = try await editing.undoCompletion(of: task, restoring: previous)
                lastCompletion = nil
            } else {
                _ = try await editing.toggleCompleted(task)
            }
            await model.load()
            if previous == nil, let updated = model.task(id: task.rowID), updated.isCompleted != task.isCompleted {
                lastCompletion = (task, updated, fromDetail)
            }
        } catch {
            // The editing model carries the displayable error.
        }
    }

    // MARK: - Detail column

    @ViewBuilder
    private var detailColumn: some View {
        if let task = model.task(id: model.selectedTaskID) {
            let source = model.source(for: task)
            let collection = model.collection(for: task)
            PIMDetailEditor(
                source: source,
                collection: collection,
                canAuthor: editing?.canAuthor == true,
                canEdit: editing?.canEdit(task) == true,
                openEditor: { await presentEditor(for: task) }
            ) { onEdit in
                TaskDetailView(
                    task: task,
                    collection: collection,
                    source: source,
                    onEdit: onEdit,
                    onDelete: deleteAction(for: task),
                    onToggleCompleted: editing?.canEdit(task) == true ? {
                        _ = Task { await changeCompletion(task, fromDetail: true) }
                    } : nil,
                    isPendingSync: editing?.isPendingSync(task.id) ?? false
                )
                .safeAreaInset(edge: .bottom) { completionUndo(fromDetail: true) }
            }
            .id(task.rowID)
        } else {
            TimelineView(.everyMinute) { context in
                TasksOverview(
                    title: listTitle,
                    counts: .init(tasks: model.visibleTasks, now: context.date, calendar: calendar),
                    onNewTask: canAddTask ? { _ = Task { await presentNewTask() } } : nil
                )
            }
        }
    }

    private var canAddTask: Bool {
        guard let editing else { return false }
        return editing.canAuthor && editing.defaultTarget != nil
    }

    /// The chosen list, or all of them.
    private var listTitle: String {
        selectedListName ?? String(localized: "All tasks", bundle: .module)
    }

    private var selectedListName: String? {
        model.allCollections.first { $0.id == model.selectedCollectionID }?.displayName
    }

    /// The bar on iPhone and iPad names the chosen list, so it is clear why some tasks are missing.
    private var navigationTitle: String {
        #if os(iOS)
        if let selectedListName { return selectedListName }
        #endif
        return String(localized: "Tasks", bundle: .module)
    }

    #if os(macOS)
    private var viewOptions: some View {
        Menu {
            Picker(String(localized: "Group by", bundle: .module), selection: Bindable(model).groupsByList) {
                Text("Due date", bundle: .module).tag(false)
                Text("List", bundle: .module).tag(true)
            }
            .pickerStyle(.inline)
            Toggle(String(localized: "Show completed tasks", bundle: .module), isOn: Bindable(model).showsCompleted)
        } label: {
            Image(systemName: "line.3.horizontal.decrease")
                .foregroundStyle(theme.textSecondary.color)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(String(localized: "View options", bundle: .module))
        .accessibilityLabel(String(localized: "View options", bundle: .module))
    }
    #endif

    /// Delete requires an existing grant, even when Edit can request one.
    private func deleteAction(for task: PIMTask) -> (() -> Void)? {
        guard let editing, editing.canEdit(task) else { return nil }
        return {
            Task { await delete(task) }
        }
    }

    /// Refreshes writable targets before presenting so the picker never
    /// offers a stale (or misses a newly enabled) task list.
    private func presentEditor(for task: PIMTask) async {
        await editing?.load()
        guard !Task.isCancelled, let current = model.task(id: model.selectedTaskID),
              current.rowID == task.rowID, editing?.canEdit(current) == true else { return }
        editorRequest = .edit(current)
    }

    private func presentNewTask() async {
        await editing?.load()
        editorRequest = .create
    }

    private func delete(_ task: PIMTask) async {
        do {
            try await editing?.delete(task)
            model.selectedTaskID = nil
            await model.load()
        } catch {
            // The editing model carries the displayable error.
        }
    }

    @ViewBuilder
    private func editorSheet(
        for request: EditorRequest,
        editing: TasksEditingModel
    ) -> some View {
        let onSaved: () async -> Void = {
            await editing.load()
            await model.load()
        }
        switch request {
        case .create:
            TaskEditorView(
                model: editing,
                onSaved: onSaved,
                onClose: { editorRequest = nil }
            )
        case .edit(let task):
            TaskEditorView(
                model: editing,
                task: task,
                onSaved: onSaved,
                onClose: { editorRequest = nil }
            )
        }
    }

    // MARK: - Banners

    private func syncNowWithReplay() async {
        await editing?.replayPendingWrites()
        await model.syncAll()
    }

    private var notices: some View {
        PIMNotices(
            isOutOfDate: !model.staleSources.isEmpty || model.hasRetainedCache,
            lastSyncAt: model.lastSyncAt,
            syncFailures: PIMProblem.syncFailures(of: model.sources, lastSyncAt: model.lastSyncAt),
            onSync: model.canSyncAny ? { Task { await syncNowWithReplay() } } : nil,
            errors: [model.lastError, editing?.lastError],
            linkNotice: model.deepLinkNotice,
            onDismissLinkNotice: model.dismissDeepLinkNotice
        )
    }

    // MARK: - Toolbar

    #if os(iOS)
    private var completedToggle: some View {
        Toggle(String(localized: "Completed", bundle: .module), isOn: Bindable(model).showsCompleted)
            .accessibilityLabel(String(localized: "Show completed tasks", bundle: .module))
    }
    #endif

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        #if os(iOS)
        if !model.allCollections.isEmpty || !model.tasks.isEmpty {
            ToolbarItem(placement: .secondaryAction) {
                Menu {
                    Picker(String(localized: "Group by", bundle: .module), selection: Bindable(model).groupsByList) {
                        Text("Due date", bundle: .module).tag(false)
                        Text("List", bundle: .module).tag(true)
                    }
                    .pickerStyle(.inline)
                    completedToggle
                    Divider()
                    Button {
                        model.selectedCollectionID = nil
                    } label: {
                        if model.selectedCollectionID == nil {
                            Label(
                                String(
                                    localized: "All lists",
                                    bundle: .module
                                ),
                                systemImage: "checkmark"
                            )
                        } else {
                            Text(String(
                                localized: "All lists",
                                bundle: .module
                            ))
                        }
                    }
                    ForEach(model.allCollections) { collection in
                        Button {
                            model.selectedCollectionID = collection.id
                        } label: {
                            if model.selectedCollectionID == collection.id {
                                Label(
                                    collection.displayName,
                                    systemImage: "checkmark"
                                )
                            } else {
                                Text(collection.displayName)
                            }
                        }
                    }
                } label: {
                    Label(
                        String(localized: "Filter", bundle: .module),
                        systemImage: "line.3.horizontal.decrease.circle"
                    )
                }
                .accessibilityLabel(
                    String(
                        localized: "Filter by list",
                        bundle: .module
                    )
                )
            }
        }
        #endif
        if canAddTask {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    Task { await presentNewTask() }
                } label: {
                    Label(
                        String(
                            localized: "New Task",
                            bundle: .module
                        ),
                        systemImage: "plus"
                    )
                }
                .help(String(localized: "New Task", bundle: .module))
                .accessibilityLabel(
                    String(localized: "newTask.lower", bundle: .module)
                )
            }
        }
        PIMSyncItem {
            PIMSyncButton(
                label: String(localized: "Sync Tasks Now", bundle: .module),
                canSync: model.canSyncAny, syncing: !model.syncingSourceIDs.isEmpty,
                action: syncNowWithReplay
            )
        }
    }
}
