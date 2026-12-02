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
@testable import BrevMail
import Foundation
import Testing

@Suite("BrevHandoffActivity")
struct BrevHandoffActivityTests {
    @Test("View-message activity round-trips with expected NSUserActivity properties")
    func viewMessageRoundTrip() {
        let payload = HandoffViewMessagePayload(
            accountID: "imap:henrik@example.org",
            folderID: "INBOX",
            messageID: "uid-42",
            threadID: "thread-9",
            subject: "Design review notes"
        )

        let activity = BrevHandoffActivity.makeUserActivity(for: payload)

        #expect(activity.activityType == BrevHandoffActivity.viewMessageType)
        #expect(activity.isEligibleForHandoff)
        #expect(!activity.isEligibleForSearch)
        #expect(!activity.isEligibleForPublicIndexing)
        #expect(activity.title == "Design review notes")
        #expect(activity.requiredUserInfoKeys?.contains("accountID") == true)
        #expect(activity.requiredUserInfoKeys?.contains("folderID") == true)
        #expect(activity.requiredUserInfoKeys?.contains("messageID") == true)
        #expect(BrevHandoffActivity.viewMessagePayload(from: activity) == payload)
        #expect(BrevHandoffActivity.composePayload(from: activity) == nil)
    }

    @Test("Compose activity round-trips and never writes credential keys")
    func composeRoundTripAndZeroCredentials() {
        let payload = HandoffComposePayload(
            accountID: "gmail:henrik@example.org",
            to: ["alice@example.org"],
            cc: ["bob@example.org"],
            bcc: ["archive@example.org"],
            subject: "Re: Release plan",
            body: "Sounds good — let's ship on Thursday.",
            replyToMessageID: "<parent-7@example.org>",
            threadID: "thread-77"
        )

        let activity = BrevHandoffActivity.makeUserActivity(for: payload)

        #expect(activity.activityType == BrevHandoffActivity.composeType)
        #expect(activity.isEligibleForHandoff)
        #expect(!activity.isEligibleForSearch)
        #expect(!activity.isEligibleForPublicIndexing)
        #expect(activity.title == "Re: Release plan")

        let keys = Set((activity.userInfo?.keys.compactMap { $0 as? String }) ?? [])
        let allowedKeys: Set<String> = [
            "version", "accountID", "to", "cc", "bcc", "subject", "body", "replyToMessageID", "threadID"
        ]
        #expect(keys.isSubset(of: allowedKeys))
        #expect(activity.requiredUserInfoKeys == keys)
        #expect(BrevHandoffActivity.composePayload(from: activity) == payload)
        #expect(BrevHandoffActivity.viewMessagePayload(from: activity) == nil)
    }

    @Test("Oversized compose payloads are bounded on encode and rejected on decode")
    func oversizedPayloadsBoundedAndRejected() {
        let hugeBody = String(repeating: "a", count: BrevHandoffActivity.maxBodyUTF8Bytes + 4096)
        let hugeSubject = String(repeating: "s", count: BrevHandoffActivity.maxSubjectUTF8Bytes + 200)
        let manyRecipients = (1 ... (BrevHandoffActivity.maxRecipientCount + 10)).map { "user\($0)@example.org" }

        let encoded = BrevHandoffActivity.makeUserActivity(
            for: HandoffComposePayload(
                accountID: "imap:henrik@example.org",
                to: manyRecipients,
                subject: hugeSubject,
                body: hugeBody
            )
        )
        let decoded = BrevHandoffActivity.composePayload(from: encoded)
        #expect(decoded != nil)
        #expect((decoded?.body.utf8.count ?? Int.max) <= BrevHandoffActivity.maxBodyUTF8Bytes)
        #expect((decoded?.subject.utf8.count ?? Int.max) <= BrevHandoffActivity.maxSubjectUTF8Bytes)
        #expect((decoded?.to.count ?? Int.max) == BrevHandoffActivity.maxRecipientCount)

        let rawOversized = NSUserActivity(activityType: BrevHandoffActivity.composeType)
        rawOversized.userInfo = [
            "version": 1,
            "accountID": "imap:henrik@example.org",
            "body": hugeBody
        ]
        #expect(BrevHandoffActivity.composePayload(from: rawOversized) == nil)

        let rawTooManyRecipients = NSUserActivity(activityType: BrevHandoffActivity.composeType)
        rawTooManyRecipients.userInfo = [
            "version": 1,
            "accountID": "imap:henrik@example.org",
            "to": manyRecipients
        ]
        #expect(BrevHandoffActivity.composePayload(from: rawTooManyRecipients) == nil)
    }

