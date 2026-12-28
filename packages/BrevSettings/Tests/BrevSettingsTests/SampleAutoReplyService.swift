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

/// A mail provider that keeps one automatic reply.
final class SampleAutoReplyService: AutoReplyManaging, @unchecked Sendable {
    let autoReplyFeatures: AutoReplyFeatures
    /// What the next calls run into, in this order. After that they succeed.
    var failures: [any Error] = []
    private(set) var requests: [VacationResponderDraft] = []
    private var reply: VacationResponderSettings?

    init(_ reply: VacationResponderSettings? = nil, features: AutoReplyFeatures = [.subject, .schedule]) {
        self.reply = reply
        autoReplyFeatures = features
    }

    func vacationResponderSettings(for _: MailSourceID) async throws -> [VacationResponderSettings] {
        if !failures.isEmpty { throw failures.removeFirst() }
        return reply.map { [$0] } ?? []
    }

    func saveVacationResponder(_ draft: VacationResponderDraft, sourceID _: MailSourceID) async throws
        -> VacationResponderSettings {
        requests.append(draft)
        if !failures.isEmpty { throw failures.removeFirst() }
        let saved = VacationResponderSettings(
            id: draft.id ?? "new", name: draft.name, isEnabled: draft.isEnabled, message: draft.message, subject: draft.subject
        )
        reply = saved
        return saved
    }

    func deleteVacationResponder(id _: String, sourceID _: MailSourceID) async throws {
        if !failures.isEmpty { throw failures.removeFirst() }
        reply?.isEnabled = false
    }

    func resetVacationResponderCounter(id _: String, sourceID _: MailSourceID) async throws {}
}
