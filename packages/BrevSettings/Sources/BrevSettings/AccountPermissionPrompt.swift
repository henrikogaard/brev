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
import SwiftUI

/// Runs an account's incremental-consent flow so a feature that needs an
/// additional permission can work. The host app injects it into the SwiftUI
/// environment; views never learn which provider is asking.
///
/// An object, so the host can keep one for its lifetime. A new closure in the
/// environment on each pass would redraw every view that reads it.
public final class AccountPermissionGrantAction: Sendable {
    private let run: @MainActor @Sendable (BrevAccount.ID, AccountPermissionRequiredError.Kind) async throws -> Void

    /// Creates the action from the host's consent flow.
    public init(
        _ run: @escaping @MainActor @Sendable (BrevAccount.ID, AccountPermissionRequiredError.Kind) async throws -> Void
    ) {
        self.run = run
    }

    /// Asks the user for `kind` on `accountID` and installs the new grant.
    @MainActor
    public func callAsFunction(
        accountID: BrevAccount.ID,
        kind: AccountPermissionRequiredError.Kind
    ) async throws {
        try await run(accountID, kind)
    }
}

private struct AccountPermissionGrantKey: EnvironmentKey {
    static let defaultValue: AccountPermissionGrantAction? = nil
}

public extension EnvironmentValues {
    /// The host's consent flow for additional account permissions; nil in
    /// previews and tests.
    var accountPermissionGrant: AccountPermissionGrantAction? {
        get { self[AccountPermissionGrantKey.self] }
        set { self[AccountPermissionGrantKey.self] = newValue }
    }
}

public extension View {
    /// Shows a "Grant access" prompt while `requirement` is set.
    ///
    /// Confirming runs the environment's consent flow for the account and then
    /// calls `retry` exactly once; `retry` must treat a second permission error
    /// as a plain failure. Cancelling clears the requirement.
    func accountPermissionPrompt(
        _ requirement: Binding<AccountPermissionRequiredError?>,
        retry: @escaping @MainActor () async -> Void
    ) -> some View {
        modifier(AccountPermissionPromptModifier(requirement: requirement, retry: retry))
    }
}

private struct AccountPermissionPromptModifier: ViewModifier {
    @Environment(\.accountPermissionGrant) private var grant
    @Binding var requirement: AccountPermissionRequiredError?
    let retry: @MainActor () async -> Void
    @State private var failureMessage: String?

    func body(content: Content) -> some View {
        content
            .alert(
                requirement?.promptTitle ?? "",
                isPresented: Binding(
                    get: { requirement != nil },
                    set: { if !$0 { requirement = nil } }
                ),
                presenting: requirement
            ) { pending in
                Button(AccountPermissionRequiredError.grantActionTitle) {
                    requirement = nil
                    Task { await grantAndRetry(pending) }
                }
                Button(String(localized: "Cancel", bundle: .module), role: .cancel) { requirement = nil }
            } message: { pending in
                Text(pending.errorDescription ?? "")
            }
            .alert(
                String(localized: "Couldn't grant access", bundle: .module),
                isPresented: Binding(
                    get: { failureMessage != nil },
                    set: { if !$0 { failureMessage = nil } }
                )
            ) {
                Button(String(localized: "OK", bundle: .module), role: .cancel) { failureMessage = nil }
            } message: {
                Text(failureMessage ?? "")
            }
    }

    @MainActor
    private func grantAndRetry(_ pending: AccountPermissionRequiredError) async {
        guard let grant else {
            failureMessage = String(localized: "Granting access isn't available here.", bundle: .module)
            return
        }
        do {
            try await AccountPermissionRetry.grantThenRetry(
                grant: { try await grant(accountID: pending.accountID, kind: pending.kind) },
                operation: { await retry() }
            )
        } catch {
            failureMessage = error.localizedDescription
        }
    }
}
