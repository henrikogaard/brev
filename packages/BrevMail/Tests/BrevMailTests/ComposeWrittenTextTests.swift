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
import Testing

@Suite("The part of a message a person wrote")
struct ComposeWrittenTextTests {
    private static let marker = "On Tue, Sep 4, 2026 at 14:20 Maya Okafor <maya@example.com> wrote:"
    private static let quote = marker + "\n> Can you make Tuesday?\n> Maya"
    private static let signature = "Alex Chen\nNorthwind"
    private static let signatureBlock = "\n\n-- \nAlex Chen\nNorthwind"

    private static let below = ComposeQuoteProtection(marker: marker, edge: .bottom)
    private static let above = ComposeQuoteProtection(marker: marker, edge: .top)

    @Test("a new message without a signature is all written text")
    func plainMessage() {
        let written = ComposeWrittenText(body: "Hi Maya,\n\nTuesday works.", quoteProtection: nil, managedSignatureBody: nil)
        #expect(written.text == "Hi Maya,\n\nTuesday works.")
        #expect(written.replacingText(with: "Yes.") == "Yes.")
    }

    @Test("the signature and the quote below a reply stay as they are")
    func quoteBelow() {
        let rest = Self.signatureBlock + "\n\n" + Self.quote
        let written = ComposeWrittenText(
            body: "Tuesday works." + rest,
            quoteProtection: Self.below,
            managedSignatureBody: Self.signature
        )
        #expect(written.text == "Tuesday works.")
        #expect(written.before.isEmpty)
        #expect(written.after == rest)
        #expect(written.replacingText(with: "Yes, Tuesday it is.\n") == "Yes, Tuesday it is." + rest)
    }

    @Test("an untouched reply gets its first text above the signature and the quote")
    func untouchedReply() {
        let rest = Self.signatureBlock + "\n\n" + Self.quote
        let written = ComposeWrittenText(
            body: rest,
            quoteProtection: Self.below,
            managedSignatureBody: Self.signature
        )
        #expect(written.text.isEmpty)
        #expect(written.replacingText(with: "Yes.") == "Yes." + rest)

        let withoutSignature = ComposeWrittenText(
            body: "\n\n" + Self.quote,
            quoteProtection: Self.below,
            managedSignatureBody: nil
        )
        #expect(withoutSignature.replacingText(with: "Yes.") == "Yes.\n\n" + Self.quote)
    }

    @Test("a reply under the quote stays under it and above the signature")
    func quoteAbove() {
        let written = ComposeWrittenText(
            body: Self.quote + "\n\nTuesday works." + Self.signatureBlock,
            quoteProtection: Self.above,
            managedSignatureBody: Self.signature
        )
        #expect(written.text == "Tuesday works.")
        #expect(written.replacingText(with: "Yes.") == Self.quote + "\n\nYes." + Self.signatureBlock)

        let untouched = ComposeWrittenText(
            body: Self.quote + "\n\n" + Self.signatureBlock,
            quoteProtection: Self.above,
            managedSignatureBody: Self.signature
        )
        #expect(untouched.text.isEmpty)
        #expect(untouched.replacingText(with: "Yes.") == Self.quote + "\n\nYes." + Self.signatureBlock)
    }

    @Test("text that ran into the quote is parted from it again")
    func missingBlankLine() {
        let written = ComposeWrittenText(
            body: "Tuesday works." + Self.quote,
            quoteProtection: Self.below,
            managedSignatureBody: nil
        )
        #expect(written.text == "Tuesday works.")
        #expect(written.replacingText(with: "Yes.") == "Yes.\n\n" + Self.quote)
    }

    @Test("a signature or a quote alone counts as nothing written", arguments: [
        ("", nil, false), ("\n \n", nil, false), ("Hi", nil, true),
        ("\n\n" + quote, below, false),
        (signatureBlock + "\n\n" + quote, below, false),
        ("Hi" + signatureBlock + "\n\n" + quote, below, true),
        (signatureBlock, nil, false),
        (signatureBlock + "\n\nHi", nil, true),
        (quote + "\n\n" + signatureBlock, above, false),
        (quote + "\n\nHi" + signatureBlock, above, true),
    ] as [(String, ComposeQuoteProtection?, Bool)])
    func blank(body: String, protection: ComposeQuoteProtection?, isWritten: Bool) {
        #expect(ComposeWrittenText.isBlank(
            body: body,
            quoteProtection: protection,
            managedSignatureBody: Self.signature
        ) == !isWritten)
    }
}
