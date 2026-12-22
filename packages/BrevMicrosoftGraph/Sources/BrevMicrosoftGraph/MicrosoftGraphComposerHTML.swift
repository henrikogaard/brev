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
import Foundation

/// A server draft's HTML, written again in the subset that Brev's composer opens.
///
/// The composer refuses a draft with any other tag or attribute (`ComposeRichHTMLAttributedBuilder` in BrevMail).
/// Exchange wraps every body in a document and Outlook adds styles and layout, so the source is read as lines of
/// formatted text and all markup in the result is written here. That works for any source, also a broken one.
///
/// It keeps all text, links to web and mail addresses, bold, italic, underline, strikethrough, code, headings,
/// lists, quotes, simple tables and inline images. Fonts, colors, the grid of other tables and images on the web
/// are lost.
struct MicrosoftGraphComposerHTML {
    /// The result, which is empty for a draft without text.
    let html: String
    /// The draft's files. One is an inline image only when the result shows it, and an ordinary attachment otherwise.
    let files: [MicrosoftGraphStagedAttachment]

    init(_ source: String, files: [MicrosoftGraphStagedAttachment] = []) {
        let images = Dictionary(
            files.filter { file in
                file.isInline && file.contentID != nil && (1 ... Self.maximumImageBytes).contains(file.data.count)
                    && Self.imageTypes.contains(file.mimeType.lowercased())
            }.map { (Self.contentID($0.contentID ?? ""), $0.id) },
            uniquingKeysWith: { first, _ in first }
        )
        var reader = Reader(images: Set(images.keys))
        reader.read(Array(source.utf8))
        html = Self.html(of: reader.lines)
        let shownIDs = Set(reader.shownImages.compactMap { images[$0] })
        self.files = files.map { file in
            var file = file
            file.isInline = shownIDs.contains(file.id)
            if !file.isInline { file.contentID = nil }
            return file
        }
    }

    /// Whether the composer can open the result. It allows twice this much HTML, which leaves room for the text it
    /// writes itself and for the user's own.
    var isWithinLimits: Bool {
        html.utf8.count <= 512 * 1024 && files.reduce(0) { $0 + $1.data.count } <= 25 * 1024 * 1024
    }

    private static let maximumImageBytes = 10 * 1024 * 1024
    private static let imageTypes: Set<String> = ["image/png", "image/jpeg", "image/gif", "image/webp"]

    /// A Content-ID in the form used to compare it.
    fileprivate static func contentID(_ raw: String) -> String {
        (raw.removingPercentEncoding ?? raw)
            .trimmingCharacters(in: CharacterSet(charactersIn: "<>").union(.whitespacesAndNewlines)).lowercased()
    }

    // MARK: Lines

    fileprivate struct Style: Equatable {
        var isBold = false
        var isItalic = false
        var isUnderlined = false
        var isStruck = false
        var isCode = false
        var link: String?
    }

    /// Text or an image in one style, as HTML.
    private struct Run {
        var html: String
        var style = Style()
        var isImage = false
    }

    private enum Kind: Equatable {
        case text, code
        case heading(Int)
        case item(isOrdered: Bool)
        /// A finished table.
        case table(String)
    }

    private struct Cell: Hashable {
        let row: Int
        let column: Int
    }

    private struct Line {
        var kind: Kind
        var runs: [Run]
        var quoteDepth = 0
        /// Where the line belongs while its table is being read.
        var cell: Cell?

        var isBlank: Bool {
            !isTable && runs.allSatisfy {
                !$0.isImage && $0.html.replacingOccurrences(of: "&nbsp;", with: " ").allSatisfy(\.isWhitespace)
            }
        }

        var isTable: Bool { if case .table = kind { true } else { false } }
        /// Whether a quote or a code block, which hold only text, can show the line.
        var isPlain: Bool { !isTable && runs.allSatisfy { !$0.isImage && $0.style.link == nil } }
        var isUnformatted: Bool { !isTable && runs.allSatisfy { !$0.isImage && $0.style == Style() } }
        var text: String { runs.map(\.html).joined() }

