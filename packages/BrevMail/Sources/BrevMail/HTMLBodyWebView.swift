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
import BrevDesign
import BrevThemes
import os
import SwiftUI
import WebKit

#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

/// Owns the WebKit instance used by a reading surface so selecting another
/// message updates an already-warm renderer instead of constructing WebKit
/// again on the critical path.
@MainActor
final class HTMLBodyWebViewStore: ObservableObject {
    private var storedWebView: WKWebView?
    private(set) var isPrewarmed = false
    private var hasScheduledContentLoad = false
    /// Tracks which remote-content rule list is currently installed on
    /// `storedWebView` so remounting `HTMLBodyWebView` on the same warm store
    /// does not churn `WKUserContentController` on every message step.
    var installedBlockerMode: HTMLRemoteContentBlockerMode?
    /// Whether the block-all-remote rule list is currently installed.
    var installedBlockerActive: Bool? { installedBlockerMode.map { $0 == .blockAllRemote } }
    /// Whether the retained non-persistent `WKWebView` has loaded remote content
    /// (and therefore may hold in-memory cookies/cache that must be wiped before
    /// displaying a different message).
    var hasAllowedRemoteContentSession = false
    /// Whether `prepareForReuse()` requested a website-data reset before the next load.
    var needsWebsiteDataReset = false
    /// Message identity last rendered in `storedWebView` for cookie-isolation checks.
    var lastLoadedMessageID: String?
    /// Whether WebKit has been instantiated for this store.
    var isWebViewCreated: Bool { storedWebView != nil }
    /// Whether the underlying WebKit view is currently unmounted and safe to
    /// rebind to another card without colliding on a live superview.
    var isDetached: Bool { storedWebView?.superview == nil }
    #if DEBUG
    /// Counts `Coordinator.load` invocations in tests to verify bounded retries.
    var loadInvocationCountForTesting = 0
    /// Weak handle to the most recent asynchronous preparation work item so tests
    /// can assert it deallocates without a self-retain cycle.
    weak var lastAsyncPrepWorkItemForTesting: DispatchWorkItem?
    #endif
    /// Notified once an outgoing transition container removes `storedWebView`
    /// from its superview so `ThreadWebViewStoreRecycler` can reclaim warm
    /// renderers after iOS navigation pop animations finish.
    var onDidDetach: (() -> Void)? {
        didSet { bindDetachCallback() }
    }

    init() {}

    #if os(macOS)
    /// Allow hosted tests to stall a subresource without opening a network connection.
    init(scheme: String, handler: any WKURLSchemeHandler) {
        let configuration = Self.configuration()
        configuration.setURLSchemeHandler(handler, forURLScheme: scheme)
        let view = ScrollForwardingWebView(frame: .zero, configuration: configuration)
        Self.prepare(view)
        storedWebView = view
    }
    #endif

    var webView: WKWebView {
        if let storedWebView {
            return storedWebView
        }
        #if canImport(AppKit)
        let webView = ScrollForwardingWebView(frame: .zero, configuration: Self.configuration())
        #else
        let webView = SelfSizingWebView(frame: .zero, configuration: Self.configuration())
        #endif
        Self.prepare(webView)
        storedWebView = webView
        bindDetachCallback()
        return webView
    }

    private func bindDetachCallback() {
        guard let storedWebView else { return }
        let handler: (() -> Void)? = onDidDetach == nil ? nil : { [weak self] in
            guard let self, isDetached else { return }
            onDidDetach?()
        }
        #if canImport(AppKit)
        (storedWebView as? ScrollForwardingWebView)?.onDidDetachFromSuperview = handler
        #else
        (storedWebView as? SelfSizingWebView)?.onDidDetachFromSuperview = handler
        #endif
    }

    func notifyIfDetached() {
        guard isDetached else { return }
        onDidDetach?()
    }

    /// The navigation `prewarm()` started, so the mounted coordinator can
    /// ignore its `didFinish` — warm-up completing after the delegate
    /// attaches must not read as the message body finishing (it would clear
    /// the skeleton and record `ui.body.visible` before the body painted).
    private(set) var prewarmNavigation: WKNavigation?

    /// Let the inbox finish its first layout. An automatic selection or a
    /// disappearing reader cancels the placeholder's task before WebKit starts.
    func prewarmWhenIdle() async {
        guard !isPrewarmed, !hasScheduledContentLoad else { return }
        try? await Task.sleep(for: .milliseconds(150))
        guard !Task.isCancelled else { return }
        prewarm()
    }

    /// Starts WebKit with a local empty document. This performs no network
    /// access and is safe to call repeatedly.
    func prewarm() {
        guard !isPrewarmed, !hasScheduledContentLoad else { return }
        isPrewarmed = true
        HTMLBlocker.shared.precompileDefaultLists()
        prewarmNavigation = webView.loadHTMLString("<html><body></body></html>", baseURL: nil)
    }

    /// Clears the tracked warm-up navigation once it completes.
    func completePrewarmNavigation() {
        prewarmNavigation = nil
    }

    /// Prevents a late warm-up task from replacing real message content.
    func prepareForContentLoad() {
        hasScheduledContentLoad = true
    }

    /// Detaches delegate callbacks and cancels any still-loading navigation
    /// immediately when an owning view disappears while keeping an already-painted
    /// frame visible until UIKit's pop animation removes the view from its superview.
    func relinquishFromOwner() {
        hasScheduledContentLoad = false
        prewarmNavigation = nil
        if hasAllowedRemoteContentSession {
            needsWebsiteDataReset = true
        }
        guard let storedWebView else { return }
        storedWebView.navigationDelegate = nil
        if storedWebView.isLoading {
            storedWebView.stopLoading()
        }
        #if canImport(AppKit)
        (storedWebView as? ScrollForwardingWebView)?.onLayoutWidthChange = nil
        #else
        (storedWebView as? SelfSizingWebView)?.onLayoutWidthChange = nil
        #endif
    }

    /// Resets transient navigation hooks while keeping the warm `WKWebView`
    /// alive so another card (for example after a thread switch) can reuse it
    /// without paying WebKit construction cost.
    func prepareForReuse() {
        hasScheduledContentLoad = false
        prewarmNavigation = nil
        if hasAllowedRemoteContentSession {
            needsWebsiteDataReset = true
        }
        guard let storedWebView else { return }
        storedWebView.navigationDelegate = nil
        storedWebView.stopLoading()
        if needsWebsiteDataReset {
            storedWebView.configuration.websiteDataStore.removeData(
                ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
                modifiedSince: .distantPast
            ) {}
        }
        #if canImport(AppKit)
        (storedWebView as? ScrollForwardingWebView)?.onLayoutWidthChange = nil
        #else
        (storedWebView as? SelfSizingWebView)?.onLayoutWidthChange = nil
        #endif
    }

    /// Drops the WebKit instance so a collapsed or pooled-out card stops
    /// holding a renderer. The next `webView` access recreates it lazily;
    /// an already-mounted representable keeps its own reference and is
    /// unaffected.
    func releaseWebView() {
        onDidDetach = nil
        #if canImport(AppKit)
        (storedWebView as? ScrollForwardingWebView)?.onDidDetachFromSuperview = nil
        #else
        (storedWebView as? SelfSizingWebView)?.onDidDetachFromSuperview = nil
        #endif
        storedWebView = nil
        isPrewarmed = false
        hasScheduledContentLoad = false
        prewarmNavigation = nil
        installedBlockerMode = nil
        hasAllowedRemoteContentSession = false
        needsWebsiteDataReset = false
        lastLoadedMessageID = nil
    }

    private static func configuration() -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        // Isolate cookies, cache, and web storage per reader view so allowed
        // remote images cannot set or replay tracking cookies across messages.
        config.websiteDataStore = .nonPersistent()
        let prefs = WKWebpagePreferences()
        prefs.allowsContentJavaScript = false
        config.defaultWebpagePreferences = prefs
        for script in HTMLBodyDocument.scripts {
            config.userContentController.addUserScript(WKUserScript(
                source: script, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .defaultClient
            ))
        }
        config.suppressesIncrementalRendering = false
        return config
    }

    private static func prepare(_ webView: WKWebView) {
        #if canImport(AppKit)
        webView.underPageBackgroundColor = .clear
        // `underPageBackgroundColor` only affects overscroll regions; macOS
        // WebKit still paints an opaque page backdrop unless `drawsBackground`
        // is disabled. Guard the selector check before KVC so future WebKit
        // releases cannot throw an undefined-key exception.
        if webView.responds(to: NSSelectorFromString("_setDrawsBackground:"))
            || webView.responds(to: NSSelectorFromString("setDrawsBackground:")) {
            webView.setValue(false, forKey: "drawsBackground")
        }
        #else
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.bounces = false
        #endif
    }
}

#if canImport(AppKit)
/// The reader self-sizes the web view to its document and hands scrolling to
/// the enclosing SwiftUI `ScrollView` — but WebKit consumes `scrollWheel`
/// events even when it has nothing left to scroll, which left a freshly
/// opened message frozen under the wheel until a window resize happened to
/// nudge WebKit into passing events through. Forward the events to the next
/// responder (the outer scroll view) instead; WebKit keeps them only when
/// the document is taller than the self-size cap and needs its own scrolling
/// to reach the tail.
final class ScrollForwardingWebView: WKWebView {
    var forwardsScrollWheel = true
    var onLayoutWidthChange: ((CGFloat) -> Void)?
    var onDidDetachFromSuperview: (() -> Void)?
    private var lastLayoutWidth: CGFloat = 0

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        if superview == nil {
            onDidDetachFromSuperview?()
        }
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        let previousWidth = lastLayoutWidth
        if width > 0 { lastLayoutWidth = width }
        guard HTMLBodyWidthChangePolicy.shouldRemeasure(
            previousWidth: previousWidth,
            newWidth: width
        ) else {
            return
        }
        onLayoutWidthChange?(width)
    }

    override func scrollWheel(with event: NSEvent) {
        if forwardsScrollWheel, abs(event.scrollingDeltaY) >= abs(event.scrollingDeltaX) {
            nextResponder?.scrollWheel(with: event)
        } else {
            super.scrollWheel(with: event)
        }
    }
}
#endif

#if canImport(UIKit)
final class SelfSizingWebView: WKWebView {
    var onLayoutWidthChange: ((CGFloat) -> Void)?
    var onDidDetachFromSuperview: (() -> Void)?
    private var lastLayoutWidth: CGFloat = 0

