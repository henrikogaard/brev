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
@testable import BrevMail
import BrevThemes
import Foundation
import SwiftUI
import Testing
import WebKit

/// How senders' designs look in the real reader web view. The views have no window, and the mails are made up.
@Suite("Reading senders' designs", .serialized)
@MainActor
struct HTMLBodyReaderScriptsTests {
    // MARK: Width

    @Test("a mail made for a wider window fits the pane, also when the pane changes")
    func fitsWideMail() async throws {
        let reader = try await TestReader(Self.wideMail, width: 600)
        defer { reader.close() }
        let fitted = try await reader.layout()
        #expect(fitted.isWithinPane && fitted.zoom < 0.7)
        // The view is as tall as the mail, so neither direction needs a scroll bar.
        #expect(abs(fitted.contentHeight - fitted.viewHeight) <= 2)

        try await reader.resize(to: 1100)
        #expect(try await reader.layout { $0.zoom == 1 }.zoom == 1)
        try await reader.resize(to: 700)
        let narrower = try await reader.layout { $0.zoom < 1 }
        #expect(narrower.isWithinPane && narrower.zoom < 0.8 && narrower.zoom > fitted.zoom)
    }

    @Test("a mail that fits keeps its size, and a long address wraps instead of shrinking the mail", arguments: [
        "<p>Hello</p><table width='100%'><tr><td>A</td><td>B</td></tr></table>",
        "<div>See https://example.test/\(String(repeating: "abcdefghij", count: 20))</div>",
        "<table><tr><td>https://example.test/\(String(repeating: "abcdefghij", count: 20))</td></tr></table>",
        "<p>Hello</p><div style='position:absolute;left:9000px'>Hidden</div>",
    ])
    func keepsSize(html: String) async throws {
        // Taller than the smallest height the reader gives a mail.
        let reader = try await TestReader(html + "<p style='height:100px'>Bye</p>", width: 480)
        defer { reader.close() }
        #expect(try await reader.layout().zoom == 1)
    }

    @Test("a table that is a little too wide is made to fit, without a scroll bar of its own")
    func fitsDataTable() async throws {
        let cells = (1 ... 6).map { "<td style='min-width:90px'>\($0),00</td>" }.joined()
        let heads = (1 ... 6).map { "<th>Column \($0)</th>" }.joined()
        let reader = try await TestReader(
            "<p style='height:100px'>Hello</p><table id='data'><thead><tr>\(heads)</tr></thead><tbody><tr>\(cells)</tr></tbody></table>",
            width: 540
        )
        defer { reader.close() }
        #expect(try await reader.layout().zoom == 1)
        let excess = try await reader.number("""
        const frame = document.getElementById('data').parentElement;
        return frame.scrollWidth - frame.clientWidth;
        """)
        #expect(excess <= 1)
    }

    @Test("find points at the right place in a mail that was made smaller")
    func findsInFittedMail() async throws {
        let reader = try await TestReader(Self.wideMail, width: 600)
        defer { reader.close() }
        let found = try await reader.store.webView.callAsyncJavaScript(
            HTMLBodyDocument.findMatches,
            arguments: ["query": "last line", "active": 0, "reveal": true, "cap": 20000],
            in: nil, contentWorld: .defaultClient
        )
        let report = try #require(found as? [String: Any])
        let position = try #require(report["position"] as? CGFloat)
        let height = try await reader.layout().contentHeight
        #expect(position < height && position > height - 60)
    }

    // MARK: Colors

