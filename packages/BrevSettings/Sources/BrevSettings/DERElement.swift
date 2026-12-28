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

/// One element of DER, the binary form certificates and key files are stored in.
struct DERElement {
    /// The kinds of element the certificate reader looks for.
    enum Tag {
        static let integer: UInt8 = 0x02
        static let bitString: UInt8 = 0x03
        static let octetString: UInt8 = 0x04
        static let objectIdentifier: UInt8 = 0x06
        static let utcTime: UInt8 = 0x17
        static let generalizedTime: UInt8 = 0x18
        static let bmpString: UInt8 = 0x1E
        static let sequence: UInt8 = 0x30
        static let version: UInt8 = 0xA0
        static let extensions: UInt8 = 0xA3
    }

    let tag: UInt8
    let content: ArraySlice<UInt8>

    /// The elements inside this one.
    var children: [DERElement] { Self.read(content) }

    /// Reads elements until the end, or until the first that is not whole.
    static func read(_ bytes: ArraySlice<UInt8>) -> [DERElement] {
        var elements: [DERElement] = []
        var rest = bytes
        while let (element, end) = next(in: rest) {
            elements.append(element)
            rest = rest[end...]
        }
        return elements
    }

    /// Reads elements from the start of a file.
    static func read(_ data: Data) -> [DERElement] {
        read([UInt8](data)[...])
    }

    private static func next(in bytes: ArraySlice<UInt8>) -> (DERElement, end: Int)? {
        guard bytes.count >= 2 else { return nil }
        let tag = bytes[bytes.startIndex]
        let first = bytes[bytes.startIndex + 1]
        var start = bytes.startIndex + 2
        var length = Int(first)
        if first == 0x80 {
            // No length, as OpenSSL writes key files: the rest belongs to it.
            length = bytes.endIndex - start
        } else if first > 0x80 {
            let octets = Int(first & 0x7F)
            guard octets <= 4, bytes.endIndex - start >= octets else { return nil }
            length = bytes[start ..< start + octets].reduce(0) { $0 << 8 | Int($1) }
            start += octets
        }
        guard length <= bytes.endIndex - start else { return nil }
        let end = start + length
        return (DERElement(tag: tag, content: bytes[start ..< end]), end)
    }
}

extension DERElement {
    /// The text of a name part.
    var text: String? {
        if tag == Tag.bmpString { return String(bytes: content, encoding: .utf16BigEndian) }
        return String(bytes: content, encoding: .utf8) ?? String(bytes: content, encoding: .isoLatin1)
    }

    /// The date of a time element. Certificates always give it in UTC.
    var date: Date? {
        guard let text = String(bytes: content, encoding: .ascii), text.hasSuffix("Z") else { return nil }
        var digits = String(text.dropLast())
        if tag == Tag.utcTime {
            // Two digits for the year, where 50 and up are the last century.
            guard let year = Int(digits.prefix(2)) else { return nil }
            digits = (year < 50 ? "20" : "19") + digits
        } else if tag != Tag.generalizedTime {
            return nil
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyyMMddHHmmss"
        return formatter.date(from: digits)
    }
}
