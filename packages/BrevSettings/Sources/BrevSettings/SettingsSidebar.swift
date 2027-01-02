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
import BrevPlugins
import BrevThemes
import SwiftUI

/// The pages of Settings beside the one on screen, on the Mac and on iPad.
/// While someone searches, what was found takes the place of the pages.
struct SettingsSidebar: View {
    @Environment(\.brevTheme) private var theme
    @Bindable var navigation: SettingsNavigationState
    let accounts: [BrevAccount]
    let extensionPages: [RegisteredContribution]
    #if os(macOS)
    /// Leads back to the section Settings was opened from.
    var backTitle: String?
    var back: (@MainActor () -> Void)?
    @State private var searchFocusRequest = 0
    #endif

    var body: some View {
        #if os(macOS)
        VStack(alignment: .leading, spacing: 0) {
            if let backTitle, let back {
                SettingsSidebarBackButton(title: backTitle, action: back)
                    .padding(.horizontal, BrevSpacing.sm)
            }
            BrevSearchField(
                text: $navigation.searchText,
                prompt: String(localized: "Search Settings", bundle: .module),
                focusRequestID: searchFocusRequest
            )
            .padding(.horizontal, BrevSpacing.md)
            .padding(.vertical, BrevSpacing.sm)
            list
        }
        // The arrows while the list has the keyboard.
        .onKeyPress(keys: [.upArrow, .downArrow]) { press in
            step(press.key == .downArrow ? 1 : -1) ? .handled : .ignored
        }
        // The keys typed in the search field, and Escape anywhere in the window.
        .background(SettingsSearchKeyMonitor { handle($0) })
        #else
        list
            .searchable(
                text: $navigation.searchText,
                placement: .sidebar,
                prompt: String(localized: "Search Settings", bundle: .module)
            )
            .brevSearchHint()
            .settingsScrollEdgeChrome()
        #endif
    }

