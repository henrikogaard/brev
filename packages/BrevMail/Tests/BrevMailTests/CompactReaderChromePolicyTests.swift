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
import Foundation
import Testing

@Suite("CompactReaderChromePolicy")
struct CompactReaderChromePolicyTests {
    // MARK: After-removal navigation

    @Test("removing the shown message advances to the survivor that inherited selection")
    func removalShowsNextMessage() {
        let outcome = CompactReaderRemovalPolicy.outcome(
            shownMessageID: "b",
            removedMessageIDs: ["b"],
            selectionAfterRemoval: "c"
        )
        #expect(outcome == .show("c"))
    }

    @Test("removing the last message returns to the list")
    func removalOfLastMessagePops() {
        let outcome = CompactReaderRemovalPolicy.outcome(
            shownMessageID: "a",
            removedMessageIDs: ["a"],
            selectionAfterRemoval: nil
        )
        #expect(outcome == .returnToList)
    }

    @Test("a selection that is itself being removed is not shown")
    func removedSelectionIsNeverShown() {
        let outcome = CompactReaderRemovalPolicy.outcome(
            shownMessageID: "a",
            removedMessageIDs: ["a", "b"],
            selectionAfterRemoval: "b"
        )
        #expect(outcome == .returnToList)
    }

    @Test("removing some other message leaves the reader alone")
    func unrelatedRemovalStays() {
        let outcome = CompactReaderRemovalPolicy.outcome(
            shownMessageID: "a",
            removedMessageIDs: ["z"],
            selectionAfterRemoval: "a"
        )
        #expect(outcome == .stay)
    }

    @Test("the return-to-list behaviour pops even when a next message exists")
    func returnToListBehaviour() {
        let outcome = CompactReaderRemovalPolicy.outcome(
            shownMessageID: "a",
            removedMessageIDs: ["a"],
            selectionAfterRemoval: "b",
            behavior: .returnToList
        )
        #expect(outcome == .returnToList)
    }

    // MARK: Bars and menu inventory

