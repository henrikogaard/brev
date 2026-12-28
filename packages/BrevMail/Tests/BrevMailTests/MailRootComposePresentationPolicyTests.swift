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
@testable import BrevMail
import SwiftUI
import Testing

@Suite("MailRootComposePresentationPolicy")
struct MailRootComposePresentationPolicyTests {
    @Test("compose can present when no root work or sheet is active")
    func composeCanPresentWhenNoRootWorkOrSheetIsActive() {
        #expect(MailRootComposePresentationPolicy.canPresentCompose(
            hasPresentedSheet: false,
            activeFolderLoadRequest: nil,
            activeMailboxLoadRequest: nil,
            activeRefreshRequest: nil,
            activeMailboxSwitchRequest: nil,
            activeCommandMutationRequest: nil,
            activeComposeCompletionRequest: nil
        ))
    }

    @Test("compose cannot present while another sheet is active")
    func composeCannotPresentWhileAnotherSheetIsActive() {
        #expect(!MailRootComposePresentationPolicy.canPresentCompose(
            hasPresentedSheet: true,
            activeFolderLoadRequest: nil,
            activeMailboxLoadRequest: nil,
            activeRefreshRequest: nil,
            activeMailboxSwitchRequest: nil,
            activeCommandMutationRequest: nil,
            activeComposeCompletionRequest: nil
        ))
    }

    @Test("compose cannot present while root mailbox context work is active")
    func composeCannotPresentWhileRootMailboxContextWorkIsActive() {
        #expect(!MailRootComposePresentationPolicy.canPresentCompose(
            hasPresentedSheet: false,
            activeFolderLoadRequest: MailRootFolderLoadRequest(id: 1),
            activeMailboxLoadRequest: nil,
            activeRefreshRequest: nil,
            activeMailboxSwitchRequest: nil,
            activeCommandMutationRequest: nil,
            activeComposeCompletionRequest: nil
        ))
        #expect(!MailRootComposePresentationPolicy.canPresentCompose(
            hasPresentedSheet: false,
            activeFolderLoadRequest: nil,
            activeMailboxLoadRequest: MailRootMailboxLoadRequest(id: 1),
            activeRefreshRequest: nil,
            activeMailboxSwitchRequest: nil,
            activeCommandMutationRequest: nil,
            activeComposeCompletionRequest: nil
        ))
        #expect(!MailRootComposePresentationPolicy.canPresentCompose(
            hasPresentedSheet: false,
            activeFolderLoadRequest: nil,
            activeMailboxLoadRequest: nil,
            activeRefreshRequest: MailRootRefreshRequest(
                id: 1,
                folderID: "inbox",
                mailboxID: "mailbox-a"
            ),
            activeMailboxSwitchRequest: nil,
            activeCommandMutationRequest: nil,
            activeComposeCompletionRequest: nil
        ))
        #expect(!MailRootComposePresentationPolicy.canPresentCompose(
            hasPresentedSheet: false,
            activeFolderLoadRequest: nil,
            activeMailboxLoadRequest: nil,
            activeRefreshRequest: nil,
            activeMailboxSwitchRequest: MailRootMailboxSwitchRequest(
                id: 1,
                mailboxID: "mailbox-b"
            ),
            activeCommandMutationRequest: nil,
            activeComposeCompletionRequest: nil
        ))
        #expect(!MailRootComposePresentationPolicy.canPresentCompose(
            hasPresentedSheet: false,
            activeFolderLoadRequest: nil,
            activeMailboxLoadRequest: nil,
            activeRefreshRequest: nil,
            activeMailboxSwitchRequest: nil,
            activeCommandMutationRequest: MailRootCommandMutationRequest(
                id: 1,
                sourceFolderID: "inbox"
            ),
            activeComposeCompletionRequest: nil
        ))
        #expect(!MailRootComposePresentationPolicy.canPresentCompose(
            hasPresentedSheet: false,
            activeFolderLoadRequest: nil,
            activeMailboxLoadRequest: nil,
            activeRefreshRequest: nil,
            activeMailboxSwitchRequest: nil,
            activeCommandMutationRequest: nil,
            activeComposeCompletionRequest: MailRootComposeCompletionRequest(
                id: 1,
                composePresentationID: 1,
                mailboxID: "mailbox-a"
            )
        ))
    }
}

@Suite("MailRootQuickReplyPolicy")
struct MailRootQuickReplyPolicyTests {
    private let policy = MailRootQuickReplyPolicy(
        sections: [], owner: nil, defaultSourceID: nil, accountEmail: "henrik@example.org"
    )