    private var list: some View {
        List {
            if isSearching {
                if results.isEmpty { SettingsSearchEmptyState() }
                ForEach(results) { result in
                    row(isSelected: isShowing(result)) {
                        SettingsSearchResultLabel(result: result)
                    } action: {
                        navigation.open(result)
                    }
                }
            } else {
                Section { pageRows(everydayMail: true) }
                Section { pageRows(everydayMail: false) }
                if !extensionPages.isEmpty { extensionRows }
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
    }

    private func pageRows(everydayMail: Bool) -> some View {
        ForEach(navigation.availability.visiblePages.filter { $0.isEverydayMail == everydayMail }) { page in
            row(isSelected: navigation.extensionPage == nil && navigation.place.page == page) {
                SettingsPageLabel(page: page)
            } action: {
                navigation.open(page)
            }
        }
    }

    private var extensionRows: some View {
        Section {
            ForEach(extensionPages) { page in
                row(isSelected: navigation.extensionPage == page) {
                    SettingsPageLabel(extensionPage: page)
                } action: {
                    navigation.open(page)
                }
            }
        } header: {
            Text("Extensions", bundle: .module)
                .brevFont(.footnote)
                .foregroundStyle(theme.textSecondary.color)
            #if os(macOS)
                .padding(.leading, BrevSpacing.sm)
            #endif
        }
    }

    private func row(
        isSelected: Bool,
        @ViewBuilder label: () -> some View,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) { label() }
            .buttonStyle(SettingsSidebarRowStyle(isSelected: isSelected))
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .listRowInsets(SettingsSidebarRowStyle.listInsets)
    }

    // MARK: - Search

    private var isSearching: Bool {
        !navigation.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var results: [SettingsSearchEntry] {
        SettingsSearch.results(
            for: navigation.searchText,
            in: SettingsSearch.entries(availability: navigation.availability, accounts: accounts)
        )
    }

    /// Whether the page on screen was opened from this result.
    private func isShowing(_ result: SettingsSearchEntry) -> Bool {
        navigation.extensionPage == nil
            && navigation.place == result.place
            && navigation.openedResult?.id == result.id
    }

    #if os(macOS)
    /// The arrows step through the results and open each. Return opens the best
    /// one unless a result is open already.
    private func handle(_ key: SettingsSearchKey) -> Bool {
        switch key {
        case .focus:
            searchFocusRequest += 1
        case .up, .down:
            return isSearching && step(key == .down ? 1 : -1)
        case .submit:
            guard isSearching, let best = results.first else { return false }
            if !results.contains(where: isShowing) { navigation.open(best) }
        case .leave:
            guard let back else { return false }
            back()
        }
        return true
    }

    /// Opens the page or result `offset` rows from the one on screen.
    private func step(_ offset: Int) -> Bool {
        if isSearching {
            let results = results
            guard !results.isEmpty else { return false }
            let next = results.firstIndex(where: isShowing).map { min(max($0 + offset, 0), results.count - 1) } ?? 0
            navigation.open(results[next])
        } else {
            let pages = navigation.availability.visiblePages
            guard let index = pages.firstIndex(of: navigation.place.page) else { return false }
            navigation.open(pages[min(max(index + offset, 0), pages.count - 1)])
        }
        return true
    }
    #endif
}

#if os(macOS)
/// Leads out of Settings, like the back button of a page.
private struct SettingsSidebarBackButton: View {
    @Environment(\.brevTheme) private var theme
    @State private var isHovered = false
    let title: String
    let action: @MainActor () -> Void

    var body: some View {
        Button { action() } label: {
            HStack(spacing: BrevSpacing.xs) {
                Image(systemName: "chevron.left").imageScale(.small)
                Text(verbatim: title)
            }
            .brevFont(.body, desktopSize: 14)
            .foregroundStyle(theme.semanticAccent.color)
            .padding(.horizontal, BrevSpacing.sm)
            .frame(minHeight: 28)
            .background(theme.textPrimary.color.opacity(isHovered ? 0.06 : 0), in: RoundedRectangle(
                cornerRadius: SettingsLayout.sidebarSelectionCornerRadius, style: .continuous
            ))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityLabel(String(localized: "Back to \(title)", bundle: .module))
        .help(String(localized: "Back to \(title)", bundle: .module))
    }
}
#endif

/// One height and one selection fill for every row in the sidebar.
private struct SettingsSidebarRowStyle: ButtonStyle {
    let isSelected: Bool

    /// The list insets its rows a few points more than the search field; the
    /// fill is pulled out so both share the same edges.
    static let listInsets: EdgeInsets = {
        #if os(macOS)
        EdgeInsets(top: 1, leading: -BrevSpacing.xs, bottom: 1, trailing: -BrevSpacing.xs)
        #else
        EdgeInsets(top: 1, leading: 0, bottom: 1, trailing: 0)
        #endif
    }()

    func makeBody(configuration: Configuration) -> some View {
        SettingsSidebarRow(isSelected: isSelected) { configuration.label }
    }
}

private struct SettingsSidebarRow<Label: View>: View {
    @BrevPreference(MailboxViewPreferenceKey.listDensity) private var densityRaw = MailboxListDensity.platformDefault.rawValue
    @Environment(\.brevTheme) private var theme
    @State private var isHovered = false
    let isSelected: Bool
    @ViewBuilder let label: Label

    private var density: MailboxListDensity { MailboxListDensity(rawValue: densityRaw) ?? .comfortable }

    var body: some View {
        label
            // The fill alone is nearly the sidebar's own colour in some themes.
            .fontWeight(isSelected ? .semibold : nil)
            .padding(.horizontal, BrevSpacing.sm)
            .padding(.vertical, density.desktopSpacing(BrevSpacing.xs))
            .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .leading)
            .background(fill, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .contentShape(Rectangle())
            .onHover { isHovered = $0 }
    }

    private var fill: Color {
        if isSelected { return theme.semanticAccent.color.opacity(theme.mode == .dark ? 0.28 : 0.16) }
        return theme.textPrimary.color.opacity(isHovered ? 0.05 : 0)
    }

    private var minHeight: CGFloat {
        #if os(iOS)
        BrevHitTarget.minimum
        #else
        26 + density.desktopSpacing(BrevSpacing.sm)
        #endif
    }

    private var cornerRadius: CGFloat {
        #if os(macOS)
        SettingsLayout.sidebarSelectionCornerRadius
        #else
        BrevRadius.md
        #endif
    }
}

/// A page's icon and name in a list of pages.
struct SettingsPageLabel: View {
    /// The mail sidebar's choice of icons counts here too.
    @BrevPreference(FolderPreferences.Key.showIcons) private var showsIcons = true
    @Environment(\.brevTheme) private var theme
    private let title: String
    private let symbolName: String
    private let identityColor: BrevCategoryColor?

    init(page: SettingsPage) {
        title = page.title
        symbolName = page.symbolName
        identityColor = page.identityColor
    }

    init(extensionPage: RegisteredContribution) {
        title = extensionPage.displayName
        symbolName = extensionPage.sfSymbolName
        identityColor = nil
    }

    var body: some View {
        HStack(spacing: BrevSpacing.md) {
            if showsIcons {
                Image(systemName: symbolName)
                    .brevFont(.body, desktopSize: 16)
                #if os(iOS)
                    .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                #endif
                    .foregroundStyle(identityColor.map { theme.categoryColor($0).color } ?? theme.textSecondary.color)
                    .frame(width: SettingsLayout.symbolWidth)
                    .accessibilityHidden(true)
            }
            Text(verbatim: title)
                .brevFont(.body, desktopSize: 14)
                .foregroundStyle(theme.textPrimary.color)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// What search found, and the pages that lead to it.
struct SettingsSearchResultLabel: View {
    @Environment(\.brevTheme) private var theme
    let result: SettingsSearchEntry

    var body: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
            Text(verbatim: result.title)
                .brevFont(.body, desktopSize: 14)
                .foregroundStyle(theme.textPrimary.color)
            if !result.trail.isEmpty {
                Text(verbatim: result.trail)
                    .brevFont(.footnote)
                    .fontWeight(.regular)
                    .foregroundStyle(theme.textSecondary.color)
            }
        }
        .multilineTextAlignment(.leading)
    }
}

/// Says that no setting matches, and what to try.
struct SettingsSearchEmptyState: View {
    @Environment(\.brevTheme) private var theme

    private static let title = String(localized: "No settings found", bundle: .module)
    private static let advice = String(localized: "Try another word.", bundle: .module)

    var body: some View {
        #if os(iOS)
        BrevEmptyState(title: Self.title, message: Self.advice, systemImage: "magnifyingglass")
            .frame(minHeight: 200)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        #else
        VStack(spacing: BrevSpacing.sm) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(theme.textTertiary.color)
                .accessibilityHidden(true)
            Text(verbatim: Self.title)
                .brevFont(.headline)
                .foregroundStyle(theme.textPrimary.color)
            Text(verbatim: Self.advice)
                .brevFont(.caption)
                .foregroundStyle(theme.textSecondary.color)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, BrevSpacing.lg)
        #endif
    }
}
