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
@testable import BrevDesign
import Testing

@Suite("Split-view transparency pass state")
struct SplitViewTransparencyPassStateTests {
    @Test("coalesces repeated layout requests in one run-loop turn")
    func coalescesRepeatedLayoutRequests() {
        var state = SplitViewTransparencyPassState()

        let firstRequest = state.requestImmediatePass()
        #expect(firstRequest)
        for _ in 0 ..< 100 {
            let repeatedRequest = state.requestImmediatePass()
            #expect(!repeatedRequest)
        }

        state.completeImmediatePass()
        let nextTurnRequest = state.requestImmediatePass()
        #expect(nextTurnRequest)
    }

    @Test("only the newest settled pass generation can run")
    func rejectsSupersededSettledPasses() {
        var state = SplitViewTransparencyPassState()

        let first = state.requestSettledPass()
        let second = state.requestSettledPass()

        #expect(!state.shouldRunSettledPass(first))
        #expect(state.shouldRunSettledPass(second))
    }

    @Test("coalesces passes across probes in the same split view")
    @MainActor
    func coalescesAcrossProbes() async throws {
        let splitView = NSSplitView()
        var applyCount = 0
        let coordinator = SplitViewTransparencyPassCoordinator(
            settledDelay: .milliseconds(20)
        ) { appliedSplitView in
            #expect(appliedSplitView === splitView)
            applyCount += 1
            return false
        }

        for _ in 0 ..< 100 {
            coordinator.requestPass(for: splitView)
        }

        // The stable contract is one immediate pass plus one settled pass.
        // Do not assert between their deadlines: a loaded executor can resume
        // this test after the settled deadline even when coalescing is correct.
        try await Task.sleep(for: .milliseconds(100))
        #expect(applyCount == 2)
    }

    @Test("settled pass re-arms itself while it keeps finding restored fills")
    @MainActor
    func settledPassReArmsWhileClearingRestoredFills() async throws {
        let splitView = NSSplitView()
        var applyCount = 0
        let coordinator = SplitViewTransparencyPassCoordinator(
            settledDelay: .milliseconds(20)
        ) { _ in
            applyCount += 1
            // Immediate pass and first settled pass report restored opaque
            // fills; the verification pass after them finds a clean tree.
            return applyCount <= 2
        }

        coordinator.requestPass(for: splitView)

        // Immediate + settled + one self-armed verification pass that finds
        // nothing and stops the chain. A loaded executor can be late with
        // them, so wait for the passes, then see that no more follow.
        for _ in 0 ..< 200 where applyCount < 3 {
            try await Task.sleep(for: .milliseconds(20))
        }
        try await Task.sleep(for: .milliseconds(60))
        #expect(applyCount == 3)
    }

    @Test("settled re-arm budget is bounded and refreshed by external triggers")
    func settledReArmBudgetIsBoundedAndRefreshedByExternalTriggers() {
        var state = SplitViewTransparencyPassState()

        var granted = 0
        while state.requestSettledReArm() {
            granted += 1
            #expect(granted <= SplitViewTransparencyPassState.maxSettledReArms)
        }
        #expect(granted == SplitViewTransparencyPassState.maxSettledReArms)
        let deniedPastBudget = state.requestSettledReArm()
        #expect(!deniedPastBudget)

        state.noteExternalTrigger()
        let grantedAfterTrigger = state.requestSettledReArm()
        #expect(grantedAfterTrigger)
    }

    @Test("probe requests a fresh pass when transparency preferences change without resizing")
    @MainActor
    func probeRequestsPassWhenTransparencyPreferencesChange() async throws {
        let splitView = NSSplitView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        let column = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 600))
        var applyCount = 0
        let coordinator = SplitViewTransparencyPassCoordinator(
            settledDelay: .milliseconds(20)
        ) { appliedSplitView in
            #expect(appliedSplitView === splitView)
            applyCount += 1
            return false
        }
        let probe = SplitViewTransparencyProbe(coordinator: coordinator)
        probe.frame = column.bounds
        column.addSubview(probe)
        splitView.addSubview(column)

        probe.updatePreferenceKey("solid|mainWindow")
        try await Task.sleep(for: .milliseconds(80))
        let countAfterInitial = applyCount
        #expect(countAfterInitial >= 1)

        // Same key and same bounds should not trigger another pass.
        probe.updatePreferenceKey("solid|mainWindow")
        probe.clearOpaqueColumnFillsIfNeeded()
        try await Task.sleep(for: .milliseconds(80))
        #expect(applyCount == countAfterInitial)

        // Switching transparency mode/scope must force a pass without a resize.
        probe.updatePreferenceKey("subtle|allWindows")
        try await Task.sleep(for: .milliseconds(80))
        #expect(applyCount > countAfterInitial)
    }

    @Test("a pass clears the background of a column and keeps the lines and badges of its page")
    @MainActor
    func clearsOnlyColumnBackgrounds() {
        func filled(_ frame: NSRect) -> NSView {
            let view = NSView(frame: frame)
            view.wantsLayer = true
            view.layer?.backgroundColor = NSColor.red.cgColor
            return view
        }
        let splitView = NSSplitView(frame: NSRect(x: 0, y: 0, width: 1000, height: 600))
        let column = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        let chrome = filled(column.bounds)
        let belowTitleBar = filled(NSRect(x: 0, y: 0, width: 800, height: 548))
        let scrollView = NSScrollView(frame: column.bounds)
        scrollView.drawsBackground = true
        let page = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 1400))
        let card = filled(NSRect(x: 40, y: 40, width: 680, height: 500))
        let rowLine = filled(NSRect(x: 40, y: 80, width: 680, height: 1))
        let badge = filled(NSRect(x: 54, y: 48, width: 28, height: 28))
        for view in [card, rowLine, badge] {
            page.addSubview(view)
        }
        scrollView.documentView = page
        for view in [chrome, belowTitleBar, scrollView] {
            column.addSubview(view)
        }
        splitView.addSubview(column)

        #expect(SplitViewTransparencyPassCoordinator.clearOpaqueFills(in: splitView))

        for view in [chrome, belowTitleBar] {
            #expect(view.layer?.backgroundColor?.alpha == 0)
        }
        #expect(!scrollView.drawsBackground)
        for view in [card, rowLine, badge] {
            #expect(view.layer?.backgroundColor?.alpha == 1)
        }
        #expect(!SplitViewTransparencyPassCoordinator.clearOpaqueFills(in: splitView))
    }
}
#endif
