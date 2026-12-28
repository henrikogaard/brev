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

/// The signatures a person has written and which one each account uses.
struct SignatureSection: View {
    @State private var settings: SignatureSettings
    @State private var editing: SignatureDraft?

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

    static let defaultsTitle = String(localized: "Default per account", bundle: .module)
    static let newTitle = String(localized: "newSignature.action", defaultValue: "New Signature…", bundle: .module)

    var body: some View {
        SectionScaffold(
            title: String(localized: "Signature", bundle: .module),
            subtitle: String(localized: "Added below the text of messages you write.", bundle: .module)
        ) {
            SettingsGroupStack {
                SettingsGroup(title: "", subtitle: "", symbolName: "signature") {
                    SettingsRowStack(spacing: BrevSpacing.md) {
                        if !settings.signatures.isEmpty { signatureList }
                        SettingsButtonRow {
                            SettingsButton(Self.newTitle, systemImage: SettingsButton.addSymbol) {
                                editing = SignatureDraft()
                            }
                        }
                    }
                }
                if !choices.isEmpty, !accounts.isEmpty { defaultsGroup }
            }
        }
        .sheet(item: $editing) { draft in
            SignatureEditor(draft: draft) { editing = nil } onSave: { save($0) }
        }
    }

    private var signatureList: some View {
        SettingsList(settings.signatures, onMove: { source, destination in
            change { $0.signatures.move(fromOffsets: source, toOffset: destination) }
        }) { signature in
            SettingsItemRow(
                title: signature.shownName,
                detail: signature.isEnabled
                    ? signature.firstLines
                    : String(localized: "Not shown when you write.", bundle: .module),
                onEdit: { editing = SignatureDraft(signature) },
                deleteQuestion: String(localized: "Delete the signature “\(signature.shownName)”?", bundle: .module),
                onDelete: { change { $0.removeSignature(id: signature.id) } },
                leading: { EmptyView() },
                trailing: { EmptyView() },
                menuItems: {
                    Button(
                        signature.isEnabled
                            ? String(localized: "Hide When Writing", bundle: .module)
                            : String(localized: "Show When Writing", bundle: .module),
                        systemImage: signature.isEnabled ? "eye.slash" : "eye"
                    ) {
                        change {
                            $0.updateSignature(
                                id: signature.id, name: signature.name, body: signature.body, isEnabled: !signature.isEnabled
                            )
                        }
                    }
                }
            )
        }
    }

    private var defaultsGroup: some View {
        SettingsGroup(title: Self.defaultsTitle, subtitle: "", symbolName: "person.crop.circle.badge.checkmark") {
            SettingsRowStack(spacing: BrevSpacing.md) {
                ForEach(accounts) { account in
                    SettingsPickerRow(
                        symbolName: "envelope",
                        title: account.displayName,
                        subtitle: account.emailAddress,
                        selection: Binding(
                            get: { settings.defaultSignatureID(forAccountID: account.id) },
                            set: { id in change { $0.setDefaultSignature(signatureID: id, forAccountID: account.id) } }
                        ),
                        account: account
                    ) {
                        Text("No signature", bundle: .module).tag(String?.none)
                        ForEach(choices) { signature in
                            Text(verbatim: signature.shownName).tag(Optional(signature.id))
                        }
                    }
                }
            }
        }
    }

    private var choices: [SignatureSettings.Signature] {
        settings.signatures.filter(\.isEnabled)
    }

    private func save(_ draft: SignatureDraft) {
        change { settings in
            if let id = draft.signatureID {
                let wasEnabled = settings.signatures.first { $0.id == id }?.isEnabled ?? true
                settings.updateSignature(id: id, name: draft.name, body: draft.body, isEnabled: wasEnabled)
            } else {
                _ = settings.addSignature(name: draft.name, body: draft.body, isEnabled: true)
            }
        }
        editing = nil
    }

    private func change(_ update: (inout SignatureSettings) -> Void) {
        update(&settings)
        settingsStore.save(settings)
    }
}

private extension SignatureSettings.Signature {
    /// The signature's name, or its first line when it has none.
    var shownName: String {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? lines.first ?? String(localized: "Signature", bundle: .module) : name
    }

    var firstLines: String { lines.joined(separator: " · ") }

    private var lines: [String] {
        body.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }
}

/// A signature while it is being written.
struct SignatureDraft: Identifiable, Equatable {
    let id = UUID()
    /// The stored signature, or nothing for a new one.
    var signatureID: String?
    var name = ""
    var body = ""

    init() {}

    init(_ signature: SignatureSettings.Signature) {
        signatureID = signature.id
        name = signature.name
        body = signature.body
    }

    var canSave: Bool { !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

/// The dialog or sheet that writes one signature.
struct SignatureEditor: View {
    @State private var draft: SignatureDraft
    private let onCancel: () -> Void
    private let onSave: (SignatureDraft) -> Void

    init(draft: SignatureDraft, onCancel: @escaping () -> Void, onSave: @escaping (SignatureDraft) -> Void) {
        _draft = State(initialValue: draft)
        self.onCancel = onCancel
        self.onSave = onSave
    }

    var body: some View {
        SettingsEditorFrame(
            title: draft.signatureID == nil
                ? String(localized: "New signature", bundle: .module)
                : String(localized: "Edit signature", bundle: .module),
            systemImage: "signature",
            canSave: draft.canSave,
            onCancel: onCancel,
            onSave: { onSave(draft) }
        ) {
            SettingsEditorField(String(localized: "Name (optional)", bundle: .module)) {
                SettingsEditorTextField(
                    label: String(localized: "Signature name", bundle: .module),
                    text: $draft.name,
                    prompt: String(localized: "Work, for example", bundle: .module)
                )
            }
            SettingsEditorField(String(localized: "Text", bundle: .module)) {
                SettingsEditorTextArea(label: String(localized: "Signature text", bundle: .module), text: $draft.body)
            }
        }
    }
}
