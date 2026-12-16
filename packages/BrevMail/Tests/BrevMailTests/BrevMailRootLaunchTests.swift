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

#if canImport(UIKit)
import BrevBackend
@testable import BrevMail
import BrevThemes
import Darwin
import SwiftUI
import UIKit
import XCTest

/// Exercises the mailbox launch path with the stack budget from the device crash.
final class BrevMailRootLaunchTests: XCTestCase {
    @MainActor
    func testMailboxFitsPhoneMainThreadStack() throws {
        // Simulator normally has an 8 MiB main-thread stack. Build 6 overflowed
        // the physical phone's 1 MiB stack before its first mailbox frame.
        // A temporary guard page makes that failure reproducible in Release
        // simulator tests without changing application code or thread affinity.
        let restoreStack = try installPhoneStackGuard()
        defer { restoreStack() }

        let root = BrevMailRootView(backend: MockBackend(), onChangeTheme: { _ in })
            .brevTheme(.brevMonoLight)
        let host = UIHostingController(rootView: root)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertGreaterThan(host.view.bounds.width, 0)
        XCTAssertFalse(host.view.subviews.isEmpty)
    }

    @MainActor
    func testSearchReclaimsTheBottomOfThePhoneUntilCancellation() throws {
        struct SearchProbe: View {
            @Environment(\.dismissSearch) private var dismissSearch
            @Environment(\.isSearching) private var searching
            let capture: (DismissSearchAction) -> Void

            var body: some View {
                Color.clear.onChange(of: searching) { if searching { capture(dismissSearch) } }
            }
        }
        let navigation = MailNavigationState()
        let config = MailListSearchConfiguration(showsMailboxScope: true, offersFieldTokens: true,
                                                 offersSuggestions: true, availableExecutions: [])
        var dismiss: DismissSearchAction?
        var contentHeight: CGFloat = 0
        let root = NavigationStack {
            SearchProbe { dismiss = $0 }
                .mailListSearch(navigation: navigation, configuration: config)
        }
        .background {
            GeometryReader { geometry in
                Color.clear.onChange(of: geometry.size.height, initial: true) { _, height in contentHeight = height }
            }
        }
        .workspaceDock(selection: .constant(.mail), placement: .bottom)
        .ignoresSafeArea(.keyboard)
        .brevTheme(.graphite)
        let host = UIHostingController(rootView: root)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        func settle() {
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        }
        settle()
        let restingHeight = contentHeight
        XCTAssertGreaterThan(restingHeight, 0)
        navigation.requestSearchFocus()
        settle()
        XCTAssertGreaterThanOrEqual(contentHeight, restingHeight + 44)
        navigation.searchFreeText = "Power"
        settle()
        XCTAssertGreaterThanOrEqual(contentHeight, restingHeight + 44)
        let cancel = try XCTUnwrap(dismiss)
        cancel()
        settle()
        XCTAssertEqual(navigation.searchFreeText, "")
        XCTAssertEqual(contentHeight, restingHeight)
    }