        var formatted: String {
            var parts: [Run] = []
            for run in runs {
                if let last = parts.last, !last.isImage, !run.isImage, last.style == run.style {
                    parts[parts.count - 1].html += run.html
                } else {
                    parts.append(run)
                }
            }
            return parts.map { run in
                var html = run.html
                if run.isImage { return html }
                if run.style.isCode { html = "<code>\(html)</code>" }
                if let link = run.style.link { html = "<a href=\"\(link)\">\(html)</a>" }
                if run.style.isStruck { html = "<s>\(html)</s>" }
                if run.style.isUnderlined { html = "<u>\(html)</u>" }
                if run.style.isItalic { html = "<em>\(html)</em>" }
                if run.style.isBold { html = "<strong>\(html)</strong>" }
                return html
            }.joined()
        }
    }

    private static func html(of allLines: [Line]) -> String {
        var rest = allLines[...]
        // The composer does not keep blank lines at the end.
        while rest.last?.isBlank == true {
            rest.removeLast()
        }
        /// Takes the lines that belong in one element with the first one.
        func take(while belongs: (Line) -> Bool) -> ArraySlice<Line> {
            let group = rest.prefix(while: belongs)
            rest = rest.dropFirst(group.count)
            return group
        }
        var html = ""
        while let line = rest.first {
            // Blank lines at the end of a quote or a code block would disappear, so they stay outside.
            if line.quoteDepth > 0, line.isUnformatted, !line.isBlank {
                let group = take { $0.quoteDepth > 0 && $0.isUnformatted }
                rest = allLines[(group.lastIndex { !$0.isBlank } ?? group.startIndex) + 1 ..< rest.endIndex]
                html += "<blockquote>" + allLines[group.startIndex ..< rest.startIndex].map {
                    String(repeating: "&gt; ", count: $0.quoteDepth - 1) + ($0.isBlank ? "" : $0.text)
                }.joined(separator: "<br>") + "</blockquote>"
                continue
            }
            if line.quoteDepth == 0, line.kind == .code, line.isPlain, !line.isBlank {
                let group = take { $0.quoteDepth == 0 && $0.kind == .code && $0.isPlain }
                rest = allLines[(group.lastIndex { !$0.isBlank } ?? group.startIndex) + 1 ..< rest.endIndex]
                html += "<pre><code>" + allLines[group.startIndex ..< rest.startIndex].map(\.text)
                    .joined(separator: "\n") + "</code></pre>"
                continue
            }
            if line.quoteDepth == 0, case .item(let isOrdered) = line.kind {
                let tag = isOrdered ? "ol" : "ul"
                html += "<\(tag)>" + take { $0.quoteDepth == 0 && $0.kind == line.kind }
                    .map { "<li>\($0.formatted)</li>" }.joined() + "</\(tag)>"
                continue
            }
            rest = rest.dropFirst()
            switch line.kind {
            case .table(let table): html += table
            // The composer does not read an empty first line before a heading, a list, a table or code.
            case _ where line.isBlank: html += html.isEmpty ? "<p>&nbsp;</p>" : "<p><br></p>"
            case _ where line.quoteDepth > 0:
                // A quote in the composer is text after a ">".
                html += "<p>" + String(repeating: "&gt; ", count: line.quoteDepth) + line.formatted + "</p>"
            // Nor a heading that starts with an image.
            case .heading(let level) where line.runs.first?.isImage == false: html += "<h\(level)>\(line.formatted)</h\(level)>"
            default: html += "<p>\(line.formatted)</p>"
            }
        }
        return html
    }

    // MARK: Reading

    private struct Reader {
        /// An open element and what it gives its content.
        private struct Element {
            var name = ""
            var style = Style()
            var kind = Kind.text
            var quoteDepth = 0
            /// The kind of the outermost list.
            var isOrdered: Bool?
        }

        private struct Table {
            /// The first of its lines.
            let start: Int
            /// The cells of each row, and whether they are headings.
            var rows: [[Bool]] = []
            /// Whether the composer can show it as a table.
            var isGrid: Bool
            var cell: Cell?
        }

