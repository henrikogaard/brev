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

@testable import BrevSettings
import Foundation
import Testing

@Suite("Certificates in Settings")
@MainActor
struct CertificatesModelTests {
    private typealias Record = SecurityKeyMaterialSettings.Record

    private struct Setup {
        let model: CertificatesModel
        let store: SettingsPersistenceStore
        let keychain: SampleKeychain
    }

    private func withSetup(_ records: [Record] = [], _ body: (Setup) async throws -> Void) async throws {
        let suite = "CertificatesModel-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsPersistenceStore(defaults: defaults)
        store.save(SecurityKeyMaterialSettings(records: records))
        let keychain = SampleKeychain()
        for record in records {
            try await keychain.setMaterial(Data("material".utf8), for: record.id)
        }
        let model = CertificatesModel(settingsStore: store, materialStore: keychain)
        await model.load()
        try await body(Setup(model: model, store: store, keychain: keychain))
    }

    private static func record(
        _ id: String, address: String? = "kim@example.org", isOwn: Bool = false,
        trust: SecurityKeyMaterialTrustState = .trusted, expiresAt: Date? = nil
    ) -> Record {
        Record(
            id: id, family: .smime, label: id, emailAddress: address, fingerprint: id, algorithm: "RSA 2048",
            canSign: isOwn, canEncrypt: true, hasPrivateMaterial: isOwn, trust: trust,
            importedAt: Date(timeIntervalSince1970: 0), expiresAt: expiresAt
        )
    }

    // MARK: - Adding

    @Test("a file with a private key asks for its password and is then kept")
    func ownCertificate() async throws {
        try await withSetup { setup in
            let model = setup.model
            await model.open(SampleCertificates.locked, fileName: "me.p12")
            #expect(model.candidate?.hasPrivateKey == true && model.candidate?.certificate == nil)
            #expect(model.records.isEmpty)

            await model.unlock(password: "wrong")
            #expect(model.candidate?.problem != nil && model.records.isEmpty)

            await model.unlock(password: SampleCertificates.password)
            #expect(model.candidate == nil)
            let record = try #require(model.records.first)
            #expect(record.emailAddress == "smime-test@brev.example")
            #expect(record.canSign && record.canEncrypt && record.hasPrivateMaterial)
            #expect(model.status(of: record) == .ready && model.canSign && model.canEncrypt)
            #expect(await setup.keychain.materials[record.id] == SampleCertificates.locked)
            #expect(await setup.keychain.passphrases[record.id] == SampleCertificates.password)
            #expect(setup.store.securityKeyMaterialSettings().records == model.records)
        }
    }

    @Test("someone else's certificate encrypts to them and never signs")
    func otherCertificate() async throws {
        try await withSetup { setup in
            let model = setup.model
            try await model.open(SampleCertificates.own.der, fileName: "kim.cer")
            #expect(model.candidate?.certificate?.emailAddresses == ["smime-test@brev.example"])
            await model.add()
            #expect(model.candidate == nil)
            #expect(!model.canSign && model.canEncrypt)
            #expect(model.records.first?.hasPrivateMaterial == false)
        }
    }

    @Test("the same certificate is not added twice, but one with its private key replaces one without")
    func duplicates() async throws {
        try await withSetup { setup in
            let model = setup.model
            try await model.open(SampleCertificates.own.der, fileName: "me.cer")
            await model.add()
            try await model.open(SampleCertificates.own.der, fileName: "me.cer")
            #expect(model.candidate?.isRefused == true && model.candidate?.problem != nil)
            await model.add()
            #expect(model.records.count == 1)
            model.cancel()

            await model.open(SampleCertificates.locked, fileName: "me.p12")
            await model.unlock(password: SampleCertificates.password)
            #expect(model.records.count == 1 && model.canSign)
            #expect(await setup.keychain.materials.count == 1)
        }
    }

    @Test("a file that is no certificate is refused with its name")
    func unreadable() async throws {
        try await withSetup { setup in
            await setup.model.open(Data("a letter".utf8), fileName: "letter.txt")
            #expect(setup.model.candidate == nil)
            #expect(setup.model.problem?.contains("letter.txt") == true)
        }
    }

    @Test("nothing is stored when the keychain refuses")
    func lockedKeychain() async throws {
        try await withSetup { setup in
            try await setup.model.open(SampleCertificates.own.der, fileName: "kim.cer")
            await setup.keychain.setLocked(true)
            await setup.model.add()
            #expect(setup.model.candidate?.problem != nil)
            #expect(setup.model.records.isEmpty && setup.store.securityKeyMaterialSettings().records.isEmpty)
        }
    }

    // MARK: - Using and removing

    @Test("Brev only uses certificates that are complete, trusted and not expired")
    func status() async throws {
        let now = Date()
        let records = [
            Self.record("ready"), Self.record("expired", expiresAt: now.addingTimeInterval(-60)),
            Self.record("untrusted", trust: .untrusted), Self.record("revoked", trust: .revoked),
            Self.record("nobody", address: nil), Self.record("missing"),
        ]
        try await withSetup(records) { setup in
            try await setup.keychain.deleteMaterial(for: "missing")
            await setup.model.load()
            let status = Dictionary(uniqueKeysWithValues: setup.model.records.map { ($0.id, setup.model.status(of: $0)) })
            #expect(status == [
                "ready": .ready, "expired": .expired, "untrusted": .notTrusted, "revoked": .revoked,
                "nobody": .noAddress, "missing": .missing,
            ])
            for record in setup.model.records {
                let reason = CertificateText.reason(for: setup.model.status(of: record), expiresAt: record.expiresAt)
                #expect((reason == nil) == (record.id == "ready"))
            }
        }
    }

    @Test("the user's own certificates come first, then the others by name")
    func order() async throws {
        try await withSetup([Self.record("Ola"), Self.record("Anna"), Self.record("Me", isOwn: true)]) { setup in
            #expect(setup.model.records.map(\.id) == ["Me", "Anna", "Ola"])
        }
    }

    @Test("a removed certificate leaves nothing in the keychain, and stays when the keychain refuses")
    func removing() async throws {
        try await withSetup([Self.record("Anna"), Self.record("Ola")]) { setup in
            await setup.keychain.setLocked(true)
            await setup.model.remove(setup.model.records[0])
            #expect(setup.model.records.count == 2 && setup.model.problem != nil)
            await setup.keychain.setLocked(false)
            await setup.model.remove(setup.model.records[0])
            #expect(setup.model.records.map(\.id) == ["Ola"] && setup.model.problem == nil)
            #expect(await setup.keychain.materials.keys.sorted() == ["Ola"])
        }
    }

    @Test("a certificate can be given to others without its private key")
    func exporting() async throws {
        try await withSetup { setup in
            await setup.model.open(SampleCertificates.locked, fileName: "me.p12")
            await setup.model.unlock(password: SampleCertificates.password)
            let record = try #require(setup.model.records.first)
            let certificate = try #require(await setup.model.certificate(of: record))
            let shared = CertificatesModel.publicFile(of: certificate)
            #expect(shared.type == .x509Certificate)
            #expect(SecurityCertificateFile(shared.data) == .certificate(certificate))
            let full = try #require(await setup.model.privateFile(of: record))
            #expect(full.type == .pkcs12 && full.data == SampleCertificates.locked)
        }
    }
}
