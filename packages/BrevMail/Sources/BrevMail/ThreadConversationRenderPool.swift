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

import BrevBackend
import Foundation

/// Shared render resources for the cards of one `ThreadConversationView`.
///
/// "Expand All" on a long thread otherwise lets every card spin up its own
/// `WKWebView` and fire its body/CID fetches in parallel. The pool keeps a
/// small least-recently-used set of `HTMLBodyWebViewStore`s so cards that
/// remount while scrolling reuse a warm WebKit process, and it funnels body
/// and attachment loads through a fixed number of permits — the same budget
/// `MailConcurrentWork` gives mailbox fetches.
///
/// Every call site is view init/body/task code running on the main actor.
@MainActor
final class ThreadConversationRenderPool {
    /// Number of web-view stores kept warm for card (re)use — roughly one
    /// screenful of expanded cards.
    nonisolated static let defaultWebViewStoreCapacity = 8
    /// Matches `MailConcurrentWork`'s parallelism: enough to pipeline fetches
    /// without flooding the backend on mass expansion.
    nonisolated static let defaultBodyLoadPermits = 4
    /// Maximum live mounted `WKWebView` cards allowed simultaneously inside one
    /// conversation during mega-thread "Expand All"; cards beyond this window
    /// retain their exact measured height and rendered body while relinquishing
    /// their WebKit view until scrolled back into focus.
    nonisolated static let defaultActiveWebViewLimit = 16
    nonisolated static let defaultCachedBodyCapacity = 250

    private let webViewStoreCapacity: Int
    private let bodyLoadPermitCount: Int
    private let activeWebViewLimit: Int
    private let cachedBodyCapacity: Int
    private var stores: [MessageHeader.ID: HTMLBodyWebViewStore] = [:]
    /// Checkout order, oldest first; the head is the eviction candidate.
    private var checkoutOrder: [MessageHeader.ID] = []
    private var activeBodyLoads = 0
    private var bodyLoadWaiters: [BodyLoadWaiter] = []
    private var bodyLoadWaiterSequence = 0
    private var measuredHeightsByMessageID: [MessageHeader.ID: CGFloat] = [:]
    private var cachedBodiesByMessageID: [MessageHeader.ID: RenderedBody] = [:]
    private var cachedBodyOrder: [MessageHeader.ID] = []
    private var activeWebViewOrder: [MessageHeader.ID] = []
    private var activeWebViewDemotionHandlers: [MessageHeader.ID: () -> Void] = [:]

    private struct BodyLoadWaiter {
        let id: Int
        let continuation: CheckedContinuation<Bool, Never>
    }

    init(
        webViewStoreCapacity: Int = ThreadConversationRenderPool.defaultWebViewStoreCapacity,
        bodyLoadPermits: Int = ThreadConversationRenderPool.defaultBodyLoadPermits,
        activeWebViewLimit: Int = ThreadConversationRenderPool.defaultActiveWebViewLimit,
        cachedBodyCapacity: Int = ThreadConversationRenderPool.defaultCachedBodyCapacity
    ) {
        self.webViewStoreCapacity = max(1, webViewStoreCapacity)
        bodyLoadPermitCount = max(1, bodyLoadPermits)
        self.activeWebViewLimit = max(1, activeWebViewLimit)
        self.cachedBodyCapacity = max(1, cachedBodyCapacity)
    }

    /// Number of stores currently tracked by the pool (testing hook).
    var pooledStoreCount: Int { stores.count }

    /// Number of live mounted WebKit owners registered in the residency window.
    var activeWebViewCount: Int { activeWebViewOrder.count }

    /// Number of callers currently suspended waiting for a body-load permit.
    var waitingBodyLoadCount: Int { bodyLoadWaiters.count }

    /// Remembers the last measured WebKit document height for `messageID` so
    /// remounting or demoting an expanded card in a mega-thread preserves scroll geometry.
    func recordMeasuredHeight(_ height: CGFloat, for messageID: MessageHeader.ID) {
        guard height > 0 else { return }
        measuredHeightsByMessageID[messageID] = height
    }

    func measuredHeight(for messageID: MessageHeader.ID) -> CGFloat? {
        measuredHeightsByMessageID[messageID]
    }

    /// Caches a processed `RenderedBody` across `LazyVStack` card recycling so scrolling
    /// a 100-message thread never re-fetches or re-parses an already-rendered message.
    func cacheRenderedBody(_ body: RenderedBody, for messageID: MessageHeader.ID) {
        if cachedBodiesByMessageID[messageID] != nil {
            cachedBodyOrder.removeAll { $0 == messageID }
        } else if cachedBodyOrder.count >= cachedBodyCapacity, let evicted = cachedBodyOrder.first {
            cachedBodyOrder.removeFirst()
            cachedBodiesByMessageID.removeValue(forKey: evicted)
        }
        cachedBodiesByMessageID[messageID] = body
        cachedBodyOrder.append(messageID)
    }

    func cachedRenderedBody(for messageID: MessageHeader.ID) -> RenderedBody? {
        cachedBodiesByMessageID[messageID]
    }

