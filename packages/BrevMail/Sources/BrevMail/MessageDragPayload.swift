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

struct SourceMessageDragPayload: Codable, Equatable, Hashable, Sendable {
    private static let prefix = "brev.source-message.v1:"

    let sourceID: MailSourceID
    let messageID: MessageHeader.ID
    let folderID: Folder.ID?

    var encodedRepresentation: String {
        guard let data = try? JSONEncoder().encode(self) else {
            return messageID
        }
        return Self.prefix + data.base64EncodedString()
    }

    init(
        sourceID: MailSourceID,
        messageID: MessageHeader.ID,
        folderID: Folder.ID? = nil
    ) {
        self.sourceID = sourceID
        self.messageID = messageID
        self.folderID = folderID
    }

    init?(encodedRepresentation: String) {
        guard encodedRepresentation.hasPrefix(Self.prefix) else { return nil }
        let encodedPayload = String(encodedRepresentation.dropFirst(Self.prefix.count))
        guard let data = Data(base64Encoded: encodedPayload),
              let payload = try? JSONDecoder().decode(Self.self, from: data)
        else { return nil }
        self = payload
    }

    static func isEncodedPayload(_ representation: String) -> Bool {
        representation.hasPrefix(prefix)
    }
}

enum MessageDropRoute: Equatable, Sendable {
    case plain(messageIDs: [MessageHeader.ID], sourceFolderID: Folder.ID? = nil)
    case source(
        sourceID: MailSourceID,
        messageIDs: [MessageHeader.ID],
        sourceFolderID: Folder.ID? = nil
    )
}

enum MessageDropRoutingPolicy {
    static func route(
        _ representations: [String],
        destinationSourceID: MailSourceID?,
        selectedSourceID: MailSourceID?
    ) -> MessageDropRoute? {
        guard !representations.isEmpty else { return nil }
        var draggablePayloads: [DraggableMessageID] = []
        var sourcePayloads: [SourceMessageDragPayload] = []
        var plainMessageIDs: [MessageHeader.ID] = []

        for representation in representations {
            if let payload = DraggableMessageID(encodedRepresentation: representation) {
                draggablePayloads.append(payload)
            } else if DraggableMessageID.isEncodedPayload(representation) {
                return nil
            } else if let payload = SourceMessageDragPayload(encodedRepresentation: representation) {
                sourcePayloads.append(payload)
            } else if SourceMessageDragPayload.isEncodedPayload(representation) {
                return nil
            } else {
                plainMessageIDs.append(representation)
            }
        }

        if !draggablePayloads.isEmpty {
            guard sourcePayloads.isEmpty, plainMessageIDs.isEmpty else { return nil }
            return routeDraggablePayloads(
                draggablePayloads,
                destinationSourceID: destinationSourceID,
                selectedSourceID: selectedSourceID
            )
        }

        if !sourcePayloads.isEmpty {
            guard plainMessageIDs.isEmpty,
                  let sourceID = sourcePayloads.first?.sourceID,
                  sourcePayloads.allSatisfy({ $0.sourceID == sourceID }),
                  destinationSourceID == nil || destinationSourceID == sourceID,
                  let folderID = consistentFolderID(from: sourcePayloads.map(\.folderID))
            else { return nil }
            return .source(
                sourceID: sourceID,
                messageIDs: sourcePayloads.map(\.messageID),
                sourceFolderID: folderID
            )
        }

        guard !plainMessageIDs.isEmpty else { return nil }
        return routeUnscopedIDs(
            plainMessageIDs,
            sourceFolderID: nil,
            destinationSourceID: destinationSourceID,
            selectedSourceID: selectedSourceID
        )
    }

    private static func routeDraggablePayloads(
        _ payloads: [DraggableMessageID],
        destinationSourceID: MailSourceID?,
        selectedSourceID: MailSourceID?
    ) -> MessageDropRoute? {
        guard let first = payloads.first,
              payloads.allSatisfy({ $0.sourceID == first.sourceID }),
              let folderID = consistentFolderID(from: payloads.map(\.folderID))
        else { return nil }

        var messageIDs: [MessageHeader.ID] = []
        var seen: Set<MessageHeader.ID> = []
        for payload in payloads {
            for id in payload.ids where seen.insert(id).inserted {
                messageIDs.append(id)
            }
        }
        guard !messageIDs.isEmpty else { return nil }

        if let sourceID = first.sourceID {
            guard destinationSourceID == nil || destinationSourceID == sourceID else {
                return nil
            }
            return .source(
                sourceID: sourceID,
                messageIDs: messageIDs,
                sourceFolderID: folderID
            )
        }

        return routeUnscopedIDs(
            messageIDs,
            sourceFolderID: folderID,
            destinationSourceID: destinationSourceID,
            selectedSourceID: selectedSourceID
        )
    }

    private static func routeUnscopedIDs(
        _ messageIDs: [MessageHeader.ID],
        sourceFolderID: Folder.ID?,
        destinationSourceID: MailSourceID?,
        selectedSourceID: MailSourceID?
    ) -> MessageDropRoute? {
        guard let destinationSourceID else {
            return .plain(messageIDs: messageIDs, sourceFolderID: sourceFolderID)
        }
        if let selectedSourceID, selectedSourceID != destinationSourceID {
            return nil
        }
        return .source(
            sourceID: selectedSourceID ?? destinationSourceID,
            messageIDs: messageIDs,
            sourceFolderID: sourceFolderID
        )
    }

    /// Returns `.some(nil)` when no payload specifies a folder, `.some(id)` when
    /// every specified folder matches `id`, or `nil` when payloads disagree.
    private static func consistentFolderID(from folderIDs: [Folder.ID?]) -> Folder.ID?? {
        let nonNil = folderIDs.compactMap(\.self)
        guard let first = nonNil.first else { return .some(nil) }
        guard nonNil.allSatisfy({ $0 == first }) else { return nil }
        return .some(first)
    }
}

/// Resolves the originating `Folder` for a dropped message batch so drops work
/// even when All Inboxes has no selected row or another account's row is open.
enum MessageDropSourceFolderPolicy {
    static func resolve(
        sourceID: MailSourceID?,
        sourceFolderID: Folder.ID?,
        selectedFolder: Folder?,
        selectedSourceID: MailSourceID?,
        isUnifiedInboxSelected: Bool,
        sourceSections: [MailSourceSection],
        fallbackFolders: [Folder]
    ) -> Folder? {
        let candidateFolders: [Folder] = if let sourceID,
                                            let section = sourceSections.first(where: { $0.id == sourceID }) {
            section.folders
        } else {
            fallbackFolders
        }

        if let sourceFolderID,
           let exact = candidateFolders.first(where: { $0.id == sourceFolderID }) {
            return exact
        }

        if isUnifiedInboxSelected,
           let inbox = candidateFolders.first(where: { $0.role == .inbox }) {
            return inbox
        }

        if let sourceID, let selectedSourceID, sourceID != selectedSourceID {
            return nil
        }
        return selectedFolder
    }
}
