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
@testable import BrevJMAP
import Foundation
import Testing

@Suite("JMAP send outcome")
struct JMAPSendOutcomeTests {
    /// What happens to the reply after the server has accepted the submission.
    enum LostReply: CaseIterable, Sendable {
        case timeout, connectionLost, offline, badGateway, gatewayTimeout, proxyPage, missingSubmission

        func apply(to reply: JMAPHTTPResponse) throws -> JMAPHTTPResponse {
            func response(_ status: Int, _ body: Data) -> JMAPHTTPResponse {
                JMAPHTTPResponse(statusCode: status, body: body, finalURL: reply.finalURL)
            }
            switch self {
            case .timeout: throw URLError(.timedOut)
            case .connectionLost: throw URLError(.networkConnectionLost)
            case .offline: throw URLError(.notConnectedToInternet)
            case .badGateway: return response(502, Data())
            case .gatewayTimeout: return response(504, Data())
            case .proxyPage: return response(200, Data("<html>Please sign in</html>".utf8))
            case .missingSubmission:
                let decoded = try JSONDecoder().decode(JMAPResponse.self, from: reply.body)
                let truncated = JMAPResponse(
                    methodResponses: decoded.methodResponses.filter { $0.callID != "sub0" }, sessionState: "s1"
                )
                return try response(200, JSONEncoder().encode(truncated))
            }
        }
    }

    private static func isSubmission(_ request: JMAPRequest) -> Bool {
        request.methodCalls.contains { $0.name == "EmailSubmission/set" }
    }

    private static func connectedBackend(to server: FakeJMAPServer) async throws -> JMAPBackend {
        let backend = JMAPBackend(
            account: FakeJMAPServer.account,
            sessionURL: FakeJMAPServer.sessionURL,
            tokenProvider: StaticJMAPAccessTokenProvider(token: "test-token"),
            transport: FakeJMAPURLProtocol.makeTransport(for: server)
        )
        try await backend.connect()
        return backend
    }

    private static func savedDraft(on backend: JMAPBackend) async throws -> Draft {
        let attachmentID = try await backend.uploadAttachment(
            draftID: "draft-1", data: Data("minutes".utf8), filename: "minutes.txt", mimeType: "text/plain"
        )
        return try await backend.save(draft: Draft(
            id: "draft-1",
            to: [Correspondent(email: "ola@example.net")],
            subject: "Minutes",
            htmlBody: "<p>Attached</p>",
            attachmentIDs: [attachmentID]
        ))
    }

    @Test("a sender that is gone keeps the text but never sends from the account's own address")
    func refusesMissingIdentity() async throws {
        let server = FakeJMAPServer()
        let backend = try await Self.connectedBackend(to: server)
        var draft = try await Self.savedDraft(on: backend)
        draft.identityID = "id-2"
        draft.subject = "Minutes from the team"
        draft = try await backend.save(draft: draft)

        await #expect(throws: DraftValidationError.senderUnavailable) { _ = try await backend.send(draft: draft) }

        #expect(await server.submissions.isEmpty)
        #expect(try await backend.draft(for: #require(draft.remoteID))?.subject == "Minutes from the team")
        // The list is asked for again, so a sender added since connecting works.
        await server.addIdentity(id: "id-2", email: "team@example.org")
        _ = try await backend.send(draft: draft)
        let submission = try #require(await server.submissions.first)
        #expect(submission.arguments["create"]?.objectValue?["send"]?.objectValue?["identityId"] == .string("id-2"))
    }

    private static func from(_ emails: [String: [String: JMAPJSONValue]]) -> [String?] {
        emails.values.map { email in
            guard case .array(let senders) = email["from"] else { return nil }
            return senders.first?.objectValue?["email"]?.stringValue
        }
    }

    /// The identity of the only submission, the sender on its envelope and the sender in the message itself.
    private static func sender(on server: FakeJMAPServer) async -> [String?] {
        let submission = await server.submissions.first?.arguments["create"]?.objectValue?["send"]?.objectValue
        let envelope = submission?["envelope"]?.objectValue?["mailFrom"]?.objectValue?["email"]?.stringValue
        return await [submission?["identityId"]?.stringValue, envelope] + from(server.emails)
    }

    @Test("mail without a chosen sender never goes out from another address than the account's own")
    func refusesForeignIdentity() async throws {
        let server = FakeJMAPServer()
        await server.replaceIdentities([("id-2", "team@example.org"), ("id-3", "sales@example.org")])
        let backend = try await Self.connectedBackend(to: server)
        var draft = try await Self.savedDraft(on: backend)

        #expect(await Self.from(server.emails) == ["kari@example.org"])
        await #expect(throws: DraftValidationError.senderUnavailable) { _ = try await backend.send(draft: draft) }
        #expect(await server.submissions.isEmpty)

        draft.identityID = await backend.fallbackIdentityID()
        let senders = try #require(backend.extensionService(QuickReplySenders.self))
        #expect(senders.fallback?.id == draft.identityID)
        #expect(senders.fallback?.email == "team@example.org")
        #expect(senders.aliases.map(\.id) == ["id-2", "id-3"])
        #expect(try await backend.listAliases().filter(\.isDefault).map(\.id) == ["id-2"])
        _ = try await backend.send(draft: draft)
        #expect(await Self.sender(on: server) == ["id-2", "team@example.org", "team@example.org"])
    }

