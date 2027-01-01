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

import BrevDesign
import BrevThemes
import SwiftUI

extension Binding where Value == String? {
    /// Back keeps the selection. Tapping the same row again still needs to push detail.
    func showingPIMDetail(in column: Binding<NavigationSplitViewColumn>) -> Self {
        Binding(get: { wrappedValue }, set: { id in
            wrappedValue = id
            if id != nil { column.wrappedValue = .detail }
        })
    }
}

/// The navigation-bar Done button the Calendar, Contacts and Tasks covers
/// share on iOS (audit findings P1 and P2).
///
/// It sits at the trailing end like the Settings sheet's Done, and uses the
/// primary text colour so it passes contrast on every theme; the tint
/// accent did not.
struct PIMDoneButton: View {
    let action: () -> Void

    var body: some View {
        Button(String(localized: "Done", bundle: .module), action: action)
    }
}

/// On a phone's vertical toolbar, Sync occupies the slot Mail uses for Back.
struct PIMSyncItem<Content: View>: ToolbarContent {
    @ViewBuilder let content: () -> Content

    #if os(iOS)
    @Environment(\.hasVerticalToolbar) private var vertical
    #endif

    var body: some ToolbarContent {
        #if os(iOS)
        ToolbarItem(placement: vertical ? .topBarLeading : .secondaryAction) {
            content()
        }
        #else
        ToolbarItem(placement: .primaryAction) { content() }
        #endif
    }
}

#if os(iOS)
extension EnvironmentValues {
    var hasVerticalToolbar: Bool {
        #if compiler(>=6.4.1)
        if #available(iOS 27.1, *) { return toolbarVerticalEdge != nil }
        #endif
        return false
    }
}
#endif

/// Give Sync the same toolbar slot and footprint in every organizer.
struct PIMSyncButton: View {
    let label: String
    let canSync: Bool
    let syncing: Bool
    let action: () async -> Void

    var body: some View {
        Button {
            Task { await action() }
        } label: {
            if syncing {
                ProgressView().controlSize(.small)
            } else {
                Label(String(localized: "Sync Now", bundle: .module), systemImage: "arrow.triangle.2.circlepath")
            }
        }
        .disabled(!canSync)
        .help(label)
        .accessibilityLabel(label)
        .brevBarButton()
    }
}

/// Grids need seven readable days. Lists share more of the window with
/// the selected record. Keep native split-view resizing within both ranges.
enum PIMColumnLayout {
    case calendarGrid, agenda, contacts, tasks

    #if os(macOS)
    func widths(in width: CGFloat) -> MailPaneColumnWidth {
        switch self {
        case .calendarGrid:
            let detail = min(480, max(340, width * 0.30))
            return MailPaneColumnWidth(
                minimum: max(300, width - max(400, width * 0.34)),
                ideal: max(300, width - detail),
                maximum: max(300, width - 320)
            )
        case .agenda, .contacts, .tasks:
            return MailPaneColumnWidth(
                minimum: 300,
                ideal: min(480, max(300, width * 0.38)),
                maximum: max(300, min(560, width - 360, width * 0.46))
            )
        }
    }

    /// Whether the calendars, groups or lists fit beside the list and the details.
    /// In a narrower window they stay behind the sidebar button.
    func fitsSidebar(in width: CGFloat) -> Bool {
        width >= (self == .calendarGrid ? 1180 : 900)
    }
    #else
    /// The width of the pane beside the list or the grid. The agenda is narrow, so the days
    /// beside it get the rest.
    func detailWidth(in width: CGFloat) -> CGFloat {
        switch self {
        case .calendarGrid: min(390, max(320, width / 3))
        case .agenda: width - min(440, width * 0.42)
        case .contacts, .tasks: min(560, width * 0.48)
        }
    }
    #endif
}

