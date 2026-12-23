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
@testable import BrevMicrosoftGraph
import Foundation
import Testing

/// `MicrosoftGraphDraftOpeningTests` in BrevMail opens such results, and random ones, in the composer itself.
@Suite("Server HTML for the composer")
struct MicrosoftGraphComposerHTMLTests {
    @Test("keeps text, links and formatting in the composer's own markup", arguments: [
        (
            "a &amp; b &lt;c&gt; &#8364; &eacute; \"d\" &#38;lt; e & f",
            "<p>a &amp; b &lt;c&gt; € &eacute; &quot;d&quot; &amp;lt; e &amp; f</p>"
        ),
        ("<DIV>One<div>Two</DIV>Three</div>", "<p>One</p><p>Two</p><p>Three</p>"),
        ("<p>One<p>Two<br><br>Three", "<p>One</p><p>Two</p><p><br></p><p>Three</p>"),
        ("<p>One</p><p>&nbsp;</p><p>Two</p><p>&nbsp;</p><br>", "<p>One</p><p><br></p><p>Two</p>"),
        ("<span style=\"color:red; FONT-WEIGHT: 700\">a</span><i>b<b style=font-weight:normal>c</b></i>",
         "<p><strong>a</strong><em>bc</em></p>"),
        ("<a href='HTTPS://example.org/a?b=1&c=\"2\"'>web</a> <a href=\"mailto:a@b.no\">mail</a> <a href=\"file:///x\">file</a>",
         "<p><a href=\"HTTPS://example.org/a?b=1&amp;c=%222%22\">web</a> <a href=\"mailto:a@b.no\">mail</a> file</p>"),
        ("<h1>A</h1><h5>B</h5>", "<h1>A</h1><h3>B</h3>"),
        ("<ol><li>One<li><p>Two</p><p>more</p><ul><li>Nested</ul></ol>",
         "<ol><li>One</li><li>Two more</li></ol><ul><li>Nested</li></ul>"),
        ("<pre>\r\n if a {\n  b\n }\n</pre>", "<pre><code> if a {\n  b\n }</code></pre>"),
        ("Hi<blockquote>Old<blockquote>Older</blockquote><a href=\"https://b.no\">b</a></blockquote>",
         "<p>Hi</p><blockquote>Old<br>&gt; Older</blockquote><p>&gt; <a href=\"https://b.no\">b</a></p>"),
        ("<!-- a > b --><style>p > a {}</style><title>no</title><script>if (a < b) {}</script>Text", "<p>Text</p>"),
        ("", ""), ("<html><body> \r\n </body></html>", "")
    ])
    func rewrites(source: String, expected: String) {
        #expect(MicrosoftGraphComposerHTML(source).html == expected)
    }

    @Test("writes the numbers that a list in the composer would not have as text", arguments: [
        ("<ol start=\"1\"><li>Open<li>Log in</ol><p>Screenshot</p><ol start=\"3\"><li>Choose <b>Export</b></ol>",
         "<ol><li>Open</li><li>Log in</li></ol><p>Screenshot</p><p>3. Choose <strong>Export</strong></p>"),
        ("<ol reversed><li>A<li>B<ul><li>x</ul></ol>", "<p>2. A</p><p>1. B</p><ul><li>x</li></ul>"),
        ("<ol reversed start=9><li>A<li>B</ol>", "<p>9. A</p><p>8. B</p>"),
        ("<ol><li>A<li value=\"7\">B<li>C</ol>", "<p>1. A</p><p>7. B</p><p>8. C</p>"),
        ("<ol start=0><li>A<li>B</ol>", "<p>0. A</p><p>1. B</p>"),
        // The composer would join these into one list and count on.
        ("<ol><li>A</ol><ol><li>B</ol>", "<p>1. A</p><p>1. B</p>"),
        ("<ol><li>One<ol type=a><li>Sub<li>Sub</ol><li>Two</ol>", "<p>1. One</p><p>a. Sub</p><p>b. Sub</p><p>2. Two</p>"),
        ("<ol><li>One<ul><li>Point</ul>more<li>Two</ol>",
         "<ol><li>One</li></ol><ul><li>Point</li></ul><p>more</p><p>2. Two</p>"),
        ("<ul><li>Point<ol><li>One<li>Two</ol></ul>", "<ul><li>Point</li></ul><ol><li>One</li><li>Two</li></ol>"),
        ("<ol start=28 style=\"list-style-type: lower-alpha\"><li>A</ol><ol type=I start=1994><li>B<li type=1>C</ol>",
         "<p>ab. A</p><p>MCMXCIV. B</p><p>1995. C</p>"),
        ("<ol><li><ol start=2><li>Both</ol></ol>", "<p>1. 2. Both</p>"),
        ("<ol start=2><li><h2>Title</h2>Text</ol>", "<h2>2. Title</h2><p>Text</p>"),
        ("<ol start=9223372036854775807 type=i><li>A<li>B</ol>", "<p>9223372036854775807. A</p><p>-9223372036854775808. B</p>"),
        ("<blockquote><ol><li>A<li>B</ol><ol start=5><li><a href=\"https://b.no\">C</a></ol></blockquote>",
         "<blockquote>1. A<br>2. B</blockquote><p>&gt; 5. <a href=\"https://b.no\">C</a></p>"),
        ("<table><tr><td><ol><li>A<li><i>B</i></ol></td><td><ol start=3><li>C</ol></td></tr></table>",
         "<table><tr><td>1. A<br>2. <em>B</em></td><td>3. C</td></tr></table>")
    ])
    func keepsListNumbers(source: String, expected: String) {
        #expect(MicrosoftGraphComposerHTML(source).html == expected)
    }

