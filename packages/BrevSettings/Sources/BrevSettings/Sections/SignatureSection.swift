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
import BrevThemes
import SwiftUI

struct SignatureSection: View {
    @Environment(\.brevTheme) private var theme
    @State private var settings: SignatureSettings

    private let settingsStore: SettingsPersistenceStore
    private let accounts: [BrevAccount]

    init(
        settingsStore: SettingsPersistenceStore = .standard,
        accounts: [BrevAccount] = []
    ) {
        self.settingsStore = settingsStore
        self.accounts = accounts
        _settings = State(initialValue: settingsStore.signatureSettings())
    }

    var body: some View {
        SectionScaffold(
            title: String(localized: "Signature", bundle: .module),
            subtitle: settingsText(
                mac: String(
                    localized: "A signature is added below the text of messages you write. Each account can use its own.",
                    bundle: .module
                ),
                phone: String(
                    localized: "Save multiple signatures and choose which one each account uses by default.",
                    bundle: .module
                )
            )
        ) {
            SettingsGroupStack {
                libraryGroup
                accountDefaultsGroup
            }
        }
    }

    private var libraryGroup: some View {
        SettingsGroup(
            title: String(localized: "Signature library", bundle: .module),
            subtitle: "",
            symbolName: "signature"
        ) {
            SettingsRowStack(spacing: BrevSpacing.md) {
                #if os(macOS)
                if settings.signatures.isEmpty {
                    Text("No signatures yet. Add one with your name, title or phone number.", bundle: .module)
                        .brevFont(.body)
                        .foregroundStyle(theme.textSecondary.color)
                } else {
                    signatureList
                }
                #else
                signatureList
                #endif

                SettingsButton(String(localized: "Add Signature", bundle: .module), systemImage: "plus") {
                    addSignature()
                }
            }
        }
    }

    private var signatureList: some View {
        SettingsList(settings.signatures) { signature in
            signatureCard(signature)
        }
    }