    @MainActor
    @Test("Quick Reply keeps its displayed sender through refresh, draft save and expansion")
    func quickReplyAlias() throws {
        let alias = ServerAlias(id: "id-2", email: "team@example.org")
        let header = Self.header(id: "inbound", sender: "alex@example.org", date: 1, recipients: [alias.email])
        let target = try #require(policy.reply(to: header))
        let bar = ReaderReplyDraft()
        let senders = QuickReplySenders(aliases: [alias])
        let reply = bar.resolvingSender(for: target, with: senders)
        #expect(reply.fromAddress == alias.email)
        let text = bar.binding(to: reply, isConversation: true, accountID: "account")
        text.wrappedValue = "See you Tuesday"
        let refreshed = bar.resolvingSender(for: target, with: QuickReplySenders())
        #expect(refreshed.fromAddress == alias.email)
        let draft = Draft(id: "local", identityID: alias.id)
        #expect(reply.canSend(draft, with: senders))
        #expect(!reply.canSend(Draft(id: "changed"), with: senders))
        #expect(!refreshed.canSend(draft, with: QuickReplySenders()))
        let different = ServerAlias(id: alias.id, email: "someone@example.org")
        #expect(!reply.canSend(draft, with: QuickReplySenders(aliases: [different])))
        let navigation = MailNavigationState()
        navigation.presentReply(to: header, prefillBodyText: text.wrappedValue, quickReplyAlias: refreshed.senderAlias)
        #expect(navigation.composePrefill?.quickReplyAlias == alias)
        #expect(navigation.composePrefill?.bodyText == text.wrappedValue)
        let dock = MailNavigationState()
        dock.presentInlineReply(to: header, sourceID: nil, prefillBodyText: "", quickReplyAlias: refreshed.senderAlias)
        #expect(dock.inlineReply?.prefill?.quickReplyAlias == alias)
        #expect(bar.takeRepliesForTeardown().first?.target.senderAlias == alias)
    }

    @Test("an outgoing alias or fallback sender never becomes the conversation's Quick Reply target")
    func threadEndingWithOwnAlias() {
        let alias = ServerAlias(id: "team", email: "Team@example.org")
        let fallback = ServerAlias(id: "desk", email: "desk@example.org")
        var policy = policy
        policy.ownAliases = QuickReplySenders(aliases: [alias], fallback: fallback).aliasAddresses
        let inbound = Self.header(id: "in", sender: "alex@example.org", date: 1, recipients: [alias.email])
        let sent = Self.header(id: "sent", sender: "TEAM@example.org", date: 2, recipients: ["alex@example.org"])
        let latest = Self.header(id: "latest", sender: fallback.email, date: 3, recipients: ["alex@example.org"])
        let thread = [inbound, sent, latest]
        #expect(policy.target(in: thread, anchor: latest)?.header.id == inbound.id)
        #expect(policy.target(in: thread, anchor: sent, explicitID: sent.id) == nil)
        #expect(policy.target(in: [sent, latest], anchor: latest) == nil)
    }

    @MainActor
    @Test("a mixed Reply-To keeps only the other participant when sent or expanded")
    func mixedReplyToFiltersAliases() throws {
        let alias = ServerAlias(id: "team", email: "team@example.org")
        let senders = QuickReplySenders(aliases: [alias])
        var policy = policy
        policy.ownAliases = senders.aliasAddresses
        let header = MessageHeader(
            id: "list", threadID: "thread", folderID: "inbox",
            from: Correspondent(email: "bounce@example.org"),
            replyTo: [Correspondent(email: "TEAM@example.org"), Correspondent(email: "alex@example.org")],
            to: [Correspondent(email: alias.email)],
            subject: "News", snippet: "", date: .distantPast
        )
        let target = try #require(policy.reply(to: header))
        let reply = ReaderReplyDraft().resolvingSender(for: target, with: senders)
        #expect(reply.recipients == ["alex@example.org"])
        let draft = try #require(reply.draft(id: "d", userText: "Yes", signatureBody: nil, securityMode: .none))
        #expect(draft.to.map(\.email) == ["alex@example.org"])
        #expect(draft.identityID == alias.id)
        #expect(reply.canSend(draft, with: senders))
        let refreshed = QuickReplySenders(aliases: [alias, ServerAlias(id: "new", email: "alex@example.org")])
        #expect(!reply.canSend(draft, with: refreshed))
        let navigation = MailNavigationState()
        navigation.presentReply(
            to: header, quickReplyAlias: reply.senderAlias, quickReplyRecipients: reply.recipients
        )
        #expect(navigation.composePrefill?.quickReplyRecipients == ["alex@example.org"])
    }

