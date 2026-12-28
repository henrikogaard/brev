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
import BrevThemes
import SwiftUI

/// Says that pictures from the internet were left out, and offers to load them once or always. Both readers show it.
struct BlockedImagesNotice: View {
    let report: MessageRemoteContentAssetReport
    let senderEmail: String
    let onLoad: () -> Void
    /// Called with the rule that makes Brev load them without asking next time.
    let onAlwaysLoad: (_ allow: (inout RemoteContentPolicy) -> Void) -> Void

    var body: some View {
        let presentation = MessageRemoteContentPrivacyPresentation.resolve(report)
        BrevNotice(presentation.title, systemImage: "eye.slash") {
            BrevButton(verbatim: presentation.primaryActionTitle, style: .secondary, size: .compact, action: onLoad)
                .accessibilityHint(presentation.explanation)
            BrevOverflowMenu(label: String(localized: "More choices for images", bundle: .module)) {
                Button(String(localized: "Always Load from \(senderEmail)", bundle: .module)) {
                    onAlwaysLoad { $0.allow(senderEmail: senderEmail) }
                }
                if let domain = RemoteContentPolicy.senderDomain(for: senderEmail) {
                    Button(String(localized: "Always Load from Everyone at \(domain)", bundle: .module)) {
                        onAlwaysLoad { $0.allow(domain: domain) }
                    }
                }
            }
        }
        .help(presentation.explanation)
    }
}

/// Asks whether the sender may know that the message was opened. Nothing is sent without an answer.
struct ReadReceiptRequestNotice: View {
    let status: MessageReadReceiptResponses.Status
    var isBlocked = false
    let onSend: () -> Void
    let onDecline: () -> Void

    var body: some View {
        switch status {
        case .pending, .sending, .failed:
            let failed = status == .failed
            BrevNotice(
                failed
                    ? String(localized: "Couldn't send the read receipt.", bundle: .module)
                    : String(localized: "The sender wants to know when you have read this.", bundle: .module),
                systemImage: failed ? nil : "envelope.badge",
                tone: failed ? .danger : .info
            ) {
                Group {
                    BrevButton("Don't Send", style: .secondary, size: .compact, bundle: .module, action: onDecline)
                    BrevButton(
                        verbatim: failed
                            ? String(localized: "Try Again", bundle: .module)
                            : String(localized: "Send Receipt", bundle: .module),
                        style: .secondary,
                        size: .compact,
                        action: onSend
                    )
                    .disabled(isBlocked)
                }
                .disabled(status == .sending)
            }
        case .sent:
            BrevNotice(String(localized: "Read receipt sent", bundle: .module), tone: .success)
        case .declined:
            EmptyView()
        }
    }
}

/// Says what a signature or encryption means for reading this message.
struct MessageSecurityNotice: View {
    /// The words for one state, or nil when there is nothing to say.
    struct Presentation: Equatable {
        let title: String
        var detail: String?
        let symbol: String
        var tone = BrevInlineStatusTone.info

        init?(_ state: MessageSecurityState) {
            let unchecked = String(localized: "Brev can't check the signature.", bundle: .module)
            let changed = String(
                localized: "The signature doesn't match. The message may have been changed on its way.",
                bundle: .module
            )
            let decrypted = String(localized: "This message was encrypted", bundle: .module)
            switch state {
            case .none, .signed(.unsigned):
                return nil
            case .encrypted, .decryptionFailed:
                title = String(localized: "This message is encrypted", bundle: .module)
                detail = String(localized: "Brev can't open it. Read it in an app that has your certificate.", bundle: .module)
                symbol = "lock"
                tone = .warning
            case .decrypted(.unsigned):
                title = decrypted
                symbol = "lock.open"
            case .decrypted(.verified(let signer)):
                title = decrypted
                detail = String(localized: "Signed by \(signer)", bundle: .module)
                symbol = "lock.open"
            case .decrypted(.unverified):
                title = decrypted
                detail = unchecked
                symbol = "lock.open"
            case .decrypted(.failed):
                title = decrypted
                detail = changed
                symbol = "exclamationmark.shield"
                tone = .warning
            case .signed(.verified(let signer)):
                title = String(localized: "Signed by \(signer)", bundle: .module)
                symbol = "signature"
            case .signed(.unverified):
                title = String(localized: "This message is signed", bundle: .module)
                detail = unchecked
                symbol = "signature"
            case .signed(.failed):
                title = String(localized: "This message is signed", bundle: .module)
                detail = changed
                symbol = "exclamationmark.shield"
                tone = .warning
            }
        }
    }

    let state: MessageSecurityState

    var body: some View {
        if let presentation = Presentation(state) {
            BrevNotice(
                presentation.title,
                detail: presentation.detail,
                systemImage: presentation.symbol,
                tone: presentation.tone
            )
        }
    }
}
