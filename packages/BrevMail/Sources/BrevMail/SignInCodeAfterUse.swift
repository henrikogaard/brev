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
import Foundation

/// The message a person just used a sign-in code or link from (#239, ADR-0088).
///
/// Carries only the identifiers the after-use action needs, never the code,
/// the link, or the sender.
public struct SignInCodeUsedMessage: Equatable, Sendable {
    public let accountID: String
    public let messageID: String
    /// The folder the message arrived in; without it no action is taken.
    public let folderID: String?
    /// The mail source the message belongs to, when the account has several.
    public let sourceID: MailSourceID?

    public init(accountID: String, messageID: String, folderID: String?, sourceID: MailSourceID? = nil) {
        self.accountID = accountID
        self.messageID = messageID
        self.folderID = folderID
        self.sourceID = sourceID
    }
}

/// The mailbox actions the after-use setting can apply; backed by
/// `NotificationActionExecutor`, the path Mark as read and Archive already use
/// for notification actions.
@MainActor
public protocol SignInCodeAfterUseExecuting: AnyObject {
    /// Marks the routed message read; failures are reported only as `false`.
    func markRead(route: NotificationMailRoute) async -> Bool
    /// Archives the routed message; failures are reported only as `false`.
    func archive(route: NotificationMailRoute) async -> Bool
    /// Whether the account (and source) currently has an Archive destination.
    func canArchive(accountID: String, sourceID: MailSourceID?) async -> Bool
}

extension NotificationActionExecutor: SignInCodeAfterUseExecuting {}

/// Applies the account's chosen after-use action to the one message the person
/// used a code or link from (#239, ADR-0088).
///
/// Called only after Copy or Open, never on dismiss, Escape or timeout. A
/// failure is swallowed: no alert, no retry, and no other message is touched.
@MainActor
public final class SignInCodeAfterUseDispatcher {
    private let settings: () -> SignInCodeSettings
    private let executor: any SignInCodeAfterUseExecuting

    /// - Parameters:
    ///   - settings: Reads the current device-local per-account action.
    ///   - executor: The mailbox action path (or a test double).
    public init(
        settings: @escaping () -> SignInCodeSettings,
        executor: any SignInCodeAfterUseExecuting
    ) {
        self.settings = settings
        self.executor = executor
    }

    /// Applies the account's after-use action to `message`; does nothing for
    /// Leave unchanged, a missing folder, or Archive on an account without an
    /// Archive destination.
    public func apply(to message: SignInCodeUsedMessage) async {
        guard let folderID = message.folderID, !folderID.isEmpty else { return }
        let route = NotificationMailRoute(
            accountID: message.accountID,
            folderID: folderID,
            messageID: message.messageID,
            sourceID: message.sourceID
        )
        switch settings().accountOverride(for: message.accountID).afterUse {
        case .leaveUnchanged:
            return
        case .markRead:
            _ = await executor.markRead(route: route)
        case .archive:
            guard await executor.canArchive(accountID: message.accountID, sourceID: message.sourceID) else { return }
            _ = await executor.archive(route: route)
        }
    }
}
