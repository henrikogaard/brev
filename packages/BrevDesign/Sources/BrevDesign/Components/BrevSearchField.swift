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

import BrevThemes
import SwiftUI

/// The primary search bar and its compact counterpart for utilities.
public enum BrevSearchFieldSize {
    case full, compact

    /// The height of the editor and its hit area.
    public var height: CGFloat { self == .full ? 40 : 32 }
}

#if os(macOS)
import AppKit

/// A native search editor with the same bezel and focus ring in mail and utility panes.
public struct BrevSearchField: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.colorSchemeContrast) private var contrast
    private let size: BrevSearchFieldSize
    private let editor: NativeSearchField

    /// Creates an editor with a localized prompt. Increment the focus request to begin editing.
    /// Commands consumed by the host (for example, Find Next) leave the editor focused.
    public init(
        text: Binding<String>,
        prompt: String,
        size: BrevSearchFieldSize = .compact,
        pointSize: CGFloat? = nil,
        help: String? = nil,
        focusRequestID: Int = 0,
        onBeginEditing: (() -> Void)? = nil,
        onEndEditing: (() -> Void)? = nil,
        onCancel: (() -> Void)? = nil,
        onCommand: ((Selector) -> Bool)? = nil
    ) {
        self.size = size
        editor = NativeSearchField(
            text: text, prompt: prompt, pointSize: pointSize ?? (size == .full ? 15 : 14),
            help: help, focusRequestID: focusRequestID,
            onBeginEditing: onBeginEditing, onEndEditing: onEndEditing, onCancel: onCancel, onCommand: onCommand
        )
    }

    /// The full field bounds include the native magnifier, text and clear button.
    public var body: some View {
        editor
            .frame(height: size.height)
            .controlSize(size == .full ? .large : .regular)
            .background {
                let shape = RoundedRectangle(cornerRadius: BrevSearchCell.cornerRadius, style: .continuous)
                shape.fill(theme.neutralFill())
                if contrast == .increased {
                    shape.strokeBorder(theme.controlBorder.color)
                }
            }
    }
}

/// AppKit's standard bezel stays pill-sized even in a taller frame. Draw only
/// its contents so the editor, buttons and hit testing share the full bounds.
private final class BrevSearchCell: NSSearchFieldCell {
    /// Round ends like the system's own search field. Earlier systems use a rounded rectangle.
    static var cornerRadius: CGFloat {
        if #available(macOS 26, *) { BrevRadius.pill } else { BrevRadius.md }
    }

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

private final class NativeField: NSSearchField {
    override static var cellClass: AnyClass? {
        get { BrevSearchCell.self }
        set {}
    }

    override func drawFocusRingMask() {
        let radius = min(BrevSearchCell.cornerRadius, bounds.height / 2)
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
    }
}

private struct NativeSearchField: NSViewRepresentable {
    private var font: NSFont { .systemFont(ofSize: pointSize) }
    private static let magnifier = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)?
        .withSymbolConfiguration(.init(pointSize: 16, weight: .regular))
    @Environment(\.brevTheme) private var theme
    @Binding var text: String
    let prompt: String
    let pointSize: CGFloat
    let help: String?
    let focusRequestID: Int
    let onBeginEditing: (() -> Void)?
    let onEndEditing: (() -> Void)?
    let onCancel: (() -> Void)?
    let onCommand: ((Selector) -> Bool)?