        private static let blocks: Set<String> = [
            "address", "article", "aside", "blockquote", "body", "caption", "center", "dd", "div", "dl", "dt",
            "fieldset", "figcaption", "figure", "footer", "form", "h1", "h2", "h3", "h4", "h5", "h6", "head", "header",
            "hr", "html", "li", "main", "nav", "ol", "p", "pre", "section", "table", "tbody", "td", "tfoot", "th",
            "thead", "tr", "ul"
        ]
        private static let voids: Set<String> = [
            "area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr"
        ]
        private static let hidden: Set<String> = ["script", "style", "title", "xml"]

        private(set) var lines: [Line] = []
        private(set) var shownImages: Set<String> = []
        private let images: Set<String>
        private var open: [Element] = []
        private var runs: [Run] = []
        /// Whether a space here would be collapsed into the one before it.
        private var endsWithSpace = true
        /// Whether the next line is the first one of its list item.
        private var startsItem = false
        /// Whether a line break here is only how the source of `<pre>` is laid out.
        private var startsCode = false
        private var table: Table?
        private var tableDepth = 0

        init(images: Set<String>) { self.images = images }

        private var current: Element { open.last ?? Element() }

        mutating func read(_ bytes: [UInt8]) {
            var position = 0
            var textStart = 0
            while let start = bytes[position...].firstIndex(of: UInt8(ascii: "<")) {
                position = start + 1
                guard position < bytes.count else { break }
                let next = bytes[position]
                let isDeclaration = next == UInt8(ascii: "!") || next == UInt8(ascii: "?")
                guard isDeclaration || next == UInt8(ascii: "/") || Self.isLetter(next),
                      var end = Self.tagEnd(in: bytes, from: start, hasAttributes: !isDeclaration) else { continue }
                add(String(decoding: bytes[textStart ..< start], as: UTF8.self))
                if bytes[start...].starts(with: Array("<!--".utf8)) {
                    end = Self.end(of: Array("-->".utf8), in: bytes, from: start + 4) ?? start + 3
                } else if !isDeclaration {
                    let tag = Tag(String(decoding: bytes[start ... end], as: UTF8.self))
                    if tag.isClosing {
                        close(tag.name)
                    } else {
                        if Self.hidden.contains(tag.name),
                           let contentEnd = Self.end(of: Array("</\(tag.name)".utf8), in: bytes, from: end + 1) {
                            end = Self.tagEnd(in: bytes, from: contentEnd, hasAttributes: false) ?? contentEnd
                        } else {
                            open(tag)
                        }
                    }
                }
                position = end + 1
                textStart = position
            }
            add(String(decoding: bytes[textStart...], as: UTF8.self))
            endLine()
            finishTable()
        }

        private static func isLetter(_ byte: UInt8) -> Bool {
            (UInt8(ascii: "a") ... UInt8(ascii: "z")).contains(byte | 0x20)
        }

        /// The position of the `>` that ends a tag. One inside a quoted value does not count.
        private static func tagEnd(in bytes: [UInt8], from start: Int, hasAttributes: Bool) -> Int? {
            var quote: UInt8?
            var firstEnd: Int?
            var startsValue = false
            for position in start ..< bytes.count {
                let byte = bytes[position]
                if byte == UInt8(ascii: ">") {
                    if quote == nil { return position }
                    firstEnd = firstEnd ?? position
                } else if byte == quote {
                    quote = nil
                } else if startsValue, quote == nil, byte == UInt8(ascii: "\"") || byte == UInt8(ascii: "'") {
                    quote = byte
                }
                if byte > 0x20 { startsValue = hasAttributes && byte == UInt8(ascii: "=") }
            }
            return firstEnd
        }

        /// The position of the last byte of the next `text`, in any case.
        private static func end(of text: [UInt8], in bytes: [UInt8], from start: Int) -> Int? {
            guard start + text.count <= bytes.count else { return nil }
            for position in start ... bytes.count - text.count where bytes[position] == text[0] {
                if zip(text, bytes[position...]).allSatisfy({ $0 == $1 || (isLetter($1) && $0 == $1 | 0x20) }) {
                    return position + text.count - 1
                }
            }
            return nil
        }

