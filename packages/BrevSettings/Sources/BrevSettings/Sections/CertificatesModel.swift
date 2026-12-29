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
import Foundation
import Observation
import UniformTypeIdentifiers

/// A certificate file on its way in.
struct CertificateCandidate: Identifiable, Equatable {
    let id = UUID()
    let fileName: String
    /// What goes to the keychain: the certificate, or the whole file when its
    /// private key is in it.
    let material: Data
    let hasPrivateKey: Bool
    /// What the certificate says, or nothing while the file is locked.
    var certificate: SecurityCertificate?
    var password = ""
    /// Why the last try failed, or why it cannot be added at all.
    var problem: String?
    /// Nothing the user can enter makes this certificate usable.
    var isRefused = false
}

/// The certificates Brev signs and encrypts with, and the one being added.
@MainActor
@Observable
final class CertificatesModel {
    typealias Record = SecurityKeyMaterialSettings.Record

    /// Whether Brev can use a certificate, and if not, why.
    enum Status: Equatable {
        case ready
        case expired
        case notTrusted
        case revoked
        /// Only its name is here. Its file is in the keychain of another device.
        case missing
        /// Without an address Brev cannot tell which mail it is for.
        case noAddress
    }

    /// A file the user can save, and what to call it.
    struct ExportFile {
        let data: Data
        let type: UTType
        let name: String
    }

    /// The user's own certificates first, then by name.
    private(set) var records: [Record] = []
    private(set) var candidate: CertificateCandidate?
    /// Why the last file could not be opened, saved or removed.
    private(set) var problem: String?
    private(set) var isBusy = false
    private var missing: Set<Record.ID> = []

    private let settingsStore: SettingsPersistenceStore
    private let materialStore: any SecurityKeyMaterialStore

    init(settingsStore: SettingsPersistenceStore, materialStore: any SecurityKeyMaterialStore) {
        self.settingsStore = settingsStore
        self.materialStore = materialStore
        reload()
    }

    /// The files certificates come in.
    static let fileTypes: [UTType] = [.pkcs12, .x509Certificate] + ["pem", "crt"].compactMap { UTType(filenameExtension: $0) }

    /// Whether there is a certificate Brev can sign with.
    var canSign: Bool { records.contains { $0.canSign && status(of: $0) == .ready } }
    /// Whether there is a certificate Brev can encrypt with.
    var canEncrypt: Bool { records.contains { $0.canEncrypt && status(of: $0) == .ready } }

