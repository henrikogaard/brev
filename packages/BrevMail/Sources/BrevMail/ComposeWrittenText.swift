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

import Foundation

/// A message body split into what the person wrote and what stands around it:
/// the signature Brev added and the quoted message.
///
/// AI Writer reads and replaces only the written part, so a suggestion never
/// rewrites or removes the signature or somebody else's words.
struct ComposeWrittenText: Equatable, Sendable {
    /// What stands above the written text: a quote above the reply.
    let before: String
    /// The written text, without blank lines at either end.
    let text: String
    /// What stands below the written text: the signature, and a quote under the reply.
    let after: String

    /// Splits a body.
    /// - Parameters:
    ///   - quoteProtection: Where the quoted message is, if there is one.
    ///   - managedSignatureBody: The signature Brev put in the body, if any.
    init(body: String, quoteProtection: ComposeQuoteProtection?, managedSignatureBody: String?) {
        let storage = body as NSString
        var zoneStart = 0
        var zoneEnd = storage.length
        var quoteIsAbove = false
        if let quoteProtection,
           let quote = ComposeQuoteEditGuard.protectedRange(in: storage, protection: quoteProtection) {
            switch quoteProtection.edge {
            case .bottom:
                zoneEnd = quote.location
            case .top:
                zoneStart = NSMaxRange(quote)
                quoteIsAbove = true
            }
        }

        let zone = storage.substring(with: NSRange(location: zoneStart, length: zoneEnd - zoneStart))
        var written = Self.withoutBlankEnd(zone[...])
        var signatureStart: Int?
        if let block = ComposeSignatureBodyPolicy.signatureBlock(for: managedSignatureBody), written.hasSuffix(block) {
            let rest = written.dropLast(block.count)
            signatureStart = zoneStart + rest.utf16.count
            written = Self.withoutBlankEnd(rest)
        }
        let own = written.drop(while: \.isWhitespace)
        let textStart: Int
        if !own.isEmpty {
            textStart = zoneStart + written.utf16.count - own.utf16.count
        } else if quoteIsAbove {
            // The blank lines under the quote stay between it and the new text.
            textStart = signatureStart ?? zoneEnd
        } else {
            textStart = zoneStart
        }
        text = String(own)
        before = storage.substring(to: textStart)
        after = storage.substring(from: textStart + own.utf16.count)
    }

    /// The whole body with other words in place of the written text.
    func replacingText(with newText: String) -> String {
        let blankLine = "\n\n"
        let gapAbove = before.isEmpty || before.last?.isNewline == true ? "" : blankLine
        let gapBelow = after.isEmpty || after.first?.isNewline == true ? "" : blankLine
        return before + gapAbove + newText.trimmingCharacters(in: .whitespacesAndNewlines) + gapBelow + after
    }

    /// Whether the person has written nothing yet. With the quote below the
    /// reply this only looks at the start of the body, so menus can ask while
    /// the person types.
    static func isBlank(
        body: String,
        quoteProtection: ComposeQuoteProtection?,
        managedSignatureBody: String?
    ) -> Bool {
        if quoteProtection?.edge == .top {
            return ComposeWrittenText(
                body: body,
                quoteProtection: quoteProtection,
                managedSignatureBody: managedSignatureBody
            ).text.isEmpty
        }
        var rest = body.drop(while: \.isWhitespace)
        if let block = ComposeSignatureBodyPolicy.signatureBlock(for: managedSignatureBody)?
            .drop(while: \.isWhitespace), rest.hasPrefix(block) {
            rest = rest.dropFirst(block.count).drop(while: \.isWhitespace)
        }
        return rest.isEmpty || quoteProtection.map { rest.hasPrefix($0.marker) } == true
    }

    private static func withoutBlankEnd(_ text: Substring) -> Substring {
        var text = text
        while text.last?.isWhitespace == true {
            text.removeLast()
        }
        return text
    }
}
