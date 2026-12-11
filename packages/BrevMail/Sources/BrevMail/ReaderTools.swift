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
#endif
import BrevDesign
import BrevThemes
import Foundation
import SwiftUI

#if os(macOS)
/// Keep the user's sidebar preference separate from the temporary focus layout.
struct ReaderFocusVisibility: ViewModifier {
    @Binding var visibility: NavigationSplitViewVisibility
    let focused: Bool
    let columns: Int
    @State private var previous: NavigationSplitViewVisibility?

    func body(content: Content) -> some View {
        content.onChange(of: focused, initial: true) { _, active in
            if active {
                previous = visibility
                visibility = columns == 3 ? .doubleColumn : .detailOnly
            } else if let previous {
                visibility = previous
                self.previous = nil
            }
        }
    }
}

/// On macOS the content list in a three-column NavigationSplitView cannot
/// collapse by default. Keep the reader mounted and restore only the item we changed.
struct ReaderListCollapse: NSViewRepresentable {
    let focused: Bool

    func makeNSView(context: Context) -> Marker { Marker() }
    func updateNSView(_ view: Marker, context: Context) {
        view.focused = focused
        view.scheduleUpdate()
    }

    static func dismantleNSView(_ view: Marker, coordinator: ()) {
        view.focused = false
        view.restore()
    }

    final class Marker: NSView {
        var focused = false
        private weak var item: NSSplitViewItem?
        private var couldCollapse = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            scheduleUpdate()
        }

        func scheduleUpdate() {
            guard focused || item != nil else { return }
            DispatchQueue.main.async { [weak self] in self?.updateColumn() }
        }

        private func updateColumn() {
            guard focused, window != nil else { restore(); return }
            guard item == nil else { return }
            var ancestor = superview
            while let view = ancestor {
                if let split = view as? NSSplitView, let controller = split.delegate as? NSSplitViewController,
                   let list = controller.splitViewItems.first(where: { $0.behavior == .contentList }) {
                    guard !list.isCollapsed else { return }
                    item = list
                    couldCollapse = list.canCollapse
                    list.canCollapse = true
                    list.isCollapsed = true
                    return
                }
                ancestor = view.superview
            }
        }

        func restore() {
            guard let item else { return }
            self.item = nil
            item.isCollapsed = false
            item.canCollapse = couldCollapse
        }
    }
}
#endif

private struct ReaderFindKey: EnvironmentKey {
    static let defaultValue = ""
}

extension EnvironmentValues {
    var readerFindQuery: String {
        get { self[ReaderFindKey.self] }
        set { self[ReaderFindKey.self] = newValue }
    }
}

struct ReaderMatchPreference: PreferenceKey {
    static let defaultValue = false
    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        let found = nextValue()
        value = value || found
    }
}

/// Owns transient reader chrome so typing in Find does not redraw the mailbox.
struct ReaderTools: ViewModifier {
    let navigation: MailNavigationState
    @State private var query = ""
    @State private var appliedQuery = ""
    @FocusState private var searching: Bool
    @State private var found = false

    func body(content: Content) -> some View {
        #if os(macOS)
        VStack(spacing: 0) {
            if navigation.isFindingInMessage || navigation.isReadingFocused {
                HStack(spacing: BrevSpacing.sm) {
                    if navigation.isFindingInMessage {
                        Image(systemName: "magnifyingglass").accessibilityHidden(true)
                        TextField(String(localized: "Find in Message", bundle: .module), text: $query)
                            .textFieldStyle(.roundedBorder)
                            .focused($searching)
                            .onAppear { searching = true }
                            .onExitCommand { navigation.isFindingInMessage = false }
                            .onDisappear { query = ""; appliedQuery = "" }
                            .task(id: query) {
                                if !query.isEmpty { try? await Task.sleep(for: .milliseconds(120)) }
                                guard !Task.isCancelled else { return }
                                appliedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
                            }
                        if !appliedQuery.isEmpty, !found {
                            Text("No matches", bundle: .module).brevFont(.caption)
                        }
                        Button(String(localized: "Done", bundle: .module)) { navigation.isFindingInMessage = false }
                    } else {
                        Button(String(localized: "Find in Message", bundle: .module)) { navigation.isFindingInMessage = true }
                        Spacer()
                    }
                    if navigation.isReadingFocused {
                        Button(String(localized: "Exit Focus Reading", bundle: .module)) { navigation.isReadingFocused = false }
                    }
                }
                .controlSize(.small)
                .padding(BrevSpacing.sm)
                Divider()
            }
            content.environment(\.readerFindQuery, navigation.isFindingInMessage ? appliedQuery : "")
                .onPreferenceChange(ReaderMatchPreference.self) { found = $0 }
        }
        #else
        content
        #endif
    }
}