        private mutating func open(_ tag: Tag) {
            let name = tag.name
            if Self.blocks.contains(name) {
                endLine()
                closeImplied(by: name)
            }
            switch name {
            case "br": endLine(isBreak: true)
            case "img": addImage(tag)
            default: break
            }
            // A name such as "o:p" belongs to Office, which also writes it without an end tag.
            guard !Self.voids.contains(name), !(name.contains(":") && tag.isSelfClosing) else { return }
            var element = current
            element.name = name
            element.style.apply(tag)
            switch name {
            case "h1", "h2", "h3", "h4", "h5", "h6": element.kind = .heading(min(Int(name.dropFirst()) ?? 3, 3))
            case "pre":
                element.kind = .code
                startsCode = true
            case "blockquote": element.quoteDepth += 1
            case "ul", "ol": element.isOrdered = element.isOrdered ?? (name == "ol")
            case "li":
                element.kind = .item(isOrdered: element.isOrdered ?? false)
                startsItem = true
            case "table":
                tableDepth += 1
                if tableDepth == 1 {
                    table = Table(start: lines.count, isGrid: element.quoteDepth == 0 && element.kind == .text)
                } else {
                    table?.isGrid = false
                }
            case "tr" where tableDepth == 1: table?.rows.append([])
            case "td", "th":
                element.kind = .text
                if tableDepth == 1 { openCell(tag) }
            default: break
            }
            open.append(element)
        }

        /// Closes what the start of a new block ends by itself.
        private mutating func closeImplied(by name: String) {
            if let index = open.lastIndex(where: { Self.blocks.contains($0.name) }), open[index].name == "p" {
                open.removeSubrange(index...)
            }
            var ended: Set<String> = [name]
            var limits: Set<String> = ["table"]
            switch name {
            case "li": limits = ["ul", "ol", "table"]
            case "td", "th": ended = ["td", "th"]
            case "tr": break
            default: return
            }
            if let index = open.lastIndex(where: { ended.contains($0.name) || limits.contains($0.name) }),
               ended.contains(open[index].name) {
                open.removeSubrange(index...)
            }
        }

        private mutating func close(_ name: String) {
            if Self.blocks.contains(name) { endLine() }
            switch name {
            case "p" where !open.contains { $0.name == "p" }: return
            case "td", "th", "tr":
                if tableDepth == 1 { table?.cell = nil }
            case "table" where tableDepth > 0:
                tableDepth -= 1
                if tableDepth == 0 { finishTable() }
            default: break
            }
            // An end tag inside a cell closes nothing outside it.
            let isTablePart = ["td", "th", "tr", "tbody", "thead", "tfoot", "table"].contains(name)
            if let index = open.lastIndex(where: { $0.name == name || (!isTablePart && ["td", "th"].contains($0.name)) }),
               open[index].name == name {
                open.removeSubrange(index...)
            }
        }

        // MARK: Text

        /// Adds text from the source. References to characters stay as they are, except where they stand for a space
        /// or for a character that would be read as markup.
        private mutating func add(_ source: String) {
            guard !source.isEmpty else { return }
            let scalars = Array(source.unicodeScalars)
            var html = ""
            var position = 0
            while position < scalars.count {
                var scalar = scalars[position]
                position += 1
                if scalar == "&", position < scalars.count, scalars[position] == "#",
                   let end = scalars[position...].prefix(10).firstIndex(of: ";") {
                    let digits = String(String.UnicodeScalarView(scalars[(position + 1) ..< end]))
                    let isHex = digits.lowercased().hasPrefix("x")
                    if let code = isHex ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits),
                       let named = Unicode.Scalar(code) {
                        scalar = named
                        position = end + 1
                    }
                }
                defer { if scalar != "\r" { startsCode = false } }
                switch scalar {
                case "\n" where current.kind == .code:
                    append(html)
                    html = ""
                    if !startsCode { endLine(isBreak: true) }
                    continue
                case "\t" where current.kind == .code:
                    html += "\t"
                case " ", "\t", "\n", "\r", "\u{B}", "\u{C}", "\u{85}", "\u{2028}", "\u{2029}":
                    if current.kind == .code {
                        if scalar == " " { html += " " }
                    } else if !endsWithSpace {
                        html += " "
                        endsWithSpace = true
                    }
                    continue
                case "\u{A0}": html += "&nbsp;"
                case "<", ">", "\"", "'": html += Self.escaped(String(scalar))
                case "&":
                    let name = scalars[position...]
                        .prefix { $0.isASCII && $0.properties.isAlphabetic || ("0" ... "9").contains($0) }
                    let isReference = !name.isEmpty && name.endIndex < scalars.count && scalars[name.endIndex] == ";"
                    html += isReference && scalars[position - 1] == "&" ? "&" : "&amp;"
                case "\0", "\u{FFFC}": continue
                default: html.unicodeScalars.append(scalar)
                }
                endsWithSpace = false
            }
            append(html)
        }

