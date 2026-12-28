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
import BrevThemes
import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Keeps mailbox scope visible while grouping optional search controls in one menu.
struct MailSearchOptionsBar: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Binding var execution: SearchExecution
    let availableExecutions: [SearchExecution]
    var folderScope: Binding<Bool>?
    var fieldScope: Binding<SearchScope>?
    var isUnifiedInbox = false
    var resultCount: Int?
    var isSearching = false
    /// Words the account's own search understands. They're offered while the server is searched.
    var searchWords: ServerSearchSyntaxDescription?
    var onAddSearchWord: (ServerSearchSyntaxExample) -> Void = { _ in }

    var body: some View {
        controls
        #if os(macOS)
        .brevFont(.body)
        #else
        .brevFont(.subheadline).fontWeight(.regular)
        #endif
        .labelStyle(.titleAndIcon)
        .foregroundStyle(theme.textSecondary.color)
        .padding(.horizontal, BrevSpacing.md)
        .padding(.vertical, BrevSpacing.xs)
        #if os(iOS)
            .overlay(alignment: .bottom) {
                Rectangle().fill(BrevSeparator.color(for: theme)).frame(height: 0.5)
            }
        #endif
    }

    @ViewBuilder
    private var controls: some View {
        if dynamicTypeSize.isAccessibilitySize {
            stackedControls
        } else {
            #if os(macOS)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: BrevSpacing.sm) {
                    mailboxScope
                    resultSummary
                    Spacer(minLength: 0)
                    filters
                }
                if let folderScope {
                    HStack(spacing: BrevSpacing.sm) {
                        scopeMenu(folderScope)
                        resultSummary
                        Spacer(minLength: 0)
                        filters
                    }
                }
                stackedControls
            }
            #else
            HStack(spacing: BrevSpacing.sm) {
                mailboxScope
                Spacer(minLength: BrevSpacing.sm)
                filters
            }
            #endif
        }
    }

    private var stackedControls: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xs) {
            mailboxScope
            #if os(macOS)
            HStack(spacing: BrevSpacing.sm) {
                resultSummary
                Spacer(minLength: 0)
                filters
            }
            #else
            filters
            #endif
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var mailboxScope: some View {
        if let folderScope {
            #if os(macOS)
            BrevSegmentedControl(
                String(localized: "Folders to search", bundle: .module), selection: folderScope,
                segments: [
                    .init(String(localized: "This folder", bundle: .module), value: false),
                    .init(String(localized: "All mailboxes", bundle: .module), value: true)
                ],
                expands: true
            )
            #else
            scopeMenu(folderScope)
            #endif
        } else {
            let title = isUnifiedInbox
                ? String(localized: "All Inboxes", bundle: .module)
                : String(localized: "All mailboxes", bundle: .module)
            #if os(macOS)
            Text(title)
                .foregroundStyle(theme.textPrimary.color)
            #else
            Label(title, systemImage: "tray.2").searchOptionsTouchTarget()
            #endif
        }
    }

    private func scopeMenu(_ scope: Binding<Bool>) -> some View {
        Menu {
            Picker(String(localized: "Folders to search", bundle: .module), selection: scope) {
                Text("This folder", bundle: .module).tag(false)
                Text("All mailboxes", bundle: .module).tag(true)
            }
        } label: {
            let title = scope.wrappedValue
                ? String(localized: "All mailboxes", bundle: .module)
                : String(localized: "This folder", bundle: .module)
            #if os(macOS)
            Text(title)
            #else
            Label(title, systemImage: "tray").searchOptionsTouchTarget()
            #endif
        }
        .menuStyle(.borderlessButton)
        .accessibilityLabel(String(localized: "Folders to search", bundle: .module))
    }

    @ViewBuilder
    private var resultSummary: some View {
        if let resultCount {
            MailSearchResultCountRow(resultCount: resultCount, isSearching: isSearching)
        }
    }

    private var filters: some View {
        Menu {
            if let fieldScope {
                Picker(String(localized: "Where to search", bundle: .module), selection: fieldScope) {
                    ForEach(SearchScope.allCases) { scope in
                        Label(scope.title, systemImage: scope.symbolName).tag(scope)
                    }
                }
                Divider()
            }
            Picker(String(localized: "Search location", bundle: .module), selection: $execution) {
                ForEach(availableExecutions, id: \.self) { option in
                    Label(option.messageListTitle, systemImage: option.messageListSymbolName).tag(option)
                }
            }
            if let searchWords, execution != .cacheOnly, !searchWords.examples.isEmpty {
                Divider()
                Menu(searchWords.displayName) {
                    ForEach(searchWords.examples) { word in
                        Button { onAddSearchWord(word) } label: {
                            Text(verbatim: word.query)
                            Text(verbatim: word.explanation)
                        }
                    }
                }
            }
        } label: {
            #if os(macOS)
            MailFilterMenuLabel(title: filterTitle)
            #else
            Label(filterTitle, systemImage: "line.3.horizontal.decrease.circle")
                .searchOptionsTouchTarget()
            #endif
        }
        #if os(macOS)
        .mailFilterMenu(isActive: execution != .cacheThenServer || (fieldScope?.wrappedValue ?? .all) != .all)
        #else
        .menuStyle(.borderlessButton)
        #endif
        .accessibilityLabel(String(localized: "Search filters", bundle: .module))
        .accessibilityValue(execution.messageListTitle)
    }

    private var filterTitle: String {
        var parts: [String] = []
        if let scope = fieldScope?.wrappedValue, scope != .all { parts.append(scope.title) }
        if execution != .cacheThenServer { parts.append(execution.messageListTitle) }
        return parts.isEmpty ? String(localized: "Filters", bundle: .module) : parts.joined(separator: " · ")
    }
}