    override func didMoveToSuperview() {
        super.didMoveToSuperview()
        if superview == nil {
            onDidDetachFromSuperview?()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = bounds.width
        let previousWidth = lastLayoutWidth
        if width > 0 { lastLayoutWidth = width }
        guard HTMLBodyWidthChangePolicy.shouldRemeasure(
            previousWidth: previousWidth,
            newWidth: width
        ) else {
            return
        }
        onLayoutWidthChange?(width)
    }
}
#endif

enum HTMLBodyWidthChangePolicy {
    static func shouldRemeasure(previousWidth: CGFloat, newWidth: CGFloat) -> Bool {
        previousWidth > 0
            && newWidth > 0
            && abs(previousWidth - newWidth) >= 1
    }
}

/// Decides who owns wheel events over a self-sized mail body: the enclosing
/// scroll view (the document fits its frame, nothing to scroll internally)
/// or WebKit itself (the document outgrew the self-size cap and the fixed
/// frame cannot show the tail).
enum HTMLBodyScrollForwardingPolicy {
    static func forwardsToEnclosingScrollView(
        contentHeight: CGFloat,
        selfSizingCap: CGFloat
    ) -> Bool {
        contentHeight <= selfSizingCap
    }
}

/// SwiftUI wrapper around a sandboxed `WKWebView` that renders a
/// single mail body. Privacy posture (ADR-0006):
///
/// - JavaScript is disabled.
/// - Top-level navigations from the document are blocked; only the
///   initial `loadHTMLString(…)` is accepted. Tapped links are
///   surfaced via `onOpenURL`.
/// - When `allowRemoteContent` is `false` (the default), a
///   `WKContentRuleList` blocks every subresource load. The
///   document is rendered with whatever is inlined; remote images,
///   CSS, web fonts, and tracking pixels do not fire.
/// Lightweight token identifying one rendered HTML payload so `updateNSView` /
/// `updateUIView` can skip reloads in O(1) without comparing full HTML strings.
struct HTMLBodyContentIdentity: Hashable, Sendable {
    let messageID: String
    let revision: Int
    let utf8Count: Int
}

/// Decides whether `HTMLBodyWebView` needs to reload WebKit on a SwiftUI
/// representable update, preferring O(1) identity/length checks before any
/// full-string HTML equality comparison.
enum HTMLBodyReloadPolicy {
    static func shouldReload(
        hasLoadedContent: Bool,
        lastContentIdentity: HTMLBodyContentIdentity?,
        contentIdentity: HTMLBodyContentIdentity?,
        lastHTMLUTF8Count: Int?,
        lastHTML: String?,
        html: String,
        lastAllowRemote: Bool?,
        allowRemoteContent: Bool,
        lastStripTrackingPixels: Bool?,
        stripTrackingPixels: Bool,
        lastStyle: MessageBodyStyle?,
        style: MessageBodyStyle
    ) -> Bool {
        guard hasLoadedContent else { return true }
        if lastAllowRemote != allowRemoteContent
            || lastStripTrackingPixels != stripTrackingPixels
            || lastStyle != style {
            return true
        }
        if let contentIdentity, let lastContentIdentity {
            return lastContentIdentity != contentIdentity
        }
        if lastHTMLUTF8Count != html.utf8.count {
            return true
        }
        return lastHTML != html
    }
}

struct HTMLBodyWebView: View {
    @ObservedObject var store: HTMLBodyWebViewStore
    let html: String
    var contentIdentity: HTMLBodyContentIdentity?
    let allowRemoteContent: Bool
    let stripTrackingPixels: Bool
    let fontFamily: MailboxFontFamily
    let textSize: MailboxTextSize
    let renderingMode: HTMLBodyRenderingMode
    var bodyInsetPoints: CGFloat = 0
    let onOpenURL: (URL) -> Void
    var onDidFinishRendering: () -> Void = {}
    var fallbackText: String?
    var initialMeasuredHeight: CGFloat?
    var onMeasuredHeightChange: ((CGFloat) -> Void)?

    private struct Document: Equatable {
        let identity: HTMLBodyContentIdentity?
        let html: String?
        let remote: Bool
        let strip: Bool
        let style: MessageBodyStyle
    }

    private struct Matches {
        let document: Document
        let query: String
        let count: Int
        let index: Int?
        let position: CGFloat?
    }

    @Environment(\.brevTheme) private var theme
    @Environment(\.htmlBodyRenderTarget) private var renderTarget
    @Environment(\.htmlBodyRenderDeadlinePolicy) private var deadlinePolicy
    #if DEBUG
    @Environment(\.htmlBodyAllowsLoopbackHTTPForTesting) private var allowsLoopbackHTTPForTesting
    @Environment(\.htmlBodyNavigationStallGateForTesting) private var navigationStallGateForTesting
    #endif
    @ScaledMetric(relativeTo: .body) private var scaledBodyMetric: CGFloat = 100
    @State private var measuredHeight: CGFloat = 200
    @Environment(\.readerFindQuery) private var findQuery
    @State private var hasQuote = false
    @Environment(\.readerMatchTarget) private var target
    @State private var matchID = UUID()
    @State private var matches: Matches?
    @State private var failure: Document?
    @State private var stalled: Document?
    @State private var manualRetryRevision = 0
    @State private var recovered: (Document, String)?
    @State private var recoveryGeneration = 0
    @State private var presented: Document?
    #if os(iOS)
    /// The document WebKit has put on screen, a few frames after `presented`.
    @State private var drawn: Document?
    #endif
    @State private var expanded = false

    private var bodyScale: CGFloat {
        #if os(iOS)
        scaledBodyMetric / 100
        #else
        1
        #endif
    }

    var body: some View {
        let baseStyle = MessageBodyStyle.resolve(
            theme: theme,
            fontFamily: fontFamily,
            textSize: textSize,
            renderingMode: renderingMode,
            bodyInsetPoints: bodyInsetPoints,
            bodyScale: bodyScale
        )
        let effectiveInset = MessageBodyStyle.resolvedBodyInsetPoints(
            requested: bodyInsetPoints,
            forcesOriginalLightCanvas: baseStyle.forcesOriginalLightCanvas
        )
        let style = effectiveInset == bodyInsetPoints
            ? baseStyle
            : MessageBodyStyle.resolve(
                theme: theme,
                fontFamily: fontFamily,
                textSize: textSize,
                renderingMode: renderingMode,
                bodyInsetPoints: effectiveInset,
                bodyScale: bodyScale
            )
        Group {
            switch renderTarget {
            case .webView:
                let document = Document(identity: contentIdentity, html: contentIdentity == nil ? html : nil,
                                        remote: allowRemoteContent, strip: stripTrackingPixels, style: style)
                if failure == document {
                    fallback(document)
                } else {
                    rendered(document)
                }
            case .staticSnapshot:
                Text(HTMLBodyStaticSnapshot.plainText(from: html))
                    .font(style.swiftUIBodyFont)
                    .foregroundStyle(theme.textPrimary.color)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, BrevSpacing.xs)
                    .onAppear(perform: onDidFinishRendering)
            }
        }
    }

    @ViewBuilder
    private func fallback(_ document: Document) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.md) {
            BrevNotice(
                String(localized: "Showing plain text because the formatted message couldn't load.", bundle: .module)
            ) {
                BrevButton("Try Again", style: .secondary, size: .compact, bundle: .module) { retryFormatting() }
            }
            let cached = fallbackText.flatMap { $0.isEmpty ? nil : $0 }
            let immediateRecovered: String? = if cached == nil, recovered?.0 != document,
                                                 html.utf8.count <= HTMLBodyDocument.synchronousRecoveryByteLimit {
                HTMLTextStripper.plainText(from: html)
            } else {
                nil
            }
            if let text = cached ?? (recovered?.0 == document ? recovered?.1 : nil) ?? immediateRecovered {
                PlainReaderBody(
                    text: text,
                    revision: contentIdentity?.revision ?? 0,
                    style: document.style,
                    messageID: contentIdentity?.messageID
                )
                .onAppear(perform: onDidFinishRendering)
            } else {
                BrevSkeletonText(lineCount: 6)
                    .onChange(of: document, initial: true) { _, targetDocument in
                        recoveryGeneration &+= 1
                        let generation = recoveryGeneration
                        let sourceHTML = html
                        DispatchQueue.global(qos: .userInitiated).async {
                            let text = HTMLTextStripper.plainText(from: sourceHTML)
                            DispatchQueue.main.async {
                                if generation == recoveryGeneration {
                                    recovered = (targetDocument, text)
                                }
                            }
                        }
                    }
            }
        }
    }

    private func retryFormatting() {
        #if DEBUG
        navigationStallGateForTesting?.discardDeferredCommits()
        #endif
        failure = nil
        stalled = nil
        presented = nil
        manualRetryRevision &+= 1
    }

    private var targetBlockerMode: HTMLRemoteContentBlockerMode {
        #if DEBUG
        HTMLRemoteContentBlockerMode.resolved(
            allowRemoteContent: allowRemoteContent,
            allowLoopbackHTTP: allowsLoopbackHTTPForTesting
        )
        #else
        HTMLRemoteContentBlockerMode.resolved(allowRemoteContent: allowRemoteContent)
        #endif
    }

    @ViewBuilder
    private func rendered(_ document: Document) -> some View {
        let ready = presented == document
        #if os(iOS)
        // The page is finished before it is painted. Swapping the gray lines for
        // it right away left the message blank while the reader slid in.
        let isVisible = ready && drawn == document
        #else
        let isVisible = ready
        #endif
        let isStalled = !ready && stalled == document
        let results = ready && matches?.document == document && matches?.query == findQuery ? matches : nil
        let active = target?.id == matchID ? target?.index : nil
        let webView = WebViewRepresentable(
            store: store,
            html: html,
            contentIdentity: contentIdentity,
            allowRemoteContent: allowRemoteContent,
            blockerMode: targetBlockerMode,
            stripTrackingPixels: stripTrackingPixels,
            style: document.style,
            deadlinePolicy: deadlinePolicy,
            manualRetryRevision: manualRetryRevision,
            measuredHeight: $measuredHeight,
            findQuery: findQuery,
            activeMatch: active,
            onMatches: { query, count, index, y in
                matches = Matches(document: document, query: query, count: count, index: index, position: y)
            },
            hasQuote: $hasQuote, expanded: $expanded,
            onOpenURL: onOpenURL,
            onDidFinishRendering: {
                #if os(iOS)
                drawn = nil
                #endif
                presented = document
                stalled = nil
                failure = nil
                if measuredHeight > 0 {
                    onMeasuredHeightChange?(measuredHeight)
                }
                onDidFinishRendering()
            },
            onDrawn: {
                #if os(iOS)
                drawn = document
                #endif
            },
            onInterrupted: { exhausted in
                presented = nil
                matches = nil
                if exhausted {
                    stalled = nil
                    failure = document
                }
            },
            onStalled: {
                if presented != document, failure != document {
                    stalled = document
                }
            },
            stallGateForTesting: {
                #if DEBUG
                return navigationStallGateForTesting
                #else
                return nil
                #endif
            }()
        )
        .onChange(of: measuredHeight) { _, newHeight in
            if ready, newHeight > 0 {
                onMeasuredHeightChange?(newHeight)
            }
        }
        .frame(height: ready ? measuredHeight : (isStalled ? 1 : (initialMeasuredHeight ?? min(
            MessageBodyPlaceholderMetrics.webViewHeight,
            measuredHeight
        ))))
        .opacity(isVisible ? 1 : 0)
        .accessibilityHidden(!ready)
        .allowsHitTesting(ready)
        .overlay(alignment: .topLeading) {
            if !isVisible, !isStalled {
                BrevSkeletonText(lineCount: 6).padding(.vertical, BrevSpacing.sm)
            }
            #if os(macOS)
            if let active, active == results?.index, let position = results?.position {
                ReaderMatchAnchor().frame(width: 1, height: 1)
                    .offset(y: position).id(active).allowsHitTesting(false).accessibilityHidden(true)
            }
            #endif
        }
        .preference(key: ReaderMatchPreference.self, value: (isStalled || findQuery.isEmpty) ? [] : [
            ReaderMatchGroup(id: matchID, query: findQuery, count: results?.count)
        ])
        if isStalled {
            fallback(document)
        }
        if document.style.forcesOriginalLightCanvas {
            webView
                .clipShape(RoundedRectangle(cornerRadius: BrevRadius.md, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: BrevRadius.md, style: .continuous)
                        .stroke(theme.border.color.opacity(isStalled ? 0 : 1), lineWidth: 0.5)
                )
        } else {
            webView
        }
        if ready, hasQuote, findQuery.isEmpty {
            ReaderQuoteToggle(expanded: $expanded)
        }
    }
}

