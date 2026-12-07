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
@testable import BrevGmail
import Foundation
import Testing

@Suite("Gmail push watch (users.watch / users.stop)")
struct GmailPushWatchTests {
    @Test("GmailAPIClient sends POST /users/me/watch and POST /users/me/stop")
    func clientWatchAndStopEndpoints() async throws {
        let executor = WatchRecordingExecutor(responses: [
            (#"{"historyId":"987654","expiration":"1760604800000"}"#, 200),
            ("", 204)
        ])
        let client = GmailAPIClient(
            transport: GmailAPITransport(
                accessTokenProvider: WatchTokenProvider(),
                httpExecutor: executor
            )
        )

        let watch = try await client.watchMailbox(
            topicName: "projects/brev-wake-prod/topics/gmail-inbox",
            labelIDs: ["INBOX"]
        )
        #expect(watch.historyID == "987654")
        #expect(watch.expiration == "1760604800000")
        #expect(watch.expirationDate == Date(timeIntervalSince1970: 1_760_604_800))

        try await client.stopWatch()

        let requests = await executor.recordedRequests()
        #expect(requests.count == 2)
        #expect(requests[0].httpMethod == "POST")
        #expect(requests[0].url?.path == "/gmail/v1/users/me/watch")
        let watchBody = try String(decoding: #require(requests[0].httpBody), as: UTF8.self)
        #expect(watchBody.contains("projects\\/brev-wake-prod\\/topics\\/gmail-inbox") || watchBody
            .contains("projects/brev-wake-prod/topics/gmail-inbox"))
        #expect(watchBody.contains("\"labelIds\":[\"INBOX\"]"))
        #expect(watchBody.contains("\"labelFilterBehavior\":\"include\""))

        #expect(requests[1].httpMethod == "POST")
        #expect(requests[1].url?.path == "/gmail/v1/users/me/stop")
    }

    @Test("GmailAPIBackend exposes PushWatchManaging, validates topic, and forwards watch/stop")
    func backendExposesPushWatchManaging() async throws {
        let executor = WatchRecordingExecutor(responses: [
            (#"{"historyId":"424242","expiration":"1760604800000"}"#, 200),
            ("", 204)
        ])
        let client = GmailAPIClient(
            transport: GmailAPITransport(
                accessTokenProvider: WatchTokenProvider(),
                httpExecutor: executor
            )
        )
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("GmailPushWatchTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let store = try SQLiteGmailAccountStore(
            databaseURL: tempDir.appendingPathComponent("gmail.sqlite")
        )
        let account = BrevAccount(
            id: "gmail-api:sub-watch",
            displayName: "Henrik",
            emailAddress: "henrik@ogard.no",
            backendIdentifier: BrevAccount.gmailAPIBackendIdentifier
        )
        let backend = GmailAPIBackend(
            account: account,
            transport: client,
            store: store,
            client: client
        )

        let service = try #require(backend.extensionService(PushWatchManaging.self))

        // Invalid Pub/Sub topic fails closed before touching network.
        await #expect(throws: GmailPubSubTopicValidationError.invalidFormat) {
            _ = try await service.watchMailbox(topicName: "not-a-valid-topic", labelIDs: ["INBOX"])
        }
        #expect(await executor.recordedRequests().isEmpty)

        // Valid topic registers and returns parsed expiry date.
        let registration = try await service.watchMailbox(
            topicName: "projects/brev-wake-prod/topics/gmail-inbox",
            labelIDs: ["INBOX"]
        )
        #expect(registration.historyID == "424242")
        #expect(registration.expiresAt == Date(timeIntervalSince1970: 1_760_604_800))

        try await service.stopWatch()
        #expect(await executor.recordedRequests().count == 2)
    }
}

private struct WatchTokenProvider: GmailAccessTokenProvider {
    func accessToken() async throws -> String { "watch-test-token" }
}

private actor WatchRecordingExecutor: GmailAPIHTTPExecutor {
    private var responses: [(String, Int)]
    private var requests: [URLRequest] = []

    init(responses: [(String, Int)]) {
        self.responses = responses
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        requests.append(request)
        let next = responses.isEmpty ? ("{}", 200) : responses.removeFirst()
        let response = HTTPURLResponse(
            url: request.url ?? URL(string: "https://gmail.googleapis.com/gmail/v1/users/me/watch")!,
            statusCode: next.1,
            httpVersion: "HTTP/1.1",
            headerFields: nil
        )!
        return (Data(next.0.utf8), response)
    }

    func recordedRequests() -> [URLRequest] {
        requests
    }
}