        private mutating func append(_ html: String) {
            guard !html.isEmpty else { return }
            var style = current.style
            if current.kind == .code { style.isCode = false }
            runs.append(Run(html: html, style: style))
        }

        private mutating func addImage(_ tag: Tag) {
            let alt = tag.text("alt")?.split(whereSeparator: \.isWhitespace).joined(separator: " ") ?? ""
            let source = tag.text("src") ?? ""
            let id = source.lowercased().hasPrefix("cid:") ? String(source.dropFirst(4)) : ""
            // Only plain characters, so every reader of the result sees the same ID.
            if images.contains(MicrosoftGraphComposerHTML.contentID(id)),
               id.unicodeScalars.allSatisfy({ $0.isASCII && $0.value > 0x20 && !"<>&\"'".unicodeScalars.contains($0) }) {
                shownImages.insert(MicrosoftGraphComposerHTML.contentID(id))
                let label = alt.isEmpty ? "" : " alt=\"\(Self.escaped(alt))\""
                runs.append(Run(html: "<img src=\"cid:\(id)\"\(label)>", isImage: true))
                endsWithSpace = false
            } else if !alt.isEmpty {
                // The text stands in for an image that the composer cannot show, with a link to it when it is on the web.
                var style = current.style
                style.link = style.link ?? Style.webLink(source)
                runs.append(Run(html: Self.escaped(alt), style: style))
                endsWithSpace = false
            }
        }

        static func escaped(_ text: String) -> String {
            text.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
                .replacingOccurrences(of: "\"", with: "&quot;")
                .replacingOccurrences(of: "'", with: "&#39;")
        }

        /// Ends the current line, if it has anything. `isBreak` also ends an empty one, which gives a blank line.
        private mutating func endLine(isBreak: Bool = false) {
            var runs = runs
            self.runs = []
            endsWithSpace = true
            if current.kind != .code {
                while let last = runs.last, !last.isImage, last.html.hasSuffix(" ") {
                    runs[runs.count - 1].html.removeLast()
                    if runs[runs.count - 1].html.isEmpty { runs.removeLast() }
                }
            }
            guard !runs.isEmpty || isBreak else { return }
            var line = Line(kind: current.kind, runs: runs, quoteDepth: current.quoteDepth, cell: table?.cell)
            if case .item = line.kind {
                if !startsItem, let last = lines.last, last.kind == line.kind {
                    // The composer has no line breaks inside a list item.
                    if !runs.isEmpty { lines[lines.count - 1].runs += [Run(html: " ")] + runs }
                    return
                }
                guard !line.isBlank else { return }
                startsItem = false
            } else if line.isBlank {
                line.runs = []
            }
            lines.append(line)
        }

        // MARK: Tables

        private mutating func openCell(_ tag: Tag) {
            guard var table else { return }
            if table.rows.isEmpty { table.rows.append([]) }
            let row = table.rows.count - 1
            let isHeading = tag.name == "th" || open.contains { $0.name == "thead" }
            table.cell = Cell(row: row, column: table.rows[row].count)
            let width = min(max(Int(tag.text("colspan") ?? "") ?? 1, 1), 100)
            table.rows[row] += Array(repeating: isHeading, count: width)
            if (Int(tag.text("rowspan") ?? "") ?? 1) > 1 { table.isGrid = false }
            self.table = table
        }