/// Sizes of the gray lines shown until a message has text. On iPhone and iPad a
/// message passes through up to three loading stages. They share one height, so
/// the text replaces the lines without a gap or a jump.
enum MessageBodyPlaceholderMetrics {
    #if os(iOS)
    static let lineCount = 6
    static let loadingHeight: CGFloat = 128
    static let webViewHeight: CGFloat = 128
    #else
    static let lineCount = 8
    static let loadingHeight: CGFloat = 144
    static let webViewHeight: CGFloat = 200
    #endif
}

enum HTMLBodyRenderTarget: Sendable {
    case webView
    case staticSnapshot
}

/// Packed value-type configuration for `HTMLBodyRenderWatchdog` with zero
/// struct padding gaps so SwiftUI's raw-byte environment comparison stays stable.
struct HTMLBodyRenderDeadlinePolicy: Equatable, Sendable {
    var autoReloadAfter: Double
    var fallbackAfter: Double
    var tickInterval: Double
    /// Maximum active foreground time credited per timer tick (`Double.infinity` disables capping).
    var maxSingleTickAdvance: Double

    static let `default` = Self(
        autoReloadAfter: 4.0,
        fallbackAfter: 8.0,
        tickInterval: 0.25,
        maxSingleTickAdvance: 1.0
    )
}

/// Main-queue watchdog that bounds unrendered WebKit loads using accumulated
/// active-foreground uptime, independent of Swift's cooperative thread pool and
/// paused automatically while the app is inactive or backgrounded.
@MainActor
final class HTMLBodyRenderWatchdog {
    private final class TeardownResources {
        var dispatchTimer: DispatchSourceTimer?
        var runLoopTimer: Timer?
        var lifecycleObservers: [NSObjectProtocol] = []

        func stopAll() {
            dispatchTimer?.setEventHandler {}
            dispatchTimer?.cancel()
            dispatchTimer = nil
            runLoopTimer?.invalidate()
            runLoopTimer = nil
            if !lifecycleObservers.isEmpty {
                let center = NotificationCenter.default
                for observer in lifecycleObservers {
                    center.removeObserver(observer)
                }
                lifecycleObservers.removeAll()
            }
        }

        deinit {
            stopAll()
        }
    }

    private let policy: HTMLBodyRenderDeadlinePolicy
    private let now: () -> TimeInterval
    private let isApplicationActive: @MainActor () -> Bool
    private let resources = TeardownResources()
    private var lastTimestamp: TimeInterval = 0
    private var wasActive = false
    private var isRunning = false
    private var onAutoReloadNeeded: (@MainActor () -> Void)?
    private var onFallbackDeadline: (@MainActor () -> Void)?
    private(set) var activeElapsed: TimeInterval = 0
    private(set) var didTriggerAutoReload = false
    private(set) var didTriggerFallback = false

    init(
        policy: HTMLBodyRenderDeadlinePolicy = .default,
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        isApplicationActive: @escaping @MainActor () -> Bool = HTMLBodyRenderWatchdog.defaultIsApplicationActive
    ) {
        self.policy = policy
        self.now = now
        self.isApplicationActive = isApplicationActive
    }

    static func defaultIsApplicationActive() -> Bool {
        #if canImport(UIKit)
        let application = UIApplication.shared
        guard !application.connectedScenes.isEmpty else { return true }
        return application.applicationState == .active
        #else
        return true
        #endif
    }

    func start(
        onAutoReloadNeeded: @escaping @MainActor () -> Void,
        onFallbackDeadline: @escaping @MainActor () -> Void
    ) {
        cancel()
        isRunning = true
        activeElapsed = 0
        didTriggerAutoReload = false
        didTriggerFallback = false
        lastTimestamp = now()
        wasActive = isApplicationActive()
        self.onAutoReloadNeeded = onAutoReloadNeeded
        self.onFallbackDeadline = onFallbackDeadline

        #if canImport(UIKit)
        let center = NotificationCenter.default
        for name in [
            UIApplication.willResignActiveNotification,
            UIApplication.didEnterBackgroundNotification,
            UIApplication.didBecomeActiveNotification
        ] {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.poll()
                }
            }
            resources.lifecycleObservers.append(token)
        }
        #endif

        let interval = max(0.01, policy.tickInterval)
        let source = DispatchSource.makeTimerSource(queue: .main)
        source.schedule(
            deadline: .now() + interval,
            repeating: interval,
            leeway: .milliseconds(max(5, Int((interval * 250).rounded())))
        )
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.poll()
            }
        }
        resources.dispatchTimer = source
        source.resume()

        let rlTimer = Timer(timeInterval: interval, repeats: true) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }
            MainActor.assumeIsolated {
                self.poll()
            }
        }
        rlTimer.tolerance = min(0.1, interval * 0.25)
        RunLoop.main.add(rlTimer, forMode: .common)
        resources.runLoopTimer = rlTimer
    }

    func poll() {
        guard isRunning else { return }
        let current = now()
        let active = isApplicationActive()
        guard active else {
            wasActive = false
            lastTimestamp = current
            return
        }
        guard wasActive else {
            wasActive = true
            lastTimestamp = current
            return
        }
        var delta = max(0, current - lastTimestamp)
        lastTimestamp = current
        if policy.maxSingleTickAdvance.isFinite, policy.maxSingleTickAdvance > 0 {
            delta = min(delta, policy.maxSingleTickAdvance)
        }
        activeElapsed += delta

        if !didTriggerAutoReload, activeElapsed >= policy.autoReloadAfter {
            didTriggerAutoReload = true
            onAutoReloadNeeded?()
        }
        if isRunning, !didTriggerFallback, activeElapsed >= policy.fallbackAfter {
            didTriggerFallback = true
            stopTimerAndObservers()
            isRunning = false
            let callback = onFallbackDeadline
            onAutoReloadNeeded = nil
            onFallbackDeadline = nil
            callback?()
        }
    }

    func cancel() {
        isRunning = false
        stopTimerAndObservers()
        onAutoReloadNeeded = nil
        onFallbackDeadline = nil
    }

    private func stopTimerAndObservers() {
        resources.stopAll()
    }
}

private enum HTMLBodyRenderDeadlinePolicyKey: EnvironmentKey {
    static let defaultValue: HTMLBodyRenderDeadlinePolicy = .default
}

extension EnvironmentValues {
    var htmlBodyRenderDeadlinePolicy: HTMLBodyRenderDeadlinePolicy {
        get { self[HTMLBodyRenderDeadlinePolicyKey.self] }
        set { self[HTMLBodyRenderDeadlinePolicyKey.self] = newValue }
    }
}

extension View {
    func htmlBodyRenderDeadlinePolicy(_ policy: HTMLBodyRenderDeadlinePolicy) -> some View {
        environment(\.htmlBodyRenderDeadlinePolicy, policy)
    }
}

#if DEBUG
@MainActor
final class HTMLBodyNavigationStallGate {
    var shouldStallCommits: Bool
    private var deferredCallbacks: [() -> Void] = []

    init(shouldStallCommits: Bool) {
        self.shouldStallCommits = shouldStallCommits
    }

    func intercept(_ delivery: @escaping @MainActor () -> Void) -> Bool {
        guard shouldStallCommits else { return false }
        deferredCallbacks.append(delivery)
        return true
    }

    func releaseDeferredCommits() {
        shouldStallCommits = false
        let pending = deferredCallbacks
        deferredCallbacks.removeAll()
        for callback in pending {
            callback()
        }
    }

    func discardDeferredCommits() {
        deferredCallbacks.removeAll()
    }
}

private enum HTMLBodyNavigationStallGateKey: EnvironmentKey {
    static let defaultValue: HTMLBodyNavigationStallGate? = nil
}

extension EnvironmentValues {
    var htmlBodyNavigationStallGateForTesting: HTMLBodyNavigationStallGate? {
        get { self[HTMLBodyNavigationStallGateKey.self] }
        set { self[HTMLBodyNavigationStallGateKey.self] = newValue }
    }
}

