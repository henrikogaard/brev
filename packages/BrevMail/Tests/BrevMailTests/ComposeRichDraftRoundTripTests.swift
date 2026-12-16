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
import Foundation
import Testing

/// Characterizes the real serializer and strict importer as one Save/reopen
/// loop (#278): what the editor writes must reopen with the same text and
/// inline semantics, and a no-edit Save or autosave must write the saved bytes
/// back unchanged. No window or hosted editor is involved.
@MainActor
@Suite("Compose rich Draft round trip")
struct ComposeRichDraftRoundTripTests {
    struct Fixture: CustomTestStringConvertible, Sendable {
        let name: String
        /// Builds the attributed text the way the editor holds it.
        let build: @Sendable @MainActor () -> NSAttributedString
        var testDescription: String {
            name
        }
    }

    static let fixtures: [Fixture] = [
        Fixture(name: "paragraphs and blank lines") {
            Authored("One\nTwo\n\nThree").text
        },
        Fixture(name: "leading blank lines") {
            Authored("\n\nBody").text
        },
        Fixture(name: "nested bold italic underline") {
            Authored("Plain bold both under end")
                .bold("bold both")
                .italic("both under")
                .underline("under")
                .text
        },
        Fixture(name: "link inside bold and bold inside link") {
            Authored("See the guide and docs now")
                .bold("See the guide")
                .link("guide and docs", "https://example.invalid/guide")
                .italic("docs")
                .text
        },
        Fixture(name: "mailto link with underline") {
            Authored("Write to us")
                .link("us", "mailto:team@example.invalid")
                .underline("Write to us")
                .text
        },
        Fixture(name: "multiline strong") {
            Authored("First bold\nsecond bold\nplain")
                .bold("First bold\nsecond bold")
                .text
        },
        Fixture(name: "multiline emphasis") {
            Authored("Lean\nitalic\n\ntail")
                .italic("Lean\nitalic\n\ntail")
                .text
        },
        Fixture(name: "multiline underline") {
            Authored("Under\nline")
                .underline("Under\nline")
                .text
        },
        Fixture(name: "multiline link") {
            Authored("Linked\ntext here")
                .link("Linked\ntext", "https://example.invalid/a?b=1&c=2")
                .text
        },
        Fixture(name: "multiline bold italic underline link") {
            Authored("All\nof it")
                .bold("All\nof it")
                .italic("All\nof it")
                .underline("All\nof it")
                .link("All\nof it", "https://example.invalid/")
                .text
        },
        Fixture(name: "bulleted list with emphasis") {
            Authored("Intro\none\ntwo\nOutro")
                .list(.disc, lines: ["one", "two"])
                .bold("one")
                .link("two", "https://example.invalid/two")
                .text
        },
        Fixture(name: "numbered list then bulleted list") {
            Authored("one\ntwo\nthree")
                .list(.decimal, lines: ["one", "two"])
                .list(.disc, lines: ["three"])
                .text
        },
        Fixture(name: "escaped characters") {
            Authored("a < b & \"c\" > 'd'")
                .bold("< b &")
                .text
        },
        Fixture(name: "rich reply above a quote") {
            Authored("Thanks a lot\n\nOn Jan 1, Ada <ada@example.org> wrote:\n> first\n> second")
                .bold("a lot")
                .text
        },
        Fixture(name: "rich reply below a quote") {
            Authored("On Jan 1, Ada <ada@example.org> wrote:\n> first\n\n\nAnswer here")
                .italic("Answer")
                .text
        },
        Fixture(name: "spaces and tabs inside a line") {
            Authored("a  b\tc").bold("b\tc").text
        },
        Fixture(name: "bold across a blank line") {
            Authored("a\n\nb").bold("a\n\nb").text
        },
        Fixture(name: "strikethrough") {
            Authored("gone now").strike("gone").text
        },
        Fixture(name: "literal entity text") {
            Authored("&amp; &lt;tag&gt; &#39;").bold("&lt;tag&gt;").text
        },
        Fixture(name: "emoji and combining marks") {
            Authored("🌱 e\u{301} ok").bold("🌱 e\u{301}").text
        },
        Fixture(name: "link with quotes in the URL") {
            Authored("x").link("x", "https://example.invalid/?q=%22a%22&b='c'").text
        },
        Fixture(name: "bold word inside a typed quote line") {
            Authored("Top\n> first and more\n> second").bold("and").text
        },
        Fixture(name: "italic typed quote line") {
            Authored("Top\n> first").italic("> first").text
        },
        Fixture(name: "formatted run starting with >") {
            Authored("Use a>b here").bold(">b").text
        },
        Fixture(name: "private-use character in a formatted quote line") {
            Authored("Top\n> x\u{E000} y").bold("y").text
        },
        Fixture(name: "list item starting with > and a private-use character") {
            Authored("> note \u{E000}").list(.disc, lines: ["> note \u{E000}"]).text
        },
        Fixture(name: "formatted quote line with a combining mark") {
            Authored("Top\n> x\u{301}").bold("x\u{301}").text
        },
        Fixture(name: "combining mark directly after a formatted >") {
            Authored("Top\n>\u{301} x").bold("x").text
        },
        Fixture(name: "combining mark directly after an unformatted >") {
            Authored("Top\n>\u{301}x").text
        },
        Fixture(name: "blank line after a list") {
            Authored("one\n\nafter").list(.disc, lines: ["one"]).text
        },
        Fixture(name: "two blank lines after a list") {
            Authored("one\n\n\nafter").list(.decimal, lines: ["one"]).text
        },
        Fixture(name: "blank line between two lists") {
            Authored("one\n\ntwo").list(.disc, lines: ["one", "two"]).text
        },
        Fixture(name: "rich forward") {
            Authored(
                "See below\n\n---------- Forwarded message ---------\nFrom: Ada <ada@example.org>\n"
                    + "Subject: Hi\n\nOriginal body"
            )
            .underline("See below")
            .text
        }
    ]