    /// Registers `messageID` as holding a live mounted `WKWebView`, demoting the
    /// least-recently-used active card if concurrent live WebViews exceed `activeWebViewLimit`.
    func registerActiveWebView(for messageID: MessageHeader.ID, onDemote: @escaping () -> Void) {
        activeWebViewOrder.removeAll { $0 == messageID }
        activeWebViewOrder.append(messageID)
        activeWebViewDemotionHandlers[messageID] = onDemote
        while activeWebViewOrder.count > activeWebViewLimit {
            let evictedID = activeWebViewOrder.removeFirst()
            guard evictedID != messageID else { break }
            let handler = activeWebViewDemotionHandlers.removeValue(forKey: evictedID)
            handler?()
        }
    }

    func unregisterActiveWebView(for messageID: MessageHeader.ID) {
        activeWebViewOrder.removeAll { $0 == messageID }
        activeWebViewDemotionHandlers.removeValue(forKey: messageID)
    }

    func clearConversationCaches() {
        measuredHeightsByMessageID.removeAll(keepingCapacity: false)
        cachedBodiesByMessageID.removeAll(keepingCapacity: false)
        cachedBodyOrder.removeAll(keepingCapacity: false)
        activeWebViewOrder.removeAll(keepingCapacity: false)
        activeWebViewDemotionHandlers.removeAll(keepingCapacity: false)
    }

    /// Returns the pooled store for `messageID`, evicting and releasing the
    /// least-recently-used slot once the pool is full. The returned store
    /// belongs to the caller; eviction only drops the pool's own reference,
    /// so a still-visible card is never disrupted mid-render.
    func checkoutWebViewStore(for messageID: MessageHeader.ID) -> HTMLBodyWebViewStore {
        if let store = stores[messageID] {
            touch(messageID)
            return store
        }
        if stores.count >= webViewStoreCapacity, let evictedID = checkoutOrder.first {
            checkoutOrder.removeFirst()
            stores.removeValue(forKey: evictedID)?.releaseWebView()
        }
        let store = HTMLBodyWebViewStore()
        stores[messageID] = store
        checkoutOrder.append(messageID)
        return store
    }

    /// Drops the pool's reference for `messageID` and releases its WebKit
    /// instance, freeing the slot for another card. Callers that keep their
    /// own store reference keep rendering — the pool only loses track of it.
    func releaseWebViewStore(for messageID: MessageHeader.ID) {
        stores.removeValue(forKey: messageID)?.releaseWebView()
        checkoutOrder.removeAll { $0 == messageID }
    }

    /// Runs `operation` after acquiring a body-load permit, suspending while
    /// every permit is checked out. Permits transfer directly from a releaser
    /// to the next waiter — the same slot protocol `AvatarResolver` uses.
    ///
    /// The wait is cancellation-aware: a card whose `.task` is cancelled
    /// while queued (collapse, thread switch, scroll off-screen) throws
    /// `CancellationError` instead of suspending forever with its loading
    /// state stuck on — the stuck-spinner defect from #51.
    func withBodyLoadPermit<T>(
        _ operation: () async throws -> T
    ) async throws -> T {
        if activeBodyLoads < bodyLoadPermitCount {
            activeBodyLoads += 1
        } else {
            let acquired = await waitForBodyLoadPermit()
            if !acquired {
                throw CancellationError()
            }
        }
        defer { releaseBodyLoadPermit() }
        return try await operation()
    }

    /// Suspends until a permit is handed over by a releaser, or returns
    /// `false` when the calling task is cancelled while still queued.
    /// A waiter already resumed by a releaser ignores late cancellation —
    /// it owns the transferred permit and must run and release it.
    private func waitForBodyLoadPermit() async -> Bool {
        let waiterID = nextBodyLoadWaiterID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                bodyLoadWaiters.append(
                    BodyLoadWaiter(id: waiterID, continuation: continuation)
                )
            }
        } onCancel: {
            Task { @MainActor in
                cancelBodyLoadWaiter(id: waiterID)
            }
        }
    }

    private func nextBodyLoadWaiterID() -> Int {
        bodyLoadWaiterSequence += 1
        return bodyLoadWaiterSequence
    }

    private func cancelBodyLoadWaiter(id: Int) {
        guard let index = bodyLoadWaiters.firstIndex(where: { $0.id == id })
        else { return }
        let waiter = bodyLoadWaiters.remove(at: index)
        // Resume with `false`: the caller never acquired a permit, so it
        // throws CancellationError without touching the permit count.
        waiter.continuation.resume(returning: false)
    }

    private func touch(_ messageID: MessageHeader.ID) {
        checkoutOrder.removeAll { $0 == messageID }
        checkoutOrder.append(messageID)
    }

    private func releaseBodyLoadPermit() {
        if let next = bodyLoadWaiters.first {
            bodyLoadWaiters.removeFirst()
            next.continuation.resume(returning: true)
        } else {
            activeBodyLoads -= 1
        }
    }
}
