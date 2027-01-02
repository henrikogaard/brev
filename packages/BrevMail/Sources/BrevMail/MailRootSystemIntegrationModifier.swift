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
import BrevDesign
import BrevSettings
import CoreSpotlight
import Foundation
import SwiftUI

/// Resolved local navigation target for a Spotlight or Handoff message activity.
struct MailActivityMessageRoute: Equatable, Sendable {
    let sourceID: MailSourceID
    let folderID: Folder.ID
    let messageID: MessageHeader.ID
}

/// Resolved compose presentation for a Handoff compose activity.
enum MailActivityComposeTarget: Equatable, Sendable {
    /// New standalone message prefilled with handed-off fields.
    case prefill(ComposePrefill)
    /// Restored reply draft preserving RFC `In-Reply-To` and `threadID` metadata.
    case replyDraft(Draft)
}

/// Resolved local compose target for a Handoff compose activity.
struct MailActivityComposeRoute: Equatable, Sendable {
    let sourceID: MailSourceID
    let target: MailActivityComposeTarget
}

/// Pure routing decisions for Spotlight search continuations and Apple Handoff activities.
enum MailActivityRoutingPolicy {
    /// Startup can publish an unrelated account before the linked mailbox and its folders arrive.
    static func isSourceLoaded(for route: NotificationMailRoute, in sections: [MailSourceSection]) -> Bool {
        sections.contains { section in
            section.account.id == route.accountID
                && (route.sourceID == nil || section.id == route.sourceID)
                && section.folders.contains { $0.id == route.folderID }
        }
    }

    /// Resolves a Spotlight or Handoff view-message target only when the referenced account
    /// exists locally and belongs to a currently visible source section.
    static func resolveMessageRoute(
        accountID: BrevAccount.ID,
        folderID: Folder.ID,
        messageID: MessageHeader.ID,
        availableAccountIDs: Set<BrevAccount.ID>,
        visibleSections: [MailSourceSection],
        sourceID: MailSourceID? = nil
    ) -> MailActivityMessageRoute? {
        guard availableAccountIDs.contains(accountID),
              !folderID.isEmpty,
              !messageID.isEmpty
        else {
            return nil
        }

        if let sourceID {
            guard sourceID.accountID == accountID,
                  visibleSections.contains(where: { $0.id == sourceID && $0.folders.contains { $0.id == folderID } })
            else { return nil }
            return MailActivityMessageRoute(sourceID: sourceID, folderID: folderID, messageID: messageID)
        }
        let matchingSection = visibleSections.first { section in
            section.account.id == accountID
                && section.folders.contains { $0.id == folderID }
        } ?? visibleSections.first { section in
            section.account.id == accountID
        }
        guard let matchingSection else {
            return nil
        }

        return MailActivityMessageRoute(
            sourceID: matchingSection.id,
            folderID: folderID,
            messageID: messageID
        )
    }

    /// Resolves a Handoff compose request only when the referenced account exists locally
    /// and has a matching visible source section so compose never opens under a different account.
    static func resolveComposeRoute(
        payload: HandoffComposePayload,
        availableAccountIDs: Set<BrevAccount.ID>,
        visibleSections: [MailSourceSection],
        draftID: String = UUID().uuidString
    ) -> MailActivityComposeRoute? {
        guard availableAccountIDs.contains(payload.accountID),
              let matchingSection = visibleSections.first(where: { $0.account.id == payload.accountID })
        else {
            return nil
        }

        if payload.replyToMessageID != nil || payload.threadID != nil {
            let draft = Draft(
                id: draftID,
                remoteID: nil,
                threadID: payload.threadID,
                inReplyToMessageID: payload.replyToMessageID,
                to: ComposeDraftBuilder.recipientAddresses(from: payload.to).map { Correspondent(email: $0) },
                cc: ComposeDraftBuilder.recipientAddresses(from: payload.cc).map { Correspondent(email: $0) },
                bcc: ComposeDraftBuilder.recipientAddresses(from: payload.bcc).map { Correspondent(email: $0) },
                subject: payload.subject,
                htmlBody: ComposeHTMLBodyPolicy.html(fromEditorText: payload.body)
            )
            return MailActivityComposeRoute(
                sourceID: matchingSection.id,
                target: .replyDraft(draft)
            )
        }

        let prefill = ComposePrefill(
            to: payload.to,
            cc: payload.cc,
            bcc: payload.bcc,
            subject: payload.subject,
            bodyText: payload.body
        )
        return MailActivityComposeRoute(
            sourceID: matchingSection.id,
            target: .prefill(prefill)
        )
    }
}

/// Keeps Spotlight indexing/continuation and Handoff continuation cleanly isolated from `BrevMailRootView`.
struct MailRootSystemIntegrationModifier: ViewModifier {
    let navigation: MailNavigationState
    let onIndexHeaders: ([MessageHeader]) -> Void
    let onSpotlightSettingsChanged: () -> Void
    let onSpotlightActivity: (CoreSpotlightItemIdentifier) -> Void
    let onViewMessageHandoff: (HandoffViewMessagePayload) -> Void
    let onComposeHandoff: (HandoffComposePayload) -> Void

    func body(content: Content) -> some View {
        content
            .background {
                SpotlightHeaderIndexObserver(
                    navigation: navigation,
                    onIndexHeaders: onIndexHeaders
                )
            }
            .onReceive(
                NotificationCenter.default.publisher(for: .brevSpotlightIndexingSettingsDidChange)
            ) { _ in
                onSpotlightSettingsChanged()
            }
            .onContinueUserActivity(CSSearchableItemActionType) { activity in
                guard let rawID = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String,
                      let itemID = CoreSpotlightItemIdentifier(uniqueIdentifier: rawID)
                else { return }
                onSpotlightActivity(itemID)
            }
            .onContinueUserActivity(BrevHandoffActivity.viewMessageType) { activity in
                guard let payload = BrevHandoffActivity.viewMessagePayload(from: activity) else { return }
                onViewMessageHandoff(payload)
            }
            .onContinueUserActivity(BrevHandoffActivity.composeType) { activity in
                guard let payload = BrevHandoffActivity.composePayload(from: activity) else { return }
                onComposeHandoff(payload)
            }
    }
}

/// Observes `navigation.currentFolderHeaders` in a zero-layout leaf view so
/// scroll pagination does not invalidate `BrevMailRootView`'s 3-pane split view.
/// Stays unmounted when Spotlight indexing is disabled so disabled sessions
/// pay zero `[MessageHeader]` retention or `O(N)` diffing cost on `@MainActor`.
private struct SpotlightHeaderIndexObserver: View {
    @BrevPreference(SpotlightIndexingSettings.Key.isEnabled) private var isSpotlightEnabled = false
    let navigation: MailNavigationState
    let onIndexHeaders: ([MessageHeader]) -> Void

    var body: some View {
        if isSpotlightEnabled {
            Color.clear
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
                .onChange(of: navigation.currentFolderHeaders, initial: true) { _, headers in
                    onIndexHeaders(headers)
                }
        }
    }
}
