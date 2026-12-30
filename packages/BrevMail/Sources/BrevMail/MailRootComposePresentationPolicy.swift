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
import CoreGraphics
import SwiftUI

/// Where a compose request is shown.
enum MailRootComposeSurface: Equatable, Sendable {
    /// A sheet over the current window. On iPad regular width it is a form sheet.
    case sheet
    /// A separate scene, only for an explicit "Open in New Window".
    case detachedWindow
}

enum MailRootComposePresentationPolicy {
    /// Compose presents as a sheet over the current window on every idiom, as
    /// iPadOS Mail does, so a stray scene is never created or restored. A
    /// detached window needs an explicit request and a regular-width iPad.
    static func surface(
        idiom: MailWindowIdiom,
        isRegularWidth: Bool,
        requestedNewWindow: Bool = false
    ) -> MailRootComposeSurface {
        requestedNewWindow && MailDetachWindowPolicy.shouldDetach(idiom: idiom, isRegularWidth: isRegularWidth)
            ? .detachedWindow
            : .sheet
    }

    static func canPresentCompose(
        hasPresentedSheet: Bool,
        activeFolderLoadRequest: MailRootFolderLoadRequest?,
        activeMailboxLoadRequest: MailRootMailboxLoadRequest?,
        activeRefreshRequest: MailRootRefreshRequest?,
        activeMailboxSwitchRequest: MailRootMailboxSwitchRequest?,
        activeCommandMutationRequest: MailRootCommandMutationRequest?,
        activeComposeCompletionRequest: MailRootComposeCompletionRequest?
    ) -> Bool {
        !hasPresentedSheet
            && activeFolderLoadRequest == nil
            && activeMailboxLoadRequest == nil
            && activeRefreshRequest == nil
            && activeMailboxSwitchRequest == nil
            && activeCommandMutationRequest == nil
            && activeComposeCompletionRequest == nil
    }
}

enum MailRootInitialMailboxSelectionAction: Equatable, Sendable {
    case ignore
    case present
    case finishWithoutPresentation
}

enum MailRootInitialMailboxSelectionPolicy {
    static func action(
        pendingAccountID: BrevAccount.ID?,
        sourceIDs: [MailSourceID],
        preferences: MailboxSourcePreferences
    ) -> MailRootInitialMailboxSelectionAction {
        guard let pendingAccountID else { return .ignore }

        let setupSourceIDs = sourceIDs.filter { $0.accountID == pendingAccountID }
        guard !setupSourceIDs.isEmpty else {
            return .ignore
        }

        guard setupSourceIDs.count > 1 else {
            return .finishWithoutPresentation
        }

        if MailboxSourcePreferencesPolicy.hasExplicitSelection(
            availableSourceIDs: setupSourceIDs,
            preferences: preferences
        ) {
            return .finishWithoutPresentation
        }

        return .present
    }
}

enum MailRootSheetPresentationPolicy {
    static func canPresentSettings(hasPresentedSheet: Bool) -> Bool {
        !hasPresentedSheet
    }

    /// Settings always opens the external `BrevSettings` surface (no
    /// in-mail sheet). Without `onOpenSettings`, the gear is disabled.
    static func canOpenSettings(
        hasPresentedSheet: Bool,
        usesExternalSettingsWindow: Bool
    ) -> Bool {
        usesExternalSettingsWindow && !hasPresentedSheet
    }

    static func hidesBackgroundAccessibility(
        hasPresentedSheet: Bool,
        hasInitialMailboxSelection: Bool,
        hasFolderPrompt: Bool,
        hasFolderConfirmation: Bool,
        hasExternalModal: Bool = false
    ) -> Bool {
        hasPresentedSheet
            || hasInitialMailboxSelection
            || hasFolderPrompt
            || hasFolderConfirmation
            || hasExternalModal
    }
}

enum MailRootToolbarSurface: Sendable, Equatable {
    case sidebar
    case messageList
    case detail
}

