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

/// Signals that a provider needs an additional account permission before the
/// requested action can run.
///
/// Views catch this error, offer a "Grant access" prompt, run the app's
/// incremental-consent flow for `accountID`, and retry the action once. The
/// error is provider-neutral so views never need to know which provider asked.
public struct AccountPermissionRequiredError: Error, LocalizedError, Sendable, Hashable {
    /// The kind of additional permission that is missing.
    public enum Kind: String, Sendable, Hashable, Codable {
        /// Permission to change mail settings such as auto-reply and server rules.
        case mailSettings
    }

    /// The missing permission.
    public let kind: Kind
    /// The account that must grant the permission.
    public let accountID: BrevAccount.ID

    /// Creates the error for `accountID`.
    public init(kind: Kind, accountID: BrevAccount.ID) {
        self.kind = kind
        self.accountID = accountID
    }

    /// Safe user-facing description.
    public var errorDescription: String? {
        switch kind {
        case .mailSettings:
            String(
                localized: "Brev needs your permission to change mail settings for this account.",
                bundle: .module
            )
        }
    }

    /// Title for the prompt that asks the user to grant the permission.
    public var promptTitle: String {
        switch kind {
        case .mailSettings:
            String(localized: "Allow Brev to change mail settings?", bundle: .module)
        }
    }

    /// Label for the prompt's confirm button.
    public static var grantActionTitle: String {
        String(localized: "Grant access", bundle: .module)
    }
}

/// Pure helpers for the "ask, grant, retry once" flow around
/// `AccountPermissionRequiredError`.
public enum AccountPermissionRetry {
    /// Returns the permission requirement carried by `error`, if any.
    public static func requirement(in error: Error) -> AccountPermissionRequiredError? {
        error as? AccountPermissionRequiredError
    }

    /// Runs `grant` and then retries `operation` exactly once.
    ///
    /// A failed grant throws before the operation runs again, and a second
    /// failure of the operation is thrown as is, never prompting again.
    public static func grantThenRetry<Result>(
        grant: () async throws -> Void,
        operation: () async throws -> Result
    ) async throws -> Result {
        try await grant()
        return try await operation()
    }
}
