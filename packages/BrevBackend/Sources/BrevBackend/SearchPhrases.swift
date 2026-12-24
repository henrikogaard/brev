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

/// Reads quoted phrases in search text. Keyboards may type “ ” or « » instead of straight quotation marks.
enum SearchPhrases {
    /// The words and quoted phrases in `text`, without the quotation marks around phrases. A mark starts a phrase only
    /// at the start of a word. While the closing mark is missing, the words after it count one by one.
    static func terms(in text: String) -> [String] {
        parse(text).map(\.text)
    }

    /// The text to look for in a cached message: a phrase without its marks if `text` is one phrase, otherwise `text`.
    static func textToMatch(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = parse(trimmed)
        guard parts.count == 1, parts[0].isPhrase else { return trimmed }
        return parts[0].text
    }

    private static let closingMarks: [Character: Set<Character>] = [
        "\"": ["\""], "“": ["”"], "”": ["”"], "„": ["“", "”"], "«": ["»"]
    ]

    private static func parse(_ text: String) -> [(text: String, isPhrase: Bool)] {
        var terms: [(text: String, isPhrase: Bool)] = []
        var rest = text[...]
        while let start = rest.firstIndex(where: { !$0.isWhitespace }) {
            rest = rest[start...]
            if let closing = closingMarks[rest[start]] {
                rest = rest.dropFirst()
                if let end = rest.firstIndex(where: closing.contains) {
                    let phrase = rest[..<end].trimmingCharacters(in: .whitespacesAndNewlines)
                    if !phrase.isEmpty { terms.append((phrase, true)) }
                    rest = rest[rest.index(after: end)...]
                }
                continue
            }
            let end = rest.firstIndex(where: \.isWhitespace) ?? rest.endIndex
            terms.append((String(rest[..<end]), false))
            rest = rest[end...]
        }
        return terms
    }
}