    @Test("outbound-ended thread selects the newest replyable inbound message")
    func outboundEndedThreadSelectsPriorInbound() {
        let inbound = Self.header(
            id: "inbound",
            sender: "alex@example.org",
            date: 1
        )
        let outbound = Self.header(
            id: "outbound",
            sender: "henrik@example.org",
            date: 2,
            recipients: ["henrik@example.org"]
        )

        let target = policy.target(in: [inbound, outbound], anchor: outbound)

        #expect(target?.header.id == "inbound")
        #expect(policy.target(in: [inbound, outbound], anchor: outbound, explicitID: outbound.id) == nil)
    }

    @Test("a malformed reply address cannot be used for Quick Reply")
    func malformedRecipient() {
        let invalid = Self.header(id: "invalid", sender: "no-address", date: 1)
        let valid = Self.header(id: "valid", sender: "jonas@example.org", date: 2)
        #expect(policy.target(in: [invalid], anchor: invalid) == nil)
        #expect(policy.target(in: [invalid, valid], anchor: invalid, explicitID: invalid.id) == nil)
    }

    @Test("all-self thread has no quick-reply target")
    func allSelfThreadHasNoTarget() {
        let headers = [
            Self.header(id: "older", sender: "henrik@example.org", date: 1),
            Self.header(id: "newer", sender: "henrik@example.org", date: 2),
        ]

        #expect(policy.target(in: headers, anchor: headers[0]) == nil)
    }

    @MainActor
    @Test("folder, All Inboxes and Today preserve the selected child through late mail", arguments: ["folder", "all", "today"])
    func explicitChild(_ scope: String) throws {
        let account = BrevAccount(id: "account", displayName: "Demo", emailAddress: "private@example.org")
        let owner = MailSourceID(accountID: account.id, mailboxID: "private")
        let work = MailSourceID(accountID: account.id, mailboxID: "work")
        let sections = [owner, work].map { source in
            MailSourceSection(
                id: source, account: account,
                mailbox: Mailbox(id: source.mailboxID, email: "\(source.mailboxID)@example.org", displayName: source.mailboxID),
                folders: []
            )
        }
        let child = Self.header(id: "child", sender: "sigrid@example.org", date: 1, recipients: ["work@example.org"])
        let parent = Self.header(id: "parent", sender: "jonas@example.org", date: 2)
        let late = Self.header(id: "late", sender: "ingrid@example.org", date: 3)
        let navigation = MailNavigationState()
        if scope == "folder" {
            navigation.selectFolder("inbox", in: owner)
            navigation.selectMessage(child, from: [parent, child])
        } else {
            if scope == "today" { navigation.selectTodaySmartView() } else { navigation.selectUnifiedInbox() }
            navigation.selectMessage(child, in: owner, headers: [parent, child])
        }
        navigation.replaceCurrentFolderHeaders([late, parent, child])
        let resolver = MailRootQuickReplyPolicy(
            sections: sections, owner: navigation.selectedSourceID, defaultSourceID: owner, accountEmail: account.emailAddress
        )
        let anchor = try #require(navigation.selectedHeader)
        let reply = try #require(resolver.target(
            in: navigation.currentFolderHeaders, anchor: anchor, explicitID: navigation.readerExpansionSelectionID
        ))
        #expect(reply.recipients == ["sigrid@example.org"])
        #expect(reply.senderEmail == "work@example.org")
        #expect(reply.routing.sendingSourceID == work)
        #expect(reply.routing.quotedMessageSourceID == owner)
        let draft = try #require(NotificationInlineReplyComposer.draft(
            id: "quick", userText: "Hello", header: reply.header, accountEmail: reply.senderEmail,
            signatureBody: nil, securityMode: .none
        ))
        #expect(draft.to.map(\.email) == reply.recipients)
        #expect(draft.inReplyToMessageID == child.messageID)
        navigation.presentInlineReply(
            to: reply.header, sourceID: reply.routing.sendingSourceID,
            quotedMessageSourceID: reply.routing.quotedMessageSourceID, prefillBodyText: "Hello"
        )
        navigation.selectMessage(late, in: owner, headers: [late, child])
        #expect(navigation.inlineReply?.replyTo == child)
        #expect(navigation.inlineReply?.sourceID == work)
        #expect(navigation.inlineReply?.quotedMessageSourceID == owner)
        #expect(navigation.inlineReply?.prefill?.bodyText == "Hello")
        navigation.dismissInlineReply()
        navigation.presentReply(to: reply.header, sourceID: reply.routing.quotedMessageSourceID)
        #expect(navigation.composeReplyTo == child)
        #expect(navigation.composeSourceID == owner)
    }

    @MainActor
    @Test("conversation defaults follow new arrivals only while the quick draft is empty")
    func lateArrival() throws {
        let first = Self.header(id: "first", sender: "one@example.org", date: 1)
        let late = Self.header(id: "late", sender: "two@example.org", date: 2)
        let draft = ReaderReplyDraft()
        let target = try #require(policy.target(in: [first], anchor: first))
        let text = draft.binding(to: target, isConversation: true)
        text.wrappedValue = "Private"
        let other = Self.header(id: "third", sender: "three@example.org", date: 3, thread: "other")
        let another = try #require(policy.reply(to: other))
        draft.binding(to: another, isConversation: true).wrappedValue = "Unrelated"
        #expect(draft.pinnedHeader(for: other, owner: nil) == other)
        let pinned = draft.pinnedHeader(for: first, owner: nil)
        #expect(policy.target(in: [first, late], anchor: first, pinned: pinned)?.header == first)
        #expect(policy.target(in: [first, late], anchor: late, explicitID: late.id, pinned: pinned)?.header == late)
        #expect(draft.pinnedHeader(for: first, owner: MailSourceID(accountID: "other", mailboxID: "b")) == nil)
        text.wrappedValue = ""
        #expect(draft.pinnedHeader(for: first, owner: nil) == nil)
        #expect(policy.target(in: [first, late], anchor: first)?.header == late)
    }

    private static func header(
        id: String,
        sender: String,
        date: TimeInterval,
        recipients: [String] = [],
        thread: String = "thread"
    ) -> MessageHeader {
        MessageHeader(
            id: id,
            threadID: thread,
            folderID: "inbox",
            from: Correspondent(name: sender, email: sender),
            to: recipients.map { Correspondent(email: $0) },
            subject: "Subject",
            snippet: "Snippet",
            date: Date(timeIntervalSince1970: date),
            messageID: "\(id)@example.org"
        )
    }
}