    func makeNSView(context: Context) -> NSSearchField {
        let searchField = NativeField()
        searchField.delegate = context.coordinator
        if onEndEditing != nil { context.coordinator.startMonitoringOutsideClicks(of: searchField) }
        searchField.drawsBackground = false
        searchField.toolTip = help
        searchField.setAccessibilityHelp(help)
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
        if searchField.font != font {
            searchField.font = font
        }
        if searchField.stringValue != text {
            searchField.stringValue = text
        }
        let cell = searchField.cell as? NSSearchFieldCell
        cell?.searchButtonCell?.image = Self.magnifier
        searchField.textColor = NSColor(theme.textPrimary.color)
        searchField.placeholderAttributedString = NSAttributedString(
            string: prompt,
            attributes: [.font: font, .foregroundColor: NSColor(theme.secondaryTextOnNeutralFill.color)]
        )
        searchField.setAccessibilityLabel(prompt)
        context.coordinator.onBeginEditing = onBeginEditing
        context.coordinator.onEndEditing = onEndEditing
        context.coordinator.onCancel = onCancel
        context.coordinator.onCommand = onCommand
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
        var onCommand: ((Selector) -> Bool)?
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
            textView: NSTextView,
            doCommandBy commandSelector: Selector
        ) -> Bool {
            guard !textView.hasMarkedText() else { return false }
            if onCommand?(commandSelector) == true { return true }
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

#if os(iOS)
/// A search field for what one page shows, such as the settings, the themes or all attachments.
///
/// Mail is searched from the field in the bar. Every other page has this one: a
/// pill with a magnifier, and a button that clears it.
public struct BrevSearchField: View {
    /// What the field lies on.
    public enum Surface: Sendable {
        /// A page, also one with groups of rows.
        case page
        /// A row in a group, which already is a frame.
        case row
    }

    @Environment(\.brevTheme) private var theme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Binding private var text: String
    private let prompt: String
    private let surface: Surface
    private let isFocused: FocusState<Bool>.Binding

    /// Creates a search field with a localized prompt. The page owns the focus,
    /// so it can start the search or put the keyboard away.
    public init(
        text: Binding<String>,
        prompt: String,
        surface: Surface = .page,
        isFocused: FocusState<Bool>.Binding
    ) {
        _text = text
        self.prompt = prompt
        self.surface = surface
        self.isFocused = isFocused
    }

    /// The whole pill starts the search.
    public var body: some View {
        switch surface {
        case .row:
            field
        case .page:
            field
                .padding(.leading, BrevSpacing.lg)
                .padding(.trailing, text.isEmpty ? BrevSpacing.lg : BrevSpacing.xs)
                .background(theme.neutralFill(), in: Capsule())
                .contentShape(Capsule())
                .onTapGesture { isFocused.wrappedValue = true }
                .overlay {
                    if contrast == .increased {
                        Capsule()
                            .strokeBorder((isFocused.wrappedValue ? theme.accent : theme.controlBorder).color)
                            .allowsHitTesting(false)
                    }
                }
        }
    }

    private var field: some View {
        HStack(spacing: BrevSpacing.sm) {
            // Large text needs the room while something is typed.
            if !isFocused.wrappedValue || !dynamicTypeSize.isAccessibilitySize {
                Image(systemName: "magnifyingglass")
                    .brevFont(.body)
                    .dynamicTypeSize(...DynamicTypeSize.xxLarge)
                    .accessibilityHidden(true)
            }
            TextField(prompt, text: $text, prompt: Text(verbatim: prompt).foregroundStyle(theme.textSecondary.color))
                .textFieldStyle(.plain)
                .brevFont(.body)
                .foregroundStyle(theme.textPrimary.color)
                .accessibilityLabel(Text(verbatim: prompt))
                .focused(isFocused)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .onSubmit { isFocused.wrappedValue = false }
                .padding(.vertical, BrevSpacing.xs)
            if !text.isEmpty {
                BrevIconButton(
                    systemName: "xmark.circle.fill",
                    verbatimLabel: String(localized: "Clear search", bundle: .module)
                ) {
                    text = ""
                    isFocused.wrappedValue = true
                }
                .dynamicTypeSize(...DynamicTypeSize.xxLarge)
            }
        }
        .foregroundStyle(theme.textSecondary.color)
        .frame(minHeight: BrevHitTarget.minimum)
    }
}
#endif
