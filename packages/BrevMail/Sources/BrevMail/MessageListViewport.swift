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

import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// The row starting a deep window can disappear on delete or rethreading.
/// Follow its successor, then fall back to the prior offset for bulk edits.
struct MessageListWindowStart: Equatable {
    let id: String
    let successorID: String?
    let sectionID: AnyHashable?
    let offset: Int
}

/// Retain mail metadata for filtering, shortcuts and selection, but give
/// List only a bounded slice of parents. A move always overlaps the prior
/// window so the reader can keep their current row at the same pixel.
struct MessageListWindow<Section: Identifiable, Item: Identifiable> where Item.ID == String {
    struct Group: Identifiable {
        let section: Section
        let rows: [Item]
        var id: Section.ID { section.id }
    }

    let groups: [Group]
    let rows: [Item]
    let bounds: Range<Int>
    let count: Int
    private let allGroups: [Group]
    private let allRows: [Item]
    private let position: ((String) -> Int?)?

    init(
        rows: [Item], sections: [Section], members: (Section) -> [Item],
        start: MessageListWindowStart?, enabled: Bool = true, position: ((String) -> Int?)? = nil
    ) {
        self.position = position
        allRows = rows
        let original = sections.map { Group(section: $0, rows: members($0)) }
        allGroups = original
        let total = original.isEmpty ? rows.count : original.reduce(0) { $0 + $1.rows.count }
        count = total
        let limit = MessageListViewport.capacity
        guard enabled, total > limit else {
            groups = original
            self.rows = rows
            bounds = 0 ..< total
            return
        }

        func index(_ id: String) -> Int? {
            if let position { return position(id) }
            return Self.index(of: id, rows: rows, groups: original)
        }
        func resolve(_ start: MessageListWindowStart) -> Int {
            // Pinned and collapsed sections cannot use the full-list index.
            // Tail loads and redraws usually leave the anchor at its old offset.
            if position == nil, (0 ..< total).contains(start.offset),
               Self.row(at: start.offset, rows: rows, groups: original)?.id == start.id {
                return start.offset
            }
            if let row = index(start.id) ?? start.successorID.flatMap(index) { return row }
            // A disclosure can hide the entire slice within a large date
            // group. Keep its header reachable so the user can reopen it.
            if let sectionID = start.sectionID {
                var offset = 0
                for group in original {
                    if group.rows.isEmpty, AnyHashable(group.id) == sectionID { return offset }
                    offset += group.rows.count
                }
            }
            return start.offset
        }
        let first = start.map(resolve) ?? 0
        let lower = min(first, total - limit)
        let range = lower ..< lower + limit
        bounds = range
        self.rows = original.isEmpty ? Array(rows[range]) : []
        var offset = 0
        groups = original.compactMap { group in
            let end = offset + group.rows.count
            defer { offset = end }
            // Collapsed sections still need their disclosure header.
            if group.rows.isEmpty {
                return range.contains(offset) || (offset == total && range.upperBound == total) ? group : nil
            }
            guard offset < range.upperBound, end > range.lowerBound else { return nil }
            let first = max(range.lowerBound - offset, 0)
            let last = min(range.upperBound, end) - offset
            if first == 0, last == group.rows.count { return group }
            return Group(section: group.section, rows: Array(group.rows[first ..< last]))
        }
    }

    var hasNewer: Bool { bounds.lowerBound > 0 }
    var hasOlder: Bool { bounds.upperBound < count }

    func start(movingForward forward: Bool) -> MessageListWindowStart? {
        let step = MessageListViewport.capacity / 3
        return start(at: bounds.lowerBound + (forward ? step : -step))
    }

    func start(at offset: Int) -> MessageListWindowStart? {
        let first = min(offset, count - MessageListViewport.capacity)
        guard first > 0, let firstRow = Self.row(at: first, rows: allRows, groups: allGroups) else { return nil }
        return MessageListWindowStart(
            id: firstRow.id, successorID: Self.row(at: first + 1, rows: allRows, groups: allGroups)?.id,
            sectionID: firstRow.sectionID, offset: first
        )
    }