    @MainActor
    func testFoldingWithAReplyDoesNotReopenSearchFromThePortraitDrawer() {
        let navigation = MailNavigationState()
        let config = MailListSearchConfiguration(showsMailboxScope: true, offersFieldTokens: true,
                                                 offersSuggestions: true, availableExecutions: [])
        let portrait = MailPaneDivisionGeometry(
            frame: CGRect(x: 0, y: 450, width: 669, height: 40), orientation: .horizontal, drawerWidth: 401
        )
        var editor: MailPaneEditor?
        func panes(_ division: MailPaneDivisionGeometry?, drawer: Bool) -> some View {
            MailHingePanes(division: division, editor: Binding(get: { editor }, set: { editor = $0 }),
                           showsDrawer: .constant(drawer)) {
                NavigationStack {
                    Color.clear.mailListSearch(navigation: navigation, configuration: config)
                }
            } reader: {
                Color.clear
            }
            .brevTheme(.graphite)
        }
        let host = UIHostingController(rootView: panes(portrait, drawer: true))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 669, height: 951))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        func settle() {
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        }
        settle()
        navigation.requestSearchFocus()
        settle()
        navigation.searchFreeText = "Power"
        settle()
        XCTAssertEqual(editor, .search)
        host.rootView = panes(portrait, drawer: false)
        settle()
        XCTAssertNil(editor)
        editor = .reply
        host.rootView = panes(nil, drawer: false)
        settle()
        XCTAssertEqual(editor, .reply)
        XCTAssertEqual(navigation.searchFreeText, "Power")
    }

    @MainActor
    func testSwitcherReplacesTheVisiblePaneAndReturnsToMail() {
        let route = BrevWorkspaceRoute()
        var visible: BrevSection?
        let workspace = BrevWorkspace(
            route: route,
            selection: Binding(get: { route.section }, set: { route.open($0) })
        ) { section in
            AnyView(Color.clear
                .onAppear { visible = section }
                .onDisappear {
                    if visible == section { visible = nil }
                }
                .id(section))
        }
        let root = BrevMailRootView(backend: MockBackend())
            .environment(\.brevWorkspace, workspace)
            .brevTheme(.brevMonoLight)
        let host = UIHostingController(rootView: root)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))

        // A binding alone can update the highlighted button without ever
        // replacing Mail. Observe the mounted content in the same window.
        for section in [BrevSection.calendar, .contacts, .tasks, .mail] {
            workspace.open(section)
            let expected = section == .mail ? nil : section
            let deadline = Date().addingTimeInterval(3)
            repeat {
                window.layoutIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            } while visible != expected && Date() < deadline
            XCTAssertEqual(visible, expected)
        }
    }

    @MainActor
    func testRemovedHingeObserverCannotOverwriteTheNewSection() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 951, height: 669))
        let observer = HingeDivisionRegionObserver.HingeDivisionObserverView()
        observer.frame = window.bounds
        var observations: [HingeDivisionObservation] = []
        observer.onChange = { observations.append($0) }
        window.addSubview(observer)
        observer.removeFromSuperview()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertTrue(observations.isEmpty)

        window.addSubview(observer)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(observations.last?.containerSize, window.bounds.size)
    }

    @MainActor
    func testUnfoldAndRefoldFitPhoneMainThreadStack() throws {
        let restoreStack = try installPhoneStackGuard()
        defer { restoreStack() }
        let root = BrevMailRootView(backend: MockBackend(), onChangeTheme: { _ in })
            .brevTheme(.brevMonoLight)
        let host = UIHostingController(rootView: root)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 466, height: 678))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }

        func settle() {
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        }
        host.traitOverrides.horizontalSizeClass = .compact
        settle()
        // Supply the fold at the window lookup so every layout pass publishes
        // the same geometry, even when the simulator has no physical hinge.
        let observer = try XCTUnwrap(hingeObserver(in: host.view, reader: false))
        let transitions = [
            (951.0, 669.0, true), (951.0, 669.0, false),
            (669.0, 951.0, true), (669.0, 951.0, false)
        ]
        for (width, height, active) in transitions {
            let size = CGSize(width: width, height: height)
            let hinge = width > height
                ? CGRect(x: 455.5, y: 0, width: 40, height: height)
                : CGRect(x: 0, y: 455.5, width: width, height: 40)
            observer.windowDivisionProvider = { _ in (hinge, active) }
            host.traitOverrides.horizontalSizeClass = .regular
            window.frame.size = size
            window.layoutIfNeeded()
            observer.publishIfChanged()

            // Allow UIKit to commit the transition even if a cold WebKit
            // launch blocks a run-loop turn. Never re-inject the observation.
            let deadline = Date().addingTimeInterval(5)
            var readerIsAcrossHinge = false
            var frame = CGRect.zero
            var turns = 0
            repeat {
                settle()
                turns += 1
                if let reader = hingeObserver(in: host.view, reader: true) {
                    frame = reader.convert(reader.bounds, to: window)
                    let aligned = width > height ? frame.minX >= hinge.midX - 1 : frame.minY >= hinge.midY - 1
                    let crossesCrease = width > height
                        ? frame.minX < hinge.minX && frame.maxX > hinge.maxX
                        : frame.minY < hinge.minY && frame.maxY > hinge.maxY
                    readerIsAcrossHinge = window.bounds.intersects(frame) && !frame.isEmpty
                        && (active ? aligned : crossesCrease)
                }
            } while !readerIsAcrossHinge && (turns < 3 || Date() < deadline)
            XCTAssertTrue(readerIsAcrossHinge, "Reader \(frame) missing across \(hinge) at \(size)")
        }
        observer.windowDivisionProvider = { _ in nil }
        host.traitOverrides.horizontalSizeClass = .compact
        window.frame.size = CGSize(width: 466, height: 678)
        observer.publishIfChanged()
        settle()
        XCTAssertTrue(hingeObserver(in: host.view, reader: false) === observer)
        XCTAssertEqual(observer.traitCollection.horizontalSizeClass, .compact)
    }

    @MainActor
    private func hingeObserver(in view: UIView, reader: Bool) -> HingeDivisionRegionObserver.HingeDivisionObserverView? {
        if let observer = view as? HingeDivisionRegionObserver.HingeDivisionObserverView,
           observer.syncsSplitViewTiling == reader { return observer }
        for child in view.subviews {
            if let observer = hingeObserver(in: child, reader: reader) { return observer }
        }
        return nil
    }

    @MainActor
    private func installPhoneStackGuard() throws -> () -> Void {
        XCTAssertTrue(Thread.isMainThread)
        #if targetEnvironment(simulator)
        let stackTop = UInt(bitPattern: pthread_get_stackaddr_np(pthread_self()))
        let stackSize = pthread_get_stacksize_np(pthread_self())
        let budget: UInt = 1024 * 1024
        let pageSize = Int(getpagesize())
        guard stackSize > budget else { return {} }
        let guardAddress = (stackTop - budget) & ~UInt(pageSize - 1)
        var marker = UInt8(0)
        let currentAddress = withUnsafePointer(to: &marker) { UInt(bitPattern: $0) }
        guard currentAddress > guardAddress + UInt(pageSize) + 128 * 1024 else {
            throw XCTSkip("Test harness already occupies most of the phone stack budget")
        }
        let page = try XCTUnwrap(UnsafeMutableRawPointer(bitPattern: guardAddress))
        guard mprotect(page, pageSize, PROT_NONE) == 0 else {
            XCTFail("Could not install phone-sized stack guard: \(errno)")
            return {}
        }
        return { XCTAssertEqual(mprotect(page, pageSize, PROT_READ | PROT_WRITE), 0) }
        #else
        // Physical devices already enforce the budget; never change their stack.
        return {}
        #endif
    }
}
#endif
