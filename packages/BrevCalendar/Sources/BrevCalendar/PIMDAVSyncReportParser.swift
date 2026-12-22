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

/// A DAV collection response is authoritative only when every member was read.
final class PIMDAVSyncReportParser: NSObject, XMLParserDelegate {
    enum Kind {
        case calendar, address

        /// A complete XML response can still contain a truncated iCalendar or vCard value.
        func hasCompleteEnvelope(_ payload: String) -> Bool {
            let root = self == .calendar ? "VCALENDAR" : "VCARD"
            let lines = payload.trimmingCharacters(in: .whitespacesAndNewlines).split(whereSeparator: \.isNewline)
            guard lines.first?.uppercased() == "BEGIN:\(root)", lines.last?.uppercased() == "END:\(root)"
            else { return false }
            var components: [String] = []
            for line in lines {
                switch line.prefix(6).uppercased() {
                case "BEGIN:":
                    components.append(line.dropFirst(6).uppercased())
                default:
                    if line.prefix(4).uppercased() == "END:", components.popLast() != line.dropFirst(4).uppercased() {
                        return false
                    }
                }
            }
            return components.isEmpty
        }

        var element: String { self == .calendar ? "calendar-data" : "address-data" }
        var namespace: String {
            self == .calendar ? "urn:ietf:params:xml:ns:caldav" : "urn:ietf:params:xml:ns:carddav"
        }
    }

    struct Member {
        let href: String
        let etag: String?
        let payload: String?
    }

    struct Report {
        var members: [Member] = []
        var removedHrefs: [String] = []
        var syncToken: String?
    }

    static func parse(
        _ data: Data,
        relativeTo base: URL,
        kind: Kind,
        requestedHrefs: [String]? = nil
    ) -> Report? {
        let delegate = PIMDAVSyncReportParser(base: base, kind: kind)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldProcessNamespaces = true
        guard parser.parse(), parser.parserError == nil, delegate.completed else { return nil }
        let report = delegate.report
        for member in report.members {
            if let payload = member.payload, !kind.hasCompleteEnvelope(payload) { return nil }
        }
        if let requestedHrefs {
            // Never commit a cursor past a member omitted from a multiget.
            guard report.removedHrefs.isEmpty,
                  Set(report.members.map(\.href)) == Set(requestedHrefs),
                  report.members.allSatisfy({ $0.payload != nil })
            else { return nil }
        }
        return report
    }

    private struct Response {
        var href: String?
        var status: Int?
        var etag: String?
        var payload: String?
    }

    private let base: URL
    private let kind: Kind
    private var report = Report()
    private var response = Response()
    private var properties = Response()
    private var path: [String] = []
    private var buffer = ""
    private var completed = false

    private init(base: URL, kind: Kind) {
        self.base = base
        self.kind = kind
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let isPayload = elementName == kind.element && namespaceURI == kind.namespace
        path.append(namespaceURI == "DAV:" || isPayload ? elementName : "")
        buffer = ""
        if path.count == 1, path != ["multistatus"] {
            parser.abortParsing()
        } else if path == ["multistatus", "error"] {
            parser.abortParsing()
        } else if path.count == 2, elementName == "response" {
            guard namespaceURI == "DAV:" else { return parser.abortParsing() }
            response = Response()
        } else if path == ["multistatus", "response", "propstat"] {
            properties = Response()
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        buffer += string
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        buffer += String(decoding: CDATABlock, as: UTF8.self)
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        defer {
            path.removeLast()
            buffer = ""
        }
        let text = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
        switch path {
        case ["multistatus"]:
            completed = true
        case ["multistatus", "sync-token"]:
            if !text.isEmpty { report.syncToken = text }
        case ["multistatus", "response", "href"]:
            guard !text.isEmpty, response.href == nil,
                  let url = URL(string: text, relativeTo: base) else { return parser.abortParsing() }
            response.href = url.absoluteURL.absoluteString
        case ["multistatus", "response", "status"]:
            guard let code = Self.statusCode(text), code == 404 || (200 ..< 300).contains(code)
            else { return parser.abortParsing() }
            response.status = code
        case ["multistatus", "response", "propstat", "status"]:
            properties.status = Self.statusCode(text)
        case ["multistatus", "response", "propstat", "prop", "getetag"]:
            properties.etag = text.isEmpty ? nil : text
        case ["multistatus", "response", "propstat", "prop", kind.element]:
            if namespaceURI == kind.namespace, !text.isEmpty { properties.payload = buffer }
        case ["multistatus", "response", "propstat"]:
            // A 404 on a property is not a tombstone for its resource.
            guard let status = properties.status else { return parser.abortParsing() }
            if (200 ..< 300).contains(status) {
                response.etag = properties.etag ?? response.etag
                response.payload = properties.payload ?? response.payload
            } else if status != 404 {
                parser.abortParsing()
            }
        case ["multistatus", "response"]:
            guard let href = response.href else { return parser.abortParsing() }
            if response.status == 404 {
                report.removedHrefs.append(href)
            } else {
                report.members.append(Member(href: href, etag: response.etag, payload: response.payload))
            }
        default:
            break
        }
    }

    private static func statusCode(_ text: String) -> Int? {
        let fields = text.split(whereSeparator: \.isWhitespace)
        guard fields.count >= 2, fields[0].hasPrefix("HTTP/") else { return nil }
        return Int(fields[1])
    }
}
