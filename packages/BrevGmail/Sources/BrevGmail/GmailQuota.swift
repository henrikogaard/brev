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

/// Who is waiting for the answer to a Gmail request.
enum GmailRequestPriority: Sendable {
    /// The user asked for it, such as opening a message or scrolling a folder.
    case userInitiated
    /// Brev catches up with the mailbox. It leaves room for what the user does meanwhile.
    case background

    /// The priority of requests made in the current task.
    @TaskLocal static var current: GmailRequestPriority = .userInitiated
}

/// What Gmail charges for each request, from Google's list in force since 1 May 2026.
///
/// Google gives each user 6,000 units a minute in an app, shared by all of that user's devices.
enum GmailQuotaCost {
    /// Units for one `messages.get`, also inside a batch.
    static func message(format: GmailMessageFormat) -> Int {
        switch format {
        case .metadata, .minimal: 20
        default: 60
        }
    }

    /// Units for one request.
    static func units(for request: GmailAPIRequest) -> Int {
        // "/users/me/messages/123/modify" → ["messages", "123", "modify"]
        let parts = request.path.split(separator: "/").dropFirst(2).map(String.init)
        guard let resource = parts.first else { return 5 }
        let format = request.queryItems.first { $0.name == "format" }?.value
        let isLight = format == GmailMessageFormat.metadata.rawValue || format == GmailMessageFormat.minimal.rawValue
        let isRead = request.method == .get
        switch (resource, parts.last ?? resource) {
        case ("profile", _): return 1
        case ("history", _): return 2
        case ("labels", _): return isRead ? 1 : 5
        case ("settings", _): return isRead ? 1 : 5
        case ("messages", "send"), ("drafts", "send"): return 100
        case ("messages", "batchModify"), ("messages", "batchDelete"): return 50
        case ("messages", "messages") where isRead: return 5
        case ("messages", "modify"), ("messages", "untrash"): return 5
        case ("messages", "trash"): return 20
        case ("messages", _):
            if request.method == .delete { return 10 }
            return parts.contains("attachments") || isLight ? 20 : 60
        case ("threads", _):
            guard isRead, parts.count > 1 else { return 10 }
            return isLight ? 40 : 120
        case ("drafts", _):
            switch request.method {
            case .get: return parts.count == 1 ? 5 : (isLight ? 20 : 60)
            case .put, .patch: return 15
            case .post, .delete: return 10
            }
        default: return 5
        }
    }
}

/// The units one account has spent in the last minute.
///
/// Google counts per minute and refuses everything once the limit is reached, also the message the user is trying to open.
/// Counting here lets background work wait before that happens.
final class GmailQuotaWindow: @unchecked Sendable {
    /// Google's limit for one user per minute.
    static let limit = 6000
    /// Lists the user waits for stop here, so that opening a message always fits.
    static let listCeiling = 5400
    /// Background work stops here. The rest is for the user, on this device and on others.
    static let backgroundCeiling = 3600
    private static let length: TimeInterval = 60

    private let lock = NSLock()
    private var spent: [(at: Date, units: Int)] = []

    /// Books `units` when they fit below `ceiling`. Otherwise it books nothing and returns how long to wait.
    func reserve(_ units: Int, below ceiling: Int, at now: Date) -> TimeInterval? {
        lock.withLock {
            // An entry from the future means that the clock was set back.
            spent.removeAll { now.timeIntervalSince($0.at) >= Self.length || $0.at > now }
            var total = spent.reduce(0) { $0 + $1.units }
            if total + units <= ceiling || spent.isEmpty {
                spent.append((now, units))
                return nil
            }
            for entry in spent {
                total -= entry.units
                if total + units <= ceiling { return entry.at.addingTimeInterval(Self.length).timeIntervalSince(now) }
            }
            return Self.length
        }
    }

    /// Books `units` that are spent whatever the total is.
    func record(_ units: Int, at now: Date) {
        lock.withLock { spent.append((now, units)) }
    }

    /// Units booked in the minute before `now`.
    func total(at now: Date) -> Int {
        lock.withLock { spent.filter { now.timeIntervalSince($0.at) < Self.length }.reduce(0) { $0 + $1.units } }
    }
}
