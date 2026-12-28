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
    @Environment(\.brevTheme) private var theme

    let navigation: MailNavigationState
    @State private var query: String
    @State private var appliedQuery: String
    @State private var groups: [ReaderMatchGroup] = []
    @State private var cursor = 0

    init(navigation: MailNavigationState, initialQuery: String = "") {
        self.navigation = navigation
        _query = State(initialValue: initialQuery)
        _appliedQuery = State(initialValue: initialQuery.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    func body(content: Content) -> some View {
        #if os(macOS)
        let pending = query.trimmingCharacters(in: .whitespacesAndNewlines) != appliedQuery
        let matches = pending ? nil : ReaderMatchList(query: appliedQuery, groups: groups)
        VStack(spacing: 0) {
            if navigation.isFindingInMessage || navigation.isReadingFocused {
                HStack(spacing: BrevSpacing.sm) {
                    if navigation.isFindingInMessage {
                        BrevSearchField(
                            text: $query,
                            prompt: String(localized: "Find in Message", bundle: .module),
                            focusRequestID: 1,
                            onCommand: { command in
                                if command == #selector(NSResponder.cancelOperation(_:)) {
                                    navigation.isFindingInMessage = false
                                    return true
                                }
                                guard command == #selector(NSResponder.insertNewline(_:))
                                    || command == #selector(NSResponder.insertLineBreak(_:)) else { return false }
                                if let matches {
                                    cursor = matches.offset(cursor + (NSEvent.modifierFlags.contains(.shift) ? -1 : 1))
                                }
                                return true
                            }
                        )
                        if let matches {
                            if matches.count == 0 {
                                Text("No matches", bundle: .module)
                                    .brevFont(.caption)
                                    .foregroundStyle(theme.textSecondary.color)
                                    .fixedSize()
                            } else {
                                let position = String(
                                    localized: "\(matches.offset(cursor) + 1) of \(matches.count)",
                                    bundle: .module
                                )
                                Text(verbatim: position)
                                    .brevFont(.caption).monospacedDigit()
                                    .foregroundStyle(theme.textSecondary.color)
                                    .fixedSize()
                                    .accessibilityElement(children: .ignore)
                                    .accessibilityLabel(Text(verbatim: position))
                                HStack(spacing: 0) {
                                    BrevIconButton(
                                        systemName: "chevron.up", accessibilityLabel: "Previous match", bundle: .module,
                                        iconSize: 12, macHitSize: 24
                                    ) { cursor = matches.offset(cursor - 1) }
                                    BrevIconButton(
                                        systemName: "chevron.down", accessibilityLabel: "Next match", bundle: .module,
                                        iconSize: 12, macHitSize: 24
                                    ) { cursor = matches.offset(cursor + 1) }
                                }
                            }
                        } else if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, pending || !groups.isEmpty {
                            ProgressView().controlSize(.small)
                        }
                        BrevButton("Done", style: .secondary, bundle: .module) {
                            navigation.isFindingInMessage = false
                        }
                    } else {
                        BrevButton("Find in Message", style: .secondary, bundle: .module) {
                            navigation.isFindingInMessage = true
                        }
                        Spacer()
                    }
                    if navigation.isReadingFocused {
                        BrevButton("Exit Focus Reading", style: .secondary, bundle: .module) {
                            navigation.isReadingFocused = false
                        }
                        .keyboardShortcut(navigation.isFindingInMessage ? nil : .cancelAction)
                    }
                }
                .padding(.horizontal, BrevSpacing.md)
                .padding(.vertical, BrevSpacing.xs)
                BrevDivider()
            }
            content.environment(\.readerFindQuery, navigation.isFindingInMessage ? appliedQuery : "")
                .environment(\.readerMatchTarget, matches?.target(at: cursor))
                .onPreferenceChange(ReaderMatchPreference.self) { groups = $0 }
        }
        // Keep the debounce on the reader. AppKit can replace the field editor
        // when focus changes, independently of the displayed message.
        .onChange(of: navigation.isFindingInMessage) { _, open in
            if !open {
                query = ""
                appliedQuery = ""
                cursor = 0
            }
        }
        .task(id: query) {
            let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed != appliedQuery else { return }
            if !trimmed.isEmpty { try? await Task.sleep(for: .milliseconds(120)) }
            guard !Task.isCancelled else { return }
            cursor = 0
            appliedQuery = trimmed
        }
        #else
        content
        #endif
    }
}