    private static func row(at offset: Int, rows: [Item], groups: [Group]) -> (id: String, sectionID: AnyHashable?)? {
        if groups.isEmpty { return (rows[offset].id, nil) }
        var position = offset
        for group in groups {
            if position < group.rows.count { return (group.rows[position].id, AnyHashable(group.id)) }
            position -= group.rows.count
        }
        return nil
    }

    func index(of id: String) -> Int? {
        if let position { return position(id) }
        return Self.index(of: id, rows: allRows, groups: allGroups)
    }

    private static func index(of id: String, rows: [Item], groups: [Group]) -> Int? {
        if groups.isEmpty { return rows.firstIndex { $0.id == id } }
        var position = 0
        for group in groups {
            if let index = group.rows.firstIndex(where: { $0.id == id }) { return position + index }
            position += group.rows.count
        }
        return nil
    }
}

/// Markers exist only in realized cells. No geometry preference tree,
/// scrolling timer, layout invalidation or published state per pixel.
@Observable
@MainActor
final class MessageListViewport {
    #if os(macOS)
    typealias Marker = NSView
    private typealias NativeScrollView = NSScrollView
    #else
    typealias Marker = UIView
    private typealias NativeScrollView = UIScrollView
    #endif
    private typealias MarkerGeometry = (offset: CGFloat, height: CGFloat, isAtTop: Bool, scroll: NativeScrollView)

    nonisolated static let capacity = 480
    private(set) var start: MessageListWindowStart?
    private(set) var revision = 0
    @ObservationIgnored private var anchors: [(id: String, offset: CGFloat)] = []
    @ObservationIgnored private var markers = NSMapTable<Marker, NSString>.weakToStrongObjects()
    @ObservationIgnored private var waitingForRow: String?
    #if os(macOS)
    @ObservationIgnored private weak var listScrollView: NSScrollView?
    #endif

    /// A second window shift must wait for the final offset correction or cancellation.
    var hasPendingRestore: Bool { !anchors.isEmpty }

    init() {
        #if os(macOS)
        // Listens from here on; made during a scroll it would miss that the list is moving.
        _ = MailLiveScrollMonitor.shared
        #endif
    }

    func register(_ marker: Marker, id: String) {
        markers.setObject(id as NSString, forKey: marker)
        guard waitingForRow == id else { return }
        // Representables can register before they have a superview. Let the
        // current layout finish before looking up the newly attached cell.
        waitingForRow = nil
        finishRestore(of: id, generation: revision)
    }

    func cancelRestore() {
        waitingForRow = nil
        anchors.removeAll()
    }

    func reset() {
        cancelRestore()
        start = nil
    }

    #if os(macOS)
    /// Waits for the list to come to rest before a page of older mail goes in.
    ///
    /// Adding a page takes the list several frames, which showed as a jerk in the middle of every longer scroll.
    /// It ends early when little of the list is left to scroll through.
    func waitForScrollToPause(
        isScrolling: @MainActor () -> Bool = { MailLiveScrollMonitor.shared.isLiveScrolling }
    ) async {
        while isScrolling(), !Task.isCancelled, let left = screensBelow, left > Self.scrollReserve {
            try? await Task.sleep(for: .milliseconds(30))
        }
    }

    nonisolated static let scrollReserve: CGFloat = 0.5

    /// How far the list goes on below what shows, counted in heights of the visible part.
    private var screensBelow: CGFloat? {
        for case let marker as Marker in markers.keyEnumerator() {
            guard let scroll = geometry(of: marker)?.scroll, let document = scroll.documentView else { continue }
            let visible = scroll.contentView.bounds
            guard visible.height > 0 else { return nil }
            return (document.frame.maxY - visible.maxY) / visible.height
        }
        return nil
    }
    #endif

