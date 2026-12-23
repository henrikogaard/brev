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

@testable import BrevGmail
import Foundation
import Testing

@Suite("Gmail batch message fetch")
struct GmailBatchFetchTests {
    // MARK: Multipart building

    @Test("builds a multipart body with Content-IDs and encoded request targets")
    func buildsBody() throws {
        let client = Self.client(BatchScriptedExecutor { _ in .json("{}") })
        let target = try client.transport.batchRequestTarget(for: GmailAPIRequest(
            method: .get,
            path: "/users/me/messages/a%2Fb%20c",
            queryItems: [
                URLQueryItem(name: "format", value: "metadata"),
                URLQueryItem(name: "metadataHeaders", value: "From"),
                URLQueryItem(name: "metadataHeaders", value: "Reply-To")
            ]
        ))
        #expect(target == "/gmail/v1/users/me/messages/a%2Fb%20c?format=metadata&metadataHeaders=From&metadataHeaders=Reply-To")

        let body = GmailBatchMultipart.makeBody(boundary: "B", requestTargets: ["/x/1", "/x/2"])
        let text = String(decoding: body, as: UTF8.self)
        #expect(text == "--B\r\nContent-Type: application/http\r\nContent-ID: <item-0>\r\n\r\nGET /x/1\r\n\r\n"
            + "--B\r\nContent-Type: application/http\r\nContent-ID: <item-1>\r\n\r\nGET /x/2\r\n\r\n--B--\r\n")
    }

    @Test("extracts the response boundary and rejects a missing one")
    func boundaryExtraction() {
        #expect(GmailBatchMultipart.boundary(fromContentType: "multipart/mixed; boundary=batch_abc") == "batch_abc")
        #expect(GmailBatchMultipart.boundary(fromContentType: "multipart/mixed; boundary=\"b 1\"") == "b 1")
        #expect(GmailBatchMultipart.boundary(fromContentType: "multipart/mixed") == nil)
        #expect(GmailBatchMultipart.boundary(fromContentType: "application/json; boundary=x") == nil)
        #expect(GmailBatchMultipart.boundary(fromContentType: nil) == nil)
    }

    // MARK: Response parsing

    @Test("parses out-of-order parts with CRLF line endings by Content-ID")
    func parsesOutOfOrderCRLF() throws {
        let response = Self.multipart("R", parts: [
            Self.part(id: "response-item-1", status: 404, body: #"{"error":{"code":404}}"#),
            Self.part(id: "response-item-0", status: 200, body: #"{"id":"m0"}"#)
        ], newline: "\r\n")
        let parts = try #require(GmailBatchMultipart.parseResponse(response, boundary: "R"))
        #expect(parts["item-0"]?.statusCode == 200)
        #expect(try String(decoding: #require(parts["item-0"]).body, as: UTF8.self) == #"{"id":"m0"}"#)
        #expect(parts["item-1"]?.statusCode == 404)
    }

    @Test("parses LF-only responses and ignores unparsable parts")
    func parsesLF() throws {
        let response = Self.multipart("R", parts: [
            Self.part(id: "response-item-0", status: 200, body: #"{"id":"m0"}"#),
            "Content-Type: application/http\nContent-ID: <response-item-1>\n\ngarbage\n"
        ], newline: "\n")
        let parts = try #require(GmailBatchMultipart.parseResponse(response, boundary: "R"))
        #expect(parts.keys.sorted() == ["item-0"])
    }

    @Test("rejects a body without the boundary")
    func rejectsUnparsable() {
        #expect(GmailBatchMultipart.parseResponse(Data("not multipart".utf8), boundary: "R") == nil)
    }

    // MARK: Client behavior

    @Test("fetches a chunk with one batch request and reads each part")
    func batchRoundTrip() async throws {
        let executor = BatchScriptedExecutor { request in
            let ids = Self.batchIDs(in: request)
            return .batch(ids.enumerated().map { index, id in
                Self.part(id: "response-item-\(index)", status: 200, body: Self.messageJSON(id))
            }.reversed())
        }
        let client = Self.client(executor)
        let result = try await client.getMessages(
            ids: ["a", "b/c", "d"], format: .metadata, metadataHeaders: ["From"], maxConcurrentRequests: 10
        )
        #expect(try result["a"]?.get().id == "a")
        #expect(try result["b/c"]?.get().id == "b/c")
        #expect(try result["d"]?.get().id == "d")
        let requests = await executor.requests()
        #expect(requests.count == 1)
        let request = try #require(requests.first)
        #expect(request.url?.absoluteString == "https://gmail.googleapis.com/batch/gmail/v1")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer token")
        let contentType = try #require(request.value(forHTTPHeaderField: "Content-Type"))
        #expect(contentType.hasPrefix("multipart/mixed; boundary="))
        let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
        #expect(body.contains("GET /gmail/v1/users/me/messages/b%2Fc?format=metadata&metadataHeaders=From"))
    }

    @Test("a 404 part is a missing message and a 429 part falls back to a single fetch")
    func perPartStatuses() async throws {
        let executor = BatchScriptedExecutor { request in
            if request.url?.path == "/gmail/v1/users/me/messages/limited" { return .json(Self.messageJSON("limited")) }
            return .batch([
                Self.part(id: "response-item-0", status: 200, body: Self.messageJSON("ok")),
                Self.part(id: "response-item-1", status: 404, body: "{}"),
                Self.part(id: "response-item-2", status: 429, body: "{}")
            ])
        }
        let result = try await Self.client(executor).getMessages(
            ids: ["ok", "gone", "limited"], format: .metadata, metadataHeaders: [], maxConcurrentRequests: 10
        )
        #expect(try result["ok"]?.get().id == "ok")
        #expect(result["gone"] == .failure(.httpFailure(statusCode: 404)))
        #expect(try result["limited"]?.get().id == "limited")
        let paths = await executor.requests().compactMap { $0.url?.path }
        #expect(paths == ["/batch/gmail/v1", "/gmail/v1/users/me/messages/limited"])
    }

    @Test("a missing part is refetched individually")
    func missingPart() async throws {
        let executor = BatchScriptedExecutor { request in
            if request.url?.path.hasSuffix("/messages/b") == true { return .json(Self.messageJSON("b")) }
            return .batch([Self.part(id: "response-item-0", status: 200, body: Self.messageJSON("a"))])
        }
        let result = try await Self.client(executor).getMessages(
            ids: ["a", "b"], format: .metadata, metadataHeaders: [], maxConcurrentRequests: 10
        )
        #expect(try result["b"]?.get().id == "b")
        #expect(await executor.requests().count == 2)
    }

    @Test("an unparsable batch response falls back to single fetches for the whole chunk")
    func unparsableBatch() async throws {
        let executor = BatchScriptedExecutor { request in
            if request.url?.path == "/batch/gmail/v1" { return .raw(
                status: 200,
                contentType: "multipart/mixed; boundary=R",
                body: "nope"
            ) }
            let id = request.url?.lastPathComponent ?? ""
            return .json(Self.messageJSON(id))
        }
        let result = try await Self.client(executor).getMessages(
            ids: ["a", "b"], format: .metadata, metadataHeaders: [], maxConcurrentRequests: 10
        )
        #expect(try result["a"]?.get().id == "a")
        #expect(try result["b"]?.get().id == "b")
        #expect(await executor.requests().count == 3)
    }

    @Test("a failed batch request or missing boundary falls back to single fetches")
    func failedBatchRequest() async throws {
        for batchResponse in [
            BatchScriptedExecutor.Reply.raw(status: 500, contentType: "application/json", body: "{}"),
            .raw(status: 200, contentType: "application/json", body: "{}")
        ] {
            let executor = BatchScriptedExecutor { request in
                request.url?
                    .path == "/batch/gmail/v1" ? batchResponse : .json(Self.messageJSON(request.url?.lastPathComponent ?? ""))
            }
            let result = try await Self.client(executor).getMessages(
                ids: ["a", "b"], format: .metadata, metadataHeaders: [], maxConcurrentRequests: 10
            )
            #expect(try result["a"]?.get().id == "a")
            #expect(try result["b"]?.get().id == "b")
        }
    }

    @Test("splits large fetches into batches of 25")
    func chunking() async throws {
        let executor = BatchScriptedExecutor { request in
            let ids = Self.batchIDs(in: request)
            return .batch(ids.enumerated().map { Self.part(
                id: "response-item-\($0.offset)",
                status: 200,
                body: Self.messageJSON($0.element)
            ) })
        }
        let ids = (0 ..< 60).map { "m\($0)" }
        let result = try await Self.client(executor).getMessages(
            ids: ids, format: .metadata, metadataHeaders: [], maxConcurrentRequests: 10
        )
        #expect(result.count == 60)
        #expect(await executor.requests().count == 3)
        #expect(await executor.maximumConcurrency() == 1)
    }

    @Test("rate-limited inner parts fall back serially and stop if the account pauses")
    func rateLimitedInnerPartsFallBackSerially() async throws {
        let executor = BatchScriptedExecutor { request in
            if request.url?.path == "/batch/gmail/v1" {
                return .batch([
                    Self.part(id: "response-item-0", status: 200, body: Self.messageJSON("ok")),
                    Self.part(id: "response-item-1", status: 429, body: "{}"),
                    Self.part(id: "response-item-2", status: 429, body: "{}"),
                    Self.part(id: "response-item-3", status: 429, body: "{}")
                ])
            }
            let id = request.url?.lastPathComponent ?? ""
            return .json(Self.messageJSON(id))
        }
        let transport = GmailAPITransport(
            accessTokenProvider: BatchTokenProvider(),
            httpExecutor: executor,
            configuration: GmailAPITransportConfiguration(retryBaseDelay: 0, retryMaxDelay: 0, minBatchInterval: 0),
            sleep: { _ in try Task.checkCancellation() }
        )
        let client = GmailAPIClient(transport: transport)

        let result = try await client.getMessages(
            ids: ["ok", "r1", "r2", "r3"],
            format: .metadata,
            metadataHeaders: [],
            maxConcurrentRequests: 10
        )

        #expect(try result["ok"]?.get().id == "ok")
        #expect(try result["r1"]?.get().id == "r1")
        #expect(try result["r2"]?.get().id == "r2")
        #expect(try result["r3"]?.get().id == "r3")
        #expect(await executor.maximumConcurrency() == 1)
    }

    @Test("an inner part with a long Retry-After pauses the account without individual refetches")
    func innerLongRetryAfterPausesWithoutIndividualStorm() async throws {
        let clockDate = Date(timeIntervalSince1970: 1_800_000_000)
        let executor = BatchScriptedExecutor { _ in
            .batch([
                Self.part(id: "response-item-0", status: 200, body: Self.messageJSON("ok")),
                Self.part(id: "response-item-1", status: 429, headers: ["Retry-After: 90"], body: "{}"),
                Self.part(id: "response-item-2", status: 429, body: "{}")
            ])
        }
        let transport = GmailAPITransport(
            accessTokenProvider: BatchTokenProvider(),
            httpExecutor: executor,
            now: { clockDate },
            sleep: { _ in Issue.record("Long inner Retry-After must not sleep in-request") }
        )
        let client = GmailAPIClient(transport: transport)

        let result = try await client.getMessages(
            ids: ["ok", "r1", "r2"],
            format: .metadata,
            metadataHeaders: [],
            maxConcurrentRequests: 10
        )

        #expect(try result["ok"]?.get().id == "ok")
        #expect(result["r1"] == .failure(.retryable(statusCode: 429, retryAfter: 90)))
        #expect(result["r2"] == .failure(.retryable(statusCode: 429, retryAfter: 90)))
        #expect(client.retryAvailableAt == clockDate.addingTimeInterval(90))
        #expect(await executor.requests().count == 1)
    }

    @Test("an inner dailyLimitExceeded part pauses the account without individual refetches")
    func innerDailyLimitPausesImmediately() async throws {
        let dailyBody = #"{"error":{"code":403,"errors":[{"reason":"dailyLimitExceeded"}]}}"#
        let executor = BatchScriptedExecutor { _ in
            .batch([
                Self.part(id: "response-item-0", status: 200, body: Self.messageJSON("ok")),
                Self.part(id: "response-item-1", status: 403, body: dailyBody),
                Self.part(id: "response-item-2", status: 403, body: dailyBody)
            ])
        }
        let client = Self.client(executor)

        let result = try await client.getMessages(
            ids: ["ok", "d1", "d2"],
            format: .metadata,
            metadataHeaders: [],
            maxConcurrentRequests: 10
        )

        #expect(try result["ok"]?.get().id == "ok")
        #expect(result["d1"] == .failure(.quotaExceeded(reason: .dailyLimitExceeded, retryAfter: nil)))
        #expect(result["d2"] == .failure(.quotaExceeded(reason: .dailyLimitExceeded, retryAfter: nil)))
        #expect(client.retryAvailableAt != nil)
        #expect(await executor.requests().count == 1)
    }

    @Test("a paused account sends no batch request")
    func pausedAccountSendsNoBatch() async throws {
        let executor = BatchScriptedExecutor { _ in .raw(status: 429, contentType: "application/json", body: "{}") }
        let client = Self.client(executor)
        _ = try? await client.getMessage(id: "probe", format: .metadata, metadataHeaders: [])
        #expect(client.retryAvailableAt != nil)
        let before = await executor.requests().count
        let result = try await client.getMessages(
            ids: ["a", "b"], format: .metadata, metadataHeaders: [], maxConcurrentRequests: 10
        )
        #expect(result.count == 2)
        #expect(result.values.allSatisfy { if case .failure = $0 { true } else { false } })
        #expect(await executor.requests().count == before)
    }

    // MARK: Fixtures

    static func client(_ executor: BatchScriptedExecutor) -> GmailAPIClient {
        GmailAPIClient(transport: GmailAPITransport(accessTokenProvider: BatchTokenProvider(), httpExecutor: executor))
    }

    static func messageJSON(_ id: String) -> String { "{\"id\":\"\(id)\",\"threadId\":\"t\"}" }

    /// IDs requested by a batch request, decoded from each part's request line.
    static func batchIDs(in request: URLRequest) -> [String] {
        let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
        return body.components(separatedBy: "\r\n").compactMap { line -> String? in
            guard line.hasPrefix("GET /gmail/v1/users/me/messages/") else { return nil }
            let tail = line.dropFirst("GET /gmail/v1/users/me/messages/".count)
            return String(tail.prefix { $0 != "?" }).removingPercentEncoding
        }
    }

    static func part(id: String, status: Int, headers: [String] = [], body: String) -> String {
        let extraHeaders = headers.isEmpty ? "" : headers.joined(separator: "\n") + "\n"
        return "Content-Type: application/http\nContent-ID: <\(id)>\n\nHTTP/1.1 \(status) X\n"
            + extraHeaders
            + "Content-Type: application/json; charset=UTF-8\n\n\(body)\n"
    }

    static func multipart(_ boundary: String, parts: [String], newline: String) -> Data {
        var text = ""
        for part in parts {
            text += "--\(boundary)\n" + part
        }
        text += "--\(boundary)--\n"
        return Data(text.replacingOccurrences(of: "\n", with: newline).utf8)
    }
}

private struct BatchTokenProvider: GmailAccessTokenProvider {
    func accessToken() async throws -> String { "token" }
}

actor BatchScriptedExecutor: GmailAPIHTTPExecutor {
    enum Reply: Sendable {
        case json(String)
        case raw(status: Int, contentType: String, body: String)
        case batch([String])
    }

    private let handler: @Sendable (URLRequest) -> Reply
    private var recorded: [URLRequest] = []
    private var active = 0
    private var maximum = 0

    init(handler: @escaping @Sendable (URLRequest) -> Reply) { self.handler = handler }

    func requests() -> [URLRequest] { recorded }
    func maximumConcurrency() -> Int { maximum }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        recorded.append(request)
        active += 1
        maximum = max(maximum, active)
        try await Task.sleep(nanoseconds: 5_000_000)
        active -= 1
        let status: Int
        let contentType: String
        let body: Data
        switch handler(request) {
        case .json(let text):
            (status, contentType, body) = (200, "application/json", Data(text.utf8))
        case .raw(let code, let type, let text):
            (status, contentType, body) = (code, type, Data(text.utf8))
        case .batch(let parts):
            (status, contentType, body) = (200, "multipart/mixed; boundary=batch_R",
                                           GmailBatchFetchTests.multipart("batch_R", parts: parts, newline: "\r\n"))
        }
        let response = try #require(HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": contentType]
        ))
        return (body, response)
    }
}
