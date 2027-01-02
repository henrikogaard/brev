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
import BrevThemes
import BrevWidgets
import Foundation
#if canImport(WidgetKit)
import WidgetKit
#endif

/// Writes `WidgetSnapshot.json` into the shared App Group container so
/// Home Screen widgets can render the unified inbox without touching
/// Brev's stores, sync engine, or the network (ADR-0083).
///
/// Called from the same choke point as the app-icon badge update: the
/// unread total is derived through `MailBadgePresentation` so the
/// widget always shows exactly the number the badge shows. Message
/// previews are pulled from each backend's *cached* inbox headers —
/// publishing must never trigger network I/O — and are omitted entirely
/// when the user disables notification previews.
@MainActor
public final class WidgetSnapshotPublisher {
    /// Newest previews the widget keeps, per ADR-0083's narrow scope.
    public static let previewLimit = 3
    /// Upper bound on cached headers fetched per inbox so publishing never
    /// triggers an unbounded `limit: Int.max` full-folder SQLite scan.
    public static let headerFetchLimit = 25

    /// The publisher for the App Group file. Windows and the session share it,
    /// so removing an account also stops a publish another window had queued.
    public static let shared = WidgetSnapshotPublisher()

    private struct Input {
        let folders: [Folder]
        let sourceSections: [MailSourceSection]
        let backends: [any MailBackend]
        let settings: NotificationSettings

        /// Nil when only removed accounts are left.
        func removing(_ accountIDs: Set<BrevAccount.ID>) -> Input? {
            let sections = sourceSections.filter { !accountIDs.contains($0.account.id) }
            // The folders alone would count the removed account's unread mail.
            guard !sections.isEmpty || sourceSections.isEmpty else { return nil }
            return Input(
                folders: folders,
                sourceSections: sections,
                backends: backends.filter { !accountIDs.contains($0.account.id) },
                settings: settings
            )
        }
    }

    private let store: WidgetSnapshotStore
    /// What the mailbox last asked to publish, kept to rebuild the snapshot without a removed account.
    private var lastInput: Input?
    private var removedAccountIDs: Set<BrevAccount.ID> = []
    /// The last payload written; identical snapshots skip the write and
    /// the `WidgetCenter` reload so badge refreshes stay cheap.
    private var lastPublished: WidgetSnapshot?

    public init(store: WidgetSnapshotStore = WidgetSnapshotStore()) {
        self.store = store
    }

    /// Chain of queued commits — each publish awaits the previous one
    /// before writing, so commits land strictly in call order and the
    /// newest snapshot always wins the shared file.
    private var commitTail: Task<Void, Never>?

    /// Derives and persists a snapshot if its content differs from the
    /// last one this session published.
    public func publish(
        folders: [Folder],
        sourceSections: [MailSourceSection],
        backends: [any MailBackend],
        settings: NotificationSettings
    ) async {
        let input = Input(folders: folders, sourceSections: sourceSections, backends: backends, settings: settings)
        lastInput = input
        AccountMarks.update(from: sourceSections)
        await enqueue(input)
    }

    /// Takes an account's mail out of the widget at once, then publishes what the other accounts have.
    public func accountRemoved(_ accountID: BrevAccount.ID) async {
        removedAccountIDs.insert(accountID)
        clear()
        lastInput = lastInput?.removing(removedAccountIDs)
        if let lastInput { await enqueue(lastInput) }
    }

    /// Lets an account that is signed in again back into the widget.
    public func accountAdded(_ accountID: BrevAccount.ID) {
        removedAccountIDs.remove(accountID)
    }

    /// Draws the widget again in the theme chosen now.
    public func appearanceChanged() async {
        guard let lastInput, lastPublished?.palette != Self.palette() else { return }
        await enqueue(lastInput)
    }

    /// Empties the widget.
    public func clear() {
        lastPublished = nil
        store.clear()
        reloadWidgets()
    }

    private func enqueue(_ input: Input) async {
        let prior = commitTail
        let commit = Task { @MainActor in
            await prior?.value
            await self.commit(input)
        }
        commitTail = commit
        await commit.value
    }

