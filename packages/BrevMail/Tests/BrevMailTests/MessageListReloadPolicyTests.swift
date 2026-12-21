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

@Suite("MessageListReloadPolicy")
struct MessageListReloadPolicyTests {
    @Test("blank search text reloads the folder")
    func blankSearchTextReloadsFolder() {
        #expect(MessageListReloadPolicy.operation(forSearchText: " \n\t ") == .folder)
    }

    @Test("nonblank search text reloads the search query")
    func nonblankSearchTextReloadsSearchQuery() {
        #expect(MessageListReloadPolicy.operation(forSearchText: "  budget \n") == .search(query: "budget"))
    }

    @Test("a search option change without search text does not reload the folder")
    func optionChangeWithoutSearchTextSkipsReload() {
        #expect(!MessageListReloadPolicy.searchChangeNeedsReload(oldSearchText: "", newSearchText: ""))
        #expect(!MessageListReloadPolicy.searchChangeNeedsReload(oldSearchText: "", newSearchText: "  "))
    }

    @Test("entering, changing or clearing search text reloads")
    func searchTextChangesReload() {
        #expect(MessageListReloadPolicy.searchChangeNeedsReload(oldSearchText: "", newSearchText: "budget"))
        #expect(MessageListReloadPolicy.searchChangeNeedsReload(oldSearchText: "budget", newSearchText: "budgets"))
        #expect(MessageListReloadPolicy.searchChangeNeedsReload(oldSearchText: "budget", newSearchText: ""))
    }

    @Test("a search option change with search text reloads the search")
    func optionChangeWithSearchTextReloads() {
        #expect(MessageListReloadPolicy.searchChangeNeedsReload(oldSearchText: "budget", newSearchText: "budget"))
    }

    @Test("list and reader resume once whether the blocked task or dismissal arrives first")
    func resumeDeferredWork() {
        func ready(_ blocked: Bool, _ pending: Bool) -> Bool {
            MessageReloadReadiness.canResume(isBlocked: blocked, hasPendingReload: pending)
        }
        #expect([ready(true, false), ready(true, true), ready(false, true), ready(false, false)] == [false, false, true, false])
        #expect([ready(true, false), ready(false, false), ready(false, true), ready(false, false)] == [false, false, true, false])
    }
}
