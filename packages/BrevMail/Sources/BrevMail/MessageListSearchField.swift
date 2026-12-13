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

private struct MailListSearchModifier: ViewModifier {
    @Bindable var navigation: MailNavigationState
    let configuration: MailListSearchConfiguration

    @Environment(\.unfoldedMailEditor) private var unfoldedEditor
    @State private var isPresented = false
    @State private var recents = MailRecentSearches.load()

    private var mailboxScope: Binding<MailSearchMailboxScope> {
        Binding(
            get: { MailSearchMailboxScope(searchesAllFolders: navigation.searchAllMailboxes) },
            set: { navigation.setSearchAllMailboxes($0.searchesAllFolders) }
        )
    }

    func body(content: Content) -> some View {
        content
            .searchable(
                text: $navigation.searchFreeText,
                tokens: $navigation.searchTokens,
                isPresented: $isPresented,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: Text(MessageListSearchFieldPolicy.searchPrompt(platform: .iOS))
            ) { token in
                Label(token.title, systemImage: token.symbolName)
            }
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
    @Environment(\.brevTheme) private var theme
    @Environment(\.colorSchemeContrast) private var contrast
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
    private let configuration = MessageListSearchFieldPolicy.configuration(platform: .macOS)

    var body: some View {
        NativeSearchField(
            text: $text,
            prompt: prompt,
            focusRequestID: focusRequestID,
            onBeginEditing: onBeginEditing,
            onEndEditing: onEndEditing,
            onCancel: onCancel
        )
        .frame(height: configuration.chromeHeight)
        .controlSize(.large)
        .background {
            let shape = RoundedRectangle(cornerRadius: BrevRadius.md, style: .continuous)
            shape.fill(theme.textPrimary.color.opacity(theme.mode == .dark ? 0.065 : 0.045))
                .overlay {
                    shape.strokeBorder(theme.textPrimary.color.opacity(contrast == .increased ? 0.42 : 0.14))
                }
        }
        .dynamicTypeSize(MailDenseChromeDynamicType.compactRange)
    }
}

/// AppKit's standard bezel stays pill-sized even in a taller frame. Draw only
/// its contents so the editor, buttons and hit testing share the full bounds.
private final class MailSearchCell: NSSearchFieldCell {
    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        drawInterior(withFrame: cellFrame, in: controlView)
    }

    override func searchButtonRect(forBounds rect: NSRect) -> NSRect {
        super.searchButtonRect(forBounds: rect).offsetBy(dx: BrevSpacing.xxs, dy: 0)
    }

    override func searchTextRect(forBounds rect: NSRect) -> NSRect {
        super.searchTextRect(forBounds: rect).insetBy(dx: BrevSpacing.xxs, dy: 0)
    }
}

private final class MailSearchField: NSSearchField {
    override static var cellClass: AnyClass? {
        get { MailSearchCell.self }
        set {}
    }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: BrevRadius.md, yRadius: BrevRadius.md).fill()
    }
}

