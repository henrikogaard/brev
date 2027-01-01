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

struct UnifiedInboxItem: Identifiable, Equatable, Sendable {
    let sourceID: MailSourceID
    let folder: Folder
    var header: MessageHeader
    let sourceTitle: String
    let sourceSubtitle: String
    let archiveFolder: Folder?
    /// Cached memberships for label-backed messages shown once in a saved view.
    var folderMembershipIDs: Set<Folder.ID>?

    var id: String {
        "\(sourceID.accountID):\(sourceID.mailboxID):\(header.id)"
    }

    var pinID: String {
        MailPinnedMessages.key(sourceID: sourceID, messageID: header.id)
    }

    var sourceContext: String {
        sourceTitle.isEmpty ? sourceSubtitle : sourceTitle
    }

    var dragRepresentation: String {
        // Every drop target rejects a payload without IDs. A draft that exists only on
        // this device cannot be moved.
        guard !header.isOnlyOnThisDevice else { return DraggableMessageID(ids: []).encodedRepresentation }
        return SourceMessageDragPayload(
            sourceID: sourceID,
            messageID: header.id,
            folderID: folder.id
        ).encodedRepresentation
    }
}

/// Each provider operation, undo record and refresh event uses the same exact
/// source and folder. Preserve first-seen order for deterministic partial failure.
struct UnifiedInboxMutationGroup {
    let sourceID: MailSourceID
    let folder: Folder
    let archiveFolder: Folder?
    private(set) var items: [UnifiedInboxItem] = []

    var headers: [MessageHeader] { items.map(\.header) }
    var messageIDs: [MessageHeader.ID] { items.map(\.header.id) }

    /// The part of the group with these messages, or `nil` when it has none of them.
    func containing(only messageIDs: some Sequence<MessageHeader.ID>) -> Self? {
        let kept = Set(messageIDs)
        var copy = self
        copy.items = items.filter { kept.contains($0.header.id) }
        return copy.items.isEmpty ? nil : copy
    }

    func event(removing: Bool) -> MailEvent {
        removing
            ? .messagesRemoved(folderID: folder.id, messageIDs: messageIDs)
            : .messagesUpdated(folderID: folder.id, messageIDs: messageIDs)
    }

    static func ordered(_ items: [UnifiedInboxItem]) -> [Self] {
        var groups: [Self] = []
        var positions: [SourceFolderID: Int] = [:]
        for item in items {
            let key = SourceFolderID(sourceID: item.sourceID, folderID: item.folder.id)
            let index = positions[key] ?? groups.count
            if index == groups.count {
                positions[key] = index
                groups.append(Self(sourceID: item.sourceID, folder: item.folder, archiveFolder: item.archiveFolder))
            }
            groups[index].items.append(item)
        }
        return groups
    }
}

/// A first-page refresh cannot rediscover changes to older, retained rows.
struct UnifiedInboxWindowChange {
    enum Origin {
        case source(MailSourceID)
        case backend(ObjectIdentifier)
    }

    let origin: Origin
    let folderID: Folder.ID
    var removed: Set<MessageHeader.ID> = []
    var updated: [MessageHeader.ID: MessageHeader] = [:]

    func applying(
        to items: [UnifiedInboxItem], cursors: [MailSourceID: UnifiedInboxPageCursor]
    ) -> (sourceID: MailSourceID, items: [UnifiedInboxItem])? {
        let sourceID: MailSourceID
        switch origin {
        case .source(let source):
            guard cursors[source]?.inbox.id == folderID else { return nil }
            sourceID = source
        case .backend(let identity):
            // A provider event carries no mailbox ID. Never guess between
            // mailboxes sharing a folder ID or accept a replaced session.
            let matches = cursors.values.filter { $0.backendIdentity == identity && $0.inbox.id == folderID }
            guard matches.count == 1, let match = matches.first else { return nil }
            sourceID = match.sourceID
        }
        var rows = items
        if !removed.isEmpty {
            rows.removeAll {
                $0.sourceID == sourceID && $0.folder.id == folderID && removed.contains($0.header.id)
            }
        }
        var changed = rows.count != items.count
        if !updated.isEmpty {
            for index in rows.indices {
                let row = rows[index]
                guard row.sourceID == sourceID, row.folder.id == folderID,
                      let header = updated[row.header.id], header.folderID == folderID,
                      header != row.header else { continue }
                rows[index].header = header
                changed = true
            }
        }
        return changed ? (sourceID, rows) : nil
    }
}
