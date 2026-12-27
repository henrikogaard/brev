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
        var draft = RuleEditorDraft.newServerRule()
        #expect(!draft.canSave(requiringName: true))
        #expect(draft.canSave(requiringName: false))
        draft.name = "Receipts"
        #expect(draft.canSave(requiringName: true))
    }

    @Test("providers keep names and on/off state unless they say otherwise")
    func defaultFeatures() {
        #expect(MockBackend().ruleFeatures == [.names, .disabling])
    }

    @Test("a value keeps its spaces while it is typed and loses the outer ones when saved")
    func valuesAreTrimmedOnSave() {
        var draft = RuleEditorDraft.newLocalRule()
        draft.conditionValue = "weekly "
        #expect(draft.conditionValue == "weekly ")
        draft.conditionValue = "weekly report "
        #expect(draft.makeRule().conditions == [.subjectContains("weekly report")])
    }

    @Test("editing the first condition keeps the others")
    func keepsOtherConditions() {
        var draft = RuleEditorDraft(rule: ServerRule(
            id: "1",
            name: "Receipts",
            isEnabled: true,
            conditions: [.senderContains("shop"), .hasAttachment],
            actions: [.markRead, .flag]
        ))
        #expect(!draft.isNew)
        draft.conditionKind = .recipientContains
        draft.actionKind = .archive
        let rule = draft.makeRule()
        #expect(rule.conditions == [.recipientContains("shop"), .hasAttachment])
        #expect(rule.actions == [.archive, .flag])
    }

    @Test("a rule is complete when each condition and action that needs a value has one")
    func emptyValuesAreIncomplete() {
        var draft = RuleEditorDraft.newLocalRule()
        #expect(draft.isNew)
        #expect(!draft.hasEveryValue)
        draft.conditions = [.hasAttachment]
        #expect(draft.hasEveryValue)
        draft.actions = [.moveToFolder(id: " ")]
        #expect(!draft.hasEveryValue)
    }
}
