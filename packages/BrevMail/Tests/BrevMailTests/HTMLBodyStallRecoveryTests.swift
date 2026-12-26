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

import BrevDesign
@testable import BrevMail
import BrevThemes
import Foundation
import SwiftUI
import Testing
import WebKit
#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

@Suite("HTMLBodyStallRecovery", .serialized)
struct HTMLBodyStallRecoveryTests {
    /// Holds every worker in Swift's cooperative thread pool across both `.high`
    /// and `.userInitiated` priorities until `release()` runs, reproducing the
    /// state where ExtensionKit `AppExtensionProcess.launch` blocks all cooperative
    /// worker threads while the main dispatch queue remains responsive.
    private final class FlagBox: @unchecked Sendable {
        private let lock = NSLock()
        private var storage = false
        var value: Bool {
            get { lock.lock(); defer { lock.unlock() }; return storage }
            set { lock.lock(); storage = newValue; lock.unlock() }
        }
    }

    private final class CooperativePoolBlocker: @unchecked Sendable {
        private let lock = NSLock()
        private let totalTasks: Int
        private let gate = DispatchSemaphore(value: 0)
        private var released = false

        private nonisolated static func holdWorker(
            started: DispatchSemaphore,
            gate: DispatchSemaphore
        ) {
            started.signal()
            gate.wait()
        }

        var isReleased: Bool {
            lock.lock()
            defer { lock.unlock() }
            return released
        }

        init(autoReleaseSafetySeconds: TimeInterval = 3.0) {
            let priorities: [TaskPriority] = [.high, .userInitiated, .medium]
            let perPriority = max(8, ProcessInfo.processInfo.activeProcessorCount * 2)
            totalTasks = perPriority * priorities.count
            let gate = gate
            let started = DispatchSemaphore(value: 0)
            for priority in priorities {
                for _ in 0 ..< perPriority {
                    Task.detached(priority: priority) {
                        Self.holdWorker(started: started, gate: gate)
                    }
                }
            }
            // Swift's cooperative pool caps total concurrent workers across
            // priorities at `activeProcessorCount`.
            let totalWorkers = max(2, ProcessInfo.processInfo.activeProcessorCount)
            for _ in 0 ..< totalWorkers {
                _ = started.wait(timeout: .now() + .milliseconds(100))
            }
            // Dedicated OS thread safety valve so a regressed test fails fast
            // instead of hanging the Swift Testing runner forever.
            Thread.detachNewThread { [weak self] in
                Thread.sleep(forTimeInterval: autoReleaseSafetySeconds)
                self?.release()
            }
        }

        func release() {
            lock.lock()
            let shouldRelease = !released
            released = true
            lock.unlock()
            guard shouldRelease else { return }
            for _ in 0 ..< totalTasks {
                gate.signal()
            }
        }

        deinit {
            release()
        }
    }