extension View {
    func htmlBodyNavigationStallGateForTesting(_ gate: HTMLBodyNavigationStallGate?) -> some View {
        environment(\.htmlBodyNavigationStallGateForTesting, gate)
    }
}
#endif

private enum HTMLBodyRenderTargetKey: EnvironmentKey {
    static let defaultValue: HTMLBodyRenderTarget = .webView
}

extension EnvironmentValues {
    var htmlBodyRenderTarget: HTMLBodyRenderTarget {
        get { self[HTMLBodyRenderTargetKey.self] }
        set { self[HTMLBodyRenderTargetKey.self] = newValue }
    }
}

extension View {
    /// Selects a deterministic body renderer for snapshot chrome tests.
    func htmlBodyRenderTarget(_ target: HTMLBodyRenderTarget) -> some View {
        environment(\.htmlBodyRenderTarget, target)
    }
}

#if DEBUG
private enum HTMLBodyAllowsLoopbackHTTPForTestingKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var htmlBodyAllowsLoopbackHTTPForTesting: Bool {
        get { self[HTMLBodyAllowsLoopbackHTTPForTestingKey.self] }
        set { self[HTMLBodyAllowsLoopbackHTTPForTestingKey.self] = newValue }
    }
}

extension View {
    /// Opts a hosted reader test view into `http://127.0.0.1:<port>/` after
    /// remote content is allowed. Compiled out of Release builds.
    func htmlBodyAllowsLoopbackHTTPForTesting(_ allowed: Bool = true) -> some View {
        environment(\.htmlBodyAllowsLoopbackHTTPForTesting, allowed)
    }
}
#endif

enum HTMLBodyStaticSnapshot {
    static func plainText(from html: String) -> String {
        let withoutTags = html.replacingOccurrences(
            of: #"<[^>]+>"#,
            with: " ",
            options: .regularExpression
        )
        return withoutTags
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - Representable

private struct WebViewRepresentable {
    let store: HTMLBodyWebViewStore
    let html: String
    let contentIdentity: HTMLBodyContentIdentity?
    let allowRemoteContent: Bool
    let blockerMode: HTMLRemoteContentBlockerMode
    let stripTrackingPixels: Bool
    let style: MessageBodyStyle
    let deadlinePolicy: HTMLBodyRenderDeadlinePolicy
    let manualRetryRevision: Int
    @Binding var measuredHeight: CGFloat
    let findQuery: String
    let activeMatch: Int?
    let onMatches: (String, Int, Int?, CGFloat?) -> Void
    @Binding var hasQuote: Bool
    @Binding var expanded: Bool
    let onOpenURL: (URL) -> Void
    let onDidFinishRendering: () -> Void
    let onDrawn: () -> Void
    let onInterrupted: (Bool) -> Void
    let onStalled: () -> Void
    let stallGateForTesting: AnyObject?

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    @MainActor
    fileprivate func configure(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.parent = self
        coordinator.lastManualRetryRevision = manualRetryRevision
        webView.navigationDelegate = coordinator
        #if canImport(AppKit)
        (webView as? ScrollForwardingWebView)?.onLayoutWidthChange = { [weak coordinator, weak webView] _ in
            coordinator?.scheduleRemeasure(webView)
        }
        #else
        (webView as? SelfSizingWebView)?.onLayoutWidthChange = { [weak coordinator, weak webView] _ in
            coordinator?.scheduleRemeasure(webView)
        }
        #endif
        store.prepareForContentLoad()
        coordinator.load(
            into: webView,
            html: html,
            contentIdentity: contentIdentity,
            allowRemoteContent: allowRemoteContent,
            blockerMode: blockerMode,
            stripTrackingPixels: stripTrackingPixels,
            style: style
        )
    }

    @MainActor
    fileprivate func update(_ webView: WKWebView, coordinator: Coordinator) {
        coordinator.parent = self
        let manualRetryRequested = coordinator.lastManualRetryRevision != manualRetryRevision
        if manualRetryRequested {
            coordinator.lastManualRetryRevision = manualRetryRevision
            webView.stopLoading()
        }
        let needsReload = manualRetryRequested || HTMLBodyReloadPolicy.shouldReload(
            hasLoadedContent: coordinator.hasLoadedContent,
            lastContentIdentity: coordinator.lastContentIdentity,
            contentIdentity: contentIdentity,
            lastHTMLUTF8Count: coordinator.lastHTMLUTF8Count,
            lastHTML: coordinator.lastHTML,
            html: html,
            lastAllowRemote: coordinator.lastAllowRemote,
            allowRemoteContent: allowRemoteContent,
            lastStripTrackingPixels: coordinator.lastStripTrackingPixels,
            stripTrackingPixels: stripTrackingPixels,
            lastStyle: coordinator.lastStyle,
            style: style
        )
        if coordinator.lastBlockerMode != blockerMode || needsReload {
            if webView.navigationDelegate !== coordinator {
                webView.navigationDelegate = coordinator
            }
            coordinator.load(
                into: webView,
                html: html,
                contentIdentity: contentIdentity,
                allowRemoteContent: allowRemoteContent,
                blockerMode: blockerMode,
                stripTrackingPixels: stripTrackingPixels,
                style: style
            )
        } else {
            if coordinator.lastDeadlinePolicy != deadlinePolicy {
                coordinator.rearmWatchdogIfUnpainted(for: webView)
            }
            coordinator.updateReaderTools(webView)
        }
    }
}

#if canImport(AppKit)
extension WebViewRepresentable: NSViewRepresentable {
    func makeNSView(context: Context) -> WKWebView {
        let webView = store.webView
        configure(webView, coordinator: context.coordinator)
        return webView
    }

    static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        let store = coordinator.parent.store
        coordinator.cancelLoad()
        if webView.navigationDelegate === coordinator { webView.navigationDelegate = nil }
        DispatchQueue.main.async {
            store.notifyIfDetached()
        }
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        update(webView, coordinator: context.coordinator)
    }
}
#else
extension WebViewRepresentable: UIViewRepresentable {
    func makeUIView(context: Context) -> WKWebView {
        let webView = store.webView
        configure(webView, coordinator: context.coordinator)
        return webView
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        let store = coordinator.parent.store
        coordinator.cancelLoad()
        if webView.navigationDelegate === coordinator { webView.navigationDelegate = nil }
        DispatchQueue.main.async {
            store.notifyIfDetached()
        }
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        update(webView, coordinator: context.coordinator)
    }
}
#endif

// MARK: - Coordinator

extension WebViewRepresentable {
    final class Coordinator: NSObject, WKNavigationDelegate {
        var parent: WebViewRepresentable
        var hasLoadedContent = false
        var lastManualRetryRevision = 0
        var lastContentIdentity: HTMLBodyContentIdentity?
        var lastHTMLUTF8Count: Int?
        var lastHTML: String?
        var lastAllowRemote: Bool?
        var lastBlockerMode: HTMLRemoteContentBlockerMode?
        var lastStripTrackingPixels: Bool?
        var lastStyle: MessageBodyStyle?
        var lastDeadlinePolicy: HTMLBodyRenderDeadlinePolicy?
        private var loadGeneration = 0
        private var navigation: WKNavigation?
        private var recovery = HTMLBodyLoadRecoveryState()
        private var renderWatchdog: HTMLBodyRenderWatchdog?
        private var watchdogGeneration = 0
        private var didPerformWatchdogAutoReload = false
        private var didReachFallbackDeadline = false
        private var measurementID = 0
        private var searchID = 0
        private var lastMatch: Int?
        private var pendingRemeasureWorkItem: DispatchWorkItem?
        private var pendingPrepWork: (item: DispatchWorkItem, cancelled: OSAllocatedUnfairLock<Bool>)?
        private var painted = false
        private var lastQuery = ""
        private var quoteOpen = false

        init(parent: WebViewRepresentable) {
            self.parent = parent
        }

        @MainActor
        func cancelLoad(preserveWatchdog: Bool = false) {
            loadGeneration &+= 1
            navigation = nil
            painted = false
            if let pendingPrepWork {
                pendingPrepWork.cancelled.withLock { $0 = true }
                pendingPrepWork.item.cancel()
                self.pendingPrepWork = nil
            }
            pendingRemeasureWorkItem?.cancel()
            pendingRemeasureWorkItem = nil
            if !preserveWatchdog {
                watchdogGeneration &+= 1
                renderWatchdog?.cancel()
                renderWatchdog = nil
            }
        }

        @MainActor
        func load(
            into webView: WKWebView,
            html: String,
            contentIdentity: HTMLBodyContentIdentity?,
            allowRemoteContent: Bool,
            blockerMode: HTMLRemoteContentBlockerMode,
            stripTrackingPixels: Bool,
            style: MessageBodyStyle,
            resetRecovery: Bool = true
        ) {
            #if DEBUG
            parent.store.loadInvocationCountForTesting += 1
            #endif
            cancelLoad(preserveWatchdog: !resetRecovery)
            let generation = loadGeneration
            if resetRecovery {
                recovery.beginFreshLoad()
                didPerformWatchdogAutoReload = false
                didReachFallbackDeadline = false
                armRenderWatchdog(for: webView)
            } else if renderWatchdog == nil, !didReachFallbackDeadline {
                armRenderWatchdog(for: webView)
            }
            lastQuery = ""
            lastMatch = nil
            quoteOpen = false
            hasLoadedContent = true
            lastContentIdentity = contentIdentity
            lastHTMLUTF8Count = html.utf8.count
            // Only retain the raw HTML string for fallback equality when no
            // lightweight content identity token was supplied.
            lastHTML = contentIdentity == nil ? html : nil
            lastAllowRemote = allowRemoteContent
            lastBlockerMode = blockerMode
            lastStripTrackingPixels = stripTrackingPixels
            lastStyle = style
            lastDeadlinePolicy = parent.deadlinePolicy

            // Resolve the cached WKContentRuleList directly on `@MainActor`
            // without hopping onto Swift's cooperative thread pool.
            HTMLBlocker.shared.resolveList(for: blockerMode) { [weak self, weak webView] blocker in
                guard let self, let webView, loadGeneration == generation,
                      webView.navigationDelegate === self else { return }
                let plan = HTMLBodyLoadPlan.resolve(
                    allowRemoteContent: allowRemoteContent,
                    blockerAvailable: blocker != nil
                )
                if html.utf8.count <= HTMLBodyDocument.synchronousPreparationByteLimit {
                    let document = Self.prepareDocumentSynchronously(
                        html,
                        plan: plan,
                        style: style,
                        stripTrackingPixels: stripTrackingPixels
                    )
                    commitPreparedDocument(
                        document,
                        into: webView,
                        generation: generation,
                        contentIdentity: contentIdentity,
                        allowRemoteContent: allowRemoteContent,
                        blockerMode: blockerMode,
                        blocker: blocker
                    )
                } else {
                    let cancelled = OSAllocatedUnfairLock(initialState: false)
                    let work = DispatchWorkItem { [weak self, weak webView] in
                        guard !cancelled.withLock({ $0 }) else { return }
                        let document = Self.prepareDocumentSynchronously(
                            html,
                            plan: plan,
                            style: style,
                            stripTrackingPixels: stripTrackingPixels
                        )
                        guard !cancelled.withLock({ $0 }) else { return }
                        DispatchQueue.main.async { [weak self, weak webView] in
                            guard !cancelled.withLock({ $0 }),
                                  let self, let webView, loadGeneration == generation,
                                  webView.navigationDelegate === self else { return }
                            pendingPrepWork = nil
                            commitPreparedDocument(
                                document,
                                into: webView,
                                generation: generation,
                                contentIdentity: contentIdentity,
                                allowRemoteContent: allowRemoteContent,
                                blockerMode: blockerMode,
                                blocker: blocker
                            )
                        }
                    }
                    #if DEBUG
                    parent.store.lastAsyncPrepWorkItemForTesting = work
                    #endif
                    pendingPrepWork = (work, cancelled)
                    DispatchQueue.global(qos: .userInitiated).async(execute: work)
                }
            }
        }

