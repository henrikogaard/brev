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

struct CachedInboxBaseline: Codable, Sendable {
    let inboxFolderID: String
    let inboxFolderName: String
    let sourceID: MailSourceID
    let messageIDs: Set<String>
    let latestCachedDate: Date?
    let maxCachedIMAPUID: UInt32?

    private static let emptyCacheArrivalWindow: TimeInterval = 15 * 60

    static func snapshot(for backend: any MailBackend) async -> CachedInboxBaseline? {
        guard backend.extendedCapabilities.contains(.cachedMessageHeaders),
              let folders = try? await backend.folders(),
              let inbox = folders.first(where: { $0.role == .inbox })
        else {
            return nil
        }
        let mailboxID = await (try? backend.currentMailbox().id) ?? backend.account.id
        let sourceID = MailSourceID(accountID: backend.account.id, mailboxID: mailboxID)
        return await snapshot(for: backend, inbox: inbox, sourceID: sourceID)
    }

    static func snapshot(for backend: any MailBackend, inbox: Folder, sourceID: MailSourceID) async -> CachedInboxBaseline? {
        let cachedHeaders: [MessageHeader]
        let maxUID: UInt32?
        do {
            if let bounded = backend.extensionService(BoundedCachedHeaderProviding.self) {
                cachedHeaders = try await bounded.cachedMessageHeaders(in: inbox, sourceID: sourceID, limit: 1)
            } else {
                cachedHeaders = try await backend.cachedMessageHeaders(in: inbox, sourceID: sourceID)
            }
            if let uidProvider = backend.extensionService(CachedInboxUIDProviding.self) {
                maxUID = try await uidProvider.highestCachedUID(in: inbox)
            } else if backend.extensionService(BoundedCachedHeaderProviding.self) == nil {
                maxUID = cachedHeaders.compactMap { Self.extractIMAPUID(from: $0.id, folderID: inbox.id) }.max()
            } else {
                maxUID = nil
            }
        } catch { return nil }
        return CachedInboxBaseline(
            inboxFolderID: inbox.id,
            inboxFolderName: inbox.name,
            sourceID: sourceID,
            messageIDs: Set(cachedHeaders.map(\.id)),
            latestCachedDate: cachedHeaders.map(\.date).max(),
            maxCachedIMAPUID: maxUID
        )
    }

    func arrivals(
        in inbox: Folder,
        backend: any MailBackend,
        provider: any CachedMessageHeaderProviding,
        refreshStartedAt: Date
    ) async throws -> [MessageHeader] {
        let freshDeliveryIDs = await provider.freshDeliveryMessageIDs(since: refreshStartedAt)
        var candidates: [String: MessageHeader] = [:]
        let headers: [MessageHeader]
        if let bounded = backend.extensionService(BoundedCachedHeaderProviding.self) {
            // The old watermark excludes already-cached arrivals, even when many share a date.
            let cutoff = latestCachedDate
                .map { Date(timeIntervalSince1970: $0.timeIntervalSince1970.nextUp) }
                ?? refreshStartedAt.addingTimeInterval(-Self.emptyCacheArrivalWindow)
            headers = try await bounded.cachedMessageHeaders(
                in: inbox,
                sourceID: sourceID,
                limit: Int.max,
                since: cutoff
            )
        } else {
            headers = try await backend.cachedMessageHeaders(in: inbox, sourceID: sourceID)
        }
        for header in headers {
            candidates[header.id] = header
        }
        if let watermark = maxCachedIMAPUID, let source = backend.extensionService(CachedInboxUIDProviding.self) {
            for header in try await source.cachedHeaders(in: inbox, afterUID: watermark) {
                candidates[header.id] = header
            }
        }
        for id in freshDeliveryIDs where candidates[id] == nil {
            candidates[id] = await provider.cachedMessageHeader(messageID: id, folderID: inbox.id)
        }
        return candidates.values.filter {
            isGenuineNewArrival(
                $0,
                inboxFolderID: inbox.id,
                freshDeliveryIDs: freshDeliveryIDs,
                refreshStartedAt: refreshStartedAt
            )
        }
    }

    func dismissedAlerts(_ alerts: [NotificationMailRoute], in inbox: Folder,
                         provider: any CachedMessageHeaderProviding) async -> [String] {
        var dismissed: [String] = []
        for alert in alerts where alert.accountID == sourceID.accountID && alert.folderID == inbox.id
            && (alert.sourceID == nil || alert.sourceID == sourceID) {
            let header = await provider.cachedMessageHeader(messageID: alert.messageID, folderID: inbox.id)
            if header?.isRead != false { dismissed.append(alert.messageID) }
        }
        return dismissed
    }

    private func isGenuineNewArrival(
        _ header: MessageHeader,
        inboxFolderID: String,
        freshDeliveryIDs: Set<MessageHeader.ID>,
        refreshStartedAt: Date
    ) -> Bool {
        guard !messageIDs.contains(header.id) else { return false }
        if freshDeliveryIDs.contains(header.id) {
            return true
        }
        if messageIDs.isEmpty {
            let cutoff = refreshStartedAt.addingTimeInterval(-Self.emptyCacheArrivalWindow)
            return header.date >= cutoff
        }
        if let latestDate = latestCachedDate, header.date > latestDate {
            return true
        }
        if let maxUID = maxCachedIMAPUID,
           let candidateUID = Self.extractIMAPUID(from: header.id, folderID: inboxFolderID),
           candidateUID > maxUID {
            return true
        }
        return false
    }

    /// Extracts a numeric IMAP UID from `IMAPSMTPBackend`'s canonical `"\(folderID):\(uid)"` header ID.
    /// Returns `nil` for non-IMAP backends (such as Gmail opaque message IDs).
    static func extractIMAPUID(from messageID: String, folderID: String) -> UInt32? {
        let prefix = "\(folderID):"
        guard messageID.hasPrefix(prefix) else { return nil }
        return UInt32(messageID.dropFirst(prefix.count))
    }
}
