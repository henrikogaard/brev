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
import CryptoKit
import Foundation

/// Tells the user once that Outbox holds scheduled messages Brev will not send
/// without a review. A message held later shows the notice again.
struct HeldScheduledSendNotice: Equatable, Sendable {
    private static let acknowledgedKey = "outbox.acknowledgedHeldSends"
    private static let maximumAcknowledged = 500

    let count: Int
    /// Digests, so the stored acknowledgements reveal no account or draft.
    private let keys: [String]

    var message: String {
        count == 1
            ? String(localized: "1 scheduled message will not be sent until you review it in Outbox.", bundle: .module)
            : String(localized: "\(count) scheduled messages will not be sent until you review them in Outbox.", bundle: .module)
    }

    static func current(
        entries: [PendingScheduledSend],
        accountID: BrevAccount.ID,
        defaults: UserDefaults = .standard
    ) -> Self? {
        let keys = entries.filter { $0.state == .needsReview }.map { entry in
            let identity = "\(accountID)|\(entry.id)|\(entry.scheduledFor.timeIntervalSinceReferenceDate)"
            return SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
        }
        let acknowledged = Set(defaults.stringArray(forKey: acknowledgedKey) ?? [])
        guard keys.contains(where: { !acknowledged.contains($0) }) else { return nil }
        return Self(count: keys.count, keys: keys)
    }

    func acknowledge(defaults: UserDefaults = .standard) {
        let earlier = (defaults.stringArray(forKey: Self.acknowledgedKey) ?? []).filter { !keys.contains($0) }
        defaults.set(Array((earlier + keys).suffix(Self.maximumAcknowledged)), forKey: Self.acknowledgedKey)
    }
}
