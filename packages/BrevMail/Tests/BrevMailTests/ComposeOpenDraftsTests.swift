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

@testable import BrevMail
import Testing

@MainActor
@Suite("Drafts open in a composer")
struct ComposeOpenDraftsTests {
    private final class Composer {}

    @Test("a draft is open until every composer that holds it has closed")
    func closesPerComposer() {
        let drafts = ComposeOpenDrafts()
        let (first, second) = (Composer(), Composer())
        drafts.open("draft", in: first)
        drafts.open("draft", in: second)
        drafts.close(first)
        #expect(drafts.contains("draft"))
        drafts.close(second)
        #expect(!drafts.contains("draft"))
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
    }
}