        @MainActor
        func rearmWatchdogIfUnpainted(for webView: WKWebView) {
            lastDeadlinePolicy = parent.deadlinePolicy
            guard !painted, !didReachFallbackDeadline else { return }
            renderWatchdog?.cancel()
            renderWatchdog = nil
            armRenderWatchdog(for: webView)
        }

        @MainActor
        private func armRenderWatchdog(for webView: WKWebView) {
            watchdogGeneration &+= 1
            let token = watchdogGeneration
            let watchdog = HTMLBodyRenderWatchdog(policy: parent.deadlinePolicy)
            renderWatchdog = watchdog
            watchdog.start(
                onAutoReloadNeeded: { [weak self, weak webView] in
                    guard let self, let webView, watchdogGeneration == token,
                          webView.navigationDelegate === self, !self.painted else { return }
                    // Only restart automatically once when WebKit is no longer actively
                    // loading, so a slow cold WebContent launch is not reset mid-flight.
                    if !webView.isLoading, navigation != nil, !recovery.hasRetried, !didPerformWatchdogAutoReload {
                        didPerformWatchdogAutoReload = true
                        load(
                            into: webView,
                            html: parent.html,
                            contentIdentity: parent.contentIdentity,
                            allowRemoteContent: parent.allowRemoteContent,
                            blockerMode: parent.blockerMode,
                            stripTrackingPixels: parent.stripTrackingPixels,
                            style: parent.style,
                            resetRecovery: false
                        )
                    }
                },
                onFallbackDeadline: { [weak self, weak webView] in
                    guard let self, let webView, watchdogGeneration == token,
                          webView.navigationDelegate === self, !self.painted else { return }
                    didReachFallbackDeadline = true
                    renderWatchdog = nil
                    parent.onStalled()
                    if !webView.isLoading, !recovery.hasRetried, !didPerformWatchdogAutoReload {
                        didPerformWatchdogAutoReload = true
                        load(
                            into: webView,
                            html: parent.html,
                            contentIdentity: parent.contentIdentity,
                            allowRemoteContent: parent.allowRemoteContent,
                            blockerMode: parent.blockerMode,
                            stripTrackingPixels: parent.stripTrackingPixels,
                            style: parent.style,
                            resetRecovery: false
                        )
                    }
                }
            )
        }

        @MainActor
        private func commitPreparedDocument(
            _ document: String,
            into webView: WKWebView,
            generation: Int,
            contentIdentity: HTMLBodyContentIdentity?,
            allowRemoteContent: Bool,
            blockerMode: HTMLRemoteContentBlockerMode,
            blocker: WKContentRuleList?
        ) {
            guard loadGeneration == generation, webView.navigationDelegate === self else { return }
            let startNavigation: @MainActor () -> Void = { [weak self, weak webView] in
                guard let self, let webView, loadGeneration == generation,
                      webView.navigationDelegate === self else { return }
                parent.store.lastLoadedMessageID = contentIdentity?.messageID
                if allowRemoteContent {
                    parent.store.hasAllowedRemoteContentSession = true
                }
                let resolvedBlockerMode = blocker.map { _ in blockerMode }
                if parent.store.installedBlockerMode != resolvedBlockerMode {
                    let controller = webView.configuration.userContentController
                    controller.removeAllContentRuleLists()
                    if let blocker {
                        controller.add(blocker)
                    }
                    parent.store.installedBlockerMode = resolvedBlockerMode
                }
                recovery.beginNavigation()
                navigation = webView.loadHTMLString(document, baseURL: nil)
                if navigation == nil {
                    applyRecovery(recovery.handleLoadNilNavigation(), to: webView)
                }
            }

            if HTMLBodyWebsiteDataResetPolicy.shouldClearWebsiteData(
                hasAllowedRemoteContentSession: parent.store.hasAllowedRemoteContentSession,
                needsWebsiteDataReset: parent.store.needsWebsiteDataReset,
                previousMessageID: parent.store.lastLoadedMessageID,
                nextMessageID: contentIdentity?.messageID
            ) {
                webView.configuration.websiteDataStore.removeData(
                    ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
                    modifiedSince: .distantPast
                ) { [weak self, weak webView] in
                    MainActor.assumeIsolated {
                        guard let self, let webView, self.loadGeneration == generation,
                              webView.navigationDelegate === self else { return }
                        self.parent.store.hasAllowedRemoteContentSession = false
                        self.parent.store.needsWebsiteDataReset = false
                        startNavigation()
                    }
                }
            } else {
                startNavigation()
            }
        }

        private nonisolated static func prepareDocumentSynchronously(
            _ html: String,
            plan: HTMLBodyLoadPlan,
            style: MessageBodyStyle,
            stripTrackingPixels: Bool
        ) -> String {
            let body = plan.renderedBodyHTML(originalHTML: html, stripTrackingPixels: stripTrackingPixels)
            return HTMLBodyDocument.wrap(body, style: style)
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            // `loadHTMLString` uses about:blank for each programmatic document.
            // Permit repeated local document loads so an early prewarm cannot
            // consume a one-shot allowance and cancel the real message body.
            // External top-level navigations remain blocked.
            if navigationAction.navigationType == .other,
               HTMLBodyNavigationPolicy.isLocalDocumentURL(navigationAction.request.url) {
                decisionHandler(.allow)
                return
            }
            // Route taps on links back to the host so the OS can open
            // them in the user's browser. Cancel inside the webview. Drop
            // dangerous-scheme links (javascript:, data:, file:, …) before the
            // host opener ever sees them — message HTML is untrusted.
            if navigationAction.navigationType == .linkActivated,
               let url = navigationAction.request.url,
               MessageLinkSchemePolicy.isOpenable(url) {
                parent.onOpenURL(url)
            }
            decisionHandler(.cancel)
        }

        /// Upper bound on the self-sized frame height. A pathological document
        /// can't create an unbounded view; content taller than this falls back to
        /// the web view's own scrolling (see below) so nothing is lost.
        static let maxContentHeight: CGFloat = 20000

        func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            guard let navigation, navigation === self.navigation else { return }
            recovery.markNavigationStarted()
        }

