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

struct ReaderMatchGroup: Equatable {
    let id: UUID
    let query: String
    let count: Int?
}

struct ReaderMatchTarget: Equatable {
    let id: UUID
    let index: Int
}

private struct ReaderMatchTargetKey: EnvironmentKey {
    static let defaultValue: ReaderMatchTarget? = nil
}

extension EnvironmentValues {
    var readerMatchTarget: ReaderMatchTarget? {
        get { self[ReaderMatchTargetKey.self] }
        set { self[ReaderMatchTargetKey.self] = newValue }
    }
}

/// Preserve view order across runs, quoted text and expanded cards. An
/// unfinished search is different from a search with no hits.
struct ReaderMatchList: Equatable {
    let groups: [ReaderMatchGroup]
    let count: Int

    init?(query: String, groups: [ReaderMatchGroup]) {
        guard !query.isEmpty, !groups.isEmpty,
              groups.allSatisfy({ $0.query == query && $0.count != nil }) else { return nil }
        self.groups = groups
        count = groups.reduce(0) { $0 + ($1.count ?? 0) }
    }

    func offset(_ index: Int) -> Int {
        count == 0 ? 0 : ((index % count) + count) % count
    }

    func target(at index: Int) -> ReaderMatchTarget? {
        var local = offset(index)
        for group in groups {
            let size = group.count ?? 0
            if local < size { return ReaderMatchTarget(id: group.id, index: local) }
            local -= size
        }
        return nil
    }
}

struct ReaderMatchPreference: PreferenceKey {
    static let defaultValue: [ReaderMatchGroup] = []
    static func reduce(value: inout [ReaderMatchGroup], nextValue: () -> [ReaderMatchGroup]) {
        value.append(contentsOf: nextValue())
    }
}

#if os(macOS)
/// Move the outer scroll view, even when the matched run is taller than
/// its viewport. Leave keyboard focus and the body selection alone.
struct ReaderMatchAnchor: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let marker = NSView()
        DispatchQueue.main.async { [weak marker] in
            guard let marker, marker.window != nil else { return }
            marker.window?.contentView?.layoutSubtreeIfNeeded()
            marker.scrollToVisible(marker.bounds.insetBy(dx: 0, dy: -28))
        }
        return marker
    }

    func updateNSView(_ view: NSView, context: Context) {}
}
#endif

/// Owns transient reader chrome so typing in Find does not redraw the mailbox.
struct ReaderTools: ViewModifier {
    let navigation: MailNavigationState
    @State private var query: String
    @State private var appliedQuery = ""
    @FocusState private var searching: Bool
    @State private var groups: [ReaderMatchGroup] = []
    @State private var cursor = 0

    init(navigation: MailNavigationState, initialQuery: String = "") {
        self.navigation = navigation
        _query = State(initialValue: initialQuery)
    }

