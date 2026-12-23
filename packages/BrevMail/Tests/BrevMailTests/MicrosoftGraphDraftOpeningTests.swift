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
@testable import BrevMail
@testable import BrevMicrosoftGraph
import Foundation
import Testing

/// Opens Microsoft 365 drafts that another app wrote, from the Graph answer to the composer's own check.
@Suite("Microsoft 365 drafts in the composer")
@MainActor
struct MicrosoftGraphDraftOpeningTests {
    /// Answers like Microsoft Graph for one mailbox with one draft.
    private struct Server: MicrosoftGraphHTTPTransport, MicrosoftGraphAccessTokenProvider {
        var html: String
        var attachments: [MicrosoftGraphAttachment] = []

        func accessToken(forceRefresh _: Bool) async throws -> String { "token" }

        func send(_ request: MicrosoftGraphHTTPRequest) async throws -> MicrosoftGraphHTTPResponse {
            let message: [String: Any] = [
                "id": "DRAFT", "parentFolderId": "DRAFTS", "subject": "Offer", "isDraft": true, "changeKey": "2",
                "hasAttachments": attachments.contains { $0.isInline != true },
                "body": ["contentType": "html", "content": html]
            ]
            var body: Any?
            switch request.url.path.replacingOccurrences(of: "/v1.0/me", with: "") {
            case "": body = ["id": "me", "mail": "me@example.org"]
            case "/mailFolders/delta": body = ["value": [["id": "DRAFTS", "displayName": "Drafts"]]]
            case "/mailFolders/drafts": body = ["id": "DRAFTS"]
            case "/messages/DRAFT/attachments":
                body = try ["value": JSONSerialization.jsonObject(with: JSONEncoder().encode(attachments))]
            case "/messages/DRAFT": body = message
            case "/mailFolders/DRAFTS/messages/delta": body = ["value": [message]]
            default: break
            }
            return try MicrosoftGraphHTTPResponse(
                statusCode: body == nil ? 404 : 200, body: JSONSerialization.data(withJSONObject: body ?? [:]),
                finalURL: request.url
            )
        }
    }

    private static let row = MessageHeader(
        id: "DRAFT", threadID: "DRAFT", folderID: "DRAFTS", from: Correspondent(email: "me@example.org"),
        subject: "Offer", snippet: "", date: Date(timeIntervalSince1970: 0), hasAttachments: true
    )

    /// What a click on the draft in Drafts does.
    private static func open(_ server: Server) async throws -> (draft: Draft, body: ComposeRestoredBody) {
        let account = BrevAccount(
            id: "microsoftGraph:me@example.org", displayName: "Me", emailAddress: "me@example.org",
            backendIdentifier: BrevAccount.microsoftGraphBackendIdentifier, backendDisplayName: "Microsoft 365"
        )
        let backend = try MicrosoftGraphBackend(
            account: account, client: MicrosoftGraphClient(transport: server, tokenProvider: server),
            store: SQLiteMicrosoftGraphAccountStore(inMemory: true)
        )
        try await backend.connect()
        for folder in try await backend.folders() {
            try await backend.refresh(folder: folder)
        }
        let restored = try await ComposeDraftRestoration.resolve(header: row, backend: backend, sourceID: nil)
        #expect(!restored.isServerSourced)
        // The composer window reads the draft once more.
        _ = try await ComposeDraftRestoration.resolveExisting(draft: restored.draft, backend: backend, sourceID: nil)
        return try await (
            restored.draft,
            ComposeDraftBodyRestoration.prepare(
                draft: restored.draft, attachments: restored.attachments, format: .richTextHTML
            )
        )
    }

