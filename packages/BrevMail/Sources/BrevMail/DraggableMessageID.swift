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
import CoreTransferable
import Foundation

/// A drag payload carrying one or more message IDs with optional source and
/// folder context.
///
/// Used when dragging messages from `MessageListView` onto folder rows in
/// `FolderSidebar`. When a bulk selection is active, all selected IDs are
/// bundled into a single drag gesture. When a single message is dragged
/// the `ids` array contains exactly one element.
///
/// Exports through `String` so `FolderSidebar`'s string drop destination
/// receives both single-message and bulk-selection drags without requiring a
/// custom exported UTType declaration.
struct DraggableMessageID: Transferable, Codable, Sendable, Hashable {
    private static let prefix = "brev.draggable-message-ids.v1:"

    /// One or more message IDs to move.
    let ids: [String]

    /// The source account context, present when the drag originates from a
    /// source-scoped list.
    let sourceID: MailSourceID?

    /// The folder containing the dragged messages, when known at drag time.
    let folderID: Folder.ID?

    init(ids: [String], sourceID: MailSourceID? = nil, folderID: Folder.ID? = nil) {
        self.ids = ids
        self.sourceID = sourceID
        self.folderID = folderID
    }

    /// Encodes the drag payload as a prefixed base64 JSON string for
    /// `FolderSidebar`'s string drop destination.
    var encodedRepresentation: String {
        guard let data = try? JSONEncoder().encode(self) else {
            return ids.first ?? ""
        }
        return Self.prefix + data.base64EncodedString()
    }

    init?(encodedRepresentation: String) {
        guard encodedRepresentation.hasPrefix(Self.prefix) else { return nil }
        let encodedPayload = String(encodedRepresentation.dropFirst(Self.prefix.count))
        guard let data = Data(base64Encoded: encodedPayload),
              let payload = try? JSONDecoder().decode(Self.self, from: data),
              !payload.ids.isEmpty
        else { return nil }
        self = payload
    }

    static func isEncodedPayload(_ representation: String) -> Bool {
        representation.hasPrefix(prefix)
    }

    static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation(exporting: \.encodedRepresentation)
    }
}

// MARK: - Search scope

/// Scope filter applied on top of the free-text search query.
///
/// Selected in the search Filters menu when the user has entered search text.
enum SearchScope: String, CaseIterable, Identifiable {
    case all
    case from
    case subject
    case hasAttachment
    case unread

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return String(localized: "All", bundle: .module)
        case .from: return String(localized: "From", bundle: .module)
        case .subject: return String(localized: "Subject", bundle: .module)
        case .hasAttachment: return String(localized: "Attachment", bundle: .module)
        case .unread: return String(localized: "Unread", bundle: .module)
        }
    }

    var symbolName: String {
        switch self {
        case .all: return "magnifyingglass"
        case .from: return "person"
        case .subject: return "text.alignleft"
        case .hasAttachment: return "paperclip"
        case .unread: return "envelope.badge"
        }
    }
}

extension SearchExecution {
    var messageListTitle: String {
        switch self {
        case .cacheOnly:
            return String(localized: "On this device", bundle: .module)
        case .cacheThenServer:
            return String(localized: "Automatic", bundle: .module)
        case .serverOnly:
            return String(localized: "On the server", bundle: .module)
        }
    }

    var messageListSymbolName: String {
        switch self {
        case .cacheOnly:
            return "internaldrive"
        case .cacheThenServer:
            return "arrow.triangle.2.circlepath"
        case .serverOnly:
            return "network"
        }
    }
}
