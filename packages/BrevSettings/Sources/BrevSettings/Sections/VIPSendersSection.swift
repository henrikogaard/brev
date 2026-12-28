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
import SwiftUI

/// The senders whose mail is gathered in the VIP Smart View.
struct VIPSendersSection: View {
    @StoredSettings private var settings: VIPSenderSettings
    @State private var isAdding = false

    init(settingsStore: SettingsPersistenceStore = .standard) {
        _settings = StoredSettings(settingsStore)
    }

    static let addTitle = String(localized: "addVIPSender.action", defaultValue: "Add VIP Sender…", bundle: .module)

    var body: some View {
        SectionScaffold(title: SettingsSubpage.vipSenders.title) {
            SettingsListGroup(subtitle: String(
                localized: "Their mail is gathered in the VIP Smart View. You can also add a sender from a message.",
                bundle: .module
            )) {
                if settings.senders.isEmpty {
                    SettingsEmptyRow(String(localized: "No VIP senders yet.", bundle: .module))
                }
                SettingsList(settings.senders) { sender in
                    let name = sender.displayName ?? ""
                    SettingsItemRow(
                        title: name.isEmpty ? sender.email : name,
                        detail: name.isEmpty ? "" : sender.email,
                        deleteTitle: String(localized: "Remove", bundle: .module),
                        onDelete: { $settings.update { $0.remove(email: sender.email) } }
                    )
                }
            } actions: {
                SettingsButton(Self.addTitle, systemImage: SettingsButton.addSymbol) { isAdding = true }
            }
        }
        .settingsForm(isPresented: $isAdding) { isPushed in
            VIPSenderEditor(isPushed: isPushed) { isAdding = false } onSave: { sender in
                $settings.update { $0.add(sender) }
                isAdding = false
            }
        }
    }
}

/// The form that adds one VIP sender.
struct VIPSenderEditor: View {
    @State private var email = ""
    @State private var name = ""
    let isPushed: Bool
    let onCancel: () -> Void
    let onSave: (VIPSender) -> Void

    private var address: String { email.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var isAddress: Bool {
        let parts = address.split(separator: "@", omittingEmptySubsequences: false)
        return parts.count == 2 && parts.allSatisfy { !$0.isEmpty } && !address.contains(where: \.isWhitespace)
    }

    var body: some View {
        SettingsEditorFrame(
            title: String(localized: "Add VIP Sender", bundle: .module),
            systemImage: "star",
            width: 420,
            canSave: isAddress,
            isPushed: isPushed,
            onCancel: onCancel,
            onSave: {
                let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
                onSave(VIPSender(email: address, displayName: name.isEmpty ? nil : name))
            }
        ) {
            SettingsEditorField(String(localized: "Email address", bundle: .module)) {
                SettingsEditorTextField(
                    label: String(localized: "Email address", bundle: .module),
                    text: $email,
                    prompt: "name@example.com"
                )
                #if os(iOS)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                #endif
            }
            SettingsEditorField(String(localized: "Name (optional)", bundle: .module)) {
                SettingsEditorTextField(label: String(localized: "Name", bundle: .module), text: $name)
            }
        }
    }
}