    private func reload() {
        records = settingsStore.securityKeyMaterialSettings().records.sorted {
            guard $0.hasPrivateMaterial == $1.hasPrivateMaterial else { return $0.hasPrivateMaterial }
            let order = $0.label.localizedStandardCompare($1.label)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    /// Finds out which certificates are complete on this device.
    func load() async {
        var missing: Set<Record.ID> = []
        for record in records {
            // A keychain that does not answer says nothing about the file.
            do {
                if try await materialStore.material(for: record.id) == nil { missing.insert(record.id) }
            } catch { continue }
        }
        self.missing = missing
    }

    /// Whether Brev can use a certificate now.
    func status(of record: Record, at date: Date = Date()) -> Status {
        switch record.trust {
        case .revoked: return .revoked
        case .untrusted: return .notTrusted
        case .expired: return .expired
        case .trusted: break
        }
        if !record.isUsable(at: date) { return .expired }
        if missing.contains(record.id) { return .missing }
        return record.emailAddress?.isEmpty == false ? .ready : .noAddress
    }

    // MARK: Adding

    /// Reads the file the user picked.
    func open(_ picked: Result<URL, any Error>) async {
        problem = nil
        // Closing the file panel is not a problem.
        guard let url = try? picked.get() else { return }
        let isScoped = url.startAccessingSecurityScopedResource()
        let data = try? Data(contentsOf: url)
        if isScoped { url.stopAccessingSecurityScopedResource() }
        guard let data else {
            problem = String(localized: "Couldn't read “\(url.lastPathComponent)”.", bundle: .module)
            return
        }
        await open(data, fileName: url.lastPathComponent)
    }

    /// Reads the content of a certificate file.
    func open(_ data: Data, fileName: String) async {
        switch SecurityCertificateFile(data) {
        case .certificate(let certificate):
            candidate = CertificateCandidate(fileName: fileName, material: certificate.der, hasPrivateKey: false)
            review(certificate)
        case .locked(let material):
            candidate = CertificateCandidate(fileName: fileName, material: material, hasPrivateKey: true)
            // Some files have a private key and no password.
            if let certificate = await Self.certificate(in: material, password: "") { await accept(certificate) }
        case nil:
            problem = String(localized: "“\(fileName)” isn't a certificate Brev can read.", bundle: .module)
        }
    }

    /// Stops adding.
    func cancel() {
        candidate = nil
    }

    /// Opens the file with its password, and adds it when nothing is left to ask.
    func unlock(password: String) async {
        guard let material = candidate?.material, !isBusy else { return }
        isBusy = true
        let certificate = await Self.certificate(in: material, password: password)
        isBusy = false
        guard candidate != nil else { return }
        guard let certificate else {
            candidate?.problem = String(localized: "That password doesn't open the file.", bundle: .module)
            return
        }
        candidate?.password = password
        await accept(certificate)
    }

    private func accept(_ certificate: SecurityCertificate) async {
        review(certificate)
        if candidate?.isRefused == false, !certificate.emailAddresses.isEmpty { await add() }
    }

    private func review(_ certificate: SecurityCertificate) {
        guard var candidate else { return }
        candidate.certificate = certificate
        candidate.problem = refusal(of: certificate, hasPrivateKey: candidate.hasPrivateKey)
        candidate.isRefused = candidate.problem != nil
        self.candidate = candidate
    }

    /// Why a certificate is of no use here, or nothing when it is fine.
    private func refusal(of certificate: SecurityCertificate, hasPrivateKey: Bool) -> String? {
        if certificate.isExpired(), let date = certificate.expiresAt {
            return String(
                localized: "This certificate expired on \(date.formatted(date: .long, time: .omitted)).", bundle: .module
            )
        }
        guard certificate.canEncrypt || certificate.canSign && hasPrivateKey else {
            return String(localized: "Brev can't sign or encrypt mail with this certificate.", bundle: .module)
        }
        let same = records.filter { SecurityCertificate.isSameFingerprint($0.fingerprint, certificate.fingerprint) }
        // The same certificate with its private key is worth more than without,
        // and a new copy helps when the old one is not on this device.
        guard same.contains(where: { ($0.hasPrivateMaterial || !hasPrivateKey) && !missing.contains($0.id) }) else { return nil }
        return String(localized: "You already have this certificate.", bundle: .module)
    }

    /// Keeps the certificate.
    /// - Parameter address: The address it is for, when it does not say so.
    func add(address: String? = nil) async {
        guard let candidate, let certificate = candidate.certificate, !candidate.isRefused, !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        let addresses = certificate.emailAddresses.isEmpty ? [address] : certificate.emailAddresses.map(Optional.some)
        // One for each address, because mail is matched by address.
        let added = addresses.map { address in
            Record(
                id: UUID().uuidString,
                family: .smime,
                label: certificate.name,
                emailAddress: address,
                fingerprint: certificate.fingerprint,
                algorithm: certificate.algorithm,
                canSign: certificate.canSign && candidate.hasPrivateKey,
                canEncrypt: certificate.canEncrypt,
                hasPrivateMaterial: candidate.hasPrivateKey,
                trust: .trusted,
                importedAt: Date(),
                expiresAt: certificate.expiresAt
            )
        }
        do {
            for record in added {
                try await materialStore.setMaterial(candidate.material, for: record.id)
                if !candidate.password.isEmpty {
                    try await materialStore.setPassphrase(candidate.password, for: record.id)
                }
            }
        } catch {
            for record in added {
                try? await materialStore.deleteMaterial(for: record.id)
            }
            self.candidate?.problem = String(localized: "The keychain couldn't save the certificate. Try again.", bundle: .module)
            return
        }
        var settings = settingsStore.securityKeyMaterialSettings()
        let replaced = settings.records.filter {
            SecurityCertificate.isSameFingerprint($0.fingerprint, certificate.fingerprint)
        }
        settings.records.removeAll { record in replaced.contains { $0.id == record.id } }
        // The newest first: after a renewal it is the one to use.
        settings.records.insert(contentsOf: added, at: 0)
        settingsStore.save(settings)
        for record in replaced {
            try? await materialStore.deleteMaterial(for: record.id)
        }
        missing.subtract(replaced.map(\.id))
        self.candidate = nil
        reload()
    }

    /// Reads a file with a private key away from the main actor; it goes
    /// through a keychain of its own.
    private nonisolated static func certificate(in material: Data, password: String) async -> SecurityCertificate? {
        await Task.detached { SecurityKeyMaterialPayloadDecoder.certificate(inPKCS12: material, passphrase: password) }.value
    }

    // MARK: Removing and saving

    /// Removes a certificate and its file from this device.
    func remove(_ record: Record) async {
        problem = nil
        do {
            try await materialStore.deleteMaterial(for: record.id)
        } catch {
            // The row stays, so the key is not left behind without a trace.
            problem = String(localized: "The keychain couldn't remove the certificate. Try again.", bundle: .module)
            return
        }
        var settings = settingsStore.securityKeyMaterialSettings()
        settings.removeRecord(id: record.id)
        settingsStore.save(settings)
        reload()
    }

    /// What a kept certificate says about itself.
    func certificate(of record: Record) async -> SecurityCertificate? {
        guard let material = try? await materialStore.material(for: record.id) else { return nil }
        if let certificate = SecurityCertificate(der: material) { return certificate }
        let password = try? await materialStore.passphrase(for: record.id)
        return await Self.certificate(in: material, password: password ?? "")
    }

    /// The certificate alone, to give to others.
    static func publicFile(of certificate: SecurityCertificate) -> ExportFile {
        ExportFile(data: certificate.der, type: .x509Certificate, name: fileName(for: certificate.name))
    }

    /// The certificate with its private key, still locked with the password it
    /// had when it was added.
    func privateFile(of record: Record) async -> ExportFile? {
        guard record.hasPrivateMaterial, let material = try? await materialStore.material(for: record.id) else { return nil }
        return ExportFile(data: material, type: .pkcs12, name: Self.fileName(for: record.label))
    }

    private static func fileName(for name: String) -> String {
        let cleaned = name.components(separatedBy: CharacterSet(charactersIn: "/:\\")).joined(separator: "-")
        return cleaned.isEmpty ? String(localized: "Certificate", bundle: .module) : cleaned
    }
}
