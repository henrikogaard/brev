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
import SwiftUI

/// Warns about a sender who may not be who they say. Both readers show it above the message.
struct SenderWarningBanner: View {
    @Environment(\.senderWarningHistory) private var history
    let header: MessageHeader
    let authenticationResults: String?

    var body: some View {
        if let warning = MessageHeaderAnalyzer.warning(
            for: header, authenticationResults: authenticationResults,
            writtenAddresses: history?.written ?? [], knownDomains: history?.knownDomains ?? []
        ), history != nil || MessageHeaderAnalyzer.hasDMARCFail(in: authenticationResults) {
            BrevNotice(
                title(for: warning),
                detail: explanation(for: warning) + "\n"
                    + String(localized: "Sender address: \(header.from.email)", bundle: .module),
                systemImage: "exclamationmark.shield",
                tone: .warning
            )
        }
    }

    private func title(for warning: SenderAuthWarning) -> String {
        switch warning {
        case .dmarcFail, .dmarcFailAndDisplayNameMismatch:
            return String(localized: "The sender couldn't be confirmed", bundle: .module)
        case .displayNameMismatch:
            return String(localized: "The sender's name and address don't match", bundle: .module)
        case .lookAlikeDomain(let expected):
            let actual = String(header.from.email.split(separator: "@").last ?? "")
            return String(localized: "This came from \(actual). It may pretend to be \(expected).", bundle: .module)
        }
    }

    private func explanation(for warning: SenderAuthWarning) -> String {
        switch warning {
        case .dmarcFail, .dmarcFailAndDisplayNameMismatch:
            String(
                localized: "This mail may not come from the address it shows. Check the address before you reply.",
                bundle: .module
            )
        case .displayNameMismatch:
            String(localized: "The name mentions another domain than the sender's address.", bundle: .module)
        case .lookAlikeDomain:
            String(
                localized: "The name or address looks like someone you know. Check the spelling before you reply.",
                bundle: .module
            )
        }
    }
}