    @Test("a sender's own dark or white page draws no box in a dark pane, and its text stays readable")
    func dropsPageBackground() async throws {
        let html = """
        <style>
        body, .page { background: #0a0a0b !important }
        .card { background: #ffffff !important; border: 1px solid #ffffff; border-top: 12px solid #ffffff }
        .ink { color: #111111 !important }
        .brand { background: #ffd400 !important }
        </style>
        <table class="page" width="100%"><tr><td>
        <div class="card" id="card"><p class="ink" id="ink">Dark ink</p><a href="https://example.test" class="ink" id="link">Link</a></div>
        <div class="brand" id="brand"><span id="onBrand">On yellow</span></div>
        </td></tr></table>
        """
        let reader = try await TestReader(html, width: 600)
        defer { reader.close() }
        let style = reader.style
        for element in ["document.body", "document.querySelector('.page')", "document.getElementById('card')"] {
            #expect(try await reader.css("background-color", of: element) == "rgba(0, 0, 0, 0)")
        }
        #expect(try await reader.css("border-left-color", of: "document.getElementById('card')")
            == Self.rgb(style.borderColorCSS))
        #expect(try await reader.css("border-top-color", of: "document.getElementById('card')") == "rgba(0, 0, 0, 0)")
        #expect(try await reader.css("color", of: "document.getElementById('ink')") == Self.rgb(style.textColorHex))
        #expect(try await reader.css("color", of: "document.getElementById('link')") == Self.rgb(style.linkColorHex))
        // A colored area is part of the design. Only its text changes.
        #expect(try await reader.css("background-color", of: "document.getElementById('brand')") == "rgb(255, 212, 0)")
        #expect(try await reader.css("color", of: "document.getElementById('onBrand')") == "rgb(17, 24, 39)")
    }

    @Test("folded reply history gets the same colors as the rest of the mail")
    func colorsFoldedHistory() async throws {
        let reader = try await TestReader("""
        <p>Thanks!</p><blockquote type="cite"><div id="card" style="background:#ffffff !important">
        <p id="ink" style="color:#111111 !important">\(String(repeating: "An earlier reply. ", count: 50))</p></div></blockquote>
        """, width: 600)
        defer { reader.close() }
        #expect(try await reader.css("display", of: "document.querySelector('blockquote')") == "none")
        #expect(try await reader.css("background-color", of: "document.getElementById('card')") == "rgba(0, 0, 0, 0)")
        #expect(try await reader.css("color", of: "document.getElementById('ink')")
            == Self.rgb(reader.style.textColorHex))
    }

    @Test("lines are flat and in the color of the theme, and round corners stay round")
    func evensOutLines() async throws {
        let reader = try await TestReader("""
        <table id="table" border="1"><tr><th>Item</th><th>Price</th></tr><tr><td id="cell">Tea</td><td>12,00</td></tr></table>
        <table id="round" style="border:1px solid #eee;border-radius:12px"><tr><td>Hello</td></tr></table>
        <a id="button" href="https://example.test" style="padding:8px;background:#ffffff !important">Open</a>
        """, width: 600)
        defer { reader.close() }
        let line = Self.rgb(reader.style.borderColorCSS)
        for element in ["table", "cell", "round"].map({ "document.getElementById('\($0)')" }) {
            #expect(try await reader.css("border-top-style", of: element) == "solid")
            #expect(try await reader.css("border-top-color", of: element) == line)
        }
        #expect(try await reader.css("border-collapse", of: "document.getElementById('round')") == "separate")
        // A button that kept its own background needs no outline from the reader.
        let button = "document.getElementById('button')"
        #expect(try await reader.css("background-color", of: button) == "rgb(255, 255, 255)")
        #expect(try await reader.css("border-top-color", of: button) == "rgba(0, 0, 0, 0)")
    }

    @Test("Original leaves every color of the sender alone")
    func originalKeepsColors() async throws {
        let reader = try await TestReader(
            "<div id='page' style='background:#0a0a0b;border:1px solid #fff;color:#ddd'>Hello</div>",
            width: 600, mode: .original
        )
        defer { reader.close() }
        let page = "document.getElementById('page')"
        #expect(try await reader.css("background-color", of: page) == "rgb(10, 10, 11)")
        #expect(try await reader.css("border-left-color", of: page) == "rgb(255, 255, 255)")
        #expect(try await reader.css("color", of: page) == "rgb(221, 221, 221)")
    }

    private static let wideMail = """
    <table width="960" style="width:960px"><tr><td>
    <p>\(String(repeating: "An offer from the shop. ", count: 60))</p>
    <table width="100%" border="1"><tr><td>Order</td><td align="right">1 299,00</td></tr></table>
    <p>The last line</p></td></tr></table>
    """

    private static func rgb(_ hex: String) -> String {
        let value = Int(hex.dropFirst().prefix(6), radix: 16) ?? 0
        return "rgb(\(value >> 16), \(value >> 8 & 0xFF), \(value & 0xFF))"
    }
}

