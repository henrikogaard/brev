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
import Foundation
import SwiftUI

/// Names drafts and scheduled messages that were lost with the local encryption key, until dismissed.
struct LocalStoreRecoveryNotice: View {
    @BrevPreference(LocalStoreRecoveryLog.defaultsKey) private var storedLosses = Data()

    var body: some View {
        let losses = LocalStoreRecoveryLog.losses(in: storedLosses)
        if !losses.isEmpty {
            BrevInlineStatus(
                message: Self.message(for: losses),
                tone: .warning,
                onDismiss: { storedLosses = Data() },
                lineLimit: nil
            )
        }
    }

    static func message(for losses: [LocalStoreRecoveryLoss]) -> String {
        let explanation = String(
            localized: "The encryption key for mail saved on this device was missing. This can happen after restoring a backup. Your mail is downloaded again, but some items could not be fully restored.",
            bundle: .module
        )
        return ([explanation] + losses.map { "\($0.accountName): \(details(of: $0))" }).joined(separator: "\n")
    }

    private static func details(of loss: LocalStoreRecoveryLoss) -> String {
        var parts: [String] = []
        if loss.localDrafts > 0 {
            parts.append(String(localized: "Drafts stored only on this device: \(loss.localDrafts).", bundle: .module))
        }
        if loss.savedDrafts > 0 {
            parts.append(String(
                localized: "Saved drafts that may lack your latest changes: \(loss.savedDrafts).",
                bundle: .module
            ))
        }
        if loss.scheduledSends > 0 {
            parts.append(String(localized: "Scheduled messages that will not be sent: \(loss.scheduledSends).", bundle: .module))
        }
        return parts.joined(separator: " ")
    }
}