    /// Capture immediately before changing the data, never before an
    /// asynchronous fetch. Someone at the very top should see new arrivals.
    func preservePosition(includingTop: Bool = false) {
        guard !hasPendingRestore else { return }
        var candidates: [(id: String, offset: CGFloat)] = []
        for case let marker as Marker in markers.keyEnumerator() {
            guard let key = markers.object(forKey: marker), let frame = geometry(of: marker),
                  frame.offset < frame.height, frame.offset + marker.bounds.height > 0 else { continue }
            if frame.isAtTop, !includingTop { return }
            #if os(macOS)
            listScrollView = frame.scroll
            #endif
            candidates.append((key as String, frame.offset))
        }
        guard !candidates.isEmpty else { return }
        anchors = candidates.sorted { $0.offset < $1.offset }
        revision &+= 1
    }

    func move(to newStart: MessageListWindowStart?) {
        guard start != newStart, !hasPendingRestore else { return }
        withTransaction(MessageListPageProgress.publication(tailOnly: false)) {
            preservePosition(includingTop: true)
            start = newStart
        }
    }

    /// Only an explicit keyboard jump can replace a pending viewport restore.
    func reveal<Section, Item>(
        _ id: String,
        parent: String?,
        in window: MessageListWindow<Section, Item>,
        proxy: ScrollViewProxy
    ) {
        cancelRestore()
        if window.hasNewer || window.hasOlder,
           let position = window.index(of: parent ?? id), !window.bounds.contains(position) {
            start = window.start(at: position - Self.capacity / 2)
            DispatchQueue.main.async { proxy.scrollTo(id) }
        } else {
            proxy.scrollTo(id)
        }
    }

    func restore<Section, Item>(proxy: ScrollViewProxy, in window: MessageListWindow<Section, Item>) {
        guard let anchor = anchors.first(where: { window.index(of: $0.id) != nil }) else {
            cancelRestore()
            return
        }
        if let index = window.index(of: anchor.id), !window.bounds.contains(index) {
            start = window.start(at: index - Self.capacity / 2)
        }
        let generation = revision
        DispatchQueue.main.async { [weak self] in
            guard let self, revision == generation, hasPendingRestore else { return }
            if !correctOffset(of: anchor.id, to: anchor.offset) {
                // Large bursts and window shifts may have recycled the cell.
                withTransaction(MessageListPageProgress.publication(tailOnly: false)) {
                    proxy.scrollTo(anchor.id, anchor: .top)
                }
            }
            finishRestore(of: anchor.id, generation: generation)
        }
    }

