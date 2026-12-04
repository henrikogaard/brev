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

@Suite("Sender panel recent mail (#405)")
struct SenderContextRecentPolicyTests {
    private static func item(_ id: String) -> SenderContextRecentItem {
        SenderContextRecentItem(
            id: id,
            folderID: "inbox",
            subject: id,
            date: Date(timeIntervalSince1970: 0),
            folderName: nil,
            sourceID: nil
        )
    }

    @Test("the open message is left out at display time, so a cached snapshot follows the selection")
    func excludesTheOpenMessage() {
        // A snapshot cached while A was open, then shown for B from the same sender.
        let cached = ["b", "a", "c"].map(Self.item)
        #expect(SenderContextRecentPolicy.visible(cached, openMessageID: "b").map(\.id) == ["a", "c"])
        #expect(SenderContextRecentPolicy.visible(cached, openMessageID: "a").map(\.id) == ["b", "c"])
    }

    @Test("the list keeps eight rows after dropping the open message, from one extra stored")
    func keepsEightRows() {
        #expect(SenderContextRecentPolicy.storedLimit == SenderContextRecentPolicy.visibleLimit + 1)
        let stored = (0 ..< SenderContextRecentPolicy.storedLimit).map { Self.item("m-\($0)") }
        #expect(SenderContextRecentPolicy.visible(stored, openMessageID: "m-3").count == 8)
        #expect(SenderContextRecentPolicy.visible(stored, openMessageID: "elsewhere").count == 8)
    }

    @Test("a sender whose only cached mail is the open message has no recent rows")
    func onlyTheOpenMessage() {
        #expect(SenderContextRecentPolicy.visible([Self.item("a")], openMessageID: "a").isEmpty)
    }
}
