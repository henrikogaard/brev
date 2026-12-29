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
import Foundation

/// What a delete does to the chosen messages, and the text that asks about it.
///
/// A draft that exists only on this device never reaches Trash, so deleting it is
/// permanent although the account has a Trash folder.
struct MailDeleteConfirmation: Equatable, Sendable {
    /// Every message the delete covers.
    private(set) var total = 0
    /// Drafts whose only copy is on this device.
    private(set) var onlyOnThisDevice = 0
    /// Server messages that are already in Trash.
    private(set) var inTrash = 0
    /// Messages in a source without Trash.
    private(set) var withoutTrash = 0
    /// The subject, when it covers one message.
    private(set) var subject: String?

    init() {}

    init(headers: [MessageHeader], folders: [Folder]) {
        headers.forEach { add($0, from: $0.folderID, folders: folders) }
    }

    /// Counts one more message, with the folders of the account that owns it.
    mutating func add(_ header: MessageHeader, from folderID: Folder.ID, folders: [Folder]) {
        subject = total == 0 ? header.subject : nil
        total += 1
        if header.isOnlyOnThisDevice {
            onlyOnThisDevice += 1
        } else if !folders.contains(where: { $0.role == .trash }) {
            withoutTrash += 1
        } else if MailUndoableDelete.isPermanentDelete(fromFolderID: folderID, folders: folders) {
            inTrash += 1
        }
    }

    /// How many messages the delete erases instead of moving to Trash.
    var permanent: Int {
        onlyOnThisDevice + inTrash + withoutTrash
    }

    /// The question before the delete. It says how many, and when it is for good.
    var question: String {
        let count = max(total, 1)
        return if permanent < count {
            String(localized: "Delete \(count) messages?", bundle: .module)
        } else if onlyOnThisDevice == count {
            String(localized: "Delete \(count) drafts for good?", bundle: .module)
        } else {
            String(localized: "Delete \(count) messages for good?", bundle: .module)
        }
    }

    /// What happens to the messages, under the question.
    var message: String {
        switch total {
        case onlyOnThisDevice where total == 1:
            String(
                localized: "It exists only on this device, so it can't be moved to Trash. This cannot be undone.",
                bundle: .module
            )
        case onlyOnThisDevice where total > 1:
            String(
                localized: "They exist only on this device, so they can't be moved to Trash. This cannot be undone.",
                bundle: .module
            )
        case inTrash:
            String(localized: "This cannot be undone.", bundle: .module)
        case withoutTrash:
            String(localized: "There is no Trash here, so this cannot be undone.", bundle: .module)
        default:
            if total == 1, let subject, !subject.isEmpty {
                String(localized: "“\(subject)” will be moved to Trash.", bundle: .module)
            } else {
                outcome
            }
        }
    }

    /// One sentence for each thing that happens, so a mixed selection names its counts.
    var outcome: String {
        var sentences: [String] = []
        if onlyOnThisDevice > 0, onlyOnThisDevice == permanent {
            sentences.append(String(
                localized: "\(onlyOnThisDevice) drafts exist only on this device and will be deleted permanently.",
                bundle: .module
            ))
        } else if permanent > 0 {
            sentences.append(String(localized: "\(permanent) messages will be deleted permanently.", bundle: .module))
            if onlyOnThisDevice > 0 {
                sentences.append(String(
                    localized: "\(onlyOnThisDevice) of them are drafts that exist only on this device.",
                    bundle: .module
                ))
            }
            sentences.append(String(localized: "This cannot be undone.", bundle: .module))
        }
        if total > permanent {
            sentences.append(String(localized: "\(total - permanent) messages will be moved to Trash.", bundle: .module))
        }
        return sentences.joined(separator: " ")
    }
}

/// Moving, archiving, copying and reporting junk happen on the server, so a draft
/// that exists only on this device cannot take part.
enum MailFilingPolicy {
    /// Why these messages cannot be filed, or nil when all of them are on the server.
    static func blockedMessage(for headers: [MessageHeader]) -> String? {
        blockedMessage(onlyOnThisDevice: headers.filter(\.isOnlyOnThisDevice).count)
    }

    static func blockedMessage(onlyOnThisDevice count: Int) -> String? {
        guard count > 0 else { return nil }
        return String(
            localized: """
            \(count) drafts exist only on this device. Open them and save them to the server before you move or archive them.
            """,
            bundle: .module
        )
    }
}
