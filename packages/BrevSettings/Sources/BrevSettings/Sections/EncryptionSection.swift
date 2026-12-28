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
import UniformTypeIdentifiers

/// Signing and encrypting outgoing mail with S/MIME certificates.
struct EncryptionSection: View {
    typealias Record = CertificatesModel.Record

    @State private var settings: EncryptionSettings
    @State private var certificates: CertificatesModel
    @State private var isChoosingFile = false
    @State private var isAdding = false
    @State private var isShowingDetails = false
    @State private var shown: Record?

    private let settingsStore: SettingsPersistenceStore

    init(
        settingsStore: SettingsPersistenceStore = .standard,
        materialStore: any SecurityKeyMaterialStore = SecurityKeychainMaterialStore()
    ) {
        self.settingsStore = settingsStore
        _settings = State(initialValue: settingsStore.encryptionSettings())
        _certificates = State(initialValue: CertificatesModel(settingsStore: settingsStore, materialStore: materialStore))
    }

    static let title = String(localized: "Encryption", bundle: .module)
    static let switchTitle = String(localized: "Use S/MIME", bundle: .module)
    static let signTitle = String(localized: "Sign new messages", bundle: .module)
    static let encryptTitle = String(localized: "Encrypt new messages", bundle: .module)
    static let certificatesTitle = String(localized: "Certificates", bundle: .module)

    var body: some View {
        SectionScaffold(
            title: Self.title,
            subtitle: String(
                localized: "Sign and encrypt what you send with S/MIME certificates. Works with IMAP and Gmail accounts.",
                bundle: .module
            )
        ) {
            SettingsGroupStack {
                switchGroup
                // Certificates can be removed after S/MIME is turned off.
                if settings.smimeEnabled || !certificates.records.isEmpty { certificatesGroup }
            }
        }
        .task { await certificates.load() }
        .onChange(of: certificates.candidate?.id) { _, id in isAdding = id != nil }
        .sheet(isPresented: $isAdding, onDismiss: certificates.cancel) {
            CertificateAddSheet(model: certificates)
        }
        #if os(macOS)
        .sheet(item: $shown) { record in
            CertificateDetails(model: certificates, record: record) { shown = nil }
        }
        #else
        .navigationDestination(isPresented: $isShowingDetails) {
                if let shown { CertificateDetails(model: certificates, record: shown) }
            }
        #endif
    }

    // MARK: Switches

    private var switchGroup: some View {
        SettingsGroup(
            title: "",
            subtitle: settingsText(
                mac: "",
                phone: String(
                    localized: "Signing needs your own certificate for the address you send from. Encrypting needs that and one for every recipient. Brev doesn’t send a message it can’t protect.",
                    bundle: .module
                )
            ),
            symbolName: "lock.shield"
        ) {
            SettingsRowStack {
                SettingsToggleRow(
                    symbolName: "lock.shield",
                    title: Self.switchTitle,
                    subtitle: String(localized: "Adds Sign and Encrypt to the message window.", bundle: .module),
                    isOn: binding(\.smimeEnabled)
                )
                if settings.smimeEnabled {
                    SettingsToggleRow(
                        symbolName: "signature",
                        title: Self.signTitle,
                        subtitle: String(
                            localized: "Needs your own certificate for the address you send from.", bundle: .module
                        ),
                        isOn: binding(\.preferSign),
                        isEnabled: certificates.canSign || settings.preferSign
                    )
                    SettingsToggleRow(
                        symbolName: "lock",
                        title: Self.encryptTitle,
                        subtitle: String(
                            localized: "Needs your own certificate and one for every recipient.", bundle: .module
                        ),
                        isOn: binding(\.preferEncrypt),
                        isEnabled: certificates.canEncrypt || settings.preferEncrypt
                    )
                }
            }
        }
    }

    private func binding(_ keyPath: WritableKeyPath<EncryptionSettings, Bool>) -> Binding<Bool> {
        Binding(
            get: { settings[keyPath: keyPath] },
            set: { value in
                settings[keyPath: keyPath] = value
                settingsStore.save(settings)
            }
        )
    }

