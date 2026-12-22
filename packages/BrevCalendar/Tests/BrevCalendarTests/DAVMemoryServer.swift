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
actor DAVMemoryServer {
    private(set) var resources: [String: (etag: String, body: String)] = [:]
    /// Every object a PUT stored, in order.
    private(set) var bodies: [String] = []
    private var offline = false
    private var dropsNextResponse = false
    /// What to refuse, by the number of requests to let through first.
    private var refusals: [Int: ServerRefusal] = [:]
    private var version = 0

    /// Saves an object the way another client would.
    func store(_ body: String, at href: String) -> String {
        version += 1
        resources[href] = ("\"v\(version)\"", body)
        return "\"v\(version)\""
    }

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
            status = resources[href] == nil ? 404 : 200
            etag = resources[href]?.etag
            content = Data((resources[href]?.body ?? "").utf8)
        } else if request.httpMethod == "DELETE" {
            resources[href] = nil
        } else {
            let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
            bodies.append(body)
            etag = store(body, at: href)
        }
        return (content, HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: nil,
            headerFields: etag.map { ["ETag": $0] } ?? [:]
        )!)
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
