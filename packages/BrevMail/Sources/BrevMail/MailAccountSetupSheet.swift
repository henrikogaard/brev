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

import BrevDesign
import BrevThemes
import SwiftUI

/// Entry sheet for adding a mail account via standards IMAP/SMTP or native JMAP.
public struct MailAccountSetupSheet: View {
    public enum ProtocolChoice: String, CaseIterable, Identifiable, Sendable {
        case imapSMTP
        case jmap

        public var id: String { rawValue }
    }

    @Environment(\.brevTheme) private var theme
    @Bindable private var session: AppSession
    @State private var showsPicker: Bool
    @State private var selectedProtocol: ProtocolChoice
    private let initialEmailAddress: String
    private let onClose: () -> Void

    public init(
        session: AppSession,
        initialEmailAddress: String = "",
        initialProtocol: ProtocolChoice? = nil,
        onClose: @escaping () -> Void
    ) {
        self.session = session
        self.initialEmailAddress = initialEmailAddress
        self.onClose = onClose
        let resolvedProtocol: ProtocolChoice = if let initialProtocol {
            initialProtocol
        } else if session.authFailureRequiresJMAPTokenUpdate {
            .jmap
        } else {
            .imapSMTP
        }
        _showsPicker = State(initialValue: initialProtocol == nil && initialEmailAddress.isEmpty)
        _selectedProtocol = State(initialValue: resolvedProtocol)
    }

    public var body: some View {
        #if os(macOS)
        if showsPicker && !session.authFailureRequiresJMAPTokenUpdate {
            LoginView(session: session, otherAccount: { showsPicker = false }, onClose: onClose)
        } else {
            accountForm
        }
        #else
        accountForm
        #endif
    }

    @ViewBuilder
    private var accountForm: some View {
        let isReauth = !initialEmailAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if session.authFailureRequiresJMAPTokenUpdate {
            JMAPAccountSetupView(
                session: session,
                initialEmailAddress: initialEmailAddress,
                onClose: onClose
            )
        } else if session.canUseJMAPAccountSetup, !isReauth {
            VStack(spacing: 0) {
                #if os(macOS)
                unifiedHeader
                #endif
                protocolSwitcher
                Group {
                    #if os(macOS)
                    let hidesEmbeddedHeader = true
                    #else
                    let hidesEmbeddedHeader = false
                    #endif
                    switch selectedProtocol {
                    case .imapSMTP:
                        IMAPAccountSetupSheet(
                            session: session,
                            initialEmailAddress: initialEmailAddress,
                            hidesHeader: hidesEmbeddedHeader,
                            onClose: onClose
                        )
                    case .jmap:
                        JMAPAccountSetupView(
                            session: session,
                            initialEmailAddress: initialEmailAddress,
                            hidesHeader: hidesEmbeddedHeader,
                            onClose: onClose
                        )
                    }
                }
            }
            .background(theme.bgPrimary.color)
        } else {
            IMAPAccountSetupSheet(
                session: session,
                initialEmailAddress: initialEmailAddress,
                onClose: onClose
            )
        }
    }

    #if os(macOS)
    private var unifiedHeader: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            HStack(alignment: .top, spacing: BrevSpacing.md) {
                BrevBrandIcon(size: 32, cornerRadius: BrevRadius.sm)
                VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                    Text("Add mail account", bundle: .module)
                        .brevFont(.title)
                        .foregroundStyle(theme.textPrimary.color)
                    Text(verbatim: IMAPAccountSetupPresentation.emailFirstSubtitle)
                        .brevFont(.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Label {
                Text(verbatim: IMAPAccountSetupPresentation.keychainPrivacyNote)
                    .brevFont(.caption)
                    .foregroundStyle(theme.textTertiary.color)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "lock")
                    .foregroundStyle(theme.textTertiary.color)
            }
        }
        .frame(maxWidth: 520, alignment: .leading)
        .padding(.horizontal, BrevSpacing.xl)
        .padding(.top, BrevSpacing.xl)
        .padding(.bottom, BrevSpacing.md)
        .frame(maxWidth: .infinity)
    }
    #endif

    private var protocolSwitcher: some View {
        HStack {
            Picker(
                String(localized: "Mail protocol", bundle: .module),
                selection: $selectedProtocol
            ) {
                Text("IMAP / SMTP", bundle: .module).tag(ProtocolChoice.imapSMTP)
                Text("JMAP", bundle: .module).tag(ProtocolChoice.jmap)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 280)
        }
        .padding(.horizontal, BrevSpacing.xl)
        #if os(macOS)
            .padding(.bottom, BrevSpacing.md)
        #else
            .padding(.top, BrevSpacing.md)
            .padding(.bottom, BrevSpacing.xs)
        #endif
            .frame(maxWidth: .infinity)
            .background(theme.bgPrimary.color)
    }
}