    // MARK: Certificates

    private var certificatesGroup: some View {
        SettingsGroup(title: Self.certificatesTitle, subtitle: "", symbolName: "person.text.rectangle") {
            SettingsRowStack {
                if certificates.records.isEmpty {
                    SettingsEmptyNote(String(
                        localized: "Add your own certificate to sign mail, and other people’s to encrypt mail to them.",
                        bundle: .module
                    ))
                } else {
                    SettingsList(certificates.records) { row($0) }
                }
                if let problem = certificates.problem {
                    BrevInlineStatus(message: problem, tone: .danger, lineLimit: nil).settingsStatusPlacement()
                }
                SettingsButton(
                    String(localized: "addCertificate.action", defaultValue: "Add Certificate…", bundle: .module),
                    systemImage: SettingsButton.addSymbol
                ) { isChoosingFile = true }
                    .fileImporter(isPresented: $isChoosingFile, allowedContentTypes: CertificatesModel.fileTypes) { picked in
                        Task { await certificates.open(picked) }
                    }
            }
        }
    }

    private func row(_ record: Record) -> some View {
        SettingsItemRow(
            title: record.label,
            detail: CertificateText.detail(of: record, status: certificates.status(of: record)),
            needsAttention: certificates.status(of: record) != .ready,
            editTitle: String(localized: "Show Details", bundle: .module),
            editSymbol: "info.circle",
            onEdit: {
                shown = record
                isShowingDetails = true
            },
            deleteTitle: String(localized: "Remove", bundle: .module),
            deleteQuestion: CertificateText.removeQuestion(for: record),
            onDelete: { Task { await certificates.remove(record) } },
            leading: { SettingsSymbol(symbolName: CertificateText.symbol(for: record)) },
            trailing: { EmptyView() },
            menuItems: { EmptyView() }
        )
    }
}

/// How a certificate is described in the list, its details and the add dialog.
enum CertificateText {
    typealias Record = CertificatesModel.Record

    /// The symbol of the switch the certificate serves.
    static func symbol(for record: Record) -> String {
        record.hasPrivateMaterial ? "signature" : "lock"
    }

    /// What the certificate is for, and until when.
    static func detail(of record: Record, status: CertificatesModel.Status) -> String {
        guard let reason = reason(for: status, expiresAt: record.expiresAt) else {
            return [use(of: record), record.expiresAt.map(validity)].compactMap(\.self).joined(separator: " · ")
        }
        return [record.emailAddress, reason].compactMap(\.self).filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// What Brev does with a certificate that works.
    static func use(of record: Record) -> String {
        let address = record.emailAddress ?? ""
        return record.canSign && record.hasPrivateMaterial
            ? String(localized: "Signs mail from \(address)", bundle: .module)
            : String(localized: "Encrypts mail to \(address)", bundle: .module)
    }

    /// Why a certificate is not used, or nothing when it is.
    static func reason(for status: CertificatesModel.Status, expiresAt: Date?) -> String? {
        switch status {
        case .ready: nil
        case .expired: expiresAt.map { String(localized: "Expired \(day($0))", bundle: .module) }
            ?? String(localized: "Expired", bundle: .module)
        case .notTrusted: String(localized: "Not trusted, so it isn’t used", bundle: .module)
        case .revoked: String(localized: "Revoked, so it isn’t used", bundle: .module)
        case .missing: String(localized: "Its file isn’t on this device. Add it again to use it.", bundle: .module)
        case .noAddress: String(localized: "It has no address, so it isn’t used", bundle: .module)
        }
    }

    static func removeQuestion(for record: Record) -> String {
        record.hasPrivateMaterial
            ? String(
                localized: "Remove your certificate “\(record.label)”? You can’t sign with it until you add its file again.",
                bundle: .module
            )
            : String(
                localized: "Remove the certificate for \(record.label)? You can’t send them encrypted mail until you add it again.",
                bundle: .module
            )
    }

    private static func validity(_ date: Date) -> String {
        String(localized: "Valid until \(day(date))", bundle: .module)
    }

    private static func day(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .omitted)
    }
}
