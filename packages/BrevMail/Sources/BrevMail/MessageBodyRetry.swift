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

/// What a reader does when the provider has asked Brev to wait: it says until when, and then asks again by itself.
enum MessageBodyRetry {
    /// When the provider accepts requests again, or `nil` when it has not asked for a pause.
    static func date(for backend: any MailBackend) -> Date? {
        backend.extensionService(MailboxAvailabilityProviding.self)?.retryAvailableAt
    }

    /// `reason`, and when Brev tries again.
    static func explanation(_ reason: String, retryAt: Date?) -> String {
        guard let retryAt else { return reason }
        let time = retryAt.formatted(date: .omitted, time: .shortened)
        return reason.explained(by: String(localized: "Brev tries again at \(time).", bundle: .module))
    }
}

extension View {
    /// Calls `retry` once when `date` has passed, while the view is on screen.
    func retriesMessageBody(at date: Date?, retry: @escaping @MainActor () -> Void) -> some View {
        task(id: date) {
            guard let date else { return }
            // A second later, so the pause is over also when the clocks differ a little.
            try? await Task.sleep(for: .seconds(max(1, date.timeIntervalSinceNow + 1)))
            guard !Task.isCancelled else { return }
            retry()
        }
    }
}
