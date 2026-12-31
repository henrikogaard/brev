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
import BrevBackend
@testable import BrevMail
import BrevThemes
import Observation
import SwiftUI
import Testing

@Suite("Message list row gesture delivery", .serialized)
@MainActor
struct MessageListRowGestureTests {
    @Test("thread disclosure works before and after hover without changing selection", arguments: [600.0, 340.0, 190.0])
    func persistentDisclosure(width: Double) async throws {
        let fixture = HostedGestureRow(selected: false, expanded: false, width: width)
        defer { fixture.close() }
        try await fixture.waitForChevron()
        let point = try fixture.chevronCenter()
        fixture.click(point)
        try await fixture.waitUntil("expand callback") { fixture.toggles == 1 }
        #expect(fixture.toggles == 1)
        #expect(fixture.activations == 0)
        #expect(fixture.state.expanded)
        #expect(fixture.state.selectedID == "child")
        try await fixture.hover()
        try fixture.click(fixture.chevronCenter())
        try await fixture.waitUntil("collapse callback") { fixture.toggles == 2 }
        #expect(fixture.toggles == 2)
        #expect(fixture.activations == 0)
        #expect(!fixture.state.expanded)
        #expect(fixture.state.selectedID == "child")
        try await fixture.hover(entered: false)
        #expect(try fixture.chevronCenter() == point)
        fixture.click(point)
        try await fixture.waitUntil("expand after hover exit") { fixture.toggles == 3 }
        #expect(fixture.state.expanded)
        #expect(fixture.state.selectedID == "child")
        #expect(fixture.activations == 0)
    }

    @Test("The accessible thread state follows disclosure without changing the reader", arguments: [false, true])
    func accessibleDisclosure(compact: Bool) async throws {
        let fixture = HostedGestureRow(selected: false, expanded: false, compact: compact)
        defer { fixture.close() }
        try await fixture.waitForChevron()
        let collapsed = String(localized: "Collapsed", bundle: .module)
        let expanded = String(localized: "Expanded", bundle: .module)
        _ = try await MailHostedControl.element(in: fixture.window, containing: collapsed)
        try fixture.click(fixture.chevronCenter())
        _ = try await MailHostedControl.element(in: fixture.window, containing: expanded)
        #expect(fixture.toggles == 1 && fixture.state.expanded)
        #expect(fixture.state.selectedID == "child")
        #expect(fixture.activations == 0)
    }

    @Test("expanded thread keeps collapse disclosure visible when a child is selected")
    func expandedDisclosureRemainsVisibleWhenChildSelected() async throws {
        let fixture = HostedGestureRow(selected: false, expanded: true, width: 340)
        defer { fixture.close() }
        try await fixture.waitForChevron()
        let point = try fixture.chevronCenter()
        fixture.click(point)
        try await fixture.waitUntil("collapse callback without hover") { fixture.toggles == 1 }
        #expect(fixture.activations == 0)
        #expect(!fixture.state.expanded)
        #expect(fixture.state.selectedID == "child")
    }

    @Test("hover waits for deferred row geometry and tracking registration")
    func deferredRowHover() async throws {
        let fixture = HostedGestureRow(selected: false, expanded: false, width: 600, deferRow: true)
        defer { fixture.close() }
        let render = Task { @MainActor in
            // Keep real row rendering beyond the former fixed 150 ms wait.
            try await Task.sleep(for: .milliseconds(350))
            fixture.showRow()
        }
        defer { render.cancel() }
        try await fixture.hover()
        try await render.value
        try fixture.click(fixture.chevronCenter())
        try await fixture.waitUntil("deferred row toggle") { fixture.toggles == 1 }
        #expect(fixture.activations == 0)
        #expect(fixture.state.selectedID == "child")
    }

