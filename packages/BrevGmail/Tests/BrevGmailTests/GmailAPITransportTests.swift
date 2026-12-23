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

@Suite("Gmail API transport")
struct GmailAPITransportTests {
    @Test("builds the Gmail users/me URL and encodes query values")
    func buildsURLAndEncodesQueryValues() throws {
        let request = GmailAPIRequest(
            method: .get,
            path: "/users/me/messages",
            queryItems: [
                URLQueryItem(name: "q", value: "from:alice@example.com has:attachment"),
                URLQueryItem(name: "pageToken", value: "token+/=")
            ]
        )
        let transport = GmailAPITransport(
            accessTokenProvider: StaticAccessTokenProvider(token: "secret-token"),
            httpExecutor: RecordingHTTPExecutor()
        )

        let url = try transport.url(for: request)

        #expect(url
            .absoluteString ==
            "https://gmail.googleapis.com/gmail/v1/users/me/messages?q=from:alice@example.com%20has:attachment&pageToken=token%2B%2F%3D")
    }

    @Test("adds a bearer header without placing the token in diagnostics")
    func addsBearerHeaderWithoutTokenLeak() async throws {
        let executor = RecordingHTTPExecutor(response: .json("{\"emailAddress\":\"henrik@example.com\"}"))
        let secret = "token-that-must-not-leak"
        let transport = GmailAPITransport(
            accessTokenProvider: StaticAccessTokenProvider(token: secret),
            httpExecutor: executor
        )

        _ = try await transport.send(GmailAPIRequest(method: .get, path: "/users/me/profile"), decoding: GmailProfile.self)

        let request = try #require(await executor.lastRequest())
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(secret)")
        #expect(String(describing: transport).contains(secret) == false)
    }

    /// The connector hands the backend this transport, and the backend saves drafts,
    /// sends mail and reads send-as aliases through it. Each call must reach Gmail
    /// rather than fall through to the protocol's throwing default.
    @Test("sends draft, send and send-as calls to Gmail")
    func sendsDraftAndSendCalls() async throws {
        let executor = RecordingHTTPExecutor(response: .json(
            #"{"id":"r1","labelIds":[],"message":{"id":"m1","labelIds":[]},"drafts":[],"sendAs":[]}"#
        ))
        let transport: any GmailAPITransporting = GmailAPITransport(
            accessTokenProvider: StaticAccessTokenProvider(token: "token"),
            httpExecutor: executor
        )
        let raw = "Subject: Brev\r\n\r\nBody"
        let calls: [(String, String, @Sendable () async throws -> Void)] = [
            ("POST", "/gmail/v1/users/me/drafts", { _ = try await transport.createDraft(rawMIME: raw, threadID: nil) }),
            (
                "PUT",
                "/gmail/v1/users/me/drafts/r1",
                { _ = try await transport.updateDraft(id: "r1", rawMIME: raw, threadID: nil) }
            ),
            ("GET", "/gmail/v1/users/me/drafts", { _ = try await transport.listDrafts(maxResults: 10, pageToken: nil) }),
            ("GET", "/gmail/v1/users/me/drafts/r1", { _ = try await transport.getDraft(id: "r1") }),
            ("POST", "/gmail/v1/users/me/drafts/send", { _ = try await transport.sendDraft(id: "r1") }),
            ("DELETE", "/gmail/v1/users/me/drafts/r1", { try await transport.deleteDraft(id: "r1") }),
            ("POST", "/gmail/v1/users/me/messages/send", { _ = try await transport.sendMessage(rawMIME: raw, threadID: nil) }),
            ("GET", "/gmail/v1/users/me/settings/sendAs", { _ = try await transport.listSendAs() })
        ]

        for (method, path, call) in calls {
            try await call()
            let request = try #require(await executor.lastRequest())
            #expect(request.httpMethod == method, "\(path)")
            #expect(request.url?.path == path)
        }
    }

    @Test("drafts.send includes the final base64url MIME and thread with the existing draft ID")
    func sendsEditedDraftInOneRequest() async throws {
        let executor = RecordingHTTPExecutor(response: .json(#"{"id":"sent","labelIds":[]}"#))
        let transport: any GmailAPITransporting = GmailAPITransport(
            accessTokenProvider: StaticAccessTokenProvider(token: "token"), httpExecutor: executor
        )
        let raw = "To: current@example.org\r\nSubject: Edited\r\n\r\nFinal body"
        _ = try await transport.sendDraft(id: "r1", rawMIME: raw, threadID: "thread")
        let request = try #require(await executor.lastRequest())
        #expect(request.httpMethod == "POST")
        #expect(request.url?.path == "/gmail/v1/users/me/drafts/send")
        let data = try #require(request.httpBody)
        let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(body["id"] as? String == "r1")
        let message = try #require(body["message"] as? [String: String])
        #expect(message["raw"] == GmailRawMessage(rawMIME: raw).raw)
        #expect(message["threadId"] == "thread")
    }

    @Test("classifies 401 as reauthentication and redacts the provider body")
    func classifiesUnauthorized() async {
        let body = "{\"error\":{\"code\":401,\"message\":\"Bearer token-that-must-not-leak expired\"}}"
        let transport = GmailAPITransport(
            accessTokenProvider: StaticAccessTokenProvider(token: "secret-token"),
            httpExecutor: RecordingHTTPExecutor(response: .init(statusCode: 401, body: Data(body.utf8)))
        )

        do {
            _ = try await transport.send(GmailAPIRequest(method: .get, path: "/users/me/profile"), decoding: GmailProfile.self)
            Issue.record("Expected unauthorized error")
        } catch let error as GmailAPIError {
            #expect(error.requiresReauthentication)
            #expect(error.isRetryable == false)
            #expect(String(describing: error).contains("token-that-must-not-leak") == false)
            #expect(String(describing: error).contains("Bearer") == false)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test("classifies Workspace domain policy failures distinctly")
    func classifiesDomainPolicy() async {
        let body = "{\"error\":{\"code\":403,\"errors\":[{\"reason\":\"domainPolicy\"}]}}"
        let transport = GmailAPITransport(
            accessTokenProvider: StaticAccessTokenProvider(token: "secret-token"),
            httpExecutor: RecordingHTTPExecutor(response: .init(statusCode: 403, body: Data(body.utf8)))
        )

        do {
            _ = try await transport.send(GmailAPIRequest(method: .get, path: "/users/me/profile"), decoding: GmailProfile.self)
            Issue.record("Expected domain-policy error")
        } catch let error as GmailAPIError {
            #expect(error.isDomainPolicy)
            #expect(error.isRetryable == false)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test("classifies safe Gmail permission reasons distinctly")
    func classifiesPermissionReasons() async {
        let cases: [(String, GmailAPIError, Bool)] = [
            ("insufficientPermissions", .insufficientPermissions, false),
            ("accessNotConfigured", .apiAccessNotConfigured, true),
            ("forbidden", .forbidden, true),
        ]
        for (reason, expected, expectedFallback) in cases {
            let body = "{\"error\":{\"code\":403,\"errors\":[{\"reason\":\"\(reason)\"}],\"message\":\"secret detail\"}}"
            let transport = GmailAPITransport(
                accessTokenProvider: StaticAccessTokenProvider(token: "secret-token"),
                httpExecutor: RecordingHTTPExecutor(response: .init(statusCode: 403, body: Data(body.utf8)))
            )

            do {
                _ = try await transport.send(
                    GmailAPIRequest(method: .get, path: "/users/me/profile"),
                    decoding: GmailProfile.self
                )
                Issue.record("Expected permission error")
            } catch let error as GmailAPIError {
                #expect(error == expected)
                #expect(error.isIMAPFallbackEligible == expectedFallback)
                #expect(!String(describing: error).contains("secret detail"))
            } catch {
                Issue.record("Unexpected error: \(error)")
            }
        }
    }

    @Test("classifies rate limits and server errors as retryable")
    func classifiesRetryableErrors() async {
        for statusCode in [429, 500, 502, 503, 504] {
            let transport = GmailAPITransport(
                accessTokenProvider: StaticAccessTokenProvider(token: "secret-token"),
                httpExecutor: RecordingHTTPExecutor(response: .init(statusCode: statusCode, body: Data("{}".utf8)))
            )

            do {
                _ = try await transport.send(
                    GmailAPIRequest(method: .get, path: "/users/me/profile"),
                    decoding: GmailProfile.self
                )
                Issue.record("Expected HTTP \(statusCode) error")
            } catch let error as GmailAPIError {
                #expect(error.isRetryable)
                #expect(error.requiresReauthentication == false)
            } catch {
                Issue.record("Unexpected error: \(error)")
            }
        }
    }

    @Test("retries idempotent Gmail quota-shaped 403 responses")
    func retriesQuotaShapedForbiddenResponses() async throws {
        for reason in [
            "rateLimitExceeded",
            "userRateLimitExceeded",
            "quotaExceeded",
        ] {
            let body = "{\"error\":{\"code\":403,\"errors\":[{\"reason\":\"\(reason)\"}]}}"
            let executor = SequenceHTTPExecutor(responses: [
                .response(statusCode: 403, body: Data(body.utf8)),
                .response(statusCode: 200, body: Data("{\"emailAddress\":\"a@example.com\"}".utf8)),
            ])
            let transport = GmailAPITransport(
                accessTokenProvider: StaticAccessTokenProvider(token: "token"),
                httpExecutor: executor,
                configuration: GmailAPITransportConfiguration(
                    maxRetryAttempts: 2,
                    retryBaseDelay: 0,
                    retryMaxDelay: 0
                ),
                sleep: { _ in try Task.checkCancellation() }
            )

            let profile = try await transport.profile()

            #expect(profile.emailAddress == "a@example.com")
            #expect(await executor.requestCount == 2)
        }
    }

    @Test("retries transient headerless 429 and clears its short intra-request pause on recovery")
    func retriesTransientHeaderless429WithBoundedBackoff() async throws {
        let clock = RetryClock()
        let sleepRecorder = SleepRecorder()
        let executor = SequenceHTTPExecutor(responses: [
            .response(statusCode: 429, body: Data()),
            .response(statusCode: 200, body: Data(#"{"emailAddress":"recovered@example.com"}"#.utf8))
        ])
        let transport = GmailAPITransport(
            accessTokenProvider: StaticAccessTokenProvider(token: "token"),
            httpExecutor: executor,
            configuration: GmailAPITransportConfiguration(
                maxRetryAttempts: 3,
                retryBaseDelay: 0.5,
                retryMaxDelay: 30
            ),
            now: { clock.now },
            sleep: { nanoseconds in
                await sleepRecorder.record(nanoseconds)
            },
            jitter: { upperBound in upperBound }
        )

        let profile = try await transport.profile()

        #expect(profile.emailAddress == "recovered@example.com")
        #expect(await executor.requestCount == 2)
        let sleeps = await sleepRecorder.recorded()
        #expect(sleeps.count == 1)
        #expect(sleeps[0] == 500_000_000)
        #expect(transport.retryAvailableAt == nil)
    }

    @Test("sets a 30-second account cooldown only after bounded headerless 429 retries exhaust")
    func setsCooldownAfterHeaderless429RetriesExhaust() async throws {
        let clock = RetryClock()
        let sleepRecorder = SleepRecorder()
        let executor = SequenceHTTPExecutor(responses: [
            .response(statusCode: 429, body: Data()),
            .response(statusCode: 429, body: Data()),
            .response(statusCode: 429, body: Data())
        ])
        let transport = GmailAPITransport(
            accessTokenProvider: StaticAccessTokenProvider(token: "token"),
            httpExecutor: executor,
            configuration: GmailAPITransportConfiguration(
                maxRetryAttempts: 3,
                retryBaseDelay: 0.5,
                retryMaxDelay: 30
            ),
            now: { clock.now },
            sleep: { nanoseconds in
                await sleepRecorder.record(nanoseconds)
                clock.advance(seconds: Double(nanoseconds) / 1_000_000_000)
            },
            jitter: { upperBound in upperBound }
        )

        await #expect(throws: GmailAPIError.retryable(statusCode: 429, retryAfter: nil)) {
            _ = try await transport.profile()
        }

        #expect(await executor.requestCount == 3)
        #expect(await sleepRecorder.recorded() == [500_000_000, 1_000_000_000])
        #expect(transport.retryAvailableAt == clock.now.addingTimeInterval(30))
    }

    @Test("GmailAPITransport.getMessages delegates through Gmail's HTTP batch endpoint")
    func transportGetMessagesUsesBatchEndpoint() async throws {
        let batchBody = "--batch_R\r\nContent-Type: application/http\r\nContent-ID: <response-item-0>\r\n\r\n"
            + "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n\r\n{\"id\":\"m1\",\"threadId\":\"t1\"}\r\n"
            + "--batch_R\r\nContent-Type: application/http\r\nContent-ID: <response-item-1>\r\n\r\n"
            + "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n\r\n{\"id\":\"m2\",\"threadId\":\"t2\"}\r\n"
            + "--batch_R--\r\n"
        let executor = RecordingHTTPExecutor(
            response: .init(
                statusCode: 200,
                body: Data(batchBody.utf8),
                contentType: "multipart/mixed; boundary=batch_R"
            )
        )
        let transport: any GmailAPITransporting = GmailAPITransport(
            accessTokenProvider: StaticAccessTokenProvider(token: "token"),
            httpExecutor: executor
        )

        let result = try await transport.getMessages(
            messageIDs: ["m1", "m2"],
            format: .metadata,
            metadataHeaders: ["From"],
            maxConcurrentRequests: 4
        )

        #expect(try result["m1"]?.get().id == "m1")
        #expect(try result["m2"]?.get().id == "m2")
        let request = try #require(await executor.lastRequest())
        #expect(request.url?.path == "/batch/gmail/v1")
    }

    @Test("a long Retry-After pauses only this account, including requests to other endpoints")
    func accountPauseHonorsProviderDeadline() async throws {
        let clock = RetryClock()
        let executor = SequenceHTTPExecutor(responses: [
            .init(statusCode: 429, body: Data(), retryAfter: "120"),
            .response(statusCode: 200, body: Data(#"{"labels":[]}"#.utf8))
        ])
        let transport = GmailAPITransport(
            accessTokenProvider: StaticAccessTokenProvider(token: "token"),
            httpExecutor: executor, now: { clock.now },
            sleep: { _ in Issue.record("Long provider waits must return control to the caller") }
        )
        await #expect(throws: GmailAPIError.retryable(statusCode: 429, retryAfter: 120)) {
            _ = try await transport.profile()
        }
        #expect(transport.retryAvailableAt == clock.now.addingTimeInterval(120))
        clock.advance(seconds: 119)
        await #expect(throws: GmailAPIError.self) { _ = try await transport.listLabels() }
        #expect(await executor.requestCount == 1)
        let sibling = GmailAPITransport(
            accessTokenProvider: StaticAccessTokenProvider(token: "other"),
            httpExecutor: RecordingHTTPExecutor(response: .json(#"{"labels":[]}"#))
        )
        #expect(try await sibling.listLabels().isEmpty)
        clock.advance(seconds: 1)
        #expect(transport.retryAvailableAt == nil)
        #expect(try await transport.listLabels().isEmpty)
        #expect(await executor.requestCount == 2)
    }

    @Test("a rate-limited search immediately pauses sync and body retrieval for the same account")
    func quotaPauseReachesBackend() async throws {
        let clock = RetryClock()
        let body = #"{"error":{"errors":[{"reason":"rateLimitExceeded"}]}}"#
        let executor = SequenceHTTPExecutor(responses: [
            .init(statusCode: 403, body: Data(body.utf8), retryAfter: "120"),
            .response(statusCode: 200, body: Data(#"{"labels":[]}"#.utf8))
        ])
        let transport = GmailAPITransport(
            accessTokenProvider: StaticAccessTokenProvider(token: "token"),
            httpExecutor: executor, now: { clock.now }
        )
        let account = BrevAccount(
            id: "gmail-api:pause", displayName: "Example", emailAddress: "sample@example.com",
            backendIdentifier: "gmail-api", backendDisplayName: "Gmail"
        )
        let backend = GmailAPIBackend(account: account, transport: transport, store: InMemoryGmailAccountStore())
        let service = try #require(backend.extensionService(MailboxAvailabilityProviding.self))
        let source = MailSourceID(accountID: account.id, mailboxID: account.id)
        await #expect(throws: GmailAPIError.self) {
            _ = try await transport.listMessages(labelID: nil, query: "test", pageToken: nil, maxResults: 10)
        }
        #expect(service.retryAvailableAt == clock.now.addingTimeInterval(120))
        #expect(await backend.syncHealth(for: source).state == .providerError)
        await #expect(throws: GmailAPIError.self) { _ = try await transport.getMessage(messageID: "m", format: .full) }
        #expect(await executor.requestCount == 1)
        clock.advance(seconds: 120)
        #expect(service.retryAvailableAt == nil)
        #expect(await backend.syncHealth(for: source).state == .healthy)
        #expect(try await transport.listLabels().isEmpty)
    }

    @Test("daily quota exhaustion does not retry or spin on the next sync trigger")
    func dailyLimitStopsRetries() async {
        let body = #"{"error":{"errors":[{"reason":"dailyLimitExceeded"}]}}"#
        let executor = SequenceHTTPExecutor(responses: [.response(statusCode: 403, body: Data(body.utf8))])
        let transport = GmailAPITransport(
            accessTokenProvider: StaticAccessTokenProvider(token: "token"),
            httpExecutor: executor,
            sleep: { _ in Issue.record("Daily quota failures must not auto-retry") }
        )
        for _ in 0 ..< 2 {
            await #expect(throws: GmailAPIError.quotaExceeded(reason: .dailyLimitExceeded, retryAfter: nil)) {
                _ = try await transport.profile()
            }
        }
        #expect(transport.retryAvailableAt != nil)
        #expect(await executor.requestCount == 1)
    }

    @Test("retains only an allowlisted Gmail quota reason after retries exhaust")
    func retainsSafeQuotaReasonAfterRetriesExhaust() async {
        let body = """
        {"error":{"code":403,"errors":[{"reason":"rateLimitExceeded"}],"message":"secret detail"}}
        """
        let transport = GmailAPITransport(
            accessTokenProvider: StaticAccessTokenProvider(token: "secret-token"),
            httpExecutor: RecordingHTTPExecutor(response: .init(statusCode: 403, body: Data(body.utf8))),
            configuration: GmailAPITransportConfiguration(maxRetryAttempts: 1)
        )

        do {
            _ = try await transport.profile()
            Issue.record("Expected quota failure")
        } catch let error as GmailAPIError {
            #expect(error == .quotaExceeded(reason: .rateLimitExceeded, retryAfter: nil))
            #expect(error.isRetryable)
            #expect(!String(describing: error).contains("secret detail"))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test("rejects responses over the configured bound before decoding")
    func rejectsOversizedResponse() async {
        let transport = GmailAPITransport(
            accessTokenProvider: StaticAccessTokenProvider(token: "secret-token"),
            httpExecutor: RecordingHTTPExecutor(response: .init(statusCode: 200, body: Data(repeating: 0x7B, count: 32))),
            configuration: GmailAPITransportConfiguration(maxResponseBytes: 16)
        )

        do {
            _ = try await transport.send(GmailAPIRequest(method: .get, path: "/users/me/profile"), decoding: GmailProfile.self)
            Issue.record("Expected response-size error")
        } catch let error as GmailAPIError {
            #expect(error == .responseTooLarge(limit: 16))
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test("decodes a profile response")
    func decodesProfile() async throws {
        let transport = GmailAPITransport(
            accessTokenProvider: StaticAccessTokenProvider(token: "secret-token"),
            httpExecutor: RecordingHTTPExecutor(
                response: .json(
                    "{\"emailAddress\":\"henrik@example.com\",\"messagesTotal\":42,\"threadsTotal\":7,\"historyId\":\"123\"}"
                )
            )
        )

        let profile = try await transport.send(
            GmailAPIRequest(method: .get, path: "/users/me/profile"),
            decoding: GmailProfile.self
        )

        #expect(profile.emailAddress == "henrik@example.com")
        #expect(profile.messagesTotal == 42)
        #expect(profile.historyID == "123")
    }

    @Test("builds high-level list, message, and attachment requests")
    func buildsHighLevelRequests() async throws {
        let listExecutor = RecordingHTTPExecutor(response: .json("{\"messages\":[]}"))
        let listTransport = GmailAPITransport(
            accessTokenProvider: StaticAccessTokenProvider(token: "token"),
            httpExecutor: listExecutor
        )

        _ = try await listTransport.listMessages(
            labelID: "INBOX",
            query: "from:alice@example.com",
            pageToken: "next+/=",
            maxResults: 999
        )
        let listRequest = try #require(await listExecutor.lastRequest())
        #expect(listRequest.url?.absoluteString.contains("labelIds=INBOX") == true)
        #expect(listRequest.url?.absoluteString.contains("maxResults=500") == true)
        #expect(listRequest.url?.absoluteString.contains("q=from:alice@example.com") == true)

        let messageExecutor = RecordingHTTPExecutor(response: .json("{\"id\":\"m/1\"}"))
        let messageTransport = GmailAPITransport(
            accessTokenProvider: StaticAccessTokenProvider(token: "token"),
            httpExecutor: messageExecutor
        )
        _ = try await messageTransport.getMessage(messageID: "m/1", format: .full)
        let messageRequest = try #require(await messageExecutor.lastRequest())
        #expect(messageRequest.url?.absoluteString.contains("/messages/m%2F1") == true)
        #expect(messageRequest.url?.query == "format=full")

        let attachmentExecutor = RecordingHTTPExecutor(response: .json(#"{"size":2,"data":"-_8"}"#))
        let attachmentTransport = GmailAPITransport(
            accessTokenProvider: StaticAccessTokenProvider(token: "token"),
            httpExecutor: attachmentExecutor
        )
        let attachment = try await attachmentTransport.getAttachment(messageID: "m/1", attachmentID: "a/1")
        #expect(attachment == GmailAttachment(id: "a/1", messageID: "m/1", size: 2, data: "-_8"))
        let attachmentRequest = try #require(await attachmentExecutor.lastRequest())
        #expect(attachmentRequest.url?.absoluteString.contains("/messages/m%2F1/attachments/a%2F1") == true)

        let threadExecutor = RecordingHTTPExecutor(response: .json("{\"id\":\"t/1\",\"messages\":[]}"))
        let threadTransport = GmailAPITransport(
            accessTokenProvider: StaticAccessTokenProvider(token: "token"),
            httpExecutor: threadExecutor
        )
        _ = try await threadTransport.getThread(
            threadID: "t/1",
            metadataHeaders: ["Subject", "References"]
        )
        let threadRequest = try #require(await threadExecutor.lastRequest())
        #expect(threadRequest.url?.absoluteString.contains("/threads/t%2F1") == true)
        #expect(threadRequest.url?.query?.contains("format=metadata") == true)
        #expect(threadRequest.url?.query?.contains("metadataHeaders=Subject") == true)
        #expect(threadRequest.url?.query?.contains("metadataHeaders=References") == true)
    }

    @Test("The attachment envelope can exceed the ordinary JSON limit without raising it for mail")
    func attachmentResponseSize() async throws {
        let size = 3 * 1024 * 1024
        let encoded = String(repeating: "A", count: size / 3 * 4)
        let executor = RecordingHTTPExecutor(response: .json(#"{"size":\#(size),"data":"\#(encoded)"}"#))
        let transport = GmailAPITransport(
            accessTokenProvider: StaticAccessTokenProvider(token: "token"),
            httpExecutor: executor
        )
        let attachment = try await transport.getAttachment(messageID: "m", attachmentID: "a")
        #expect(attachment.data?.count == encoded.count)
        await #expect(throws: GmailAPIError.responseTooLarge(limit: 4 * 1024 * 1024)) {
            _ = try await transport.getMessage(messageID: "m", format: .full)
        }
    }

    @Test("Inbox and Sent attachments download by provider ID and reopen from cache", arguments: ["INBOX", "SENT"])
    func downloadsGmailAttachment(label: String) async throws {
        let sent = label == "SENT"
        let part = GmailMessagePart(
            partID: "1",
            mimeType: sent ? "image/png" : "application/pdf",
            filename: sent ? "PastedGraphic-1.png" : "report.pdf",
            body: .init(size: sent ? nil : 2, data: sent ? "" : nil, attachmentID: "provider-id")
        )
        let message = GmailMessage(id: "m1", labelIDs: [label], payload: GmailMessagePart(parts: [part]))
        let invalid = sent ? #"{"size":2,"data":"*"}"# : #"{"data":"YQ=="}"#
        let executor = try SequenceHTTPExecutor(responses: [
            .response(statusCode: 200, body: Data(#"{"emailAddress":"sample@example.com"}"#.utf8)),
            .response(statusCode: 200, body: Data(#"{"labels":[]}"#.utf8)),
            .response(statusCode: 200, body: JSONEncoder().encode(message)),
            .response(statusCode: 200, body: Data(invalid.utf8)),
            .response(statusCode: 200, body: Data(#"{"size":2,"data":"-_8"}"#.utf8))
        ])
        let transport = GmailAPITransport(accessTokenProvider: StaticAccessTokenProvider(token: "token"), httpExecutor: executor)
        let account = BrevAccount(
            id: "gmail-api:attachments", displayName: "Example", emailAddress: "sample@example.com",
            backendIdentifier: "gmail-api", backendDisplayName: "Gmail"
        )
        let store = InMemoryGmailAccountStore()
        let backend = GmailAPIBackend(account: account, transport: transport, store: store)
        let source = MailSourceID(accountID: account.id, mailboxID: account.id)
        try await backend.connect()
        let body = try await backend.body(for: message.id)
        let attachment = try #require(body.attachments.first)
        #expect(attachment.id == "gmail-attachment:m1:1")
        #expect(attachment.resource == "m1|provider-id")
        #expect(try await store.cachedAttachment(accountID: account.id, attachmentID: attachment.id) == nil)
        if sent {
            // Older readers cached Gmail's empty inline placeholder as the file.
            try await store.storeAttachment(Data(), accountID: account.id, attachmentID: attachment.id)
        }
        #expect(await backend.cachedAttachmentData(attachment, sourceID: source) == nil)
        await #expect(throws: GmailAPIError.malformedResponse) {
            _ = try await backend.downloadAttachment(attachment, sourceID: source)
        }
        #expect(await backend.cachedAttachmentData(attachment, sourceID: source) == nil)
        let expected = Data([0xFB, 0xFF])
        #expect(try await backend.downloadAttachment(attachment, sourceID: source) == expected)
        #expect(await executor.lastPath == "/gmail/v1/users/me/messages/m1/attachments/provider-id")
        let cached = try #require(await backend.cachedBody(for: message.id, sourceID: source)?.attachments.first)
        #expect(await backend.cachedAttachmentData(cached, sourceID: source) == expected)
        #expect(await backend.cachedBody(for: message.id, sourceID: nil)?.messageID == message.id)
        #expect(await backend.cachedAttachmentData(cached, sourceID: nil) == expected)
        for other in [MailSourceID(accountID: "other", mailboxID: account.id),
                      MailSourceID(accountID: account.id, mailboxID: "other")] {
            #expect(await backend.cachedBody(for: message.id, sourceID: other) == nil)
            #expect(await backend.cachedAttachmentData(cached, sourceID: other) == nil)
        }
        #expect(try await backend.downloadAttachment(cached, sourceID: source) == expected)
        #expect(await executor.requestCount == 5)
    }

    @Test("Gmail attachment requests reject missing bytes and invalid IDs")
    func validatesAttachmentRequests() async throws {
        let executor = RecordingHTTPExecutor(response: .json(#"{"size":2}"#))
        let transport = GmailAPITransport(accessTokenProvider: StaticAccessTokenProvider(token: "token"), httpExecutor: executor)
        let client = GmailAPIClient(transport: transport, userID: "other")
        await #expect(throws: GmailAPIError.invalidRequest) {
            _ = try await transport.getAttachment(messageID: "m", attachmentID: "..")
        }
        #expect(await executor.lastRequest() == nil)
        await #expect(throws: GmailAPIError.malformedResponse) {
            _ = try await client.getAttachment(messageID: "m", attachmentID: "a")
        }
        #expect(await executor.lastRequest()?.url?.path == "/gmail/v1/users/other/messages/m/attachments/a")
    }

    @Test("strictly percent-encodes every path component delimiter")
    func strictlyEncodesPathComponentDelimiters() throws {
        let transport = GmailAPITransport(
            accessTokenProvider: StaticAccessTokenProvider(token: "token"),
            httpExecutor: RecordingHTTPExecutor()
        )

        let url = try transport.url(for: GmailAPIRequest(
            method: .get,
            path: "/users/me/messages/a%2Fb%3Fc%23d%25"
        ))

        #expect(url.absoluteString.contains("a%2Fb%3Fc%23d%25"))
    }

    @Test("retries idempotent transient responses with a bounded cancellable backoff")
    func retriesIdempotentTransientResponses() async throws {
        let executor = SequenceHTTPExecutor(responses: [
            .response(statusCode: 503, body: Data("{}".utf8)),
            .response(statusCode: 200, body: Data("{\"emailAddress\":\"a@example.com\"}".utf8))
        ])
        let transport = GmailAPITransport(
            accessTokenProvider: StaticAccessTokenProvider(token: "token"),
            httpExecutor: executor,
            configuration: GmailAPITransportConfiguration(
                maxRetryAttempts: 3,
                retryBaseDelay: 0,
                retryMaxDelay: 0
            ),
            sleep: { _ in try Task.checkCancellation() }
        )

        let profile = try await transport.profile()

        #expect(profile.emailAddress == "a@example.com")
        #expect(await executor.requestCount == 2)
    }

    @Test(
        "a server error leaves a send unconfirmed, and it is never repeated",
        arguments: ["messages", "drafts"],
        [500, 502, 503]
    )
    func serverErrorLeavesSendUnconfirmed(resource: String, statusCode: Int) async {
        let executor = SequenceHTTPExecutor(responses: [
            .init(statusCode: statusCode, body: Data("{}".utf8), retryAfter: "60"),
            .response(statusCode: 200, body: Data("{\"id\":\"sent\"}".utf8))
        ])
        let transport = GmailAPITransport(
            accessTokenProvider: StaticAccessTokenProvider(token: "token"),
            httpExecutor: executor,
            configuration: GmailAPITransportConfiguration(maxRetryAttempts: 3, retryBaseDelay: 0, retryMaxDelay: 0)
        )

        await #expect(throws: GmailAPIError.ambiguousSendOutcome) {
            _ = try await transport.send(
                GmailAPIRequest(method: .post, path: "/users/me/\(resource)/send"),
                decoding: GmailMessage.self
            )
        }
        #expect(await executor.requestCount == 1)
        // The pause Gmail asked for still counts. A send that it stops never leaves.
        await #expect(throws: GmailAPIError.retryable(statusCode: statusCode, retryAfter: 60)) {
            _ = try await transport.sendMessage(rawMIME: "Subject: Next\r\n\r\nHello", threadID: nil)
        }
        #expect(await executor.requestCount == 1)
    }

    @Test("an answer that is too long to read leaves a send unconfirmed, unless Gmail refused it", arguments: [
        (200, GmailAPIError.ambiguousSendOutcome),
        (502, .ambiguousSendOutcome),
        (400, .responseTooLarge(limit: 4))
    ])
    func longAnswerToSend(statusCode: Int, expected: GmailAPIError) async {
        let transport = GmailAPITransport(
            accessTokenProvider: StaticAccessTokenProvider(token: "token"),
            httpExecutor: SequenceHTTPExecutor(responses: [.response(statusCode: statusCode, body: Data("{long}".utf8))]),
            configuration: GmailAPITransportConfiguration(maxResponseBytes: 4)
        )
        await #expect(throws: expected) {
            _ = try await transport.sendMessage(rawMIME: "Subject: Hello\r\n\r\nHello", threadID: nil)
        }
    }

    @Test("a refused send is certain", arguments: [
        (400, GmailAPIError.httpFailure(statusCode: 400)),
        (401, .reauthenticationRequired),
        (404, .httpFailure(statusCode: 404)),
        (429, .retryable(statusCode: 429, retryAfter: nil))
    ])
    func refusedSendIsCertain(statusCode: Int, expected: GmailAPIError) async {
        let executor = SequenceHTTPExecutor(responses: [.response(statusCode: statusCode, body: Data("{}".utf8))])
        let transport = GmailAPITransport(
            accessTokenProvider: StaticAccessTokenProvider(token: "token"), httpExecutor: executor
        )
        await #expect(throws: expected) {
            _ = try await transport.send(
                GmailAPIRequest(method: .post, path: "/users/me/messages/send"), decoding: GmailMessage.self
            )
        }
    }

    @Test("only a send that never left can be repeated", arguments: [
        (GmailAPIRequestFailurePhase.preDispatch, true),
        (GmailAPIRequestFailurePhase.postDispatch, false),
        (URLError(.notConnectedToInternet), true),
        (URLError(.cannotFindHost), true),
        (URLError(.cannotConnectToHost), true),
        (URLError(.secureConnectionFailed), true),
        (URLError(.networkConnectionLost), false),
        (URLError(.timedOut), false),
        (URLError(.cancelled), false),
        (URLError(.badServerResponse), false),
        (CancellationError(), false)
    ] as [(any Error, Bool)])
    func classifiesSendPhaseEvidence(failure: any Error, neverLeft: Bool) async {
        let transport = GmailAPITransport(
            accessTokenProvider: StaticAccessTokenProvider(token: "token"),
            httpExecutor: ThrowingHTTPExecutor(error: failure)
        )
        for path in ["/users/me/messages/send", "/users/me/drafts/send"] {
            let error = await #expect(throws: GmailAPIError.self) {
                _ = try await transport.send(GmailAPIRequest(method: .post, path: path), decoding: GmailMessage.self)
            }
            #expect(error == (neverLeft ? .transportFailure : .ambiguousSendOutcome))
            #expect(error?.isRetryable == neverLeft)
        }
    }

    @Test("a send is unconfirmed when the connection goes away after the whole message left", arguments: [false, true])
    func offlineAfterSending(isWholeMessageSent: Bool) async {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [isWholeMessageSent ? OfflineAfterSendingURLProtocol.self : OfflineURLProtocol.self]
        let transport = GmailAPITransport(
            accessTokenProvider: StaticAccessTokenProvider(token: "token"),
            httpExecutor: URLSessionGmailAPIHTTPExecutor(session: URLSession(configuration: configuration))
        )
        await #expect(throws: isWholeMessageSent ? GmailAPIError.ambiguousSendOutcome : .transportFailure) {
            _ = try await transport.sendMessage(rawMIME: "Subject: Hello\r\n\r\nHello", threadID: nil)
        }
    }

    @Test("preserves draft-write ambiguity after dispatch", arguments: [
        (GmailAPIRequestFailurePhase.postDispatch, .ambiguousDraftWriteOutcome),
        (URLError(.timedOut), .ambiguousDraftWriteOutcome),
        (URLError(.notConnectedToInternet), .transportFailure)
    ] as [(any Error, GmailAPIError)])
    func classifiesDraftWritePhaseEvidence(failure: any Error, expected: GmailAPIError) async {
        let transport = GmailAPITransport(
            accessTokenProvider: StaticAccessTokenProvider(token: "token"),
            httpExecutor: ThrowingHTTPExecutor(error: failure)
        )

        let error = await #expect(throws: GmailAPIError.self) {
            _ = try await transport.send(
                GmailAPIRequest(method: .post, path: "/users/me/drafts"),
                decoding: GmailDraft.self
            )
        }
        #expect(error == expected)
        #expect(error?.isRetryable == (expected == .transportFailure))
    }

    @Test("a lost answer to a request that changes nothing means that Gmail was not reached")
    func lostReadIsATransportFailure() async {
        let transport = GmailAPITransport(
            accessTokenProvider: StaticAccessTokenProvider(token: "token"),
            httpExecutor: ThrowingHTTPExecutor(error: URLError(.timedOut))
        )
        await #expect(throws: GmailAPIError.transportFailure) { _ = try await transport.profile() }
    }
}

/// Fails every request as if this device were offline.
private class OfflineURLProtocol: URLProtocol {
    override class func canInit(with _: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet)) }
    override func stopLoading() {}
}

/// Reports the whole body as sent before the connection goes away.
private final class OfflineAfterSendingURLProtocol: OfflineURLProtocol {
    override func startLoading() {
        if let task {
            task.delegate?.urlSession?(
                .shared, task: task, didSendBodyData: 9, totalBytesSent: 9, totalBytesExpectedToSend: 9
            )
        }
        super.startLoading()
    }
}

private struct StaticAccessTokenProvider: GmailAccessTokenProvider {
    let token: String

    func accessToken() async throws -> String { token }
}

private actor RecordingHTTPExecutor: GmailAPIHTTPExecutor {
    struct Response: Sendable {
        let statusCode: Int
        let body: Data
        let contentType: String

        init(statusCode: Int = 200, body: Data, contentType: String = "application/json") {
            self.statusCode = statusCode
            self.body = body
            self.contentType = contentType
        }

        static func json(_ string: String) -> Response {
            Response(statusCode: 200, body: Data(string.utf8))
        }
    }

    private var request: URLRequest?
    private let response: Response

    init(response: Response = .json("{}")) {
        self.response = response
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        self.request = request
        guard let url = request.url,
              let httpResponse = HTTPURLResponse(
                  url: url,
                  statusCode: response.statusCode,
                  httpVersion: nil,
                  headerFields: ["Content-Type": response.contentType]
              )
        else {
            throw TestSupportError.invalidRequest
        }
        return (response.body, httpResponse)
    }

    func lastRequest() -> URLRequest? { request }
}

private actor SleepRecorder {
    private var delays: [UInt64] = []

    func record(_ nanoseconds: UInt64) {
        delays.append(nanoseconds)
    }

    func recorded() -> [UInt64] { delays }
}

private enum TestSupportError: Error {
    case invalidRequest
}

private final class RetryClock: @unchecked Sendable {
    private let lock = NSLock()
    private var date = Date(timeIntervalSince1970: 1_800_000_000)
    var now: Date { lock.withLock { date } }
    func advance(seconds: TimeInterval) { lock.withLock { date.addTimeInterval(seconds) } }
}

private actor SequenceHTTPExecutor: GmailAPIHTTPExecutor {
    struct Result: Sendable {
        let statusCode: Int
        let body: Data

        var retryAfter: String?
        static func response(statusCode: Int, body: Data) -> Result {
            Result(statusCode: statusCode, body: body)
        }
    }

    private var responses: [Result]
    private(set) var requestCount = 0
    private(set) var lastPath: String?

    init(responses: [Result]) { self.responses = responses }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        requestCount += 1
        lastPath = request.url?.path
        let result = responses.isEmpty ? .response(statusCode: 500, body: Data()) : responses.removeFirst()
        guard let url = request.url,
              let response = HTTPURLResponse(
                  url: url,
                  statusCode: result.statusCode,
                  httpVersion: nil,
                  headerFields: result.retryAfter.map { ["Retry-After": $0] }
              ) else { throw TestSupportError.invalidRequest }
        return (result.body, response)
    }
}

private struct ThrowingHTTPExecutor: GmailAPIHTTPExecutor {
    let error: any Error

    func data(for _: URLRequest) async throws -> (Data, URLResponse) {
        throw error
    }
}
