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

@testable import BrevBackend
import Foundation
import Testing

/// Display names in outgoing address headers, read back the way a receiving server reads them.
@Suite("MIME address headers")
struct MIMEAddressHeaderTests {
    @Test("a display name reaches the receiver unchanged and never becomes a second recipient", arguments: [
        "Ada Example",
        "Doe, John",
        "Doe, John (Sales) <sales@example.org>",
        #"Ada "Countess" Example"#,
        #"C:\Users\ada, "x""#,
        #"Ends with a backslash\"#,
        "Dr. A. Example; Team: Nine",
        "Two  spaces",
        "Bjørnstad, Åse",
        #"Åse "Ås" (Oslo); <x@example.org>, y@example.org"#,
        "Tab\tand bell\u{7}",
        "=?UTF-8?Q?Not=20encoded?=",
        "日本, 太郎",
        String(repeating: "Ærlig, ", count: 30) + "Ada"
    ])
    func displayNameRoundTrips(name: String) throws {
        let people = [
            Correspondent(name: name, email: "a@example.org"),
            Correspondent(name: "Bob", email: "b@example.org")
        ]
        let draft = Draft(id: "names", to: people, cc: people, subject: "Names", htmlBody: "<p>Hi</p>")
        let message = MIMEMessageBuilder(
            draft: draft, from: Correspondent(name: name, email: "me@example.org")
        ).build()

        #expect(message.allSatisfy { $0 < 128 })
        #expect(try Self.mailboxes(in: message, header: "To") == people)
        #expect(try Self.mailboxes(in: message, header: "Cc") == people)
        #expect(try Self.mailboxes(in: message, header: "From") == [Correspondent(name: name, email: "me@example.org")])
    }

    @Test("a plain display name is not quoted")
    func plainNameStaysPlain() throws {
        let draft = Draft(id: "plain", to: [Correspondent(name: "Ada Example", email: "a@example.org")])
        let message = MIMEMessageBuilder(draft: draft, from: Correspondent(email: "me@example.org")).build()

        #expect(try Self.header("To", in: message) == "Ada Example <a@example.org>")
    }

    /// An encoded word that is part of a name may hold only these characters (RFC 2047, section 5).
    @Test("an encoded display name holds no character that separates addresses")
    func encodedNameIsAnAtom() throws {
        let draft = Draft(id: "atom", to: [Correspondent(name: #"Åse "Ås", (Oslo)"#, email: "a@example.org")])
        let message = MIMEMessageBuilder(draft: draft, from: Correspondent(email: "me@example.org")).build()

        let value = try Self.header("To", in: message)
        let word = try #require(value.split(separator: " ").first)
        let text = word.dropFirst("=?UTF-8?Q?".count).dropLast("?=".count)
        #expect(text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "!*+-/=_".contains($0)) })
    }

    // MARK: - Reading back

    private static func header(_ name: String, in message: Data) throws -> String {
        let lines = try #require(String(bytes: message, encoding: .utf8)).components(separatedBy: "\r\n")
        let start = try #require(lines.firstIndex { $0.hasPrefix(name + ": ") })
        let folded = lines[(start + 1)...].prefix { $0.hasPrefix(" ") }
        return ([String(lines[start].dropFirst(name.count + 2))] + folded).joined()
    }

    /// Splits a header by RFC 5322: a comma separates only outside a quoted string.
    private static func mailboxes(in message: Data, header name: String) throws -> [Correspondent] {
        var parts = [""]
        var isQuoted = false
        var isEscaped = false
        for character in try header(name, in: message) {
            if character == ",", !isQuoted {
                parts.append("")
                continue
            }
            if character == "\"", !isEscaped { isQuoted.toggle() }
            isEscaped = character == "\\" && isQuoted && !isEscaped
            parts[parts.count - 1].append(character)
        }
        return try parts.map { part in
            let open = try #require(part.lastIndex(of: "<"))
            let phrase = part[..<open].trimmingCharacters(in: .whitespaces)
            return Correspondent(
                name: phrase.hasPrefix("\"") ? phrase : RFC2047HeaderDecoder.decode(phrase),
                email: String(part[part.index(after: open)...].dropLast())
            )
        }
    }
}