    @Test("raised and lowered text stays apart from the text beside it", arguments: [
        ("10<sup>6</sup> rows of 5 m<SUP>2</SUP>, CO<sub>2</sub>", "10⁶ rows of 5 m², CO₂"),
        ("x<sup>n+1</sup> - x<sub>i</sub> = 10<sup>&#8722;3</sup>", "xⁿ⁺¹ - xᵢ = 10⁻³"),
        ("the 1<sup>st</sup>, x<sup>Q</sup> and y<sub>1,&eacute;</sub>", "the 1ˢᵗ, x^(Q) and y_(1,&eacute;)"),
        ("Brev<sup>&reg;</sup> Mail<sup>™</sup><sup></sup>", "Brev&reg; Mail™"),
        ("m<span style=\"font-size:8pt;vertical-align:super\">2<span style='vertical-align:baseline'>9</span></span>", "m²9"),
        ("a<span style='vertical-align: sub'><b>2</b></span>", "a<strong>₂</strong>")
    ])
    func keepsRaisedText(source: String, expected: String) {
        #expect(MicrosoftGraphComposerHTML(source).html == "<p>\(expected)</p>")
    }

    @Test("a picture that the composer cannot show leaves its alt text or a stand-in, with its link", arguments: [
        ("Sign: <a href=\"https://sign.no/abc\"><img src=\"https://sign.no/button.png\"></a> Bye",
         "Sign: <a href=\"https://sign.no/abc\">[Image]</a> Bye"),
        ("<img src=\"https://b.no/a.png\" alt=\" \">", "<a href=\"https://b.no/a.png\">[Image]</a>"),
        ("<img src=\"data:image/png;base64,aW1hZ2U=\">", "[Image]"),
        ("<img src=\"cid:gone\"><img src=\"data:image/png;base64,aW1hZ2U=\" alt=Logo>", "[Image]Logo"),
        // One pixel is used to track readers or to make space, and shows nothing.
        ("Hi<img width=1 height=1 src=\"https://b.no/t.gif\"><img style=\"height:1px\" src=\"https://b.no/t.gif\"><img>", "Hi")
    ])
    func standsInForPictures(source: String, expected: String) {
        #expect(MicrosoftGraphComposerHTML(source).html == "<p>\(expected)</p>")
    }

    @Test("a simple table stays a table, and any other becomes lines", arguments: [
        ("<table><thead><tr><td>A</td><td colspan=2>B</td></tr></thead><tr><td>1<br>2</td></tr></table>",
         "<table><tr><th>A</th><th>B</th><th></th></tr><tr><td>1<br>2</td><td></td><td></td></tr></table>"),
        ("<table><tr><td>Only</td></tr><tr><td>one column</td></tr></table>", "<p>Only</p><p>one column</p>"),
        ("<table><tr><td rowspan=2>A</td><td>B</td></tr><tr><td>C</td></tr></table>", "<p>A</p><p>B</p><p>C</p>"),
        ("<table><tr><td>A</td><td><table><tr><td>B</td><td>C</td></tr></table></td></tr></table>", "<p>A</p><p>B</p><p>C</p>")
    ])
    func rewritesTables(source: String, expected: String) {
        #expect(MicrosoftGraphComposerHTML(source).html == expected)
    }

    @Test("only an image that the text shows and the composer reads is an inline image")
    func sortsFiles() {
        func file(_ id: String, _ type: String = "image/png", contentID: String?,
                  isInline: Bool = true) -> MicrosoftGraphStagedAttachment {
            MicrosoftGraphStagedAttachment(
                id: id, draftID: "draft", filename: id, mimeType: type, data: Data("data".utf8), isInline: isInline,
                contentID: contentID
            )
        }
        let result = MicrosoftGraphComposerHTML(
            """
            <img src="cid:Shown@1" alt="A &quot;b&quot;"><img src="cid:drawing" alt="Drawing"><img src="cid:gone">\
            <img src="https://example.org/a.png" alt="Web">
            """,
            files: [
                file("shown", contentID: "<shown@1>"), file("copy", contentID: "shown@1"), file("hidden", contentID: "hidden"),
                file("drawing", "image/svg+xml", contentID: "drawing"), file("terms", contentID: "terms", isInline: false)
            ]
        )
        #expect(result.html == """
        <p><img src="cid:Shown@1" alt="A &quot;b&quot;">Drawing[Image]<a href="https://example.org/a.png">Web</a></p>
        """)
        #expect(result.files.filter(\.isInline).map(\.id) == ["shown"])
        #expect(result.files.compactMap(\.contentID) == ["<shown@1>"])
        #expect(result.files.count == 5)
    }
}
