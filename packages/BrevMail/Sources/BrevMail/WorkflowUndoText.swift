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

import Foundation

/// The lines shown next to Undo after snoozing messages, marking them done or cleaning up.
enum WorkflowUndoText {
    static func cleanedUp(_ count: Int) -> String {
        String(localized: "Cleaned up \(count) messages", bundle: .module)
    }

    static func snoozed(_ count: Int) -> String {
        count == 1
            ? String(localized: "Snoozed", bundle: .module)
            : String(localized: "Snoozed \(count) messages", bundle: .module)
    }

    static func unsnoozed(_ count: Int) -> String {
        count == 1
            ? String(localized: "Unsnoozed", bundle: .module)
            : String(localized: "Unsnoozed \(count) messages", bundle: .module)
    }

    static func markedDone(_ count: Int) -> String {
        count == 1
            ? String(localized: "Marked Done", bundle: .module)
            : String(localized: "Marked \(count) messages done", bundle: .module)
    }

    static func markedNotDone(_ count: Int) -> String {
        count == 1
            ? String(localized: "Marked Not Done", bundle: .module)
            : String(localized: "Marked \(count) messages not done", bundle: .module)
    }

    /// Said when Brev can't tell which conversation some messages belong to,
    /// so a reply won't bring the whole conversation back.
    static func snoozedWithoutConversation(_ count: Int) -> String {
        count == 1
            ? String(localized: "Only this message was snoozed, not the rest of its conversation.", bundle: .module)
            : String(localized: "Some messages were snoozed without the rest of their conversation.", bundle: .module)
    }
}