private struct NativeSearchField: NSViewRepresentable {
    private static let font = NSFont.systemFont(ofSize: 15)
    private static let magnifier = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 16, weight: .regular))
    @Environment(\.brevTheme) private var theme
    @Binding var text: String
    let prompt: String
    let focusRequestID: Int
    let onBeginEditing: (() -> Void)?
    let onEndEditing: (() -> Void)?
    let onCancel: (() -> Void)?

    func makeNSView(context: Context) -> NSSearchField {
        let searchField = MailSearchField()
        searchField.delegate = context.coordinator
        context.coordinator.startMonitoringOutsideClicks(of: searchField)
        searchField.font = Self.font
        searchField.drawsBackground = false
        let hint = String(localized: "Search, like “from Maya last week”", bundle: .module)
        searchField.toolTip = hint
        searchField.setAccessibilityHelp(hint)
        searchField.sendsSearchStringImmediately = true
        // Debouncing already happens downstream in the search task; AppKit's
        // own throttle would only add a second, invisible delay.
        searchField.sendsWholeSearchString = false
        searchField.focusRingType = .default
        return searchField
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSSearchField, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, let height = proposal.height, height.isFinite else { return nil }
        return CGSize(width: width, height: height)
    }

    func updateNSView(_ searchField: NSSearchField, context: Context) {
        if searchField.stringValue != text {
            searchField.stringValue = text
        }
        let cell = searchField.cell as? NSSearchFieldCell
        cell?.searchButtonCell?.image = Self.magnifier
        searchField.textColor = NSColor(theme.textPrimary.color)
        searchField.placeholderAttributedString = NSAttributedString(
            string: prompt,
            attributes: [.font: Self.font, .foregroundColor: NSColor(theme.textSecondary.color)]
        )
        searchField.setAccessibilityLabel(prompt)
        context.coordinator.onBeginEditing = onBeginEditing
        context.coordinator.onEndEditing = onEndEditing
        context.coordinator.onCancel = onCancel
        guard focusRequestID != context.coordinator.lastHandledFocusRequestID else { return }
        context.coordinator.lastHandledFocusRequestID = focusRequestID
        guard focusRequestID > 0 else { return }
        // Deferred: the window may still be laying out the column that owns
        // this field when the menu command fires.
        DispatchQueue.main.async {
            searchField.window?.makeFirstResponder(searchField)
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(
            text: $text,
            onBeginEditing: onBeginEditing,
            onEndEditing: onEndEditing,
            onCancel: onCancel
        )
    }

    static func dismantleNSView(_: NSSearchField, coordinator: Coordinator) {
        coordinator.stopMonitoringOutsideClicks()
    }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        @Binding private var text: String
        var lastHandledFocusRequestID = 0
        var onBeginEditing: (() -> Void)?
        var onEndEditing: (() -> Void)?
        var onCancel: (() -> Void)?
        private var outsideClickMonitor: Any?

        init(
            text: Binding<String>,
            onBeginEditing: (() -> Void)?,
            onEndEditing: (() -> Void)?,
            onCancel: (() -> Void)?
        ) {
            _text = text
            self.onBeginEditing = onBeginEditing
            self.onEndEditing = onEndEditing
            self.onCancel = onCancel
        }

        func controlTextDidBeginEditing(_: Notification) {
            onBeginEditing?()
        }

        func controlTextDidEndEditing(_: Notification) {
            onEndEditing?()
        }

        func control(
            _ control: NSControl,
            textView _: NSTextView,
            doCommandBy commandSelector: Selector
        ) -> Bool {
            guard commandSelector == #selector(NSResponder.cancelOperation(_:)),
                  let searchField = control as? NSSearchField,
                  searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return false
            }
            searchField.window?.makeFirstResponder(nil)
            onCancel?()
            return true
        }

        /// Clicking a message row does not resign first responder from the
        /// field — SwiftUI's list rows do not take it — so ending the edit on a
        /// click elsewhere needs an explicit monitor rather than the delegate
        /// callback alone.
        ///
        /// The hit test runs in screen coordinates so clicks in toolbar windows
        /// and split columns compare reliably against the field's bounds.
        func startMonitoringOutsideClicks(of searchField: NSSearchField) {
            stopMonitoringOutsideClicks()
            // A mouse-down may be aimed at a message immediately below the
            // field. Keep that row stationary until AppKit delivers the click.
            outsideClickMonitor = NSEvent.addLocalMonitorForEvents(
                matching: [.leftMouseUp, .rightMouseUp]
            ) { [weak self, weak searchField] event in
                guard let self, let searchField, let window = searchField.window else { return event }
                let screenPoint = event.window?.convertPoint(toScreen: event.locationInWindow)
                    ?? NSEvent.mouseLocation
                let fieldFrame = window.convertToScreen(searchField.convert(searchField.bounds, to: nil))
                guard !fieldFrame.contains(screenPoint) else { return event }
                DispatchQueue.main.async { [weak self, weak searchField] in
                    guard let searchField, let window = searchField.window else { return }
                    if let editor = searchField.currentEditor(), window.firstResponder === editor {
                        window.makeFirstResponder(nil)
                    } else {
                        self?.onEndEditing?()
                    }
                }
                return event
            }
        }

        func stopMonitoringOutsideClicks() {
            guard let outsideClickMonitor else { return }
            NSEvent.removeMonitor(outsideClickMonitor)
            self.outsideClickMonitor = nil
        }

        deinit {
            guard let outsideClickMonitor else { return }
            NSEvent.removeMonitor(outsideClickMonitor)
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let searchField = notification.object as? NSSearchField else { return }
            text = searchField.stringValue
        }
    }
}
#endif