    private func finishRestore(of id: String, generation: Int) {
        DispatchQueue.main.async { [weak self] in
            guard let self, revision == generation, let anchor = anchors.first(where: { $0.id == id }) else { return }
            if correctOffset(of: id, to: anchor.offset) {
                cancelRestore()
                return
            }
            // scrollTo can finish before List creates the destination view.
            // Resume on registration, with a cutoff if that row disappears.
            waitingForRow = id
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(500)) { [weak self] in
                guard let self, revision == generation, waitingForRow == id else { return }
                _ = correctOffset(of: id, to: anchor.offset)
                cancelRestore()
            }
        }
    }

    private func geometry(for id: String) -> MarkerGeometry? {
        // During cell reuse the outgoing marker can still be in the window.
        // Keep looking until a matching row has usable geometry.
        for case let marker as Marker in markers.keyEnumerator() {
            guard markers.object(forKey: marker) as String? == id, let frame = geometry(of: marker) else { continue }
            return frame
        }
        return nil
    }

    #if os(macOS)
    private func geometry(of marker: NSView) -> MarkerGeometry? {
        guard marker.window != nil, !marker.isHiddenOrHasHiddenAncestor, let scroll = marker.enclosingScrollView,
              let document = scroll.documentView, document.isFlipped else { return nil }
        let visible = scroll.contentView.bounds
        let top = visible.minY + scroll.contentInsets.top
        // A recycled SwiftUI background can still have its old frame while
        // the table already knows the destination row's actual position.
        let y: CGFloat
        if let table = document as? NSTableView {
            let row = table.row(for: marker)
            guard row >= 0, row < table.numberOfRows else { return nil }
            y = table.rect(ofRow: row).minY
        } else {
            y = marker.convert(marker.bounds, to: document).minY
        }
        return (y - top, visible.height, top <= 1, scroll)
    }

    func correctOffset(of id: String, to offset: CGFloat) -> Bool {
        listScrollView?.layoutSubtreeIfNeeded()
        guard let frame = geometry(for: id) else { return false }
        let scroll = frame.scroll
        let delta = frame.offset - offset
        if abs(delta) > 0.5 {
            let clip = scroll.contentView
            var target = clip.bounds
            target.origin.y += delta
            clip.scroll(to: clip.constrainBoundsRect(target).origin)
            scroll.reflectScrolledClipView(clip)
        }
        return true
    }
    #else
    private func scrollView(of marker: UIView) -> UIScrollView? {
        var ancestor: UIView? = marker
        while let view = ancestor {
            guard !view.isHidden else { return nil }
            if let scroll = view as? UIScrollView { return scroll }
            ancestor = view.superview
        }
        return nil
    }

    private func geometry(of marker: UIView) -> MarkerGeometry? {
        guard marker.window != nil, let scroll = scrollView(of: marker) else { return nil }
        let visible = scroll.bounds
        let top = visible.minY + scroll.adjustedContentInset.top
        return (marker.convert(marker.bounds, to: scroll).minY - top, visible.height, top <= 1, scroll)
    }

    func correctOffset(of id: String, to offset: CGFloat) -> Bool {
        guard let frame = geometry(for: id) else { return false }
        let scroll = frame.scroll
        let delta = frame.offset - offset
        if abs(delta) > 0.5 {
            let minimum = -scroll.adjustedContentInset.top
            let maximum = scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height
            let y = max(minimum, min(maximum, scroll.contentOffset.y + delta))
            scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: y), animated: false)
        }
        return true
    }
    #endif
}

/// Places a row in its list's viewport. On macOS the row's own `MessageListRowTracking` carries it.
struct MessageListViewportMarker {
    let id: String
    let viewport: MessageListViewport
}

#if os(macOS)
/// An opt-in marker for the isolated launch harness. Loading headers can
/// finish well before AppKit attaches the first row in the visible area.
#if DEBUG
@MainActor
final class FirstRowProbe {
    static let launch = FirstRowProbe(enabled: ProcessInfo.processInfo.environment["BREV_PERF_FIRST_ROW"] == "1") {
        MailUIPerformanceDiagnostics.logFirstVisibleRow()
    }

    private(set) var pending: Bool
    private let report: () -> Void

    init(enabled: Bool, report: @escaping () -> Void) {
        pending = enabled
        self.report = report
    }

    func record() {
        guard pending else { return }
        pending = false
        report()
    }
}

class FirstRowMarker: NSView {
    var probe = FirstRowProbe.launch
    private var scheduled = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        checkVisibilityAfterLayout()
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        checkVisibilityAfterLayout()
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        // AppKit can resize a leaf without calling its layout method.
        checkVisibilityAfterLayout()
    }

    override func layout() {
        super.layout()
        checkVisibilityAfterLayout()
    }

    override func viewWillDraw() {
        super.viewWillDraw()
        // An ancestor can reveal a clipped row without resizing the marker.
        checkVisibilityAfterLayout()
    }

    func checkVisibilityAfterLayout() {
        guard probe.pending, !scheduled, window != nil else { return }
        scheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            scheduled = false
            guard probe.pending, window != nil, !isHiddenOrHasHiddenAncestor,
                  !frame.isEmpty, enclosingScrollView != nil else { return }
            // On a non-clipping view, visibleRect can extend beyond its bounds.
            let visibleBounds = visibleRect.intersection(bounds)
            guard !visibleBounds.isEmpty else { return }
            probe.record()
        }
    }
}
#endif
#else
extension MessageListViewportMarker: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView { UIView() }
    func updateUIView(_ view: UIView, context: Context) { viewport.register(view, id: id) }
}
#endif