enum MailRootToolbarPlatform: Sendable, Equatable {
    case iOS
    case macOS
}

enum MailRootMessageListTitlePolicy {
    /// Message-list title for a selected folder.
    ///
    /// Resolves through the same path as the mailbox sidebar — Brev-local
    /// alias, then the localized standard name, then the server name — so the
    /// list header and the sidebar row never disagree about a mailbox.
    static func folderTitle(
        folder: Folder,
        sourceID: MailSourceID?,
        aliasPreferences: FolderAliasPreferences,
        capabilities: BackendCapabilities = []
    ) -> String {
        FolderSidebarPresentation.displayName(
            for: folder,
            sourceID: sourceID,
            aliasPreferences: aliasPreferences,
            capabilities: capabilities
        )
    }

    /// Whether the title carries an account line. Only a single account's
    /// folder has one; unified and cross-account destinations do not.
    static func showsAccountContext(
        hasSelectedFolder: Bool,
        isUnifiedInboxSelected: Bool,
        isSmartViewSelected: Bool,
        isAllAttachmentsSelected: Bool,
        hasSelectedSavedSearch: Bool
    ) -> Bool {
        hasSelectedFolder
            && !isUnifiedInboxSelected
            && !isSmartViewSelected
            && !isAllAttachmentsSelected
            && !hasSelectedSavedSearch
    }

    static func unreadCount(
        isUnifiedInboxSelected: Bool,
        isSmartViewSelected: Bool,
        isAllAttachmentsSelected: Bool,
        hasSelectedSavedSearch: Bool,
        selectedFolderUnreadCount: Int?,
        unifiedInboxUnreadCounts: [Int]
    ) -> Int? {
        guard !isSmartViewSelected,
              !isAllAttachmentsSelected,
              !hasSelectedSavedSearch else { return nil }
        let count: Int
        if isUnifiedInboxSelected {
            count = unifiedInboxUnreadCounts.reduce(0, +)
        } else if let selectedFolderUnreadCount {
            count = selectedFolderUnreadCount
        } else {
            return nil
        }
        return count > 0 ? count : nil
    }

    /// Maximum width for the compact `.principal` navigation bar heading.
    /// UIKit's inline navigation bar drops `.principal` views wider than ~64 pt
    /// alongside leading/trailing accessibility toolbar controls, so compact
    /// accessibility headings stay capped at 64 pt while vertical split panes
    /// use 72 pt at standard text sizes. With New Message beside the dock only
    /// Filter is left at the trailing edge, and a phone that knows its width
    /// gives the title what Back and Search leave free on both sides.
    static func compactHeadingMaxWidth(
        isAccessibilitySize: Bool,
        isVerticalSplit: Bool,
        roomyContainerWidth: CGFloat? = nil
    ) -> CGFloat? {
        if isAccessibilitySize {
            guard !isVerticalSplit, let roomyContainerWidth else { return 64 }
            return min(200, max(64, roomyContainerWidth - 2 * 128))
        }
        return isVerticalSplit ? 72 : nil
    }

    /// An unfolded phone reports regular width but keeps Back and Search in its toolbar.
    static func measuresListColumn(regularWidth: Bool, accessibilitySize: Bool, unfolded: Bool) -> Bool {
        regularWidth && accessibilitySize && !unfolded
    }

    /// On iPad the title is centered in the list column. Leave the same room
    /// on both sides for the sidebar controls or for Compose and Filter.
    static func regularAccessibilityHeadingWidth(columnWidth: CGFloat, showsCompose: Bool) -> CGFloat {
        let sideInset: CGFloat = showsCompose ? 2 * 44 + 24 : 2 * 44
        return min(200, max(64, columnWidth - 2 * sideInset))
    }

    /// Minimum scale factor for the compact navigation heading title so
    /// localized mailbox names (such as Norwegian `"Innboks"`) fit cleanly
    /// inside the 64 pt accessibility toolbar slot without truncating to
    /// `"Innb..."` or dropping below readable headline scale (~15.8 pt bold).
    static let compactHeadingTitleMinimumScaleFactor: CGFloat = 0.72

