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
    /// "Current mailbox" / "All mailboxes" scope. Only folder lists have a folder to scope to.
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
struct WorkspaceSearchToolbar: ViewModifier {
    @Environment(\.hasVerticalToolbar) private var vertical
    var organizer = false
    let isPhone: Bool
    var selecting = false

    var placement: SearchFieldPlacement {
        guard isPhone else { return .navigationBarDrawer(displayMode: .always) }
        #if compiler(>=6.2)
        if #available(iOS 26, *) { return .toolbar }
        #endif
        return .navigationBarDrawer(displayMode: .automatic)
    }

    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26, *) {
            content
                .searchToolbarBehavior(isPhone ? .minimize : .automatic)
                .toolbar {
                    if isPhone {
                        if organizer, vertical {
                            DefaultToolbarItem(kind: .search, placement: .topBarTrailing)
                            ToolbarSpacer(.fixed, placement: .topBarTrailing)
                        } else {
                            // Search keeps this place while selecting. Hiding or removing the item
                            // makes iOS 27 put it at the bottom, under the selection's actions.
                            DefaultToolbarItem(kind: .search, placement: .topBarLeading)
                            if selecting {
                                ToolbarSpacer(.fixed, placement: .topBarLeading)
                            }
                        }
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
    @Environment(\.isBehindWorkspaceDrawer) private var hiddenByDrawer
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.hasVerticalToolbar) private var hasVerticalToolbar
    @FocusState private var fieldFocused: Bool
    @State private var isPresented = false
    @State private var recents = MailRecentSearches.load()

    private var mailboxScope: Binding<MailSearchMailboxScope> {
        Binding(
            get: { MailSearchMailboxScope(searchesAllFolders: navigation.searchAllMailboxes) },
            set: { navigation.setSearchAllMailboxes($0.searchesAllFolders) }
        )
    }

    private var toolbar: WorkspaceSearchToolbar {
        WorkspaceSearchToolbar(
            isPhone: unfoldedEditor != nil || UIDevice.current.userInterfaceIdiom == .phone,
            selecting: navigation.isInSelectionMode && !isPresented && !navigation.hasActiveSearch
        )
    }

    /// An upright phone has the search field at the bottom, but the system puts its
    /// scope bar at the top. The scope then gets its own row above the field.
    private var fieldIsAtBottom: Bool {
        #if compiler(>=6.2)
        if #available(iOS 26, *) {
            return toolbar.isPhone && horizontalSizeClass == .compact && verticalSizeClass == .regular
                && !hasVerticalToolbar
        }
        #endif
        return false
    }

    // Native suggestions have a separate system canvas. Keep the native editor and
    // present phone suggestions in the same pane as the inbox, even across a fold.
    private var usesPane: Bool {
        if #available(iOS 18, *) { return toolbar.isPhone }
        return false
    }

    private var isEditing: Bool {
        if #available(iOS 18, *) { return isPresented && fieldFocused }
        return isPresented
    }

    func body(content: Content) -> some View {
        let placement = MailSearchSuggestionPlacement(
            hasQuery: !navigation.searchText.isEmpty, usesPane: usesPane, isEditing: isEditing
        )
        let set = placement == .hidden ? MailSearchSuggestionSet() : suggestions
        let offersSuggestions = !set.isEmpty || !executions.isEmpty
        let showsPanel = placement == .panel && offersSuggestions
        content
            .opacity(showsPanel ? 0 : 1)
            .accessibilityHidden(showsPanel)
            .allowsHitTesting(!showsPanel)
            .overlay {
                if showsPanel {
                    MailSearchSuggestionPanel(navigation: navigation, recents: $recents, set: set,
                                              executions: executions, finish: { fieldFocused = false })
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if placement == .inline, offersSuggestions {
                    MailSearchSuggestionStrip(navigation: navigation, set: set, executions: executions,
                                              finish: { fieldFocused = false })
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if isPresented, fieldIsAtBottom, configuration.showsMailboxScope, !navigation.isInSelectionMode {
                    MailSearchScopeRow(scope: mailboxScope)
                }
            }
            .searchable(
                text: $navigation.searchFreeText,
                tokens: $navigation.searchTokens,
                isPresented: $isPresented,
                placement: toolbar.placement,
                prompt: Text(MessageListSearchFieldPolicy.searchPrompt(platform: .iOS))
            ) { token in
                Label(token.title, systemImage: token.symbolName)
            }
            .brevSearchHint()
            .mailSearchFocus($fieldFocused)
            .modifier(toolbar)
            .searchScopes(mailboxScope, activation: .onSearchPresentation) {
                if configuration.showsMailboxScope, !fieldIsAtBottom {
                    Text("Current mailbox", bundle: .module).tag(MailSearchMailboxScope.currentMailbox)
                    Text("All mailboxes", bundle: .module).tag(MailSearchMailboxScope.allMailboxes)
                }
            }
            .searchSuggestions {
                if placement == .native, offersSuggestions {
                    MailSearchSuggestionRows(navigation: navigation, recents: $recents, set: set,
                                             executions: executions, finish: nil)
                }
            }
            .preference(key: WorkspaceSearchPresented.self, value: toolbar.isPhone && isPresented)
            .autocorrectionDisabled()
            .textInputAutocapitalization(.never)
            .onSubmit(of: .search) { submit() }
            .onChange(of: navigation.openedSearchResultID) {
                guard isPresented, navigation.hasActiveSearch else { return }
                fieldFocused = false
                rememberSearch()
            }
            .onChange(of: hiddenByDrawer) { _, hidden in
                // Resign focus without cancelling the query or resetting its scope.
                if hidden {
                    fieldFocused = false
                    if unfoldedEditor?.wrappedValue == .search { unfoldedEditor?.wrappedValue = nil }
                } else if isPresented, unfoldedEditor?.wrappedValue != .reply {
                    unfoldedEditor?.wrappedValue = .search
                }
            }
            // Focus Search (the keyboard shortcut) presents the field the way tapping it does.
            .onChange(of: navigation.searchFocusRequestID) { isPresented = true }
            .onAppear {
                // The Duo replaces the navigation stack on first unfold. Restore
                // the active field so a subsequent fold keeps this editor alive.
                if navigation.hasActiveSearch, !hiddenByDrawer, unfoldedEditor?.wrappedValue != .reply {
                    isPresented = true
                    unfoldedEditor?.wrappedValue = .search
                }
            }
            // Cancel dismisses search and takes the query, its tokens and the scope with it.
            .onChange(of: isPresented) { _, presented in
                if presented {
                    guard !hiddenByDrawer, unfoldedEditor?.wrappedValue != .reply else { return }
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
        fieldFocused = false
        navigation.commitSearch()
        rememberSearch()
    }

    private func rememberSearch() {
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

    private var executions: [SearchExecution] {
        guard navigation.searchFreeText.isEmpty, configuration.availableExecutions.count > 1 else { return [] }
        return configuration.availableExecutions
    }
}

/// The mailbox scope directly above a search field at the bottom of the screen.
struct MailSearchScopeRow: View {
    @Binding var scope: MailSearchMailboxScope

    init(scope: Binding<MailSearchMailboxScope>) {
        _scope = scope
    }

    var body: some View {
        BrevSegmentedControl(
            String(localized: "Folders to search", bundle: .module), selection: $scope,
            segments: [
                .init(String(localized: "Current mailbox", bundle: .module), value: MailSearchMailboxScope.currentMailbox),
                .init(String(localized: "All mailboxes", bundle: .module), value: .allMailboxes)
            ],
            expands: true
        )
        .padding(.horizontal, BrevSpacing.xl)
        .padding(.vertical, BrevSpacing.xs)
        .background { BottomControlsSurface() }
    }
}

/// Refine a live search without replacing the source-aware list, its actions, or its status.
struct MailSearchSuggestionStrip: View {
    let navigation: MailNavigationState
    let set: MailSearchSuggestionSet
    let executions: [SearchExecution]
    let finish: () -> Void

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: BrevSpacing.sm) {
                ForEach(set.fieldTokens) { token in
                    completion(token, title: token.title, symbol: token.symbolName)
                }
                ForEach(set.senders) { sender in
                    completion(sender.token, title: sender.displayName, symbol: "person.crop.circle")
                }
                ForEach(set.quickFilters) { token in
                    completion(token, title: token.title, symbol: token.symbolName)
                }
                ForEach(set.recents, id: \.self) { recent in
                    Button {
                        navigation.searchFreeText = recent
                        finish()
                    } label: {
                        Label(recent, systemImage: "clock").brevChip(selected: false)
                    }
                }
                ForEach(executions, id: \.self) { execution in
                    Button {
                        navigation.hasUserSelectedSearchExecution = true
                        navigation.searchExecution = execution
                    } label: {
                        Label(execution.messageListTitle, systemImage: execution.messageListSymbolName)
                            .brevChip(selected: execution == navigation.searchExecution)
                    }
                    .accessibilityAddTraits(execution == navigation.searchExecution ? .isSelected : [])
                }
            }
            .buttonStyle(.plain)
            .brevFont(.subheadline)
            .lineLimit(1)
            .padding(.horizontal, BrevSpacing.md)
        }
        .scrollIndicators(.hidden)
        .scrollDismissesKeyboard(.never)
        .fixedSize(horizontal: false, vertical: true)
        .background(BrevWindowSurfaceBackground(role: .content))
    }

    private func completion(_ token: MailSearchToken, title: String, symbol: String) -> some View {
        Button {
            navigation.acceptSearchSuggestion(token)
            finish()
        } label: {
            Label(title, systemImage: symbol).brevChip(selected: false)
        }
        .accessibilityLabel(token.suggestionTitle)
    }
}

private struct MailSearchSuggestionRows: View {
    let navigation: MailNavigationState
    @Binding var recents: [String]
    let set: MailSearchSuggestionSet
    let executions: [SearchExecution]
    /// Native menus handle completion themselves. The in-pane list yields focus to results.
    let finish: (() -> Void)?

    var body: some View {
        if !set.recents.isEmpty {
            Section {
                ForEach(set.recents, id: \.self) { recent in
                    if let finish {
                        Button {
                            navigation.searchFreeText = recent
                            finish()
                        } label: {
                            Label(recent, systemImage: "clock")
                        }
                    } else {
                        Label(recent, systemImage: "clock").searchCompletion(recent)
                    }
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
                    .buttonStyle(.borderless)
                    .accessibilityLabel(String(localized: "Clear recent searches", bundle: .module))
                }
            }
        }
        if !set.fieldTokens.isEmpty {
            Section {
                ForEach(set.fieldTokens) { token in
                    Button {
                        navigation.acceptSearchSuggestion(token)
                        finish?()
                    } label: {
                        Label(token.suggestionTitle, systemImage: token.symbolName)
                    }
                }
            }
        }
        if !set.quickFilters.isEmpty {
            Section {
                ForEach(set.quickFilters) { token in
                    completion(token, title: token.title, symbol: token.symbolName)
                }
            } header: {
                Text("Suggested filters", bundle: .module)
            }
        }
        if !set.senders.isEmpty {
            Section {
                ForEach(set.senders) { sender in
                    completion(sender.token, title: sender.displayName, symbol: "person.crop.circle")
                }
            } header: {
                Text("Senders", bundle: .module)
            }
        }
        if !executions.isEmpty {
            Section {
                ForEach(executions, id: \.self) { execution in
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

    @ViewBuilder
    private func completion(_ token: MailSearchToken, title: String, symbol: String) -> some View {
        let label = Label(title, systemImage: symbol)
        if let finish {
            Button {
                navigation.acceptSearchSuggestion(token)
                finish()
            } label: { label }
        } else {
            label.searchCompletion(token)
        }
    }
}

private extension MailSearchToken {
    /// "Search in From" / "Search in Subject": the typed text becomes that field's value.
    var suggestionTitle: String {
        switch self {
        case .field(.from): String(localized: "Search in From", bundle: .module)
        case .field(.subject): String(localized: "Search in Subject", bundle: .module)
        default: title
        }
    }
}

extension View {
    @ViewBuilder
    func mailSearchFocus(_ focus: FocusState<Bool>.Binding) -> some View {
        if #available(iOS 18, *) {
            searchFocused(focus)
        } else {
            self
        }
    }
}

struct MailSearchSuggestionPanel: View {
    @Environment(\.brevTheme) private var theme
    let navigation: MailNavigationState
    @Binding var recents: [String]
    let set: MailSearchSuggestionSet
    let executions: [SearchExecution]
    let finish: () -> Void

    var body: some View {
        List {
            MailSearchSuggestionRows(navigation: navigation, recents: $recents, set: set, executions: executions, finish: finish)
                .listRowInsets(EdgeInsets(top: 0, leading: BrevSpacing.lg, bottom: 0, trailing: BrevSpacing.lg))
                .listRowBackground(Color.clear)
                .listRowSeparatorTint(theme.separator.color)
                .listSectionSeparator(.hidden)
        }
        .listStyle(.plain)
        .listSectionSpacing(BrevSpacing.sm)
        .scrollContentBackground(.hidden)
        .background(BrevWindowSurfaceBackground(role: .content).ignoresSafeArea())
        .foregroundStyle(theme.textSecondary.color)
        .tint(theme.semanticAccent.color)
        .buttonStyle(MailSuggestionButtonStyle())
        .scrollDismissesKeyboard(.never)
    }
}

private struct MailSuggestionButtonStyle: ButtonStyle {
    @Environment(\.brevTheme) private var theme
    @Environment(\.colorSchemeContrast) private var contrast

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(theme.textPrimary.color)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? BrevStateOpacity.pressed(increasedContrast: contrast == .increased) : 1)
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
    @BrevPreference(MailboxViewPreferenceKey.listDensity) private var density = MailboxListDensity.platformDefault
    @BrevPreference(MailboxViewPreferenceKey.textSize) private var textSize = MailboxTextSize.medium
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