    @Test("the one bottom bar offers archive, delete, move and reply")
    func bottomBarInventory() {
        #expect(CompactReaderChromePolicy.bottomBarActions(hasArchiveFolder: true, hasMoveTargets: true)
            == [.archive, .trash, .move, .replyMenu])
        #expect(CompactReaderChromePolicy.bottomBarActions(hasArchiveFolder: false, hasMoveTargets: true)
            == [.trash, .move, .replyMenu])
        #expect(CompactReaderChromePolicy.bottomBarActions(hasArchiveFolder: true, hasMoveTargets: false)
            == [.archive, .trash, .replyMenu])
    }

    // MARK: Reply field on request

    @Test("the iPhone reply field shows only when asked for, in use or holding text")
    func replyFieldVisibility() {
        func shows(
            onDemand: Bool = true, open: Bool = false, draft: Bool = false, sending: Bool = false, attention: Bool = false
        ) -> Bool {
            ReaderQuickReplyDisclosurePolicy.showsField(
                isOnDemand: onDemand, isOpen: open, hasDraft: draft, isSending: sending, needsAttention: attention
            )
        }
        #expect(!shows())
        #expect(shows(open: true))
        #expect(shows(draft: true))
        #expect(shows(sending: true))
        #expect(shows(attention: true))
        #expect(shows(onDemand: false))
    }

    @Test("leaving the reply field folds it away only when nothing would be hidden")
    func replyFieldFolding() {
        #expect(ReaderQuickReplyDisclosurePolicy.closesWhenFocusLeaves(hasDraft: false, isSending: false))
        #expect(!ReaderQuickReplyDisclosurePolicy.closesWhenFocusLeaves(hasDraft: true, isSending: false))
        #expect(!ReaderQuickReplyDisclosurePolicy.closesWhenFocusLeaves(hasDraft: false, isSending: true))
    }

    @Test("asking for the reply field again asks for focus again")
    @MainActor
    func replyFieldRequests() {
        let disclosure = ReaderQuickReplyDisclosure()
        #expect(!disclosure.isOpen)
        disclosure.open()
        let first = disclosure.focusRequest
        disclosure.open()
        #expect(disclosure.isOpen)
        #expect(disclosure.focusRequest != first)
        disclosure.close()
        #expect(!disclosure.isOpen)
    }

    @Test("the reply menu offers reply, reply all and forward")
    func replyMenuInventory() {
        #expect(CompactReaderChromePolicy.replyMenuActions == [.reply, .replyAll, .forward])
    }

    @Test("the navigation bar carries previous, next and exactly one overflow menu")
    func navigationBarInventory() {
        #expect(CompactReaderChromePolicy.navigationBarActions == [.previousMessage, .nextMessage, .overflow])
    }

    @Test("the overflow menu exists once across both bars")
    func overflowIsNotDuplicated() {
        let bottom = CompactReaderChromePolicy.bottomBarActions(hasArchiveFolder: true, hasMoveTargets: true)
        #expect(bottom.contains(.overflow) == false)
        #expect(CompactReaderChromePolicy.navigationBarActions.filter { $0 == .overflow }.count == 1)
    }

    @Test("the merged overflow menu keeps related mail and Original, then actions, then Ask AI")
    func overflowInventory() {
        #expect(CompactReaderChromePolicy.overflowSections(
            hasRelatedMail: true, showsRenderingToggle: true, canAskAI: true
        ) == [.relatedMail, .renderingToggle, .messageActions, .askAI])
        #expect(CompactReaderChromePolicy.overflowSections(
            hasRelatedMail: false, showsRenderingToggle: false, canAskAI: false
        ) == [.messageActions])
    }

    @Test("regular and compact iOS each render exactly one More message actions overflow menu (#385)")
    func singleOverflowMenuAcrossIOSWidthsAndMacOS() {
        // iOS: reader view owns the unified menu at both compact and regular widths;
        // root detail toolbar mounts none so iPad and unfolded iPhone Duo never show two.
        #expect(!MailRootDetailToolbarPolicy.showsRootOverflowMenu(platform: .iOS))
        #expect(CompactReaderChromePolicy.showsReaderOverflowMenu(platform: .iOS))
        let iOSRegularCount = (MailRootDetailToolbarPolicy.showsRootOverflowMenu(platform: .iOS) ? 1 : 0)
            + (CompactReaderChromePolicy.showsReaderOverflowMenu(platform: .iOS) ? 1 : 0)
        #expect(iOSRegularCount == 1)

        // macOS: root detail toolbar owns the overflow menu; reader views mount none.
        #expect(MailRootDetailToolbarPolicy.showsRootOverflowMenu(platform: .macOS))
        #expect(!CompactReaderChromePolicy.showsReaderOverflowMenu(platform: .macOS))
        let macOSCount = (MailRootDetailToolbarPolicy.showsRootOverflowMenu(platform: .macOS) ? 1 : 0)
            + (CompactReaderChromePolicy.showsReaderOverflowMenu(platform: .macOS) ? 1 : 0)
        #expect(macOSCount == 1)
    }

    @Test("compact reader back chevron exposes a non-empty localized accessibility label (#385)")
    func backChevronAccessibilityLabelIsNonEmptyAndLocalized() throws {
        let label = CompactReaderChromePolicy.backButtonAccessibilityLabel
        #expect(!label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

        let strings = try LocalizationCatalogTestSupport.loadCatalogStrings()
        let entry = try #require(strings["Back"] as? [String: Any])
        let localizations = try #require(entry["localizations"] as? [String: Any])
        let enUnit = try #require((localizations["en"] as? [String: Any])?["stringUnit"] as? [String: Any])
        let nbUnit = try #require((localizations["nb"] as? [String: Any])?["stringUnit"] as? [String: Any])
        #expect(enUnit["value"] as? String == "Back")
        #expect(nbUnit["value"] as? String == "Tilbake")
    }
}