    /// Account scope and unread count for a compact navigation bar or spoken title.
    static func subtitle(context: String? = nil, unreadCount: Int?, unreadFirst: Bool = false) -> String? {
        var parts: [String] = []
        if let context, !context.isEmpty { parts.append(context) }
        if let unreadCount, unreadCount > 0 {
            parts.append(String(localized: "\(unreadCount) unread", bundle: .module))
        }
        if unreadFirst { parts.reverse() }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    static func accountContext(
        mailboxDisplayName: String,
        accountDisplayName: String,
        mailboxEmail: String
    ) -> String? {
        let email = mailboxEmail.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidates = [mailboxDisplayName, accountDisplayName]
        let displayName = candidates
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first(where: { candidate in
                !candidate.isEmpty
                    && candidate.localizedCaseInsensitiveCompare(email) != .orderedSame
                    && !candidate.contains("@")
            })
        if let displayName {
            return displayName
        }
        return email.isEmpty ? nil : email
    }
}

/// The same message, quoting source and From identity drive the bar, Send and expansion.
struct MailRootReplyTarget {
    let header: MessageHeader
    let routing: ComposeReplyAccountRouting
    let senderEmail: String
    let recipients: [String]
    /// The provider's sending identity, pinned with the text of the reply.
    var senderAlias: ServerAlias?

    var fromAddress: String {
        senderAlias?.email ?? senderEmail
    }

    /// A save, account refresh or alias change must never substitute another
    /// sender for the address shown before the undo countdown began.
    func canSend(_ draft: Draft, with senders: QuickReplySenders) -> Bool {
        let ownAliases = senders.aliasAddresses
        guard draft.identityID == senderAlias?.id,
              draft.to.allSatisfy({ !ownAliases.contains($0.email.lowercased()) }) else { return false }
        guard let senderAlias else { return senders.fallback == nil }
        return (senders.aliases + [senders.fallback].compactMap { $0 }).contains {
            $0.id == senderAlias.id && $0.email.caseInsensitiveCompare(senderAlias.email) == .orderedSame
        }
    }

    /// Use the same recipients the reader resolved, including a mixed
    /// Reply-To list with the account's own addresses removed.
    func draft(
        id: String, userText: String, signatureBody: String?, securityMode: OutboundMessageSecurityMode
    ) -> Draft? {
        let text = userText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !recipients.isEmpty else { return nil }
        return ComposeDraftBuilder.draft(
            id: id, identityID: senderAlias?.id, replyingTo: header, forwardingFrom: nil,
            to: recipients, cc: [], bcc: [], subject: ComposeReplyFormatter.subject(for: header.subject),
            bodyText: text, signatureBody: signatureBody, securityMode: securityMode
        )
    }

    /// Both the text binding and the footer's pending Send/Undo state must
    /// change together. Provider IDs are only unique inside one mailbox.
    var draftID: String {
        let owner = routing.quotedMessageSourceID
        let sender = routing.sendingSourceID
        let components = [
            owner?.accountID ?? "", owner?.mailboxID ?? "", header.folderID, header.id,
            sender?.accountID ?? "", sender?.mailboxID ?? "", senderEmail
        ] + recipients
        return components.map { "\($0.utf8.count):\($0)" }.joined()
    }
}

extension QuickReplySenders {
    /// The fallback can be a separate sender, for example a provider's primary address.
    var aliasAddresses: Set<String> {
        Set((aliases.map(\.email) + [fallback?.email].compactMap { $0 }).map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        })
    }
}

extension MailBackend {
    /// SMTP uses its selected mailbox. Other transports explicitly opt into
    /// Quick Reply with their locally known, authorized sender addresses.
    var quickReplySenders: QuickReplySenders? {
        if capabilities.contains(.smtpOAuth) { return QuickReplySenders() }
        guard capabilities.contains(.providerAPI) else { return nil }
        return extensionService(QuickReplySenders.self)
    }
}

