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
import BrevSettings
import Foundation

/// The same Inbox can be open in several windows, including All Inboxes.
/// Claim each source while its moves are in flight, then reload its page to
/// keep the paging boundary and the unread count consistent with the server.
@MainActor
enum SenderMoveRuntime {
    private static var active = Set<MailSourceID>()

    typealias Page = (headers: [MessageHeader], nextPageToken: String?)

    /// Re-read the same cursor after moves so that offset pagination never skips the rows
    /// pulled forward to replace them. A stale server response must not retry the same IDs.
    static func filePage(
        _ initial: Page, token: String?, inbox: Folder, folders: [Folder],
        sourceID: MailSourceID, backend: any MailBackend, store: SettingsPersistenceStore = .standard
    ) async throws -> (page: Page, error: (any Error)?) {
        var page = initial
        var seen = Set<MessageHeader.ID>()
        var candidates = page.headers
        do {
            while try await apply(
                headers: candidates, inbox: inbox, folders: folders, sourceID: sourceID, backend: backend, store: store
            ) {
                try Task.checkCancellation()
                seen.formUnion(candidates.map(\.id))
                page = try await backend.messages(in: inbox, sourceID: sourceID, pageToken: token)
                candidates = page.headers.filter { !seen.contains($0.id) }
                if candidates.isEmpty { break }
            }
            return (page, nil)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // A filing error must not turn a successful inbox load into an empty screen.
            return (page, error)
        }
    }

    static func apply(
        headers: [MessageHeader], inbox: Folder, folders: [Folder],
        sourceID: MailSourceID, backend: any MailBackend,
        store: SettingsPersistenceStore = .standard
    ) async throws -> Bool {
        guard inbox.role == .inbox, sourceID.accountID == backend.account.id,
              active.insert(sourceID).inserted else { return false }
        defer { active.remove(sourceID) }
        let rules = SenderMoveRule.load(accountID: sourceID.accountID, store: store)
        var moved = false
        for rule in rules where rule.sourceID == sourceID {
            try Task.checkCancellation()
            guard let destination = folders.first(where: { $0.id == rule.folderID }),
                  SenderMoveRule.isFilingDestination(destination), destination.id != inbox.id
            else { continue }
            let ids = matchingIDs(rule: rule, inbox: inbox, headers: headers)
            guard !ids.isEmpty else { continue }
            try await backend.move(messageIDs: ids, to: destination, sourceID: sourceID)
            moved = true
        }
        return moved
    }

    static func matchingIDs(
        rule: SenderMoveRule, inbox: Folder, headers: [MessageHeader], now: Date = Date()
    ) -> [MessageHeader.ID] {
        guard inbox.role == .inbox else { return [] }
        return headers.compactMap { header in
            let arrival = header.internalDate ?? header.date
            guard !header.isOnlyOnThisDevice, header.folderID == inbox.id,
                  arrival > rule.createdAt, arrival <= now,
                  header.from.email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == rule.sender
            else { return nil }
            return header.id
        }
    }
}
