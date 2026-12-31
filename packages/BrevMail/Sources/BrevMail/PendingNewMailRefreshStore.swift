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

/// Where a background refresh started from, and what has been announced since.
struct PendingNewMailRefresh: Codable {
    let baseline: CachedInboxBaseline
    let startedAt: Date
    var announcedMessageIDs: [MessageHeader.ID] = []
}

/// Remembers background refreshes that have not finished announcing new mail.
///
/// iOS can end a background refresh at any moment. Mail it saved by then would look
/// like old mail to the next refresh and never be announced, so the starting point is
/// kept until the refresh is done. It holds message IDs and dates, never mail content,
/// and stays on the device.
@MainActor
final class PendingNewMailRefreshStore {
    /// The store for background refreshes on iOS. The Mac is not suspended halfway
    /// through a refresh, so it keeps nothing.
    #if os(iOS)
    static let standard: PendingNewMailRefreshStore? = PendingNewMailRefreshStore()
    #else
    static let standard: PendingNewMailRefreshStore? = nil
    #endif

    private static let storageKey = "BrevPendingNewMailRefreshes"
    private static let maxAnnouncedHistory = 500

    private let defaults: UserDefaults
    private var refreshes: [BrevAccount.ID: PendingNewMailRefresh]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        refreshes = defaults.data(forKey: Self.storageKey)
            .flatMap { try? JSONDecoder().decode([BrevAccount.ID: PendingNewMailRefresh].self, from: $0) } ?? [:]
    }

    func pendingRefresh(accountID: BrevAccount.ID) -> PendingNewMailRefresh? {
        refreshes[accountID]
    }

    func begin(baseline: CachedInboxBaseline, startedAt: Date) {
        refreshes[baseline.sourceID.accountID] = PendingNewMailRefresh(baseline: baseline, startedAt: startedAt)
        save()
    }

    /// Notes an alert for an account with an unfinished refresh, so the next refresh
    /// does not repeat it.
    func recordAnnounced(accountID: BrevAccount.ID, messageID: MessageHeader.ID) {
        guard var refresh = refreshes[accountID], !refresh.announcedMessageIDs.contains(messageID) else { return }
        refresh.announcedMessageIDs = (refresh.announcedMessageIDs + [messageID]).suffix(Self.maxAnnouncedHistory)
        refreshes[accountID] = refresh
        save()
    }

    func finish(accountID: BrevAccount.ID) {
        guard refreshes.removeValue(forKey: accountID) != nil else { return }
        save()
    }

    func removeAll() {
        guard !refreshes.isEmpty else { return }
        refreshes.removeAll()
        save()
    }

    private func save() {
        guard !refreshes.isEmpty, let data = try? JSONEncoder().encode(refreshes) else {
            defaults.removeObject(forKey: Self.storageKey)
            return
        }
        defaults.set(data, forKey: Self.storageKey)
    }
}