@Suite("MailRootSheetPresentationPolicy")
struct MailRootSheetPresentationPolicyTests {
    @Test("settings can present when no sheet is active")
    func settingsCanPresentWhenNoSheetIsActive() {
        #expect(MailRootSheetPresentationPolicy.canPresentSettings(
            hasPresentedSheet: false
        ))
    }

    @Test("settings cannot present over another active sheet")
    func settingsCannotPresentOverAnotherActiveSheet() {
        #expect(!MailRootSheetPresentationPolicy.canPresentSettings(
            hasPresentedSheet: true
        ))
    }

    @Test("external settings window can open when no mail sheet is active")
    func externalSettingsWindowCanOpenWhenNoMailSheetIsActive() {
        #expect(MailRootSheetPresentationPolicy.canOpenSettings(
            hasPresentedSheet: false,
            usesExternalSettingsWindow: true
        ))
    }

    @Test("settings cannot open without an external settings surface")
    func settingsCannotOpenWithoutExternalSettingsSurface() {
        #expect(!MailRootSheetPresentationPolicy.canOpenSettings(
            hasPresentedSheet: false,
            usesExternalSettingsWindow: false
        ))
    }

    @Test("external settings window cannot open over an active mail sheet")
    func externalSettingsWindowCannotOpenOverActiveMailSheet() {
        #expect(!MailRootSheetPresentationPolicy.canOpenSettings(
            hasPresentedSheet: true,
            usesExternalSettingsWindow: true
        ))
    }

    @Test("mail background is hidden from accessibility while modal presentations are active")
    func mailBackgroundIsHiddenFromAccessibilityWhileModalPresentationsAreActive() {
        #expect(MailRootSheetPresentationPolicy.hidesBackgroundAccessibility(
            hasPresentedSheet: true,
            hasInitialMailboxSelection: false,
            hasFolderPrompt: false,
            hasFolderConfirmation: false
        ))
        #expect(MailRootSheetPresentationPolicy.hidesBackgroundAccessibility(
            hasPresentedSheet: false,
            hasInitialMailboxSelection: true,
            hasFolderPrompt: false,
            hasFolderConfirmation: false
        ))
        #expect(!MailRootSheetPresentationPolicy.hidesBackgroundAccessibility(
            hasPresentedSheet: false,
            hasInitialMailboxSelection: false,
            hasFolderPrompt: false,
            hasFolderConfirmation: false
        ))
        #expect(MailRootSheetPresentationPolicy.hidesBackgroundAccessibility(
            hasPresentedSheet: false,
            hasInitialMailboxSelection: false,
            hasFolderPrompt: false,
            hasFolderConfirmation: false,
            hasExternalModal: true
        ))
    }
}

@Suite("MailRootInitialMailboxSelectionPolicy")
struct MailRootInitialMailboxSelectionPolicyTests {
    private let first = MailSourceID(accountID: "acct-1", mailboxID: "first")
    private let second = MailSourceID(accountID: "acct-1", mailboxID: "second")
    private let other = MailSourceID(accountID: "acct-2", mailboxID: "other")