struct MailRootQuickReplyPolicy {
    let sections: [MailSourceSection]
    let owner: MailSourceID?
    let defaultSourceID: MailSourceID?
    let accountEmail: String
    var ownAliases: Set<String> = []

    /// An explicit selection must never fall through to another participant.
    func target(
        in headers: [MessageHeader],
        anchor: MessageHeader,
        explicitID: MessageHeader.ID? = nil,
        pinned: MessageHeader? = nil,
        mode: ComposeReplyMode = .sender
    ) -> MailRootReplyTarget? {
        if explicitID == anchor.id { return reply(to: anchor, mode: mode) }
        if let pinned { return reply(to: pinned, mode: mode) }
        if headers.isEmpty { return reply(to: anchor, mode: mode) }
        return headers.lazy.compactMap { reply(to: $0, mode: mode) }.max { $0.header.date < $1.header.date }
    }

    func reply(to header: MessageHeader, mode: ComposeReplyMode = .sender) -> MailRootReplyTarget? {
        // Exclude outbound messages before choosing the newest one. Reply-To
        // can name a different address even on mail sent by our own alias.
        if mode == .sender, ownAliases.contains(header.from.email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) {
            return nil
        }
        let routing = ComposeReplyAccountRouting.resolve(
            replyingTo: header, in: sections, messageOwnerSourceID: owner, defaultSourceID: defaultSourceID
        )
        // Compose excludes the actual From mailbox, which can differ from its account's primary address.
        let sender = sections.first { $0.id == routing.sendingSourceID }?.mailbox.email ?? accountEmail
        let recipients = ComposeReplyResolver.recipients(for: header, mode: mode, accountEmail: sender)
            .filter { mode != .sender || !ownAliases.contains($0.lowercased()) }
        guard !recipients.isEmpty, recipients.allSatisfy(RecipientAddressValidator.isLikelyEmailAddress) else {
            return nil
        }
        return MailRootReplyTarget(header: header, routing: routing, senderEmail: sender, recipients: recipients)
    }

    static var invalidRecipientMessage: String {
        String(localized: "This message has no valid reply address.", bundle: .module)
    }
}

enum MailRootSidebarLeadingControl: Equatable, Sendable {
    case none
    case directSettingsButton
}

enum MailRootSidebarProfileSwitcherPlacement: Equatable, Sendable {
    case none
    case navigationTitleMenu
    case sidebarHeader
}

enum MailRootSettingsToolbarPolicy {
    static func showsSettingsButton(
        on surface: MailRootToolbarSurface,
        platform: MailRootToolbarPlatform
    ) -> Bool {
        // macOS reaches Settings through the app menu (Cmd-,). On iOS the
        // sidebar's leading gear button provides direct 1-tap access without a
        // duplicate item.
        switch surface {
        case .sidebar:
            false
        case .messageList, .detail:
            false
        }
    }

    /// Resolves the `FolderSidebar` Settings action for the current platform (#360).
    ///
    /// On iOS (iPhone and iPad), `FolderSidebar` exposes a direct 1-tap
    /// leading gear button when `onOpenSettings` is provided. On macOS,
    /// Settings lives in the dedicated `FolderSidebarFooter` and the app menu,
    /// so the sidebar callback stays `nil`.
    static func sidebarSettingsAction(
        platform: MailRootToolbarPlatform,
        hasExternalSettingsHandler: Bool,
        presentSettings: @escaping () -> Void
    ) -> (() -> Void)? {
        guard platform == .iOS, hasExternalSettingsHandler else { return nil }
        return presentSettings
    }

