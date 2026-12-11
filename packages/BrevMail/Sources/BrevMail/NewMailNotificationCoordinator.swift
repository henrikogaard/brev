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

/// Delivered notification payload produced by `NewMailNotificationCoordinator`.
public struct NewMailAlertDelivery: Equatable, Sendable {
    /// Local message identifier.
    public let messageID: String
    /// Conversation/thread identifier used for notification grouping, when available.
    public let threadID: String?
    /// Sender metadata.
    public let from: Correspondent
    /// Message subject line.
    public let subject: String
    /// Preview snippet.
    public let snippet: String
    /// Receipt timestamp.
    public let receivedAt: Date
    /// Account identifier.
    public let accountID: String
    /// Inbox folder identifier.
    public let folderID: String
    /// Localized Inbox display name.
    public let folderName: String
    /// Whether previews may be shown in the notification banner.
    public let showPreviews: Bool
    /// Whether sound should accompany the alert.
    public let playSound: Bool
    /// Whether inline reply is available on this alert.
    public let allowsInlineReply: Bool

    /// Creates a delivered alert record.
    public init(
        messageID: String,
        threadID: String?,
        from: Correspondent,
        subject: String,
        snippet: String,
        receivedAt: Date,
        accountID: String,
        folderID: String,
        folderName: String,
        showPreviews: Bool,
        playSound: Bool,
        allowsInlineReply: Bool
    ) {
        self.messageID = messageID
        self.threadID = threadID
        self.from = from
        self.subject = subject
        self.snippet = snippet
        self.receivedAt = receivedAt
        self.accountID = accountID
        self.folderID = folderID
        self.folderName = folderName
        self.showPreviews = showPreviews
        self.playSound = playSound
        self.allowsInlineReply = allowsInlineReply
    }
}

/// Session-owned coordinator for scene-less new-mail notifications, cross-device
/// notification dismissal, first-account permission prompting, and background
/// unread badge updates on both macOS (including windowless background mode) and
/// iOS (`BGAppRefreshTask`).
@MainActor
public final class NewMailNotificationCoordinator {
    private static let maxDeliveredHistory = 500
    private static let maxAlertsPerBackgroundCycle = 5
    private static let emptyCacheArrivalWindow: TimeInterval = 15 * 60

    private let notificationCenter: BrevLocalNotificationCenter
    private let badgeUpdater: UnreadBadgeUpdater
    private let notificationSettingsProvider: () -> NotificationSettings
    private let vipSettingsProvider: () -> VIPSenderSettings
    private let undoSendDelaySecondsProvider: () -> Int
    private let refreshBackends: @Sendable ([any MailBackend]) async -> String?
    private let postNotification: @MainActor (NewMailAlertDelivery) async -> Void
    private let dismissNotifications: @MainActor (_ accountID: String, _ messageIDs: [String]) -> Void
    private let deliveredRoutes: @MainActor () async -> [NotificationMailRoute]
    private let applyBadgeCount: @MainActor (Int) -> Void
    private let authorizationStatusProvider: @MainActor () async -> BrevNotificationAuthStatus
    private let requestAuthorizationHandler: @MainActor () async -> BrevNotificationAuthStatus
    private let canUseSystemNotificationCenter: () -> Bool
    private let now: @Sendable () -> Date

    private var badgeSections: [ObjectIdentifier: MailSourceSection] = [:]
    private var pendingBadgeBackends: [any MailBackend] = []
    private var badgeRevision = 0
    private var badgeTask: Task<Void, Never>?

    private var hasPromptedAuthorization = false
    private var deliveredKeys: Set<String> = []
    private var deliveredKeyOrder: [String] = []

