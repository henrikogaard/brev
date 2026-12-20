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
    @Environment(\.brevTheme) private var theme

    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text("Done", bundle: .module)
                .foregroundStyle(theme.textPrimary.color)
        }
    }
}

/// On a phone's vertical toolbar, Sync occupies the slot Mail uses for Back.
struct PIMSyncItem<Content: View>: ToolbarContent {
    var prominent = false
    @ViewBuilder let content: () -> Content

    #if os(iOS)
    @Environment(\.hasVerticalToolbar) private var vertical
    #endif

    var body: some ToolbarContent {
        #if os(iOS)
        ToolbarItem(placement: vertical ? .topBarLeading : (prominent ? .primaryAction : .secondaryAction)) {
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
        .accessibilityLabel(label)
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
    #endif
}

/// A disconnected cover needs one full-width setup page with its notices and
/// Settings action. Once connected, Done belongs to the detail toolbar and
/// also to the list when it is the only page visible on a compact display.
struct PIMNavigation<ListColumn: View, Detail: View>: View {
    @Binding var columnVisibility: NavigationSplitViewVisibility
    @Binding var preferredCompactColumn: NavigationSplitViewColumn
    let layout: PIMColumnLayout
    let hasSources: Bool
    @Binding var searchText: String
    let searchPrompt: String
    let onDismiss: (() -> Void)?
    var selection: Binding<String?> = .constant(nil)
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

    private var adaptiveColumns: some View {
        GeometryReader { proxy in
            let showDetail = selection.wrappedValue != nil && preferredCompactColumn == .detail
            let directory = layout != .calendarGrid
            let wide = proxy.size.width >= 760
            let showList = !showDetail || (wide && (!directory || columnVisibility != .detailOnly))
            let detailWidth = directory
                ? min(560, proxy.size.width * 0.48)
                : min(390, max(320, proxy.size.width / 3))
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
                            .navigationBarTitleDisplayMode(.inline)
                            .toolbar {
                                ToolbarItem(placement: .topBarLeading) {
                                    Button {
                                        // Close also clears the ID so the same deep link can reopen it.
                                        selection.wrappedValue = nil
                                        preferredCompactColumn = .sidebar
                                        columnVisibility = .all
                                    } label: {
                                        Label(String(localized: "Close", bundle: .module), systemImage: "xmark")
                                    }
                                }
                                if directory, wide {
                                    ToolbarItem(placement: .topBarLeading) {
                                        Button { columnVisibility = showList ? .detailOnly : .all } label: {
                                            Label(showList ? String(localized: "Hide Sidebar", bundle: .module)
                                                : String(localized: "Show Sidebar", bundle: .module),
                                                systemImage: "sidebar.left")
                                        }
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

    var body: some View {
        GeometryReader { proxy in
            let inset = workspace == nil ? 0 : BrevSectionSwitcher.desktopHeight
            if hasSources {
                NavigationSplitView(columnVisibility: $columnVisibility, preferredCompactColumn: $preferredCompactColumn) {
                    list()
                        .scrollContentBackground(.hidden)
                        .padding(.bottom, inset)
                        .brevMailPaneSurface(.content)
                        .workspaceDockBoundary(visible: columnVisibility != .detailOnly)
                        .brevMailPaneColumnWidth(layout.widths(in: proxy.size.width))
                } detail: {
                    detail()
                        .padding(.bottom, columnVisibility == .detailOnly ? inset : 0)
                        .background(BrevSplitViewColumnTransparencyFixer())
                }
                .searchable(
                    text: $searchText,
                    placement: columnVisibility == .detailOnly ? .automatic : .sidebar,
                    prompt: searchPrompt
                )
            } else {
                // A hidden split still publishes its sidebar toggle and animates
                // the divider during refresh. Setup has only one pane.
                list()
            }
        }
    }
    #endif
}

extension View {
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
