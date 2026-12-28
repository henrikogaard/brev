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
import SwiftUI
import Testing

@Suite("Rule editor fields")
struct ServerRuleEditorDraftTests {
    private static let receipts = ServerRule(
        id: "1",
        name: "Receipts",
        isEnabled: true,
        conditions: [.senderContains("shop"), .hasAttachment],
        actions: [.markRead, .flag]
    )

    @Test("providers keep names and on/off state unless they say otherwise")
    func defaultFeatures() {
        #expect(MockBackend().ruleFeatures == [.names, .disabling])
    }

    @Test("a rule without a name is called what it looks for")
    func suggestedName() {
        var draft = RuleEditorDraft.newLocalRule()
        draft.conditions = [.senderContains("shop@example.org")]
        #expect(draft.suggestedName == "Sender contains “shop@example.org”")
        #expect(draft.makeRule().name == draft.suggestedName)
        draft.conditions = []
        #expect(draft.suggestedName == "Every message")
        draft.name = "Receipts"
        #expect(draft.makeRule().name == "Receipts")
    }

    @Test("values lose their outer spaces when the rule is saved")
    func valuesAreTrimmedOnSave() {
        var draft = RuleEditorDraft.newLocalRule()
        draft.conditions = [.subjectContains(" weekly report ")]
        #expect(draft.makeRule().conditions == [.subjectContains("weekly report")])
    }

    @Test("changing one condition or action leaves the others alone and keeps what was typed")
    func changingOneRow() {
        var draft = RuleEditorDraft(rule: Self.receipts)
        #expect(!draft.isNew)
        draft.conditions[0] = RuleEditorDraft.ConditionKind.recipientContains
            .makeCondition(value: RuleEditorDraft.conditionValue(for: draft.conditions[0]))
        draft.actions[0] = RuleEditorDraft.ActionKind.archive
            .makeAction(value: RuleEditorDraft.actionValue(for: draft.actions[0]))
        let rule = draft.makeRule()
        #expect(rule.conditions == [.recipientContains("shop"), .hasAttachment])
        #expect(rule.actions == [.archive, .flag])
    }

    /// An empty value matches nothing in Brev and can match everything on a server.
    @Test("a rule can be saved once it does something and every value is filled in")
    func completeness() {
        var draft = RuleEditorDraft.newLocalRule()
        #expect(draft.isNew)
        #expect(!draft.canSave)
        draft.conditions = [.hasAttachment]
        draft.actions = [.markRead]
        #expect(draft.canSave)
        draft.actions = [.moveToFolder(id: " ")]
        #expect(!draft.canSave)
        draft.actions = []
        #expect(!draft.canSave)
        draft.conditions = []
        draft.actions = [.archive]
        #expect(draft.canSave)
    }

    @Test("labels go into a rule and come out again as the same choice")
    func labels() {
        for (kind, action) in [
            (RuleEditorDraft.ActionKind.addLabel, ServerRuleAction.changeLabel(.add("work"))),
            (.removeLabel, .changeLabel(.remove("work"))),
        ] {
            #expect(kind.makeAction(value: "work") == action)
            #expect(RuleEditorDraft.actionKind(for: action) == kind)
            #expect(RuleEditorDraft.actionValue(for: action) == "work")
            #expect(kind.requiresFolder)
        }
    }

    @Test("a rule names the folder, not its ID")
    func folderNames() {
        #expect(ServerRuleActionSummary.folderName("CATEGORY_PROMOTIONS") == "Promotions")
        #expect(ServerRuleActionSummary.folderName("SPAM") == "Spam")
        #expect(ServerRuleActionSummary.folderName("Receipts") == "Receipts")
        #expect(ServerRuleActionSummary.shortLabel(for: .moveToFolder(id: "f1"), folderNames: ["f1": "Travel"])
            .contains("Travel"))
    }
}