/// A disconnected cover needs one full-width setup page with its notices and
/// Settings action. Once connected, Done belongs to the detail toolbar and
/// also to the list when it is the only page visible on a compact display.
struct PIMNavigation<Sidebar: View, ListColumn: View, Detail: View>: View {
    @Binding var columnVisibility: NavigationSplitViewVisibility
    @Binding var preferredCompactColumn: NavigationSplitViewColumn
    let layout: PIMColumnLayout
    let hasSources: Bool
    @Binding var searchText: String
    let searchPrompt: String
    let onDismiss: (() -> Void)?
    var selection: Binding<String?> = .constant(nil)
    /// The Mac's leading column with calendars, groups or lists. iOS keeps them in a menu.
    @ViewBuilder let sidebar: () -> Sidebar
    @ViewBuilder let list: () -> ListColumn
    @ViewBuilder let detail: () -> Detail

    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.brevTheme) private var theme

    @Environment(\.organizerHinge) private var hinge
    @State private var searchPresented = false
    @FocusState private var searchFocused: Bool

    var body: some View {
        if !hasSources {
            NavigationStack {
                list()
                    .workspaceColumnDock(visible: onDismiss == nil)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar { done }
            }
        } else if usesAdaptiveColumns {
            adaptiveColumns
        } else if let division = hinge.organizerDivision {
            // An automatic split can collapse to an empty detail or span the fold.
            MailHingePanes(division: division, editor: .constant(nil), showsDrawer: Binding(
                get: { preferredCompactColumn != .detail },
                set: { preferredCompactColumn = $0 ? .sidebar : .detail }
            )) {
                NavigationStack {
                    searchableList
                }
            } reader: {
                detail().toolbar { done }
            }
        } else {
            NavigationSplitView(columnVisibility: $columnVisibility, preferredCompactColumn: $preferredCompactColumn) {
                searchableList
                    .navigationSplitViewColumnWidth(
                        min: 300, ideal: layout == .calendarGrid ? 460 : 340,
                        max: layout == .calendarGrid ? 760 : 460
                    )
                    .toolbar {
                        if horizontalSizeClass == .compact { done }
                    }
            } detail: {
                detail().toolbar { done }
            }
            .navigationSplitViewStyle(.balanced)
        }
    }

    /// A flat Duo has a zero-width divider or a portrait drawer. A raised hinge
    /// must keep both columns in their own physical panes.
    private var usesAdaptiveColumns: Bool {
        guard let split = hinge.organizerDivision else { return horizontalSizeClass == .regular }
        return layout == .calendarGrid && (hinge.isFlatPortrait || (split.orientation == .vertical && split.frame.width == 0))
    }

    /// From here a list and an overview both have room, as on every iPad in landscape.
    private static var overviewWidth: CGFloat { 1000 }

    private var adaptiveColumns: some View {
        GeometryReader { proxy in
            let hasSelection = selection.wrappedValue != nil && preferredCompactColumn == .detail
            let directory = layout != .calendarGrid
            let wide = proxy.size.width >= 760
            // A list on its own leaves most of a landscape iPad empty.
            let showsOverview = !hasSelection && directory && proxy.size.width >= Self.overviewWidth
            let showDetail = hasSelection || showsOverview
            let showList = !hasSelection || (wide && (!directory || columnVisibility != .detailOnly))
            let detailWidth = layout.detailWidth(in: proxy.size.width)
            HStack(spacing: 0) {
                if showList {
                    NavigationStack {
                        searchableList
                            .navigationBarTitleDisplayMode(.inline)
                            .toolbar { done }
                    }
                }
                if showDetail {
                    if showList { Divider() }
                    NavigationStack {
                        detail()
                            .workspaceColumnDock(visible: !showList && onDismiss == nil)
                            .navigationBarTitleDisplayMode(.inline)
                            .toolbar {
                                if hasSelection {
                                    ToolbarItem(placement: .topBarLeading) {
                                        Button {
                                            // Close also clears the ID so the same deep link can reopen it.
                                            selection.wrappedValue = nil
                                            preferredCompactColumn = .sidebar
                                            columnVisibility = .all
                                        } label: {
                                            Label(String(localized: "Close", bundle: .module), systemImage: "xmark")
                                        }
                                        .brevBarButton()
                                    }
                                }
                                if hasSelection, directory, wide {
                                    ToolbarItem(placement: .topBarLeading) {
                                        Button { columnVisibility = showList ? .detailOnly : .all } label: {
                                            Label(showList ? String(localized: "Hide Sidebar", bundle: .module)
                                                : String(localized: "Show Sidebar", bundle: .module),
                                                systemImage: "sidebar.left")
                                        }
                                        .brevBarButton()
                                    }
                                }
                                if !showList { done }
                            }
                    }
                    .frame(width: showList ? detailWidth : nil)
                }
            }
        }
    }

    private var searchableList: some View {
        let toolbar = WorkspaceSearchToolbar(
            organizer: true,
            isPhone: layout == .calendarGrid || hinge.organizerDivision != nil ||
                (horizontalSizeClass == .compact && UIDevice.current.userInterfaceIdiom == .phone)
        )
        return list()
            .scrollContentBackground(.hidden)
            .frame(maxWidth: usesAdaptiveColumns && layout != .calendarGrid ? 760 : .infinity)
            .frame(maxWidth: .infinity)
            .workspaceColumnDock(visible: onDismiss == nil)
            .brevMailPaneSurface(.content)
            .searchable(
                text: $searchText, isPresented: $searchPresented, placement: toolbar.placement,
                prompt: Text(searchPrompt).foregroundStyle(theme.textSecondary.color)
            )
            .mailSearchFocus($searchFocused)
            .onChange(of: hinge.isFlatPortrait && preferredCompactColumn == .detail) { _, hidden in
                if hidden { searchFocused = false }
            }
            .modifier(toolbar)
            .preference(key: WorkspaceSearchPresented.self, value: toolbar.isPhone && searchPresented)
            .toolbarColorScheme(theme.mode.colorScheme, for: .navigationBar)
            .environment(\.colorScheme, theme.mode.colorScheme)
    }

    @ToolbarContentBuilder
    private var done: some ToolbarContent {
        if let onDismiss {
            ToolbarItem(placement: .topBarTrailing) {
                PIMDoneButton(action: onDismiss)
            }
        }
    }
    #else
    @Environment(\.brevWorkspace) private var workspace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// The user's choice for all three windows.
    @BrevPreference("organizerSidebarHidden") private var sidebarHidden = false
    /// Opened by hand in a window that is too narrow to start with it.
    @State private var showsSidebarInNarrowWindow = false
    /// Whether the sidebar fits, once the columns have followed the window's width.
    @State private var settledFits: Bool?
    @State private var searchFocusRequest = 0

    var body: some View {
        GeometryReader { proxy in
            if hasSources {
                let fits = layout.fitsSidebar(in: proxy.size.width)
                columns(
                    width: proxy.size.width, showsSidebar: fits ? !sidebarHidden : showsSidebarInNarrowWindow, fits: fits
                )
                .onChange(of: fits, initial: true) {
                    settledFits = nil
                    showsSidebarInNarrowWindow = false
                }
                .task(id: fits) {
                    try? await Task.sleep(for: .milliseconds(400))
                    if !Task.isCancelled { settledFits = fits }
                }
            } else {
                // A hidden split still publishes its sidebar toggle and animates
                // the divider during refresh. Setup has only one pane.
                list()
            }
        }
    }

    /// Saves what the user chose with the sidebar button or the View menu.
    ///
    /// The split view also reports the columns it had before when the window crosses the
    /// limit. That is not a choice. It may call an older binding too, so this reads the
    /// current state and takes nothing from the view that made the binding.
    private func chooseSidebar(shown: Bool) {
        guard let fits = settledFits else { return }
        if fits {
            sidebarHidden = !shown
        } else {
            showsSidebarInNarrowWindow = shown
        }
    }

    /// The same three columns as Mail, so the switcher and the list keep their place
    /// when the window changes between Mail and an organizer.
    private func columns(
        width: CGFloat,
        showsSidebar: Bool,
        fits: Bool
    ) -> some View {
        let sidebarWidth = MailPaneColumnWidthPolicy.macSidebar
        let inset = workspace == nil ? 0 : BrevSectionSwitcher.desktopHeight
        return NavigationSplitView(
            columnVisibility: Binding(
                get: { showsSidebar ? .all : .doubleColumn },
                // `.automatic` counts as equal to `.doubleColumn`, so only `.all` means shown.
                set: { chooseSidebar(shown: $0 == .all) }
            ),
            preferredCompactColumn: $preferredCompactColumn
        ) {
            sidebar()
                .padding(.bottom, inset)
                .brevMacSidebarPaneSurface()
                .workspaceDockBoundary(visible: showsSidebar)
            #if compiler(>=6.2)
                .toolbar { sidebarToggle(in: showsSidebar, isShown: true, fits: fits) }
            #endif
                .modifier(MacSystemSidebarToggleRemoval())
                .brevMailPaneColumnWidth(sidebarWidth)
        } content: {
            VStack(spacing: 0) {
                BrevSearchField(text: $searchText, prompt: searchPrompt, focusRequestID: searchFocusRequest)
                    .frame(maxWidth: layout == .calendarGrid ? 360 : .infinity)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, BrevSpacing.lg)
                    .padding(.vertical, BrevSpacing.sm)
                list()
            }
            .scrollContentBackground(.hidden)
            .padding(.bottom, showsSidebar ? 0 : inset)
            .background { findShortcut }
            .brevMailPaneSurface(.content)
            .workspaceDockBoundary(visible: !showsSidebar)
            #if compiler(>=6.2)
                .toolbar { sidebarToggle(in: !showsSidebar, isShown: false, fits: fits) }
            #endif
                .brevMailPaneColumnWidth(layout.widths(in: width - (showsSidebar ? sidebarWidth.ideal : 0)))
        } detail: {
            VStack(spacing: 0) {
                if selection.wrappedValue != nil { backButton }
                detail()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(BrevWindowSurfaceBackground(role: .content).ignoresSafeArea())
            .background(BrevSplitViewColumnTransparencyFixer())
            .anchorPreference(key: ReaderEdgeKey.self, value: .bounds) { $0 }
        }
        // As in Mail: the system's own rule turns white in the main window.
        .overlayPreferenceValue(ReaderEdgeKey.self) { edge in
            if let edge {
                ReaderSplitHairline(edge: edge)
            }
        }
    }

    #if compiler(>=6.2)
    /// Mail's flat sidebar button in place of the system's glass one: at the trailing edge
    /// of the sidebar's toolbar, or first in the list's while the sidebar is hidden.
    @ToolbarContentBuilder
    private func sidebarToggle(in column: Bool, isShown: Bool, fits: Bool) -> some ToolbarContent {
        if #available(macOS 26.0, *) {
            if column {
                if isShown { ToolbarSpacer(.flexible, placement: .primaryAction) }
                ToolbarItem(placement: .primaryAction) {
                    let title = MailRootSidebarTogglePolicy.title(isSidebarHidden: !isShown)
                    Button {
                        withAnimation(reduceMotion ? nil : .default) {
                            if fits { sidebarHidden = isShown } else { showsSidebarInNarrowWindow = !isShown }
                        }
                    } label: {
                        Label(title, systemImage: MailRootSidebarTogglePolicy.symbolName)
                            .labelStyle(.iconOnly)
                    }
                    .help(title)
                }
                .sharedBackgroundVisibility(.hidden)
            }
        }
    }
    #endif

    /// Returns to what the pane showed before something was selected: the week, the chosen day,
    /// the tasks by due date or the birthdays. iPad has Close here. Escape does the same, but
    /// clears a search first.
    private var backButton: some View {
        BrevButton("Back", systemImage: "chevron.left", style: .tertiary, size: .compact, bundle: .module) {
            selection.wrappedValue = nil
        }
        .keyboardShortcut(searchText.isEmpty ? .cancelAction : nil)
        .frame(maxWidth: PIMDetailLayout.width, alignment: .leading)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, BrevSpacing.xl)
        .padding(.top, BrevSpacing.sm)
    }

    /// Command-F goes to the search field, as in other Mac apps.
    private var findShortcut: some View {
        Button { searchFocusRequest += 1 } label: { Color.clear }
            .buttonStyle(.plain)
            .keyboardShortcut("f")
            .accessibilityHidden(true)
    }
    #endif
}

extension ToolbarContent {
    /// Flat icons on the Mac, as in Mail's toolbar, without the glass macOS 26 puts behind them.
    @ToolbarContentBuilder
    func macFlatToolbarItems() -> some ToolbarContent {
        #if os(macOS) && compiler(>=6.2)
        if #available(macOS 26.0, *) {
            sharedBackgroundVisibility(.hidden)
        } else {
            self
        }
        #else
        self
        #endif
    }
}

extension View {
    /// Lines up a section heading in a Mac list with the search field and the title above.
    @ViewBuilder
    func pimSectionHeadingInset() -> some View {
        #if os(macOS)
        padding(.horizontal, BrevSpacing.sm)
        #else
        self
        #endif
    }

    /// Themes an editor sheet presented from a PIM cover the way every other
    /// iOS sheet is themed. macOS editors keep their current presentation.
    @ViewBuilder
    func pimEditorSheetAppearance(_ theme: BrevTheme) -> some View {
        #if os(iOS)
        brevSheetAppearance(theme)
        #else
        self
        #endif
    }
}
