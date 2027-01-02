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

    private let notificationCenter: BrevLocalNotificationCenter
    private let badgeUpdater: UnreadBadgeUpdater
    private let notificationSettingsProvider: () -> NotificationSettings
    private let vipSettingsProvider: () -> VIPSenderSettings
    private let refreshBackends: @Sendable ([any MailBackend]) async -> String?
    private let postNotification: @MainActor (NewMailAlertDelivery) async -> Void
    private let dismissNotifications: @MainActor (_ accountID: String, _ messageIDs: [String]) -> Void
    private let deliveredRoutes: @MainActor () async -> [NotificationMailRoute]
    private let applyBadgeCount: @MainActor (Int) -> Void
    private let authorizationStatusProvider: @MainActor () async -> BrevNotificationAuthStatus
    private let requestAuthorizationHandler: @MainActor () async -> BrevNotificationAuthStatus
    private let canUseSystemNotificationCenter: () -> Bool
    private let now: @Sendable () -> Date

    /// Starting points of refreshes the system may end early.
    var pendingRefreshes = PendingNewMailRefreshStore.standard
    /// How long a refresh may take before mail it has already saved is announced.
    /// iOS gives a background refresh about 30 seconds, including restoring the accounts.
    var interimAnnouncementDelay: Duration = .seconds(15)

    #if os(macOS)
    /// Reuse the background badge reads for the menu when the mail window is closed.
    var onBadgeSections: (([MailSourceSection], NotificationSettings) -> Void)?
    #endif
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

        case .folderRefreshed, .accountConnected, .accountDisconnected, .mailboxChanged:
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

        let alerts = await deliveredRoutes()
        // Each account is announced as soon as it is done, so one that waits for its
        // provider does not hold back the others.
        let failure = await withTaskGroup(of: String?.self) { group in
            for backend in backends {
                group.addTask { @MainActor in
                    let failure = await self.refreshAndAnnounce(backend, alerts: alerts)
                    self.scheduleBadgeRefresh(changed: backend, backends: backends)
                    return failure
                }
            }
            var firstFailure: String?
            for await failure in group where firstFailure == nil {
                firstFailure = failure
            }
            return firstFailure
        }
        // Out of time: leave the badge to the update scheduled above.
        guard !Task.isCancelled else { return failure }
        await refreshUnreadBadge(backends: backends)
        return failure
    }

    /// Forgets refreshes the system ended early. Call it when the app opens: mail they
    /// saved is then in view and no longer needs an alert.
    public func discardInterruptedRefreshes() {
        pendingRefreshes?.removeAll()
    }

    private func refreshAndAnnounce(_ backend: any MailBackend, alerts: [NotificationMailRoute]) async -> String? {
        let accountID = backend.account.id
        let baseline: CachedInboxBaseline
        let startedAt: Date
        if let interrupted = pendingRefreshes?.pendingRefresh(accountID: accountID) {
            // Counts mail the interrupted refresh saved as new mail in this one.
            baseline = interrupted.baseline
            startedAt = interrupted.startedAt
        } else {
            startedAt = now()
            guard let snapshot = await CachedInboxBaseline.snapshot(for: backend) else {
                return await refreshBackends([backend])
            }
            baseline = snapshot
            pendingRefreshes?.begin(baseline: snapshot, startedAt: startedAt)
        }

        // A provider that makes Brev wait can use up all the time iOS gives. Mail saved
        // before that is announced on the way.
        let interimAnnouncement = Task { [interimAnnouncementDelay] in
            guard await (try? Task.sleep(for: interimAnnouncementDelay)) != nil else { return }
            await reconcilePostRefreshNotifications(
                for: backend, baseline: baseline, alerts: alerts, refreshStartedAt: startedAt
            )
        }
        let failure = await refreshBackends([backend])
        interimAnnouncement.cancel()
        await interimAnnouncement.value

        await reconcilePostRefreshNotifications(
            for: backend, baseline: baseline, alerts: alerts, refreshStartedAt: startedAt
        )
        if !Task.isCancelled { pendingRefreshes?.finish(accountID: accountID) }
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
        badgeTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            guard let self else { return }
            let backends = pendingBadgeBackends
            pendingBadgeBackends.removeAll()
            badgeTask = nil
            await updateBadge(backends: backends, revision: badgeRevision)
        }
    }

    deinit { badgeTask?.cancel() }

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
            // An account that is offline keeps counting with what is stored.
            var folders = try? await backend.folders()
            if folders == nil { folders = try? await backend.cachedFolders() }
            guard let folders else { continue }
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
        #if os(macOS)
        onBadgeSections?(Array(sections.values), settings)
        #endif
        let total = MailBadgePresentation.unreadCount(
            folders: [],
            sourceSections: Array(sections.values),
            settings: settings
        )
        applyBadgeCount(total)
    }

    // MARK: Private

    private func deliverLiveArrivals(
        folderID: String,
        messageIDs: [String],
        backend: any MailBackend
    ) async {
        guard !messageIDs.isEmpty else { return }
        guard let folders = try? await backend.folders(),
              let inbox = folders.first(where: { $0.role == .inbox }),
              NewMailNotificationPolicy.isEligibleLiveArrival(
                  folderID: folderID,
                  inboxFolderID: inbox.id,
                  preview: nil
              )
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
        // A notification reply sends at once: Undo Send applies to the
        // compose window and the reader, which can show the Undo control.
        let canInlineReply = supportsCachedHeaders
            && backend.capabilities.contains(.smtpOAuth)

        var candidates: [(messageID: String, preview: MessageHeader?)] = []
        for messageID in messageIDs.prefix(NewMailNotificationPolicy.maxLiveArrivalLookups) {
            let preview = await cachedProvider?.cachedMessageHeader(
                messageID: messageID,
                folderID: folderID
            )
            guard NewMailNotificationPolicy.isEligibleLiveArrival(
                folderID: folderID,
                inboxFolderID: inbox.id,
                preview: preview
            ) else {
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
            candidates.append((messageID, preview))
        }
        let selected = NewMailNotificationPolicy.alertSelection(
            from: candidates,
            limit: Self.maxAlertsPerBackgroundCycle
        ) { candidate in
            candidate.preview.map { vipSettings.isVIP(email: $0.from.email) } ?? false
        }

        for (messageID, preview) in selected {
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

    private func reconcilePostRefreshNotifications(
        for backend: any MailBackend,
        baseline: CachedInboxBaseline,
        alerts: [NotificationMailRoute],
        refreshStartedAt: Date
    ) async {
        guard let folders = try? await backend.folders(),
              let inbox = folders.first(where: { $0.id == baseline.inboxFolderID }),
              let provider = backend.extensionService(CachedMessageHeaderProviding.self),
              await ((try? backend.currentMailbox().id) ?? backend.account.id) == baseline.sourceID.mailboxID
        else { return }

        guard let arrivals = try? await baseline.arrivals(
            in: inbox,
            backend: backend,
            provider: provider,
            refreshStartedAt: refreshStartedAt
        ) else { return }
        let dismissed = await baseline.dismissedAlerts(alerts, in: inbox, provider: provider)
        if !dismissed.isEmpty { dismissNotifications(backend.account.id, dismissed) }

        let newlyArrivedUnread = arrivals.filter { !$0.isRead }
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
        // A notification reply sends at once; see the comment above.
        let canInlineReply = backend.capabilities.contains(.smtpOAuth)

        let wanted = newlyArrivedUnread.filter { header in
            NewMailNotificationPolicy.matchesAlertFilter(
                settings.alertFilter,
                header: header,
                sourceID: baseline.sourceID,
                vipSettings: vipSettings
            )
        }
        let selected = NewMailNotificationPolicy.alertSelection(
            from: wanted,
            limit: Self.maxAlertsPerBackgroundCycle
        ) { vipSettings.isVIP(email: $0.from.email) }

        for header in selected {
            let isAnnounced = pendingRefreshes?.pendingRefresh(accountID: backend.account.id)?
                .announcedMessageIDs.contains(header.id) ?? false
            guard !isAnnounced, markNotifiedIfNew(accountID: backend.account.id, messageID: header.id) else {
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
            pendingRefreshes?.recordAnnounced(accountID: backend.account.id, messageID: header.id)
        }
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
