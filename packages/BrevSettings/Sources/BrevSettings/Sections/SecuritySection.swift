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
import Foundation
import SwiftUI

struct SecuritySection: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.settingsSearchTarget) private var searchTarget
    @State private var encryptionSettings: EncryptionSettings
    @State private var keyMaterialSettings: SecurityKeyMaterialSettings
    @State private var draftRecord = DraftRecord.defaults
    @State private var draftMaterialPayload = ""
    @State private var draftPKCS12Passphrase = ""
    @State private var pendingConfirmation: PendingConfirmation?
    @State private var typedConfirmationInput = ""
    @State private var materialOperationMessage: String?
    @State private var exportPreview: ExportPreview?
    /// Specialist surfaces stay collapsed until asked for; settings search
    /// expands the disclosure that owns its target.
    @State private var showsKeyMaterialDetails = false
    @State private var showsImportExportDetails = false

    private let settingsStore: SettingsPersistenceStore
    private let materialStore: any SecurityKeyMaterialStore

    init(
        settingsStore: SettingsPersistenceStore = .standard,
        materialStore: any SecurityKeyMaterialStore = SecurityKeychainMaterialStore()
    ) {
        self.settingsStore = settingsStore
        self.materialStore = materialStore
        _encryptionSettings = State(initialValue: settingsStore.encryptionSettings())
        _keyMaterialSettings = State(initialValue: settingsStore.securityKeyMaterialSettings())
    }

    var body: some View {
        SectionScaffold(
            title: String(localized: "Security", bundle: .module),
            subtitle: settingsText(
                mac: String(localized: "Sign and encrypt mail with S/MIME certificates stored on this Mac.", bundle: .module),
                phone: String(
                    localized: "Manage local signing and encryption defaults plus key/certificate material.",
                    bundle: .module
                )
            )
        ) {
            SettingsGroupStack {
                defaultsGroup
                keyCatalogGroup
                importExportGroup
            }
        }
        .alert(
            pendingConfirmation?.confirmation.title ?? "",
            isPresented: Binding(
                get: { pendingConfirmation != nil },
                set: { isPresented in
                    if !isPresented {
                        pendingConfirmation = nil
                        typedConfirmationInput = ""
                    }
                }
            ),
            presenting: pendingConfirmation
        ) { pending in
            if pending.confirmation.requiresTypedConfirmation {
                TextField(
                    SecurityKeyMaterialConfirmationPolicy.bulkDeletePhrase,
                    text: $typedConfirmationInput
                )
            }
            Button(pending.confirmation.confirmButtonTitle, role: .destructive) {
                applyConfirmationIfSatisfied(pending)
            }
            .disabled(!pending.confirmation.isSatisfied(by: typedConfirmationInput))
            Button(String(localized: "Cancel", bundle: .module), role: .cancel) {
                typedConfirmationInput = ""
            }
        } message: { pending in
            Text(confirmationMessage(for: pending.confirmation))
        }
        .sheet(item: $exportPreview) { preview in
            exportPreviewSheet(preview)
        }
        .onChange(of: searchTarget, initial: true) { _, target in
            expandDetails(matching: target)
        }
    }

    private var defaultsGroup: some View {
        SettingsGroup(
            title: settingsText(
                mac: String(localized: "Signing and encryption", bundle: .module),
                phone: String(localized: "Compose defaults", bundle: .module)
            ),
            subtitle: settingsText(
                mac: "",
                phone: String(localized: "Apply security defaults when trusted local material is available.", bundle: .module)
            ),
            symbolName: "lock.shield"
        ) {
            SettingsRowStack(spacing: BrevSpacing.md) {
                SettingsToggleRow(
                    symbolName: "checkmark.shield",
                    title: String(localized: "Enable S/MIME", bundle: .module),
                    subtitle: settingsText(
                        mac: String(localized: "Needs a certificate, which you can add below.", bundle: .module),
                        phone: String(
                            localized: "Allow S/MIME signing and encryption when local certificates exist.",
                            bundle: .module
                        )
                    ),
                    isOn: binding(for: \.smimeEnabled)
                )

                SettingsToggleRow(
                    symbolName: "signature",
                    title: String(localized: "Prefer signing", bundle: .module),
                    subtitle: settingsText(
                        mac: String(localized: "Sign new messages when you have a certificate for the address.", bundle: .module),
                        phone: String(
                            localized: "Preselect signed sends when trusted signing identities are available.",
                            bundle: .module
                        )
                    ),
                    isOn: binding(for: \.preferSign),
                    isEnabled: encryptionSettings.smimeEnabled
                )

                SettingsToggleRow(
                    symbolName: "lock",
                    title: String(localized: "Prefer encryption", bundle: .module),
                    subtitle: settingsText(
                        mac: String(
                            localized: "Encrypt new messages when you have a certificate for every recipient.",
                            bundle: .module
                        ),
                        phone: String(
                            localized: "Preselect encrypted sends when trusted recipient identities are available.",
                            bundle: .module
                        )
                    ),
                    isOn: binding(for: \.preferEncrypt),
                    isEnabled: encryptionSettings.smimeEnabled
                )

                SettingsInfoCallout(
                    symbolName: "person.2.badge.key",
                    message: String(
                        localized: "Trusted identities: \(keyMaterialSettings.trustedSigningRecordCount) signing, \(keyMaterialSettings.trustedEncryptionRecordCount) encryption.",
                        bundle: .module
                    ),
                    tone: .info
                )
            }
        }
    }

    /// Also the name settings search finds the group by.
    static let certificatesTitle = settingsText(
        mac: String(localized: "Certificates", bundle: .module),
        phone: String(localized: "Local key material", bundle: .module)
    )

    private var keyCatalogGroup: some View {
        SettingsGroup(
            title: Self.certificatesTitle,
            subtitle: settingsText(
                mac: "",
                phone: String(localized: "Certificates Brev can use for signing and encryption.", bundle: .module)
            ),
            symbolName: "key.viewfinder"
        ) {
            SettingsRowStack(spacing: BrevSpacing.md) {
                if keyMaterialSettings.records.isEmpty {
                    SettingsInfoCallout(
                        symbolName: "key.slash",
                        message: settingsText(
                            mac: String(localized: "No certificates yet.", bundle: .module),
                            phone: String(localized: "No local key material records yet.", bundle: .module)
                        ),
                        tone: .info
                    )
                } else {
                    ForEach(sortedRecords) { record in
                        recordSummaryRow(record)
                    }
                }

                #if os(macOS)
                SettingsDisclosureRow(
                    symbolName: "key",
                    title: String(localized: "Manage certificates", bundle: .module),
                    isExpanded: $showsKeyMaterialDetails
                )
                if showsKeyMaterialDetails {
                    keyMaterialManagement
                }
                #else
                DisclosureGroup(
                    String(localized: "Manage key material", bundle: .module),
                    isExpanded: $showsKeyMaterialDetails
                ) {
                    keyMaterialManagement
                        .padding(.top, BrevSpacing.sm)
                }
                .brevFont(.caption)
                #endif
            }
        }
    }

    private var keyMaterialManagement: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.md) {
            if !keyMaterialSettings.records.isEmpty {
                SettingsList(sortedRecords) { record in
                    recordRow(record)
                }

                BrevDivider()
            }

            draftEditor

            SettingsButtonRow {
                SettingsButton("Remove All S/MIME", style: .destructive, bundle: .module) {
                    requestBulkDelete(.removeAllSMIME)
                }
                .disabled(!keyMaterialSettings.records.contains(where: { $0.family == .smime }))

                SettingsButton(String(localized: "Remove Everything", bundle: .module), style: .destructive) {
                    requestBulkDelete(.removeAllMaterial)
                }
                .disabled(keyMaterialSettings.records.isEmpty)
            }

            if let materialOperationMessage {
                SettingsInfoCallout(
                    symbolName: "key",
                    message: materialOperationMessage,
                    tone: .info
                )
            }
        }
    }

    private var importExportGroup: some View {
        SettingsGroup(
            title: String(localized: "Import and export preferences", bundle: .module),
            subtitle: settingsText(
                mac: "",
                phone: String(localized: "Control preferred export formats and replacement behavior.", bundle: .module)
            ),
            symbolName: "square.and.arrow.up.on.square"
        ) {
            SettingsRowStack(spacing: BrevSpacing.md) {
                SettingsPickerRow(
                    symbolName: "doc.badge.gearshape",
                    title: String(localized: "S/MIME export format", bundle: .module),
                    subtitle: settingsText(
                        mac: String(localized: "The file type used when you export a certificate.", bundle: .module),
                        phone: String(localized: "Pick certificate archive format for export actions.", bundle: .module)
                    ),
                    selection: importExportBinding(for: \.smimeExportFormat)
                ) {
                    ForEach(SecuritySMIMEExportFormat.allCases, id: \.self) { format in
                        Text(smimeLabel(for: format)).tag(format)
                    }
                }

                #if os(macOS)
                SettingsDisclosureRow(
                    symbolName: "slider.horizontal.3",
                    title: String(localized: "Advanced", bundle: .module),
                    isExpanded: $showsImportExportDetails
                )
                if showsImportExportDetails {
                    importExportAdvancedRows
                }
                #else
                DisclosureGroup(
                    String(localized: "Advanced", bundle: .module),
                    isExpanded: $showsImportExportDetails
                ) {
                    importExportAdvancedRows
                        .padding(.top, BrevSpacing.sm)
                }
                .brevFont(.caption)
                #endif
            }
        }
    }

    private var importExportAdvancedRows: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.md) {
            SettingsToggleRow(
                symbolName: "lock.open",
                title: Self.privateKeysTitle,
                subtitle: settingsText(
                    mac: String(
                        localized: "An exported file can then sign as you and read your encrypted mail. Keep it safe.",
                        bundle: .module
                    ),
                    phone: String(
                        localized: "When enabled, exports may include private key material. Use only on secure devices.",
                        bundle: .module
                    )
                ),
                isOn: importExportBinding(for: \.includePrivateMaterialInExport)
            )

            SettingsToggleRow(
                symbolName: "arrow.triangle.2.circlepath",
                title: Self.replaceTitle,
                subtitle: settingsText(
                    mac: String(localized: "Otherwise a certificate you already have is skipped.", bundle: .module),
                    phone: String(
                        localized: "Allow importing over existing fingerprints instead of skipping duplicates.",
                        bundle: .module
                    )
                ),
                isOn: importExportBinding(for: \.allowReplacingExistingMaterialOnImport)
            )
        }
    }

    private var draftEditor: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            Text("Add material record", bundle: .module)
                .brevFont(.headline)
                .foregroundStyle(theme.textPrimary.color)

            HStack(spacing: BrevSpacing.sm) {
                Label {
                    Text("S/MIME", bundle: .module)
                } icon: {
                    Image(systemName: "checkmark.shield")
                }
                .brevFont(.subheadline)
                .foregroundStyle(theme.textSecondary.color)
                .frame(maxWidth: 150, alignment: .leading)

                Picker(String(localized: "Trust", bundle: .module), selection: $draftRecord.trust) {
                    ForEach(SecurityKeyMaterialTrustState.allCases, id: \.self) { trust in
                        Text(trustLabel(for: trust)).tag(trust)
                    }
                }
                .frame(maxWidth: 170)
            }

            HStack(spacing: BrevSpacing.sm) {
                TextField(String(localized: "Label", bundle: .module), text: $draftRecord.label)
                TextField(String(localized: "Email (optional)", bundle: .module), text: $draftRecord.emailAddress)
            }

            HStack(spacing: BrevSpacing.sm) {
                TextField(String(localized: "Fingerprint", bundle: .module), text: $draftRecord.fingerprint)
                TextField(String(localized: "Algorithm", bundle: .module), text: $draftRecord.algorithm)
            }

            HStack(spacing: BrevSpacing.md) {
                Toggle(String(localized: "Can sign", bundle: .module), isOn: $draftRecord.canSign)
                Toggle(String(localized: "Can encrypt", bundle: .module), isOn: $draftRecord.canEncrypt)
                Toggle(String(localized: "Private material", bundle: .module), isOn: $draftRecord.hasPrivateMaterial)
            }
            #if os(macOS)
            .toggleStyle(.checkbox)
            #else
            .toggleStyle(.switch)
            #endif

            VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                Text("Certificate payload (PEM, DER, or base64 PKCS#12)", bundle: .module)
                    .brevFont(.caption)
                    .foregroundStyle(theme.textSecondary.color)
                TextEditor(text: $draftMaterialPayload)
                    .frame(minHeight: 100)
                #if os(macOS)
                    .settingsEditorSurface()
                #else
                    .padding(BrevSpacing.xs)
                    .background(theme.bgSecondary.color)
                    .clipShape(RoundedRectangle(cornerRadius: BrevRadius.sm))
                #endif
            }

            if draftRecord.hasPrivateMaterial {
                SecureField(
                    String(localized: "PKCS#12 passphrase (optional)", bundle: .module),
                    text: $draftPKCS12Passphrase
                )
            }

            SettingsButton(
                String(localized: "Add Record", bundle: .module),
                systemImage: SettingsButton.addSymbol,
                style: .secondary
            ) {
                addDraftRecord()
            }
            .disabled(!draftRecord.isValid)
        }
    }

    private func recordRow(_ record: SecurityKeyMaterialSettings.Record) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xs) {
            HStack(spacing: BrevSpacing.sm) {
                Text(record.label)
                    .settingsListTitle()
                    .foregroundStyle(theme.textPrimary.color)
                Text("S/MIME", bundle: .module)
                    .brevFont(.caption)
                    .foregroundStyle(theme.textSecondary.color)
                Text(trustLabel(for: record.trust))
                    .brevFont(.caption)
                    .foregroundStyle(theme.textSecondary.color)

                Spacer(minLength: BrevSpacing.sm)

                SettingsButton(String(localized: "Export", bundle: .module), style: .secondary) {
                    exportMaterial(record: record)
                }

                SettingsDeleteButton(
                    title: String(localized: "Remove", bundle: .module),
                    label: String(localized: "Remove \(record.label)", bundle: .module)
                ) {
                    requestRemoveRecord(record)
                }
            }

            Text(record.fingerprint)
                .brevFont(.caption)
                .foregroundStyle(theme.textSecondary.color)
                .textSelection(.enabled)

            if let emailAddress = record.emailAddress, !emailAddress.isEmpty {
                Text(emailAddress)
                    .brevFont(.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
        }
        #if os(iOS)
        .padding(BrevSpacing.sm)
        #endif
    }

    /// Compact identity row: what is trusted stays visible while the
    /// fingerprint and per-record actions live in the detail disclosure.
    private func recordSummaryRow(_ record: SecurityKeyMaterialSettings.Record) -> some View {
        HStack(alignment: .top, spacing: BrevSpacing.sm) {
            #if os(macOS)
            SettingsSymbol(symbolName: "key")
            #else
            Image(systemName: "key")
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(theme.textSecondary.color)
                .frame(width: 18)
            #endif

            VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                Text(record.label)
                    .settingsListTitle()
                    .foregroundStyle(theme.textPrimary.color)
                Text(summaryDetail(for: record))
                    .settingsListDetail()
                    .foregroundStyle(theme.textSecondary.color)
            }

            Spacer(minLength: BrevSpacing.sm)

            Text(trustLabel(for: record.trust))
                .brevFont(.caption)
                .foregroundStyle(record.trust == .trusted ? theme.success.color : theme.textTertiary.color)
        }
    }

    private func summaryDetail(for record: SecurityKeyMaterialSettings.Record) -> String {
        var parts = [String(localized: "S/MIME", bundle: .module)]
        if record.canSign {
            parts.append(String(localized: "Can sign", bundle: .module))
        }
        if record.canEncrypt {
            parts.append(String(localized: "Can encrypt", bundle: .module))
        }
        if let emailAddress = record.emailAddress, !emailAddress.isEmpty {
            parts.append(emailAddress)
        }
        return parts.joined(separator: " · ")
    }

    /// Expands the disclosure that owns a settings-search target so search
    /// still reaches rows behind progressive disclosure.
    private func expandDetails(matching target: String?) {
        guard let target else { return }
        if Self.importExportDetailTitles.contains(target) {
            showsImportExportDetails = true
        }
    }

    private static let importExportDetailTitles = [privateKeysTitle, replaceTitle]

    /// Also the names settings search finds the two switches by.
    static let privateKeysTitle = settingsText(
        mac: String(localized: "Include private keys in exports", bundle: .module),
        phone: String(localized: "Allow private material in exports", bundle: .module)
    )
    static let replaceTitle = settingsText(
        mac: String(localized: "Replace certificates on import", bundle: .module),
        phone: String(localized: "Replace existing records on import", bundle: .module)
    )

    private var sortedRecords: [SecurityKeyMaterialSettings.Record] {
        keyMaterialSettings.records.sorted {
            if $0.importedAt != $1.importedAt {
                return $0.importedAt > $1.importedAt
            }
            return $0.id < $1.id
        }
    }

    private func binding(
        for keyPath: WritableKeyPath<EncryptionSettings, Bool>
    ) -> Binding<Bool> {
        Binding(
            get: { encryptionSettings[keyPath: keyPath] },
            set: { newValue in
                encryptionSettings[keyPath: keyPath] = newValue
                settingsStore.save(encryptionSettings)
            }
        )
    }

    private func importExportBinding<Value>(
        for keyPath: WritableKeyPath<SecurityKeyMaterialSettings.ImportExportPreferences, Value>
    ) -> Binding<Value> {
        Binding(
            get: { keyMaterialSettings.importExport[keyPath: keyPath] },
            set: { newValue in
                keyMaterialSettings.importExport[keyPath: keyPath] = newValue
                settingsStore.save(keyMaterialSettings)
            }
        )
    }

    private func addDraftRecord() {
        guard draftRecord.isValid else { return }
        let record = draftRecord.asRecord()
        let payload = draftMaterialPayload.trimmingCharacters(in: .whitespacesAndNewlines)
        let passphrase = draftPKCS12Passphrase

        let decodedMaterial: Data?
        if payload.isEmpty {
            decodedMaterial = nil
        } else {
            do {
                let materialData = try SecurityKeyMaterialPayloadDecoder.materialData(
                    from: payload,
                    family: record.family
                )
                if record.hasPrivateMaterial {
                    try SecurityKeyMaterialPayloadDecoder.validatePKCS12SigningIdentity(
                        materialData,
                        passphrase: passphrase
                    )
                }
                decodedMaterial = materialData
            } catch {
                materialOperationMessage = error.localizedDescription
                return
            }
        }

        keyMaterialSettings.upsert(record)
        settingsStore.save(keyMaterialSettings)
        draftRecord = .defaults
        draftMaterialPayload = ""
        draftPKCS12Passphrase = ""
        materialOperationMessage = nil
        guard let decodedMaterial else { return }
        Task {
            do {
                try await materialStore.setMaterial(decodedMaterial, for: record.id)
                if !passphrase.isEmpty {
                    try await materialStore.setPassphrase(passphrase, for: record.id)
                } else {
                    try? await materialStore.deletePassphrase(for: record.id)
                }
                await MainActor.run {
                    materialOperationMessage = String(
                        localized: "Stored local key material in Keychain for \(record.label).",
                        bundle: .module
                    )
                }
            } catch {
                await MainActor.run {
                    materialOperationMessage = String(
                        localized: "Saved record metadata, but key material storage failed.",
                        bundle: .module
                    )
                }
            }
        }
    }

    private func requestRemoveRecord(_ record: SecurityKeyMaterialSettings.Record) {
        let confirmation = SecurityKeyMaterialConfirmationPolicy.confirmation(
            for: .removeSelectedItem,
            subjectLabel: record.label
        )
        pendingConfirmation = PendingConfirmation(
            action: .removeSelectedItem,
            recordID: record.id,
            confirmation: confirmation
        )
        typedConfirmationInput = ""
    }

    private func requestBulkDelete(_ action: SecurityKeyMaterialDestructiveAction) {
        let confirmation = SecurityKeyMaterialConfirmationPolicy.confirmation(for: action)
        pendingConfirmation = PendingConfirmation(
            action: action,
            recordID: nil,
            confirmation: confirmation
        )
        typedConfirmationInput = ""
    }

    private func applyConfirmationIfSatisfied(_ pending: PendingConfirmation) {
        let entered = typedConfirmationInput
        typedConfirmationInput = ""
        guard let removedIDs = SecurityKeyMaterialConfirmationPolicy.apply(
            action: pending.action,
            recordID: pending.recordID,
            confirmationInput: entered,
            to: &keyMaterialSettings
        ) else {
            return
        }

        Task {
            for id in removedIDs {
                try? await materialStore.deleteMaterial(for: id)
                try? await materialStore.deletePassphrase(for: id)
            }
        }

        settingsStore.save(keyMaterialSettings)
    }

    private func confirmationMessage(for confirmation: SecurityKeyMaterialConfirmation) -> String {
        confirmation.message
    }

    private func exportMaterial(record: SecurityKeyMaterialSettings.Record) {
        let exportPreferences = keyMaterialSettings.importExport
        Task {
            do {
                guard let data = try await materialStore.material(for: record.id) else {
                    await MainActor.run {
                        materialOperationMessage = String(
                            localized: "No local payload stored for \(record.label).",
                            bundle: .module
                        )
                    }
                    return
                }
                let resolved = try SecurityKeyMaterialPayloadDecoder.resolvedExportPayload(
                    from: data,
                    record: record,
                    preferences: exportPreferences
                )
                await MainActor.run {
                    exportPreview = ExportPreview(
                        title: record.label,
                        payload: resolved.payload,
                        formatNote: resolved.formatFallbackNote
                    )
                }
            } catch let exportError as SecurityKeyMaterialExportError {
                await MainActor.run {
                    materialOperationMessage = exportError.localizedDescription
                }
            } catch {
                await MainActor.run {
                    materialOperationMessage = String(
                        localized: "Couldn't export key material for \(record.label).",
                        bundle: .module
                    )
                }
            }
        }
    }

    private func exportPreviewSheet(_ preview: ExportPreview) -> some View {
        SecurityMaterialExportPreviewSheet(preview: preview) {
            exportPreview = nil
        }
    }

    private func trustLabel(for trust: SecurityKeyMaterialTrustState) -> String {
        switch trust {
        case .trusted: return String(localized: "Trusted", bundle: .module)
        case .untrusted: return String(localized: "Untrusted", bundle: .module)
        case .revoked: return String(localized: "Revoked", bundle: .module)
        case .expired: return String(localized: "Expired", bundle: .module)
        }
    }

    private func smimeLabel(for format: SecuritySMIMEExportFormat) -> String {
        switch format {
        case .pem: return String(localized: "PEM", bundle: .module)
        case .der: return String(localized: "DER", bundle: .module)
        case .pkcs12: return String(localized: "PKCS#12", bundle: .module)
        }
    }
}