    /// Creates a notification coordinator with injectable delivery, badge, and settings seams.
    public init(
        notificationCenter: BrevLocalNotificationCenter? = nil,
        badgeUpdater: UnreadBadgeUpdater? = nil,
        notificationSettingsProvider: @escaping () -> NotificationSettings = { NotificationSettings.load() },
        vipSettingsProvider: @escaping () -> VIPSenderSettings = { VIPSenderSettings.load() },
        undoSendDelaySecondsProvider: @escaping () -> Int = { ComposeUndoSendPolicy.delaySeconds() },
        refreshBackends: (@Sendable ([any MailBackend]) async -> String?)? = nil,
        postNotification: (@MainActor (NewMailAlertDelivery) async -> Void)? = nil,
        dismissNotifications: (@MainActor (_ accountID: String, _ messageIDs: [String]) -> Void)? = nil,
        deliveredRoutes: (@MainActor () async -> [NotificationMailRoute])? = nil,
        applyBadgeCount: (@MainActor (Int) -> Void)? = nil,
        authorizationStatusProvider: (@MainActor () async -> BrevNotificationAuthStatus)? = nil,
        requestAuthorizationHandler: (@MainActor () async -> BrevNotificationAuthStatus)? = nil,
        canUseSystemNotificationCenter: (() -> Bool)? = nil,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        let resolvedCenter = notificationCenter ?? BrevLocalNotificationCenter()
        let resolvedBadgeUpdater = badgeUpdater ?? UnreadBadgeUpdater()
        self.notificationCenter = resolvedCenter
        self.badgeUpdater = resolvedBadgeUpdater
        self.notificationSettingsProvider = notificationSettingsProvider
        self.vipSettingsProvider = vipSettingsProvider
        self.undoSendDelaySecondsProvider = undoSendDelaySecondsProvider
        self.refreshBackends = refreshBackends ?? { backends in
            await MailFetchScheduler.performBackgroundRefresh(backends: backends)
        }
        self.postNotification = postNotification ?? { delivery in
            await resolvedCenter.postNewMailNotification(
                from: delivery.from,
                subject: delivery.subject,
                snippet: delivery.snippet,
                receivedAt: delivery.receivedAt,
                messageID: delivery.messageID,
                threadID: delivery.threadID,
                accountID: delivery.accountID,
                folderID: delivery.folderID,
                folderName: delivery.folderName,
                showPreviews: delivery.showPreviews,
                playSound: delivery.playSound,
                allowsInlineReply: delivery.allowsInlineReply
            )
        }
        self.dismissNotifications = dismissNotifications ?? { accountID, messageIDs in
            resolvedCenter.dismissDeliveredNewMailNotifications(
                accountID: accountID,
                messageIDs: messageIDs
            )
        }
        self.deliveredRoutes = deliveredRoutes ?? { await resolvedCenter.deliveredNewMailRoutes() }
        self.applyBadgeCount = applyBadgeCount ?? { count in
            resolvedBadgeUpdater.updateBadge(totalUnread: count)
        }
        self.authorizationStatusProvider = authorizationStatusProvider ?? {
            await resolvedCenter.currentAuthorizationStatus()
            return resolvedCenter.authorizationStatus
        }
        self.requestAuthorizationHandler = requestAuthorizationHandler ?? {
            await resolvedCenter.requestAuthorization()
        }
        self.canUseSystemNotificationCenter = canUseSystemNotificationCenter ?? {
            BrevLocalNotificationCenter.canUseSystemNotificationCenterInCurrentProcess
        }
        self.now = now
    }

    /// Prompts OS notification permission once after a real account connects
    /// when notifications default to on and permission has not yet been requested.
    @discardableResult
    public func requestAuthorizationAfterFirstAccountIfNeeded(
        hasRealAccounts: Bool,
        isMockMode: Bool
    ) async -> Bool {
        let settings = notificationSettingsProvider()
        let status = await authorizationStatusProvider()
        guard NotificationPermissionPromptPolicy.shouldRequestAuthorization(
            notificationsEnabled: settings.notificationsEnabled,
            authorizationStatus: status,
            hasRealAccounts: hasRealAccounts,
            isMockMode: isMockMode,
            hasPromptedThisSession: hasPromptedAuthorization,
            canUseSystemNotificationCenter: canUseSystemNotificationCenter()
        ) else {
            return false
        }
        hasPromptedAuthorization = true
        _ = await requestAuthorizationHandler()
        return true
    }

    /// Processes a live backend event without requiring an open mail window:
    /// posts eligible Inbox arrivals, auto-dismisses read/removed alerts, and
    /// keeps the unread badge current.
    public func handleBackendEvent(
        _ event: MailEvent,
        from backend: any MailBackend,
        allBackends: [any MailBackend]
    ) async {
        switch event {
        case .messagesAdded(let folderID, let messageIDs):
            await deliverLiveArrivals(
                folderID: folderID,
                messageIDs: messageIDs,
                backend: backend
            )
            scheduleBadgeRefresh(changed: backend, backends: allBackends)

        case .messagesUpdated(let folderID, let messageIDs):
            await dismissReadMessages(
                folderID: folderID,
                messageIDs: messageIDs,
                backend: backend
            )
            scheduleBadgeRefresh(changed: backend, backends: allBackends)

        case .messagesRemoved(_, let messageIDs):
            dismissNotifications(backend.account.id, messageIDs)
            scheduleBadgeRefresh(changed: backend, backends: allBackends)

        case .folderRefreshed:
            scheduleBadgeRefresh(changed: backend, backends: allBackends)

        default:
            break
        }
    }

