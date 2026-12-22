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
import Testing

@MainActor
@Suite("Drafts open in a composer")
struct ComposeOpenDraftsTests {
    private final class Composer: ComposeDraftHolder {
        var isEditorGone = false
        private(set) var broughtForward = 0

        func bringForward() {
            broughtForward += 1
        }
    }

    private nonisolated static let source = MailSourceID(accountID: "account", mailboxID: "account")

    private func serverID(_ remoteID: String, in source: MailSourceID = source) -> ComposeOpenDrafts.ServerID {
        ComposeOpenDrafts.ServerID(sourceID: source, remoteID: remoteID)
    }

    @Test("a composer that closes leaves the others as they are")
    func closesPerComposer() {
        let drafts = ComposeOpenDrafts()
        let (first, second) = (Composer(), Composer())
        drafts.open("first", in: first)
        drafts.open("second", in: second)
        drafts.close(first)
        #expect(!drafts.contains("first"))
        #expect(drafts.contains("second"))
    }

    @Test("a composer that starts a blank message lets go of the draft it held")
    func replacesTheDraft() {
        let drafts = ComposeOpenDrafts()
        let composer = Composer()
        drafts.open("recovered", in: composer)
        drafts.open("blank", in: composer)
        #expect(!drafts.contains("recovered"))
        #expect(drafts.contains("blank"))
    }

    @Test("a window discarded without closing its composer leaves nothing open")
    func discardedSceneLeaves() {
        let drafts = ComposeOpenDrafts()
        var composer: Composer? = Composer()
        if let composer { drafts.open("draft", in: composer) }
        #expect(drafts.contains("draft"))
        composer = nil
        #expect(!drafts.contains("draft"))
        #expect(throws: Never.self) { try drafts.claim("draft", serverID: nil, for: Composer()) }
    }

    @Test("a draft one composer holds is refused to another, by its local ID or its server ID")
    func refusesASecondComposer() throws {
        let drafts = ComposeOpenDrafts()
        let (first, second) = (Composer(), Composer())
        try drafts.claim("draft", serverID: serverID("server"), for: first)
        // The composer that has the draft can claim it again when its view returns.
        try drafts.claim("draft", serverID: serverID("server"), for: first)
        #expect(throws: ComposeDraftInUseError(isFinishing: false)) {
            try drafts.claim("draft", serverID: nil, for: second)
        }
        #expect(throws: ComposeDraftInUseError(isFinishing: false)) {
            try drafts.claim("local", serverID: serverID("server"), for: second)
        }
        #expect(!drafts.contains("local"))

        // Another mailbox can use the same number, and most drafts have no server ID yet.
        let shared = MailSourceID(accountID: "account", mailboxID: "shared")
        try drafts.claim("other", serverID: serverID("server", in: shared), for: second)
        try drafts.claim("another", serverID: nil, for: second)

        drafts.close(first)
        try drafts.claim("draft", serverID: serverID("server"), for: second)
        #expect(drafts.contains("draft"))
    }

    @Test("a draft keeps every server ID it had while it is open, and only then")
    func followsTheServerID() {
        let drafts = ComposeOpenDrafts()
        let composer = Composer()
        drafts.open("draft", serverID: serverID("first"), in: composer)
        drafts.didSave(as: serverID("second"), in: composer)
        drafts.didSave(as: nil, in: composer)
        #expect(drafts.showHolder(of: "local", serverID: serverID("first")) != nil)
        #expect(drafts.showHolder(of: "local", serverID: serverID("second")) != nil)

        // The composer let go of the draft and has a new one.
        drafts.open("new", in: composer)
        #expect(drafts.showHolder(of: "draft", serverID: serverID("first")) == nil)
        #expect(drafts.showHolder(of: "draft", serverID: serverID("second")) == nil)

        // A save that ends after the composer left registers nothing.
        drafts.close(composer)
        drafts.didSave(as: serverID("third"), in: composer)
        #expect(drafts.showHolder(of: "new", serverID: serverID("third")) == nil)
    }

    @Test("the window that has the draft comes forward, unless it is closed and only finishes its save")
    func bringsTheHolderForward() {
        let drafts = ComposeOpenDrafts()
        let (holder, bystander) = (Composer(), Composer())
        drafts.open("draft", in: holder)
        drafts.open("other", in: bystander)
        #expect(drafts.showHolder(of: "draft", serverID: nil) == ComposeDraftInUseError(isFinishing: false))
        #expect(holder.broughtForward == 1)

        holder.isEditorGone = true
        #expect(drafts.showHolder(of: "draft", serverID: nil) == ComposeDraftInUseError(isFinishing: true))
        #expect(drafts.showHolder(of: "closed", serverID: nil) == nil)
        #expect(holder.broughtForward == 1)
        #expect(bystander.broughtForward == 0)
    }
}