    @Test("does not present for already added accounts without pending setup")
    func doesNotPresentForAlreadyAddedAccountsWithoutPendingSetup() {
        #expect(MailRootInitialMailboxSelectionPolicy.action(
            pendingAccountID: nil,
            sourceIDs: [first, second],
            preferences: .defaults
        ) == .ignore)
    }

    @Test("presents only for pending setup account with multiple unconfigured mailboxes")
    func presentsOnlyForPendingSetupAccountWithMultipleUnconfiguredMailboxes() {
        #expect(MailRootInitialMailboxSelectionPolicy.action(
            pendingAccountID: "acct-1",
            sourceIDs: [first, second, other],
            preferences: .defaults
        ) == .present)
    }

    @Test("finishes pending setup without sheet for single mailbox accounts")
    func finishesPendingSetupWithoutSheetForSingleMailboxAccounts() {
        #expect(MailRootInitialMailboxSelectionPolicy.action(
            pendingAccountID: "acct-1",
            sourceIDs: [first, other],
            preferences: .defaults
        ) == .finishWithoutPresentation)
    }

    @Test("keeps pending setup while account sources have not loaded yet")
    func keepsPendingSetupWhileAccountSourcesHaveNotLoadedYet() {
        #expect(MailRootInitialMailboxSelectionPolicy.action(
            pendingAccountID: "acct-1",
            sourceIDs: [other],
            preferences: .defaults
        ) == .ignore)
    }

    @Test("finishes pending setup without sheet when settings already have explicit mailbox selection")
    func finishesPendingSetupWithoutSheetWhenSettingsAlreadyHaveExplicitSelection() {
        #expect(MailRootInitialMailboxSelectionPolicy.action(
            pendingAccountID: "acct-1",
            sourceIDs: [first, second],
            preferences: MailboxSourcePreferences(
                enabledSourceIDs: [first],
                defaultSourceID: first
            )
        ) == .finishWithoutPresentation)
    }
}

@Suite("MailRootSettingsToolbarPolicy")
struct MailRootSettingsToolbarPolicyTests {
    @Test("detail toolbars condense secondary actions on every platform")
    func detailToolbarsCondenseSecondaryActions() {
        #expect(MailRootDetailToolbarPolicy.usesCondensedLayout(platform: .iOS))
        #expect(MailRootDetailToolbarPolicy.usesCondensedLayout(platform: .macOS))
    }

    @Test("macOS keeps reply and filing capsules stable across reader widths to preserve toolbar glass grouping")
    func macOSReaderKeepsFullCapsulesStableAcrossWidths() {
        let wide = MailRootDetailToolbarPolicy.extendedActionsMinimumReaderWidth
        let narrow = MailRootDetailToolbarPolicy.extendedActionsMinimumReaderWidth - 1
        for width in [wide, narrow, 420, nil] as [CGFloat?] {
            #expect(MailRootDetailToolbarPolicy.showsFilingActions(platform: .macOS, readerWidth: width))
        }
    }

    @Test("a measured reader width equal to the restored width is not committed again (#269)")
    func restoredReaderWidthIsNotCommittedAgain() {
        // At launch the toolbar already uses the width saved by the last
        // session. Committing the same value again re-rendered the whole
        // window about a second into launch.
        #expect(!MailRootDetailToolbarPolicy.readerWidthNeedsCommit(measured: 812, effective: 812))
        #expect(MailRootDetailToolbarPolicy.readerWidthNeedsCommit(measured: 640, effective: 812))
    }

    @Test("iOS keeps secondary actions in More at every width")
    func iOSKeepsSecondaryActionsInMore() {
        #expect(!MailRootDetailToolbarPolicy.showsFilingActions(platform: .iOS, readerWidth: 2000))
    }