    @Test("Malformed activities and payloads containing credential keys are rejected")
    func malformedAndCredentialBearingPayloadsRejected() {
        let missingMessage = NSUserActivity(activityType: BrevHandoffActivity.viewMessageType)
        missingMessage.userInfo = ["version": 1, "accountID": "a", "folderID": "INBOX"]
        #expect(BrevHandoffActivity.viewMessagePayload(from: missingMessage) == nil)

        let wrongVersion = NSUserActivity(activityType: BrevHandoffActivity.viewMessageType)
        wrongVersion.userInfo = ["version": 99, "accountID": "a", "folderID": "INBOX", "messageID": "1"]
        #expect(BrevHandoffActivity.viewMessagePayload(from: wrongVersion) == nil)

        let wrongType = NSUserActivity(activityType: BrevHandoffActivity.composeType)
        wrongType.userInfo = ["version": 1, "accountID": "a", "to": 123]
        #expect(BrevHandoffActivity.composePayload(from: wrongType) == nil)

        for forbiddenKey in ["password", "token", "accessToken", "refreshToken", "apiKey", "authorization"] {
            let credentialPayload = NSUserActivity(activityType: BrevHandoffActivity.composeType)
            credentialPayload.userInfo = [
                "version": 1,
                "accountID": "imap:henrik@example.org",
                forbiddenKey: "sensitive-value"
            ]
            #expect(BrevHandoffActivity.composePayload(from: credentialPayload) == nil)
        }
    }

