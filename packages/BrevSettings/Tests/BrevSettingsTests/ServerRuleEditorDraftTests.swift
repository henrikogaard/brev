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
@testable import BrevSettings
import Testing

@Suite("Server rule editor fields")
struct ServerRuleEditorDraftTests {
    @Test("a rule name is required only when the provider stores names")
    func nameRequiredOnlyWhenStored() {
        var draft = ServerRuleEditorDraft.newRule()
        #expect(!draft.canSave(requiringName: true))
        #expect(draft.canSave(requiringName: false))
        draft.name = "Receipts"
        #expect(draft.canSave(requiringName: true))
    }

    @Test("providers keep names and on/off state unless they say otherwise")
    func defaultFeatures() {
        #expect(MockBackend().ruleFeatures == [.names, .disabling])
    }
}
