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

@Suite("Accounts outside Brev's windows")
@MainActor
struct AccountMarksTests {
    private static func section(_ account: String) -> MailSourceSection {
        MailSourceSection(
            id: MailSourceID(accountID: account, mailboxID: account),
            account: BrevAccount(id: account, displayName: account, emailAddress: "\(account)@example.com"),
            mailbox: Mailbox(id: account, email: "\(account)@example.com", displayName: account, isPrimary: true),
            folders: []
        )
    }

    @Test("one account needs no mark")
    func oneAccountNeedsNoMark() {
        #expect(AccountMarks.marks(of: [Self.section("work")]).isEmpty)
        #expect(AccountMarks.marks(of: []).isEmpty)
    }

    @Test("several accounts get a name and different colours")
    func severalAccountsAreToldApart() {
        let marks = AccountMarks.marks(of: [Self.section("work"), Self.section("home")])
        #expect(Set(marks.keys) == ["work", "home"])
        #expect(marks["work"]?.name.isEmpty == false)
        #expect(marks["work"]?.color != nil)
        #expect(marks["work"]?.color != marks["home"]?.color)
    }

    @Test("PDFs use the paper people have")
    func paperFollowsTheRegion() {
        #expect(MailPaper.size(for: Locale(identifier: "en_US")) == CGSize(width: 612, height: 792))
        #expect(MailPaper.size(for: Locale(identifier: "nb_NO")) == CGSize(width: 595, height: 842))
        #expect(MailPaper.size(for: Locale(identifier: "en_GB")) == CGSize(width: 595, height: 842))
        // No region at all.
        #expect(MailPaper.size(for: Locale(identifier: "eo")) == CGSize(width: 595, height: 842))
    }
}