    func body(content: Content) -> some View {
        #if os(macOS)
        let pending = query.trimmingCharacters(in: .whitespacesAndNewlines) != appliedQuery
        let matches = pending ? nil : ReaderMatchList(query: appliedQuery, groups: groups)
        VStack(spacing: 0) {
            if navigation.isFindingInMessage || navigation.isReadingFocused {
                HStack(spacing: BrevSpacing.sm) {
                    if navigation.isFindingInMessage {
                        Image(systemName: "magnifyingglass").accessibilityHidden(true)
                        TextField(String(localized: "Find in Message", bundle: .module), text: $query)
                            .textFieldStyle(.roundedBorder)
                            .autocorrectionDisabled()
                            .focused($searching)
                            .onAppear { searching = true }
                            .onSubmit {
                                guard let matches else { return }
                                cursor = matches.offset(cursor + (NSEvent.modifierFlags.contains(.shift) ? -1 : 1))
                                searching = true
                            }
                            .onKeyPress(.return, phases: .down) { event in
                                guard event.modifiers.contains(.shift), let matches else { return .ignored }
                                cursor = matches.offset(cursor - 1)
                                return .handled
                            }
                            .onExitCommand { navigation.isFindingInMessage = false }
                            .onDisappear { query = ""; appliedQuery = "" }
                            .task(id: query) {
                                if !query.isEmpty { try? await Task.sleep(for: .milliseconds(120)) }
                                guard !Task.isCancelled else { return }
                                cursor = 0
                                appliedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
                            }
                        if let matches {
                            if matches.count == 0 {
                                Text("No matches", bundle: .module).brevFont(.caption)
                            } else {
                                let position = String(
                                    localized: "\(matches.offset(cursor) + 1) of \(matches.count)",
                                    bundle: .module
                                )
                                Text(verbatim: position)
                                    .brevFont(.caption).monospacedDigit()
                                    .fixedSize()
                                    .accessibilityElement(children: .ignore)
                                    .accessibilityLabel(Text(verbatim: position))
                                Button {
                                    cursor = matches.offset(cursor - 1)
                                } label: {
                                    Label(String(localized: "Previous match", bundle: .module), systemImage: "chevron.up")
                                }.labelStyle(.iconOnly)
                                Button {
                                    cursor = matches.offset(cursor + 1)
                                } label: {
                                    Label(String(localized: "Next match", bundle: .module), systemImage: "chevron.down")
                                }.labelStyle(.iconOnly)
                            }
                        } else if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, pending || !groups.isEmpty {
                            ProgressView().controlSize(.small)
                        }
                        Button(String(localized: "Done", bundle: .module)) { navigation.isFindingInMessage = false }
                    } else {
                        Button(String(localized: "Find in Message", bundle: .module)) { navigation.isFindingInMessage = true }
                        Spacer()
                    }
                    if navigation.isReadingFocused {
                        Button(String(localized: "Exit Focus Reading", bundle: .module)) { navigation.isReadingFocused = false }
                            .keyboardShortcut(navigation.isFindingInMessage ? nil : .cancelAction)
                    }
                }
                .controlSize(.small)
                .padding(BrevSpacing.sm)
                Divider()
            }
            content.environment(\.readerFindQuery, navigation.isFindingInMessage ? appliedQuery : "")
                .environment(\.readerMatchTarget, matches?.target(at: cursor))
                .onPreferenceChange(ReaderMatchPreference.self) { groups = $0 }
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

    struct Prepared: Sendable {
        let parts: [PlainBodyQuoteSegment]
        let foldedIndex: Int?
    }

    nonisolated static func prepare(_ text: String) async -> Prepared? {
        guard !Task.isCancelled else { return nil }
        let parts = PlainBodyQuoteSegmentation.segments(of: text, checkingCancellation: true)
        guard !Task.isCancelled else { return nil }
        return Prepared(parts: parts, foldedIndex: parts.indices.last.flatMap { folds(parts, at: $0) ? $0 : nil })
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
        matches(value, query: query, color: color).value
    }

    struct Matches {
        let value: AttributedString
        let ranges: [Range<AttributedString.Index>]
    }

    nonisolated static func matches(_ value: AttributedString, query: String, color: Color) -> Matches {
        guard !query.isEmpty else { return Matches(value: value, ranges: []) }
        var ranges: [Range<AttributedString.Index>] = []
        var result = value
        var start = result.startIndex
        while start < result.endIndex,
              let match = result[start...].range(of: query, options: [.caseInsensitive, .diacriticInsensitive]),
              match.upperBound > start {
            if Task.isCancelled { break }
            ranges.append(match)
            result[match].backgroundColor = color
            start = match.upperBound
        }
        return Matches(value: result, ranges: ranges)
    }
}

/// Matching long threads can take more than a frame. Cancel superseded work on edits.
private struct ReaderMatches: View {
    struct Request: Equatable {
        let value: AttributedString
        let query: String
        let color: Color

        nonisolated func run() async -> ReaderText.Matches {
            ReaderText.matches(value, query: query, color: color)
        }
    }

    let value: AttributedString
    let query: String
    let color: Color
    @State private var result: (Request, ReaderText.Matches)?
    @State private var id = UUID()
    @Environment(\.readerMatchTarget) private var target
    @Environment(\.brevTheme) private var theme

    var body: some View {
        let input = Request(value: value, query: query, color: color)
        let marked = result?.0 == input ? result?.1 : nil
        Group {
            if let marked, let target, target.id == id, marked.ranges.indices.contains(target.index) {
                selected(marked, at: target.index)
            } else {
                Text(marked?.value ?? value)
            }
        }
        .preference(key: ReaderMatchPreference.self, value: [
            ReaderMatchGroup(id: id, query: query, count: marked?.ranges.count)
        ])
        .task(id: input) {
            let match = await input.run()
            guard !Task.isCancelled else { return }
            result = (input, match)
        }
    }

    private func selected(_ marked: ReaderText.Matches, at index: Int) -> some View {
        let range = marked.ranges[index]
        var current = marked.value
        current[range].backgroundColor = theme.accent.color.opacity(0.6)
        current[range].underlineStyle = Text.LineStyle(pattern: .solid)
        return Text(current)
            .overlay(alignment: .topLeading) {
                #if os(macOS)
                // Match the displayed font, line spacing and wrapping exactly.
                // Only the selected run needs the hidden layout measurement.
                Text(AttributedString(current[..<range.upperBound]))
                    .fixedSize(horizontal: false, vertical: true).hidden()
                    .overlay(alignment: .bottomLeading) {
                        ReaderMatchAnchor().frame(width: 1, height: 1).id(index)
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                #endif
            }
    }
}

/// Retain one styled body per view. Reading platform font descriptors
/// stays on the main actor, yielding regularly during large imports.
struct NativeReaderBody: View {
    let value: AttributedString
    let style: MessageBodyStyle
    private struct Request: Equatable {
        let value: AttributedString
        let style: MessageBodyStyle
    }

    @State private var styled: (Request, AttributedString)?

    var body: some View {
        let input = Request(value: value, style: style)
        Group {
            if let styled, styled.0 == input {
                ReaderText(styled.1)
            } else {
                BrevSkeletonText(lineCount: 5)
            }
        }
        .task(id: input) {
            guard styled?.0 != input, let result = await style.prepareNativeBody(value), !Task.isCancelled else { return }
            styled = (input, result)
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
    private struct Request: Equatable {
        let text: String
        let revision: Int
    }

    @State private var prepared: (Request, PlainReaderCache.Prepared)?

    var body: some View {
        // Small previews can paint right away. Large input never gets split,
        // trimmed or joined on the main thread during a view update.
        let request = Request(text: text, revision: revision)
        Group {
            if text.utf8.count <= 4096 {
                let parts = cache.resolve(text, revision: revision)
                segments(parts, foldedIndex: cache.foldedIndex)
            } else if let prepared, prepared.0 == request {
                segments(prepared.1.parts, foldedIndex: prepared.1.foldedIndex)
            } else {
                BrevSkeletonText(lineCount: 6)
                    .task(id: request) {
                        guard let result = await PlainReaderCache.prepare(text), !Task.isCancelled else { return }
                        prepared = (request, result)
                    }
            }
        }
    }

    private func segments(_ parts: [PlainBodyQuoteSegment], foldedIndex: Int?) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            ForEach(parts.indices, id: \.self) { index in
                switch parts[index] {
                case .text(let run):
                    ReaderText(run).foregroundStyle(theme.textPrimary.color)
                case .quote(let run):
                    let foldable = foldedIndex == index && query.isEmpty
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