/// Retains just the current body's segmentation, never a mailbox-wide cache.
final class PlainReaderCache {
    private var text: String?
    private var revision: Int?
    private var segments: [PlainBodyQuoteSegment] = []
    private(set) var foldedIndex: Int?

    func resolve(_ value: String, revision: Int) -> [PlainBodyQuoteSegment] {
        if revision != self.revision || text != value {
            self.revision = revision
            text = value
            segments = PlainBodyQuoteSegmentation.segments(of: value)
            foldedIndex = segments.indices.last.flatMap { Self.folds(segments, at: $0) ? $0 : nil }
        }
        return segments
    }

    static func folds(_ parts: [PlainBodyQuoteSegment], at index: Int) -> Bool {
        guard index > 0, index == parts.count - 1, case .quote(let quote) = parts[index],
              parts[..<index].contains(where: { part in
                  if case .text(let text) = part { return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                  return false
              }) else { return false }
        return quote.utf8.count > 600 || quote.split(separator: "\n", maxSplits: 5).count > 5
    }
}

struct ReaderText: View {
    @Environment(\.readerFindQuery) private var query
    @Environment(\.brevTheme) private var theme
    private let plain: String?
    private let rich: AttributedString?

    init(_ text: String) { plain = text; rich = nil }
    init(_ text: AttributedString) { plain = nil; rich = text }

    var body: some View {
        if query.isEmpty {
            if let rich { Text(rich) } else { Text(verbatim: plain ?? "") }
        } else {
            ReaderMatches(value: rich ?? AttributedString(plain ?? ""), query: query, color: theme.accent.color.opacity(0.35))
        }
    }

    nonisolated static func highlight(_ value: AttributedString, query: String, color: Color) -> AttributedString {
        guard !query.isEmpty else { return value }
        var result = value
        var start = result.startIndex
        while start < result.endIndex,
              let match = result[start...].range(of: query, options: [.caseInsensitive, .diacriticInsensitive]),
              match.upperBound > start {
            if Task.isCancelled { return value }
            result[match].backgroundColor = color
            start = match.upperBound
        }
        return result
    }
}

/// Matching long threads can take more than a frame. Cancel superseded work on edits.
private struct ReaderMatches: View {
    struct Request: Equatable {
        let value: AttributedString
        let query: String
        let color: Color

        nonisolated func run() async -> AttributedString {
            ReaderText.highlight(value, query: query, color: color)
        }
    }

    let value: AttributedString
    let query: String
    let color: Color
    @State private var result: (Request, AttributedString)?

    var body: some View {
        let input = Request(value: value, query: query, color: color)
        let marked = result?.0 == input ? result?.1 : nil
        Text(marked ?? value)
            .preference(key: ReaderMatchPreference.self, value: marked != nil && marked != value)
            .task(id: input) {
                let match = await input.run()
                guard !Task.isCancelled else { return }
                result = (input, match)
            }
    }
}

struct PlainReaderBody: View {
    let text: String
    let revision: Int
    let style: MessageBodyStyle
    var compactSpacing = false
    @Environment(\.brevTheme) private var theme
    @Environment(\.readerFindQuery) private var query
    @State private var cache = PlainReaderCache()
    @State private var expanded = false

    var body: some View {
        let parts = cache.resolve(text, revision: revision)
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            ForEach(parts.indices, id: \.self) { index in
                switch parts[index] {
                case .text(let run):
                    ReaderText(run).foregroundStyle(theme.textPrimary.color)
                case .quote(let run):
                    let foldable = cache.foldedIndex == index && query.isEmpty
                    if foldable { ReaderQuoteToggle(expanded: $expanded) }
                    if !foldable || expanded {
                        HStack(spacing: BrevSpacing.sm) {
                            RoundedRectangle(cornerRadius: 1.5).fill(theme.textTertiary.color).frame(width: 3)
                            ReaderText(run).foregroundStyle(theme.textSecondary.color)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .font(style.swiftUIBodyFont)
        .fontWeight(.regular)
        .lineSpacing(compactSpacing ? 0 : style.swiftUILineSpacing)
        .textSelection(.enabled)
        .modifier(MessageReadingColumn(style: style))
    }
}

struct ReaderQuoteToggle: View {
    @Binding var expanded: Bool
    var body: some View {
        Button { expanded.toggle() } label: {
            Label(expanded ? String(localized: "Hide quoted text", bundle: .module)
                : String(localized: "Show quoted text", bundle: .module),
                systemImage: expanded ? "chevron.up" : "ellipsis")
        }
        .buttonStyle(.borderless)
        .brevFont(.caption)
    }
}
