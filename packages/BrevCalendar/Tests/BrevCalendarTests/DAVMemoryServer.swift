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

@testable import BrevCalendar
import Foundation

/// A CalDAV and CardDAV server in memory that enforces ETags and keeps what it was sent.
actor DAVMemoryServer: PIMDAVTransport {
    private(set) var resources: [String: (etag: String, body: String)] = [:]
    /// The version of the collection when each object was saved or went away, for sync reports.
    private var revisions: [String: Int] = [:]
    /// Every object a PUT stored, in order.
    private(set) var bodies: [String] = []
    private var offline = false
    private var dropsNextResponse = false
    private var altersObjectsWith: String?
    private var rejectedText: String?
    private var nextRead: (etag: String, body: String)?
    /// What to refuse, by the number of requests to let through first.
    private var refusals: [Int: ServerRefusal] = [:]
    private var version = 0

    /// Saves an object the way another client would.
    func store(_ body: String, at href: String) -> String {
        version += 1
        revisions[href] = version
        resources[href] = ("\"v\(version)\"", body)
        return "\"v\(version)\""
    }

    /// Deletes an object the way another client would.
    func remove(_ href: String) {
        version += 1
        revisions[href] = version
        resources[href] = nil
    }

    /// From now on the server adds a line to an object that holds `text`. It then has to leave out the ETag
    /// (RFC 4791 §5.3.4).
    func alterObjects(holding text: String = "VERSION:2.0") { altersObjectsWith = text }

    /// The next GET finds this instead of what was saved.
    func answerNextRead(with body: String, etag: String) { nextRead = (etag, body) }

    /// Never accepts an object that holds `text`.
    func reject(_ text: String) { rejectedText = text }

    func goOffline(_ value: Bool) { offline = value }

    /// The next request is carried out, but its answer never arrives.
    func dropNextResponse() { dropsNextResponse = true }

    func refuseNext(_ refusal: ServerRefusal) { refuse(after: 0, refusal) }

    func refuse(after requests: Int, _ refusal: ServerRefusal) { refusals[requests] = refusal }

    func send(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        if offline { throw URLError(.notConnectedToInternet) }
        defer { dropsNextResponse = false }
        let refusal = refusals[0]
        refusals = refusals.reduce(into: [:]) { if $1.key > 0 { $0[$1.key - 1] = $1.value } }
        if let refusal {
            if refusal.committed { _ = answer(request) }
            return refusal.answer(to: request)
        }
        let response = answer(request)
        if dropsNextResponse { throw URLError(.timedOut) }
        return response
    }

    private func answer(_ request: URLRequest) -> (Data, HTTPURLResponse) {
        let href = request.url!.absoluteString
        var status = 204
        var etag: String?
        var content = Data()
        let match = request.value(forHTTPHeaderField: "If-Match")
        if (match != nil && match != resources[href]?.etag)
            || (request.value(forHTTPHeaderField: "If-None-Match") == "*" && resources[href] != nil) {
            status = 412
        } else if request.httpMethod == "GET" {
            let object = nextRead ?? resources[href]
            nextRead = nil
            status = object == nil ? 404 : 200
            etag = object?.etag
            content = Data((object?.body ?? "").utf8)
        } else if request.httpMethod == "REPORT" {
            status = 207
            content = Data(report(String(decoding: request.httpBody ?? Data(), as: UTF8.self)).utf8)
        } else if request.httpMethod == "DELETE" {
            if resources[href] == nil { status = 404 } else { remove(href) }
        } else {
            let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
            if let rejectedText, body.contains(rejectedText) {
                return ServerRefusal.dav(403, condition: "valid-calendar-data").answer(to: request)
            }
            bodies.append(body)
            if let altersObjectsWith, body.contains(altersObjectsWith) {
                _ = store(body.contains("X-SAVED-BY") ? body : body.replacingOccurrences(
                    of: "VERSION:2.0\r\n", with: "VERSION:2.0\r\nX-SAVED-BY:the server\r\n"
                ), at: href)
            } else {
                etag = store(body, at: href)
            }
        }
        return (content, HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: nil,
            headerFields: etag.map { ["ETag": $0] } ?? [:]
        )!)
    }

    /// Answers a `sync-collection` (RFC 6578) or a `calendar-multiget` (RFC 4791 §7.9). The first names only what
    /// changed after its token.
    private func report(_ query: String) -> String {
        func values(of element: String) -> [String] {
            query.components(separatedBy: "<d:\(element)>").dropFirst().map { $0.components(separatedBy: "</d:")[0] }
        }
        let isSync = query.contains("sync-collection")
        let token = values(of: "sync-token").first.flatMap { Int($0) }
        let hrefs = isSync
            ? revisions.filter { $1 > token ?? 0 && (token != nil || resources[$0] != nil) }.keys.sorted()
            : values(of: "href")
        let responses = hrefs.map { href in
            guard let object = resources[href] else {
                return "<d:response><d:href>\(href)</d:href><d:status>HTTP/1.1 404 Not Found</d:status></d:response>"
            }
            return """
            <d:response><d:href>\(href)</d:href><d:propstat><d:prop><d:getetag>\(object.etag)</d:getetag>\
            <c:calendar-data><![CDATA[\(object.body)]]></c:calendar-data></d:prop>\
            <d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>
            """
        }
        return """
        <?xml version="1.0"?><d:multistatus xmlns:d="DAV:" xmlns:c="urn:ietf:params:xml:ns:caldav">\(responses.joined())\
        \(isSync ? "<d:sync-token>\(version)</d:sync-token>" : "")</d:multistatus>
        """
    }
}

/// An error answer. `committed` carries out the request anyway, as a proxy that gave up waiting does.
struct ServerRefusal {
    var status: Int
    var body = ""
    var headers: [String: String] = [:]
    var committed = false

    static func google(_ status: Int, reason: String) -> ServerRefusal {
        ServerRefusal(status: status, body: """
        {"error": {"code": \(status), "message": "Kari Nordmann cannot do this", "errors": [{"reason": "\(reason)"}]}}
        """)
    }

    static func dav(_ status: Int, condition: String) -> ServerRefusal {
        ServerRefusal(status: status, body: """
        <?xml version="1.0"?><D:error xmlns:D="DAV:" xmlns:C="urn:ietf:params:xml:ns:caldav"><\(condition)/></D:error>
        """)
    }

    func answer(to request: URLRequest) -> (Data, HTTPURLResponse) {
        (Data(body.utf8), HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers
        )!)
    }
}

/// Hands every account the same made-up token.
struct SyntheticDAVCredentials: CalDAVCredentialStore {
    func credential(for account: String) async throws -> CalDAVCredential? { .bearer(token: "synthetic") }
    func setCredential(_ credential: CalDAVCredential, for account: String) async throws {}
    func deleteCredential(for account: String) async throws {}
}
