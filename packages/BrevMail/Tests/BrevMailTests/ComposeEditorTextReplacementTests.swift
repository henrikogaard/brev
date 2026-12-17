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
