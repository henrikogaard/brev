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
import Foundation
import Network
import SwiftUI
import Testing
import WebKit

/// Hostile mail in the real reader web view (#284). The views have no window. The only server is
/// a listener on 127.0.0.1, so a request that should have been blocked is seen instead of sent.
extension HTMLBodyDocumentTests {
    @MainActor
    @Test("Hostile HTML runs no script and asks for nothing while blocked, and only shows its images after Load")
    func hostileHTML() async throws {
        #if DEBUG
        HTMLRemoteContentBlockerTestPolicy.allowsLoopbackHTTP = true
        defer { HTMLRemoteContentBlockerTestPolicy.allowsLoopbackHTTP = false }
        #endif
        let picture = try Self.picture()
        let server = try await LoopbackServer.start(picture: picture)
        defer { server.stop() }
        let resolved = await MessageInlineCIDRenderPolicy.rewriteCIDImageSources(
            in: Self.hostileHTML(base: server.base),
            attachments: [Attachment(
                id: "logo", name: "logo.png", mimeType: "image/png", sizeBytes: picture.count,
                isInline: true, contentID: "<logo@example.test>", resource: "part-2"
            )]
        ) { _ in picture }
        let html = try #require(resolved)

        let store = HTMLBodyWebViewStore()
        var paints = 0
        var opened: [URL] = []
        func reader(allowed: Bool) -> some View {
            HTMLBodyWebView(
                store: store, html: html, allowRemoteContent: allowed, stripTrackingPixels: true,
                fontFamily: .system, textSize: .medium, renderingMode: .dark,
                onOpenURL: { opened.append($0) }, onDidFinishRendering: { paints += 1 }
            )
            .frame(width: 480, height: 320)
        }
        let host = NSHostingView(rootView: reader(allowed: false))
        host.frame = CGRect(x: 0, y: 0, width: 480, height: 320)
        defer { store.webView.stopLoading() }

        try await Self.wait(for: "the blocked message", in: host) { paints >= 1 && !store.webView.isLoading }
        try await Self.pressEverything(in: store.webView)
        try await Self.wait(for: "the web link", in: host) { !opened.isEmpty }
        let blocked = try await PageState.read(store.webView)
        #expect(server.requests.isEmpty)
        #expect(blocked.scriptRuns == "none")
        #expect(blocked.hasText)
        // The picture that came with the message is shown. The remote one is only its text.
        #expect(blocked.pictures == ["logo"])
        #expect(blocked.text.contains("Remote picture"))
        #expect(opened == [Self.webLink])

        host.rootView = reader(allowed: true)
        try await Self.wait(for: "the remote pictures", in: host) {
            paints >= 2 && !store.webView.isLoading && server.requests.contains("GET /background.png")
        }
        try await Self.pressEverything(in: store.webView)
        try await Self.wait(for: "the web link again", in: host) { opened.count == 2 }
        let loaded = try await PageState.read(store.webView)
        #expect(loaded.scriptRuns == "none")
        #expect(loaded.hasText)
        #expect(loaded.pictures == ["remote", "logo"])
        #expect(opened == [Self.webLink, Self.webLink])
        // No script, form, frame, redirect or tracking pixel, also after Load.
        #expect(Set(server.requests) == ["GET /picture.png", "GET /background.png", "GET /style.css"])
    }

    @MainActor
    @Test("Unencrypted HTTP subresources stay blocked even after remote content is allowed")
    func insecureHTTPStaysBlockedAfterAllowingRemoteContent() async throws {
        #if DEBUG
        #expect(!HTMLRemoteContentBlockerTestPolicy.allowsLoopbackHTTP)
        #endif
        let server = try await LoopbackServer.start(picture: Self.picture())
        defer { server.stop() }
        let html = """
        <p>Your parcel is waiting.</p>
        <img id="remote" src="\(server.base)/picture.png" alt="Remote picture" width="40" height="30">
        """
        let store = HTMLBodyWebViewStore()
        var paints = 0
        let host = NSHostingView(rootView: HTMLBodyWebView(
            store: store, html: html, allowRemoteContent: true, stripTrackingPixels: true,
            fontFamily: .system, textSize: .medium, renderingMode: .dark,
            onOpenURL: { _ in }, onDidFinishRendering: { paints += 1 }
        ).frame(width: 480, height: 320))
        host.frame = CGRect(x: 0, y: 0, width: 480, height: 320)
        defer { store.webView.stopLoading() }

        try await Self.wait(for: "the HTTPS-only remote load", in: host) { paints >= 1 && !store.webView.isLoading }
        let state = try await PageState.read(store.webView)
        #expect(state.hasText)
        #expect(state.pictures.isEmpty)
        #expect(store.installedBlockerMode == .blockInsecureHTTPOnly)
        #expect(server.requests.isEmpty)
    }

