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
import Foundation
import Testing

/// The bounded repair contract (#278): a signature or text change replaces
/// only the differing span, leaving every untouched attributed run, link and
/// inline-image identity exactly as it was.
@MainActor
@Suite("Compose editor text replacement")
struct ComposeEditorTextReplacementTests {
    @Test("a signature change keeps every untouched run, link and CID identity", arguments: [
        ("Sign 🌱", "Sign 🌿"),
        ("Sign e\u{301}", "Sign \u{E9}"),
        ("Sign", ""),
        ("", "Sign 🌱")
    ])
    func signatureChangeKeepsRuns(oldSignature: String, newSignature: String) throws {
        let storage = Self.richBody()
        let bodyLength = storage.length
        let body = try #require(storage.copy() as? NSAttributedString)
        storage.append(NSAttributedString(string: oldSignature, attributes: [.font: NSFont.systemFont(ofSize: 15)]))
        let incoming = body.string + newSignature

        updateAttributedEditorText(incoming, storage: storage)

        // Literal UTF-16 equality: Swift `==` would treat e + U+0301 and U+00E9 as equal.
        #expect((storage.string as NSString).isEqual(to: incoming))
        let untouched = storage.attributedSubstring(from: NSRange(location: 0, length: bodyLength))
        #expect(untouched.isEqual(to: body))
        #expect(ComposeRichTextHTMLSerializer.html(from: untouched) == ComposeRichTextHTMLSerializer.html(from: body))
        let imageLocation = (body.string as NSString).range(of: "\u{FFFC}").location
        let attachment = body.attribute(.attachment, at: imageLocation, effectiveRange: nil) as AnyObject?
        #expect(storage.attribute(.attachment, at: imageLocation, effectiveRange: nil) as AnyObject? === attachment)
        #expect(storage.attribute(ComposeInlineImageAttribute.contentID, at: imageLocation, effectiveRange: nil)
            as? String == "photo@brev.inline")
    }

    @Test("an edit in the middle replaces only that span")
    func middleEditKeepsPrefixAndSuffix() throws {
        let storage = Self.richBody()
        let original = try #require(storage.copy() as? NSAttributedString)
        let incoming = original.string.replacingOccurrences(of: "Hello", with: "Hi")

        updateAttributedEditorText(incoming, storage: storage)

        #expect((storage.string as NSString).isEqual(to: incoming))
        let suffixLength = original.length - 5
        let suffix = storage.attributedSubstring(from: NSRange(location: storage.length - suffixLength, length: suffixLength))
        #expect(suffix.isEqual(to: original.attributedSubstring(from: NSRange(location: 5, length: suffixLength))))
    }

    @Test("text typed or inserted right after a picture is saved as text, not as a second picture", arguments: [false, true])
    func textAfterPictureIsKept(typed: Bool) throws {
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 200))
        let storage = try #require(textView.textStorage)
        let body = Self.richBody()
        let picture = (body.string as NSString).range(of: "\u{FFFC}")
        storage.setAttributedString(body.attributedSubstring(from: NSRange(location: 0, length: NSMaxRange(picture))))
        let html = ComposeRichTextHTMLSerializer.html(from: storage)
        #expect(html.hasSuffix("<img src=\"cid:photo@brev.inline\">"))

        if typed {
            textView.setSelectedRange(NSRange(location: storage.length, length: 0))
            textView.insertText(" Typed\nafter", replacementRange: NSRange(location: NSNotFound, length: 0))
        } else {
            updateAttributedEditorText(storage.string + " Typed\nafter", storage: storage)
        }

        #expect(ComposeRichTextHTMLSerializer.html(from: storage) == html + " Typed<br>after")
    }

    @Test("code typed right after a picture in a code block is saved as code")
    func codeAfterPictureIsKept() {
        let code: [NSAttributedString.Key: Any] = [ComposeRichTextAttribute.codeBlockID: "code"]
        let tagged = code.merging([ComposeInlineImageAttribute.contentID: "photo@brev.inline"]) { $1 }
        let storage = NSMutableAttributedString(string: "let x = 1", attributes: code)
        let picture = NSMutableAttributedString(attachment: NSTextAttachment())
        picture.addAttributes(tagged, range: NSRange(location: 0, length: picture.length))
        storage.append(picture)
        storage.append(NSAttributedString(string: "let y = 2", attributes: tagged))

        #expect(ComposeRichTextHTMLSerializer.html(from: storage) ==
            "<pre><code>let x = 1</code></pre><img src=\"cid:photo@brev.inline\"><pre><code>let y = 2</code></pre>")
    }

    /// "Hello bold link [image]\n\n-- \n" with a bold run, a link and a tagged inline image.
    private static func richBody() -> NSMutableAttributedString {
        let font = NSFont.systemFont(ofSize: 15)
        let result = NSMutableAttributedString(string: "Hello ", attributes: [.font: font])
        result.append(NSAttributedString(string: "bold", attributes: [
            .font: NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask)
        ]))
        result.append(NSAttributedString(string: " "))
        result.append(NSAttributedString(string: "link", attributes: [
            .font: font,
            .link: URL(string: "https://example.invalid/") as Any
        ]))
        let attachment = NSTextAttachment()
        attachment.image = NSImage(size: NSSize(width: 1, height: 1))
        let image = NSMutableAttributedString(attachment: attachment)
        image.addAttribute(
            ComposeInlineImageAttribute.contentID,
            value: "photo@brev.inline",
            range: NSRange(location: 0, length: image.length)
        )
        result.append(image)
        result.append(NSAttributedString(string: "\n\n-- \n", attributes: [.font: font]))
        return result
    }
}
#endif