    @Test("the iOS sidebar owns Settings without a duplicate toolbar button")
    func settingsDoesNotDuplicateTheIOSSidebarEntryPoint() {
        #expect(!MailRootSettingsToolbarPolicy.showsSettingsButton(
            on: .sidebar,
            platform: .iOS
        ))
        #expect(!MailRootSettingsToolbarPolicy.showsSettingsButton(
            on: .messageList,
            platform: .iOS
        ))
        #expect(!MailRootSettingsToolbarPolicy.showsSettingsButton(
            on: .detail,
            platform: .iOS
        ))
    }

    @Test("macOS keeps Settings out of window chrome and in the app menu")
    func macOSKeepsSettingsOutOfWindowChrome() {
        #expect(!MailRootSettingsToolbarPolicy.showsSettingsButton(
            on: .sidebar,
            platform: .macOS
        ))
        #expect(!MailRootSettingsToolbarPolicy.showsSettingsButton(
            on: .messageList,
            platform: .macOS
        ))
        #expect(!MailRootSettingsToolbarPolicy.showsSettingsButton(
            on: .detail,
            platform: .macOS
        ))
    }

    @Test("iOS Mailboxes sidebar exposes the Settings action when a handler is wired (#360)")
    func iOSSidebarExposesSettingsActionWhenConfigured() {
        var didOpenSettings = false
        let action = MailRootSettingsToolbarPolicy.sidebarSettingsAction(
            platform: .iOS,
            hasExternalSettingsHandler: true,
            presentSettings: { didOpenSettings = true }
        )

        #expect(action != nil)
        action?()
        #expect(didOpenSettings)
    }

    @Test("iOS sidebar hides Settings without an external handler and macOS keeps footer-only wiring (#360)")
    func sidebarSettingsActionRespectsPlatformAndHandlerAvailability() {
        #expect(MailRootSettingsToolbarPolicy.sidebarSettingsAction(
            platform: .iOS,
            hasExternalSettingsHandler: false,
            presentSettings: {}
        ) == nil)
        #expect(MailRootSettingsToolbarPolicy.sidebarSettingsAction(
            platform: .macOS,
            hasExternalSettingsHandler: true,
            presentSettings: {}
        ) == nil)
    }

    @Test("iOS Mailboxes uses a direct 1-tap Settings gear and separates the profile title menu (#360)")
    func iOSMailboxesSeparatesDirectSettingsButtonFromProfileTitleMenu() {
        #expect(MailRootSettingsToolbarPolicy.sidebarLeadingControl(
            platform: .iOS,
            hasSettingsAction: true
        ) == .directSettingsButton)
        #expect(MailRootSettingsToolbarPolicy.sidebarLeadingControl(
            platform: .iOS,
            hasSettingsAction: false
        ) == .none)
        #expect(MailRootSettingsToolbarPolicy.sidebarLeadingControl(
            platform: .macOS,
            hasSettingsAction: true
        ) == .none)

        // iOS keeps Manage Profiles reachable through the title menu whenever
        // profile management or multiple profiles are present, and uses Apple's
        // collapsing large "Mailboxes" title when neither is active. macOS omits
        // the top switcher for single-profile workspaces.
        #expect(MailRootSettingsToolbarPolicy.sidebarProfileSwitcherPlacement(
            platform: .iOS,
            profileCount: 0,
            canManageProfiles: false
        ) == .none)
        #expect(MailRootSettingsToolbarPolicy.sidebarProfileSwitcherPlacement(
            platform: .iOS,
            profileCount: 1,
            canManageProfiles: false
        ) == .none)
        #expect(MailRootSettingsToolbarPolicy.sidebarProfileSwitcherPlacement(
            platform: .iOS,
            profileCount: 1,
            canManageProfiles: true
        ) == .navigationTitleMenu)
        #expect(MailRootSettingsToolbarPolicy.sidebarProfileSwitcherPlacement(
            platform: .iOS,
            profileCount: 2,
            canManageProfiles: false
        ) == .navigationTitleMenu)
        #expect(MailRootSettingsToolbarPolicy.sidebarProfileSwitcherPlacement(
            platform: .macOS,
            profileCount: 1,
            canManageProfiles: true
        ) == .none)
        #expect(MailRootSettingsToolbarPolicy.sidebarProfileSwitcherPlacement(
            platform: .macOS,
            profileCount: 2,
            canManageProfiles: true
        ) == .sidebarHeader)

        #expect(!MailRootSettingsToolbarPolicy.usesInlineProfileTitleMenu(
            platform: .iOS,
            profileCount: 1,
            canManageProfiles: false
        ))
        #expect(MailRootSettingsToolbarPolicy.usesInlineProfileTitleMenu(
            platform: .iOS,
            profileCount: 1,
            canManageProfiles: true
        ))
        #expect(MailRootSettingsToolbarPolicy.usesInlineProfileTitleMenu(
            platform: .iOS,
            profileCount: 2,
            canManageProfiles: true
        ))
        #expect(!MailRootSettingsToolbarPolicy.usesInlineProfileTitleMenu(
            platform: .macOS,
            profileCount: 2,
            canManageProfiles: true
        ))

        #expect(MailRootSettingsToolbarPolicy.showsSidebarActions(platform: .iOS, hasContent: true))
        #expect(MailRootSettingsToolbarPolicy.showsSidebarActions(
            platform: .iOS,
            hasContent: true,
            isCompactWidth: true
        ))
        #expect(!MailRootSettingsToolbarPolicy.showsSidebarActions(
            platform: .iOS,
            hasContent: true,
            isCompactWidth: false
        ))
        #expect(!MailRootSettingsToolbarPolicy.showsSidebarActions(platform: .iOS, hasContent: false))
        #expect(!MailRootSettingsToolbarPolicy.showsSidebarActions(platform: .macOS, hasContent: true))
    }
}

