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

@Suite("Text on event, contact and task pages")
struct PIMDetailTextTests {
    @Test("a description saved as HTML shows as text, and a named link keeps its address")
    func plainText() {
        let html = #"<p>Bring the drawings.</p><a href="https://example.com/plan">The plan</a>"#
        let text = PIMDetailText.plain(html)
        #expect(text.contains("Bring the drawings."))
        #expect(text.contains("The plan https://example.com/plan"))
        #expect(!text.contains("<"))
        // Text without tags is somebody's own, also when it has the signs in it.
        #expect(PIMDetailText.plain("a < b and b > c") == "a < b and b > c")
        #expect(PIMDetailText.plain("Ask Anne <a.hansen@example.org>") == "Ask Anne <a.hansen@example.org>")
    }

    @Test("only web and mail addresses open when they are pressed")
    func links() {
        let text = PIMDetailText.linked("Read https://example.com or write to kari@example.org")
        #expect(text.runs.compactMap(\.link).map(\.absoluteString) == [
            "https://example.com", "mailto:kari@example.org"
        ])
    }

    @Test("a phone number is called without its extension")
    func calls() {
        #expect(PIMDetailText.callURL("+47 22 33 44 55")?.absoluteString == "tel:+4722334455")
        #expect(PIMDetailText.callURL("22 33 44 55 ext. 12")?.absoluteString == "tel:22334455")
        #expect(PIMDetailText.callURL("*21#")?.absoluteString == "tel:*21%23")
        #expect(PIMDetailText.callURL("reception") == nil)
    }

    @Test("a place opens in Maps, a video call and an empty place do not")
    func maps() {
        let place = "Karl Johans gate 1, Oslo"
        let url = PIMMapsButton.url(for: place)
        #expect(url?.scheme == "maps")
        #expect(URLComponents(string: url?.absoluteString ?? "")?.queryItems?.first?.value == place)
        #expect(PIMMapsButton.url(for: "https://meet.example.com/abc") == nil)
        #expect(PIMMapsButton.url(for: "  ") == nil)
    }
}
