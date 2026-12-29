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

@Suite("Messages with Undo")
struct WorkflowUndoTextTests {
    @Test("one message is said without a number, several with")
    func oneMessageNeedsNoNumber() {
        for text in [
            WorkflowUndoText.snoozed, WorkflowUndoText.unsnoozed,
            WorkflowUndoText.markedDone, WorkflowUndoText.markedNotDone,
        ] {
            #expect(!text(1).contains("1"))
            #expect(text(4).contains("4"))
        }
        #expect(WorkflowUndoText.cleanedUp(4) == "Cleaned up 4 messages")
        #expect(WorkflowUndoText.snoozedWithoutConversation(1) != WorkflowUndoText.snoozedWithoutConversation(2))
    }
}
