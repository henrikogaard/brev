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

import SwiftUI

/// A request to show ``MailAccountSetupSheet``.
///
/// Present it with `sheet(item:)`. The sheet keeps the address it is created
/// with, so a separate flag and address could open it with the address missing.
public struct MailAccountSetupRequest: Identifiable, Sendable {
    public let id = UUID()
    /// The account to sign in to again. Empty adds a new one.
    public let emailAddress: String

    /// Creates a request.
    /// - Parameter emailAddress: The account to sign in to again. Empty adds a new one.
    public init(emailAddress: String = "") {
        self.emailAddress = emailAddress
    }
}

/// Entry sheet for adding a mail account via standards IMAP/SMTP or native JMAP.
public struct MailAccountSetupSheet: View {
    public enum ProtocolChoice: String, CaseIterable, Identifiable, Sendable {
        case imapSMTP
        case jmap

        public var id: String { rawValue }
    }

    @Bindable private var session: AppSession
    private let initialEmailAddress: String
    private let initialProtocol: ProtocolChoice?
    private let onClose: () -> Void

    /// Creates the sheet.
    /// - Parameters:
    ///   - session: Owns the lookup and the sign-in.
    ///   - initialEmailAddress: The account to repair. Empty adds a new account.
    ///   - initialProtocol: Skips the provider list and starts with this kind of server.
    ///   - onClose: Runs when the setup is cancelled or done.
    public init(
        session: AppSession,
        initialEmailAddress: String = "",
        initialProtocol: ProtocolChoice? = nil,
        onClose: @escaping () -> Void
    ) {
        self.session = session
        self.initialEmailAddress = initialEmailAddress
        self.initialProtocol = initialProtocol
        self.onClose = onClose
    }

    public var body: some View {
        if session.authFailureRequiresJMAPTokenUpdate {
            JMAPAccountSetupView(
                session: session,
                initialEmailAddress: initialEmailAddress,
                onClose: onClose
            )
        } else {
            IMAPAccountSetupSheet(
                session: session,
                initialEmailAddress: initialEmailAddress,
                root: firstStep,
                initialProtocol: initialProtocol ?? (offersEmailSetup ? .imapSMTP : .jmap),
                onClose: onClose
            )
        }
    }

    private var offersEmailSetup: Bool {
        session.canUseIMAPAccountSetup || session.canDiscoverIMAPSettings
    }

    private var firstStep: IMAPAccountSetupPresentation.Step {
        switch initialProtocol {
        case .imapSMTP: .address
        case .jmap: .servers
        case nil: IMAPAccountSetupPresentation.firstStep(
                offersProviderSignIn: session.canStartGoogleSignIn || session.canStartMicrosoftSignIn,
                offersEmailSetup: offersEmailSetup,
                offersJMAP: session.canUseJMAPAccountSetup
            )
        }
    }
}