    @Test("selected disclosure routes through wide, compact and stacked layouts",
          arguments: [600.0, 340.0, 150.0], [false, true])
    func chevronDelivery(width: Double, compact: Bool) async throws {
        let fixture = HostedGestureRow(width: width, compact: compact)
        defer { fixture.close() }
        try await fixture.waitForChevron()
        let point = try fixture.chevronCenter()
        let frame = try #require(fixture.toggleFrame)
        #expect(frame.size == CGSize(width: 18, height: 18))
        #expect(CGRect(origin: .zero, size: fixture.rowFrame.size).contains(frame))
        // On the subject line at the row's edge, so every arrival time ends in the same place.
        #expect(frame.minY > 20)
        let distanceFromEdge = CGFloat(width) - frame.maxX
        #expect(abs(distanceFromEdge - 12) < 1)
        fixture.click(point)
        try await fixture.waitUntil("center toggle callback") { fixture.toggles == 1 }
        #expect(fixture.toggles == 1)
        #expect(fixture.activations == 0)
        // Closing the thread narrows its count, which can bring the time back up beside the name.
        let closed = try fixture.chevronCenter()
        fixture.click(CGPoint(x: closed.x - frame.width / 2 - 3, y: closed.y))
        try await fixture.waitUntil("hit-slop toggle callback") { fixture.toggles == 2 }
        #expect(fixture.toggles == 2)
        #expect(fixture.activations == 0)
        fixture.click(CGPoint(x: fixture.rowFrame.minX + 25, y: fixture.rowFrame.midY))
        try await fixture.waitUntil("body activation callback") { fixture.activations == 1 }
        #expect(fixture.activations == 1)
        #expect(fixture.toggles == 2)
    }

    @Test("List-hosted rows route their own coordinates", arguments: [600.0, 190.0])
    func listDelivery(width: Double) async throws {
        let fixture = HostedGestureRow(width: width, inList: true)
        defer { fixture.close() }
        try await fixture.waitForChevron()
        try fixture.click(fixture.chevronCenter())
        try await fixture.waitUntil("List row toggle callback") { fixture.toggles == 1 }
        #expect(fixture.toggles == 1)
        #expect(fixture.activations == 0)
        #expect(fixture.siblingToggles == 0)
        #expect(fixture.siblingActivations == 0)
    }

    @Test("layout changes update the frame and removing the glyph clears it")
    func changedLayoutAndMissingGlyph() async throws {
        let fixture = HostedGestureRow()
        defer { fixture.close() }
        try await fixture.waitForChevron()
        let oldFrame = try #require(fixture.toggleFrame)
        fixture.state.width = 150
        try await fixture.waitUntil("resized row and chevron") {
            fixture.rowFrame.width == 150 && fixture.hasChevron && fixture.toggleFrame != oldFrame
        }
        let frame = try #require(fixture.toggleFrame)
        #expect(frame != oldFrame)
        #expect(frame.minY > oldFrame.minY)
        let point = try fixture.chevronCenter()
        fixture.click(point)
        try await fixture.waitUntil("resized row toggle callback") { fixture.toggles == 1 }
        #expect(fixture.toggles == 1)
        fixture.state.threadCount = 1
        try await fixture.waitUntil("removed chevron preference") { fixture.toggleFrame == .zero }
        #expect(fixture.toggleFrame == .zero)
        fixture.click(point)
        try await fixture.waitUntil("activation after glyph removal") { fixture.activations == 1 }
        #expect(fixture.toggles == 1)
        #expect(fixture.activations == 1)
    }
}

@MainActor
@Observable
private final class GestureRowState {
    var selectedID = "parent"
    var expanded = true
    var width: CGFloat = 340
    var threadCount = 4
}

@MainActor
private final class HostedGestureRow {
    let state = GestureRowState()
    let compact: Bool
    let inList: Bool
    var toggles = 0
    var activations = 0
    var siblingToggles = 0
    var siblingActivations = 0
    var toggleFrame: CGRect?
    var rowFrame = CGRect.zero
    var host: NSHostingView<AnyView>!
    let window: GestureTestWindow

