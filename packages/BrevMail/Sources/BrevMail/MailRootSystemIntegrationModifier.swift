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
import CoreSpotlight
import Foundation
import SwiftUI

/// Resolved local navigation target for a Spotlight or Handoff message activity.
struct MailActivityMessageRoute: Equatable, Sendable {
    let sourceID: MailSourceID?
    let folderID: Folder.ID
    let messageID: MessageHeader.ID
}

/// Resolved local compose target for a Handoff compose activity.
struct MailActivityComposeRoute: Equatable, Sendable {
    let sourceID: MailSourceID?
    let prefill: ComposePrefill
}

/// Pure routing decisions for Spotlight search continuations and Apple Handoff activities.
enum MailActivityRoutingPolicy {
    /// Resolves a Spotlight or Handoff view-message target only when the referenced account exists locally.
    static func resolveMessageRoute(
        accountID: BrevAccount.ID,
        folderID: Folder.ID,
        messageID: MessageHeader.ID,
        availableAccountIDs: Set<BrevAccount.ID>,
        visibleSections: [MailSourceSection]
    ) -> MailActivityMessageRoute? {
        guard availableAccountIDs.contains(accountID),
              !folderID.isEmpty,
              !messageID.isEmpty
        else {
            return nil
        }

        let matchingSection = visibleSections.first { section in
            section.account.id == accountID
                && section.folders.contains { $0.id == folderID }
        } ?? visibleSections.first { section in
            section.account.id == accountID
        }

        return MailActivityMessageRoute(
            sourceID: matchingSection?.id,
            folderID: folderID,
            messageID: messageID
        )
    }

    /// Resolves a Handoff compose request only when the referenced account exists locally.
    static func resolveComposeRoute(
        payload: HandoffComposePayload,
        availableAccountIDs: Set<BrevAccount.ID>,
        visibleSections: [MailSourceSection]
    ) -> MailActivityComposeRoute? {
        guard availableAccountIDs.contains(payload.accountID) else {
            return nil
        }

        let matchingSection = visibleSections.first { $0.account.id == payload.accountID }
        let prefill = ComposePrefill(
            to: payload.to,
            cc: payload.cc,
            bcc: payload.bcc,
            subject: payload.subject,
            bodyText: payload.body
        )
        return MailActivityComposeRoute(
            sourceID: matchingSection?.id,
            prefill: prefill
        )
    }
}

/// Keeps Spotlight indexing/continuation and Handoff continuation cleanly isolated from `BrevMailRootView`.
struct MailRootSystemIntegrationModifier: ViewModifier {
    let currentFolderHeaders: [MessageHeader]
    let onIndexHeaders: ([MessageHeader]) -> Void
    let onSpotlightSettingsChanged: () -> Void
    let onSpotlightActivity: (CoreSpotlightItemIdentifier) -> Void
    let onViewMessageHandoff: (HandoffViewMessagePayload) -> Void
    let onComposeHandoff: (HandoffComposePayload) -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: currentFolderHeaders) { _, headers in
                onIndexHeaders(headers)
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