/// Retains the current body's segmentation and at most one short search.
final class PlainReaderCache {
    private var text: String?
    private var revision: Int?
    private var segments: [PlainBodyQuoteSegment] = []
    private(set) var foldedIndex: Int?
    private var lastSearch: (ReaderMatchRequest, [ReaderMatchRun])?

    // Keep the first paint of a short reply and its Find count in the same
    // update. Reuse run IDs when navigating between hits.
    fileprivate func immediateMatches(_ request: ReaderMatchRequest) -> [ReaderMatchRun]? {
        if let lastSearch, lastSearch.0 == request { return lastSearch.1 }
        let runs = request.compute()
        guard !Task.isCancelled else { return nil }
        lastSearch = (request, runs)
        return runs
    }

    func resolve(_ value: String, revision: Int) -> [PlainBodyQuoteSegment] {
        if revision != self.revision || text != value {
            lastSearch = nil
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

    nonisolated static func prepareSynchronously(_ text: String) -> Prepared {
        let parts = PlainBodyQuoteSegmentation.segments(of: text, checkingCancellation: false)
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
    private let plain: String?
    private let rich: AttributedString?

    init(_ text: String) { plain = text; rich = nil }
    init(_ text: AttributedString) { plain = nil; rich = text }

    var body: some View {
        if query.isEmpty {
            if let rich { Text(rich) } else { Text(verbatim: plain ?? "") }
        } else {
            let value = rich ?? AttributedString(plain ?? "")
            ReaderMatches(input: .rich(value), query: query) { runs in
                if let run = runs?.first { ReaderMarkedText(run: run) } else { Text(value) }
            }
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

private struct ReaderMatchRun {
    let id = UUID()
    let matches: ReaderText.Matches
}

private struct ReaderMatchRequest: Equatable {
    enum Input: Equatable {
        case rich(AttributedString)
        case plain([PlainBodyQuoteSegment])
    }

    let input: Input
    let query: String
    let color: Color

    nonisolated func run() async -> [ReaderMatchRun] { compute() }

    nonisolated func compute() -> [ReaderMatchRun] {
        func match(_ value: AttributedString) -> ReaderMatchRun {
            ReaderMatchRun(matches: ReaderText.matches(value, query: query, color: color))
        }
        switch input {
        case .rich(let value):
            return [match(value)]
        case .plain(let parts):
            var runs: [ReaderMatchRun] = []
            for part in parts {
                guard !Task.isCancelled else { return [] }
                switch part {
                case .text(let text), .quote(let text):
                    runs.append(match(AttributedString(text)))
                }
            }
            return runs
        }
    }
}

/// Publish one complete, ordered result from outside the selectable body.
/// Individual quote views can be folded or recreated while a search is running.
private struct ReaderMatches<Content: View>: View {
    let input: ReaderMatchRequest.Input
    let query: String
    @ViewBuilder let content: ([ReaderMatchRun]?) -> Content
    @Environment(\.brevTheme) private var theme
    @State private var result: (ReaderMatchRequest, [ReaderMatchRun])?
    @State private var pendingID = UUID()

    var body: some View {
        let request = ReaderMatchRequest(input: input, query: query, color: theme.accent.color.opacity(0.35))
        let runs = result?.0 == request ? result?.1 : nil
        let groups = runs?.map {
            ReaderMatchGroup(id: $0.id, query: query, count: $0.matches.ranges.count)
        } ?? [ReaderMatchGroup(id: pendingID, query: query, count: nil)]
        content(runs)
            .preference(key: ReaderMatchPreference.self, value: groups)
            .task(id: request) {
                let matches = await request.run()
                guard !Task.isCancelled else { return }
                result = (request, matches)
            }
    }
}

private struct ReaderMarkedText: View {
    let run: ReaderMatchRun
    @Environment(\.readerMatchTarget) private var target
    @Environment(\.brevTheme) private var theme

    var body: some View {
        if let target, target.id == run.id, run.matches.ranges.indices.contains(target.index) {
            selected(run.matches, at: target.index)
        } else {
            Text(run.matches.value)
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
    var messageID: String?
    @Environment(\.brevTheme) private var theme
    @Environment(\.readerFindQuery) private var query
    @State private var cache = PlainReaderCache()
    @State private var expanded = false
    private struct Request: Equatable {
        let text: String
        let revision: Int
    }

    /// Normal-sized plain-text bodies and stalled-HTML fallbacks segment directly
    /// on the main actor (<0.5 ms up to 64 KiB) so fallback rendering never blocks
    /// behind a saturated Swift cooperative thread pool.
    static let synchronousSegmentationByteLimit = 65536

    @State private var prepared: (Request, PlainReaderCache.Prepared)?
    @State private var preparationGeneration = 0

    var body: some View {
        // Normal bodies paint right away. Very large payloads segment off the
        // main thread instead of splitting during a view update.
        let request = Request(text: text, revision: revision)
        Group {
            if text.utf8.count <= Self.synchronousSegmentationByteLimit {
                let parts = cache.resolve(text, revision: revision)
                segments(parts, foldedIndex: cache.foldedIndex)
            } else if let prepared, prepared.0 == request {
                segments(prepared.1.parts, foldedIndex: prepared.1.foldedIndex)
            } else {
                BrevSkeletonText(lineCount: 6)
                    .onChange(of: request, initial: true) { _, targetRequest in
                        preparationGeneration &+= 1
                        let generation = preparationGeneration
                        DispatchQueue.global(qos: .userInitiated).async {
                            let result = PlainReaderCache.prepareSynchronously(targetRequest.text)
                            DispatchQueue.main.async {
                                if generation == preparationGeneration {
                                    prepared = (targetRequest, result)
                                }
                            }
                        }
                    }
            }
        }
        .onChange(of: messageID) { _, _ in
            if expanded { expanded = false }
        }
    }

    @ViewBuilder
    private func segments(_ parts: [PlainBodyQuoteSegment], foldedIndex: Int?) -> some View {
        if query.isEmpty {
            rendered(parts, foldedIndex: foldedIndex, matches: nil)
        } else if text.utf8.count <= 512, query.utf8.count <= 128,
                  let runs = cache.immediateMatches(ReaderMatchRequest(
                      input: .plain(parts), query: query, color: theme.accent.color.opacity(0.35)
                  )) {
            rendered(parts, foldedIndex: nil, matches: runs)
                .preference(key: ReaderMatchPreference.self, value: runs.map {
                    ReaderMatchGroup(id: $0.id, query: query, count: $0.matches.ranges.count)
                })
        } else {
            ReaderMatches(input: .plain(parts), query: query) { runs in
                rendered(parts, foldedIndex: nil, matches: runs)
            }
        }
    }

    @ViewBuilder
    private func line(_ text: String, match: ReaderMatchRun?) -> some View {
        if let match { ReaderMarkedText(run: match) } else { Text(verbatim: text) }
    }

    private func rendered(
        _ parts: [PlainBodyQuoteSegment], foldedIndex: Int?, matches: [ReaderMatchRun]?
    ) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            ForEach(parts.indices, id: \.self) { index in
                switch parts[index] {
                case .text(let run):
                    line(run, match: matches?[index]).foregroundStyle(theme.textPrimary.color)
                case .quote(let run):
                    let foldable = foldedIndex == index
                    if foldable { ReaderQuoteToggle(expanded: $expanded) }
                    if !foldable || expanded {
                        HStack(spacing: BrevSpacing.sm) {
                            RoundedRectangle(cornerRadius: 1.5).fill(theme.textTertiary.color).frame(width: 3)
                            line(run, match: matches?[index]).foregroundStyle(theme.textSecondary.color)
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
    @Environment(\.brevTheme) private var theme
    @Binding var expanded: Bool
    var body: some View {
        Button { expanded.toggle() } label: {
            Label(expanded ? String(localized: "Hide Quoted Text", bundle: .module)
                : String(localized: "Show Quoted Text", bundle: .module),
                systemImage: expanded ? "chevron.up" : "ellipsis")
        }
        .buttonStyle(.borderless)
        .foregroundStyle(theme.accent.color)
        .brevFont(.caption)
    }
}