    /// What control occupies the leading navigation-bar slot of `FolderSidebar`.
    ///
    /// Separating Settings into a direct 1-tap button avoids burying Settings
    /// inside the Profile switcher menu on iPhone and iPad (#360).
    static func sidebarLeadingControl(
        platform: MailRootToolbarPlatform,
        hasSettingsAction: Bool
    ) -> MailRootSidebarLeadingControl {
        guard platform == .iOS, hasSettingsAction else { return .none }
        return .directSettingsButton
    }

    /// Where the Profile switcher (`All Mailboxes`, profiles, `Manage Profiles`)
    /// is hosted in `FolderSidebar`.
    ///
    /// On iOS, keep the inline `Mailboxes ⌄` title menu whenever multiple profiles
    /// exist or `Manage Profiles` is wired (so users with only `All Mailboxes` can
    /// still create their first custom profile); fall back to Apple's collapsing
    /// `.large` `"Mailboxes"` title when neither is active. On macOS, single-profile
    /// sessions keep `Manage Profiles` in section context menus and omit the top bar.
    static func sidebarProfileSwitcherPlacement(
        platform: MailRootToolbarPlatform,
        profileCount: Int,
        canManageProfiles: Bool
    ) -> MailRootSidebarProfileSwitcherPlacement {
        switch platform {
        case .iOS:
            guard profileCount > 1 || canManageProfiles else { return .none }
            return .navigationTitleMenu
        case .macOS:
            guard profileCount > 1 else { return .none }
            return .sidebarHeader
        }
    }

    /// Whether the iOS Mailboxes bar switches to inline title mode so the
    /// multi-profile `Mailboxes ⌄` title menu sits cleanly between Settings
    /// and Edit without duplicating a large title directly underneath.
    static func usesInlineProfileTitleMenu(
        platform: MailRootToolbarPlatform,
        profileCount: Int,
        canManageProfiles: Bool
    ) -> Bool {
        sidebarProfileSwitcherPlacement(
            platform: platform,
            profileCount: profileCount,
            canManageProfiles: canManageProfiles
        ) == .navigationTitleMenu
    }

    /// Compact Mailboxes puts Compose and sync status in the navigation bar.
    /// On iPad the adjacent inbox already provides these actions.
    static func showsSidebarActions(
        platform: MailRootToolbarPlatform,
        hasContent: Bool,
        isCompactWidth: Bool = true
    ) -> Bool {
        platform == .iOS && hasContent && isCompactWidth
    }
}

/// Toolbar section that carries Get Mail and New Message.
enum MailRootMailboxActionToolbarSection: CaseIterable {
    case messageList
    case detail
}

enum MailRootMailboxActionToolbarPolicy {
    /// Which section owns the mailbox-wide actions.
    ///
    /// Mail puts New Message and Get Mail at the head of the reader's action
    /// cluster, not above the message list, and the grouping reads correctly:
    /// everything from that point rightward acts on mail rather than on the
    /// list's presentation. Over the list they sat beside sort and filter, which
    /// only change what the list shows. iOS has one column at a time and no
    /// reader section to put them in, so they stay with the list there.
    static func section(platform: MailRootToolbarPlatform) -> MailRootMailboxActionToolbarSection {
        platform == .macOS ? .detail : .messageList
    }

    static func showsMailboxActions(
        on section: MailRootMailboxActionToolbarSection,
        platform: MailRootToolbarPlatform
    ) -> Bool {
        Self.section(platform: platform) == section
    }

    /// Whether the message list top toolbar shows a manual Refresh button.
    ///
    /// iPhone and iPad rely on pull-to-refresh and keyboard shortcut `⌘R`,
    /// keeping the iOS/iPadOS list toolbar focused on Filter and Select (#398).
    static func showsListRefreshButton(platform: MailRootToolbarPlatform) -> Bool {
        platform == .macOS
    }
}

enum MailRootDetailToolbarPolicy {
    static func usesCondensedLayout(platform _: MailRootToolbarPlatform) -> Bool {
        // Reply owns its alternate actions in a single native control.
        true
    }