    @Test("authored rich text reopens with the same text and inline semantics", arguments: fixtures)
    func reopensWithSameSemantics(fixture: Fixture) async throws {
        let authored = fixture.build()
        let saved = Self.savedHTML(for: authored)
        let body = try await Self.prepare(saved)
        #expect(body.attributedText.string == authored.string)
        #expect(Self.inlineSemantics(of: body.attributedText) == Self.inlineSemantics(of: authored))
        #expect(Self.listMarkers(of: body.attributedText) == Self.listMarkers(of: authored))
    }

    @Test("no-edit Save and autosave write the saved bytes back", arguments: fixtures)
    func noEditSaveIsExact(fixture: Fixture) async throws {
        let saved = Self.savedHTML(for: fixture.build())
        let body = try await Self.prepare(saved)
        // Mirror ComposeView.currentDraft(): the builder writes the editor's
        // HTML, then an unedited restored body may substitute the saved bytes.
        let editorText = body.attributedText.string
        let editorHTML = ComposeRichTextHTMLSerializer.html(from: body.attributedText)
        var draft = ComposeDraftBuilder.draft(
            id: "round-trip",
            replyingTo: nil,
            forwardingFrom: nil,
            to: [],
            cc: [],
            bcc: [],
            subject: "",
            bodyText: editorText,
            bodyHTML: editorHTML,
            bodyFormat: .richTextHTML
        )
        // Even if the unedited check misfired, the builder alone must not drift.
        #expect(draft.htmlBody == saved)
        if let preserved = body.htmlBodyForSave(
            currentBodyText: editorText,
            currentBodyHTML: editorHTML,
            editedTopHTML: draft.htmlBody
        ) {
            draft.htmlBody = preserved
        }
        #expect(draft.htmlBody == saved)
    }

    @Test("the serializer is a fixed point of reopen, so repeated saves never drift", arguments: fixtures)
    func serializerIsFixedPoint(fixture: Fixture) async throws {
        let saved = Self.savedHTML(for: fixture.build())
        let body = try await Self.prepare(saved)
        #expect(ComposeHTMLBodyPolicy.richHTML(fromEditorHTML: body.initialEditorHTML) == saved)
        let reopened = try await Self.prepare(Self.savedHTML(for: body.attributedText))
        #expect(reopened.attributedText.string == body.attributedText.string)
        #expect(reopened.initialEditorHTML == body.initialEditorHTML)
    }