    @Test("an identity for the account's own address that was added since connecting is used")
    func findsNewOwnIdentity() async throws {
        let server = FakeJMAPServer()
        await server.replaceIdentities([("id-2", "team@example.org")])
        let backend = try await Self.connectedBackend(to: server)
        let draft = try await Self.savedDraft(on: backend)
        await server.addIdentity(id: "id-1", email: "Kari@Example.org")

        _ = try await backend.send(draft: draft)

        #expect(await Self.sender(on: server).first == "id-1")
        #expect(await backend.fallbackIdentityID() == nil)
        #expect(try await backend.listAliases().filter(\.isDefault).map(\.id) == ["id-1"])
    }

    @Test("an identity for the whole domain sends from the account's own address and is not offered itself")
    func usesDomainIdentity() async throws {
        let server = FakeJMAPServer()
        await server.replaceIdentities([("id-2", "team@example.net"), ("id-3", "*@example.net"), ("id-4", "*@example.org")])
        let backend = try await Self.connectedBackend(to: server)
        let draft = try await Self.savedDraft(on: backend)

        #expect(await backend.fallbackIdentityID() == nil)
        #expect(try await backend.listAliases().map(\.id) == ["id-2"])
        let senders = try #require(backend.extensionService(QuickReplySenders.self))
        #expect(senders.fallback == nil)
        #expect(senders.aliases.map(\.email) == ["team@example.net"])
        _ = try await backend.send(draft: draft)

        #expect(await Self.sender(on: server) == ["id-4", "kari@example.org", "kari@example.org"])
    }

    @Test("a draft written from an identity added since connecting keeps that sender")
    func opensNewIdentity() async throws {
        let server = FakeJMAPServer()
        let other = try await Self.connectedBackend(to: server)
        let backend = try await Self.connectedBackend(to: server)
        await server.addIdentity(id: "id-2", email: "team@example.org")
        func draft(_ id: String) -> Draft {
            Draft(id: id, identityID: "id-2", to: [Correspondent(email: "ola@example.net")], subject: "From the team")
        }
        // The other app reads the identities again when it sends, and then writes a draft with the new one.
        _ = try await other.send(draft: draft("sent"))
        let remoteID = try #require(try await other.save(draft: draft("written")).remoteID)

        let opened = try #require(try await backend.draft(for: remoteID, sourceID: FakeJMAPServer.sourceID))

        #expect(opened.identityID == "id-2")
    }

    @Test("a reply lost after the submission reports unknown delivery and keeps the draft", arguments: LostReply.allCases)
    func lostReplyReportsUnknownDelivery(_ lost: LostReply) async throws {
        let server = FakeJMAPServer()
        let backend = try await Self.connectedBackend(to: server)
        let saved = try await Self.savedDraft(on: backend)
        await server.alterReplies { request, reply in
            Self.isSubmission(request) ? try lost.apply(to: reply) : reply
        }

        let error = await #expect(throws: MailBackendError.self) { _ = try await backend.send(draft: saved) }

        guard case .backendSpecific(let message) = error else {
            Issue.record("Expected unknown delivery, got \(String(describing: error))")
            return
        }
        #expect(message.contains("may have been delivered"))
        #expect(message.contains("Check Sent before trying again"))
        #expect(await server.submissions.count == 1)
        // The delivered copy, the saved draft and its attachment all stay available.
        #expect(await server.destroyedIDs.isEmpty)
        #expect(try await backend.draft(for: #require(saved.remoteID)) == saved)
        #expect(try await backend.localDraftAttachments(for: saved).map(\.filename) == ["minutes.txt"])
    }

    @Test(
        "a request that never reached the server stays a retryable network error",
        arguments: [URLError.Code.notConnectedToInternet, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed]
    )
    func undispatchedRequestStaysRetryable(_ code: URLError.Code) async throws {
        let server = FakeJMAPServer()
        let backend = try await Self.connectedBackend(to: server)
        let saved = try await Self.savedDraft(on: backend)
        await server.failRequests { if Self.isSubmission($0) { throw URLError(code) } }

        let error = await #expect(throws: MailBackendError.self) { _ = try await backend.send(draft: saved) }
        #expect(error?.isNetwork == true)
        #expect(await server.submissions.isEmpty)

        await server.failRequests(nil)
        let result = try await backend.send(draft: saved)
        #expect(result.warnings.isEmpty)
        #expect(await server.submissions.count == 1)
    }

    @Test("an explicit rejection stays an ordinary failure and removes the unsent copy")
    func explicitRejectionStaysOrdinaryFailure() async throws {
        let server = FakeJMAPServer()
        let backend = try await Self.connectedBackend(to: server)
        let saved = try await Self.savedDraft(on: backend)
        await server.rejectSubmissions(type: "forbiddenToSend")

        let error = await #expect(throws: MailBackendError.self) { _ = try await backend.send(draft: saved) }

        #expect(error?.localizedDescription.contains("forbiddenToSend") == true)
        #expect(error?.localizedDescription.contains("may have been delivered") == false)
        let destroyed = await server.destroyedIDs
        #expect(destroyed.count == 1)
        #expect(destroyed.first != saved.remoteID)
        #expect(await server.emails.keys.map { $0 } == [saved.remoteID])
    }
}
