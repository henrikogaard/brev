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
            title: SettingsSubpage.signatures.title,
            subtitle: String(localized: "Added below the text of messages you write.", bundle: .module)
        ) {
            SettingsGroupStack {
                SettingsListGroup {
                    if settings.signatures.isEmpty {
                        SettingsEmptyRow(String(localized: "No signatures yet.", bundle: .module))
                    } else {
                        signatureList
                    }
                } actions: {
                    SettingsButton(Self.newTitle, systemImage: SettingsButton.addSymbol) { editing = SignatureDraft() }
                }
                if !choices.isEmpty, !accounts.isEmpty { defaultsGroup }
            }
        }
        .settingsForm(item: $editing) { draft, isPushed in
            SignatureEditor(draft: draft, isPushed: isPushed) { editing = nil } onSave: { save($0) }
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
        SettingsGroup(title: Self.defaultsTitle) {
            ForEach(accounts) { account in
                SettingsPickerRow(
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

    private var choices: [SignatureSettings.Signature] {
        settings.signatures.filter(\.isEnabled)
    }

    private func save(_ draft: SignatureDraft) {
        change { $0.save(draft) }
        editing = nil
    }

    private func change(_ update: (inout SignatureSettings) -> Void) {
        update(&settings)
        settingsStore.save(settings)
    }
}

extension SignatureSettings {
    /// Stores what the editor holds. A signature without text is always off, so
    /// its first text turns it on.
    mutating func save(_ draft: SignatureDraft) {
        guard let old = signatures.first(where: { $0.id == draft.signatureID }) else {
            _ = addSignature(name: draft.name, body: draft.body, isEnabled: true)
            return
        }
        let wasEmpty = old.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        updateSignature(id: old.id, name: draft.name, body: draft.body, isEnabled: old.isEnabled || wasEmpty)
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
struct SignatureDraft: Identifiable, Hashable {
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
    private let isPushed: Bool
    private let onCancel: () -> Void
    private let onSave: (SignatureDraft) -> Void

    init(
        draft: SignatureDraft,
        isPushed: Bool = false,
        onCancel: @escaping () -> Void,
        onSave: @escaping (SignatureDraft) -> Void
    ) {
        _draft = State(initialValue: draft)
        self.isPushed = isPushed
        self.onCancel = onCancel
        self.onSave = onSave
    }

    var body: some View {
        SettingsEditorFrame(
            title: draft.signatureID == nil
                ? String(localized: "New Signature", bundle: .module)
                : String(localized: "Edit Signature", bundle: .module),
            systemImage: "signature",
            canSave: draft.canSave,
            isPushed: isPushed,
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
