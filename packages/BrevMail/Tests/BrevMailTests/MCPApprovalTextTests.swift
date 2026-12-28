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

@Suite("Questions from other AI apps")
struct MCPApprovalTextTests {
    private func request(_ tool: String, count: Int) -> MCPApprovalRequest {
        MCPApprovalRequest(
            clientName: "Test app", toolName: tool, accountID: "account", accountLabel: "Work",
            messageCount: count, previews: []
        )
    }

    @Test("the button repeats what the question asks")
    func buttonsRepeatTheQuestion() {
        #expect(MCPApprovalText.question(for: request("archive_messages", count: 3)).hasPrefix("Archive"))
        #expect(MCPApprovalText.approval(for: request("archive_messages", count: 3)) == "Archive")
        #expect(MCPApprovalText.question(for: request("label_messages", count: 3)).hasPrefix("Move"))
        #expect(MCPApprovalText.approval(for: request("label_messages", count: 3)) == "Move")
        #expect(MCPApprovalText.question(for: request("create_draft", count: 1)) == "Save a draft?")
        #expect(MCPApprovalText.approval(for: request("create_draft", count: 1)) == "Save Draft")
    }

    @Test("every question says that agents can't send or delete mail")
    func limitsAreAlwaysNamed() {
        for tool in ["archive_messages", "label_messages", "create_draft"] {
            #expect(MCPApprovalText.limits(for: request(tool, count: 1)).contains("never send or delete mail"))
        }
    }
}
