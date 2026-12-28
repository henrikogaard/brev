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
import UniformTypeIdentifiers

/// What a certificate says about itself: a table in a dialog on macOS, and
/// rows on iPhone and iPad.
struct CertificateFacts: View {
    @Environment(\.brevTheme) private var theme
    let certificate: SecurityCertificate

    private var issuer: String {
        certificate.issuer
            ?? String(localized: "The holder. Nobody else vouches for this certificate.", bundle: .module)
    }

    var body: some View {
        #if os(macOS)
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: BrevSpacing.lg, verticalSpacing: BrevSpacing.md) {
            facts
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        #else
        facts
        #endif
    }

    @ViewBuilder
    private var facts: some View {
        fact(String(localized: "Name", bundle: .module), certificate.name)
        if !certificate.emailAddresses.isEmpty {
            fact(
                String(localized: "Email address", bundle: .module), certificate.emailAddresses.joined(separator: "\n")
            )
        }
        fact(String(localized: "Issued by", bundle: .module), issuer)
        if let date = certificate.expiresAt {
            fact(
                String(localized: "Valid until", bundle: .module), date.formatted(date: .long, time: .omitted),
                needsAttention: certificate.isExpired()
            )
        }
        if !certificate.algorithm.isEmpty { fact(String(localized: "Key", bundle: .module), certificate.algorithm) }
        fact(String(localized: "Fingerprint", bundle: .module), certificate.fingerprint, isCode: true)
    }

    @ViewBuilder
    private func fact(_ title: String, _ value: String, isCode: Bool = false, needsAttention: Bool = false) -> some View {
        #if os(macOS)
        GridRow {
            Text(verbatim: title)
                .foregroundStyle(theme.textSecondary.color)
                .gridColumnAlignment(.trailing)
            text(value, isCode: isCode, needsAttention: needsAttention)
        }
        .brevFont(.body, desktopSize: 13)
        .accessibilityElement(children: .combine)
        #else
        VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
            Text(verbatim: title)
                .brevFont(.footnote)
                .foregroundStyle(theme.textSecondary.color)
            text(value, isCode: isCode, needsAttention: needsAttention)
                .brevFont(isCode ? .callout : .body)
        }
        .accessibilityElement(children: .combine)
        #endif
    }

    private func text(_ value: String, isCode: Bool, needsAttention: Bool) -> some View {
        Text(verbatim: value)
            .fontDesign(isCode ? .monospaced : nil)
            .foregroundStyle((needsAttention ? theme.warning : theme.textPrimary).color)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }
}

/// Adds the certificate in a picked file: asks for its password when it has
/// one, and shows whose it is when it belongs to somebody else.
struct CertificateAddSheet: View {
    @Environment(\.brevTheme) private var theme
    @State private var password = ""
    @State private var address = ""
    /// Keeps the dialog's content while it closes, when the model has let go of the file.
    @State private var last: CertificateCandidate?
    let model: CertificatesModel
    var isPushed = false

    var body: some View {
        content.onChange(of: model.candidate, initial: true) { _, candidate in
            if let candidate { last = candidate }
        }
    }