/// The reader with one mail in it, laid out in a view of its own.
@MainActor
final class TestReader {
    struct Layout {
        let zoom: Double
        let isWithinPane: Bool
        /// From the top of the page to the end of the last thing in it.
        let contentHeight: CGFloat
        let viewHeight: CGFloat
        /// Whether the page knows the width of the view, and the view the height of the page.
        let isSettled: Bool
    }

    let store = HTMLBodyWebViewStore()
    let style: MessageBodyStyle
    private let host: NSHostingView<AnyView>
    private var height: CGFloat = 0

    init(_ html: String, width: CGFloat, mode: HTMLBodyRenderingMode = .dark, theme: BrevTheme = .brevMonoDark) async throws {
        style = MessageBodyStyle.resolve(
            theme: theme, fontFamily: .system, textSize: .medium, renderingMode: mode, bodyInsetPoints: 0
        )
        host = NSHostingView(rootView: AnyView(EmptyView()))
        host.frame = CGRect(x: 0, y: 0, width: width, height: 2000)
        var isDone = false
        host.rootView = AnyView(
            HTMLBodyWebView(
                store: store, html: html, allowRemoteContent: false, stripTrackingPixels: true, fontFamily: .system,
                textSize: .medium, renderingMode: mode, onOpenURL: { _ in }, onDidFinishRendering: { isDone = true },
                onMeasuredHeightChange: { [weak self] in self?.height = $0 }
            )
            .environment(\.brevTheme, theme)
            .frame(maxHeight: .infinity, alignment: .top)
        )
        try await wait { isDone && !self.store.webView.isLoading && self.isSettled }
    }

    func resize(to width: CGFloat) async throws {
        host.setFrameSize(CGSize(width: width, height: host.frame.height))
        try await wait { self.store.webView.frame.width == width && self.isSettled }
    }

    /// The layout once the view is as tall as the mail and `isDone`. The page takes in a new size a moment later.
    func layout(once isDone: (Layout) -> Bool = { _ in true }) async throws -> Layout {
        var layout = try await currentLayout()
        for _ in 0 ..< 200 where !layout.isSettled || !isDone(layout) {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(25))
            layout = try await currentLayout()
        }
        return layout
    }

    private func currentLayout() async throws -> Layout {
        let result = try await store.webView.callAsyncJavaScript("""
        const root = document.documentElement;
        return [parseFloat(document.body.style.zoom) || 1, root.scrollWidth - root.clientWidth, root.offsetHeight, innerWidth];
        """, arguments: [:], in: nil, contentWorld: .defaultClient)
        let values = try #require(result as? [Double])
        let size = store.webView.frame.size
        return Layout(
            zoom: values[0], isWithinPane: values[1] <= 1, contentHeight: values[2], viewHeight: size.height,
            // A page that is wider than the view leaves room for a scroll bar.
            isSettled: abs(values[2] - size.height) <= 20 && abs(values[3] - size.width) < 1
        )
    }

    func number(_ script: String) async throws -> Double {
        let result = try await store.webView.callAsyncJavaScript(
            script, arguments: [:], in: nil, contentWorld: .defaultClient
        )
        return try #require(result as? Double)
    }

    func css(_ property: String, of element: String) async throws -> String {
        let result = try await store.webView.callAsyncJavaScript(
            "return getComputedStyle(\(element)).getPropertyValue(property);",
            arguments: ["property": property], in: nil, contentWorld: .defaultClient
        )
        return try #require(result as? String)
    }

    func close() { store.webView.stopLoading() }

    private var isSettled: Bool { height > 0 && abs(store.webView.frame.height - height) < 1 }

    private func wait(until isDone: () -> Bool) async throws {
        for _ in 0 ..< 800 {
            host.layoutSubtreeIfNeeded()
            if isDone() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        Issue.record("The reader did not settle")
    }
}
#endif