    @ViewBuilder
    private func signatureCard(_ signature: SignatureSettings.Signature) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.md) {
            Group {
                #if os(iOS)
                VStack(alignment: .leading, spacing: BrevSpacing.sm) {
                    signatureNameField(signature)
                    HStack(spacing: BrevSpacing.sm) {
                        signatureEnabledToggle(signature)
                        Spacer(minLength: 0)
                        Menu {
                            Button(String(localized: "Move Signature Up", bundle: .module)) {
                                moveSignature(signature.id, direction: .up)
                            }
                            .disabled(!settings.canMoveSignature(id: signature.id, direction: .up))
                            Button(String(localized: "Move Signature Down", bundle: .module)) {
                                moveSignature(signature.id, direction: .down)
                            }
                            .disabled(!settings.canMoveSignature(id: signature.id, direction: .down))
                            Button(String(localized: "Delete Signature", bundle: .module), role: .destructive) {
                                removeSignature(signature.id)
                            }
                        } label: {
                            Image(systemName: "ellipsis")
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .foregroundStyle(theme.textPrimary.color)
                        .accessibilityLabel(String(localized: "Signature actions", bundle: .module))
                    }
                }
                #else
                HStack(alignment: .center, spacing: BrevSpacing.md) {
                    signatureNameField(signature)
                    signatureEnabledToggle(signature)
                    SettingsIconButton(
                        systemName: "chevron.up",
                        label: String(localized: "Move Signature Up", bundle: .module)
                    ) {
                        moveSignature(signature.id, direction: .up)
                    }
                    .disabled(!settings.canMoveSignature(id: signature.id, direction: .up))

                    SettingsIconButton(
                        systemName: "chevron.down",
                        label: String(localized: "Move Signature Down", bundle: .module)
                    ) {
                        moveSignature(signature.id, direction: .down)
                    }
                    .disabled(!settings.canMoveSignature(id: signature.id, direction: .down))

                    SettingsDeleteButton(
                        label: String(localized: "Delete Signature", bundle: .module),
                        confirmationTitle: String(localized: "Delete \"\(signature.name)\"?", bundle: .module)
                    ) {
                        removeSignature(signature.id)
                    }
                }
                #endif
            }

            TextEditor(text: bodyBinding(for: signature.id))
                .brevFont(.body)
                .foregroundStyle(theme.textPrimary.color)
            #if os(macOS)
                .frame(minHeight: 96)
                .settingsEditorSurface()
                .accessibilityLabel(String(localized: "Signature text", bundle: .module))
            #else
                .scrollContentBackground(.hidden)
                .padding(BrevSpacing.sm)
                .frame(minHeight: 120)
            #endif

            #if os(macOS)
            Text(note(for: signature))
                .brevFont(.callout)
                .foregroundStyle(theme.textSecondary.color)
                .fixedSize(horizontal: false, vertical: true)
            #else
            if !signature.isEnabled {
                SettingsInfoCallout(
                    symbolName: "eye.slash",
                    message: String(
                        localized: "Disabled signatures stay saved here but do not appear in the composer.",
                        bundle: .module
                    ),
                    tone: .warning
                )
            }
            #endif
        }
        #if os(iOS)
        .padding(BrevSpacing.md)
        #endif
    }

    #if os(macOS)
    /// Says where the signature is used, or why it is not.
    private func note(for signature: SignatureSettings.Signature) -> String {
        if signature.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return String(localized: "Write the text to use this signature.", bundle: .module)
        }
        guard signature.isEnabled else {
            return String(
                localized: "Disabled signatures stay saved here but do not appear in the composer.",
                bundle: .module
            )
        }
        let users = accounts.filter { settings.defaultSignatureID(forAccountID: $0.id) == signature.id }
        return users.isEmpty
            ? String(localized: "Available in the composer. No account uses it by default.", bundle: .module)
            : String(
                localized: "Added to new messages from \(users.map(\.emailAddress).formatted(.list(type: .and))).",
                bundle: .module
            )
    }
    #endif

    private func signatureNameField(_ signature: SignatureSettings.Signature) -> some View {
        TextField(
            String(localized: "Signature name", bundle: .module),
            text: nameBinding(for: signature.id),
            prompt: Text("Signature name", bundle: .module)
        )
        .textFieldStyle(.roundedBorder)
        .brevFont(.body)
        .foregroundStyle(theme.textPrimary.color)
    }

    private func signatureEnabledToggle(_ signature: SignatureSettings.Signature) -> some View {
        Toggle(String(localized: "Enabled", bundle: .module), isOn: enabledBinding(for: signature.id))
            .settingsSwitchStyle()
    }

    private var accountDefaultsGroup: some View {
        SettingsGroup(
            title: String(localized: "Default per account", bundle: .module),
            subtitle: "",
            symbolName: "person.crop.circle.badge.checkmark"
        ) {
            SettingsRowStack(spacing: BrevSpacing.md) {
                if accounts.isEmpty {
                    SettingsInfoCallout(
                        symbolName: "person.crop.circle.badge.questionmark",
                        message: String(localized: "Connect an account to pick per-account default signatures.", bundle: .module),
                        tone: .info
                    )
                } else {
                    ForEach(accounts) { account in
                        SettingsPickerRow(
                            symbolName: "envelope",
                            title: account.displayName,
                            subtitle: account.emailAddress,
                            selection: defaultSignatureBinding(for: account.id),
                            account: account
                        ) {
                            Text("No signature", bundle: .module).tag(String?.none)
                            ForEach(enabledSignatures) { signature in
                                Text(signature.name.isEmpty ? String(localized: "Signature", bundle: .module) : signature.name)
                                    .tag(Optional(signature.id))
                            }
                        }
                    }
                }
            }
        }
    }

    private var enabledSignatures: [SignatureSettings.Signature] {
        settings.signatures.filter(\.isEnabled)
    }

    private func addSignature() {
        _ = settings.addSignature(
            name: String(localized: "Signature \(settings.signatures.count + 1)", bundle: .module),
            body: "",
            isEnabled: false
        )
        settingsStore.save(settings)
    }

    private func removeSignature(_ id: String) {
        settings.removeSignature(id: id)
        settingsStore.save(settings)
    }

    private func moveSignature(
        _ id: String,
        direction: SignatureSettings.MoveDirection
    ) {
        settings.moveSignature(id: id, direction: direction)
        settingsStore.save(settings)
    }

    private func nameBinding(for signatureID: String) -> Binding<String> {
        Binding(
            get: {
                settings.signatures.first { $0.id == signatureID }?.name ?? ""
            },
            set: { newValue in
                updateSignature(signatureID: signatureID) { signature in
                    signature.name = newValue
                }
            }
        )
    }

    private func bodyBinding(for signatureID: String) -> Binding<String> {
        Binding(
            get: {
                settings.signatures.first { $0.id == signatureID }?.body ?? ""
            },
            set: { newValue in
                updateSignature(signatureID: signatureID) { signature in
                    #if os(macOS)
                    // The first text switches a new signature on.
                    if signature.body.isEmpty { signature.isEnabled = true }
                    #endif
                    signature.body = newValue
                    signature.isEnabled = signature.isEnabled
                        && !newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                }
            }
        )
    }

    private func enabledBinding(for signatureID: String) -> Binding<Bool> {
        Binding(
            get: {
                settings.signatures.first { $0.id == signatureID }?.isEnabled ?? false
            },
            set: { newValue in
                updateSignature(signatureID: signatureID) { signature in
                    let hasBody = !signature.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    signature.isEnabled = newValue && hasBody
                }
            }
        )
    }

    private func defaultSignatureBinding(for accountID: String) -> Binding<String?> {
        Binding(
            get: { settings.defaultSignatureID(forAccountID: accountID) },
            set: { newValue in
                settings.setDefaultSignature(signatureID: newValue, forAccountID: accountID)
                settingsStore.save(settings)
            }
        )
    }

    private func updateSignature(
        signatureID: String,
        transform: (inout SignatureSettings.Signature) -> Void
    ) {
        guard let index = settings.signatures.firstIndex(where: { $0.id == signatureID }) else {
            return
        }
        var signature = settings.signatures[index]
        transform(&signature)
        settings.updateSignature(
            id: signature.id,
            name: signature.name,
            body: signature.body,
            isEnabled: signature.isEnabled
        )
        settingsStore.save(settings)
    }
}