    /// Performs a scene-less background refresh (used by iOS `BGAppRefreshTask`
    /// and macOS `NSBackgroundActivityScheduler`), diffs pre/post cached Inbox
    /// headers, posts local notifications for genuinely newly arrived unread mail,
    /// auto-dismisses alerts read/archived elsewhere, and updates the app badge.
    @discardableResult
    public func performBackgroundRefreshWithNotifications(
        backends: [any MailBackend]
    ) async -> String? {
        guard !backends.isEmpty else { return nil }

        let refreshStartedAt = now()
        let alerts = await deliveredRoutes()
        var baselinesByAccountID: [String: CachedInboxBaseline] = [:]
        for backend in backends {
            if let baseline = await snapshotCachedInboxBaseline(for: backend) {
                baselinesByAccountID[backend.account.id] = baseline
            }
        }

        let failure = await refreshBackends(backends)

        for backend in backends {
            if let baseline = baselinesByAccountID[backend.account.id] {
                await reconcilePostRefreshNotifications(
                    for: backend,
                    baseline: baseline,
                    alerts: alerts,
                    refreshStartedAt: refreshStartedAt
                )
            }
        }

        await refreshUnreadBadge(backends: backends)
        return failure
    }

    /// Recomputes and applies the app-icon / Dock unread badge across `backends`.
    public func refreshUnreadBadge(backends: [any MailBackend]) async {
        badgeTask?.cancel()
        badgeTask = nil
        pendingBadgeBackends.removeAll()
        badgeSections.removeAll()
        badgeRevision &+= 1
        await updateBadge(backends: backends, revision: badgeRevision)
    }

    private func scheduleBadgeRefresh(changed backend: any MailBackend, backends: [any MailBackend]) {
        badgeSections.removeValue(forKey: ObjectIdentifier(backend))
        badgeRevision &+= 1
        pendingBadgeBackends = backends
        guard badgeTask == nil else { return }
        badgeTask = Task {
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            badgeTask = nil
            await updateBadge(backends: pendingBadgeBackends, revision: badgeRevision)
        }
    }

    private func updateBadge(backends: [any MailBackend], revision: Int) async {
        let settings = notificationSettingsProvider()
        guard settings.badgeEnabled, settings.badgePolicy != .off else {
            applyBadgeCount(0)
            return
        }
        let visible = Set(backends.map(ObjectIdentifier.init))
        var sections = badgeSections.filter { visible.contains($0.key) }
        for backend in backends where sections[ObjectIdentifier(backend)] == nil {
            guard revision == badgeRevision, !Task.isCancelled else { return }
            guard let folders = try? await backend.folders() else { continue }
            let mailbox = await (try? backend.currentMailbox()) ?? Mailbox(
                id: backend.account.id,
                email: backend.account.emailAddress,
                displayName: backend.account.displayName,
                isPrimary: true
            )
            sections[ObjectIdentifier(backend)] = MailSourceSection(
                id: MailSourceID(accountID: backend.account.id, mailboxID: mailbox.id),
                account: backend.account, mailbox: mailbox, folders: folders
            )
        }
        guard revision == badgeRevision, !Task.isCancelled else { return }
        badgeSections = sections
        let total = MailBadgePresentation.unreadCount(
            folders: [],
            sourceSections: Array(sections.values),
            settings: settings
        )
        applyBadgeCount(total)
    }

    // MARK: Private

    private struct CachedInboxBaseline {
        let inboxFolderID: String
        let inboxFolderName: String
        let sourceID: MailSourceID
        let messageIDs: Set<String>
        let latestCachedDate: Date?
        let maxCachedIMAPUID: UInt32?
    }

