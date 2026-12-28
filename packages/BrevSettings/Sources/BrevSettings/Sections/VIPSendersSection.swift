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

/// The senders whose mail also shows in the VIP smart view.
struct VIPSendersSection: View {
    @StoredSettings private var settings: VIPSenderSettings
    @State private var newAddress = ""
    @State private var isAdding = false
    @State private var errorMessage: String?
    @FocusState private var isAddressFocused: Bool

    init(settingsStore: SettingsPersistenceStore = .standard) {
        _settings = StoredSettings(settingsStore)
    }

    var body: some View {
        SectionScaffold(title: SettingsSubpage.vipSenders.title) {
            SettingsGroupStack {
                SettingsGroup(subtitle: String(
                    localized: "Their mail shows in the VIP smart view. You can also add a sender from the message header.",
                    bundle: .module
                )) {
                    if settings.senders.isEmpty, !isAdding {
                        SettingsEmptyRow(String(localized: "No VIP senders yet.", bundle: .module))
                    }
                    SettingsList(settings.senders) { sender in
                        SettingsSenderRow(
                            title: sender.displayName.flatMap { $0.isEmpty ? nil : $0 } ?? sender.email,
                            detail: sender.displayName?.isEmpty == false ? sender.email : "",
                            removeLabel: String(localized: "Remove \(sender.email)", bundle: .module)
                        ) {
                            $settings.update { $0.remove(email: sender.email) }
                        }
                    }
                    if isAdding { addressRow }
                }
                if !isAdding {
                    SettingsButtonRow {
                        SettingsButton(
                            String(localized: "Add VIP sender", bundle: .module), systemImage: SettingsButton.addSymbol
                        ) {
                            isAdding = true
                            isAddressFocused = true
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var addressRow: some View {
        HStack(spacing: BrevSpacing.sm) {
            SettingsTextField(
                String(localized: "Email address", bundle: .module), text: $newAddress, prompt: "email@example.com"
            )
            .focused($isAddressFocused)
            .onSubmit(add)
            #if os(iOS)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            #endif
            SettingsButton(String(localized: "Add", bundle: .module), action: add)
            SettingsButton(String(localized: "Cancel", bundle: .module), style: .tertiary, action: stopAdding)
        }
        if let errorMessage {
            SettingsInfoCallout(symbolName: "exclamationmark.triangle", message: errorMessage, tone: .warning)
        }
    }

    private func add() {
        let address = newAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !address.isEmpty else {
            errorMessage = String(localized: "Email address cannot be empty.", bundle: .module)
            return
        }
        guard address.contains("@") else {
            errorMessage = String(localized: "Enter a valid email address.", bundle: .module)
            return
        }
        $settings.update { $0.add(VIPSender(email: address)) }
        stopAdding()
    }

    private func stopAdding() {
        newAddress = ""
        errorMessage = nil
        isAdding = false
    }
}
