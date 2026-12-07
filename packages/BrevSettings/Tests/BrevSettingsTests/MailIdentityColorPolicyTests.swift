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
import BrevThemes
import Testing

@Suite("Mail identity colours (#405)")
struct MailIdentityColorPolicyTests {
    @Test("system mailboxes get the colour of their type; custom folders stay neutral")
    func roleColours() {
        #expect(MailIdentityColorPolicy.category(for: .inbox) == .blue)
        #expect(MailIdentityColorPolicy.category(for: .sent) == .green)
        #expect(MailIdentityColorPolicy.category(for: .drafts) == .teal)
        #expect(MailIdentityColorPolicy.category(for: .trash) == .red)
        #expect(MailIdentityColorPolicy.category(for: .spam) == .orange)
        #expect(MailIdentityColorPolicy.category(for: .archive) == .purple)
        #expect(MailIdentityColorPolicy.category(for: .snoozed) == .pink)
        #expect(MailIdentityColorPolicy.category(for: .starred) == .yellow)
        #expect(MailIdentityColorPolicy.category(for: .custom) == nil)
    }

    @Test("built-in Smart Views take semantic category colours and reserve red for deletion")
    func smartViewColours() {
        let builtInIDs = ["today", "flagged", "snoozed", "done", "vip", "subscriptions", "waiting", "all-attachments"]
        for id in builtInIDs {
            let category = MailIdentityColorPolicy.smartViewCategory(for: id)
            #expect(category != nil)
            #expect(category != .red)
        }
        #expect(MailIdentityColorPolicy.smartViewCategory(for: "flagged") == .yellow)
        #expect(MailIdentityColorPolicy.smartViewCategory(for: "snoozed") == .pink)
        #expect(MailIdentityColorPolicy.smartViewCategory(for: "custom-saved-search") == nil)
    }

    @Test("a label keeps its colour across rows, launches and letter case")
    func labelColoursAreStable() {
        let work = MailIdentityColorPolicy.labelCategory(for: "Work")
        #expect(MailIdentityColorPolicy.labelCategory(for: "Work") == work)
        #expect(MailIdentityColorPolicy.labelCategory(for: "work") == work)
        // FNV-1a over the lowercased label (high and low halves folded), so the value is fixed rather than
        // following Swift's per-launch hash seed.
        #expect(work == .blue)
    }

    @Test("common labels spread across the palette instead of sharing one colour")
    func labelColoursSpread() {
        let labels = ["Work", "Receipts", "Finance", "Travel", "Home", "Family", "Newsletters", "Inquiries"]
        let colours = Set(labels.map(MailIdentityColorPolicy.labelCategory(for:)))
        #expect(colours.count >= 5)
    }

    @Test("sidebar accounts take colours in sidebar order, blue first and red second")
    func accountColours() {
        let ordered = ["personal", "work", "club"]
        #expect(MailIdentityColorPolicy.sourceCategory(sourceID: "personal", orderedSourceIDs: ordered) == .blue)
        #expect(MailIdentityColorPolicy.sourceCategory(sourceID: "work", orderedSourceIDs: ordered) == .red)
        #expect(MailIdentityColorPolicy.sourceCategory(sourceID: "club", orderedSourceIDs: ordered) == .green)
        #expect(MailIdentityColorPolicy.sourceCategory(sourceID: "personal", orderedSourceIDs: ["personal"]) == nil)
        #expect(MailIdentityColorPolicy.sourceCategory(sourceID: "missing", orderedSourceIDs: ordered) == nil)
    }

    @Test("a repeated source keeps one colour, and a ninth account starts the order again")
    func accountColoursRepeatAfterTheLastHue() {
        #expect(MailIdentityColorPolicy.sourceCategory(sourceID: "b", orderedSourceIDs: ["a", "a", "b"]) == .red)
        let nine = (1 ... 9).map { "account-\($0)" }
        #expect(MailIdentityColorPolicy.sourceCategory(sourceID: "account-9", orderedSourceIDs: nine) == .blue)
    }

    @Test("two mailboxes of one account are two sidebar accounts with two colours")
    func mailboxesOfOneAccountGetTheirOwnColours() {
        let privateBox = MailSourceID(accountID: "henrik", mailboxID: "private")
        let workBox = MailSourceID(accountID: "henrik", mailboxID: "work")
        let ordered = [privateBox, workBox]
        #expect(MailIdentityColorPolicy.sourceCategory(sourceID: privateBox, orderedSourceIDs: ordered) == .blue)
        #expect(MailIdentityColorPolicy.sourceCategory(sourceID: workBox, orderedSourceIDs: ordered) == .red)
    }

    @Test("account cards use the qualifier in parentheses, else the name, else the address")
    func accountCardLabels() {
        #expect(SidebarAccountCardPresentation.shortLabel(
            title: "Henrik Øgård (private)", email: "h@example.org"
        ) == "Private")
        #expect(SidebarAccountCardPresentation.shortLabel(
            title: "Henrik Øgård (work)", email: "h@work.example"
        ) == "Work")
        #expect(SidebarAccountCardPresentation.shortLabel(title: "Ada Park", email: "ada@example.org") == "Ada Park")
        #expect(SidebarAccountCardPresentation.shortLabel(title: "  ", email: "ada@example.org") == "ada@example.org")
    }

    @Test("account cards appear for two to four accounts")
    func accountCardsNeedTwoToFourAccounts() {
        #expect(!SidebarAccountCardPresentation.showsCards(accountCount: 1))
        #expect(SidebarAccountCardPresentation.showsCards(accountCount: 2))
        #expect(SidebarAccountCardPresentation.showsCards(accountCount: 4))
        #expect(!SidebarAccountCardPresentation.showsCards(accountCount: 5))
    }
}