    private func deliverLiveArrivals(
        folderID: String,
        messageIDs: [String],
        backend: any MailBackend
    ) async {
        guard !messageIDs.isEmpty else { return }
        guard let folders = try? await backend.folders(),
              let inbox = folders.first(where: { $0.role == .inbox }),
              inbox.id == folderID
        else {
            return
        }

        let settings = notificationSettingsProvider()
        let decision = NewMailNotificationPolicy.decision(
            settings: settings,
            accountID: backend.account.id,
            now: now()
        )
        guard decision.shouldDeliver else { return }

        let mailboxID = await (try? backend.currentMailbox().id) ?? backend.account.id
        let sourceID = MailSourceID(accountID: backend.account.id, mailboxID: mailboxID)
        let vipSettings = vipSettingsProvider()
        let supportsCachedHeaders = backend.extendedCapabilities.contains(.cachedMessageHeaders)
        let cachedProvider = supportsCachedHeaders
            ? backend.extensionService(CachedMessageHeaderProviding.self)
            : nil
        let canInlineReply = supportsCachedHeaders
            && backend.capabilities.contains(.smtpOAuth)
            && NotificationInlineReplyAvailabilityPolicy.allows(
                undoSendDelaySeconds: undoSendDelaySecondsProvider()
            )

        for messageID in messageIDs.prefix(Self.maxAlertsPerBackgroundCycle) {
            let preview = await cachedProvider?.cachedMessageHeader(
                messageID: messageID,
                folderID: folderID
            )
            if preview?.isRead == true {
                continue
            }
            guard NewMailNotificationPolicy.matchesAlertFilter(
                settings.alertFilter,
                header: preview,
                sourceID: sourceID,
                vipSettings: vipSettings
            ) else {
                continue
            }
            guard markNotifiedIfNew(accountID: backend.account.id, messageID: messageID) else {
                continue
            }
            await postNotification(
                NewMailAlertDelivery(
                    messageID: messageID,
                    threadID: preview?.threadID,
                    from: preview?.from ?? Correspondent(name: nil, email: ""),
                    subject: preview?.subject ?? "",
                    snippet: preview?.snippet ?? "",
                    receivedAt: preview?.date ?? now(),
                    accountID: backend.account.id,
                    folderID: folderID,
                    folderName: inbox.name,
                    showPreviews: decision.showPreviews,
                    playSound: decision.playSound,
                    allowsInlineReply: canInlineReply && preview != nil
                )
            )
        }
    }

    private func dismissReadMessages(
        folderID: String,
        messageIDs: [String],
        backend: any MailBackend
    ) async {
        guard !messageIDs.isEmpty,
              backend.extendedCapabilities.contains(.cachedMessageHeaders),
              let provider = backend.extensionService(CachedMessageHeaderProviding.self)
        else {
            return
        }
        var readIDs: [String] = []
        for messageID in messageIDs {
            if let header = await provider.cachedMessageHeader(messageID: messageID, folderID: folderID),
               header.isRead {
                readIDs.append(messageID)
            }
        }
        if !readIDs.isEmpty {
            dismissNotifications(backend.account.id, readIDs)
        }
    }

