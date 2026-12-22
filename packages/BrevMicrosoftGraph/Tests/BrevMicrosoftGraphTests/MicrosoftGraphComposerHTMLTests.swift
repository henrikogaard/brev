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
        ("<ol><li>One<li><p>Two</p><p>more</p><ul><li>Nested</ul></ol>", "<ol><li>One</li><li>Two more</li><li>Nested</li></ol>"),
        ("<pre>\r\n if a {\n  b\n }\n</pre>", "<pre><code> if a {\n  b\n }</code></pre>"),
        ("Hi<blockquote>Old<blockquote>Older</blockquote><a href=\"https://b.no\">b</a></blockquote>",
         "<p>Hi</p><blockquote>Old<br>&gt; Older</blockquote><p>&gt; <a href=\"https://b.no\">b</a></p>"),
        ("<!-- a > b --><style>p > a {}</style><title>no</title><script>if (a < b) {}</script>Text", "<p>Text</p>"),
        ("", ""), ("<html><body> \r\n </body></html>", "")
    ])
    func rewrites(source: String, expected: String) {
        #expect(MicrosoftGraphComposerHTML(source).html == expected)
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
        <p><img src="cid:Shown@1" alt="A &quot;b&quot;">Drawing<a href="https://example.org/a.png">Web</a></p>
        """)
        #expect(result.files.filter(\.isInline).map(\.id) == ["shown"])
        #expect(result.files.compactMap(\.contentID) == ["<shown@1>"])
        #expect(result.files.count == 5)
    }
}