    /// A remote image in a message of its own, and whether the reader offers to download it.
    /// The disguised ones are blocked without a banner. `HOST` is replaced by the server.
    private static let remoteImages: [(html: String, showsBanner: Bool)] = [
        (#"<img src="http://HOST/picture.png" alt="Offer" width="40" height="30">"#, true),
        (#"<img src="data:image/gif;base64,AAAA" srcset="http://HOST/picture.png 1x, http://HOST/picture.png 2x">"#, true),
        (#"<svg width="40" height="30"><image href="http://HOST/picture.png" width="40" height="30"/></svg>"#, true),
        (#"<base href="http://HOST/"><img src="picture.png" alt="Offer" width="40" height="30">"#, true),
        (#"<object data="http://HOST/picture.png" type="image/png" width="40" height="30"></object>"#, true),
        (#"<div style="width:40px;height:30px;background:url(&#104;ttp://HOST/picture.png)"></div>"#, false),
        (#"<style>p { background: url(\68 ttp://HOST/picture.png) }</style>"#, false),
        (#"<img src="http:/HOST/picture.png" alt="Offer" width="40" height="30">"#, false)
    ]

    @MainActor
    @Test("The message reader fetches no remote image, however it is written, before Download images is pressed",
          arguments: remoteImages)
    func readerBlocksByDefault(html: String, showsBanner: Bool) async throws {
        #if DEBUG
        HTMLRemoteContentBlockerTestPolicy.allowsLoopbackHTTP = true
        defer { HTMLRemoteContentBlockerTestPolicy.allowsLoopbackHTTP = false }
        #endif
        let server = try await LoopbackServer.start(picture: Self.picture())
        defer { server.stop() }
        let suite = "HTMLBodyHostileContent-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let header = MessageHeader(
            id: "m1", threadID: "t1", folderID: "inbox",
            from: Correspondent(name: "Parcels", email: "news@parcels.example"),
            to: [Correspondent(email: "qa@example.test")], subject: "Parcel", snippet: "",
            date: Date(timeIntervalSince1970: 1_780_100_000), isRead: true
        )
        let body = MessageBody(
            messageID: header.id,
            html: "<p>Your parcel is waiting.</p>" + html
                .replacingOccurrences(of: "HOST", with: server.base.replacingOccurrences(of: "http://", with: ""))
        )
        let host = NSHostingView(rootView: MessageDetailView(backend: MockBackend(), header: header, preloadedBody: body)
            .defaultAppStorage(defaults)
            .frame(width: 700, height: 600))
        host.frame = CGRect(x: 0, y: 0, width: 700, height: 600)
        var webView: WKWebView?
        defer { webView?.stopLoading() }
        try await Self.wait(for: "the reader", in: host) {
            webView = Self.webView(in: host)
            return webView != nil
        }
        let shown = try #require(webView)
        // The web view warms up with an empty page, so wait for the text of the message.
        let deadline = ContinuousClock.now + .seconds(20)
        while await (try? PageState.read(shown))?.hasText != true, ContinuousClock.now < deadline {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
        // Give a request that must not happen the time to happen.
        try await Task.sleep(for: .milliseconds(300))
        let page = try await PageState.read(shown)
        #expect(page.hasText)
        #expect(server.requests.isEmpty)

        let title = MessageRemoteContentPrivacyPresentation.downloadImagesActionTitle
        guard showsBanner else {
            #expect(MailHostedControl.find(in: host, containing: title, role: .button) == nil)
            return
        }
        try #require(try await MailHostedControl.element(in: host, containing: title, role: .button).press())
        try await Self.wait(for: "the remote image", in: host) { !server.requests.isEmpty }
        #expect(Set(server.requests) == ["GET /picture.png"])
    }

    @MainActor
    private static func webView(in view: NSView) -> WKWebView? {
        (view as? WKWebView) ?? view.subviews.lazy.compactMap(webView(in:)).first
    }

    // MARK: - Fixtures

    private static let webLink = URL(string: "https://www.example.test/offer?id=7#top")!

    /// Every script reports by marking the page and by asking the server for something.
    private static func hostileHTML(base: String) -> String {
        func run(_ name: String) -> String {
            "document.documentElement.dataset.ran='\(name)';new Image().src='\(base)/ran-\(name).png'"
        }
        return """
        <p>Your parcel is waiting.</p>
        <script>\(run("inline"))</script>
        <script src="\(base)/remote.js"></script>
        <img src="data:image/png;base64,AAAA" onerror="\(run("handler"))">
        <svg width="10" height="10" onload="\(run("svg"))"><rect width="10" height="10"/></svg>
        <link rel="stylesheet" href="\(base)/style.css">
        <img id="remote" src="\(base)/picture.png" alt="Remote picture" width="40" height="30">
        <img id="logo" src="cid:logo@example.test" alt="Logo">
        <img src="cid:missing@example.test" alt="Missing picture">
        <img src="\(base)/open.gif" width="1" height="1">
        <div style="width:20px;height:20px;background-image:url('\(base)/background.png')"></div>
        <iframe src="\(base)/frame.html"></iframe>
        <iframe srcdoc="<script>parent.\(run("frame"))</script>"></iframe>
        <meta http-equiv="refresh" content="0;url=\(base)/refresh">
        <form action="\(base)/form" method="post"><input name="password" value="x"><button>Send</button></form>
        <a href="javascript:\(run("link"))">Script link</a>
        <a href="data:text/html,<script>\(run("data"))</script>">Data link</a>
        <a href="file:///etc/hosts">File link</a>
        <a href="\(webLink.absoluteString)">Web link</a>
        """
    }

    /// Sends the form and follows every link, the web link last.
    @MainActor
    private static func pressEverything(in webView: WKWebView) async throws {
        for index in 0 ..< 5 {
            _ = try await webView.callAsyncJavaScript(
                "document.querySelectorAll('form button, a')[index].click(); return true",
                arguments: ["index": index], in: nil, contentWorld: .defaultClient
            )
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    private static func picture() throws -> Data {
        let bitmap = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 3, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        return try #require(bitmap.representation(using: .png, properties: [:]))
    }

    /// Lays the view out by hand, because no window does it.
    @MainActor
    private static func wait(for what: String, in host: NSView, until isDone: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(20)
        while !isDone(), ContinuousClock.now < deadline {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require(isDone(), "Never got \(what)")
        // Give a request that must not happen the time to happen.
        try await Task.sleep(for: .milliseconds(300))
    }

    /// What the page shows, read from outside the sender's own script world.
    private struct PageState: Decodable {
        let text: String
        let scriptRuns: String
        /// The ids of the images that were drawn.
        let pictures: [String]

        var hasText: Bool { text.contains("Your parcel is waiting.") }

        @MainActor
        static func read(_ webView: WKWebView) async throws -> Self {
            let json = try await webView.callAsyncJavaScript(
                """
                return JSON.stringify({
                    text: document.body?.innerText ?? '',
                    scriptRuns: document.documentElement.dataset.ran ?? 'none',
                    pictures: Array.from(document.images).filter(image => image.naturalWidth).map(image => image.id)
                });
                """, arguments: [:], in: nil, contentWorld: .defaultClient
            )
            let text = try #require(json as? String)
            return try JSONDecoder().decode(Self.self, from: Data(text.utf8))
        }
    }
}

/// Answers on 127.0.0.1 only, and remembers what it was asked for.
private final class LoopbackServer: @unchecked Sendable {
    private let listener: NWListener
    private let picture: Data
    private let queue = DispatchQueue(label: "test.loopback-server")
    private let lock = NSLock()
    private var recorded: [String] = []

    /// Method and path of every request so far.
    var requests: [String] { lock.withLock { recorded } }
    var base: String { "http://127.0.0.1:\(listener.port?.rawValue ?? 0)" }

    private init(picture: Data) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        self.picture = picture
    }

    static func start(picture: Data) async throws -> LoopbackServer {
        let server = try LoopbackServer(picture: picture)
        server.listener.newConnectionHandler = { [weak server] in server?.answer($0) }
        server.listener.start(queue: server.queue)
        for _ in 0 ..< 250 where (server.listener.port?.rawValue ?? 0) == 0 {
            try await Task.sleep(for: .milliseconds(20))
        }
        try #require((server.listener.port?.rawValue ?? 0) != 0, "The loopback server never started")
        return server
    }

    func stop() { listener.cancel() }

    private func answer(_ connection: NWConnection) {
        connection.start(queue: queue)
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16 * 1024) { [self] data, _, _, _ in
            guard let line = data.map({ String(decoding: $0, as: UTF8.self) })?.components(separatedBy: "\r\n").first,
                  !line.isEmpty else { return connection.cancel() }
            let request = line.split(separator: " ").prefix(2).joined(separator: " ")
            lock.withLock { recorded.append(request) }
            let type = request.hasSuffix(".png") ? "image/png" : request.hasSuffix(".css") ? "text/css" : "text/html"
            let body = type == "image/png" ? picture : Data()
            let head = "HTTP/1.1 200 OK\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
            connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
        }
    }
}
#endif
