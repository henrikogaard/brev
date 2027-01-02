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

/// Rebuilds a message's HTML without anything that can load a resource.
///
/// The system's HTML importer loads what it finds and cannot be told not to. Looking for remote addresses misses
/// the ones that are written to stay hidden, for example with CSS escapes, so this keeps only what is known to be
/// harmless: text, tags without an address, links, and pictures that are part of the message. Every tag in the
/// result is written here, which leaves no markup that another parser could read differently.
enum MessageHTMLResourceRemover {
    static func removingResources(from html: String) -> String {
        var scanner = Scanner(source: Array(html.utf8))
        return scanner.run()
    }

    /// Left out together with their content, which is not text for the reader.
    private static let droppedContent: Set<String> = [
        "script", "iframe", "noembed", "noframes", "object", "applet", "svg", "math", "template", "video", "audio",
        "canvas", "xmp", "textarea", "title", "select",
    ]
    private static let droppedTags: Set<String> = [
        "link", "base", "meta", "frame", "frameset", "embed", "source", "track", "image", "input", "plaintext", "param",
    ]
    private static let keptAttributes: Set<String> = [
        "align", "alt", "bgcolor", "border", "cellpadding", "cellspacing", "class", "color", "colspan", "dir", "face",
        "height", "id", "lang", "rowspan", "size", "start", "title", "type", "valign", "value", "width",
    ]

    /// Styles that can name a resource, directly or hidden behind an escape.
    static func isHarmless(style: String) -> Bool {
        let style = style.lowercased()
        return !["\\", "url", "@import", "image", "src", "<"].contains(where: style.contains)
    }

    private struct Scanner {
        let source: [UInt8]
        private var index = 0
        private var output: [UInt8] = []
        /// Elements without another end tag, so a message full of them is not searched again and again.
        private var unclosed: Set<String> = []

        init(source: [UInt8]) {
            self.source = source
            output.reserveCapacity(source.count)
        }

        mutating func run() -> String {
            while index < source.count {
                guard source[index] == UInt8(ascii: "<") else {
                    output.append(source[index])
                    index += 1
                    continue
                }
                let next = index + 1 < source.count ? source[index + 1] : 0
                if Self.isLetter(next) {
                    index += 1
                    openTag()
                } else if next == UInt8(ascii: "/"), index + 2 < source.count, Self.isLetter(source[index + 2]) {
                    index += 2
                    closeTag()
                } else if next == UInt8(ascii: "!") || next == UInt8(ascii: "?") || next == UInt8(ascii: "/") {
                    skipDeclaration()
                } else {
                    output += Array("&lt;".utf8)
                    index += 1
                }
            }
            return String(decoding: output, as: UTF8.self)
        }

        // MARK: Tags

