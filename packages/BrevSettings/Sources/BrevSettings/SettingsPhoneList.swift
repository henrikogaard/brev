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

#if os(iOS)
import BrevBackend
import BrevDesign
import BrevPlugins
import BrevThemes
import SwiftUI

/// The list of pages a phone starts with, and the search field below it.
struct SettingsPhoneList: View {
    @Environment(\.brevTheme) private var theme
    @Bindable var navigation: SettingsNavigationState
    let accounts: [BrevAccount]
    let extensionPages: [RegisteredContribution]

    var body: some View {
        List {
            if isSearching {
                let results = SettingsSearch.results(
                    for: navigation.searchText,
                    in: SettingsSearch.entries(availability: navigation.availability, accounts: accounts)
                )
                if results.isEmpty {
                    SettingsSearchEmptyState().settingsPhoneListRow(theme: theme)
                }
                ForEach(results) { result in
                    // Leads through the pages above it, so Back goes up one page at a time.
                    Button { navigation.open(result) } label: {
                        SettingsSearchResultLabel(result: result)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .settingsPhoneListRow(theme: theme)
                }
            } else {
                Section { pageRows(everydayMail: true) }
                Section { pageRows(everydayMail: false) }
                if !extensionPages.isEmpty { extensionRows }
            }
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(.compact)
        .environment(\.defaultMinListRowHeight, BrevHitTarget.minimum)
        .scrollContentBackground(.hidden)
        .settingsScrollEdgeChrome()
        .background(theme.bgSecondary.color.ignoresSafeArea())
        .safeAreaInset(edge: .bottom, spacing: 0) { SettingsPhoneSearchField(text: $navigation.searchText) }
        .navigationTitle(String(localized: "Settings", bundle: .module))
        .navigationBarTitleDisplayMode(.inline)
    }

    private var isSearching: Bool {
        !navigation.searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func pageRows(everydayMail: Bool) -> some View {
        ForEach(navigation.availability.visiblePages.filter { $0.isEverydayMail == everydayMail }) { page in
            NavigationLink(value: SettingsRoute.page(page)) { SettingsPageLabel(page: page) }
                .settingsPhoneListRow(theme: theme)
        }
    }

    private var extensionRows: some View {
        Section {
            ForEach(extensionPages) { page in
                NavigationLink {
                    if let view = BrevPluginRegistry.shared.view(for: page) {
                        view
                            .environment(\.brevTheme, theme)
                            .navigationTitle(page.displayName)
                    }
                } label: {
                    SettingsPageLabel(extensionPage: page)
                }
                .settingsPhoneListRow(theme: theme)
            }
        } header: {
            Text("Extensions", bundle: .module)
                .brevFont(.footnote)
                .foregroundStyle(theme.textSecondary.color)
        }
    }
}

/// Search within reach of the thumb. The field has its own opaque surface, clear
/// of the rows that scroll behind it.
private struct SettingsPhoneSearchField: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @FocusState private var isFocused: Bool
    @Binding var text: String

    var body: some View {
        HStack(spacing: BrevSpacing.sm) {
            field
            if isFocused {
                Button(String(localized: "Cancel", bundle: .module)) {
                    isFocused = false
                    text = ""
                }
                .frame(minHeight: BrevHitTarget.minimum)
            }
        }
        .padding(.horizontal, BrevSpacing.lg)
        .padding(.vertical, BrevSpacing.sm)
        .background(theme.bgSecondary.color)
        // A page that opens on top has no use for the keyboard.
        .onDisappear { isFocused = false }
    }

    private var field: some View {
        HStack(spacing: BrevSpacing.sm) {
            if !isFocused || !dynamicTypeSize.isAccessibilitySize {
                Image(systemName: "magnifyingglass")
                    .brevFont(.body)
                    .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                    .accessibilityHidden(true)
            }
            TextField(
                String(localized: "Search Settings", bundle: .module),
                text: $text,
                prompt: Text("Search Settings", bundle: .module).foregroundColor(theme.textSecondary.color)
            )
            .textFieldStyle(.plain)
            .foregroundStyle(theme.textPrimary.color)
            .focused($isFocused)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.search)
            .onSubmit { isFocused = false }
            .padding(.vertical, BrevSpacing.xs)
            if !text.isEmpty {
                BrevIconButton(systemName: "xmark.circle.fill", accessibilityLabel: "Clear search", bundle: .module) {
                    text = ""
                    isFocused = true
                }
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            }
        }
        .foregroundStyle(theme.textSecondary.color)
        .padding(.leading, BrevSpacing.lg)
        .padding(.trailing, text.isEmpty ? BrevSpacing.lg : BrevSpacing.xs)
        .frame(minHeight: BrevHitTarget.minimum)
        .background(theme.bgPrimary.color, in: Capsule())
        .contentShape(Rectangle())
        .onTapGesture { isFocused = true }
        .overlay {
            Capsule()
                .strokeBorder(isFocused ? theme.semanticAccent.color : theme.border.color)
                .allowsHitTesting(false)
        }
    }
}

private extension View {
    func settingsPhoneListRow(theme: BrevTheme) -> some View {
        listRowInsets(EdgeInsets(
            top: BrevSpacing.sm, leading: BrevSpacing.lg, bottom: BrevSpacing.sm, trailing: BrevSpacing.lg
        ))
        .listRowBackground(theme.bgPrimary.color)
        .listRowSeparatorTint(theme.separator.color)
    }
}
#endif