    init(selected: Bool = true, expanded: Bool = true, width: CGFloat = 340, compact: Bool = false, inList: Bool = false,
         deferRow: Bool = false) {
        self.compact = compact
        self.inList = inList
        state.width = width
        state.expanded = expanded
        state.selectedID = selected ? "parent" : "child"
        window = GestureTestWindow(contentRect: CGRect(x: -10000, y: -10000, width: 800, height: 700),
                                   styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.acceptsMouseMovedEvents = true
        host = NSHostingView(rootView: deferRow ? AnyView(EmptyView()) : AnyView(HostedRowContent(fixture: self)))
        host.frame = CGRect(x: 0, y: 0, width: 800, height: 700)
        window.contentView = host
        window.orderFront(nil)
        host.layoutSubtreeIfNeeded()
    }

    func showRow() {
        host.rootView = AnyView(HostedRowContent(fixture: self))
        host.layoutSubtreeIfNeeded()
    }

    func makeRow(sibling: Bool = false) -> some View {
        MessageListRow(
            header: Self.header(sibling ? "sibling" : "parent"),
            threadCount: sibling ? 2 : state.threadCount,
            isSelected: sibling || state.selectedID == "parent", isChecked: false,
            isInSelectionMode: false, isPinned: false, isThreadExpanded: state.expanded,
            showAvatar: false, previewLineCount: 1, isCompactWidth: compact,
            fontFamily: .system, textSize: .medium,
            density: .compact, showsAbsoluteArrivalTime: false, sourceContext: nil,
            isBlockedSender: false, hasFollowUp: false,
            onActivate: { [weak self] in
                guard let self else { return }
                if sibling { siblingActivations += 1 } else {
                    activations += 1
                    state.selectedID = "parent"
                }
            }, onToggleCheck: {},
            onToggleThread: { [weak self] in
                guard let self else { return }
                if sibling { siblingToggles += 1 } else {
                    toggles += 1
                    state.expanded.toggle()
                }
            }
        )
        .frame(width: sibling ? 160 : state.width)
        .onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .named("test.host"))
        } action: { [weak self] frame in
            if !sibling { self?.rowFrame = frame }
        }
        .onPreferenceChange(MessageListThreadTogglePreference.self) { [weak self] frame in
            if !sibling { self?.toggleFrame = frame }
        }
    }

    static func header(_ id: String) -> MessageHeader {
        MessageHeader(id: id, threadID: "thread", folderID: "inbox",
                      from: Correspondent(name: "Fixture Sender", email: "fixture@example.org"),
                      subject: "Fixture thread", snippet: "Fixture preview",
                      date: Date(timeIntervalSince1970: 1_700_000_000), isRead: true)
    }

    var hasChevron: Bool {
        guard let toggleFrame, !toggleFrame.isEmpty else { return false }
        return CGRect(origin: .zero, size: rowFrame.size).contains(toggleFrame)
    }

    var hoverTrackingAreas: [NSTrackingArea] {
        rowTracking?.trackingAreas.filter { $0.options.contains(.mouseEnteredAndExited) } ?? []
    }

    /// The view behind the parent row that follows the pointer.
    private var rowTracking: MessageListRowTrackingView? {
        func all(in view: NSView) -> [MessageListRowTrackingView] {
            (view as? MessageListRowTrackingView).map { [$0] } ?? view.subviews.flatMap { all(in: $0) }
        }
        return all(in: host).first { host.convert($0.bounds, from: $0).midY.rounded() == rowFrame.midY.rounded() }
    }

    func waitForRow() async throws {
        try await waitUntil("row geometry and tracking registration") {
            !rowFrame.isEmpty && toggleFrame != nil && !hoverTrackingAreas.isEmpty
        }
    }

    func waitForChevron() async throws {
        try await waitUntil("published chevron geometry") { hasChevron }
    }

    func waitUntil(_ stage: String, sourceLocation: SourceLocation = #_sourceLocation,
                   _ condition: () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(5))
        repeat {
            host.layoutSubtreeIfNeeded()
            host.updateTrackingAreas()
            if condition() { return }
            try await Task.sleep(for: .milliseconds(10))
        } while clock.now < deadline
        try #require(condition(),
                     "Timed out: \(stage); row=\(rowFrame), chevron=\(String(describing: toggleFrame)), trackingAreas=\(host.trackingAreas.count)",
                     sourceLocation: sourceLocation)
    }

    func chevronCenter() throws -> CGPoint {
        let frame = try #require(toggleFrame)
        try #require(!frame.isEmpty)
        return CGPoint(x: rowFrame.minX + frame.midX, y: rowFrame.minY + frame.midY)
    }

    func close() {
        window.close()
        host.rootView = AnyView(EmptyView())
        window.contentView = nil
    }

    func click(_ point: CGPoint) {
        let location = host.convert(point, to: nil)
        for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
            let event = NSEvent.mouseEvent(with: type, location: location, modifierFlags: [],
                                           timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window.windowNumber, context: nil,
                                           eventNumber: 1, clickCount: 1, pressure: 1)!
            window.sendEvent(event)
        }
    }

    func hover(entered: Bool = true) async throws {
        try await waitForRow()
        let point = entered ? CGPoint(x: rowFrame.midX, y: rowFrame.midY) : CGPoint(x: 2, y: 2)
        let location = host.convert(point, to: nil)
        window.pointerLocation = location
        for area in hoverTrackingAreas {
            let event = HostingTrackingEvent(area: area, point: location, hostWindow: window, entered: entered)
            if entered {
                rowTracking?.mouseEntered(with: event)
            } else {
                rowTracking?.mouseExited(with: event)
            }
        }
        await Task.yield()
        try await waitForChevron()
    }
}

