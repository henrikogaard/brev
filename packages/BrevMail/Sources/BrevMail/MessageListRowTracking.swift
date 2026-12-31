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
import SwiftUI

/// The one AppKit view behind a message row. It marks the row's place for the list's viewport and follows the
/// pointer. A separate `onHover` cost as much as this view does, for every row that scrolls in.
struct MessageListRowTracking: NSViewRepresentable {
    let hoverState: MessageListRowHoverState
    /// The list's viewport and the row's id in it; nil outside a list.
    var marker: MessageListViewportMarker?

    func makeNSView(context: Context) -> MessageListRowTrackingView {
        MessageListRowTrackingView()
    }

    func updateNSView(_ view: MessageListRowTrackingView, context: Context) {
        view.hoverState = hoverState
        guard let marker else { return }
        marker.viewport.register(view, id: marker.id)
        #if DEBUG
        view.checkFirstRowProbe()
        #endif
    }

    static func dismantleNSView(_ view: MessageListRowTrackingView, coordinator: Void) {
        view.hoverState = nil
    }
}

/// Reports whether the pointer rests on the row it lies behind.
final class MessageListRowTrackingView: MessageListRowTrackingBase {
    weak var hoverState: MessageListRowHoverState? {
        didSet {
            if oldValue !== hoverState { oldValue?.isHovered = false }
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        // `.inVisibleRect` keeps the area in step with the view, so it is made once.
        addTrackingArea(NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeInActiveApp, .inVisibleRect],
            owner: self
        ))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// Clicks, drags and menus belong to the row in front.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func mouseEntered(with event: NSEvent) { pointerMoved(event) }

    /// Rows that slid under a resting pointer were left alone; the next movement marks the one it is on.
    override func mouseMoved(with event: NSEvent) { pointerMoved(event) }

    override func mouseExited(with event: NSEvent) { setHovered(false) }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { setHovered(false) }
    }

    private func pointerMoved(_ event: NSEvent) {
        guard hoverState?.isHovered == false, !MailLiveScrollMonitor.shared.isLiveScrolling,
              !isCovered(at: event.locationInWindow) else { return }
        setHovered(true)
    }

    /// A tracking area also reports the pointer above whatever covers the list: the toolbar, a banner, a palette.
    private func isCovered(at location: NSPoint) -> Bool {
        guard let list = enclosingScrollView?.documentView, let frame = window?.contentView?.superview,
              let hit = frame.hitTest(location) else { return false }
        return !hit.isDescendant(of: list)
    }

    private func setHovered(_ hovered: Bool) {
        guard let hoverState, hoverState.isHovered != hovered else { return }
        hoverState.isHovered = hovered
    }
}

#if DEBUG
typealias MessageListRowTrackingBase = FirstRowMarker

extension MessageListRowTrackingView {
    /// Reports the first row the launch harness sees; idle otherwise.
    func checkFirstRowProbe() { checkVisibilityAfterLayout() }
}
#else
typealias MessageListRowTrackingBase = NSView
#endif
#endif