struct SecurityMaterialExportPreviewSheet: View {
    @Environment(\.brevTheme) private var theme
    let preview: ExportPreview
    let onDismiss: () -> Void

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: BrevSpacing.md) {
                Text(preview.title)
                    .brevFont(.headline)
                    .foregroundStyle(theme.textPrimary.color)
                if let formatNote = preview.formatNote {
                    Text(formatNote)
                        .brevFont(.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
                TextEditor(text: .constant(preview.payload))
                    .frame(minHeight: 220)
                #if os(macOS)
                    .settingsEditorSurface()
                #else
                    .padding(BrevSpacing.xs)
                    .background(theme.bgSecondary.color)
                    .clipShape(RoundedRectangle(cornerRadius: BrevRadius.sm))
                #endif
            }
            .padding(BrevSpacing.lg)
            .navigationTitle(String(localized: "Export Material", bundle: .module))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    SettingsButton(String(localized: "Done", bundle: .module), style: .primary) {
                        onDismiss()
                    }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 520, minHeight: 360)
        #endif
    }
}

struct ExportPreview: Identifiable {
    let title: String
    let payload: String
    let formatNote: String?

    var id: String { title + ":\(payload.count)" }
}

private struct PendingConfirmation: Identifiable {
    let action: SecurityKeyMaterialDestructiveAction
    let recordID: String?
    let confirmation: SecurityKeyMaterialConfirmation