    /// The document that Outlook for Windows writes, shortened.
    private static let outlook = #"""
    <html xmlns:v="urn:schemas-microsoft-com:vml" xmlns:o="urn:schemas-microsoft-com:office:office"
     xmlns="http://www.w3.org/TR/REC-html40"><head>
    <meta http-equiv="Content-Type" content="text/html; charset=utf-8">
    <meta name="Generator" content="Microsoft Word 15 (filtered medium)">
    <!--[if !mso]><style>v\:* {behavior:url(#default#VML);}</style><![endif]-->
    <title>Hidden title</title>
    <style><!--
    /* Font Definitions */
    p.MsoNormal, li.MsoNormal {margin:0cm; font-size:11.0pt; font-family:"Calibri",sans-serif;}
    a:link > span {color:#0563C1;}
    --></style><!--[if gte mso 9]><xml><o:shapedefaults v:ext="edit" spidmax="1026" /></xml><![endif]--></head>
    <body lang="EN-US" link="#0563C1" vlink="#954F72" style="word-wrap:break-word"><div class="WordSection1">
    <p class="MsoNormal">Dear Bob,<o:p></o:p></p>
    <p class="MsoNormal"><o:p>&nbsp;</o:p></p>
    <p class="MsoNormal"><b><span style="font-size:14.0pt;color:#C00000">Bold offer</span></b> for <i>Tom &amp; Jerry</i>, see
    <a href="https://example.org/?a=1&amp;b=2"><span lang="NO-BOK">our page</span></a> &#8211; or
    <span style="mso-fareast-language:EN-US;text-decoration:underline">call</span>.</p>
    <ul style="margin-top:0cm" type="disc"><li class="MsoListParagraph" style="margin-left:0cm">First point<o:p></o:p></li>
    <li class="MsoListParagraph">Second point<br>goes on<ul><li>Nested point</li></ul></li></ul>
    <!--[if !supportLists]--><p class="MsoListParagraph"><span style="mso-list:Ignore">1.<span>&nbsp;&nbsp; </span></span>Typed list</p><!--[endif]-->
    <table class="MsoTableGrid" border="1" cellspacing="0" style="border-collapse:collapse;border:none"><tbody>
    <tr style="height:15.0pt"><td width="301" valign="top" style="border:solid windowtext 1.0pt"><p class="MsoNormal"><b>Item</b><o:p></o:p></p></td>
    <td colspan="2"><p class="MsoNormal">Price<o:p></o:p></p></td></tr>
    <tr><td><p class="MsoNormal">Boat<o:p></o:p></p></td><td><p class="MsoNormal">100<o:p></o:p></p></td><td>NOK</td></tr>
    </tbody></table>
    <p class="MsoNormal"><img width="96" height="32" style="width:1.0in" id="Picture_x0020_1" src="cid:image001.png@01DB5A2C.7F3E1B60" alt="A logo&#10;&#10;Description automatically generated"></p>
    <p class="MsoNormal"><img src="https://example.org/banner.png" alt="Our banner"><img src="cid:missing@example.org"></p>
    <div style="border:none;border-top:solid #E1E1E1 1.0pt;padding:3.0pt 0cm 0cm 0cm"><p class="MsoNormal"><b>From:</b> Bob &lt;bob@example.org&gt;<br>
    <b>Subject:</b> The boat</p></div>
    <blockquote style="border-left:solid #CCCCCC 1.0pt"><div>Is it <a href="javascript:alert(1)">still</a> for sale?<br><br>Bob</div><blockquote>Yes</blockquote></blockquote>
    </div></body></html>
    """#

    @Test("a draft written in Outlook opens with its text, formatting, table and image")
    func opensOutlookDraft() async throws {
        let opened = try await Self.open(Server(html: Self.outlook, attachments: [
            MicrosoftGraphAttachment(
                id: "A1", name: "image001.png", contentType: "image/png", isInline: true,
                contentId: "image001.png@01DB5A2C.7F3E1B60", contentBytes: "aW1hZ2U="
            ),
            // Outlook also marks files as inline that the text does not show.
            MicrosoftGraphAttachment(
                id: "A2", name: "terms.pdf", contentType: "application/pdf", isInline: true,
                contentId: "terms", contentBytes: "cGRm"
            )
        ]))
        #expect(opened.draft.htmlBody == """
        <p>Dear Bob,</p><p><br></p><p><strong>Bold offer</strong> for <em>Tom &amp; Jerry</em>, see \
        <a href="https://example.org/?a=1&amp;b=2">our page</a> – or <u>call</u>.</p>\
        <ul><li>First point</li><li>Second point goes on</li><li>Nested point</li></ul>\
        <p>1.&nbsp;&nbsp; Typed list</p>\
        <table><tr><td><strong>Item</strong></td><td>Price</td><td></td></tr>\
        <tr><td>Boat</td><td>100</td><td>NOK</td></tr></table>\
        <p><img src="cid:image001.png@01DB5A2C.7F3E1B60" alt="A logo Description automatically generated"></p>\
        <p><a href="https://example.org/banner.png">Our banner</a>[Image]</p>\
        <p><strong>From:</strong> Bob &lt;bob@example.org&gt;</p><p><strong>Subject:</strong> The boat</p>\
        <blockquote>Is it still for sale?<br><br>Bob<br>&gt; Yes</blockquote>
        """)
        #expect(opened.body.preservedQuotedHTML == nil)
        #expect(!opened.body.attributedText.string.contains("Hidden"))
        #expect(opened.draft.attachmentIDs.count == 2)
    }

    @Test("list numbers, raised digits and pictures that the composer has no form for are in its text")
    func opensStepsAndPictures() async throws {
        let opened = try await Self.open(Server(html: """
        <ol start="1"><li>Open</li><li>Log in</li></ol><p><img src="cid:shot"></p><ol start="3"><li>Choose Export</li></ol>\
        <ol start="4"><li>Repeat step 3 for 10<sup>6</sup> rows</li></ol>\
        <a href="https://sign.example.org/abc"><img src="https://sign.example.org/button.png"></a>
        """, attachments: [
            MicrosoftGraphAttachment(
                id: "A1", name: "shot.svg", contentType: "image/svg+xml", isInline: true, contentId: "shot",
                contentBytes: "c3Zn"
            )
        ]))
        let text = opened.body.attributedText
        #expect(text.string == "Open\nLog in\n[Image]\n3. Choose Export\n4. Repeat step 3 for 10⁶ rows\n[Image]")
        #expect(ComposeListMarkers.items(in: text).map(\.marker) == ["1.", "2."])
        #expect(text.attribute(.link, at: text.length - 1, effectiveRange: nil).map { "\($0)" } == "https://sign.example.org/abc")
        // Without an edit the composer saves the text it got, so the backend sees nothing to write.
        #expect(opened.body.htmlBodyForSave(
            currentBodyText: text.string, currentBodyHTML: opened.body.initialEditorHTML, editedTopHTML: ""
        ) == opened.draft.htmlBody)
    }

    @Test("a draft that Brev wrote opens the same way after Exchange has wrapped it in a document", arguments: [
        "<p>Dear <strong>Bob</strong></p><p><br></p><p>Bye</p>", "Dear Bob<br>Hello", "<h2>Plan</h2><ol><li>One</li></ol>",
        "<pre><code>if a &lt; b {\n    go()\n}</code></pre><p>Hi</p>", "<p>Hi</p><blockquote>Old mail<br>&gt; Older</blockquote>",
        ""
    ])
    func opensWrappedDraft(html: String) async throws {
        let wrapped = """
        <html><head>\r\n<meta http-equiv="Content-Type" content="text/html; charset=utf-8"></head><body>\r\n\(
            html
        )\r\n</body></html>\r\n
        """
        // The row still says that the draft has a file, which another app has removed.
        let opened = try await Self.open(Server(html: wrapped))
        let expected = try await ComposeDraftBodyRestoration.prepare(
            draft: Draft(id: "brev", htmlBody: html), format: .richTextHTML
        )
        #expect(opened.body.attributedText.string.trimmingCharacters(in: .newlines) == expected.attributedText.string
            .trimmingCharacters(in: .newlines))
        #expect(opened.body.initialEditorHTML == expected.initialEditorHTML || html.hasPrefix("Dear"))
    }

    // MARK: Any HTML

    private struct Generator: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var value = state
            value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
            value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
            return value ^ (value >> 31)
        }
    }

    /// Random HTML and the words a reader sees in it.
    private struct Page {
        var random: Generator
        var html = ""
        var words: [String] = []

        private static let elements = [
            "p", "p", "div", "div style=\"font-weight:bold\"", "span style='font-style: italic; color:red'", "b", "STRONG",
            "i", "em", "u", "s", "strike", "code", "pre", "h1", "h2", "h5", "ul", "ol", "li", "li", "blockquote", "table",
            "tbody", "tr", "tr", "td", "td colspan=2", "td rowspan=\"2\"", "th", "center", "o:p", "body", "dl", "section", "sup",
            "sub", "ol start=3", "ol reversed type=a", "li value=\"7\"",
            "font face=\"A > B\"", "a name=top", "a href=\"https://example.org/?a=1&amp;b=%20x\"",
            "a href=mailto:bob@example.org", "a href='javascript:x'", "a href=\" HTTPS://exa mple.org/ø?q=[x]&y={z}#'a' \"",
            "a href=\"https://\"",
            "a href=\"http://[::1\"", "a href=\"mailto:\"", "a href=\"https://example.org/&#10;x\"", "a href=\"\""
        ]
        private static let pieces = [
            " ", " ", "\r\n", "\n", "\t", "&nbsp;", "&#160;", "&#8232;", "\u{2028}", "<br>", "<br/>", "<BR >", "<hr>",
            "<!-- no > no -->", "<![endif]-->", "<!--[if mso]><p>no</p><![endif]-->", "<style>no { a > b }</style>",
            "<script>no</script>", "<img src=\"cid:logo\">", "<img src=cid:logo alt=\"\">", "<img src='cid:gone'>",
            "<img src=\"https://example.org/a.png?b=1&c\">", "<img src=\"data:image/png;base64,aQ==\">",
            "<o:p></o:p>", "<o:p/>", "</p>", "</div>", "</b>", "</td>", "</table>", "</li>", "</blockquote>", "< ", "& ",
            "<>", "</>", "<3", "\u{0}", "\u{FFFC}"
        ]
        private static let texts = [
            "word", "blåbær", "1.", "-", "*", "#", "&gt;", "&lt;b&gt;", "&amp;amp;", "&#38;lt;", "&quot;", "&eacute;", "&copy;",
            "👩‍👩‍👧", "e\u{301}", "[x](y)", "\"q\"", "'", "`c`", "http://example.org", "•", "–", "&#x1F600;", "עברית"
        ]

        mutating func add(depth: Int) {
            for _ in 0 ..< Int.random(in: 1 ... 5, using: &random) {
                switch Int.random(in: 0 ..< 10, using: &random) {
                case 0 ..< 4 where depth > 0:
                    let element = Self.elements.randomElement(using: &random) ?? "p"
                    html += "<\(element)>"
                    add(depth: depth - 1)
                    // An end tag can be missing.
                    if Int.random(in: 0 ..< 8, using: &random) > 0 { html += "</\(element.prefix { $0 != " " })>" }
                case 0 ..< 6: html += Self.pieces.randomElement(using: &random) ?? ""
                default:
                    words.append("w\(words.count)_")
                    html += "\(words.last ?? "")\(Self.texts.randomElement(using: &random) ?? "")\(Bool.random(using: &random) ? " " : "")"
                }
            }
        }
    }

    @Test("any HTML opens in the composer with all its words", arguments: 0 ..< 6)
    func opensAnyHTML(block: Int) async throws {
        for seed in (block * 100) ..< (block * 100 + 100) {
            var page = Page(random: Generator(state: UInt64(seed)))
            page.add(depth: 5)
            let logo = MicrosoftGraphStagedAttachment(
                id: "logo", draftID: "draft", filename: "logo.png", mimeType: "image/png", data: Data("logo".utf8),
                isInline: true, contentID: "logo"
            )
            let result = MicrosoftGraphComposerHTML(page.html, files: [logo])
            let draft = Draft(id: "draft", htmlBody: result.html, attachmentIDs: ["logo"])
            let files = result.files.map {
                MIMEMessageAttachment(
                    id: $0.id, filename: $0.filename, mimeType: $0.mimeType, data: $0.data, isInline: $0.isInline,
                    contentID: $0.contentID
                )
            }
            #expect(
                ComposeDraftRestoration.validationError(draft: draft, attachments: files) == nil,
                "seed \(seed): \(page.html.debugDescription)"
            )
            guard let body = try? await ComposeDraftBodyRestoration.prepare(
                draft: draft, attachments: files, format: .richTextHTML
            ) else {
                Issue.record("seed \(seed) is refused\n\(page.html.debugDescription)\n->\n\(result.html)")
                continue
            }
            let found = body.attributedText.string.matches(of: #/w[0-9]+_/#).map { String($0.output) }
            #expect(found.sorted() == page.words.sorted(), "seed \(seed)\n\(page.html.debugDescription)\n->\n\(result.html)")
        }
    }
}
