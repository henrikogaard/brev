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

struct NewMailNotificationDecision: Equatable, Sendable {
    let shouldDeliver: Bool
    let showPreviews: Bool
    let playSound: Bool
}

struct NewMailNotificationContentPayload: Equatable, Sendable {
    let title: String
    let body: String
    let threadIdentifier: String
    let categoryIdentifier: String
    let userInfo: [String: String]
    let playSound: Bool
}

struct NewMailNotificationMessagePreview: Equatable, Sendable {
    let correspondent: Correspondent
    let subject: String
    let snippet: String
    let receivedAt: Date
}

enum NotificationPermissionPromptPolicy {
    /// Returns whether Brev should prompt the OS notification authorization dialog.
    ///
    /// Prompts once, after the user adds a real account when notifications default
    /// to enabled or when they set a reminder, while system permission has not yet
    /// been requested. Stays silent in demo/mock mode and automated test/snapshot runs.
    static func shouldRequestAuthorization(
        notificationsEnabled: Bool,
        authorizationStatus: BrevNotificationAuthStatus,
        hasRealAccounts: Bool,
        isMockMode: Bool,
        hasPromptedThisSession: Bool,
        canUseSystemNotificationCenter: Bool = BrevLocalNotificationCenter.canUseSystemNotificationCenterInCurrentProcess
    ) -> Bool {
        notificationsEnabled
            && authorizationStatus == .notDetermined
            && hasRealAccounts
            && !isMockMode
            && !hasPromptedThisSession
            && canUseSystemNotificationCenter
    }
}

enum NewMailNotificationPolicy {
    /// Returns whether a live `.messagesAdded` arrival may raise a new-mail alert.
    ///
    /// Only unread messages that arrived in the account's Inbox qualify, so sent
    /// mail, drafts, spam, trash and already-read messages stay silent.
    /// - Parameters:
    ///   - folderID: Folder the backend reported the arrival in.
    ///   - inboxFolderID: The account's `.inbox`-role folder ID, if known.
    ///   - preview: Cached header for the message, if available.
    static func isEligibleLiveArrival(
        folderID: String,
        inboxFolderID: String?,
        preview: MessageHeader?
    ) -> Bool {
        guard let inboxFolderID, folderID == inboxFolderID else { return false }
        return preview?.isRead != true
    }

    static func matchesAlertFilter(
        _ filter: NotificationAlertFilter,
        header: MessageHeader?,
        sourceID: MailSourceID?,
        vipSettings: VIPSenderSettings,
        overrideStore: InboxCategoryOverrideStore = InboxCategoryOverrideStore()
    ) -> Bool {
        switch filter {
        case .allInbox:
            return true
        case .vipsOnly:
            guard let header else { return false }
            return vipSettings.isVIP(email: header.from.email)
        case .primaryAndVIPs:
            guard let header else { return false }
            if vipSettings.isVIP(email: header.from.email) {
                return true
            }
            return InboxClassificationPolicy.classification(
                for: header,
                sourceID: sourceID,
                overrideStore: overrideStore
            ).category == .primary
        }
    }

    /// Headers read at most to choose which live arrivals get an alert.
    static let maxLiveArrivalLookups = 100

    /// The one message an open mail window alerts for when mail arrives: the
    /// first VIP message, or else the first that may alert at all.
    static func windowAlert(
        messageIDs: [String],
        folderID: String,
        inboxFolderID: String?,
        filter: NotificationAlertFilter,
        sourceID: MailSourceID?,
        vipSettings: VIPSenderSettings,
        header: (String) async -> MessageHeader?
    ) async -> (messageID: String, preview: MessageHeader?)? {
        var first: (messageID: String, preview: MessageHeader?)?
        for messageID in messageIDs.prefix(maxLiveArrivalLookups) {
            let preview = await header(messageID)
            guard isEligibleLiveArrival(folderID: folderID, inboxFolderID: inboxFolderID, preview: preview),
                  matchesAlertFilter(filter, header: preview, sourceID: sourceID, vipSettings: vipSettings)
            else { continue }
            if let preview, vipSettings.isVIP(email: preview.from.email) { return (messageID, preview) }
            if first == nil { first = (messageID, preview) }
            if vipSettings.senders.isEmpty { break }
        }
        return first
    }

    /// The mail of one check that gets an alert, in the given order. Every VIP
    /// message does. Other mail fills what is left of `limit`, so a busy inbox
    /// does not flood the screen.
    static func alertSelection<Candidate>(
        from candidates: [Candidate],
        limit: Int,
        isVIP: (Candidate) -> Bool
    ) -> [Candidate] {
        let vipFlags = candidates.map(isVIP)
        var othersLeft = max(0, limit - vipFlags.count { $0 })
        return zip(candidates, vipFlags).compactMap { candidate, isVIP in
            guard !isVIP else { return candidate }
            guard othersLeft > 0 else { return nil }
            othersLeft -= 1
            return candidate
        }
    }