    @Test("Handoff advertising is disabled in mock/demo mode")
    func mockModeDisablesAdvertising() {
        #expect(!BrevHandoffActivity.isAdvertisingAllowed(environment: ["BREV_USE_MOCK": "1"]))
        #expect(!BrevHandoffActivity.isAdvertisingAllowed(
            accountBackendIdentifier: BrevAccount.demoBackendIdentifier,
            environment: [:]
        ))
        #expect(BrevHandoffActivity.isAdvertisingAllowed(
            accountBackendIdentifier: BrevAccount.imapSMTPBackendIdentifier,
            environment: ["BREV_USE_MOCK": "0"]
        ))
    }

    @Test("Compose Handoff routing requires a matching local account")
    func composeRoutingValidatesLocalAccount() {
        let account = BrevAccount(id: "acct-1", displayName: "Work", emailAddress: "work@example.org")
        let mailbox = Mailbox(id: "mb-1", email: "work@example.org", displayName: "Work")
        let section = MailSourceSection(
            id: MailSourceID(accountID: account.id, mailboxID: mailbox.id),
            account: account,
            mailbox: mailbox,
            folders: []
        )

        let payload = HandoffComposePayload(
            accountID: "acct-1",
            to: ["alice@example.org"],
            cc: ["bob@example.org"],
            bcc: [],
            subject: "Handoff test",
            body: "Draft body"
        )
        let route = MailActivityRoutingPolicy.resolveComposeRoute(
            payload: payload,
            availableAccountIDs: ["acct-1"],
            visibleSections: [section]
        )
        #expect(route == MailActivityComposeRoute(
            sourceID: section.id,
            target: .prefill(ComposePrefill(
                to: ["alice@example.org"],
                cc: ["bob@example.org"],
                bcc: [],
                subject: "Handoff test",
                bodyText: "Draft body"
            ))
        ))

        let unknownAccountRoute = MailActivityRoutingPolicy.resolveComposeRoute(
            payload: HandoffComposePayload(accountID: "missing-account", subject: "Nope"),
            availableAccountIDs: ["acct-1"],
            visibleSections: [section]
        )
        #expect(unknownAccountRoute == nil)

        // An account present locally but excluded from the active profile must not
        // fall back to another visible account.
        let hiddenByProfileRoute = MailActivityRoutingPolicy.resolveComposeRoute(
            payload: payload,
            availableAccountIDs: ["acct-1"],
            visibleSections: []
        )
        #expect(hiddenByProfileRoute == nil)
    }

    @Test("Compose Handoff preserves reply threading via restored Draft")
    func composeRoutingPreservesReplyThreading() {
        let account = BrevAccount(id: "acct-1", displayName: "Work", emailAddress: "work@example.org")
        let mailbox = Mailbox(id: "mb-1", email: "work@example.org", displayName: "Work")
        let section = MailSourceSection(
            id: MailSourceID(accountID: account.id, mailboxID: mailbox.id),
            account: account,
            mailbox: mailbox,
            folders: []
        )

        let replyPayload = HandoffComposePayload(
            accountID: "acct-1",
            to: ["alice@example.org"],
            cc: ["bob@example.org"],
            bcc: [],
            subject: "Re: Release plan",
            body: "Continuing reply on iPhone.",
            replyToMessageID: "<orig-42@example.org>",
            threadID: "thread-42"
        )

        let route = MailActivityRoutingPolicy.resolveComposeRoute(
            payload: replyPayload,
            availableAccountIDs: ["acct-1"],
            visibleSections: [section],
            draftID: "handoff-draft-1"
        )
        guard case .replyDraft(let draft) = route?.target else {
            Issue.record("Expected reply Handoff payload to resolve to .replyDraft")
            return
        }
        #expect(route?.sourceID == section.id)
        #expect(draft.id == "handoff-draft-1")
        #expect(draft.threadID == "thread-42")
        #expect(draft.inReplyToMessageID == "<orig-42@example.org>")
        #expect(draft.to.map(\.email) == ["alice@example.org"])
        #expect(draft.cc.map(\.email) == ["bob@example.org"])
        #expect(draft.subject == "Re: Release plan")
        #expect(draft.htmlBody.contains("Continuing reply on iPhone."))
    }

    @Test("Activity message navigation preserves same-folder and off-page targets")
    @MainActor
    func activityMessageNavigationPreservesTargetHeader() {
        let sourceID = MailSourceID(accountID: "acct-1", mailboxID: "mb-1")
        let pageHeader = MessageHeader(
            id: "msg-1",
            threadID: "thread-1",
            folderID: "INBOX",
            from: Correspondent(name: "Alice", email: "alice@example.org"),
            to: [Correspondent(name: "Henrik", email: "henrik@example.org")],
            subject: "First page message",
            snippet: "Latest message",
            date: Date(timeIntervalSince1970: 1_764_000_200)
        )
        let olderHeader = MessageHeader(
            id: "msg-old",
            threadID: "thread-old",
            folderID: "INBOX",
            from: Correspondent(name: "Bob", email: "bob@example.org"),
            to: [Correspondent(name: "Henrik", email: "henrik@example.org")],
            subject: "Older archived thread",
            snippet: "Outside page 1",
            date: Date(timeIntervalSince1970: 1_763_000_000)
        )

        // 1. Same visible folder with target already in list keeps currentFolderHeaders intact.
        let nav = MailNavigationState()
        nav.selectMessage(pageHeader, in: sourceID, headers: [pageHeader, olderHeader])
        let initialReloadID = nav.reloadRequestID
        nav.openActivityMessage(
            folderID: "INBOX",
            in: sourceID,
            messageID: olderHeader.id,
            resolvedHeader: olderHeader
        )
        #expect(nav.selectedMessageID == olderHeader.id)
        #expect(nav.selectedHeader == olderHeader)
        #expect(nav.currentFolderHeaders.count == 2)
        #expect(nav.reloadRequestID == initialReloadID)

        // 2. Different folder (or off-page target) survives replaceCurrentFolderHeaders(firstPage).
        let otherNav = MailNavigationState()
        otherNav.openActivityMessage(
            folderID: "INBOX",
            in: sourceID,
            messageID: olderHeader.id,
            resolvedHeader: olderHeader
        )
        #expect(otherNav.selectedMessageID == olderHeader.id)
        #expect(otherNav.selectedHeader == olderHeader)
        #expect(otherNav.reloadRequestID == 1)
        otherNav.replaceCurrentFolderHeaders([pageHeader], selectFirstIfNeeded: true)
        #expect(otherNav.selectedMessageID == olderHeader.id)
        #expect(otherNav.selectedHeader == olderHeader)

        // 3. Same visible folder with uncached target forces a reload so list doesn't stall empty.
        let uncachedNav = MailNavigationState()
        uncachedNav.selectMessage(pageHeader, in: sourceID, headers: [pageHeader])
        let beforeUncachedReload = uncachedNav.reloadRequestID
        uncachedNav.openActivityMessage(
            folderID: "INBOX",
            in: sourceID,
            messageID: "msg-uncached",
            resolvedHeader: nil
        )
        #expect(uncachedNav.selectedMessageID == "msg-uncached")
        #expect(uncachedNav.reloadRequestID == beforeUncachedReload + 1)
    }
}