        /// A cancelled navigation from an earlier message may finish after
        /// the store has been rebound. Only the active document can recover,
        /// and benign `NSURLErrorCancelled` interruptions do not burn the
        /// renderer-failure budget.
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
            if let warmUp = parent.store.prewarmNavigation, navigation === warmUp {
                parent.store.completePrewarmNavigation()
                return
            }
            guard let navigation, navigation === self.navigation else { return }
            applyRecovery(recovery.handleNavigationError(error), to: webView)
        }

        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            if let warmUp = parent.store.prewarmNavigation, navigation === warmUp {
                parent.store.completePrewarmNavigation()
                return
            }
            guard let navigation, navigation === self.navigation else { return }
            applyRecovery(recovery.handleNavigationError(error), to: webView)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            guard navigation != nil else { return }
            applyRecovery(recovery.handleProcessTermination(), to: webView)
        }

        private func applyRecovery(_ outcome: HTMLBodyRecoveryOutcome, to webView: WKWebView) {
            guard webView.navigationDelegate === self else { return }
            switch outcome {
            case .ignore:
                return
            case .fallback:
                parent.onInterrupted(true)
                cancelLoad()
            case .reload:
                parent.onInterrupted(false)
                // Render the same local message using its existing privacy policy.
                // A manual retry remounts the representable with a fresh budget.
                load(into: webView, html: parent.html, contentIdentity: parent.contentIdentity,
                     allowRemoteContent: parent.allowRemoteContent, blockerMode: parent.blockerMode,
                     stripTrackingPixels: parent.stripTrackingPixels, style: parent.style, resetRecovery: false)
            }
        }

        func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            #if DEBUG
            if let gate = parent.stallGateForTesting as? HTMLBodyNavigationStallGate,
               gate.intercept({ [weak self, weak webView] in
                   guard let self, let webView else { return }
                   self.webView(webView, didCommit: navigation)
               }) {
                return
            }
            #endif
            guard let navigation, navigation === self.navigation else { return }
            recovery.markNavigationStarted()
            guard parent.allowRemoteContent else { return }
            // didFinish includes every remote image. Reveal the active local document
            // as soon as its text is ready, and remeasure when images finally arrive.
            webView.callAsyncJavaScript(
                """
                if (document.readyState === 'loading') {
                    await new Promise(resolve => document.addEventListener('DOMContentLoaded', () => resolve(), { once: true }));
                }
                return true;
                """, arguments: [:], in: nil, in: .defaultClient
            ) { [weak self, weak webView] result in
                guard case .success = result, let self, let webView, navigation === self.navigation,
                      webView.navigationDelegate === self, !painted else { return }
                present(webView)
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            #if DEBUG
            if let gate = parent.stallGateForTesting as? HTMLBodyNavigationStallGate,
               gate.intercept({ [weak self, weak webView] in
                   guard let self, let webView else { return }
                   self.webView(webView, didFinish: navigation)
               }) {
                return
            }
            #endif
            // A warm-up navigation can still be in flight when this delegate
            // attaches (the prewarm `.task` races the real load). Its empty
            // document must not count as the body finishing — reporting now
            // would drop the skeleton and log `ui.body.visible` pre-paint.
            if let warmUp = parent.store.prewarmNavigation, navigation === warmUp {
                parent.store.completePrewarmNavigation()
                return
            }
            guard let navigation, navigation === self.navigation, webView.navigationDelegate === self else { return }
            if painted {
                remeasure(webView)
            } else {
                present(webView)
            }
        }

        private func present(_ webView: WKWebView) {
            painted = true
            renderWatchdog?.cancel()
            renderWatchdog = nil
            recovery.markPainted()
            parent.expanded = false
            parent.hasQuote = false
            let generation = loadGeneration
            if parent.html.localizedCaseInsensitiveContains("blockquote") || parent.html.contains("gmail_quote") {
                webView.evaluateJavaScript("!!globalThis.brevHistory", in: nil, in: .defaultClient) { [weak self] result in
                    guard let self, generation == loadGeneration, case .success(let value) = result else { return }
                    parent.hasQuote = value as? Bool == true
                }
            }
            updateReaderTools(webView)
            // The message appears at its real height, so what is below it does not jump.
            remeasure(webView) { [weak self, weak webView] in
                guard let self, let webView, generation == loadGeneration else { return }
                parent.onDidFinishRendering()
                #if os(iOS)
                reportFirstFrame(webView)
                #endif
            }
        }

        #if os(iOS)
        /// Longest wait for WebKit to report a painted frame. The message shows after this either way.
        private static let firstFrameLimit: DispatchTimeInterval = .milliseconds(600)

        /// Tells the view when the page is on screen: the second animation frame
        /// starts after the first one has been painted.
        private func reportFirstFrame(_ webView: WKWebView) {
            let generation = loadGeneration
            webView.callAsyncJavaScript(
                """
                await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(() => resolve())));
                return true;
                """, arguments: [:], in: nil, in: .defaultClient
            ) { [weak self] _ in self?.markDrawn(generation) }
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.firstFrameLimit) { [weak self] in
                MainActor.assumeIsolated { self?.markDrawn(generation) }
            }
        }

        private func markDrawn(_ generation: Int) {
            guard generation == loadGeneration else { return }
            parent.onDrawn()
        }
        #endif

        func updateReaderTools(_ webView: WKWebView) {
            guard painted else { return }
            let query = parent.findQuery
            let reveal = parent.expanded || !query.isEmpty
            let active = parent.activeMatch
            guard lastQuery != query || lastMatch != active || reveal != quoteOpen else { return }
            let didChangeQuote = reveal != quoteOpen
            quoteOpen = reveal
            lastQuery = query
            lastMatch = active
            let generation = loadGeneration
            searchID &+= 1
            let request = searchID
            webView.callAsyncJavaScript(
                HTMLBodyDocument.findMatches,
                arguments: ["query": query, "active": active ?? -1, "reveal": reveal, "cap": Self.maxContentHeight],
                in: nil, in: .defaultClient
            ) { [weak self, weak webView] result in
                guard let self, let webView, webView.navigationDelegate === self,
                      generation == loadGeneration, searchID == request else { return }
                if didChangeQuote { remeasure(webView) }
                guard case .success(let value) = result, let report = value as? [String: Any] else {
                    parent.onMatches(query, 0, nil, nil)
                    return
                }
                parent.onMatches(query, report["count"] as? Int ?? 0, active, report["position"] as? CGFloat)
            }
        }

        func scheduleRemeasure(_ webView: WKWebView?) {
            guard let webView, painted else { return }
            let generation = loadGeneration
            pendingRemeasureWorkItem?.cancel()
            let workItem = DispatchWorkItem { [weak self, weak webView] in
                guard let self, let webView, painted, generation == loadGeneration else { return }
                pendingRemeasureWorkItem = nil
                remeasure(webView)
            }
            pendingRemeasureWorkItem = workItem
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(80), execute: workItem)
        }

        /// - Parameter completion: Runs when the height is in place, or when it can't be measured.
        func remeasure(_ webView: WKWebView, completion: (@MainActor () -> Void)? = nil) {
            guard painted, webView.navigationDelegate === self else { return }
            let generation = loadGeneration
            measurementID &+= 1
            let measurement = measurementID
            // Measure the *body* content height, not the documentElement's —
            // `documentElement.scrollHeight` is floored at the web view's own
            // viewport height, so short emails would never shrink below the
            // initial frame and left a large empty area in the message card.
            webView.callAsyncJavaScript(
                "return globalThis.brevFit ? brevFit(cap) : { height: document.body.scrollHeight, isTooWide: false };",
                arguments: ["cap": Self.maxContentHeight], in: nil, in: .defaultClient
            ) { [weak self, weak webView] result in
                let report = (try? result.get()) as? [String: Any]
                MainActor.assumeIsolated {
                    guard let self, let webView, generation == self.loadGeneration,
                          webView.navigationDelegate === self else { return }
                    defer { completion?() }
                    guard let report, let height = report["height"] as? CGFloat, height > 0,
                          completion != nil || measurement == self.measurementID else { return }
                    self.parent.measuredHeight = min(max(height, 80), Self.maxContentHeight)
                    #if canImport(AppKit)
                    // Same self-size-cap rule as iOS below: the outer scroll
                    // view owns the wheel unless the tail is only reachable
                    // through WebKit's own scrolling.
                    (webView as? ScrollForwardingWebView)?.forwardsScrollWheel =
                        HTMLBodyScrollForwardingPolicy.forwardsToEnclosingScrollView(
                            contentHeight: height,
                            selfSizingCap: Self.maxContentHeight
                        )
                    #endif
                    #if canImport(UIKit)
                    // When the body is taller than the self-sized cap, the fixed
                    // frame can't show all of it, so re-enable the web view's own
                    // scrolling to keep the tail reachable. Below the cap it stays
                    // off so it doesn't fight the message's outer ScrollView.
                    // Without this, long iOS bodies were silently truncated. The same goes for
                    // a mail that is still too wide at its smallest.
                    let isTooWide = report["isTooWide"] as? Bool ?? false
                    webView.scrollView.isScrollEnabled = height > Self.maxContentHeight || isTooWide
                    #endif
                }
            }
        }
    }
}

enum HTMLBodyNavigationPolicy {
    static func isLocalDocumentURL(_ url: URL?) -> Bool {
        url?.absoluteString == "about:blank"
    }
}

/// Decides when a reused reader `WKWebView` must flush its in-memory
/// non-persistent `WKWebsiteDataStore` so cookies or storage from one message's
/// remote assets cannot carry into a different message.
enum HTMLBodyWebsiteDataResetPolicy {
    static func shouldClearWebsiteData(
        hasAllowedRemoteContentSession: Bool,
        needsWebsiteDataReset: Bool,
        previousMessageID: String?,
        nextMessageID: String?
    ) -> Bool {
        if needsWebsiteDataReset {
            return true
        }
        guard hasAllowedRemoteContentSession else {
            return false
        }
        guard let previousMessageID, let nextMessageID else {
            return true
        }
        return previousMessageID != nextMessageID
    }
}

enum HTMLBodyNavigationErrorPolicy {
    static func isCancellation(_ error: Error) -> Bool {
        let nsError = error as NSError
        return nsError.domain == NSURLErrorDomain
            && nsError.code == NSURLErrorCancelled
    }
}

enum HTMLBodyRecoveryOutcome: Equatable, Sendable {
    case ignore
    case reload(isRetry: Bool)
    case fallback
}

/// Tracks interruption and cancellation recovery for a single rendered HTML
/// document load so benign cancellations, companion process-termination
/// callbacks for the same crash, and delayed pre-start terminations from an
/// earlier WebContent process do not prematurely exhaust the retry budget
/// while genuine repeated crashes still fall back cleanly to plain text.
struct HTMLBodyLoadRecoveryState: Equatable, Sendable {
    static let maxCancelledRetries = 2

    private(set) var hasRetried = false
    private(set) var hasStartedActiveNavigation = false
    private(set) var isPainted = false
    private(set) var cancelledRetryCount = 0
    private var awaitingCompanionTermination = false
    private var coalescedPreStartTermination = false

    mutating func beginFreshLoad() {
        hasRetried = false
        hasStartedActiveNavigation = false
        isPainted = false
        cancelledRetryCount = 0
        awaitingCompanionTermination = false
        coalescedPreStartTermination = false
    }

    mutating func beginNavigation() {
        hasStartedActiveNavigation = false
        isPainted = false
    }

    mutating func markNavigationStarted() {
        hasStartedActiveNavigation = true
        awaitingCompanionTermination = false
    }

    mutating func markPainted() {
        hasStartedActiveNavigation = true
        isPainted = true
        awaitingCompanionTermination = false
        cancelledRetryCount = 0
    }

    mutating func handleNavigationError(_ error: Error) -> HTMLBodyRecoveryOutcome {
        if HTMLBodyNavigationErrorPolicy.isCancellation(error) {
            if isPainted {
                return .ignore
            }
            if cancelledRetryCount < Self.maxCancelledRetries {
                cancelledRetryCount += 1
                hasStartedActiveNavigation = false
                return .reload(isRetry: hasRetried)
            }
        }
        return handleNonCancellationFailure()
    }

    mutating func handleLoadNilNavigation() -> HTMLBodyRecoveryOutcome {
        handleNonCancellationFailure()
    }

    mutating func handleProcessTermination() -> HTMLBodyRecoveryOutcome {
        // A navigation failure (e.g. didFailProvisionalNavigation) may be
        // followed by its companion webViewWebContentProcessDidTerminate
        // before the retry navigation even starts in a new WebContent process.
        // Coalesce that into the same recovery attempt once.
        if awaitingCompanionTermination, !hasStartedActiveNavigation {
            awaitingCompanionTermination = false
            return .reload(isRetry: true)
        }

        // During fast selection steps on a loaded host, a delayed termination
        // from an earlier WebContent process can arrive right after
        // loadHTMLString before the new navigation has even started. Reload
        // once without burning the single post-start retry budget.
        if !hasRetried, !hasStartedActiveNavigation, !coalescedPreStartTermination {
            coalescedPreStartTermination = true
            return .reload(isRetry: false)
        }

        if hasRetried {
            return .fallback
        }
        hasRetried = true
        hasStartedActiveNavigation = false
        isPainted = false
        return .reload(isRetry: true)
    }

