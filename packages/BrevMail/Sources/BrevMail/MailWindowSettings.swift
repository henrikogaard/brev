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
import BrevDesign
import BrevSettings
import SwiftUI

/// Opens Settings inside a mail window.
///
/// The app keeps one. A window takes part while it shows someone's mail, through
/// `settingsInMailWindow(_:content:)`.
@MainActor
public final class MailWindowSettings {
    private let workspaces = NSHashTable<BrevWorkspace>.weakObjects()

    /// Creates a registry that no window takes part in yet.
    public init() {}

    fileprivate func add(_ workspace: BrevWorkspace) {
        workspaces.add(workspace)
    }

    /// Shows Settings in the mail window in front, and brings that window forward.
    /// - Parameters:
    ///   - section: The page to open. Without one, Settings opens where someone left it.
    ///   - isClosingAlert: Whether a button in an alert on that window asks for it.
    /// - Returns: False when no mail window can: none is open, or the one in front has a
    ///   sheet, an editor or a docked reply. Settings then needs a window of its own.
    public func open(_ section: SettingsSection? = nil, isClosingAlert: Bool = false) -> Bool {
        guard let workspace = frontWorkspace, let window = workspace.window,
              window.attachedSheet == nil || isClosingAlert,
              workspace.route.openSettings(section) else { return false }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        return true
    }

    private var frontWorkspace: BrevWorkspace? {
        let open = workspaces.allObjects.filter { $0.window.map { $0.isVisible || $0.isMiniaturized } ?? false }
        for window in NSApplication.shared.orderedWindows {
            if let workspace = open.first(where: { $0.window === window }) { return workspace }
        }
        return open.first
    }
}

public extension View {
    /// Lets this mail window show Settings in place of its panes. Apply it inside `brevWorkspace`.
    /// - Parameters:
    ///   - windows: The app's registry, which picks the window for a request from a menu.
    ///   - content: Settings for the given host, following the links set on the binding.
    func settingsInMailWindow(
        _ windows: MailWindowSettings,
        content: @escaping @MainActor (SettingsHost, Binding<SettingsSection?>) -> SettingsView
    ) -> some View {
        modifier(MailWindowSettingsModifier(windows: windows, content: content))
    }
}

private struct MailWindowSettingsModifier: ViewModifier {
    @Environment(\.brevWorkspace) private var workspace
    let windows: MailWindowSettings
    let content: @MainActor (SettingsHost, Binding<SettingsSection?>) -> SettingsView

    func body(content mail: Content) -> some View {
        workspace?.settings = { [content, weak workspace] in
            guard let workspace else { return AnyView(EmptyView()) }
            return AnyView(MailWindowSettingsScreen(workspace: workspace, content: content))
        }
        return mail
            .background {
                MacWindowReader { [weak workspace] in workspace?.window = $0 }
            }
            .onAppear {
                if let workspace { windows.add(workspace) }
            }
    }
}

/// Settings in the columns of the mail window: the sidebar and the section switcher keep
/// their place, and the page takes the room of the list and the reader.
private struct MailWindowSettingsScreen: View {
    let workspace: BrevWorkspace
    let content: @MainActor (SettingsHost, Binding<SettingsSection?>) -> SettingsView

    var body: some View {
        @Bindable var route = workspace.route
        content(
            SettingsHost(
                backTitle: route.sectionBehindSettings.title,
                back: { [route] in route.open(route.sectionBehindSettings) },
                lastPlace: workspace.lastSettingsPlace,
                sidebarColumn: { AnyView(Self.sidebarColumn($0)) },
                detailColumn: { AnyView(Self.detailColumn($0)) }
            ),
            $route.settingsRequest
        )
        // As in Mail: the system's own rule turns white in the main window.
        .overlayPreferenceValue(ReaderEdgeKey.self) { edge in
            if let edge { ReaderSplitHairline(edge: edge) }
        }
    }

    private static func sidebarColumn(_ sidebar: AnyView) -> some View {
        sidebar
            .padding(.bottom, BrevSectionSwitcher.desktopHeight)
            .brevMacSidebarPaneSurface()
            .workspaceDockBoundary(visible: true)
            // Without the list there is no way to another page, so it always stays.
            .toolbar(removing: .sidebarToggle)
            .brevMailPaneColumnWidth(MailPaneColumnWidthPolicy.macSidebar)
    }

    private static func detailColumn(_ page: AnyView) -> some View {
        page
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(BrevSplitViewColumnTransparencyFixer())
            .anchorPreference(key: ReaderEdgeKey.self, value: .bounds) { $0 }
            .toolbar { emptyToolbar }
    }

    /// Settings has no toolbar buttons. A window without any gets a lower title bar,
    /// so the window's own buttons would jump each time Settings opens or closes.
    private static var emptyToolbar: some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Color.clear.frame(width: 1, height: 1).accessibilityHidden(true)
        }
        .macFlatToolbarItems()
    }
}
#endif