#if os(macOS)
/// What a filter menu beside a search field says: the filters that are on.
struct MailFilterMenuLabel: View {
    let title: String

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "line.3.horizontal.decrease")
                .imageScale(.small)
                .accessibilityHidden(true)
            Text(title)
        }
    }
}

extension View {
    /// A filter menu beside a search field: a push button as tall as the field, filled while a filter is on.
    func mailFilterMenu(isActive: Bool) -> some View {
        menuStyle(.button)
            .buttonStyle(BrevPushButtonStyle(isActive ? .primary : .secondary))
            .menuIndicator(.hidden)
            .fixedSize()
    }
}
#endif

extension ServerSearchSyntaxExample {
    /// The search text with this word at the end, ready for more typing.
    func added(to text: String) -> String {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? query : "\(text) \(query)"
    }
}

/// Live progress and hit count alongside the scope, including partial results.
struct MailSearchResultCountRow: View {
    @Environment(\.brevTheme) private var theme
    let resultCount: Int
    let isSearching: Bool
    /// The server has more matches than the ones loaded so far.
    var hasMore = false

    var body: some View {
        HStack(spacing: BrevSpacing.xs) {
            if isSearching {
                ProgressView()
                    .controlSize(.mini)
            }
            if !isSearching || resultCount > 0 {
                Text(Self.label(for: resultCount, hasMore: hasMore))
                    .monospacedDigit()
                    .foregroundStyle(theme.textSecondary.color)
            }
        }
    }

    static func label(for count: Int, hasMore: Bool = false) -> String {
        if hasMore, count > 0 { return String(localized: "\(count) or more results", bundle: .module) }
        return switch count {
        case 0:
            String(localized: "No results", bundle: .module)
        case 1:
            String(localized: "1 result", bundle: .module)
        default:
            String(localized: "\(count) results", bundle: .module)
        }
    }
}

#if os(iOS)
/// The number of matches above the first one on iPhone and iPad. The empty state
/// already says when there are none. While selecting on iPhone the row holds
/// Select All and Cancel, because an open search hides the navigation bar there.
struct MailSearchResultHeader: View {
    let resultCount: Int
    let isSearching: Bool
    var hasMore = false
    var selection: MailSelectionToolbar?

    @Environment(\.isSearching) private var isSearchOpen
    @Environment(\.hasVerticalToolbar) private var hasVerticalToolbar

    var body: some View {
        Group {
            if let selection, hidesNavigationBar {
                selection.searchRow
            } else if resultCount > 0 {
                MailSearchResultCountRow(resultCount: resultCount, isSearching: isSearching, hasMore: hasMore)
                    .brevFont(.footnote)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, BrevSpacing.xs)
                    .accessibilityElement(children: .combine)
            }
        }
        // The date headings below start here too.
        .padding(.horizontal, BrevSpacing.md)
    }

    private var hidesNavigationBar: Bool {
        isSearchOpen && !hasVerticalToolbar && UIDevice.current.userInterfaceIdiom == .phone
    }
}
#endif

private extension View {
    func searchOptionsTouchTarget() -> some View {
        #if os(iOS)
        frame(minHeight: 44).contentShape(Rectangle())
        #else
        self
        #endif
    }
}