    private mutating func handleNonCancellationFailure() -> HTMLBodyRecoveryOutcome {
        if hasRetried {
            return .fallback
        }
        hasRetried = true
        hasStartedActiveNavigation = false
        isPainted = false
        awaitingCompanionTermination = true
        return .reload(isRetry: true)
    }
}

enum HTMLBodyLoadPlan: Equatable {
    case original(blocksRemoteSubresources: Bool)
    case blockedFallback

    static func resolve(
        allowRemoteContent: Bool,
        blockerAvailable: Bool
    ) -> HTMLBodyLoadPlan {
        if allowRemoteContent {
            return .original(blocksRemoteSubresources: false)
        }
        if blockerAvailable {
            return .original(blocksRemoteSubresources: true)
        }
        return .blockedFallback
    }

    func bodyHTML(originalHTML: String, stripTrackingPixels: Bool = true) -> String {
        switch self {
        case .original(blocksRemoteSubresources: false):
            guard stripTrackingPixels else { return originalHTML }
            let stripped = MessageRemoteContentDetector.strippingLikelyTrackers(originalHTML)
            // If the pixel was the body's only tag, keep the rest read as
            // HTML; otherwise `&amp;` would be escaped again as plain text.
            if stripped.removedCount > 0, !HTMLBodyDocument.containsHTMLMarkup(stripped.html) {
                return stripped.html + "<span></span>"
            }
            return stripped.html
        case .original:
            return originalHTML
        case .blockedFallback:
            return HTMLBodyDocument.remoteContentBlockedFallback()
        }
    }

    /// Document HTML handed to `WKWebView` for rendering. When remote subresources
    /// are blocked by `WKContentRuleList`, remote `<img>` elements are also replaced
    /// with borderless alt-text spans (or omitted if empty/tracker) so WebKit does
    /// not draw harsh broken-image boxes in dark mode.
    func renderedBodyHTML(originalHTML: String, stripTrackingPixels: Bool = true) -> String {
        let baseHTML = bodyHTML(originalHTML: originalHTML, stripTrackingPixels: stripTrackingPixels)
        guard case .original(blocksRemoteSubresources: true) = self else {
            return baseHTML
        }
        // `<link rel="dns-prefetch">` looks up a server name without a request that the rule list could stop.
        let rewritten = MessageRemoteContentDetector.replacingBlockedRemoteImages(baseHTML)
            .replacingOccurrences(of: "<link", with: "<x-link", options: [.caseInsensitive, .literal])
        if rewritten != baseHTML, !HTMLBodyDocument.containsHTMLMarkup(rewritten) {
            return rewritten + "<span></span>"
        }
        return rewritten
    }
}

enum HTMLBodyDocument {
    /// Keep short notes on the direct path. Even below 64 KiB, rewriting
    /// hundreds of blocked images can consume most of a frame by itself.
    static let synchronousPreparationByteLimit = 16 * 1024
    /// Preserve immediate plain-text fallback independently of WebKit preparation.
    static let synchronousRecoveryByteLimit = 64 * 1024

    /// Extract text once off the UI thread when no plain MIME part was saved.
    nonisolated static func recoveredText(from html: String) async -> String {
        HTMLTextStripper.plainText(from: html)
    }

