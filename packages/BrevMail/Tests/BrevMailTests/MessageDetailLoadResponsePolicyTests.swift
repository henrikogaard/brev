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

@Suite("MessageDetailLoadResponsePolicy")
struct MessageDetailLoadResponsePolicyTests {
    @MainActor
    @Test("only drafts reload on a same-ID folder refresh", arguments: [FolderRole.drafts, .inbox])
    func sameMessageFolderRefresh(role: FolderRole) {
        let folder = Folder(id: "folder", name: "Folder", role: role)
        let header = MessageHeader(
            id: "same", threadID: "thread", folderID: folder.id,
            from: Correspondent(email: "author@example.invalid"),
            subject: "Unchanged", snippet: "Same text", date: Date()
        )
        let navigation = MailNavigationState()
        let reader = MessageDetailView(
            backend: MockBackend(), header: header, navigation: navigation, allFolders: [folder]
        )
        let fixed = MessageDetailView(
            backend: MockBackend(), header: header, navigation: navigation, allFolders: [folder],
            preloadedBody: MessageBody(messageID: header.id, plainText: "Fixed")
        )
        let sibling = MessageHeader(
            id: "other", threadID: "thread", folderID: folder.id,
            from: header.from, subject: header.subject, snippet: header.snippet, date: header.date
        )
        let thread = ThreadConversationView(
            threadHeaders: [header, sibling], backend: MockBackend(), navigation: navigation, allFolders: [folder]
        )
        let original = reader.reloadKey
        let preload = fixed.reloadKey
        let originalCard = thread.cardID(for: header)
        #expect(originalCard != thread.cardID(for: sibling))
        navigation.requestReload()
        navigation.requestReload()
        #expect((reader.reloadKey != original) == (role == .drafts))
        #expect(fixed.reloadKey == preload)
        #expect((thread.cardID(for: header) != originalCard) == (role == .drafts))
        #expect(thread.cardID(for: header) != thread.cardID(for: sibling))
    }

    @MainActor
    @Test("A reader without an explicit mailbox reloads a reused message ID on account change")
    func implicitSourceChanges() {
        let header = MessageHeader(
            id: "same", threadID: "thread", folderID: "inbox",
            from: Correspondent(email: "author@example.invalid"),
            subject: "Unchanged", snippet: "Same text", date: Date()
        )
        let other = BrevAccount(id: "second", displayName: "Second", emailAddress: "second@example.invalid")
        let first = MessageDetailView(backend: MockBackend(), header: header)
        let second = MessageDetailView(backend: MockBackend(account: other), header: header)
        #expect(first.reloadKey != second.reloadKey)
    }

    @Test("a late response from the first visit to a message cannot finish the return visit")
    func returnVisitRejectsFirstVisit() {
        let firstVisit = MessageDetailLoadRequest(messageID: "A")
        let returnVisit = MessageDetailLoadRequest(messageID: "A")
        #expect(firstVisit != returnVisit)
        #expect(!MessageDetailLoadResponsePolicy.canApplyLoadResponse(request: firstVisit, activeRequest: returnVisit,
                                                                      currentMessageID: "A"))
        #expect(MessageDetailLoadResponsePolicy.canApplyLoadResponse(request: returnVisit, activeRequest: returnVisit,
                                                                     currentMessageID: "A"))
    }

    @Test("retrying the same message supersedes its in-flight request and pending enrichment")
    func sameMessageRetry() {
        let old = MessageDetailLoadRequest(messageID: "same", attempt: 0)
        let retry = MessageDetailLoadRequest(messageID: "same", attempt: 1)
        #expect(MessageDetailLoadStartPolicy.canStartLoad(request: retry, activeRequest: old, isBlocked: false))
        #expect(!MessageDetailLoadResponsePolicy.canApplyLoadResponse(request: old, activeRequest: retry,
                                                                      currentMessageID: "same", currentAttempt: 1))
        #expect(!MessageDetailLoadResponsePolicy.canApplyLoadResponse(request: old, activeRequest: old,
                                                                      currentMessageID: "same", currentAttempt: 1))
        #expect(MessageDetailLoadResponsePolicy.canApplyLoadResponse(request: retry, activeRequest: retry,
                                                                     currentMessageID: "same", currentAttempt: 1))
    }

    @Test("message detail load can start when no body request is active")
    func messageDetailLoadCanStartWhenNoBodyRequestIsActive() {
        #expect(MessageDetailLoadStartPolicy.canStartLoad(
            request: MessageDetailLoadRequest(messageID: "message-1"),
            activeRequest: nil,
            isBlocked: false
        ))
    }

    @Test("message detail load cannot start while the same body request is active")
    func messageDetailLoadCannotStartWhileSameBodyRequestIsActive() {
        let request = MessageDetailLoadRequest(messageID: "message-1")

        #expect(!MessageDetailLoadStartPolicy.canStartLoad(
            request: request,
            activeRequest: MessageDetailLoadRequest(messageID: "message-1"),
            isBlocked: false
        ))
    }

    @Test("message detail load cannot start while root work is active")
    func messageDetailLoadCannotStartWhileRootWorkIsActive() {
        #expect(!MessageDetailLoadStartPolicy.canStartLoad(
            request: MessageDetailLoadRequest(messageID: "message-1"),
            activeRequest: nil,
            isBlocked: true
        ))
    }

    @Test("message detail load can start when the selected message changes")
    func messageDetailLoadCanStartWhenSelectedMessageChanges() {
        #expect(MessageDetailLoadStartPolicy.canStartLoad(
            request: MessageDetailLoadRequest(messageID: "message-2"),
            activeRequest: MessageDetailLoadRequest(messageID: "message-1"),
            isBlocked: false
        ))
    }

    @Test("matching active message can apply a body response")
    func matchingActiveMessageCanApplyBodyResponse() {
        let request = MessageDetailLoadRequest(messageID: "message-1")
        #expect(MessageDetailLoadResponsePolicy.canApplyLoadResponse(
            request: request,
            activeRequest: request,
            currentMessageID: "message-1"
        ))
    }

    @Test("message or request changes reject a stale body response")
    func messageOrRequestChangesRejectStaleBodyResponse() {
        let request = MessageDetailLoadRequest(messageID: "message-1")

        #expect(!MessageDetailLoadResponsePolicy.canApplyLoadResponse(
            request: request,
            activeRequest: MessageDetailLoadRequest(messageID: "message-2"),
            currentMessageID: "message-1"
        ))
        #expect(!MessageDetailLoadResponsePolicy.canApplyLoadResponse(
            request: request,
            activeRequest: request,
            currentMessageID: "message-2"
        ))
        #expect(!MessageDetailLoadResponsePolicy.canApplyLoadResponse(
            request: request,
            activeRequest: request,
            currentMessageID: nil
        ))
    }
}