    @Test("trailing blank lines and spaces are trimmed once, then reopen is stable", arguments: [
        ("Body\n", "Body"),
        ("Body\n\n", "Body"),
        ("Body\n \n\t", "Body"),
        ("a  b   ", "a  b"),
        ("\u{2022} one\n\n\n", "one")
    ])
    func trailingWhitespaceIsTrimmed(authoredText: String, reopenedText: String) async throws {
        let authored = authoredText.hasPrefix("\u{2022} ")
            ? Authored(String(authoredText.dropFirst(2))).list(.disc, lines: ["one"]).text
            : Authored(authoredText).text
        let saved = Self.savedHTML(for: authored)
        let body = try await Self.prepare(saved)
        #expect(body.attributedText.string == reopenedText)
        #expect(body.initialEditorHTML == ComposeRichTextHTMLSerializer.html(from: body.attributedText))
        #expect(ComposeHTMLBodyPolicy.richHTML(fromEditorHTML: body.initialEditorHTML) == saved)
    }

    @Test("a managed signature with trailing blank lines can still be replaced and removed after reopen")
    func signatureSurvivesTrailingTrim() async throws {
        let configured = "Sig\n\n"
        let withSignature = ComposeSignatureBodyPolicy.body(afterSelecting: configured, in: "Body", replacing: nil)
        let authored = Authored(withSignature + "\n\n").bold("Body").text
        let body = try await Self.prepare(Self.savedHTML(for: authored))
        let reopened = body.attributedText.string
        #expect(reopened == "Body\n\n-- \nSig")
        #expect(ComposeSignatureBodyPolicy.body(afterSelecting: "Other", in: reopened, replacing: configured)
            == "Body\n\n-- \nOther")
        #expect(ComposeSignatureBodyPolicy.body(removing: configured, from: reopened) == "Body")
    }

    @Test("richHTML finds quotes only from a literal > at a top-level line start", arguments: [
        ("> x", "<blockquote>x</blockquote>"),
        ("Top<br>> x", "Top<br><blockquote>x</blockquote>"),
        ("<div>a</div>> x", "<div>a</div><blockquote>x</blockquote>"),
        ("&gt; x", "&gt; x"),
        ("&#62; x", "&gt; x"),
        ("&GT; x", "&gt; x"),
        ("&amp;gt; x", "&amp;gt; x"),
        ("a&#10;b", "a<br>b"),
        ("> a&#10;b", "<blockquote>a<br>b</blockquote>"),
        ("a&#13;b", "a<br>b"),
        ("<em>a</em>> b", "<em>a</em>&gt; b"),
        ("<strong>a<br>> b</strong>", "<strong>a<br>&gt; b</strong>"),
        ("<ul><li>> x</li></ul>", "<ul><li>&gt; x</li></ul>"),
        (
            "On Jan 1, Ada <ada@example.org> wrote:\n> first",
            "On Jan 1, Ada &lt;ada@example.org&gt; wrote:<blockquote>first</blockquote>"
        ),
        ("a < b > c", "a &lt; b &gt; c")
    ])
    func richHTMLQuoteDetection(input: String, expected: String) {
        #expect(ComposeHTMLBodyPolicy.richHTML(fromEditorHTML: input) == expected)
    }

    @Test("formatted quote lines keep > as text and unformatted ones stay quotes")
    func quoteLineSerialization() {
        let formatted = Authored("Top\n> first and more").bold("and").text
        #expect(Self.savedHTML(for: formatted) == "Top<br>&gt; first <strong>and</strong> more")
        let plain = NSMutableAttributedString(string: "Top\n> first", attributes: [.font: NSFont.systemFont(ofSize: 15)])
        // An invisible attribute change splits the run without adding formatting.
        plain.addAttribute(.kern, value: 0, range: NSRange(location: 6, length: 3))
        #expect(Self.savedHTML(for: plain) == "Top<br><blockquote>first</blockquote>")
    }

    @Test("plain and empty Drafts keep their bytes on no-edit Save in both editor modes", arguments: [
        "",
        "Hello there",
        "Line one<br>Line two",
        "Thanks<br><br>On Jan 1, Ada wrote:<br><blockquote>first</blockquote>"
    ], [ComposeBodyFormat.plainText, .richTextHTML])
    func plainAndEmptyControls(html: String, format: ComposeBodyFormat) async throws {
        let body = try await ComposeDraftBodyRestoration.prepare(
            draft: Draft(id: "control", htmlBody: html),
            format: format
        )
        let editorHTML = format == .richTextHTML
            ? ComposeRichTextHTMLSerializer.html(from: body.attributedText)
            : nil
        let unedited = body.htmlBodyForSave(
            currentBodyText: body.attributedText.string,
            currentBodyHTML: editorHTML,
            editedTopHTML: ""
        )
        #expect(unedited == html)
        // An edit hands the body back to the builder instead of the saved bytes.
        let edited = body.htmlBodyForSave(
            currentBodyText: body.attributedText.string + "!",
            currentBodyHTML: editorHTML.map { $0 + "!" },
            editedTopHTML: ""
        )
        #expect(edited == nil)
    }

    // MARK: - Helpers

    /// The bytes `ComposeDraftBuilder` stores for a rich body with no signature.
    private static func savedHTML(for text: NSAttributedString) -> String {
        ComposeHTMLBodyPolicy.richHTML(fromEditorHTML: ComposeRichTextHTMLSerializer.html(from: text))
    }

    private static func prepare(_ html: String) async throws -> ComposeRestoredBody {
        try await ComposeDraftBodyRestoration.prepare(
            draft: Draft(id: "round-trip", htmlBody: html),
            format: .richTextHTML
        )
    }

    private struct Semantics: Equatable {
        var bold = false
        var italic = false
        var underline = false
        var strikethrough = false
        var link: String?
    }

    /// Per-character inline semantics, skipping line breaks, which HTML cannot style.
    private static func inlineSemantics(of text: NSAttributedString) -> [Semantics] {
        let string = text.string as NSString
        return (0 ..< text.length).compactMap { index in
            guard string.character(at: index) != 0x0A else { return nil }
            let attributes = text.attributes(at: index, effectiveRange: nil)
            var semantics = Semantics()
            semantics.bold = ComposeRichTextHTMLSerializer.isBold(attributes)
            semantics.italic = ComposeRichTextHTMLSerializer.isItalic(attributes)
            semantics.underline = ComposeRichTextHTMLSerializer.isUnderlined(attributes)
            semantics.strikethrough = ComposeRichTextHTMLSerializer.isStrikethrough(attributes)
            if let url = attributes[.link] as? URL {
                semantics.link = url.absoluteString
            } else if let link = attributes[.link] {
                semantics.link = String(describing: link)
            }
            return semantics
        }
    }

    private static func listMarkers(of text: NSAttributedString) -> [String] {
        let string = text.string as NSString
        var markers: [String] = []
        string.enumerateSubstrings(
            in: NSRange(location: 0, length: string.length),
            options: .byParagraphs
        ) { _, range, _, _ in
            guard range.length > 0 else {
                markers.append("-")
                return
            }
            let style = text.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle
            markers.append(style?.textLists.first?.markerFormat.rawValue ?? "-")
        }
        return markers
    }
}