@MainActor
private struct HostedRowContent: View {
    let fixture: HostedGestureRow

    var body: some View {
        Group {
            if fixture.inList {
                List {
                    fixture.makeRow(sibling: true)
                    rows
                }
                .listStyle(.plain)
                .frame(width: fixture.state.width + 32, height: 400)
            } else {
                VStack(alignment: .leading, spacing: 0) { rows }
            }
        }
        .padding(.leading, 90)
        .padding(.top, 120)
        .frame(width: 800, height: 700, alignment: .topLeading)
        .coordinateSpace(name: "test.host")
        .brevTheme(.brevMonoLight)
        .environment(\.locale, Locale(identifier: "en_US_POSIX"))
        .environment(\.timeZone, TimeZone(secondsFromGMT: 0)!)
    }

    @ViewBuilder
    private var rows: some View {
        fixture.makeRow()
        if fixture.state.expanded {
            ThreadInlineChildRow(header: HostedGestureRow.header("child"),
                                 isSelected: fixture.state.selectedID == "child", onSelect: {})
                .frame(width: fixture.state.width)
        }
    }
}

@MainActor
private final class GestureTestWindow: NSWindow {
    var pointerLocation = NSPoint(x: -1, y: -1)

    override var mouseLocationOutsideOfEventStream: NSPoint { pointerLocation }
}

// enterExitEvent has no trackingArea; SwiftUI ignores it for hover delivery.
private final class HostingTrackingEvent: NSEvent {
    let area: NSTrackingArea
    let point: CGPoint
    let hostWindow: NSWindow
    let entered: Bool

    init(area: NSTrackingArea, point: CGPoint, hostWindow: NSWindow, entered: Bool) {
        self.area = area
        self.point = point
        self.hostWindow = hostWindow
        self.entered = entered
        super.init()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }
    override var type: NSEvent.EventType { entered ? .mouseEntered : .mouseExited }
    override var trackingArea: NSTrackingArea? { area }
    override var locationInWindow: NSPoint { point }
    override var window: NSWindow? { hostWindow }
    override var windowNumber: Int { hostWindow.windowNumber }
    override var timestamp: TimeInterval { ProcessInfo.processInfo.systemUptime }
}
#endif
