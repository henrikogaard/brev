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

import Foundation

/// Errors specific to sending S/MIME protected mail through the Gmail API.
public enum GmailProtectedSendError: Error, Sendable, Equatable, LocalizedError {
    /// A single Gmail message cannot isolate Bcc recipients, so encryption with Bcc is refused.
    case encryptedBccUnsupported

    public var errorDescription: String? {
        switch self {
        case .encryptedBccUnsupported:
            String(
                localized: "Gmail can't send encrypted mail with Bcc recipients without revealing them. Remove the Bcc recipients or turn off encryption.",
                bundle: .module
            )
        }
    }
}