    /// How long the reader width has to hold still before the search field
    /// sizes itself against it.
    ///
    /// Column animations sweep this width rather than stepping it, and the
    /// sweep is not monotonic: revealing the folder sidebar takes width
    /// from the reader before the message list gives some back, so the
    /// reader can dip before the message list gives some width back. Acting
    /// on every intermediate value makes an expanded search field visibly
    /// pulse during an otherwise smooth column reveal.
    ///
    /// The animation runs in bursts with stalls between them (measured at
    /// 107ms and 123ms), so the settle has to outlast the longest stall
    /// without making a released divider drag feel laggy.
    static let readerWidthSettleDuration: Duration = .milliseconds(180)

    /// How long a settled reader width waits until it is stored for the next launch. While a window fills, the width
    /// changes, and every stored setting updates all of the window.
    static func readerWidthStoreDelay(windowAge: Duration) -> Duration {
        max(.zero, .seconds(5) - windowAge)
    }

    /// Whether a settled reader width changes what the toolbar already uses.
    /// At launch the effective width is the one restored from the last
    /// session, so the first measurement usually matches it. Committing it
    /// anyway re-rendered the whole window about a second into launch (#269).
    static func readerWidthNeedsCommit(measured: CGFloat, effective: CGFloat) -> Bool {
        measured != effective
    }

    /// Narrowest measured macOS reader that shows the reply and filing
    /// capsules in full (#306): the full cluster plus a minimum-width search
    /// field. Below it, the extra actions fold into More so the cluster never
    /// spills left across the divider into the message list.
    static let extendedActionsMinimumReaderWidth: CGFloat = 580

    /// Whether Move and Snooze join Archive and Delete in the macOS filing
    /// capsule. Always on for macOS to keep toolbar capsules stable across
    /// layout and inspector toggles; iOS keeps them in More.
    static func showsFilingActions(
        platform: MailRootToolbarPlatform,
        readerWidth _: CGFloat? = nil
    ) -> Bool {
        platform == .macOS
    }

    /// Flag stays secondary on both platforms so the primary cluster keeps
    /// Reply, Archive, and Delete scannable at every reader width.
    static func showsFlagButton(
        platform _: MailRootToolbarPlatform,
        readerWidth _: CGFloat? = nil
    ) -> Bool {
        false
    }

    /// Create Task and Follow Up stay secondary on both platforms. They remain
    /// reachable through More and their existing commands/context menus.
    static func showsMessageOrganizerActions(
        platform _: MailRootToolbarPlatform,
        readerWidth _: CGFloat? = nil
    ) -> Bool {
        false
    }

    /// Whether `BrevMailRootView.toolbarDetail` mounts its own `"More message actions"`
    /// overflow menu.
    ///
    /// On iOS, the reader view (`MessageDetailView` or `ThreadConversationView`)
    /// owns the single unified overflow menu across both compact and regular
    /// widths because its inventory depends on reader state (related mail, HTML
    /// rendering toggle, thread controls, capability-gated message actions, and
    /// Ask AI). Mounting a root copy duplicated the ellipsis button on iPad and
    /// unfolded iPhone Duo (#385). On macOS the reader views contribute no
    /// toolbar overflow menu, so the root detail toolbar owns it.
    static func showsRootOverflowMenu(platform: MailRootToolbarPlatform) -> Bool {
        platform == .macOS
    }
}

/// Whether a send or save result from the reply docked under the reader
/// (#302) still belongs to the open dock and mailbox.
enum MailRootDockedReplyCompletionPolicy {
    /// True when the result comes from the dock that is still open and the
    /// active mailbox is the one it was opened in, as the sheet's completion
    /// request requires.
    static func isCurrent(
        completionPresentationID: Int,
        completionMailboxID: Mailbox.ID?,
        dockPresentationID: Int?,
        activeMailboxID: Mailbox.ID?
    ) -> Bool {
        dockPresentationID == completionPresentationID
            && (completionMailboxID == nil || completionMailboxID == activeMailboxID)
    }
}