    /// Yields the main dispatch queue without touching Swift's cooperative pool,
    /// so `@MainActor` tasks, `DispatchQueue.main` timers, and WebKit IPC callbacks
    /// continue draining even while every cooperative worker thread is blocked.
    @MainActor
    private static func sleepOnMainQueue(_ seconds: TimeInterval) async {
        await withCheckedContinuation(isolation: MainActor.shared) { continuation in
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
                continuation.resume()
            }
        }
    }

    @MainActor
    private static func waitOnMainQueue(
        timeout: TimeInterval,
        until predicate: @MainActor () -> Bool
    ) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if predicate() { return true }
            await sleepOnMainQueue(0.02)
        }
        return predicate()
    }

    @MainActor
    @Test("recycler reclaims a relinquished store once its outgoing transition superview detaches")
    func recyclerReclaimsStoreAfterDelayedSuperviewDetach() async {
        let recycler = ThreadWebViewStoreRecycler(capacity: 2)
        let first = recycler.checkout()
        let webView = first.webView

        #if canImport(AppKit)
        let transitionContainer = NSView(frame: NSRect(x: 0, y: 0, width: 320, height: 200))
        #else
        let transitionContainer = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 200))
        #endif
        transitionContainer.addSubview(webView)
        #expect(!first.isDetached)

        // Simulates iOS navigation pop: SwiftUI runs `.onDisappear` and returns
        // the store while UIKit still holds the outgoing view in the transition.
        recycler.returnDetachedStore(first)
        #expect(recycler.reusableStoreCount == 0)

        // A rapid reopen before the pop animation finishes must never collide
        // on the still-attached `WKWebView`.
        let duringTransition = recycler.checkout()
        #expect(duringTransition !== first)

        // Once the pop transition finishes and detaches the view from its
        // superview, the warm store must enter the reusable pool automatically.
        webView.removeFromSuperview()
        _ = await Self.waitOnMainQueue(timeout: 0.25) { recycler.reusableStoreCount == 1 }
        #expect(recycler.reusableStoreCount == 1)

        let reused = recycler.checkout()
        #expect(reused === first)
        #expect(recycler.reuseHitCount == 1)
    }

    @MainActor
    @Test("body-load timeout race fires on the main queue even when the cooperative pool is starved")
    func bodyLoadTimeoutFiresWhileCooperativePoolIsStarved() async {
        let timedOutWhileBlocked = FlagBox()
        var caughtOnMainActor = false
        let (hangStream, hangContinuation) = AsyncStream<Void>.makeStream()
        defer { hangContinuation.finish() }

        let blocker = CooperativePoolBlocker(autoReleaseSafetySeconds: 2.0)
        defer { blocker.release() }

        let task = Task { @MainActor in
            do {
                _ = try await MessageBodyLoadTimeoutRace.race(
                    timeoutNanoseconds: 120_000_000,
                    timeoutError: {
                        timedOutWhileBlocked.value = !blocker.isReleased
                        return URLError(.timedOut)
                    }
                ) {
                    for await _ in hangStream {}
                    return "unreachable"
                }
            } catch let error as URLError where error.code == .timedOut {
                caughtOnMainActor = true
                blocker.release()
            } catch {}
        }
        defer { task.cancel() }

        _ = await Self.waitOnMainQueue(timeout: 2.5) { caughtOnMainActor }
        blocker.release()
        #expect(timedOutWhileBlocked.value)
        #expect(caughtOnMainActor)
    }

    @MainActor
    @Test("render watchdog pauses deadline accumulation while the app is inactive or backgrounded")
    func stallWatchdogPausesWhileApplicationIsInactiveOrBackgrounded() {
        var uptime: TimeInterval = 100
        var active = true
        let policy = HTMLBodyRenderDeadlinePolicy(
            autoReloadAfter: 4.0,
            fallbackAfter: 8.0,
            tickInterval: 0.25,
            maxSingleTickAdvance: .infinity
        )
        let watchdog = HTMLBodyRenderWatchdog(
            policy: policy,
            now: { uptime },
            isApplicationActive: { active }
        )
        var reloads = 0
        var fallbacks = 0
        watchdog.start(
            onAutoReloadNeeded: { reloads += 1 },
            onFallbackDeadline: { fallbacks += 1 }
        )
        defer { watchdog.cancel() }

        // 2.5s active foreground time: neither threshold reached.
        uptime += 2.5
        watchdog.poll()
        #expect(watchdog.activeElapsed == 2.5)
        #expect(reloads == 0 && fallbacks == 0)

        // 45s spent suspended/inactive in background must accumulate 0s.
        active = false
        watchdog.poll()
        uptime += 45.0
        watchdog.poll()
        #expect(watchdog.activeElapsed == 2.5)
        #expect(reloads == 0 && fallbacks == 0)

        // Returning to active resets the anchor without counting the 45s gap.
        active = true
        watchdog.poll()
        uptime += 2.0
        watchdog.poll()
        #expect(watchdog.activeElapsed == 4.5)
        #expect(reloads == 1 && fallbacks == 0)

        uptime += 4.0
        watchdog.poll()
        #expect(watchdog.activeElapsed == 8.5)
        #expect(reloads == 1 && fallbacks == 1)
    }

    #if os(macOS)
    @MainActor
    @Test("warm HTML reader loads a replacement message without stalling when the cooperative pool is starved")
    func webViewLoadsReplacementMessageWhileCooperativePoolIsStarved() async throws {
        let store = HTMLBodyWebViewStore()
        var completions = 0
        func makeReader(id: String, text: String) -> HTMLBodyWebView {
            let html = "<p id='msg'>\(text)</p>"
            return HTMLBodyWebView(
                store: store,
                html: html,
                contentIdentity: HTMLBodyContentIdentity(messageID: id, revision: 1, utf8Count: html.utf8.count),
                allowRemoteContent: false,
                stripTrackingPixels: true,
                fontFamily: .system,
                textSize: .medium,
                renderingMode: .dark,
                onOpenURL: { _ in },
                onDidFinishRendering: { completions += 1 },
                fallbackText: text
            )
        }

        let host = NSHostingView(rootView: makeReader(id: "m1", text: "First warm message"))
        let window = NSWindow(
            contentRect: CGRect(x: -4000, y: 0, width: 480, height: 280),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }

        #expect(await Self.waitOnMainQueue(timeout: 5.0) {
            window.layoutIfNeeded()
            return completions == 1
        })

        let blocker = CooperativePoolBlocker(autoReleaseSafetySeconds: 3.0)
        defer { blocker.release() }

        var paintedWhilePoolBlocked = false
        let html2 = "<p id='msg'>Second message while cooperative pool is blocked</p>"
        host.rootView = HTMLBodyWebView(
            store: store,
            html: html2,
            contentIdentity: HTMLBodyContentIdentity(messageID: "m2", revision: 1, utf8Count: html2.utf8.count),
            allowRemoteContent: false,
            stripTrackingPixels: true,
            fontFamily: .system,
            textSize: .medium,
            renderingMode: .dark,
            onOpenURL: { _ in },
            onDidFinishRendering: {
                completions += 1
                paintedWhilePoolBlocked = !blocker.isReleased
                blocker.release()
            },
            fallbackText: "Second message while cooperative pool is blocked"
        )
        window.layoutIfNeeded()

        let painted = await Self.waitOnMainQueue(timeout: 3.5) {
            window.layoutIfNeeded()
            return completions == 2
        }
        let renderedText = try? await store.webView.evaluateJavaScript("document.getElementById('msg')?.textContent") as? String

        #expect(painted)
        #expect(paintedWhilePoolBlocked)
        #expect(renderedText == "Second message while cooperative pool is blocked")
    }

    @MainActor
    @Test(
        "stalled HTML render falls back to extracted plain text even while cooperative pool is starved, and Retry restores WebKit tools and privacy rules"
    )
    func stalledRenderFallsBackToPlainTextUnderStarvationAndRecoversOnRetry() async throws {
        let store = HTMLBodyWebViewStore()
        let stallGate = HTMLBodyNavigationStallGate(shouldStallCommits: true)
        let fastPolicy = HTMLBodyRenderDeadlinePolicy(
            autoReloadAfter: 0.06,
            fallbackAfter: 0.16,
            tickInterval: 0.02,
            maxSingleTickAdvance: 1.0
        )
        // > 5 KB HTML with no pre-supplied `fallbackText` and a trailing quote block,
        // exercising both HTMLTextStripper and > 4 KB PlainReaderBody under starvation.
        let history = String(repeating: "Earlier quoted sentence for search and folding. ", count: 110)
        let html = "<p>Primary cabin itinerary details</p><blockquote type='cite' id='history'>\(history)</blockquote>"
        var completions = 0
        var fellBackWhilePoolBlocked = false
        var measuredHeights: [CGFloat] = []
        var activeBlocker: CooperativePoolBlocker?

        func makeView(findQuery: String = "") -> some View {
            HTMLBodyWebView(
                store: store,
                html: html,
                contentIdentity: HTMLBodyContentIdentity(messageID: "stall-1", revision: 1, utf8Count: html.utf8.count),
                allowRemoteContent: false,
                stripTrackingPixels: true,
                fontFamily: .system,
                textSize: .medium,
                renderingMode: .dark,
                onOpenURL: { _ in },
                onDidFinishRendering: {
                    completions += 1
                    if completions == 1, let activeBlocker {
                        fellBackWhilePoolBlocked = !activeBlocker.isReleased
                        activeBlocker.release()
                    }
                },
                fallbackText: nil,
                onMeasuredHeightChange: { measuredHeights.append($0) }
            )
            .htmlBodyRenderDeadlinePolicy(fastPolicy)
            .htmlBodyNavigationStallGateForTesting(stallGate)
            .environment(\.readerFindQuery, findQuery)
        }

        // Prewarm rule lists before blocking the cooperative pool.
        let prewarmStore = HTMLBodyWebViewStore()
        prewarmStore.prewarm()
        await Self.sleepOnMainQueue(0.3)

        let blocker = CooperativePoolBlocker(autoReleaseSafetySeconds: 3.0)
        activeBlocker = blocker
        defer { blocker.release() }

        let host = NSHostingView(rootView: makeView())
        let window = NSWindow(
            contentRect: CGRect(x: -4000, y: 0, width: 480, height: 320),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }

        let didFallBack = await Self.waitOnMainQueue(timeout: 3.5) {
            window.layoutIfNeeded()
            return completions >= 1
        }
        blocker.release()
        #expect(didFallBack)
        #expect(fellBackWhilePoolBlocked)

        _ = try await MailHostedControl.element(in: window, containing: "Primary cabin itinerary details")
        let retry = try await MailHostedControl.element(in: window, containing: "Retry", role: .button)

        // Unblock WebKit commits and press Retry: rich HTML, quote toggle, Find,
        // height measurement, and remote-content blocker must all be active.
        stallGate.shouldStallCommits = false
        let completionsBeforeRetry = completions
        #expect(retry.press())
        #expect(await Self.waitOnMainQueue(timeout: 5.0) {
            window.layoutIfNeeded()
            return completions > completionsBeforeRetry
        })
        _ = try await MailHostedControl.element(in: window, containing: "Show quoted text", role: .button)
        #expect(!measuredHeights.isEmpty)
        #expect(store.installedBlockerMode == .blockAllRemote)
        #expect(!store.webView.configuration.websiteDataStore.isPersistent)

        host.rootView = makeView(findQuery: "quoted")
        var matchCount = 0
        for _ in 0 ..< 80 {
            window.layoutIfNeeded()
            let count = try? await store.webView.evaluateJavaScript(
                "globalThis.brevMatches?.length",
                in: nil,
                contentWorld: .defaultClient
            )
            matchCount = count as? Int ?? 0
            if matchCount == 110 { break }
            await Self.sleepOnMainQueue(0.03)
        }
        #expect(matchCount == 110)
    }

    @MainActor
    @Test("late WebKit completion automatically upgrades a stalled fallback to rich HTML")
    func lateWebKitCompletionUpgradesStalledFallbackAutomatically() async throws {
        let store = HTMLBodyWebViewStore()
        let stallGate = HTMLBodyNavigationStallGate(shouldStallCommits: true)
        let fastPolicy = HTMLBodyRenderDeadlinePolicy(
            autoReloadAfter: 0.05,
            fallbackAfter: 0.12,
            tickInterval: 0.02,
            maxSingleTickAdvance: 1.0
        )
        let history = String(repeating: "Quoted line for late completion check. ", count: 30)
        let html = "<p id='late'>Late formatted body</p><blockquote type='cite'>\(history)</blockquote>"
        var completions = 0
        var measuredHeights: [CGFloat] = []

        let reader = HTMLBodyWebView(
            store: store,
            html: html,
            contentIdentity: HTMLBodyContentIdentity(messageID: "late-1", revision: 1, utf8Count: html.utf8.count),
            allowRemoteContent: false,
            stripTrackingPixels: true,
            fontFamily: .system,
            textSize: .medium,
            renderingMode: .dark,
            onOpenURL: { _ in },
            onDidFinishRendering: { completions += 1 },
            fallbackText: "Late plain fallback",
            onMeasuredHeightChange: { measuredHeights.append($0) }
        )
        .htmlBodyRenderDeadlinePolicy(fastPolicy)
        .htmlBodyNavigationStallGateForTesting(stallGate)

        let host = NSHostingView(rootView: reader)
        let window = NSWindow(
            contentRect: CGRect(x: -4000, y: 0, width: 480, height: 320),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }

        // First, the bounded deadline reveals the plain-text fallback.
        _ = try await MailHostedControl.element(in: window, containing: "Late plain fallback", within: .seconds(3))
        #expect(completions == 1)

        // Now simulate WebKit delivering its delayed didFinish without tapping Retry.
        stallGate.releaseDeferredCommits()
        // Trigger a clean finish on the active navigation by unblocking before reload finishes.
        _ = try await MailHostedControl.element(
            in: window,
            containing: "Show quoted text",
            role: .button,
            within: .seconds(5)
        )
        #expect(completions >= 2)
        #expect(!measuredHeights.isEmpty)
    }

    @MainActor
    @Test("switching to another message during a stall never displays the previous message's fallback text")
    func switchingMessageDuringStallPreservesMessageIdentity() async throws {
        let store = HTMLBodyWebViewStore()
        let stallGate = HTMLBodyNavigationStallGate(shouldStallCommits: true)
        let fastPolicy = HTMLBodyRenderDeadlinePolicy(
            autoReloadAfter: 0.05,
            fallbackAfter: 0.12,
            tickInterval: 0.02,
            maxSingleTickAdvance: 1.0
        )

        func makeReader(id: String, html: String, fallback: String, policy: HTMLBodyRenderDeadlinePolicy) -> some View {
            HTMLBodyWebView(
                store: store,
                html: html,
                contentIdentity: HTMLBodyContentIdentity(messageID: id, revision: 1, utf8Count: html.utf8.count),
                allowRemoteContent: false,
                stripTrackingPixels: true,
                fontFamily: .system,
                textSize: .medium,
                renderingMode: .dark,
                onOpenURL: { _ in },
                fallbackText: fallback
            )
            .htmlBodyRenderDeadlinePolicy(policy)
            .htmlBodyNavigationStallGateForTesting(stallGate)
        }

        let host = NSHostingView(
            rootView: makeReader(
                id: "msg-a",
                html: "<p>Formatted Alpha</p>",
                fallback: "Confidential Alpha Plaintext",
                policy: fastPolicy
            )
        )
        let window = NSWindow(
            contentRect: CGRect(x: -4000, y: 0, width: 480, height: 280),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }

        _ = try await MailHostedControl.element(in: window, containing: "Confidential Alpha Plaintext", within: .seconds(3))

        // Switch to msg-b with a long deadline while still stalled: msg-a's
        // fallback text must disappear immediately on layout.
        let slowPolicy = HTMLBodyRenderDeadlinePolicy(
            autoReloadAfter: 10.0,
            fallbackAfter: 20.0,
            tickInterval: 0.25,
            maxSingleTickAdvance: 1.0
        )
        host.rootView = makeReader(
            id: "msg-b",
            html: "<p>Formatted Bravo</p>",
            fallback: "Distinct Bravo Plaintext",
            policy: slowPolicy
        )
        window.layoutIfNeeded()
        await Self.sleepOnMainQueue(0.05)
        window.layoutIfNeeded()

        #expect(MailHostedControl.find(in: window.contentView, containing: "Confidential Alpha Plaintext") == nil)

        // When msg-b eventually hits its own fallback or renders, only Bravo appears.
        host.rootView = makeReader(
            id: "msg-b",
            html: "<p>Formatted Bravo</p>",
            fallback: "Distinct Bravo Plaintext",
            policy: fastPolicy
        )
        _ = try await MailHostedControl.element(in: window, containing: "Distinct Bravo Plaintext", within: .seconds(3))
    }

    @MainActor
    @Test("forced original light canvas keeps the mounted WebView alive across stall fallback for late upgrade")
    func forcedOriginalLightCanvasUpgradesLateWebKitCompletionWithoutDismantling() async throws {
        let store = HTMLBodyWebViewStore()
        let stallGate = HTMLBodyNavigationStallGate(shouldStallCommits: true)
        let fastPolicy = HTMLBodyRenderDeadlinePolicy(
            autoReloadAfter: 0.05,
            fallbackAfter: 0.12,
            tickInterval: 0.02,
            maxSingleTickAdvance: 1.0
        )
        let history = Array(repeating: "Original light canvas quote line.", count: 24).joined(separator: "<br>")
        let html = "<p>Original light canvas HTML</p><blockquote type='cite'>\(history)</blockquote>"

        let reader = HTMLBodyWebView(
            store: store,
            html: html,
            contentIdentity: HTMLBodyContentIdentity(messageID: "light-canvas-1", revision: 1, utf8Count: html.utf8.count),
            allowRemoteContent: false,
            stripTrackingPixels: true,
            fontFamily: .system,
            textSize: .medium,
            renderingMode: .original,
            onOpenURL: { _ in },
            fallbackText: "Original canvas plain fallback"
        )
        .brevTheme(.brevMonoDark)
        .htmlBodyRenderDeadlinePolicy(fastPolicy)
        .htmlBodyNavigationStallGateForTesting(stallGate)

        let host = NSHostingView(rootView: reader)
        let window = NSWindow(
            contentRect: CGRect(x: -4000, y: 0, width: 480, height: 320),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }

        _ = try await MailHostedControl.element(
            in: window,
            containing: "Original canvas plain fallback",
            within: .seconds(3)
        )
        // The WebView must remain mounted in its superview across the stall
        // fallback even when `forcesOriginalLightCanvas` is true.
        #expect(!store.isDetached)

        stallGate.releaseDeferredCommits()
        _ = try await MailHostedControl.element(
            in: window,
            containing: "Show quoted text",
            role: .button,
            within: .seconds(5)
        )
    }

    @MainActor
    @Test("non-loading stalled WebView auto-reloads at most once and does not loop after fallback deadline")
    func nonLoadingStallStopsWatchdogReloadLoopAfterFallbackDeadline() async throws {
        let store = HTMLBodyWebViewStore()
        let stallGate = HTMLBodyNavigationStallGate(shouldStallCommits: true)
        let fastPolicy = HTMLBodyRenderDeadlinePolicy(
            autoReloadAfter: 0.06,
            fallbackAfter: 0.14,
            tickInterval: 0.02,
            maxSingleTickAdvance: 1.0
        )

        let reader = HTMLBodyWebView(
            store: store,
            html: "<p>Bounded stall loop check</p>",
            contentIdentity: HTMLBodyContentIdentity(messageID: "bounded-loop-1", revision: 1, utf8Count: 31),
            allowRemoteContent: false,
            stripTrackingPixels: true,
            fontFamily: .system,
            textSize: .medium,
            renderingMode: .dark,
            onOpenURL: { _ in },
            fallbackText: "Bounded stall fallback text"
        )
        .htmlBodyRenderDeadlinePolicy(fastPolicy)
        .htmlBodyNavigationStallGateForTesting(stallGate)

        let host = NSHostingView(rootView: reader)
        let window = NSWindow(
            contentRect: CGRect(x: -4000, y: 0, width: 480, height: 280),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }

        _ = try await MailHostedControl.element(
            in: window,
            containing: "Bounded stall fallback text",
            within: .seconds(3)
        )
        let loadsAtFallback = store.loadInvocationCountForTesting
        #expect(loadsAtFallback >= 1 && loadsAtFallback <= 2)

        // Wait another 3x fallbackAfter (~0.45 s) in the active foreground:
        // no further background reloads may occur unless Retry is pressed.
        await Self.sleepOnMainQueue(0.45)
        #expect(store.loadInvocationCountForTesting == loadsAtFallback)
    }

    @MainActor
    @Test("large (>64 KiB) HTML preparation work items release without retaining captured payloads")
    func largeHTMLPreparationWorkItemReleasesAfterCompletionAndCancellation() async throws {
        let store = HTMLBodyWebViewStore()
        let padding = String(repeating: "x", count: 70000)
        let firstLargeHTML = "<p>Large payload one \(padding)</p>"
        let secondLargeHTML = "<p>Large payload two \(padding)</p>"

        func makeReader(id: String, html: String) -> some View {
            HTMLBodyWebView(
                store: store,
                html: html,
                contentIdentity: HTMLBodyContentIdentity(
                    messageID: id,
                    revision: 1,
                    utf8Count: html.utf8.count
                ),
                allowRemoteContent: false,
                stripTrackingPixels: true,
                fontFamily: .system,
                textSize: .medium,
                renderingMode: .dark,
                onOpenURL: { _ in }
            )
        }

        let host = NSHostingView(rootView: makeReader(id: "large-1", html: firstLargeHTML))
        let window = NSWindow(
            contentRect: CGRect(x: -4000, y: 0, width: 480, height: 280),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }

        // Immediately switch to a second >64 KiB document to exercise cancellation
        // of the first async work item, then let the second complete.
        await Self.sleepOnMainQueue(0.01)
        weak var firstWorkItem = store.lastAsyncPrepWorkItemForTesting
        host.rootView = makeReader(id: "large-2", html: secondLargeHTML)

        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            if firstWorkItem == nil, store.lastAsyncPrepWorkItemForTesting == nil, store.loadInvocationCountForTesting >= 2 {
                break
            }
            await Self.sleepOnMainQueue(0.05)
        }

        #expect(store.loadInvocationCountForTesting >= 2)
        #expect(firstWorkItem == nil)
        #expect(store.lastAsyncPrepWorkItemForTesting == nil)
    }
    #endif
}