    @ViewBuilder
    private var content: some View {
        if let candidate = model.candidate ?? last {
            SettingsEditorFrame(
                title: String(localized: "Add Certificate", bundle: .module),
                subtitle: candidate.fileName,
                systemImage: "person.text.rectangle",
                confirmTitle: String(localized: "Add", bundle: .module),
                canSave: canAdd(candidate),
                isSaving: model.isBusy,
                problem: candidate.problem,
                isPushed: isPushed,
                onCancel: model.cancel,
                onSave: { save(candidate) }
            ) {
                if let certificate = candidate.certificate {
                    review(certificate, candidate: candidate)
                } else {
                    SettingsEditorField(
                        String(localized: "Password", bundle: .module),
                        note: String(
                            localized: "The one that was chosen when the file was saved. Brev keeps it in the keychain.",
                            bundle: .module
                        )
                    ) {
                        SettingsEditorTextField(
                            label: String(localized: "Password", bundle: .module), text: $password, isSecure: true
                        )
                        .onSubmit { if canAdd(candidate) { save(candidate) } }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func review(_ certificate: SecurityCertificate, candidate: CertificateCandidate) -> some View {
        #if os(macOS)
        CertificateFacts(certificate: certificate)
        #else
        Section { CertificateFacts(certificate: certificate) }
        #endif
        if certificate.emailAddresses.isEmpty, !candidate.isRefused {
            SettingsEditorField(
                String(localized: "Email address", bundle: .module),
                note: String(localized: "The certificate doesn't say which address it's for.", bundle: .module)
            ) {
                SettingsEditorTextField(
                    label: String(localized: "Email address", bundle: .module), text: $address, prompt: "name@example.com"
                )
                #if os(iOS)
                .keyboardType(.emailAddress)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                #endif
            }
        }
        if !candidate.hasPrivateKey, !candidate.isRefused { advice(certificate) }
    }

    /// Adding somebody's certificate means trusting that it is theirs.
    @ViewBuilder
    private func advice(_ certificate: SecurityCertificate) -> some View {
        let text = Text(
            "Only add it if you know it comes from \(certificate.name). To be sure, ask them to read you the fingerprint.",
            bundle: .module
        )
        .foregroundStyle(theme.textSecondary.color)
        .fixedSize(horizontal: false, vertical: true)
        #if os(macOS)
        text.brevFont(.callout)
        #else
        Section {} footer: { text.brevFont(.footnote) }
        #endif
    }

    private var trimmedAddress: String { address.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func canAdd(_ candidate: CertificateCandidate) -> Bool {
        guard let certificate = candidate.certificate else { return !password.isEmpty }
        if candidate.isRefused { return false }
        return !certificate.emailAddresses.isEmpty || MailAccountAutodiscovery.isValidEmailAddress(trimmedAddress)
    }

    private func save(_ candidate: CertificateCandidate) {
        Task {
            if candidate.certificate == nil {
                await model.unlock(password: password)
            } else {
                await model.add(address: trimmedAddress)
            }
        }
    }
}

/// Everything a kept certificate says, with ways to save it as a file.
struct CertificateDetails: View {
    /// What there is to show about one certificate.
    struct Content: Hashable, Identifiable {
        let record: CertificatesModel.Record
        /// Nothing when the keychain has no usable certificate for the entry.
        let certificate: SecurityCertificate?

        var id: CertificatesModel.Record.ID { record.id }

        static func == (one: Content, other: Content) -> Bool { one.id == other.id }

        func hash(into hasher: inout Hasher) { hasher.combine(id) }
    }

    @State private var exported: CertificateDocument?
    @State private var isExporting = false
    @State private var isConfirmingPrivateExport = false
    @State private var problem: String?

    let model: CertificatesModel
    private let record: CertificatesModel.Record
    private let certificate: SecurityCertificate?
    #if os(macOS)
    let onClose: () -> Void

    init(model: CertificatesModel, content: Content, onClose: @escaping () -> Void) {
        self.model = model
        record = content.record
        certificate = content.certificate
        self.onClose = onClose
    }
    #else
    init(model: CertificatesModel, content: Content) {
        self.model = model
        record = content.record
        certificate = content.certificate
    }
    #endif

    private static let shareTitle = String(localized: "Certificate", bundle: .module)
    private static let keyTitle = String(localized: "Certificate with private key", bundle: .module)
    private static let exportTitle = String(localized: "export.action", defaultValue: "Export…", bundle: .module)
    private static let shareAction = String(localized: "Export Certificate…", bundle: .module)
    private static let keyAction = String(localized: "Export with Private Key…", bundle: .module)
    private var shareNote: String {
        record.hasPrivateMaterial
            ? String(localized: "For people who want to send you encrypted mail.", bundle: .module) : ""
    }

    private static let keyNote = String(
        localized: "To sign on another device. Whoever has the file and its password can sign as you.", bundle: .module
    )

    var body: some View {
        page
            .fileExporter(
                isPresented: $isExporting,
                document: exported,
                contentType: exported?.type ?? .x509Certificate,
                defaultFilename: exported?.name
            ) { result in
                // Closing the panel is not a problem.
                if case .failure(let error) = result, (error as? CocoaError)?.code != .userCancelled {
                    problem = String(localized: "The file couldn't be saved.", bundle: .module)
                }
            }
    }

    #if os(macOS)
    private var page: some View {
        BrevDialog(record.label, systemImage: CertificateText.symbol(for: record), onClose: onClose) {
            VStack(alignment: .leading, spacing: BrevSpacing.lg) {
                status
                if let certificate {
                    CertificateFacts(certificate: certificate)
                    BrevDivider()
                    VStack(alignment: .leading, spacing: BrevSpacing.md) { exports(certificate) }
                }
            }
        }
        .brevDialogSize(width: 500)
    }
    #else
    private var page: some View {
        SectionScaffold(title: record.label) {
            SettingsGroupStack {
                SettingsGroup {
                    status
                    if let certificate { CertificateFacts(certificate: certificate) }
                }
                if let certificate {
                    SettingsGroup(subtitle: record.hasPrivateMaterial ? Self.keyNote : "") { exports(certificate) }
                }
            }
        }
        .navigationTitle(record.label)
        .navigationBarTitleDisplayMode(.inline)
    }
    #endif

    @ViewBuilder
    private var status: some View {
        let status = model.status(of: record)
        if let problem {
            BrevInlineStatus(message: problem, tone: .danger, lineLimit: nil).settingsStatusPlacement()
        }
        if let reason = CertificateText.reason(for: status, expiresAt: record.expiresAt) {
            BrevInlineStatus(message: reason, tone: .warning, lineLimit: nil).settingsStatusPlacement()
        } else if certificate == nil {
            BrevInlineStatus(
                message: String(
                    localized: "Brev couldn't read this certificate. Remove it and add its file again.",
                    bundle: .module
                ),
                tone: .danger, lineLimit: nil
            )
            .settingsStatusPlacement()
        }
    }

    @ViewBuilder
    private func exports(_ certificate: SecurityCertificate) -> some View {
        exportRow(Self.shareTitle, note: shareNote, action: Self.shareAction) {
            export(CertificatesModel.publicFile(of: certificate))
        }
        if record.hasPrivateMaterial {
            exportRow(Self.keyTitle, note: Self.keyNote, action: Self.keyAction) { isConfirmingPrivateExport = true }
                .settingsConfirmation(
                    String(localized: "Export the private key too?", bundle: .module),
                    message: String(
                        localized: "Whoever has the file and its password can sign mail as you. The password is the one the file had when you added it.",
                        bundle: .module
                    ),
                    confirm: Self.exportTitle,
                    isPresented: $isConfirmingPrivateExport
                ) { exportPrivateKey() }
        }
    }

    private func exportRow(
        _ title: String, note: String, action: String, perform: @escaping () -> Void
    ) -> some View {
        #if os(macOS)
        SettingsValueRow(title: title, subtitle: note, value: "") {
            SettingsButton(Self.exportTitle, action: perform).accessibilityLabel(action)
        }
        #else
        SettingsButton(action, action: perform)
        #endif
    }

    private func exportPrivateKey() {
        Task {
            if let file = await model.privateFile(of: record) {
                export(file)
            } else {
                problem = String(localized: "The keychain couldn't read the certificate. Try again.", bundle: .module)
            }
        }
    }

    private func export(_ file: CertificatesModel.ExportFile) {
        problem = nil
        exported = CertificateDocument(file: file)
        isExporting = true
    }
}

/// A certificate on its way to a file.
struct CertificateDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.x509Certificate, .pkcs12]

    let data: Data
    let type: UTType
    let name: String

    init(file: CertificatesModel.ExportFile) {
        data = file.data
        type = file.type
        name = file.name
    }

    init(configuration: ReadConfiguration) throws {
        guard let content = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        data = content
        type = configuration.contentType
        name = configuration.file.filename ?? ""
    }

    func fileWrapper(configuration _: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
