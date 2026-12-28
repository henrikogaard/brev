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

@Suite("Unsubscribe question")
struct ListUnsubscribePresentationTests {
    private static let page = ListUnsubscribeMethod.https(
        URL(string: "https://lists.example.org/unsubscribe")!, supportsOneClick: true
    )
    private static let mail = ListUnsubscribeMethod.mailto(URL(string: "mailto:leave@example.org?subject=unsubscribe")!)

    @Test("the question names the list and has a button for each way out")
    func bothWays() throws {
        let question = try #require(UnsubscribeQuestion(
            senderName: "Harbor Weekly", options: ListUnsubscribeOptions(methods: [Self.page, Self.mail])
        ))
        #expect(question.title == "Unsubscribe from “Harbor Weekly”?")
        #expect(question.ways.map(\.buttonTitle) == ["Open Page", "Write Email"])
        #expect(question.ways.map(\.method) == [Self.page, Self.mail])
    }

    @Test("a page opens in the browser, and Brev never claims to unsubscribe by itself")
    func page() {
        let way = UnsubscribeQuestion.Way(Self.page)
        #expect(way.message
            == "Brev opens lists.example.org in your browser. The site can see your IP address and when you visit.")
        #expect(!way.message.contains("one-click"))
    }

    @Test("an email opens as a draft and says that nothing is sent")
    func email() {
        let way = UnsubscribeQuestion.Way(Self.mail)
        #expect(way.message == "Brev opens a draft to leave@example.org. Nothing is sent until you press Send.")
    }

    @Test("no question without a way out")
    func noWay() {
        #expect(UnsubscribeQuestion(senderName: "Harbor Weekly", options: ListUnsubscribeOptions(methods: [])) == nil)
        #expect(UnsubscribeQuestion(senderName: "Harbor Weekly", options: nil) == nil)
    }
}
