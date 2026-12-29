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

@Suite("Gmail settings: vacation, filters, block sender")
struct GmailSettingsTests {
    private static let accountID = "gmail-api:test"
    private static let source = MailSourceID(accountID: accountID, mailboxID: accountID)
    private static let settingsScopes: Set<String> = ["https://mail.google.com/", gmailSettingsBasicScope]

    // MARK: Client

    @Test("client reads and writes the vacation resource with string-encoded times")
    func vacationClient() async throws {
        let executor = SettingsExecutor { _ in
            (200, #"{"enableAutoReply":true,"responseSubject":"Away","startTime":"1700000000000","endTime":1700003600000}"#)
        }
        let client = Self.client(executor)
        let read = try await client.getVacationSettings()
        #expect(read.startTime == 1_700_000_000_000)
        #expect(read.endTime == 1_700_003_600_000)

        _ = try await client.updateVacationSettings(GmailVacationSettings(
            enableAutoReply: true, responseBodyPlainText: "Hi", startTime: 5
        ))
        let requests = await executor.requests()
        #expect(requests[0].httpMethod == "GET")
        #expect(requests[0].url?.path == "/gmail/v1/users/me/settings/vacation")
        #expect(requests[1].httpMethod == "PUT")
        #expect(requests[1].url?.path == "/gmail/v1/users/me/settings/vacation")
        let body = try Self.json(requests[1])
        #expect(body["startTime"] as? String == "5")
        #expect(body["responseBodyPlainText"] as? String == "Hi")
    }

    @Test("client lists, creates and deletes filters")
    func filterClient() async throws {
        let executor = SettingsExecutor { request in
            switch request.httpMethod {
            case "GET": (200, #"{"filter":[{"id":"f1","criteria":{"from":"a@x.com"},"action":{"removeLabelIds":["INBOX"]}}]}"#)
            case "POST": (200, #"{"id":"f2","criteria":{"from":"b@x.com"}}"#)
            default: (204, "")
            }
        }
        let client = Self.client(executor)
        let listed = try await client.listFilters()
        #expect(listed.first?.criteria?.from == "a@x.com")
        let created = try await client.createFilter(GmailFilter(criteria: GmailFilterCriteria(from: "b@x.com")))
        #expect(created.id == "f2")
        try await client.deleteFilter(id: "f2")
        let requests = await executor.requests()
        #expect(requests.map { "\($0.httpMethod ?? "") \($0.url?.path ?? "")" } == [
            "GET /gmail/v1/users/me/settings/filters",
            "POST /gmail/v1/users/me/settings/filters",
            "DELETE /gmail/v1/users/me/settings/filters/f2"
        ])
    }

    /// Seen live on 2026-12-15: an account with no filters gets `204 No Content`
    /// and an empty body, not `{}`. Server rules, saving a rule and Block Sender all
    /// list filters first, so treating that as unreadable broke all three.
    @Test("an account without filters lists none from Gmail's empty 204 reply")
    func emptyFilterList() async throws {
        let executor = SettingsExecutor { _ in (204, "") }
        #expect(try await Self.client(executor).listFilters().isEmpty)
        #expect(try await Self.service(executor).serverRules(for: Self.source).isEmpty)
    }

    // MARK: Vacation mapping

    @Test("maps a server vacation responder to the single Gmail responder")
    func vacationRead() async throws {
        let executor = SettingsExecutor { _ in
            (
                200,
                #"{"enableAutoReply":true,"responseBodyHtml":"<p>Out &amp; about</p><p>Back soon</p>","startTime":"1000","endTime":"2000"}"#
            )
        }
        let responders = try await Self.service(executor).vacationResponderSettings(for: Self.source)
        let responder = try #require(responders.first)
        #expect(responders.count == 1)
        #expect(responder.id == "gmail-vacation")
        #expect(responder.isEnabled)
        #expect(responder.message == "Out & about\nBack soon")
        #expect(responder.schedule.startsAt == Date(timeIntervalSince1970: 1))
        #expect(responder.schedule.endsAt == Date(timeIntervalSince1970: 2))
        #expect(responder.schedule.recurrence == .none)
        #expect(responder.excludedRecipients.isEmpty)
        #expect(responder.replyFrom == nil)
    }

    @Test("plain text wins over HTML when reading")
    func vacationPrefersPlain() async throws {
        let executor = SettingsExecutor { _ in
            (200, #"{"responseBodyPlainText":"Plain","responseBodyHtml":"<b>Html</b>"}"#)
        }
        let responder = try #require(await Self.service(executor).vacationResponderSettings(for: Self.source).first)
        #expect(responder.message == "Plain")
        #expect(responder.isEnabled == false)
    }

    @Test("saving keeps subject and restrictions and clears the HTML body")
    func vacationSave() async throws {
        let executor = SettingsExecutor { request in
            request.httpMethod == "GET"
                ? (
                    200,
                    #"{"enableAutoReply":false,"responseSubject":"Away","responseBodyHtml":"<p>Old</p>","restrictToContacts":true,"restrictToDomain":true}"#
                )
                : (
                    200,
                    #"{"enableAutoReply":true,"responseSubject":"Away","responseBodyPlainText":"New","restrictToContacts":true,"restrictToDomain":true,"startTime":"1000"}"#
                )
        }
        let saved = try await Self.service(executor).saveVacationResponder(
            VacationResponderDraft(
                id: "gmail-vacation", name: "x", isEnabled: true, message: "New",
                startsAt: Date(timeIntervalSince1970: 1)
            ),
            sourceID: Self.source
        )
        #expect(saved.message == "New")
        let requests = await executor.requests()
        #expect(requests.map { $0.httpMethod ?? "" } == ["GET", "PUT"])
        let body = try Self.json(requests[1])
        #expect(body["enableAutoReply"] as? Bool == true)
        #expect(body["responseSubject"] as? String == "Away")
        #expect(body["restrictToContacts"] as? Bool == true)
        #expect(body["restrictToDomain"] as? Bool == true)
        #expect(body["responseBodyPlainText"] as? String == "New")
        #expect(body["responseBodyHtml"] == nil)
        #expect(body["startTime"] as? String == "1000")
        #expect(body["endTime"] == nil)
    }

    @Test("turning the reply off keeps the formatting of text that is unchanged", arguments: [
        "<p>I am <b>away</b></p>", #"<img src='away.png'>"#
    ])
    func vacationKeepsFormatting(html: String) async throws {
        let json = #"{"enableAutoReply":true,"responseBodyHtml":"\#(html)"}"#
        let executor = SettingsExecutor { _ in (200, json) }
        let service = Self.service(executor)
        let shown = try #require(await service.vacationResponderSettings(for: Self.source).first)
        _ = try await service.saveVacationResponder(
            VacationResponderDraft(id: shown.id, name: shown.name, isEnabled: false, message: shown.message),
            sourceID: Self.source
        )
        let body = try Self.json(#require(await executor.requests().last))
        #expect(body["enableAutoReply"] as? Bool == false)
        #expect(body["responseBodyHtml"] as? String == html)
        #expect(body["responseBodyPlainText"] == nil)
    }

    @Test("Gmail stores a subject and dates but no weekday repeats or skipped recipients")
    func gmailAutoReplyFeatures() {
        #expect(Self.service(SettingsExecutor { _ in (200, "{}") }).autoReplyFeatures == [.subject, .schedule])
    }

    @Test("reads the subject, and treats an empty or missing one as nil")
    func vacationReadSubject() async throws {
        for (json, expected) in [
            (#"{"responseSubject":"Away","responseBodyPlainText":"Hi"}"#, "Away"),
            (#"{"responseSubject":"","responseBodyPlainText":"Hi"}"#, nil),
            (#"{"responseBodyPlainText":"Hi"}"#, nil)
        ] as [(String, String?)] {
            let executor = SettingsExecutor { _ in (200, json) }
            let responder = try #require(await Self.service(executor).vacationResponderSettings(for: Self.source).first)
            #expect(responder.subject == expected)
        }
    }

    @Test("saving writes the draft subject, keeps the old one when nil, and clears it when empty")
    func vacationSaveSubject() async throws {
        for (draftSubject, expected) in [("Out of office", "Out of office"), (nil, "Away"), ("", "")] as [(String?, String)] {
            let executor = SettingsExecutor { request in
                request.httpMethod == "GET"
                    ? (200, #"{"responseSubject":"Away","responseBodyPlainText":"Old"}"#)
                    : (200, #"{"responseSubject":"\#(expected)","responseBodyPlainText":"New"}"#)
            }
            let saved = try await Self.service(executor).saveVacationResponder(
                VacationResponderDraft(
                    id: "gmail-vacation", name: "x", isEnabled: true, message: "New", subject: draftSubject
                ),
                sourceID: Self.source
            )
            let body = try Self.json(#require(await executor.requests().last))
            #expect(body["responseSubject"] as? String == expected)
            #expect(saved.subject == (expected.isEmpty ? nil : expected))
        }
    }

    @Test("unsupported vacation options are rejected before any request")
    func vacationRejects() async throws {
        let executor = SettingsExecutor { _ in (200, "{}") }
        let service = Self.service(executor)
        let weekly = VacationResponderDraft(
            name: "x", isEnabled: true, message: "m", recurrence: .weekly(days: [.monday])
        )
        let excluded = VacationResponderDraft(name: "x", isEnabled: true, message: "m", excludedRecipients: ["a@b.co"])
        let from = VacationResponderDraft(
            name: "x", isEnabled: true, message: "m", replyFrom: Correspondent(email: "a@b.co")
        )
        for draft in [weekly, excluded, from] {
            await #expect(throws: GmailSettingsError.unsupportedVacationOption) {
                try await service.saveVacationResponder(draft, sourceID: Self.source)
            }
        }
        #expect(await executor.requests().isEmpty)
    }

    @Test("deleting turns the responder off and keeps its content")
    func vacationDelete() async throws {
        let executor = SettingsExecutor { _ in (200, #"{"enableAutoReply":true,"responseBodyPlainText":"Hi"}"#) }
        try await Self.service(executor).deleteVacationResponder(id: "gmail-vacation", sourceID: Self.source)
        let body = try Self.json(#require(await executor.requests().last))
        #expect(body["enableAutoReply"] as? Bool == false)
        #expect(body["responseBodyPlainText"] as? String == "Hi")
    }

    @Test("the counter cannot be reset")
    func counterUnsupported() async {
        let service = Self.service(SettingsExecutor { _ in (200, "{}") })
        do {
            try await service.resetVacationResponderCounter(id: "gmail-vacation", sourceID: Self.source)
            Issue.record("expected an error")
        } catch MailBackendError.notSupported(let capability) {
            #expect(capability == .autoReply)
        } catch {
            Issue.record("unexpected error \(error)")
        }
    }

    // MARK: Filter mapping

    @Test("maps filters to rules")
    func filterToRule() {
        let rule = GmailSettingsService.rule(from: GmailFilter(
            id: "f1",
            criteria: GmailFilterCriteria(
                from: "boss@x.com", to: "me@x.com", subject: "Report", query: "has:drive",
                negatedQuery: "spam", hasAttachment: true, size: 100, sizeComparison: "larger"
            ),
            action: GmailFilterAction(addLabelIds: ["Label_1"], removeLabelIds: ["INBOX", "UNREAD"], forward: "f@x.com")
        ))
        #expect(rule.id == "f1")
        #expect(rule.name == "From: boss@x.com")
        #expect(rule.isEnabled)
        #expect(rule.conditions == [
            .senderContains("boss@x.com"), .recipientContains("me@x.com"), .subjectContains("Report"),
            .hasAttachment, .providerPredicate("has:drive"), .providerPredicate("-(spam)"),
            .providerPredicate("larger:100")
        ])
        #expect(rule.actions == [.moveToFolder(id: "Label_1"), .markRead, .forward(to: "f@x.com")])
    }

    @Test("maps simple label actions")
    func actionMapping() {
        func actions(add: [String], remove: [String]) -> [ServerRuleAction] {
            GmailSettingsService.rule(from: GmailFilter(
                id: "f", criteria: GmailFilterCriteria(from: "a"),
                action: GmailFilterAction(addLabelIds: add, removeLabelIds: remove)
            )).actions
        }
        #expect(actions(add: [], remove: ["INBOX"]) == [.archive])
        #expect(actions(add: ["UNREAD", "STARRED", "TRASH"], remove: []) == [.markUnread, .flag, .delete])
        #expect(actions(add: ["IMPORTANT"], remove: ["CATEGORY_PROMOTIONS"]) == [
            .providerAction("Add label: IMPORTANT"), .providerAction("Remove label: CATEGORY_PROMOTIONS")
        ])
        #expect(actions(add: ["Label_1", "Label_2"], remove: ["INBOX"]) == [
            .archive, .providerAction("Add label: Label_1"), .providerAction("Add label: Label_2")
        ])
    }

    @Test("maps rules back to filters, including unknown provider actions")
    func ruleToFilter() throws {
        let rule = ServerRule(
            id: "x", name: "n", isEnabled: true,
            conditions: [
                .senderContains("a@x.com"), .senderContains("b@x.com"), .subjectContains("Hi"),
                .hasAttachment, .isUnread, .providerPredicate("older_than:1y")
            ],
            actions: [
                .moveToFolder(id: "Label_9"), .markRead, .flag, .forward(to: "f@x.com"),
                .providerAction("Add label: IMPORTANT"), .providerAction("Remove label: CATEGORY_SOCIAL")
            ]
        )
        let filter = try GmailSettingsService.filter(from: rule)
        #expect(filter.criteria?.from == "a@x.com")
        #expect(filter.criteria?.subject == "Hi")
        #expect(filter.criteria?.hasAttachment == true)
        #expect(filter.criteria?.query == "from:(b@x.com) is:unread older_than:1y")
        #expect(filter.action?.addLabelIds == ["Label_9", "STARRED", "IMPORTANT"])
        #expect(filter.action?.removeLabelIds == ["INBOX", "UNREAD", "CATEGORY_SOCIAL"])
        #expect(filter.action?.forward == "f@x.com")
    }

    @Test("moving to the synthetic All Mail folder archives instead of adding a label")
    func moveToAllMailArchives() throws {
        let rule = ServerRule(
            id: "", name: "n", isEnabled: true,
            conditions: [.senderContains("a@x.com")], actions: [.moveToFolder(id: "ALL_MAIL")]
        )
        let filter = try GmailSettingsService.filter(from: rule)
        #expect(filter.action?.addLabelIds == nil)
        #expect(filter.action?.removeLabelIds == ["INBOX"])
    }

    @Test("a rule with an unknown provider action is rejected")
    func unknownProviderAction() {
        let rule = ServerRule(
            id: "x", name: "n", isEnabled: true,
            conditions: [.senderContains("a")], actions: [.providerAction("Do magic")]
        )
        #expect(throws: GmailSettingsError.unsupportedRuleAction("Do magic")) {
            try GmailSettingsService.filter(from: rule)
        }
    }

    @Test("provider actions round-trip unchanged")
    func providerActionRoundTrip() throws {
        let original = GmailFilter(
            id: "f", criteria: GmailFilterCriteria(from: "a@x.com"),
            action: GmailFilterAction(addLabelIds: ["IMPORTANT"], removeLabelIds: ["CATEGORY_UPDATES"])
        )
        let back = try GmailSettingsService.filter(from: GmailSettingsService.rule(from: original))
        #expect(back.hasSameContent(as: original))
    }

    // MARK: Rule saving

    @Test("saving an existing rule creates the new filter before deleting the old one")
    func saveOrdering() async throws {
        let executor = SettingsExecutor { request in
            switch request.httpMethod {
            case "GET": (200, #"{"filter":[{"id":"old","criteria":{"from":"a@x.com"},"action":{"removeLabelIds":["INBOX"]}}]}"#)
            case "POST": (200, #"{"id":"new","criteria":{"from":"b@x.com"},"action":{"removeLabelIds":["INBOX"]}}"#)
            default: (204, "")
            }
        }
        let saved = try await Self.service(executor).saveServerRule(
            ServerRule(id: "old", name: "n", isEnabled: true, conditions: [.senderContains("b@x.com")], actions: [.archive]),
            sourceID: Self.source
        )
        #expect(saved.id == "new")
        let requests = await executor.requests()
        #expect(requests.map { $0.httpMethod ?? "" } == ["GET", "POST", "DELETE"])
        #expect(requests[2].url?.path.hasSuffix("/filters/old") == true)
    }

    @Test("a failed create keeps the old rule")
    func saveKeepsOldOnFailure() async throws {
        let executor = SettingsExecutor { request in
            switch request.httpMethod {
            case "GET": (200, #"{"filter":[{"id":"old","criteria":{"from":"a@x.com"},"action":{"removeLabelIds":["INBOX"]}}]}"#)
            case "POST": (400, "{}")
            default: (204, "")
            }
        }
        await #expect(throws: (any Error).self) {
            try await Self.service(executor).saveServerRule(
                ServerRule(id: "old", name: "n", isEnabled: true, conditions: [.senderContains("b@x.com")], actions: [.archive]),
                sourceID: Self.source
            )
        }
        #expect(await executor.requests().map { $0.httpMethod ?? "" } == ["GET", "POST"])
    }

    @Test("a brand-new rule is created without a delete, and an unchanged rule is a no-op")
    func saveNewAndUnchanged() async throws {
        let executor = SettingsExecutor { request in
            switch request.httpMethod {
            case "GET": (200, #"{"filter":[{"id":"f1","criteria":{"from":"a@x.com"},"action":{"removeLabelIds":["INBOX"]}}]}"#)
            default: (200, #"{"id":"f2","criteria":{"from":"c@x.com"},"action":{"removeLabelIds":["INBOX"]}}"#)
            }
        }
        let service = Self.service(executor)
        _ = try await service.saveServerRule(
            ServerRule(id: "tmp", name: "n", isEnabled: true, conditions: [.senderContains("c@x.com")], actions: [.archive]),
            sourceID: Self.source
        )
        let unchanged = try await service.saveServerRule(
            ServerRule(id: "f1", name: "n", isEnabled: true, conditions: [.senderContains("a@x.com")], actions: [.archive]),
            sourceID: Self.source
        )
        #expect(unchanged.id == "f1")
        #expect(await executor.requests().map { $0.httpMethod ?? "" } == ["GET", "POST", "GET"])
    }

    @Test("saving a listed rule unchanged is a no-op even with Gmail-only criteria or reordered labels")
    func saveUnchangedCanonicalIsNoOp() async throws {
        let executor = SettingsExecutor { _ in
            (
                200,
                #"{"filter":[{"id":"f1","criteria":{"from":"a@x.com","negatedQuery":"spam","size":100,"sizeComparison":"larger","excludeChats":true},"action":{"addLabelIds":["Label_1","STARRED","Label_2"],"removeLabelIds":["UNREAD"]}}]}"#
            )
        }
        let service = Self.service(executor)
        let rule = try #require(try await service.serverRules(for: Self.source).first)
        let saved = try await service.saveServerRule(rule, sourceID: Self.source)
        #expect(saved.id == "f1")
        #expect(await executor.requests().map { $0.httpMethod ?? "" } == ["GET", "GET"])
    }

    @Test("when the old filter cannot be deleted, the new one is removed again and the save fails")
    func saveRollsBackWhenDeleteFails() async throws {
        let executor = SettingsExecutor { request in
            let path = request.url?.path ?? ""
            switch request.httpMethod {
            case "GET": return (
                    200,
                    #"{"filter":[{"id":"old","criteria":{"from":"a@x.com"},"action":{"removeLabelIds":["INBOX"]}}]}"#
                )
            case "POST": return (200, #"{"id":"new","criteria":{"from":"b@x.com"},"action":{"removeLabelIds":["INBOX"]}}"#)
            default: return path.hasSuffix("/old") ? (500, "{}") : (204, "")
            }
        }
        await #expect(throws: (any Error).self) {
            try await Self.service(executor).saveServerRule(
                ServerRule(id: "old", name: "n", isEnabled: true, conditions: [.senderContains("b@x.com")], actions: [.archive]),
                sourceID: Self.source
            )
        }
        let requests = await executor.requests()
        // The transport retries the 5xx delete itself before the service rolls back.
        #expect(requests.map { "\($0.httpMethod ?? "") \($0.url?.lastPathComponent ?? "")" } == [
            "GET filters", "POST filters", "DELETE old", "DELETE old", "DELETE old", "DELETE new"
        ])
    }

    @Test("sender addresses that would change a Gmail search are refused before any request")
    func blockSenderRejectsSearchSyntax() async {
        let executor = SettingsExecutor { _ in (200, "{}") }
        let service = Self.service(executor)
        for address in ["a@x.com OR from:b@y.com", "{a@x.com", "a(b)@x.com", "\"a\"@x.com", "no-at-sign", "a@b@c", "@x.com"] {
            await #expect(throws: GmailSettingsError.invalidSenderAddress) { try await service.blockSender(email: address) }
        }
        #expect(await executor.requests().isEmpty)
    }

    @Test("Gmail filters work with labels, but have neither names nor an on/off state")
    func gmailRuleFeatures() {
        #expect(Self.service(SettingsExecutor { _ in (200, "{}") }).ruleFeatures == [.labels])
    }

    @Test("disabled rules, empty rules and reordering are refused")
    func refusals() async {
        let service = Self.service(SettingsExecutor { _ in (200, "{}") })
        await #expect(throws: GmailSettingsError.filtersCannotBeDisabled) {
            try await service.saveServerRule(
                ServerRule(id: "x", name: "n", isEnabled: false, conditions: [.hasAttachment], actions: [.archive]),
                sourceID: Self.source
            )
        }
        await #expect(throws: GmailSettingsError.filterNeedsConditionAndAction) {
            try await service.saveServerRule(
                ServerRule(id: "x", name: "n", isEnabled: true, conditions: [], actions: [.archive]),
                sourceID: Self.source
            )
        }
        await #expect(throws: GmailSettingsError.filtersHaveNoOrder) {
            try await service.reorderServerRules(ids: ["a", "b"], sourceID: Self.source)
        }
    }

    // MARK: Block sender

    @Test("block sender creates a filter that moves new mail to Trash")
    func blockSender() async throws {
        // An account without filters gets `204 No Content`, as Gmail answers.
        let executor = SettingsExecutor { request in
            request.httpMethod == "GET" ? (204, "") : (200, #"{"id":"b1"}"#)
        }
        try await Self.service(executor).blockSender(email: " spam@x.com ")
        let requests = await executor.requests()
        #expect(requests.map { $0.httpMethod ?? "" } == ["GET", "POST"])
        let body = try Self.json(requests[1])
        #expect((body["criteria"] as? [String: Any])?["from"] as? String == "spam@x.com")
        let action = try #require(body["action"] as? [String: Any])
        // Gmail rejects SPAM in a filter ("Invalid label SPAM in AddLabelIds").
        #expect(action["addLabelIds"] as? [String] == ["TRASH"])
        #expect(action["removeLabelIds"] as? [String] == ["INBOX"])
    }

    @Test("blocking an already blocked sender creates nothing", arguments: [
        // Gmail leaves out the Inbox when it lists a filter that moves mail to Trash.
        #"{"addLabelIds":["TRASH"]}"#,
        #"{"addLabelIds":["TRASH"],"removeLabelIds":["INBOX"]}"#
    ])
    func blockSenderIdempotent(storedAction: String) async throws {
        let executor = SettingsExecutor { _ in
            (200, #"{"filter":[{"id":"b1","criteria":{"from":"spam@x.com"},"action":\#(storedAction)}]}"#)
        }
        try await Self.service(executor).blockSender(email: "spam@x.com")
        #expect(await executor.requests().map { $0.httpMethod ?? "" } == ["GET"])
    }

    // MARK: Consent

    @Test("writes without the settings scope ask for consent and send nothing")
    func missingScope() async throws {
        let executor = SettingsExecutor { _ in (200, "{}") }
        let service = Self.service(executor, scopes: ["https://mail.google.com/"])
        let expected = AccountPermissionRequiredError(kind: .mailSettings, accountID: Self.accountID)
        await #expect(throws: expected) {
            try await service.saveVacationResponder(
                VacationResponderDraft(name: "x", isEnabled: true, message: "m"), sourceID: Self.source
            )
        }
        await #expect(throws: expected) { try await service.deleteVacationResponder(id: "i", sourceID: Self.source) }
        await #expect(throws: expected) {
            try await service.saveServerRule(
                ServerRule(id: "x", name: "n", isEnabled: true, conditions: [.hasAttachment], actions: [.archive]),
                sourceID: Self.source
            )
        }
        await #expect(throws: expected) { try await service.deleteServerRule(id: "i", sourceID: Self.source) }
        await #expect(throws: expected) { try await service.blockSender(email: "a@x.com") }
        #expect(await executor.requests().isEmpty)
    }

    @Test("a 403 insufficient-scope response maps to the consent error")
    func insufficientScopeResponse() async throws {
        let executor = SettingsExecutor { _ in
            (403, #"{"error":{"code":403,"status":"PERMISSION_DENIED","errors":[{"reason":"insufficientPermissions"}]}}"#)
        }
        let expected = AccountPermissionRequiredError(kind: .mailSettings, accountID: Self.accountID)
        let service = Self.service(executor)
        await #expect(throws: expected) { try await service.vacationResponderSettings(for: Self.source) }
        await #expect(throws: expected) { try await service.serverRules(for: Self.source) }
        await #expect(throws: expected) { try await service.blockSender(email: "a@x.com") }
    }

    @Test("a scope granted after launch is honoured without recreating the service")
    func laterGrant() async throws {
        let scopes = ScopeBox(["https://mail.google.com/"])
        let executor = SettingsExecutor { _ in (200, "{}") }
        let service = GmailSettingsService(accountID: Self.accountID, client: Self.client(executor)) { await scopes.value }
        await #expect(throws: AccountPermissionRequiredError.self) { try await service.deleteServerRule(
            id: "f",
            sourceID: Self.source
        ) }
        await scopes.set(Self.settingsScopes)
        try await service.deleteServerRule(id: "f", sourceID: Self.source)
        #expect(await executor.requests().count == 1)
    }

    // MARK: Backend wiring

    @Test("a connected backend advertises settings capabilities and exposes the services")
    func backendWiring() async throws {
        let executor = SettingsExecutor { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/profile") { return (200, #"{"emailAddress":"me@x.com","historyId":"1"}"#) }
            if path.hasSuffix("/labels") { return (200, #"{"labels":[{"id":"INBOX","name":"INBOX","type":"system"}]}"#) }
            if path.hasSuffix("/filters") { return (200, "{}") }
            return (200, "{}")
        }
        let account = BrevAccount(
            id: Self.accountID, displayName: "Me", emailAddress: "me@x.com",
            backendIdentifier: BrevAccount.gmailAPIBackendIdentifier,
            backendDisplayName: BrevAccount.gmailAPIBackendDisplayName
        )
        let transport = GmailAPITransport(accessTokenProvider: StubToken(), httpExecutor: executor)
        let scopes = ScopeBox(["https://mail.google.com/"])
        let backend = GmailAPIBackend(
            account: account, transport: transport, store: InMemoryGmailAccountStore(),
            client: GmailAPIClient(transport: transport),
            grantedScopes: ["https://mail.google.com/"],
            grantedScopesProvider: { await scopes.value }
        )
        #expect(backend.extensionService(AutoReplyManaging.self) == nil)
        try await backend.connect()

        for capability: BackendCapabilities in [.autoReply, .serverRules, .blockSender, .junkAPI] {
            #expect(backend.capabilities.contains(capability))
        }
        #expect(backend.extensionService(AutoReplyManaging.self) != nil)
        #expect(backend.extensionService(ServerRuleManaging.self) != nil)

        await #expect(throws: AccountPermissionRequiredError(kind: .mailSettings, accountID: Self.accountID)) {
            try await backend.blockSender(email: "a@x.com")
        }
        await scopes.set(Self.settingsScopes)
        try await backend.blockSender(email: "a@x.com", sourceID: Self.source)
    }

    @Test("blocking through the backend also moves the sender's current Inbox mail to Spam")
    func backendBlockMovesInboxMail() async throws {
        let executor = SettingsExecutor { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/profile") { return (200, #"{"emailAddress":"me@x.com","historyId":"1"}"#) }
            if path.hasSuffix("/labels") { return (200, #"{"labels":[{"id":"INBOX","name":"INBOX","type":"system"}]}"#) }
            if path.hasSuffix("/filters") { return (200, request.httpMethod == "GET" ? "{}" : #"{"id":"b1"}"#) }
            if path.hasSuffix("/messages"), request.url?.query?.contains("from") == true {
                return (200, #"{"messages":[{"id":"m1","threadId":"t1"}]}"#)
            }
            return (200, "{}")
        }
        let transport = GmailAPITransport(accessTokenProvider: StubToken(), httpExecutor: executor)
        let backend = GmailAPIBackend(
            account: BrevAccount(
                id: Self.accountID, displayName: "Me", emailAddress: "me@x.com",
                backendIdentifier: BrevAccount.gmailAPIBackendIdentifier,
                backendDisplayName: BrevAccount.gmailAPIBackendDisplayName
            ),
            transport: transport, store: InMemoryGmailAccountStore(),
            client: GmailAPIClient(transport: transport),
            grantedScopes: Self.settingsScopes
        )
        try await backend.connect()
        try await backend.blockSender(email: "spam@x.com")

        let requests = await executor.requests()
        let search = try #require(requests.first { $0.url?.query?.contains("from") == true })
        let searchURL = try #require(search.url)
        let query = try #require(URLComponents(url: searchURL, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(query.first { $0.name == "q" }?.value == "from:spam@x.com")
        #expect(query.first { $0.name == "labelIds" }?.value == "INBOX")
        let modify = try #require(requests.first { $0.url?.path.hasSuffix("/messages/batchModify") == true })
        let body = try Self.json(modify)
        #expect(body["ids"] as? [String] == ["m1"])
        #expect(body["addLabelIds"] as? [String] == ["SPAM"])
        #expect(body["removeLabelIds"] as? [String] == ["INBOX"])
    }

    @Test("after incremental consent the restored backend uses the new grant and token without a restart")
    func connectorPicksUpNewGrant() async throws {
        let executor = SettingsExecutor { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/profile") { return (200, #"{"emailAddress":"me@x.com","historyId":"1"}"#) }
            if path.hasSuffix("/labels") { return (200, #"{"labels":[{"id":"INBOX","name":"INBOX","type":"system"}]}"#) }
            return (200, #"{"id":"b1"}"#)
        }
        let configurations = InMemoryGmailAccountConfigurationStore()
        let tokens = SettingsTokenStore()
        let connector = GmailAccountConnector(
            configurationStore: configurations,
            tokenStore: tokens,
            storeFactory: { _ in InMemoryGmailAccountStore() },
            transportFactory: { _, tokenProvider in
                GmailAPITransport(accessTokenProvider: tokenProvider, httpExecutor: executor)
            },
            clientFactory: { _, transport in (transport as? GmailAPITransport).map { GmailAPIClient(transport: $0) } },
            refresher: OAuthTokenRefresher(tokenStore: tokens),
            platform: .macOS
        )
        let accountID = "gmail-api:subject-1"
        try await configurations.setConfiguration(GoogleOAuthAccountConfiguration(
            subject: "subject-1", email: "me@x.com", grantedScopes: ["openid", "email", "https://mail.google.com/"],
            platform: .macOS, providerMode: .gmailAPI
        ))
        await tokens.setToken(Token(accessToken: "old", refreshToken: "r", expiresAt: .distantFuture), for: accountID)
        let account = BrevAccount(
            id: accountID, displayName: "Me", emailAddress: "me@x.com",
            backendIdentifier: BrevAccount.gmailAPIBackendIdentifier,
            backendDisplayName: BrevAccount.gmailAPIBackendDisplayName
        )
        let backend = try #require(try await connector.restore(account)).backend

        await #expect(throws: AccountPermissionRequiredError.self) { try await backend.blockSender(email: "a@x.com") }

        _ = try await connector.enablePIMFeature(
            accountID: accountID,
            additionalScopes: [gmailSettingsBasicScope],
            authorize: { scopes in
                GoogleOAuthResult(
                    accessToken: "new", refreshToken: "r2", email: "me@x.com", expiresAt: .distantFuture,
                    subject: "subject-1", grantedScopes: scopes
                )
            }
        )
        try await backend.blockSender(email: "a@x.com")
        let created = try #require(await executor.requests()
            .last { $0.httpMethod == "POST" && $0.url?.path.hasSuffix("/filters") == true })
        #expect(created.value(forHTTPHeaderField: "Authorization") == "Bearer new")
    }

    // MARK: Helpers

    private static func client(_ executor: SettingsExecutor) -> GmailAPIClient {
        GmailAPIClient(transport: GmailAPITransport(accessTokenProvider: StubToken(), httpExecutor: executor))
    }

    private static func service(
        _ executor: SettingsExecutor,
        scopes: Set<String> = settingsScopes
    ) -> GmailSettingsService {
        GmailSettingsService(accountID: accountID, client: client(executor)) { scopes }
    }

    private static func json(_ request: URLRequest) throws -> [String: Any] {
        let body = try #require(request.httpBody)
        return try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
    }
}

private actor SettingsTokenStore: TokenStore {
    var values: [String: Token] = [:]
    func token(for accountID: String) -> Token? { values[accountID] }
    func setToken(_ token: Token, for accountID: String) { values[accountID] = token }
    func clearToken(for accountID: String) { values[accountID] = nil }
}

private struct StubToken: GmailAccessTokenProvider {
    func accessToken() async throws -> String { "token" }
}

private actor ScopeBox {
    private(set) var value: Set<String>
    init(_ value: Set<String>) { self.value = value }
    func set(_ value: Set<String>) { self.value = value }
}

private actor SettingsExecutor: GmailAPIHTTPExecutor {
    private var recorded: [URLRequest] = []
    private let respond: @Sendable (URLRequest) -> (Int, String)

    init(respond: @escaping @Sendable (URLRequest) -> (Int, String)) { self.respond = respond }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        recorded.append(request)
        let (status, body) = respond(request)
        let response = HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: nil,
            headerFields: ["Content-Type": "application/json"]
        )!
        return (Data(body.utf8), response)
    }

    func requests() -> [URLRequest] { recorded }
}
