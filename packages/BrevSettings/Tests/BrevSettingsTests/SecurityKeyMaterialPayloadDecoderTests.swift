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
@preconcurrency import Security
import Testing

@Suite("Certificate files")
struct SecurityKeyMaterialPayloadDecoderTests {
    @Test("a locked file opens only with its password, and then says whose certificate it is")
    func password() throws {
        #expect(SecurityCertificateFile(SampleCertificates.locked) == .locked(SampleCertificates.locked))
        let certificate = try #require(SecurityKeyMaterialPayloadDecoder.certificate(
            inPKCS12: SampleCertificates.locked, passphrase: SampleCertificates.password
        ))
        #expect(certificate.emailAddresses == ["smime-test@brev.example"])
        #expect(certificate.algorithm == "RSA 2048")
        #expect(certificate.canSign && certificate.canEncrypt)
        for wrong in ["wrong", ""] {
            #expect(SecurityKeyMaterialPayloadDecoder.certificate(inPKCS12: SampleCertificates.locked, passphrase: wrong) == nil)
        }
    }

    @Test("a certificate is recognized by what is in the file, as text and as binary")
    func formats() throws {
        let certificate = try SampleCertificates.own
        let text = certificate.der.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
        let pem = "Bag Attributes\n-----BEGIN CERTIFICATE-----\n\(text)\n-----END CERTIFICATE-----\n"
        #expect(SecurityCertificateFile(certificate.der) == .certificate(certificate))
        #expect(SecurityCertificateFile(Data(pem.utf8)) == .certificate(certificate))
        #expect(SecurityCertificateFile(Data(text.utf8)) == .certificate(certificate))
        let locked = "-----BEGIN PKCS12-----\n\(SampleCertificates.locked.base64EncodedString())\n-----END PKCS12-----"
        #expect(SecurityCertificateFile(Data(locked.utf8)) == .locked(SampleCertificates.locked))
    }

    @Test("other files are not mistaken for a certificate")
    func otherFiles() {
        for data in [Data(), Data("a letter".utf8), Data([0x30, 0x03, 0x02, 0x01, 0x03]), Data([0x30, 0x82, 0x01])] {
            #expect(SecurityCertificateFile(data) == nil)
        }
    }

    @Test("fingerprints are the same however they are written")
    func fingerprints() throws {
        let fingerprint = try SampleCertificates.own.fingerprint
        #expect(fingerprint.split(separator: " ").count == 16)
        #expect(SecurityCertificate.isSameFingerprint(
            fingerprint,
            fingerprint.lowercased().replacingOccurrences(of: " ", with: ":")
        ))
        #expect(!SecurityCertificate.isSameFingerprint("", ""))
        #expect(!SecurityCertificate.isSameFingerprint(fingerprint, String(fingerprint.dropLast())))
    }

    @Test("a last day that has passed makes a certificate expired")
    func expiry() throws {
        let certificate = try SampleCertificates.own
        let end = try #require(certificate.expiresAt)
        #expect(!certificate.isExpired(at: end.addingTimeInterval(-60)))
        #expect(certificate.isExpired(at: end.addingTimeInterval(60)))
    }

    @Test("safely rejects non-identity CoreFoundation items and malformed PKCS#12 payloads without crashing")
    func rejectsNonIdentityItemsAndMalformedPKCS12Safely() throws {
        #expect(SecurityKeyMaterialPayloadDecoder.extractSecIdentity(from: "not-an-identity") == nil)
        #expect(SecurityKeyMaterialPayloadDecoder.extractSecIdentity(from: Data([0x30, 0x00])) == nil)
        #expect(SecurityKeyMaterialPayloadDecoder.extractSecIdentity(from: NSNumber(value: 42)) == nil)
        #expect(SecurityKeyMaterialPayloadDecoder.extractSecCertificate(from: "not-a-cert") == nil)

        // A valid SecCertificate (different CoreFoundation Security type) must not be accepted as a SecIdentity.
        let p12Data = SampleCertificates.locked
        let imported = try #require(SecurityKeyMaterialPayloadDecoder.importPKCS12(p12Data, passphrase: "brevtest"))
        #expect(SecurityKeyMaterialPayloadDecoder.extractSecIdentity(from: imported.identity) != nil)
        var certOpt: SecCertificate?
        try #require(SecIdentityCopyCertificate(imported.identity, &certOpt) == errSecSuccess)
        let cert = try #require(certOpt)
        #expect(SecurityKeyMaterialPayloadDecoder.extractSecIdentity(from: cert) == nil)
        #expect(SecurityKeyMaterialPayloadDecoder.extractSecCertificate(from: cert) != nil)
        #expect(SecurityKeyMaterialPayloadDecoder.extractSecCertificate(from: imported.identity) == nil)

        // Malformed / truncated payloads return nil cleanly rather than crashing.
        #expect(SecurityKeyMaterialPayloadDecoder.importPKCS12(Data(), passphrase: "any") == nil)
        #expect(SecurityKeyMaterialPayloadDecoder.importPKCS12(Data([0x30, 0x03, 0x02, 0x01, 0x03]), passphrase: "any") == nil)
    }

    #if os(macOS)
    @Test("isolated PKCS#12 validation does not pollute the default macOS login Keychain")
    func isolatedPKCS12ValidationDoesNotPolluteDefaultKeychain() throws {
        let uniqueCN = "Brev-Isolated-Test-\(UUID().uuidString)"
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("brev-p12-iso-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let keyURL = dir.appendingPathComponent("key.pem")
        let certURL = dir.appendingPathComponent("cert.pem")
        let p12URL = dir.appendingPathComponent("id.p12")

        func runOpenSSL(_ args: [String]) throws {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
            p.arguments = args
            try p.run()
            p.waitUntilExit()
            try #require(p.terminationStatus == 0)
        }

        try runOpenSSL([
            "req", "-x509", "-newkey", "rsa:2048", "-nodes",
            "-keyout", keyURL.path, "-out", certURL.path,
            "-days", "1", "-subj", "/CN=\(uniqueCN)"
        ])
        try runOpenSSL([
            "pkcs12", "-export", "-inkey", keyURL.path, "-in", certURL.path,
            "-out", p12URL.path, "-passout", "pass:brevtest"
        ])

        let p12Data = try Data(contentsOf: p12URL)
        try #require(SecurityKeyMaterialPayloadDecoder.importPKCS12(p12Data, passphrase: "brevtest") != nil)

        // Verify the unique certificate does NOT exist in the default login Keychain.
        let query: [String: Any] = [
            kSecClass as String: kSecClassCertificate,
            kSecMatchSubjectContains as String: uniqueCN,
            kSecReturnRef as String: true
        ]
        var found: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &found)
        #expect(status == errSecItemNotFound)
    }
    #endif
}