    /// Runs in WebKit's isolated client world. Sender scripts stay disabled.
    /// Touch only semantic tables and trailing reply history after original text.
    static let readerLayout = #"""
    // Preserve the sender's alternative text without a broken-image box.
    // Never retry a failed resource or change the remote-content policy.
    for (const image of Array.from(document.images)) {
        const fallback = () => {
            if (!image.isConnected || image.naturalWidth) return;
            const alt = image.alt.trim();
            if (!alt) { image.remove(); return; }
            const label = document.createElement('span');
            label.className = 'brev-blocked-img';
            label.textContent = alt;
            image.replaceWith(label);
        };
        if (image.complete) fallback();
        else image.addEventListener('error', fallback, {once:true});
    }
    // A table with joined borders can't have round corners, and the reader joins them.
    const rounded = Array.from(document.querySelectorAll('table')).filter(table => {
        const style = getComputedStyle(table);
        return style.borderCollapse === 'collapse' && parseFloat(style.borderTopLeftRadius) > 0;
    });
    for (const table of rounded) {
        table.style.borderCollapse = 'separate';
        if (!table.hasAttribute('cellspacing')) table.style.borderSpacing = '0';
    }
    const tables = Array.from(document.querySelectorAll('table'))
        .filter(table => getComputedStyle(table).getPropertyValue('--brev-data').trim() === '1');
    globalThis.brevTables = tables;
    for (const table of tables) {
        const wrapper = document.createElement('div');
        wrapper.style.cssText = 'overflow-x:auto;max-width:100%;min-width:0';
        table.before(wrapper);
        wrapper.append(table);
        for (const row of table.rows) {
            const cell = row.cells[row.cells.length - 1];
            if (!cell || cell.tagName !== 'TD' || row.cells.length < 2 || cell.hasAttribute('align')
                || cell.style.textAlign || cell.className || cell.children.length > 1) continue;
            if (/^(?:[A-Z]{3}\s*|[$€£]\s*)?[-−]?\d[\d\s.,]*[.,]\d{2}(?:\s*(?:kr|[A-Z]{3}|[$€£]))?$/u
                .test(cell.textContent.trim())) cell.setAttribute('data-brev-amount', '');
        }
    }
    const quote = document.querySelector('body > :is(blockquote[type="cite"],.gmail_quote):last-child');
    if (quote && quote.previousElementSibling && quote.previousElementSibling.textContent.trim() &&
        (quote.textContent.length > 600 || quote.innerText.split('\n').length >= 6)) {
        globalThis.brevHistory = quote;
    }
    """#

    /// Folds the reply history. Hidden elements have no width, so this comes after the colors, which depend on it.
    static let foldHistory = "if (globalThis.brevHistory) globalThis.brevHistory.hidden = true;"

    /// What runs when a message has loaded, in this order.
    static let scripts = [readerLayout, settleColors, foldHistory, fitToWidth]

    /// Find runs only in the isolated client world. The query is an
    /// argument, never source. Ranges don't modify sender markup or links.
    static let findMatches = #"""
    if (globalThis.brevHistory) globalThis.brevHistory.hidden = !reveal;
    if (query !== globalThis.brevQuery) {
        globalThis.brevQuery = query;
        const hits = globalThis.brevMatches = [];
        if (query) {
            const nodes = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
            const pattern = new RegExp(query.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'), 'giu');
            // A phrase can span inline formatting, but not two table cells
            // or separate block paragraphs. Keep range endpoints in UTF-16.
            let block, pieces = [], text = '';
            const flush = () => {
                let pos = 0;
                for (const match of text.matchAll(pattern)) {
                    const end = match.index + match[0].length;
                    while (pieces[pos].end <= match.index) pos++;
                    const first = pieces[pos];
                    while (pieces[pos].end < end) pos++;
                    const last = pieces[pos];
                    const range = document.createRange();
                    range.setStart(first.node, match.index - first.start);
                    range.setEnd(last.node, end - last.start);
                    if (range.getClientRects().length && getComputedStyle(first.node.parentElement).visibility === 'visible') {
                        hits.push(range);
                    }
                }
                pieces = [];
                text = '';
            };
            for (let node; (node = nodes.nextNode());) {
                const parent = node.parentElement;
                if (parent.closest('script,style,noscript,[hidden]')) continue;
                const container = parent.closest('p,div,blockquote,li,td,th,h1,h2,h3,h4,h5,h6,pre');
                if (container !== block) flush();
                block = container;
                pieces.push({node, start: text.length, end: text.length + node.length});
                text += node.data;
            }
            flush();
        }
        if (CSS.highlights) {
            CSS.highlights.delete('brev-matches');
            if (hits.length) {
                const marked = new Highlight();
                for (const range of hits) marked.add(range);
                CSS.highlights.set('brev-matches', marked);
            }
        }
    }
    const ranges = globalThis.brevMatches;
    const report = { count: ranges.length };
    const selected = ranges[active];
    if (CSS.highlights) {
        CSS.highlights.delete('brev-current');
        if (selected) CSS.highlights.set('brev-current', new Highlight(selected));
    } else {
        const selection = getSelection();
        selection.removeAllRanges();
        if (selected) selection.addRange(selected);
    }
    if (selected) {
        // A wide mail is made smaller. Older WebKit gives boxes in its own, larger measure.
        const body = document.body, zoom = parseFloat(body.style.zoom) || 1;
        const scale = Math.abs(body.getBoundingClientRect().width - body.offsetWidth) < 1 ? zoom : 1;
        const box = selected.getBoundingClientRect();
        const capped = document.body.scrollHeight * zoom > cap;
        if (capped && (box.top * scale < 0 || box.bottom * scale > innerHeight)) {
            scrollBy(0, box.top * scale - innerHeight / 2);
        }
        const region = selected.startContainer.parentElement.closest('pre,table');
        const scroller = region?.tagName === 'PRE' ? region : region?.parentElement;
        if (scroller && scroller.scrollWidth > scroller.clientWidth) {
            scroller.scrollLeft += box.left - scroller.getBoundingClientRect().left - scroller.clientWidth / 2;
        }
        report.position = Math.max(0, selected.getBoundingClientRect().top * scale + (capped ? 0 : scrollY));
    }
    return report;
    """#

    static func remoteContentBlockedFallback() -> String {
        let title = String(localized: "Images from the internet are blocked.", bundle: .module)
        let detail = String(
            localized: "Brev couldn't start its privacy filter. Read the message as plain text, or load images if you trust the sender.",
            bundle: .module
        )
        return "<section role=\"note\"><strong>\(escapeHTML(title))</strong> \(escapeHTML(detail))</section>"
    }

    static func wrap(
        _ inner: String,
        style: MessageBodyStyle
    ) -> String {
        let bodyHTML = normalizedBodyHTML(inner)
        return """
        <!doctype html><html><head>\
        <meta charset="utf-8">\
        <meta name="viewport" content="width=device-width,initial-scale=1">\
        <meta name="color-scheme" content="\(style.colorSchemeMeta)">\
        <meta name="referrer" content="no-referrer">\
        <style>\
        \(style.documentCSS)\
        </style></head><body>\(bodyHTML)</body></html>
        """
    }

    /// Compatibility wrapper used by older call sites/tests.
    static func wrap(
        _ inner: String,
        linkColorHex: String,
        textColorHex: String = "currentColor",
        fontFamily: MailboxFontFamily = .system,
        textSize: MailboxTextSize = .medium,
        renderingMode: HTMLBodyRenderingMode = .original,
        bodyInsetPoints: CGFloat = 0
    ) -> String {
        let text = MessageBodyStyle.cssColor(textColorHex)
        let link = MessageBodyStyle.cssColor(linkColorHex)
        let forcesLightCanvas = renderingMode == .original && MessageBodyStyle.isLightColor(text)
        let style = MessageBodyStyle(
            fontFamily: fontFamily,
            textSize: textSize,
            bodyPointSize: textSize.bodyPointSize,
            textColorHex: text,
            linkColorHex: link,
            backgroundColorHex: forcesLightCanvas ? "#FFFFFF" : nil,
            mutedTextColorCSS: "rgba(127,127,127,1)",
            borderColorCSS: "rgba(127,127,127,.4)",
            metadataBackgroundCSS: "rgba(17,24,39,.04)",
            metadataTextColorCSS: "rgba(75,85,99,1)",
            codeBackgroundCSS: "transparent",
            bodyInsetPoints: bodyInsetPoints,
            lineHeight: MessageBodyStyle.defaultLineHeight,
            renderingMode: renderingMode,
            colorSchemeMeta: renderingMode == .dark ? "dark light" : "light",
            forcesOriginalLightCanvas: forcesLightCanvas
        )
        return wrap(inner, style: style)
    }

    private static let hrTagRegex = try? NSRegularExpression(
        pattern: #"<\s*hr\b[^>]*>"#,
        options: [.caseInsensitive]
    )
    private static let brTagRegex = try? NSRegularExpression(
        pattern: #"<\s*br\s*/?\s*>"#,
        options: [.caseInsensitive]
    )
    private static let stripTagsRegex = try? NSRegularExpression(pattern: #"<[^>]+>"#)
    private static let knownHTMLTagRegex = try? NSRegularExpression(
        pattern: #"<\s*/?\s*(?:a|b|blockquote|br|code|del|div|em|font|h[1-6]|head|html|hr|i|img|li|meta|ol|p|pre|s|span|strong|style|table|tbody|td|th|thead|title|tr|u|ul|body)\b[^>]*>"#,
        options: [.caseInsensitive]
    )

    private static func normalizedBodyHTML(_ inner: String) -> String {
        let normalized: String
        if inner.contains("\r") {
            normalized = inner
                .replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: "\r", with: "\n")
        } else {
            normalized = inner
        }
        guard !containsHTMLMarkup(normalized) else {
            return cleanQuotedMetadataHTML(normalized)
        }
        let escaped = escapeHTML(normalized).replacingOccurrences(of: "\n", with: "<br>")
        return #"<div class="brev-plain-text">"# + escaped + "</div>"
    }

    private static func cleanQuotedMetadataHTML(_ html: String) -> String {
        guard html.range(of: "hr", options: .caseInsensitive) != nil,
              let hrTagRegex,
              let hrMatch = hrTagRegex.firstMatch(in: html, range: NSRange(html.startIndex ..< html.endIndex, in: html)),
              let hrRange = Range(hrMatch.range, in: html)
        else {
            return html
        }

        var metadataStart = hrRange.upperBound
        while metadataStart < html.endIndex,
              html[metadataStart].isWhitespace {
            metadataStart = html.index(after: metadataStart)
        }

        var cursor = metadataStart
        var metadataEnd = cursor
        var metadataLineCount = 0
        guard let brTagRegex else { return html }
        while cursor < html.endIndex,
              let brMatch = brTagRegex.firstMatch(in: html, range: NSRange(cursor ..< html.endIndex, in: html)),
              let breakRange = Range(brMatch.range, in: html) {
            let lineHTML = String(html[cursor ..< breakRange.lowerBound])
            let lineText = stripTags(lineHTML).trimmingCharacters(in: .whitespacesAndNewlines)
            guard isQuotedMetadataLine(lineText) else { break }
            metadataLineCount += 1
            metadataEnd = breakRange.upperBound
            cursor = breakRange.upperBound
        }

        guard metadataLineCount >= 2, metadataEnd > metadataStart else { return html }

        return String(html[..<metadataStart])
            + #"<section class="brev-mail-metadata">"#
            + String(html[metadataStart ..< metadataEnd])
            + "</section>"
            + String(html[metadataEnd...])
    }

    private static func isQuotedMetadataLine(_ line: String) -> Bool {
        let lowercased = line.lowercased()
        return ["from:", "sent:", "date:", "to:", "cc:", "bcc:", "subject:"]
            .contains { lowercased.hasPrefix($0) }
    }

    private static func stripTags(_ value: String) -> String {
        guard value.contains("<"), let stripTagsRegex else { return value }
        return stripTagsRegex.stringByReplacingMatches(
            in: value,
            range: NSRange(value.startIndex ..< value.endIndex, in: value),
            withTemplate: ""
        )
    }

    fileprivate static func containsHTMLMarkup(_ value: String) -> Bool {
        guard value.contains("<"), let knownHTMLTagRegex else { return false }
        return knownHTMLTagRegex.firstMatch(
            in: value,
            range: NSRange(value.startIndex ..< value.endIndex, in: value)
        ) != nil
    }

    private static func escapeHTML(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }
}

// MARK: - Blocker

/// Content rule-list mode enforced on the reader `WKWebView`.
enum HTMLRemoteContentBlockerMode: Hashable, Sendable {
    /// Blocks every `http://` and `https://` subresource (default privacy posture).
    case blockAllRemote
    /// Allows `https://` subresources while blocking unencrypted `http://`.
    case blockInsecureHTTPOnly
    #if DEBUG
    /// Test-only variant of `.blockInsecureHTTPOnly` that exempts loopback
    /// `http://127.0.0.1:<port>/` so local `LoopbackServer` tests can verify
    /// remote-image loading without a self-signed TLS certificate.
    case blockInsecureHTTPExceptLoopbackForTesting
    #endif

    #if DEBUG
    static func resolved(
        allowRemoteContent: Bool,
        allowLoopbackHTTP: Bool = false
    ) -> HTMLRemoteContentBlockerMode {
        guard allowRemoteContent else { return .blockAllRemote }
        return allowLoopbackHTTP ? .blockInsecureHTTPExceptLoopbackForTesting : .blockInsecureHTTPOnly
    }
    #else
    static func resolved(allowRemoteContent: Bool) -> HTMLRemoteContentBlockerMode {
        allowRemoteContent ? .blockInsecureHTTPOnly : .blockAllRemote
    }
    #endif

    var identifier: String {
        switch self {
        case .blockAllRemote:
            return "brev.block-all-subresources"
        case .blockInsecureHTTPOnly:
            return "brev.block-insecure-http-subresources"
        #if DEBUG
        case .blockInsecureHTTPExceptLoopbackForTesting:
            return "brev.block-insecure-http-except-loopback-test"
        #endif
        }
    }

    var encodedContentRuleList: String {
        switch self {
        case .blockAllRemote:
            return HTMLRemoteContentBlockerRule.encodedContentRuleList
        case .blockInsecureHTTPOnly:
            return HTMLRemoteContentBlockerRule.encodedInsecureHTTPContentRuleList
        #if DEBUG
        case .blockInsecureHTTPExceptLoopbackForTesting:
            return HTMLRemoteContentBlockerRule.encodedInsecureHTTPExceptLoopbackTestRuleList
        #endif
        }
    }
}

/// Lazy-compiled `WKContentRuleList` cache for reader subresource enforcement.
/// Managed on `@MainActor` using WebKit's main-thread callback API so rule-list
/// compilation and cache hits never hop onto Swift's cooperative thread pool.
@MainActor
private final class HTMLBlocker {
    static let shared = HTMLBlocker()

    private var cached: [HTMLRemoteContentBlockerMode: WKContentRuleList] = [:]
    private var pendingCompletions: [HTMLRemoteContentBlockerMode: [(WKContentRuleList?) -> Void]] = [:]

    func precompileDefaultLists() {
        resolveList(for: .blockAllRemote) { _ in }
        resolveList(for: .blockInsecureHTTPOnly) { _ in }
    }

    func resolveList(
        for mode: HTMLRemoteContentBlockerMode = .blockAllRemote,
        completion: @escaping @MainActor (WKContentRuleList?) -> Void
    ) {
        if let compiled = cached[mode] {
            completion(compiled)
            return
        }
        if pendingCompletions[mode] != nil {
            pendingCompletions[mode]?.append(completion)
            return
        }
        guard let store = WKContentRuleListStore.default() else {
            completion(nil)
            return
        }
        pendingCompletions[mode] = [completion]
        store.compileContentRuleList(
            forIdentifier: mode.identifier,
            encodedContentRuleList: mode.encodedContentRuleList
        ) { [weak self] compiled, _ in
            MainActor.assumeIsolated {
                guard let self else {
                    completion(compiled)
                    return
                }
                if let compiled {
                    self.cached[mode] = compiled
                }
                let waiters = self.pendingCompletions.removeValue(forKey: mode) ?? []
                for waiter in waiters {
                    waiter(compiled)
                }
            }
        }
    }
}

enum HTMLRemoteContentBlockerRule {
    static let encodedContentRuleList = """
    [{"trigger":{"url-filter":"^https?://"},"action":{"type":"block"}}]
    """

    static let encodedInsecureHTTPContentRuleList = """
    [{"trigger":{"url-filter":"^http://"},"action":{"type":"block"}}]
    """

    #if DEBUG
    static let encodedInsecureHTTPExceptLoopbackTestRuleList = #"""
    [
        {"trigger":{"url-filter":"^http://"},"action":{"type":"block"}},
        {"trigger":{"url-filter":"^http://127\\.0\\.0\\.1:[0-9]+/"},"action":{"type":"ignore-previous-rules"}}
    ]
    """#
    #endif
}