@Suite("MailboxFilterControlPolicy")
struct MailboxFilterControlPolicyTests {
    @Test("filter glyph has no enclosing circle")
    func filterGlyphHasNoEnclosingCircle() {
        // macOS 26 draws each toolbar item inside its own circular bordered
        // container, so a `.circle` variant renders a circle inside a circle.
        #expect(MailboxFilterSymbol.name == "line.3.horizontal.decrease")
        #expect(!MailboxFilterSymbol.name.contains("circle"))
    }

    @Test("both platforms host sort and filter in the toolbar, never in-pane")
    func filterControlPlacementDiffersByPlatform() {
        #expect(MailboxFilterControlPolicy.usesToolbarControl(platform: .macOS))
        #expect(!MailboxFilterControlPolicy.usesInPaneBar(platform: .macOS))

        #expect(MailboxFilterControlPolicy.usesToolbarControl(platform: .iOS))
        #expect(!MailboxFilterControlPolicy.usesInPaneBar(platform: .iOS))
    }

    @Test("Flag stays in the overflow menu")
    func flagStaysInOverflowMenu() {
        #expect(!MailRootDetailToolbarPolicy.showsFlagButton(platform: .macOS))
        #expect(!MailRootDetailToolbarPolicy.showsFlagButton(platform: .iOS))
    }

    @Test("task and follow-up actions stay in More on every platform")
    func organizerActionsStayInMore() {
        #expect(!MailRootDetailToolbarPolicy.showsMessageOrganizerActions(platform: .macOS, readerWidth: 2000))
        #expect(!MailRootDetailToolbarPolicy.showsMessageOrganizerActions(platform: .iOS))
    }

    @Test("the reader width settles past the longest gap in a column animation")
    func readerWidthSettleOutlastsColumnAnimationGaps() {
        // Revealing the folder sidebar animates in bursts with stalls
        // between them — measured at 107ms and 123ms on a 60fps capture.
        // A settle shorter than those would fire inside a stall and hand
        // the expanded search field a width the animation had not finished moving.
        #expect(MailRootDetailToolbarPolicy.readerWidthSettleDuration >= .milliseconds(150))

        // It still has to be short enough that releasing a divider drag
        // reads as immediate.
        #expect(MailRootDetailToolbarPolicy.readerWidthSettleDuration <= .milliseconds(300))
    }

    @Test("A new reader width is stored at once, except while the window still fills")
    func readerWidthStoreDelay() {
        #expect(MailRootDetailToolbarPolicy.readerWidthStoreDelay(windowAge: .seconds(1)) == .seconds(4))
        #expect(MailRootDetailToolbarPolicy.readerWidthStoreDelay(windowAge: .seconds(5)) == .zero)
        #expect(MailRootDetailToolbarPolicy.readerWidthStoreDelay(windowAge: .seconds(3600)) == .zero)
    }