    var id: String {
        "\(action.rawValue):\(recordID ?? "all")"
    }
}

private struct DraftRecord {
    var label: String
    var emailAddress: String
    var fingerprint: String
    var algorithm: String
    var canSign: Bool
    var canEncrypt: Bool
    var hasPrivateMaterial: Bool
    var trust: SecurityKeyMaterialTrustState

    static let defaults = DraftRecord(
        label: "",
        emailAddress: "",
        fingerprint: "",
        algorithm: "RSA",
        canSign: true,
        canEncrypt: true,
        hasPrivateMaterial: false,
        trust: .trusted
    )

    var isValid: Bool {
        !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !fingerprint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !algorithm.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func asRecord() -> SecurityKeyMaterialSettings.Record {
        SecurityKeyMaterialSettings.Record(
            id: UUID().uuidString,
            family: .smime,
            label: label.trimmingCharacters(in: .whitespacesAndNewlines),
            emailAddress: normalizedEmailAddress,
            fingerprint: fingerprint.trimmingCharacters(in: .whitespacesAndNewlines),
            algorithm: algorithm.trimmingCharacters(in: .whitespacesAndNewlines),
            canSign: canSign,
            canEncrypt: canEncrypt,
            hasPrivateMaterial: hasPrivateMaterial,
            trust: trust,
            importedAt: Date()
        )
    }

    private var normalizedEmailAddress: String? {
        let trimmed = emailAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