        /// Turns the lines of a table into one element, or leaves them as lines.
        private mutating func finishTable() {
            guard let table else { return }
            self.table = nil
            tableDepth = 0
            let content = Array(lines[table.start...])
            let columns = table.rows.map(\.count).max() ?? 0
            let cells = Dictionary(grouping: content.filter { $0.cell != nil && !$0.isTable }, by: \.cell)
            guard table.isGrid, columns > 1, !cells.isEmpty else { return }
            lines.removeSubrange(table.start...)
            lines += content.filter { $0.cell == nil }
            var html = "<table>"
            for (row, headings) in table.rows.enumerated() where !headings.isEmpty {
                html += "<tr>"
                for column in 0 ..< columns {
                    var cellLines = cells[Cell(row: row, column: column)] ?? []
                    while cellLines.last?.isBlank == true {
                        cellLines.removeLast()
                    }
                    let tag = column < headings.count && headings[column] ? "th" : "td"
                    html += "<\(tag)>" + cellLines.map(\.formatted).joined(separator: "<br>") + "</\(tag)>"
                }
                html += "</tr>"
            }
            lines.append(Line(kind: .table(html + "</table>"), runs: []))
        }
    }
}

// MARK: Tags

/// One start or end tag.
private struct Tag {
    let name: String
    let isClosing: Bool
    let isSelfClosing: Bool
    private var attributes: [String: String] = [:]

    init(_ source: String) {
        var rest = source.dropFirst().dropLast()
        isClosing = rest.first == "/"
        isSelfClosing = rest.last == "/"
        if isClosing { rest = rest.dropFirst() }
        let end = rest.firstIndex { $0.isWhitespace || $0 == "/" } ?? rest.endIndex
        name = rest[..<end].lowercased()
        rest = rest[end...]
        while let start = rest.firstIndex(where: { !$0.isWhitespace && $0 != "/" }) {
            rest = rest[start...]
            // A name has at least one character, so a stray "=" cannot stop the loop.
            let nameEnd = rest.dropFirst().firstIndex { $0.isWhitespace || $0 == "=" || $0 == "/" } ?? rest.endIndex
            let attribute = rest[..<nameEnd].lowercased()
            rest = rest[nameEnd...].drop(while: \.isWhitespace)
            guard rest.first == "=" else { continue }
            rest = rest.dropFirst().drop(while: \.isWhitespace)
            var value = rest.prefix { !$0.isWhitespace }
            if let quote = rest.first, quote == "\"" || quote == "'" {
                value = rest.dropFirst().prefix { $0 != quote }
                rest = rest.dropFirst(value.count + 2)
            } else {
                rest = rest.dropFirst(value.count)
            }
            attributes[attribute] = attributes[attribute] ?? String(value)
        }
    }

    /// The value of an attribute, with character references replaced.
    func text(_ attribute: String) -> String? {
        attributes[attribute].map(HTMLTextStripper.plainText)
    }
}

private extension MicrosoftGraphComposerHTML.Style {
    /// Adds what a tag says about its content, by name and in its `style` attribute.
    mutating func apply(_ tag: Tag) {
        switch tag.name {
        case "b", "strong": isBold = true
        case "i", "em": isItalic = true
        case "u", "ins": isUnderlined = true
        case "s", "del", "strike": isStruck = true
        case "code", "tt", "kbd", "samp": isCode = true
        case "a": link = Self.webLink(tag.text("href") ?? "") ?? link
        default: break
        }
        for declaration in tag.text("style")?.lowercased().split(separator: ";") ?? [] {
            let parts = declaration.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard parts.count == 2 else { continue }
            switch parts[0] {
            case "font-weight": isBold = parts[1].hasPrefix("bold") || (Int(parts[1].prefix(3)) ?? 0) >= 600
            case "font-style": isItalic = parts[1].hasPrefix("italic") || parts[1].hasPrefix("oblique")
            case "text-decoration", "text-decoration-line":
                isUnderlined = isUnderlined || parts[1].contains("underline")
                isStruck = isStruck || parts[1].contains("line-through")
            default: break
            }
        }
    }

    /// The link in the form an attribute needs, or `nil` when the composer does not allow it.
    static func webLink(_ address: String) -> String? {
        guard let link = URL(string: address)?.absoluteString,
              ["http://", "https://", "mailto:"].contains(where: { link.lowercased().hasPrefix($0) }) else { return nil }
        return link.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}
