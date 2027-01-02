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

@testable import BrevMail
import Foundation
import Testing

@Suite("MessageHTMLResourceRemover")
struct MessageHTMLResourceRemoverTests {
    @Test("an address that is hidden from the remote-content check does not reach the importer", arguments: [
        #"<p style="background:url(\68ttps://t.example/a.gif)">Hi</p>"#,
        #"<p style="background:u&#114;l(&#104;ttps://t.example/a.gif)">Hi</p>"#,
        #"<style>p{background:\75rl(\68ttps://t.example/a.gif)}</style><p>Hi</p>"#,
        #"<style>@import "\68ttps://t.example/a.css";</style><p>Hi</p>"#,
        #"<svg><use xlink:href="https://t.example/a.svg#x"/></svg><p>Hi</p>"#,
        #"<p>Hi</p><img/src=https://t.example/a.gif"#,
        #"<p>Hi</p><!--><img src='https://t.example/a.gif'>-->"#,
        #"<iframe srcdoc="<img src=https://t.example/a.gif>"></iframe><p>Hi</p>"#,
        #"<input type=image src=https://t.example/a.gif><p>Hi</p>"#,
        #"<title><p title="</title><img src=https://t.example/a.gif>"></title><p>Hi</p>"#,
    ])
    func hiddenAddressesAreRemoved(html: String) {
        let result = MessageHTMLResourceRemover.removingResources(from: html)
        #expect(!result.contains("t.example"))
        #expect(result.contains("Hi</p>"))
    }

    @Test("text, links, formatting and the message's own pictures stay")
    func harmlessMarkupStays() {
        let html = ##"<div style="color:#333;font-weight:bold" class="a">1 &lt; 2 &amp; <a href="https://brev.example/?a=1&amp;b=2">"##
            + #"link</a><br><img alt="Logo" src="data:image/png;base64,AAAA"></div>"#
        #expect(MessageHTMLResourceRemover.removingResources(from: html) == html)
        #expect(MessageHTMLResourceRemover.removingResources(from: "<style>p{margin:0}</style>5 < 6 æøå")
            == "<style>p{margin:0}</style>5 &lt; 6 æøå")
    }

    @Test("only a message without recognized remote content is rebuilt")
    func importPolicyUsesIt() {
        let remote = #"<img src="https://cdn.example/a.jpg" width="300"><p onclick="x">Hi</p>"#
        #expect(MessageHTMLImportPolicy.prepareForNativeImport(remote, stripTrackingPixels: false) == remote)
        let hidden = #"<p style="background:url(\68ttps://t.example/a.gif)">Hi</p>"#
        #expect(MessageHTMLImportPolicy.prepareForNativeImport(hidden, stripTrackingPixels: false) == "<p>Hi</p>")
    }
}
