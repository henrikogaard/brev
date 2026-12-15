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
import BrevThemes
import SwiftUI
import UIKit

/// What the system search field offers for the visible list (audit Q1, Q2).
struct MailListSearchConfiguration: Equatable {
    /// "Current mailbox" / "All mailboxes" scope bar. Only folder lists have a folder to scope to.
    var showsMailboxScope: Bool
    /// "From" and "Subject" field tokens, which the folder list's field scope implements.
    var offersFieldTokens: Bool
    /// Quick filters, senders and recents.
    var offersSuggestions: Bool
    /// Search locations the backend supports (local, automatic, server).
    var availableExecutions: [SearchExecution]
}

extension View {
    /// Gives a mail list the system search field: scopes, tokens and local suggestions.
    @ViewBuilder
    func mailListSearch(
        navigation: MailNavigationState,
        configuration: MailListSearchConfiguration?
    ) -> some View {
        if let configuration {
            modifier(MailListSearchModifier(navigation: navigation, configuration: configuration))
        } else {
            self
        }
    }
}

/// Keep one searchable view alive across folding, including its field tokens and focus.
private struct MailListSearchToolbar: ViewModifier {
    let compact: Bool
    let selecting: Bool

    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26, *) {
            content
                .searchToolbarBehavior(compact ? .minimize : .automatic)
                .toolbar(removing: selecting ? .search : nil)
                .toolbar {
                    if compact, !selecting {
                        DefaultToolbarItem(kind: .search, placement: .topBarLeading)
                    }
                }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

private struct MailListSearchModifier: ViewModifier {
    @Bindable var navigation: MailNavigationState
    let configuration: MailListSearchConfiguration

    @Environment(\.unfoldedMailEditor) private var unfoldedEditor
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var isPresented = false
    @State private var recents = MailRecentSearches.load()

    private var mailboxScope: Binding<MailSearchMailboxScope> {
        Binding(
            get: { MailSearchMailboxScope(searchesAllFolders: navigation.searchAllMailboxes) },
            set: { navigation.setSearchAllMailboxes($0.searchesAllFolders) }
        )
    }

    // A narrow iPad list can inherit compact traits even alongside a
    // visible reader. Keep its title clear of the sidebar and search buttons.
    private var usesToolbarSearch: Bool {
        horizontalSizeClass == .compact && unfoldedEditor == nil && UIDevice.current.userInterfaceIdiom == .phone
    }

    private var placement: SearchFieldPlacement {
        guard usesToolbarSearch else {
            return .navigationBarDrawer(displayMode: .always)
        }
        #if compiler(>=6.2)
        if #available(iOS 26, *) { return .toolbar }
        #endif
        return .navigationBarDrawer(displayMode: .automatic)
    }

    func body(content: Content) -> some View {
        content
            .searchable(
                text: $navigation.searchFreeText,
                tokens: $navigation.searchTokens,
                isPresented: $isPresented,
                placement: placement,
                prompt: Text(MessageListSearchFieldPolicy.searchPrompt(platform: .iOS))
            ) { token in
                Label(token.title, systemImage: token.symbolName)
            }
            .modifier(MailListSearchToolbar(
                compact: usesToolbarSearch,
                selecting: navigation.isInSelectionMode && !isPresented && !navigation.hasActiveSearch
            ))
            .searchScopes(mailboxScope, activation: .onSearchPresentation) {
                if configuration.showsMailboxScope {
                    Text("Current mailbox", bundle: .module).tag(MailSearchMailboxScope.currentMailbox)
                    Text("All mailboxes", bundle: .module).tag(MailSearchMailboxScope.allMailboxes)
                }
            }
            .searchSuggestions { suggestionRows }
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .onSubmit(of: .search) { submit() }
            // Focus Search (the keyboard shortcut) presents the field the way tapping it does.
            .onChange(of: navigation.searchFocusRequestID) { isPresented = true }
            .onAppear {
                // The Duo replaces the navigation stack on first unfold. Restore
                // the active field so a subsequent fold keeps this editor alive.
                if navigation.hasActiveSearch {
                    isPresented = true
                    unfoldedEditor?.wrappedValue = .search
                }
            }
            // Cancel dismisses search and takes the query, its tokens and the scope with it.
            .onChange(of: isPresented) { _, presented in
                if presented {
                    unfoldedEditor?.wrappedValue = .search
                } else {
                    if unfoldedEditor?.wrappedValue == .search { unfoldedEditor?.wrappedValue = nil }
                    navigation.clearSearch()
                }
            }
            .onDisappear {
                if unfoldedEditor?.wrappedValue == .search { unfoldedEditor?.wrappedValue = nil }
            }
    }

    private func submit() {
        navigation.commitSearch()
        if configuration.offersSuggestions {
            recents = MailRecentSearches.adding(navigation.searchFreeText, to: recents)
            MailRecentSearches.save(recents)
        }
    }

    private var suggestions: MailSearchSuggestionSet {
        guard configuration.offersSuggestions else { return MailSearchSuggestionSet() }
        return MailSearchSuggestions.make(
            typedText: navigation.searchFreeText,
            tokens: navigation.searchTokens,
            headers: navigation.currentFolderHeaders,
            recents: recents,
            offersFieldTokens: configuration.offersFieldTokens
        )
    }

    @ViewBuilder
    private var suggestionRows: some View {
        let set = suggestions
        if !set.recents.isEmpty {
            Section {
                ForEach(set.recents, id: \.self) { recent in
                    Label(recent, systemImage: "clock")
                        .searchCompletion(recent)
                }
            } header: {
                HStack {
                    Text("Recent searches", bundle: .module)
                    Spacer()
                    Button {
                        recents = []
                        MailRecentSearches.save([])
                    } label: {
                        Text("Clear", bundle: .module)
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                    }
                    .accessibilityLabel(String(localized: "Clear recent searches", bundle: .module))
                }
            }
        }
        if !set.fieldTokens.isEmpty {
            Section {
                ForEach(set.fieldTokens) { token in
                    Button {
                        MailSearchTokens.add(token, to: &navigation.searchTokens)
                    } label: {
                        Label(fieldTokenTitle(token), systemImage: token.symbolName)
                    }
                }
            }
        }
        if !set.quickFilters.isEmpty {
            Section {
                ForEach(set.quickFilters) { token in
                    Label(token.title, systemImage: token.symbolName)
                        .searchCompletion(token)
                }
            } header: {
                Text("Suggested filters", bundle: .module)
            }
        }
        if !set.senders.isEmpty {
            Section {
                ForEach(set.senders) { sender in
                    Label(sender.displayName, systemImage: "person.crop.circle")
                        .searchCompletion(sender.token)
                }
            } header: {
                Text("Senders", bundle: .module)
            }
        }
        if navigation.searchFreeText.isEmpty, configuration.availableExecutions.count > 1 {
            Section {
                ForEach(configuration.availableExecutions, id: \.self) { execution in
                    Button {
                        navigation.hasUserSelectedSearchExecution = true
                        navigation.searchExecution = execution
                    } label: {
                        HStack {
                            Label(execution.messageListTitle, systemImage: execution.messageListSymbolName)
                            Spacer()
                            if execution == navigation.searchExecution {
                                Image(systemName: "checkmark").accessibilityHidden(true)
                            }
                        }
                    }
                    .accessibilityAddTraits(execution == navigation.searchExecution ? .isSelected : [])
                }
            } header: {
                Text("Search location", bundle: .module)
            }
        }
    }

    /// "Search in From" / "Search in Subject": the typed text becomes that field's value.
    private func fieldTokenTitle(_ token: MailSearchToken) -> String {
        switch token {
        case .field(.from): String(localized: "Search in From", bundle: .module)
        case .field(.subject): String(localized: "Search in Subject", bundle: .module)
        default: token.title
        }
    }
}
#endif

#if os(macOS)
import AppKit
import BrevDesign
import BrevThemes
import SwiftUI

/// The message list search field on macOS.
///
/// Keep the native editor inside the list column so opening the AI sidebar
/// cannot collapse search into a toolbar icon.
struct MessageListSearchField: View {
    @AppStorage(MailboxViewPreferenceKey.listDensity) private var density = MailboxListDensity.platformDefault
    @AppStorage(MailboxViewPreferenceKey.textSize) private var textSize = MailboxTextSize.medium
    @Binding var text: String
    let prompt: String
    /// Changes to this value pull focus into the field. Supplied by
    /// `MailNavigationState.searchFocusRequestID`.
    var focusRequestID = 0
    /// Called when the field begins editing so an active programmatic query
    /// stays open if the user clears it to type a replacement.
    var onBeginEditing: (() -> Void)?
    /// Called when the field stops editing, allowing the host to collapse an
    /// empty bar while keeping an active query visible above the results.
    var onEndEditing: (() -> Void)?
    /// Called when Escape is pressed while the field is already empty.
    var onCancel: (() -> Void)?
    var body: some View {
        let type = MailListTypography(density: density)
        BrevSearchField(
            text: $text,
            prompt: prompt,
            size: type.searchSize,
            pointSize: type.isCompact ? type.sender(textSize) : nil,
            help: String(localized: "Search, like “from Maya last week”", bundle: .module),
            focusRequestID: focusRequestID,
            onBeginEditing: onBeginEditing,
            onEndEditing: onEndEditing,
            onCancel: onCancel
        )
        .dynamicTypeSize(MailDenseChromeDynamicType.compactRange)
    }
}
#endif
