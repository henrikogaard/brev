// MIT License — Copyright (c) 2026 Brev Contributors

import Foundation

/// Pure-string HTML markup stripping shared by snippet normalization and the
/// attachment text extractor. Never invokes a document importer, so it can be
/// applied to untrusted bytes without any chance of a remote subresource load.
public enum HTMLTextStripper {
    private static let blockElements: Set<String> = [
        "address", "article", "aside", "blockquote", "br", "div", "dl", "dt", "dd",
        "fieldset", "figcaption", "figure", "footer", "form", "h1", "h2", "h3",
        "h4", "h5", "h6", "header", "hr", "li", "main", "nav", "ol", "p", "pre",
        "section", "table", "tbody", "td", "tfoot", "th", "thead", "tr", "ul"
    ]

    /// Removes style/script content, comments, tags (respecting quoted attribute
    /// values containing `>`), and a final tag cut in half by a byte-limited read,
    /// leaving the text content behind.
    static func stripMarkup(_ text: String) -> String {
        scanAndReplaceTags(in: text, preserveBlockLineBreaks: false)
    }

    private static let hexEntityRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"&#x([0-9A-Fa-f]{1,6});"#
    )
    private static let decEntityRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"&#([0-9]{1,7});"#
    )
    private static let charsetRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"charset\s*=\s*"?([A-Za-z0-9._-]+)"#,
        options: .caseInsensitive
    )
    private static let whitespaceRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"\s+"#
    )

    /// Replaces the common named entities plus numeric character references.
    /// Also for text that isn't HTML but comes escaped, such as Gmail's snippets.
    public static func unescapingEntities(_ text: String) -> String {
        guard text.contains("&") else { return text }
        var result = text
            .replacingOccurrences(of: "&nbsp;", with: " ")
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
        if result.contains("&#") {
            result = replaceNumericEntities(in: result, regex: hexEntityRegex, radix: 16)
            result = replaceNumericEntities(in: result, regex: decEntityRegex, radix: 10)
        }
        return result
    }

    /// Converts HTML to readable plain text for `text/plain` alternatives and
    /// quote-style surfaces: style/script/comments removed, `<br>`, `<hr>` and
    /// block-level boundaries become newlines, remaining tags become spaces
    /// (respecting single- and double-quoted attributes containing `>`),
    /// entities are unescaped, per-line whitespace is collapsed, and blank
    /// runs are merged. Unlike `stripMarkup` this keeps paragraph breaks.
    public static func plainText(from html: String) -> String {
        let stripped = scanAndReplaceTags(in: html, preserveBlockLineBreaks: true)
        let text = unescapingEntities(stripped)

        let lines = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
            .map { $0.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ") }

        var collapsed: [String] = []
        for line in lines {
            if line.isEmpty {
                if collapsed.last?.isEmpty == false {
                    collapsed.append("")
                }
            } else {
                collapsed.append(line)
            }
        }
        while collapsed.last?.isEmpty == true {
            collapsed.removeLast()
        }
        return collapsed.joined(separator: "\n")
    }

    /// Linearly scans HTML tags while respecting `"..."` and `'...'` quoted
    /// attribute values so `>` inside attributes never terminates a tag early.
    private static func scanAndReplaceTags(
        in html: String,
        preserveBlockLineBreaks: Bool
    ) -> String {
        var output = ""
        output.reserveCapacity(html.count)
        var cursor = html.startIndex
        let end = html.endIndex

        while cursor < end {
            guard let lt = html[cursor ..< end].firstIndex(of: "<") else {
                output.append(contentsOf: html[cursor ..< end])
                break
            }
            if cursor < lt {
                output.append(contentsOf: html[cursor ..< lt])
            }
            let remaining = html[lt ..< end]

            // HTML comment: <!-- ... -->
            if remaining.hasPrefix("<!--") {
                let afterOpen = html.index(lt, offsetBy: 4)
                output.append(" ")
                if let closeRange = html[afterOpen ..< end].range(of: "-->") {
                    cursor = closeRange.upperBound
                } else {
                    break
                }
                continue
            }

            // Doctype / declaration / processing instruction: <!...> or <?...>
            if remaining.hasPrefix("<!") || remaining.hasPrefix("<?") {
                output.append(" ")
                if let gt = findTagClose(in: html, from: lt, limit: end) {
                    cursor = html.index(after: gt)
                } else {
                    break
                }
                continue
            }

            let afterLT = html.index(after: lt)
            guard afterLT < end else {
                output.append(" ")
                break
            }
            let nextChar = html[afterLT]
            let startsTag = nextChar == "/" || (nextChar.isASCII && nextChar.isLetter)
            guard startsTag else {
                output.append("<")
                cursor = afterLT
                continue
            }

            guard let gt = findTagClose(in: html, from: lt, limit: end) else {
                // Truncated tag at EOF (e.g. byte-limited snippet).
                output.append(" ")
                break
            }
            let nextIndex = html.index(after: gt)
            let (tagName, isClosing) = parseTagName(in: html[lt ..< nextIndex])

            if !isClosing, tagName == "style" || tagName == "script" {
                output.append(" ")
                if let closeEnd = findRawTextCloseEnd(named: tagName, in: html, from: nextIndex, limit: end) {
                    cursor = closeEnd
                } else {
                    break
                }
                continue
            }

            if preserveBlockLineBreaks, blockElements.contains(tagName) {
                output.append("\n")
            } else {
                output.append(" ")
            }
            cursor = nextIndex
        }
        return output
    }

    private static func findTagClose(
        in html: String,
        from lt: String.Index,
        limit: String.Index
    ) -> String.Index? {
        var idx = html.index(after: lt)
        var quote: Character?
        while idx < limit {
            let ch = html[idx]
            if let activeQuote = quote {
                if ch == activeQuote {
                    quote = nil
                }
            } else if ch == "\"" || ch == "'" {
                quote = ch
            } else if ch == ">" {
                return idx
            }
            idx = html.index(after: idx)
        }
        return nil
    }

    private static func parseTagName(in rawTag: Substring) -> (name: String, isClosing: Bool) {
        let inner = rawTag.dropFirst().dropLast()
        var idx = inner.startIndex
        while idx < inner.endIndex, inner[idx].isWhitespace {
            idx = inner.index(after: idx)
        }
        var isClosing = false
        if idx < inner.endIndex, inner[idx] == "/" {
            isClosing = true
            idx = inner.index(after: idx)
            while idx < inner.endIndex, inner[idx].isWhitespace {
                idx = inner.index(after: idx)
            }
        }
        let nameStart = idx
        while idx < inner.endIndex,
              let ascii = inner[idx].asciiValue,
              (ascii >= 65 && ascii <= 90)
              || (ascii >= 97 && ascii <= 122)
              || (ascii >= 48 && ascii <= 57) {
            idx = inner.index(after: idx)
        }
        return (String(inner[nameStart ..< idx]).lowercased(), isClosing)
    }

    private static func findRawTextCloseEnd(
        named name: String,
        in html: String,
        from start: String.Index,
        limit: String.Index
    ) -> String.Index? {
        let nameBytes = Array(name.utf8)
        var cursor = start
        while cursor < limit {
            guard let lt = html[cursor ..< limit].firstIndex(of: "<") else {
                return nil
            }
            var idx = html.index(after: lt)
            guard idx < limit, html[idx] == "/" else {
                cursor = idx
                continue
            }
            idx = html.index(after: idx)
            var matched = true
            for expectedByte in nameBytes {
                guard idx < limit, let ascii = html[idx].asciiValue else {
                    matched = false
                    break
                }
                let lower = (ascii >= 65 && ascii <= 90) ? ascii + 32 : ascii
                if lower != expectedByte {
                    matched = false
                    break
                }
                idx = html.index(after: idx)
            }
            guard matched else {
                cursor = html.index(after: lt)
                continue
            }
            while idx < limit, html[idx] == " " || html[idx] == "\t" || html[idx] == "\n" || html[idx] == "\r" {
                idx = html.index(after: idx)
            }
            if idx < limit, html[idx] == ">" {
                return html.index(after: idx)
            }
            cursor = idx > lt ? idx : html.index(after: lt)
        }
        return nil
    }

    /// Decodes untrusted HTML bytes (UTF-8, then the declared `<meta>` charset,
    /// then Latin-1) and returns the visible text: markup, style and script
    /// content removed, entities unescaped, whitespace collapsed.
    /// `deadline` bounds the work cooperatively between stages — a long regex
    /// pass over a multi-megabyte document cannot notice task cancellation,
    /// so the extraction timeout relies on these checks to stay honest.
    public static func visibleText(
        from data: Data,
        deadline: ContinuousClock.Instant? = nil
    ) throws -> String {
        let decoded = decodeHTML(data)
        try checkDeadline(deadline)
        let stripped = stripMarkup(decoded)
        try checkDeadline(deadline)
        let unescaped = unescapingEntities(stripped)
        try checkDeadline(deadline)
        if let whitespaceRegex {
            let collapsed = whitespaceRegex.stringByReplacingMatches(
                in: unescaped,
                range: NSRange(unescaped.startIndex..., in: unescaped),
                withTemplate: " "
            )
            return collapsed.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return unescaped.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func checkDeadline(_ deadline: ContinuousClock.Instant?) throws {
        if let deadline, ContinuousClock.now >= deadline {
            throw AttachmentTextExtractionError.timedOut
        }
    }

    private static func decodeHTML(_ data: Data) -> String {
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8
        }
        // Latin-1 decoding is lossless, so it can carry a declared charset.
        let latin1 = String(data: data, encoding: .isoLatin1) ?? String(decoding: data, as: UTF8.self)
        if let declared = declaredCharset(in: latin1),
           let decoded = String(data: data, encoding: declared) {
            return decoded
        }
        return latin1
    }

    private static func declaredCharset(in text: String) -> String.Encoding? {
        let headEnd = text.range(of: "</head>", options: .caseInsensitive)?.lowerBound
            ?? text.index(text.startIndex, offsetBy: min(text.count, 8192), limitedBy: text.endIndex)
            ?? text.endIndex
        let head = String(text[text.startIndex ..< headEnd])
        guard let regex = charsetRegex,
              let match = regex.firstMatch(in: head, range: NSRange(head.startIndex..., in: head)),
              let nameRange = Range(match.range(at: 1), in: head) else { return nil }
        switch head[nameRange].lowercased() {
        case "utf-8", "utf8": return .utf8
        case "iso-8859-1", "latin1", "latin-1": return .isoLatin1
        case "windows-1252", "cp1252": return .windowsCP1252
        case "us-ascii", "ascii": return .ascii
        case "utf-16", "utf-16le": return .utf16LittleEndian
        case "utf-16be": return .utf16BigEndian
        default: return nil
        }
    }

    private static func replaceNumericEntities(
        in text: String,
        regex: NSRegularExpression?,
        radix: Int
    ) -> String {
        guard let regex else { return text }
        var result = ""
        var cursor = text.startIndex
        for match in regex.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let range = Range(match.range, in: text),
                  let valueRange = Range(match.range(at: 1), in: text),
                  let scalarValue = UInt32(text[valueRange], radix: radix),
                  let scalar = Unicode.Scalar(scalarValue) else { continue }
            result += text[cursor ..< range.lowerBound]
            result.unicodeScalars.append(scalar)
            cursor = range.upperBound
        }
        guard cursor > text.startIndex else { return text }
        result += text[cursor...]
        return result
    }
}
