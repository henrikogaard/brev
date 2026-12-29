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

import BrevAI
import BrevBackend
import Foundation

extension AIAgentMailScope {
    var isNarrow: Bool { folderID != nil || senderEmail != nil || threadID != nil || threadMembers != nil }

    func matches(_ header: MessageHeader) -> Bool {
        matches(id: header.id, threadID: header.threadID, folderID: header.folderID, sender: header.from.email)
    }

    func matches(id: String, threadID: String, folderID: String, sender: String) -> Bool {
        if let expected = self.folderID, expected != folderID { return false }
        // Some providers give each reply its own raw thread ID. A resolved
        // snapshot is authoritative, including when a nonmember shares that ID.
        if let threadMembers {
            guard threadMembers[folderID]?.contains(id) == true else { return false }
        } else if let expected = self.threadID, expected != (threadID.isEmpty ? id : threadID) {
            return false
        }
        if let senderEmail {
            let email = senderEmail.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return !email.isEmpty && email == sender.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        }
        return true
    }

    /// Tools that can enforce the selected boundary. Unknown tools fail closed.
    func permitsTool(_ name: String) -> Bool {
        guard isNarrow else { return true }
        switch name {
        case "list_accounts", "search_messages", "read_message", "read_thread", "read_attachment_text":
            return true
        case "list_calendar_events", "find_scheduling_conflicts", "find_free_slots", "list_tasks":
            return threadID == nil && threadMembers == nil && senderEmail == nil
        default:
            return false
        }
    }
}