        private mutating func openTag() {
            let name = tagName()
            let attributes = attributes()
            guard !MessageHTMLResourceRemover.droppedTags.contains(name) else { return }
            if name == "style" {
                let content = rawContent(of: name) ?? ""
                if isHarmless(style: content) { output += Array("<style>\(content)</style>".utf8) }
                return
            }
            if MessageHTMLResourceRemover.droppedContent.contains(name) {
                _ = rawContent(of: name)
                return
            }
            output += Array("<\(name)".utf8)
            for (attribute, value) in attributes where Self.keeps(attribute, value, in: name) {
                output += Array(" \(attribute)=\"\(value.replacingOccurrences(of: "\"", with: "&quot;"))\"".utf8)
            }
            output.append(UInt8(ascii: ">"))
        }

        private mutating func closeTag() {
            let name = tagName()
            _ = attributes()
            guard !MessageHTMLResourceRemover.droppedTags.contains(name),
                  !MessageHTMLResourceRemover.droppedContent.contains(name), name != "style" else { return }
            output += Array("</\(name)>".utf8)
        }

        private static func keeps(_ attribute: String, _ value: String, in tag: String) -> Bool {
            switch attribute {
            case "href":
                return tag == "a"
            case "src":
                return tag == "img" && value.lowercased().hasPrefix("data:image/")
            case "style":
                // Character references could hide any of the words that are looked for.
                return !value.replacingOccurrences(of: "&quot;", with: "").contains("&") && isHarmless(style: value)
            default:
                return MessageHTMLResourceRemover.keptAttributes.contains(attribute)
            }
        }

        private mutating func tagName() -> String {
            let start = index
            while index < source.count, !Self.isSpace(source[index]),
                  source[index] != UInt8(ascii: "/"), source[index] != UInt8(ascii: ">") {
                index += 1
            }
            let name = String(decoding: source[start ..< index], as: UTF8.self).lowercased()
            // A name with other characters is no element that can format anything.
            return name.utf8
                .allSatisfy { Self.isLetter($0) || Self.isDigit($0) || $0 == UInt8(ascii: "-") || $0 == UInt8(ascii: ":") }
                ? name : "span"
        }

        /// Reads up to and including the `>` that ends the tag. A quoted value can contain one.
        private mutating func attributes() -> [(name: String, value: String)] {
            var found: [(name: String, value: String)] = []
            while index < source.count {
                let byte = source[index]
                if byte == UInt8(ascii: ">") {
                    index += 1
                    break
                }
                if Self.isSpace(byte) || byte == UInt8(ascii: "/") {
                    index += 1
                    continue
                }
                let nameStart = index
                index += 1
                while index < source.count, !Self.isSpace(source[index]), source[index] != UInt8(ascii: "="),
                      source[index] != UInt8(ascii: "/"), source[index] != UInt8(ascii: ">") {
                    index += 1
                }
                let name = String(decoding: source[nameStart ..< index], as: UTF8.self).lowercased()
                skipSpaces()
                guard index < source.count, source[index] == UInt8(ascii: "=") else {
                    found.append((name, ""))
                    continue
                }
                index += 1
                skipSpaces()
                found.append((name, attributeValue()))
            }
            return found
        }

        private mutating func attributeValue() -> String {
            guard index < source.count else { return "" }
            let quote = source[index]
            let start: Int
            let end: Int
            if quote == UInt8(ascii: "\"") || quote == UInt8(ascii: "'") {
                start = index + 1
                end = source[start...].firstIndex(of: quote) ?? source.count
                index = min(end + 1, source.count)
            } else {
                start = index
                while index < source.count, !Self.isSpace(source[index]), source[index] != UInt8(ascii: ">") {
                    index += 1
                }
                end = index
            }
            return String(decoding: source[start ..< end], as: UTF8.self)
        }

        // MARK: Content that is not text

        /// Moves past the end tag of an element and returns what was before it. Without an end tag, only the start
        /// tag is skipped, so a broken message keeps its text.
        private mutating func rawContent(of name: String) -> String? {
            guard !unclosed.contains(name) else { return nil }
            let closing = Array("</\(name)".utf8)
            var position = index
            while position + closing.count <= source.count {
                if source[position] == UInt8(ascii: "<"),
                   zip(source[position...], closing).allSatisfy({ Self.lowercased($0) == $1 }) {
                    let content = String(decoding: source[index ..< position], as: UTF8.self)
                    index = position + closing.count
                    _ = attributes()
                    return content
                }
                position += 1
            }
            unclosed.insert(name)
            return nil
        }

        private mutating func skipDeclaration() {
            let isComment = source[index...].starts(with: Array("<!--".utf8))
            let end = Array((isComment ? "-->" : ">").utf8)
            // `<!-->` is a whole comment.
            var position = index + 2
            while position + end.count <= source.count {
                if source[position...].starts(with: end) {
                    index = position + end.count
                    return
                }
                position += 1
            }
            index = source.count
        }

        private mutating func skipSpaces() {
            while index < source.count, Self.isSpace(source[index]) {
                index += 1
            }
        }

        private static func isSpace(_ byte: UInt8) -> Bool { byte == 0x20 || (0x09 ... 0x0D).contains(byte) }
        private static func isDigit(_ byte: UInt8) -> Bool { (0x30 ... 0x39).contains(byte) }
        private static func isLetter(_ byte: UInt8) -> Bool { (0x61 ... 0x7A).contains(lowercased(byte)) }
        private static func lowercased(_ byte: UInt8) -> UInt8 { (0x41 ... 0x5A).contains(byte) ? byte | 0x20 : byte }
    }
}