/// Builds editor-shaped attributed text: system body font, emphasis as font
/// traits, underline as a style, links as URLs, lists as `NSTextList` paragraphs.
@MainActor
private final class Authored {
    let text: NSMutableAttributedString
    private let baseFont = NSFont.systemFont(ofSize: 15)

    init(_ string: String) {
        text = NSMutableAttributedString(string: string, attributes: [.font: baseFont])
    }

    func bold(_ substring: String) -> Authored {
        addTrait(.boldFontMask, to: substring)
    }

    func italic(_ substring: String) -> Authored {
        addTrait(.italicFontMask, to: substring)
    }

    func underline(_ substring: String) -> Authored {
        text.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: range(of: substring))
        return self
    }

    func strike(_ substring: String) -> Authored {
        text.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: range(of: substring))
        return self
    }

    func link(_ substring: String, _ url: String) -> Authored {
        text.addAttribute(.link, value: URL(string: url) as Any, range: range(of: substring))
        return self
    }

    func list(_ marker: NSTextList.MarkerFormat, lines: [String]) -> Authored {
        let style = NSMutableParagraphStyle()
        style.textLists = [NSTextList(markerFormat: marker, options: 0)]
        style.headIndent = 24
        style.firstLineHeadIndent = 8
        let string = text.string as NSString
        for line in lines {
            let found = range(of: line)
            text.addAttribute(.paragraphStyle, value: style, range: string.paragraphRange(for: found))
        }
        return self
    }

    private func addTrait(_ trait: NSFontTraitMask, to substring: String) -> Authored {
        let target = range(of: substring)
        text.enumerateAttribute(.font, in: target) { value, runRange, _ in
            let font = (value as? NSFont) ?? baseFont
            text.addAttribute(.font, value: NSFontManager.shared.convert(font, toHaveTrait: trait), range: runRange)
        }
        return self
    }

    private func range(of substring: String) -> NSRange {
        let found = (text.string as NSString).range(of: substring)
        precondition(found.location != NSNotFound, "fixture text missing \(substring)")
        return found
    }
}
#endif
