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
import Testing
#if os(macOS)
import SwiftUI
import WebKit
#endif

@Suite("HTMLBodyDocument")
struct HTMLBodyDocumentTests {
    @Test("reader remeasures only after a non-zero width change")
    func remeasuresAfterWidthChange() {
        #expect(!HTMLBodyWidthChangePolicy.shouldRemeasure(
            previousWidth: 0,
            newWidth: 700
        ))
        #expect(!HTMLBodyWidthChangePolicy.shouldRemeasure(
            previousWidth: 700,
            newWidth: 0
        ))
        #expect(!HTMLBodyWidthChangePolicy.shouldRemeasure(
            previousWidth: 700,
            newWidth: 700
        ))
        #expect(HTMLBodyWidthChangePolicy.shouldRemeasure(
            previousWidth: 700,
            newWidth: 701
        ))
    }

    #if os(macOS)
    @MainActor
    @Test("A pending image does not hide the local message body")
    func readableBeforeImagesFinish() async throws {
        final class PendingImage: NSObject, WKURLSchemeHandler {
            var pending = false
            func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) { pending = true }
            func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) { pending = false }
        }
        let image = PendingImage()
        let store = HTMLBodyWebViewStore(scheme: "test-image", handler: image)
        var ready = false
        let reader = HTMLBodyWebView(
            store: store, html: "<p>Read this first</p><img src='test-image://fixture/image.png'>",
            allowRemoteContent: true, stripTrackingPixels: false, fontFamily: .system, textSize: .medium,
            renderingMode: .dark, onOpenURL: { _ in }, onDidFinishRendering: { ready = true }
        )
        let window = NSWindow(contentViewController: NSHostingController(rootView: reader.frame(width: 480, height: 280)))
        window.isReleasedWhenClosed = false
        window.setFrameOrigin(CGPoint(x: -4000, y: 0))
        window.orderBack(nil)
        defer {
            store.webView.stopLoading()
            window.close()
        }
        for _ in 0 ..< 150 where !ready || !image.pending {
            try await Task.sleep(for: .milliseconds(30))
        }
        #expect(image.pending && store.webView.isLoading)
        #expect(ready)
    }

    @Test("HTML recovery keeps paragraphs and strips styles and scripts")
    func fallbackProse() async {
        let html = "<style>p { color: red }</style><p>R&amp;D</p><p>Next</p><script>ignored</script>"
        let fallback = await HTMLBodyDocument.recoveredText(from: html)
        #expect(fallback.split(separator: "\n") == ["R&D", "Next"])
    }

    @MainActor
    @Test("The reader retries one terminated renderer, falls back to cached text and can retry again")
    func terminatesTwice() async throws {
        let store = HTMLBodyWebViewStore()
        var completions = 0
        let reader = HTMLBodyWebView(
            store: store, html: "<p>Formatted reply</p>", allowRemoteContent: false, stripTrackingPixels: true,
            fontFamily: .system, textSize: .medium, renderingMode: .dark, onOpenURL: { _ in },
            onDidFinishRendering: { completions += 1 }, fallbackText: "Saved reply"
        )
        let window = NSWindow(contentViewController: NSHostingController(rootView: reader.frame(width: 480, height: 280)))
        window.isReleasedWhenClosed = false
        window.setFrameOrigin(CGPoint(x: -4000, y: 0))
        window.orderBack(nil)
        defer { window.close() }
        func awaitPaint(_ count: Int) async throws {
            for _ in 0 ..< 150 where completions < count {
                try await Task.sleep(for: .milliseconds(30))
            }
            #expect(completions == count)
        }
        try await awaitPaint(1)
        let view = store.webView
        let delegate = try #require(view.navigationDelegate)
        delegate.webViewWebContentProcessDidTerminate?(view)
        try await awaitPaint(2)
        delegate.webViewWebContentProcessDidTerminate?(view)
        try await awaitPaint(3)
        _ = try await MailHostedControl.element(in: window, containing: "Saved reply")
        let retry = try await MailHostedControl.element(in: window, containing: "Try Again", role: .button)
        #expect(retry.press())
        try await awaitPaint(4)
    }

    @MainActor
    @Test("A cancelled active navigation does not burn the recovery budget or fall back to plain text")
    func cancelledActiveLoadDoesNotFallBackToPlainText() async throws {
        final class PendingImage: NSObject, WKURLSchemeHandler {
            var pending = false
            func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) { pending = true }
            func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) { pending = false }
        }
        let image = PendingImage()
        let store = HTMLBodyWebViewStore(scheme: "test-cancel-image", handler: image)
        var completions = 0
        let html = "<p>Hei Henrik,</p><p>Melding <code>stress-msg-5</code></p><img src='test-cancel-image://fixture/image.png'>"
        let reader = HTMLBodyWebView(
            store: store,
            html: html,
            contentIdentity: HTMLBodyContentIdentity(messageID: "stress-msg-5", revision: 1, utf8Count: html.utf8.count),
            allowRemoteContent: true,
            stripTrackingPixels: false,
            fontFamily: .system,
            textSize: .medium,
            renderingMode: .dark,
            onOpenURL: { _ in },
            onDidFinishRendering: { completions += 1 },
            fallbackText: "Saved stress-msg-5 plain text"
        )
        let window = NSWindow(contentViewController: NSHostingController(rootView: reader.frame(width: 480, height: 280)))
        window.isReleasedWhenClosed = false
        window.setFrameOrigin(CGPoint(x: -4000, y: 0))
        window.orderBack(nil)
        defer {
            store.webView.stopLoading()
            window.close()
        }
        for _ in 0 ..< 150 where completions < 1 || !image.pending {
            try await Task.sleep(for: .milliseconds(30))
        }
        #expect(completions == 1)
        #expect(image.pending && store.webView.isLoading)

        // Stopping an in-flight subresource delivers NSURLErrorCancelled (-999)
        // for the active navigation; it must neither tear down the painted
        // document nor consume the single renderer-termination retry.
        store.webView.stopLoading()
        try await Task.sleep(for: .milliseconds(250))
        #expect(completions == 1)

        // A single WebContent termination afterwards must still recover to the
        // formatted WebView instead of showing the plain-text fallback.
        let delegate = try #require(store.webView.navigationDelegate)
        delegate.webViewWebContentProcessDidTerminate?(store.webView)
        for _ in 0 ..< 150 where completions < 2 {
            try await Task.sleep(for: .milliseconds(30))
        }
        #expect(completions == 2)
        let renderedText = try? await store.webView.evaluateJavaScript("document.body.innerText") as? String
        #expect(renderedText?.contains("stress-msg-5") == true)
        #expect(store.webView.superview != nil)
    }

    @MainActor
    @Test("reader store preserves installed blocker state across remounts until web view is released")
    func storeRetainsInstalledBlockerStateAcrossRemountsUntilReleased() async throws {
        let store = HTMLBodyWebViewStore()
        var completions = 0
        func reader(_ id: String) -> HTMLBodyWebView {
            let html = "<p>Message <code>\(id)</code></p>"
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
                onDidFinishRendering: { completions += 1 }
            )
        }
        let host = NSHostingView(rootView: reader("stress-msg-4").id(0))
        let window = NSWindow(contentRect: CGRect(x: -4000, y: 0, width: 480, height: 280),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }

        for _ in 0 ..< 150 where completions < 1 {
            try await Task.sleep(for: .milliseconds(30))
        }
        #expect(completions == 1)
        let firstBlockerState = store.installedBlockerActive
        #expect(firstBlockerState != nil)

        // Remounting for the next message keeps the store's blocker state intact.
        host.rootView = reader("stress-msg-5").id(1)
        window.layoutIfNeeded()
        for _ in 0 ..< 150 where completions < 2 {
            try await Task.sleep(for: .milliseconds(30))
        }
        #expect(completions == 2)
        #expect(store.installedBlockerActive == firstBlockerState)

        store.releaseWebView()
        #expect(store.installedBlockerActive == nil)
    }

    @MainActor
    @Test("HTML reply history expands for Find without replacing the document")
    func findRevealsQuote() async throws {
        let store = HTMLBodyWebViewStore()
        let history = String(repeating: "An ear<em>lier</em> message. ", count: 40)
        let html = "<p>Original</p><blockquote type='cite' id='history'>\(history)</blockquote>"
        func content(query: String) -> some View {
            HTMLBodyWebView(store: store, html: html, allowRemoteContent: false, stripTrackingPixels: true,
                            fontFamily: .system, textSize: .medium, renderingMode: .dark, onOpenURL: { _ in })
                .environment(\.readerFindQuery, query)
        }
        let host = NSHostingView(rootView: content(query: ""))
        let window = NSWindow(contentRect: CGRect(x: -4000, y: 0, width: 480, height: 320),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        func waitForHistory(hidden: Bool) async throws {
            for _ in 0 ..< 100 {
                let value = try? await store.webView.evaluateJavaScript("document.getElementById('history')?.hidden")
                if value as? Bool == hidden { return }
                try await Task.sleep(for: .milliseconds(30))
            }
            Issue.record("Quoted text did not follow the reader search state")
        }
        try await waitForHistory(hidden: true)
        host.rootView = content(query: "earlier")
        try await waitForHistory(hidden: false)
        var matches = 0
        for _ in 0 ..< 100 {
            let count = try? await store.webView.evaluateJavaScript(
                "globalThis.brevMatches?.length", in: nil, contentWorld: .defaultClient
            )
            matches = count as? Int ?? 0
            if matches == 40 { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        #expect(matches == 40)
        host.rootView = content(query: "")
        try await waitForHistory(hidden: true)
    }

    @MainActor
    @Test("WebKit keeps prose readable, code scrollable and receipt columns aligned")
    func renderedReceiptAndCode() async throws {
        let store = HTMLBodyWebViewStore()
        let longLine = String(repeating: "0123456789", count: 24)
        let html = """
        <p id="intro">Order confirmation</p>
        <img src="data:image/png;base64,AAAA" alt="Shop logo" width="80" height="80">
        <a id="action" href="https://example.org" style="display:inline-block;padding:12px;background:#224466">Review order</a>
        <table style="width:100%"><tr><th id="itemHeading">Item</th><th id="priceHeading" align="right">Total</th></tr>
        <tr><td>Notebook</td><td id="total" align="right">42.00</td></tr></table>
        <table id="wide" style="width:1400px;min-width:1400px"><tr><th>Item</th><th>Sum</th></tr>
        <tr><td>Notebook</td><td id="amount">1 204,50 kr</td></tr></table>
        <pre id="log"><code>  receipt    processed
        \(longLine)</code></pre>
        """
        let host = NSHostingView(rootView: HTMLBodyWebView(
            store: store, html: html, allowRemoteContent: false, stripTrackingPixels: true,
            fontFamily: .system, textSize: .medium, renderingMode: .dark, onOpenURL: { _ in }
        ))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 880, height: 320),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        window.orderBack(nil)
        host.layoutSubtreeIfNeeded()
        let check = """
        (() => {
          const log = document.getElementById('log');
          if (!log || !log.clientWidth) return null;
          if (document.querySelector('img:not([hidden])')) return null;
          return [document.body.innerText.includes('Shop logo'),
                  getComputedStyle(document.getElementById('action')).borderTopStyle === 'solid',
                  document.getElementById('intro').clientWidth < document.body.clientWidth,
                  log.scrollWidth > log.clientWidth && getComputedStyle(log).overflowX === 'auto',
                  document.documentElement.scrollWidth <= document.documentElement.clientWidth,
                  getComputedStyle(document.getElementById('total')).textAlign.endsWith('right'),
                  ['start', 'left'].includes(getComputedStyle(document.getElementById('itemHeading')).textAlign),
                  getComputedStyle(document.getElementById('priceHeading')).textAlign.endsWith('right'),
                  getComputedStyle(document.getElementById('amount')).textAlign.endsWith('right'),
                  getComputedStyle(document.getElementById('wide').parentElement).overflowX === 'auto'];
        })()
        """
        for _ in 0 ..< 200 {
            // Querying WebKit does not drive the host's layout. Process pending
            // layout on each check, as the replacement-document test below does.
            window.layoutIfNeeded()
            if let checks = try? await store.webView.evaluateJavaScript(check) as? [Bool] {
                #expect(checks == Array(repeating: true, count: 10))
                return
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        Issue.record("The receipt did not finish laying out in WebKit")
    }

    @MainActor
    @Test("replacing or remounting a reader displays the latest document", .serialized, arguments: [false, true])
    func displaysReplacementDocument(remount: Bool) async throws {
        let store = HTMLBodyWebViewStore()
        func reader(_ html: String) -> HTMLBodyWebView {
            HTMLBodyWebView(store: store, html: html, allowRemoteContent: false, stripTrackingPixels: true,
                            fontFamily: .serif, textSize: .large, renderingMode: .original, onOpenURL: { _ in })
        }
        let host = NSHostingView(rootView: reader(String(repeating: "<p>Older message</p>", count: 2000)).id(0))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 600, height: 300),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }
        window.orderBack(nil)
        host.layoutSubtreeIfNeeded()
        let oldDelegate = try #require(store.webView.navigationDelegate)
        host.rootView = reader("<p id='current'>Replacement message</p>").id(remount ? 1 : 0)
        // Reading the retained WKWebView does not drive the SwiftUI host's layout.
        // Flush the replacement before querying the document, even in a background window.
        host.layoutSubtreeIfNeeded()
        for _ in 0 ..< 200 {
            window.layoutIfNeeded()
            let value = try? await store.webView.evaluateJavaScript("document.getElementById('current')?.textContent")
            if value as? String == "Replacement message" {
                let delegate = try #require(store.webView.navigationDelegate)
                #expect((delegate !== oldDelegate) == remount)
                return
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        Issue.record("WebKit did not display the replacement document")
    }

    @MainActor
    @Test("reader requests a new body height when its mounted frame narrows")
    func mountedReaderRemeasuresAfterResize() throws {
        let store = HTMLBodyWebViewStore()
        let webView = try #require(store.webView as? ScrollForwardingWebView)
        var measuredWidths: [CGFloat] = []
        webView.onLayoutWidthChange = { measuredWidths.append($0) }
        webView.setFrameSize(CGSize(width: 700, height: 200))
        webView.layout()
        #expect(measuredWidths.isEmpty)

        webView.setFrameSize(CGSize(width: 350, height: 200))
        webView.layout()
        webView.layout()

        #expect(measuredWidths == [350])
    }

    @Test("wheel events forward to the outer scroll view unless the document outgrows the self-size cap")
    func wheelEventsForwardUnlessDocumentOutgrowsCap() {
        #expect(HTMLBodyScrollForwardingPolicy.forwardsToEnclosingScrollView(
            contentHeight: 1200,
            selfSizingCap: 20000
        ))
        #expect(HTMLBodyScrollForwardingPolicy.forwardsToEnclosingScrollView(
            contentHeight: 20000,
            selfSizingCap: 20000
        ))
        #expect(!HTMLBodyScrollForwardingPolicy.forwardsToEnclosingScrollView(
            contentHeight: 20001,
            selfSizingCap: 20000
        ))
    }

    @MainActor
    @Test("reader store defers WebKit creation until it is needed")
    func readerStoreDefersWebViewCreation() {
        let store = HTMLBodyWebViewStore()

        #expect(!store.isWebViewCreated)
        _ = store.webView
        #expect(store.isWebViewCreated)
    }

    @MainActor
    @Test("reader web view forwards scroll wheel events by default")
    func readerWebViewForwardsScrollWheelByDefault() {
        let store = HTMLBodyWebViewStore()
        let forwarding = store.webView as? ScrollForwardingWebView

        #expect(forwarding != nil)
        #expect(forwarding?.forwardsScrollWheel == true)
    }

    @MainActor
    @Test("reader web view configures a transparent macOS backing so the SwiftUI surface shows through")
    func readerWebViewConfiguresTransparentMacOSBacking() {
        let store = HTMLBodyWebViewStore()
        let webView = store.webView

        #expect(webView.underPageBackgroundColor.alphaComponent == 0)
        #expect((webView.value(forKey: "drawsBackground") as? Bool) == false)
    }

    @MainActor
    @Test("reader web view uses a non-persistent data store so remote images do not share cookies")
    func readerWebViewUsesNonPersistentWebsiteDataStore() {
        let store = HTMLBodyWebViewStore()
        let webView = store.webView

        #expect(!webView.configuration.websiteDataStore.isPersistent)
    }

    @MainActor
    @Test("allowing remote content installs the insecure-HTTP-only blocker mode")
    func allowingRemoteContentKeepsInsecureHTTPBlocked() async throws {
        let store = HTMLBodyWebViewStore()
        var completions = 0
        let reader = HTMLBodyWebView(
            store: store,
            html: "<p>Trusted newsletter</p>",
            allowRemoteContent: true,
            stripTrackingPixels: true,
            fontFamily: .system,
            textSize: .medium,
            renderingMode: .dark,
            onOpenURL: { _ in },
            onDidFinishRendering: { completions += 1 }
        )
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

        for _ in 0 ..< 150 where completions < 1 {
            try await Task.sleep(for: .milliseconds(30))
        }
        #expect(completions == 1)
        #expect(store.installedBlockerMode == .blockInsecureHTTPOnly)
        #expect(store.installedBlockerActive == false)
    }

    @MainActor
    @Test("reader store prewarms and retains one web view across message changes")
    func readerStoreRetainsWebView() {
        let store = HTMLBodyWebViewStore()
        let original = store.webView

        store.prewarm()

        #expect(store.webView === original)
        #expect(store.isPrewarmed)
    }

    @MainActor
    @Test("Cancelling the empty reader before it settles avoids creating WebKit")
    func cancelledPlaceholderDoesNotPrewarm() async {
        let store = HTMLBodyWebViewStore()
        let warmup = Task { await store.prewarmWhenIdle() }
        warmup.cancel()
        await warmup.value
        #expect(!store.isWebViewCreated)
        #expect(!store.isPrewarmed)
    }

    @MainActor
    @Test("late prewarm cannot replace a message document")
    func latePrewarmDoesNotReplaceMessageDocument() {
        let store = HTMLBodyWebViewStore()

        store.prepareForContentLoad()
        store.prewarm()

        #expect(!store.isPrewarmed)
    }

    @MainActor
    @Test("prewarm tracks its navigation so its completion can be ignored")
    func prewarmTracksItsNavigation() {
        let store = HTMLBodyWebViewStore()
        store.prewarm()

        #expect(store.prewarmNavigation != nil)

        store.completePrewarmNavigation()
        #expect(store.prewarmNavigation == nil)

        // The isPrewarmed guard means a second prewarm must not start a new
        // navigation to track.
        store.prewarm()
        #expect(store.prewarmNavigation == nil)

        let released = HTMLBodyWebViewStore()
        released.prewarm()
        #expect(released.prewarmNavigation != nil)
        released.releaseWebView()
        #expect(released.prewarmNavigation == nil)
        #expect(!released.isPrewarmed)
    }

    @Test("reader permits repeated local documents after prewarming")
    func readerPermitsRepeatedLocalDocumentsAfterPrewarming() {
        #expect(HTMLBodyNavigationPolicy.isLocalDocumentURL(URL(string: "about:blank")))
        #expect(!HTMLBodyNavigationPolicy.isLocalDocumentURL(URL(string: "https://example.org")))
        #expect(!HTMLBodyNavigationPolicy.isLocalDocumentURL(URL(string: "file:///tmp/message.html")))
        #expect(!HTMLBodyNavigationPolicy.isLocalDocumentURL(nil))
    }
    #endif

    #if canImport(UIKit)
    @MainActor
    @Test("reader web view configures a transparent iOS backing so the SwiftUI surface shows through")
    func readerWebViewConfiguresTransparentIOSBacking() {
        let store = HTMLBodyWebViewStore()
        let webView = store.webView

        #expect(!webView.isOpaque)
        #expect(webView.backgroundColor == .clear)
        #expect(webView.scrollView.backgroundColor == .clear)
    }
    #endif

    @Test("wrapped message body uses the provided link color")
    func wrappedMessageBodyUsesProvidedLinkColor() {
        let document = HTMLBodyDocument.wrap(
            "<p>Hello</p>",
            linkColorHex: "#7A6DFF"
        )

        #expect(document.contains("a{color:#7A6DFF}"))
        #expect(!document.contains("#2f6fdb"))
    }

    @Test("wrapped message body uses the provided text color")
    func wrappedMessageBodyUsesProvidedTextColor() {
        let document = HTMLBodyDocument.wrap(
            "<p>Hello</p>",
            linkColorHex: "#7A6DFF",
            textColorHex: "#111827"
        )

        #expect(document.contains("color:#111827;"))
    }

    @Test("invalid link colors fall back to current text color")
    func invalidLinkColorsFallBackToCurrentTextColor() {
        let document = HTMLBodyDocument.wrap(
            "<p>Hello</p>",
            linkColorHex: "};body{display:none"
        )

        #expect(document.contains("a{color:currentColor}"))
        #expect(!document.contains("};body{display:none"))
    }

    @Test("wrapped message body uses the selected font and text size")
    func wrappedMessageBodyUsesSelectedFontAndTextSize() {
        let document = HTMLBodyDocument.wrap(
            "<p>Hello</p>",
            linkColorHex: "#7A6DFF",
            fontFamily: .serif,
            textSize: .large
        )

        #expect(document.contains("font:17px ui-serif,Georgia,Times New Roman,serif"))
    }

    @Test("plain text HTML payloads preserve line breaks")
    func plainTextHTMLPayloadsPreserveLineBreaks() {
        let document = HTMLBodyDocument.wrap(
            "Test ok\n\nMvh,\nHenrik <henrik@example.org>",
            linkColorHex: "#7A6DFF"
        )

        #expect(document.contains("Test ok<br><br>Mvh,<br>Henrik &lt;henrik@example.org&gt;"))
    }

    @Test("dark rendering mode keeps the app canvas visible without touching media")
    func darkRenderingModeKeepsAppCanvasVisibleWithoutTouchingMedia() {
        let document = HTMLBodyDocument.wrap(
            #"<p>Hello</p><img src="https://cdn.example.com/logo.png">"#,
            linkColorHex: "#7A6DFF",
            renderingMode: .dark
        )

        #expect(document.contains("background:transparent!important"))
        #expect(document.contains("color:currentColor!important"))
        #expect(document.contains("a{color:#7A6DFF!important}"))
        #expect(document.contains(#"<img src="https://cdn.example.com/logo.png">"#))
        #expect(!document.contains("filter:"))
    }

    @Test("original rendering mode uses a readable white mail canvas")
    func originalRenderingModeUsesReadableWhiteMailCanvas() {
        let document = HTMLBodyDocument.wrap(
            #"<p style="color:#000">Hello</p>"#,
            linkColorHex: "#7A6DFF",
            textColorHex: "#D8DEE9",
            renderingMode: .original
        )

        #expect(document.contains("background:#FFFFFF;"))
        #expect(document.contains("color:#111827;"))
    }

    @Test("reply metadata after separators is wrapped for cleaner styling")
    func replyMetadataAfterSeparatorsIsWrappedForCleanerStyling() {
        let document = HTMLBodyDocument.wrap(
            #"<p>Test ok</p><hr><b>From:</b> Henrik<br><b>Sent:</b> Wednesday<br><b>To:</b> Alex<br><b>Subject:</b> test<br><br>Older body"#,
            linkColorHex: "#7A6DFF",
            renderingMode: .dark
        )

        #expect(document.contains(#"<section class="brev-mail-metadata">"#))
        #expect(document
            .contains(
                #"<b>From:</b> Henrik<br><b>Sent:</b> Wednesday<br><b>To:</b> Alex<br><b>Subject:</b> test<br></section><br>Older body"#
            ))
        #expect(document.contains(".brev-mail-metadata{"))
    }

    @Test("remote-blocked load plan fails closed when blocker is unavailable")
    func remoteBlockedLoadPlanFailsClosedWhenBlockerIsUnavailable() {
        let plan = HTMLBodyLoadPlan.resolve(
            allowRemoteContent: false,
            blockerAvailable: false
        )
        let document = HTMLBodyDocument.wrap(
            plan.bodyHTML(
                originalHTML: #"<p>Hello</p><img src="https://cdn.example.com/pixel.png">"#
            ),
            linkColorHex: "#7A6DFF"
        )

        #expect(plan == .blockedFallback)
        #expect(document.contains("Images from the internet are blocked."))
        #expect(!document.contains("https://cdn.example.com/pixel.png"))
        #expect(!document.contains("<img"))
    }

    @Test("remote-blocked load plan allows original HTML when blocker is available")
    func remoteBlockedLoadPlanAllowsOriginalHTMLWhenBlockerIsAvailable() {
        let plan = HTMLBodyLoadPlan.resolve(
            allowRemoteContent: false,
            blockerAvailable: true
        )

        #expect(plan == .original(blocksRemoteSubresources: true))
        #expect(plan.bodyHTML(originalHTML: "<p>Hello</p>") == "<p>Hello</p>")
    }

    @Test("remote blocker targets network subresources only")
    func remoteBlockerTargetsNetworkSubresourcesOnly() {
        let rule = HTMLRemoteContentBlockerRule.encodedContentRuleList

        #expect(rule.contains(#""url-filter":"^https?://""#))
        #expect(!rule.contains(#""url-filter":".*""#))
        #expect(!rule.contains("data:"))
        #expect(!rule.contains("cid:"))
    }

    @Test("insecure HTTP blocker rejects plain HTTP while permitting HTTPS and inline assets")
    func insecureHTTPBlockerTargetsPlainHTTPOnly() {
        let rule = HTMLRemoteContentBlockerRule.encodedInsecureHTTPContentRuleList

        #expect(rule.contains(#""url-filter":"^http://""#))
        #expect(!rule.contains("https"))
        #expect(!rule.contains("data:"))
        #expect(!rule.contains("cid:"))
    }

    #if DEBUG
    @Test("loopback test override only applies when remote content is allowed and scopes strictly to 127.0.0.1")
    func loopbackTestOverrideIsScopedToAllowedRemoteLoopback() throws {
        #expect(HTMLRemoteContentBlockerMode.resolved(allowRemoteContent: false) == .blockAllRemote)
        #expect(HTMLRemoteContentBlockerMode.resolved(allowRemoteContent: true) == .blockInsecureHTTPOnly)
        let blockedMode = HTMLRemoteContentBlockerMode.resolved(
            allowRemoteContent: false,
            allowLoopbackHTTP: true
        )
        #expect(blockedMode == .blockAllRemote)
        let allowedMode = HTMLRemoteContentBlockerMode.resolved(
            allowRemoteContent: true,
            allowLoopbackHTTP: true
        )
        #expect(allowedMode == .blockInsecureHTTPExceptLoopbackForTesting)

        let ruleData = Data(HTMLRemoteContentBlockerRule.encodedInsecureHTTPExceptLoopbackTestRuleList.utf8)
        let object = try JSONSerialization.jsonObject(with: ruleData)
        let rules = try #require(object as? [[String: [String: String]]])
        #expect(rules.count == 2)
        #expect(rules[0]["trigger"]?["url-filter"] == "^http://")
        #expect(rules[0]["action"]?["type"] == "block")
        #expect(rules[1]["trigger"]?["url-filter"] == #"^http://127\.0\.0\.1:[0-9]+/"#)
        #expect(rules[1]["action"]?["type"] == "ignore-previous-rules")
    }
    #endif

    @Test("wrapped message documents set a no-referrer meta policy")
    func wrappedDocumentSetsNoReferrerPolicy() {
        let document = HTMLBodyDocument.wrap("<p>Hello</p>", linkColorHex: "#7A6DFF")

        #expect(document.contains(#"<meta name="referrer" content="no-referrer">"#))
    }

    @Test("website data reset policy flushes cookies when reusing a reader for another message")
    func websiteDataResetPolicyIsolatesMessages() {
        #expect(!HTMLBodyWebsiteDataResetPolicy.shouldClearWebsiteData(
            hasAllowedRemoteContentSession: false,
            needsWebsiteDataReset: false,
            previousMessageID: "msg-1",
            nextMessageID: "msg-2"
        ))
        #expect(HTMLBodyWebsiteDataResetPolicy.shouldClearWebsiteData(
            hasAllowedRemoteContentSession: false,
            needsWebsiteDataReset: true,
            previousMessageID: "msg-1",
            nextMessageID: "msg-1"
        ))
        #expect(!HTMLBodyWebsiteDataResetPolicy.shouldClearWebsiteData(
            hasAllowedRemoteContentSession: true,
            needsWebsiteDataReset: false,
            previousMessageID: "msg-1",
            nextMessageID: "msg-1"
        ))
        #expect(HTMLBodyWebsiteDataResetPolicy.shouldClearWebsiteData(
            hasAllowedRemoteContentSession: true,
            needsWebsiteDataReset: false,
            previousMessageID: "msg-1",
            nextMessageID: "msg-2"
        ))
        #expect(HTMLBodyWebsiteDataResetPolicy.shouldClearWebsiteData(
            hasAllowedRemoteContentSession: true,
            needsWebsiteDataReset: false,
            previousMessageID: nil,
            nextMessageID: "msg-2"
        ))
    }

    @Test("static snapshot rendering preserves readable HTML text")
    func staticSnapshotRenderingPreservesReadableHTMLText() {
        #expect(
            HTMLBodyStaticSnapshot.plainText(
                from: "<p>Hello <strong>Brev</strong></p><p>Second line</p>"
            ) == "Hello Brev Second line"
        )
    }

    @Test("HTML rendering defaults follow the app theme")
    func htmlRenderingDefaultsFollowTheAppTheme() {
        let lightTheme = BrevThemes.builtIns.first { $0.mode == .light }!
        let darkTheme = BrevThemes.builtIns.first { $0.mode == .dark }!

        #expect(HTMLBodyRenderingMode.default(for: lightTheme) == .original)
        #expect(HTMLBodyRenderingMode.default(for: darkTheme) == .dark)
    }

    @Test("rendering mode toggle names the clean dark renderer")
    func renderingModeToggleNamesCleanDarkRenderer() {
        #expect(HTMLBodyRenderingMode.original.toggleTitle == "Dark")
        #expect(HTMLBodyRenderingMode.dark.toggleTitle == "Original")
    }

    @Test("navigation error policy identifies NSURLErrorCancelled only")
    func navigationErrorPolicyIdentifiesCancelledOnly() {
        #expect(HTMLBodyNavigationErrorPolicy.isCancellation(URLError(.cancelled)))
        #expect(HTMLBodyNavigationErrorPolicy.isCancellation(
            NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)
        ))
        #expect(!HTMLBodyNavigationErrorPolicy.isCancellation(URLError(.timedOut)))
        #expect(!HTMLBodyNavigationErrorPolicy.isCancellation(
            NSError(domain: "WebKitErrorDomain", code: 102)
        ))
    }

    @Test("load recovery ignores cancellation after paint and retries cancellation before paint without burning budget")
    func loadRecoveryHandlesCancellationCleanly() {
        var state = HTMLBodyLoadRecoveryState()
        state.beginFreshLoad()
        state.beginNavigation()

        // Provisional cancellations reload cleanly without burning the failure retry.
        #expect(state.handleNavigationError(URLError(.cancelled)) == .reload(isRetry: false))
        #expect(!state.hasRetried)
        #expect(state.handleNavigationError(URLError(.cancelled)) == .reload(isRetry: false))
        #expect(!state.hasRetried)

        // Once painted, a cancellation (e.g. stopLoading on pending subresources)
        // is ignored and does not clear or reload the document.
        state.beginNavigation()
        state.markNavigationStarted()
        state.markPainted()
        #expect(state.handleNavigationError(URLError(.cancelled)) == .ignore)
        #expect(!state.hasRetried)

        // Bounded protection: repeated pre-paint cancellations beyond the cap
        // still fall back cleanly rather than looping forever.
        state.beginFreshLoad()
        state.beginNavigation()
        #expect(state.handleNavigationError(URLError(.cancelled)) == .reload(isRetry: false))
        #expect(state.handleNavigationError(URLError(.cancelled)) == .reload(isRetry: false))
        #expect(state.handleNavigationError(URLError(.cancelled)) == .reload(isRetry: true))
        #expect(state.handleNavigationError(URLError(.cancelled)) == .fallback)
    }

    @Test("load recovery coalesces companion process termination arriving after a navigation failure")
    func loadRecoveryCoalescesCompanionTermination() {
        var state = HTMLBodyLoadRecoveryState()
        state.beginFreshLoad()
        state.beginNavigation()

        // First failure schedules retry #1.
        #expect(state.handleNavigationError(URLError(.networkConnectionLost)) == .reload(isRetry: true))
        #expect(state.hasRetried)

        // Retry calls loadHTMLString, then the companion processDidTerminate
        // from the same crash arrives before the new navigation starts.
        state.beginNavigation()
        #expect(state.handleProcessTermination() == .reload(isRetry: true))

        // After the reload starts and paints, a genuine second crash falls back.
        state.beginNavigation()
        state.markNavigationStarted()
        state.markPainted()
        #expect(state.handleProcessTermination() == .fallback)
    }

    @Test("load recovery absorbs one delayed pre-start termination from rapid switching and resets on fresh load")
    func loadRecoveryCoalescesPreStartTerminationAndResetsOnFreshLoad() {
        var state = HTMLBodyLoadRecoveryState()
        state.beginFreshLoad()
        state.beginNavigation()

        // Delayed termination arrives before didStartProvisionalNavigation:
        // reload once without exhausting the post-start retry budget.
        #expect(state.handleProcessTermination() == .reload(isRetry: false))
        #expect(!state.hasRetried)

        // After starting and painting, one real crash still retries once;
        // a second crash falls back.
        state.beginNavigation()
        state.markNavigationStarted()
        state.markPainted()
        #expect(state.handleProcessTermination() == .reload(isRetry: true))

        state.beginNavigation()
        state.markNavigationStarted()
        state.markPainted()
        #expect(state.handleProcessTermination() == .fallback)

        // Moving to a new message resets all recovery counters.
        state.beginFreshLoad()
        state.beginNavigation()
        state.markNavigationStarted()
        state.markPainted()
        #expect(!state.hasRetried)
        #expect(state.handleProcessTermination() == .reload(isRetry: true))
    }
}