    private func commit(_ input: Input) async {
        let removed = removedAccountIDs
        guard let input = input.removing(removed) else { return }
        let unread = MailBadgePresentation.unreadCount(
            folders: input.folders,
            sourceSections: input.sourceSections,
            settings: input.settings
        )
        let previews = input.settings.showPreviews
            ? await collectPreviews(sourceSections: input.sourceSections, backends: input.backends)
            : []
        // An account may have been removed while its headers were loading.
        guard removed == removedAccountIDs else { return await commit(input) }
        let snapshot = WidgetSnapshot(
            totalUnread: unread,
            previews: previews,
            showsPreviews: input.settings.showPreviews,
            palette: Self.palette()
        )
        if lastPublished.map({ snapshot.sameContent(as: $0) }) == true { return }
        lastPublished = snapshot
        store.save(snapshot)
        reloadWidgets()
    }

    private func reloadWidgets() {
        #if canImport(WidgetKit) && (os(iOS) || os(macOS))
        WidgetCenter.shared.reloadTimelines(ofKind: "eu.brevmail.brev.widgets.mail-summary")
        #endif
    }

    /// Newest cached inbox headers across visible sources, newest first.
    /// Backends without a header cache contribute nothing; errors are
    /// ignored so a degraded source can't blank the widget.
    private func collectPreviews(
        sourceSections: [MailSourceSection],
        backends: [any MailBackend]
    ) async -> [WidgetMessagePreview] {
        let multiAccount = Set(sourceSections.map(\.account.id)).count > 1
        let orderedSourceIDs = sourceSections.map(\.id)
        var headers: [(section: MailSourceSection, header: MessageHeader)] = []
        for section in sourceSections {
            guard let inbox = section.folders.first(where: { $0.role == .inbox }),
                  let backend = backends.first(where: { $0.account.id == section.account.id })
            else { continue }
            let cached: [MessageHeader]
            if let bounded = backend.extensionService(BoundedCachedHeaderProviding.self) {
                guard let headers = try? await bounded.cachedMessageHeaders(
                    in: inbox,
                    sourceID: section.id,
                    limit: Self.headerFetchLimit
                ) else { continue }
                cached = headers
            } else {
                guard let headers = try? await backend.cachedMessageHeaders(
                    in: inbox,
                    sourceID: section.id
                ) else { continue }
                cached = headers
            }
            headers.append(contentsOf: cached.map { (section, $0) })
        }
        return headers
            .sorted { $0.header.date > $1.header.date }
            .prefix(Self.previewLimit)
            .map { pair in
                WidgetMessagePreview(
                    senderName: pair.header.from.displayName,
                    subject: Self.subject(of: pair.header),
                    receivedAt: pair.header.date,
                    accountName: multiAccount ? pair.section.title : nil,
                    accountColor: AccountMarks.color(of: pair.section.id, in: orderedSourceIDs),
                    isUnread: !pair.header.isRead,
                    link: MessageTaskDeepLinkBuilder.url(
                        for: pair.header,
                        accountID: pair.section.account.id,
                        sourceID: pair.section.id
                    )
                )
            }
    }

    /// Widgets show on the lock screen and in a file outside the mail store, so they never have a sign-in code.
    private static func subject(of header: MessageHeader) -> String {
        if header.subject.isEmpty { return String(localized: "noSubject.plain", bundle: .module) }
        let hasCode = MailboxToolRuntime.redactSignInCodes(header.subject) != header.subject
        return hasCode ? String(localized: "Sign-in code", bundle: .module) : header.subject
    }

    private static func palette() -> WidgetPalette {
        let themes = AccountMarks.themes()
        func color(_ token: KeyPath<BrevTheme, BrevColor>) -> WidgetColor {
            WidgetColor(light: themes.light[keyPath: token].hex, dark: themes.dark[keyPath: token].hex)
        }
        return WidgetPalette(
            background: color(\.bgPrimary),
            text: color(\.textPrimary),
            secondaryText: color(\.textSecondary),
            accent: color(\.semanticAccent)
        )
    }
}
