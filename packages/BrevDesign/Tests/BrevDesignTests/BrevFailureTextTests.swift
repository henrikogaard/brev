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

import BrevDesign
import Foundation
import Testing

@Suite("Failure texts")
struct BrevFailureTextTests {
    private func failure(_ text: String) -> NSError {
        NSError(domain: "BrevTests", code: 1, userInfo: [NSLocalizedDescriptionKey: text])
    }

    @Test("What failed comes first, then the reason")
    func reasonFollowsWhatFailed() {
        #expect("Couldn't refresh mail.".explained(by: failure("The connection was lost."))
            == "Couldn't refresh mail. The connection was lost.")
        #expect("Couldn't open the file.".explained(by: "  It is damaged.\n") == "Couldn't open the file. It is damaged.")
    }

    @Test("A reason that says nothing is left out")
    func emptyReasonIsLeftOut() {
        #expect("Couldn't refresh mail.".explained(by: failure(" ")) == "Couldn't refresh mail.")
        #expect("Couldn't refresh mail.".explained(by: "") == "Couldn't refresh mail.")
    }
}