    @Test("message-list account context prefers a quiet display name")
    func messageListAccountContextPrefersQuietDisplayName() {
        #expect(MailRootMessageListTitlePolicy.accountContext(
            mailboxDisplayName: "Personal",
            accountDisplayName: "Henrik",
            mailboxEmail: "henrik@example.org"
        ) == "Personal")
        #expect(MailRootMessageListTitlePolicy.accountContext(
            mailboxDisplayName: "henrik@example.org",
            accountDisplayName: "Henrik",
            mailboxEmail: "henrik@example.org"
        ) == "Henrik")
    }

    @Test("message-list account context requires a single-account folder")
    func messageListAccountContextRequiresSingleAccountFolder() {
        #expect(MailRootMessageListTitlePolicy.showsAccountContext(
            hasSelectedFolder: true,
            isUnifiedInboxSelected: false,
            isSmartViewSelected: false,
            isAllAttachmentsSelected: false,
            hasSelectedSavedSearch: false
        ))
        #expect(!MailRootMessageListTitlePolicy.showsAccountContext(
            hasSelectedFolder: true,
            isUnifiedInboxSelected: true,
            isSmartViewSelected: false,
            isAllAttachmentsSelected: false,
            hasSelectedSavedSearch: false
        ))
        #expect(!MailRootMessageListTitlePolicy.showsAccountContext(
            hasSelectedFolder: true,
            isUnifiedInboxSelected: false,
            isSmartViewSelected: true,
            isAllAttachmentsSelected: false,
            hasSelectedSavedSearch: false
        ))
        #expect(!MailRootMessageListTitlePolicy.showsAccountContext(
            hasSelectedFolder: false,
            isUnifiedInboxSelected: false,
            isSmartViewSelected: false,
            isAllAttachmentsSelected: false,
            hasSelectedSavedSearch: false
        ))
    }

    @Test("message-list unread count follows the selected destination")
    func messageListUnreadCountFollowsSelectedDestination() {
        #expect(MailRootMessageListTitlePolicy.unreadCount(
            isUnifiedInboxSelected: true,
            isSmartViewSelected: false,
            isAllAttachmentsSelected: false,
            hasSelectedSavedSearch: false,
            selectedFolderUnreadCount: nil,
            unifiedInboxUnreadCounts: [2, 3, 4]
        ) == 9)
        #expect(MailRootMessageListTitlePolicy.unreadCount(
            isUnifiedInboxSelected: false,
            isSmartViewSelected: false,
            isAllAttachmentsSelected: false,
            hasSelectedSavedSearch: false,
            selectedFolderUnreadCount: 7,
            unifiedInboxUnreadCounts: []
        ) == 7)
        #expect(MailRootMessageListTitlePolicy.unreadCount(
            isUnifiedInboxSelected: false,
            isSmartViewSelected: true,
            isAllAttachmentsSelected: false,
            hasSelectedSavedSearch: false,
            selectedFolderUnreadCount: 7,
            unifiedInboxUnreadCounts: []
        ) == nil)
        #expect(MailRootMessageListTitlePolicy.unreadCount(
            isUnifiedInboxSelected: true,
            isSmartViewSelected: false,
            isAllAttachmentsSelected: false,
            hasSelectedSavedSearch: false,
            selectedFolderUnreadCount: nil,
            unifiedInboxUnreadCounts: [0, 0]
        ) == nil)
        #expect(MailRootMessageListTitlePolicy.unreadCount(
            isUnifiedInboxSelected: false,
            isSmartViewSelected: false,
            isAllAttachmentsSelected: false,
            hasSelectedSavedSearch: false,
            selectedFolderUnreadCount: 0,
            unifiedInboxUnreadCounts: []
        ) == nil)
    }

    @Test("message-list account context falls back to a stable email identity")
    func messageListAccountContextFallsBackToStableEmailIdentity() {
        #expect(MailRootMessageListTitlePolicy.accountContext(
            mailboxDisplayName: "henrik@example.org",
            accountDisplayName: "henrik@example.org",
            mailboxEmail: "henrik@example.org"
        ) == "henrik@example.org")
    }

    @Test("message-list folder title matches the mailbox sidebar display name")
    func messageListFolderTitleMatchesMailboxSidebarDisplayName() {
        let sourceID = MailSourceID(accountID: "account", mailboxID: "primary")
        let drafts = Folder(id: "drafts", name: "Entwürfe", role: .drafts)

        // Role folders read as the standard name rather than the server name.
        #expect(MailRootMessageListTitlePolicy.folderTitle(
            folder: drafts,
            sourceID: sourceID,
            aliasPreferences: .defaults
        ) == "Drafts")

        // A Brev-local alias outranks the standard name.
        #expect(MailRootMessageListTitlePolicy.folderTitle(
            folder: drafts,
            sourceID: sourceID,
            aliasPreferences: FolderAliasPreferences(aliases: [
                FolderAliasPreference(
                    folderID: SourceFolderID(sourceID: sourceID, folderID: "drafts"),
                    name: "Kladder"
                )
            ])
        ) == "Kladder")

        // Custom folders keep the name the server gave them.
        #expect(MailRootMessageListTitlePolicy.folderTitle(
            folder: Folder(id: "projects", name: "Projects", role: .custom),
            sourceID: sourceID,
            aliasPreferences: .defaults
        ) == "Projects")
    }
}

@Suite("MailRootComposeSurface")
struct MailRootComposeSurfaceTests {
    @Test("iPad at regular width composes in a sheet, not a second window")
    func regularWidthIPadUsesSheet() {
        #expect(MailRootComposePresentationPolicy.surface(idiom: .pad, isRegularWidth: true) == .sheet)
    }

    @Test("iPhone and compact iPad compose in a sheet")
    func compactSurfacesUseSheet() {
        #expect(MailRootComposePresentationPolicy.surface(idiom: .phone, isRegularWidth: false) == .sheet)
        #expect(MailRootComposePresentationPolicy.surface(idiom: .pad, isRegularWidth: false) == .sheet)
    }

    @Test("a new window is opened only when it is requested on an iPad at regular width")
    func explicitRequestOpensWindow() {
        #expect(MailRootComposePresentationPolicy.surface(
            idiom: .pad, isRegularWidth: true, requestedNewWindow: true
        ) == .detachedWindow)
        #expect(MailRootComposePresentationPolicy.surface(
            idiom: .pad, isRegularWidth: false, requestedNewWindow: true
        ) == .sheet)
        #expect(MailRootComposePresentationPolicy.surface(
            idiom: .phone, isRegularWidth: true, requestedNewWindow: true
        ) == .sheet)
    }
}