    static func decision(
        settings: NotificationSettings,
        accountID: String,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> NewMailNotificationDecision {
        guard settings.notificationsEnabled else {
            return suppressed(settings: settings)
        }

        let override = settings.accountOverride(for: accountID)
        guard override.notificationsEnabled else {
            return suppressed(settings: settings)
        }

        guard !isQuietHour(settings: settings, now: now, calendar: calendar) else {
            return suppressed(settings: settings)
        }

        return NewMailNotificationDecision(
            shouldDeliver: true,
            showPreviews: settings.showPreviews,
            playSound: settings.soundEnabled && override.soundEnabled
        )
    }

    private static func suppressed(settings: NotificationSettings) -> NewMailNotificationDecision {
        NewMailNotificationDecision(
            shouldDeliver: false,
            showPreviews: settings.showPreviews,
            playSound: false
        )
    }

    private static func isQuietHour(
        settings: NotificationSettings,
        now: Date,
        calendar: Calendar
    ) -> Bool {
        guard settings.quietHoursEnabled else { return false }

        let start = normalizedHour(settings.quietHoursStart)
        let end = normalizedHour(settings.quietHoursEnd)
        let current = calendar.component(.hour, from: now)

        if start == end {
            return true
        }
        if start < end {
            return current >= start && current < end
        }
        return current >= start || current < end
    }

    private static func normalizedHour(_ hour: Int) -> Int {
        ((hour % 24) + 24) % 24
    }

    static func contentPayload(
        correspondent: Correspondent,
        subject: String,
        snippet: String,
        receivedAt: Date,
        messageID: String,
        threadID: String? = nil,
        accountID: String,
        folderID: String? = nil,
        sourceID: MailSourceID? = nil,
        folderName: String?,
        showPreviews: Bool,
        playSound: Bool,
        allowsInlineReply: Bool = false,
        accountMark: AccountMarks.Mark? = nil
    ) -> NewMailNotificationContentPayload {
        var userInfo = NotificationRoutingPolicy.userInfo(
            accountID: accountID,
            folderID: folderID,
            messageID: messageID,
            sourceID: sourceID
        )
        let categoryIdentifier = allowsInlineReply
            ? BrevLocalNotificationCenter.newMailReplyCategoryIdentifier
            : BrevLocalNotificationCenter.newMailCategoryIdentifier

        let trimmedSubject = subject.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedSnippet = snippet.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedThreadIdentifier = threadIdentifier(for: accountID, threadID: threadID)

        if showPreviews {
            let senderName = correspondent.displayName
            let visibleSubject = trimmedSubject.isEmpty
                ? String(localized: "(No subject)", bundle: .module)
                : trimmedSubject

            userInfo["senderName"] = senderName
            userInfo["subject"] = visibleSubject
            if !trimmedSnippet.isEmpty {
                userInfo["snippet"] = trimmedSnippet
            }
            userInfo["date"] = iso8601Formatter.string(from: receivedAt)
            // Read by the expanded notification on iPhone and iPad.
            if let accountMark {
                userInfo["accountName"] = accountMark.name
                userInfo["accountColorLight"] = accountMark.color?.light
                userInfo["accountColorDark"] = accountMark.color?.dark
            }

            return NewMailNotificationContentPayload(
                title: senderName,
                body: visibleSubject,
                threadIdentifier: resolvedThreadIdentifier,
                categoryIdentifier: categoryIdentifier,
                userInfo: userInfo,
                playSound: playSound
            )
        }

        return NewMailNotificationContentPayload(
            title: String(localized: "New mail", bundle: .module),
            body: folderName.map { String(localized: "In \($0)", bundle: .module) }
                ?? String(localized: "Open Brev to read it.", bundle: .module),
            threadIdentifier: resolvedThreadIdentifier,
            categoryIdentifier: categoryIdentifier,
            userInfo: userInfo,
            playSound: playSound
        )
    }

    static func messagePreview(
        messageID: MessageHeader.ID,
        visibleHeaders: [MessageHeader],
        cachedHeaders: [MessageHeader] = [],
        fallbackDate: Date
    ) -> NewMailNotificationMessagePreview {
        guard let header = visibleHeaders.first(where: { $0.id == messageID })
            ?? cachedHeaders.first(where: { $0.id == messageID }) else {
            return NewMailNotificationMessagePreview(
                correspondent: Correspondent(name: nil, email: ""),
                subject: "",
                snippet: "",
                receivedAt: fallbackDate
            )
        }

        return NewMailNotificationMessagePreview(
            correspondent: header.from,
            subject: header.subject,
            snippet: header.snippet,
            receivedAt: header.date
        )
    }

    private static func threadIdentifier(for accountID: String, threadID: String?) -> String {
        let trimmedThreadID = threadID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmedThreadID.isEmpty {
            return "brev.newMail.\(accountID).\(trimmedThreadID)"
        }
        return "brev.newMail.\(accountID)"
    }

    private static let iso8601Formatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()
}