    private func snapshotCachedInboxBaseline(for backend: any MailBackend) async -> CachedInboxBaseline? {
        guard backend.extendedCapabilities.contains(.cachedMessageHeaders),
              let folders = try? await backend.folders(),
              let inbox = folders.first(where: { $0.role == .inbox })
        else {
            return nil
        }
        let mailboxID = await (try? backend.currentMailbox().id) ?? backend.account.id
        let sourceID = MailSourceID(accountID: backend.account.id, mailboxID: mailboxID)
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
                maxUID = cachedHeaders.compactMap { PushWakeCoordinator.extractIMAPUID(from: $0.id, folderID: inbox.id) }.max()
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

    private func reconcilePostRefreshNotifications(
        for backend: any MailBackend,
        baseline: CachedInboxBaseline,
        alerts: [NotificationMailRoute],
        refreshStartedAt: Date
    ) async {
        guard let folders = try? await backend.folders(),
              let inbox = folders.first(where: { $0.id == baseline.inboxFolderID }),
              let provider = backend.extensionService(CachedMessageHeaderProviding.self),
              await (try? backend.currentMailbox().id) == baseline.sourceID.mailboxID
        else { return }

        let freshDeliveryIDs = await provider.freshDeliveryMessageIDs(since: refreshStartedAt)
        var candidates: [String: MessageHeader] = [:]
        do {
            let headers: [MessageHeader]
            if let bounded = backend.extensionService(BoundedCachedHeaderProviding.self) {
                // The old watermark excludes already-cached arrivals, even when many share a date.
                let cutoff = baseline.latestCachedDate
                    .map { Date(timeIntervalSinceReferenceDate: $0.timeIntervalSinceReferenceDate.nextUp) }
                    ?? refreshStartedAt.addingTimeInterval(-Self.emptyCacheArrivalWindow)
                headers = try await bounded.cachedMessageHeaders(
                    in: inbox,
                    sourceID: baseline.sourceID,
                    limit: Int.max,
                    since: cutoff
                )
            } else {
                headers = try await backend.cachedMessageHeaders(in: inbox, sourceID: baseline.sourceID)
            }
            for header in headers {
                candidates[header.id] = header
            }
            if let watermark = baseline.maxCachedIMAPUID, let source = backend.extensionService(CachedInboxUIDProviding.self) {
                for header in try await source.cachedHeaders(in: inbox, afterUID: watermark) {
                    candidates[header.id] = header
                }
            }
        } catch { return }
        for id in freshDeliveryIDs where candidates[id] == nil {
            candidates[id] = await provider.cachedMessageHeader(messageID: id, folderID: inbox.id)
        }
        var dismissed: [String] = []
        for alert in alerts where alert.accountID == backend.account.id && alert.folderID == inbox.id
            && (alert.sourceID == nil || alert.sourceID == baseline.sourceID) {
            let header = await provider.cachedMessageHeader(messageID: alert.messageID, folderID: inbox.id)
            if header?.isRead != false { dismissed.append(alert.messageID) }
        }
        if !dismissed.isEmpty { dismissNotifications(backend.account.id, dismissed) }

        let newlyArrivedUnread = candidates.values
            .filter { header in
                !header.isRead && isGenuineNewArrival(
                    header,
                    inboxFolderID: inbox.id,
                    baseline: baseline,
                    freshDeliveryIDs: freshDeliveryIDs,
                    refreshStartedAt: refreshStartedAt
                )
            }
            .sorted { $0.date > $1.date }

        guard !newlyArrivedUnread.isEmpty else { return }

        let settings = notificationSettingsProvider()
        let decision = NewMailNotificationPolicy.decision(
            settings: settings,
            accountID: backend.account.id,
            now: now()
        )
        guard decision.shouldDeliver else { return }

        let vipSettings = vipSettingsProvider()
        let canInlineReply = backend.capabilities.contains(.smtpOAuth)
            && NotificationInlineReplyAvailabilityPolicy.allows(
                undoSendDelaySeconds: undoSendDelaySecondsProvider()
            )

        for header in newlyArrivedUnread.prefix(Self.maxAlertsPerBackgroundCycle) {
            guard NewMailNotificationPolicy.matchesAlertFilter(
                settings.alertFilter,
                header: header,
                sourceID: baseline.sourceID,
                vipSettings: vipSettings
            ) else {
                continue
            }
            guard markNotifiedIfNew(accountID: backend.account.id, messageID: header.id) else {
                continue
            }
            await postNotification(
                NewMailAlertDelivery(
                    messageID: header.id,
                    threadID: header.threadID,
                    from: header.from,
                    subject: header.subject,
                    snippet: header.snippet,
                    receivedAt: header.date,
                    accountID: backend.account.id,
                    folderID: inbox.id,
                    folderName: baseline.inboxFolderName,
                    showPreviews: decision.showPreviews,
                    playSound: decision.playSound,
                    allowsInlineReply: canInlineReply
                )
            )
        }
    }

    private func isGenuineNewArrival(
        _ header: MessageHeader,
        inboxFolderID: String,
        baseline: CachedInboxBaseline,
        freshDeliveryIDs: Set<MessageHeader.ID>,
        refreshStartedAt: Date
    ) -> Bool {
        guard !baseline.messageIDs.contains(header.id) else { return false }
        if freshDeliveryIDs.contains(header.id) {
            return true
        }
        if baseline.messageIDs.isEmpty {
            let cutoff = refreshStartedAt.addingTimeInterval(-Self.emptyCacheArrivalWindow)
            return header.date >= cutoff
        }
        if let latestDate = baseline.latestCachedDate, header.date > latestDate {
            return true
        }
        if let maxUID = baseline.maxCachedIMAPUID,
           let candidateUID = PushWakeCoordinator.extractIMAPUID(from: header.id, folderID: inboxFolderID),
           candidateUID > maxUID {
            return true
        }
        return false
    }

    private func markNotifiedIfNew(accountID: String, messageID: String) -> Bool {
        let key = "\(accountID)|\(messageID)"
        guard deliveredKeys.insert(key).inserted else { return false }
        deliveredKeyOrder.append(key)
        if deliveredKeyOrder.count > Self.maxDeliveredHistory {
            let overflow = deliveredKeyOrder.count - Self.maxDeliveredHistory
            for removed in deliveredKeyOrder.prefix(overflow) {
                deliveredKeys.remove(removed)
            }
            deliveredKeyOrder.removeFirst(overflow)
        }
        return true
    }
}
