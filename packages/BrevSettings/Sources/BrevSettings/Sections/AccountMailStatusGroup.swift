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

/// Whether an account gets its mail, and why not.
struct AccountMailStatus: Equatable {
    /// Why no mail comes and when Brev tries again, or `nil` when all is well.
    let problem: String?
    /// How new the mail is.
    let freshness: String?
    /// Whether trying again now can help. Before the server's own deadline, or with a refused sign-in, it can't.
    let canRetry: Bool

    /// - Parameter retryAt: When the server accepts requests again, if it has asked for a pause.
    init(health: AccountSyncHealth, retryAt: Date?) {
        let hasProblem = retryAt != nil || health.requiresUserAction || health.canRetryWithoutUserAction
        if hasProblem {
            let reason = health.lastErrorDescription
                ?? String(localized: "Brev can't get new mail for this account.", bundle: .module)
            problem = retryAt.map {
                let time = $0.formatted(date: .omitted, time: .shortened)
                return reason.explained(by: String(localized: "Brev tries again at \(time).", bundle: .module))
            } ?? reason
        } else {
            problem = nil
        }
        freshness = if health.state == .syncing {
            String(localized: "Getting mail…", bundle: .module)
        } else {
            health.lastSuccessfulSyncAt.map { date in
                let day: Date.FormatStyle.DateStyle = Calendar.current.isDateInToday(date) ? .omitted : .abbreviated
                return String(localized: "Updated \(date.formatted(date: day, time: .shortened))", bundle: .module)
            }
        }
        canRetry = hasProblem && retryAt == nil && !health.requiresUserAction
    }

    /// Whether there is anything to show.
    var isEmpty: Bool { problem == nil && freshness == nil }
}

/// Tells on an account's page whether its mail is up to date.
struct AccountMailStatusGroup: View {
    let status: AccountMailStatus
    /// Gets new mail now.
    let onRetry: () async -> Void
    @State private var isRetrying = false

    var body: some View {
        SettingsGroup {
            if let problem = status.problem {
                BrevInlineStatus(
                    message: problem,
                    tone: .warning,
                    actionTitle: status.canRetry ? String(localized: "Try Again", bundle: .module) : nil,
                    onAction: retry,
                    lineLimit: nil
                )
                .settingsStatusPlacement()
                .disabled(isRetrying)
            }
            if let freshness = status.freshness {
                SettingsValueRow(title: String(localized: "Mail", bundle: .module), value: freshness)
            }
        }
    }

    private func retry() {
        guard !isRetrying else { return }
        isRetrying = true
        Task {
            await onRetry()
            isRetrying = false
        }
    }
}
