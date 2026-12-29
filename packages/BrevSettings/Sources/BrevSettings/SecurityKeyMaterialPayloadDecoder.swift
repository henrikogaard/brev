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

import Foundation
import Security

/// A certificate file the user picked.
enum SecurityCertificateFile: Equatable {
    /// A certificate alone (.cer, .crt or .pem), for encrypting to its holder.
    case certificate(SecurityCertificate)
    /// A certificate with its private key (.p12 or .pfx), locked with a password.
    case locked(Data)

    /// Recognizes a file by what is in it, or returns nothing when it is
    /// neither kind.
    init?(_ data: Data) {
        let data = Self.binary(data)
        if let certificate = SecurityCertificate(der: data) {
            self = .certificate(certificate)
        } else if Self.isPKCS12(data) {
            self = .locked(data)
        } else {
            return nil
        }
    }

    /// The first certificate or key file in a text file, or the data as it is.
    private static func binary(_ data: Data) -> Data {
        guard let text = String(data: data, encoding: .utf8) else { return data }
        for kind in ["CERTIFICATE", "PKCS12"] {
            guard let start = text.range(of: "-----BEGIN \(kind)-----"),
                  let end = text.range(of: "-----END \(kind)-----", range: start.upperBound ..< text.endIndex)
            else { continue }
            let body = String(text[start.upperBound ..< end.lowerBound])
            if let decoded = Data(base64Encoded: body, options: .ignoreUnknownCharacters) { return decoded }
        }
        return Data(base64Encoded: text, options: .ignoreUnknownCharacters) ?? data
    }

    /// Whether the data is a PKCS#12 file: version 3, then the locked content.
    private static func isPKCS12(_ data: Data) -> Bool {
        let parts = DERElement.read(data).first?.children ?? []
        guard parts.count >= 2, parts[0].tag == DERElement.Tag.integer, Array(parts[0].content) == [3] else { return false }
        let dataType: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x07, 0x01]
        return parts[1].children.first.map { Array($0.content) } == dataType
    }
}

/// Result of importing a PKCS#12 bundle without polluting the user's default macOS Keychain.
///
/// Hold `lifetimeToken` for as long as `identity` is used for signing so the
/// temporary macOS keychain backing the private key stays alive and is deleted
/// automatically on deallocation.
public struct IsolatedPKCS12ImportResult: @unchecked Sendable {
    /// The unlocked signing identity (leaf certificate + private key).
    public let identity: SecIdentity
    /// Supporting intermediate CA certificates returned in `kSecImportItemCertChain` (leaf excluded).
    public let intermediateCertificates: [SecCertificate]
    /// RAII lifetime guard keeping an isolated temporary macOS `SecKeychain` alive until deallocated.
    public let lifetimeToken: (any Sendable)?
}

#if os(macOS)
/// Owns an ephemeral file-based `SecKeychain` in a unique temp directory so
/// `SecPKCS12Import` never writes keys or certificates into the user's default
/// login Keychain. Deleted automatically on `deinit`.
private final class EphemeralMacOSKeychainLease: @unchecked Sendable {
    let keychain: SecKeychain
    private let directoryURL: URL

    init?() {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("brev-p12-ephemeral-\(UUID().uuidString)")
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            return nil
        }

        var randomBytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, randomBytes.count, &randomBytes) == errSecSuccess else {
            try? FileManager.default.removeItem(at: dir)
            return nil
        }
        let password = randomBytes.map { String(format: "%02x", $0) }.joined()
        let path = dir.appendingPathComponent("ephemeral.keychain-db").path

        var created: SecKeychain?
        let status = password.withCString { cStr in
            SecKeychainCreate(path, UInt32(strlen(cStr)), cStr, false, nil, &created)
        }
        guard status == errSecSuccess, let keychain = created else {
            try? FileManager.default.removeItem(at: dir)
            return nil
        }
        self.keychain = keychain
        directoryURL = dir
    }

    deinit {
        _ = SecKeychainDelete(keychain)
        try? FileManager.default.removeItem(at: directoryURL)
    }
}
#endif

/// Opens the files S/MIME identities come in.
public enum SecurityKeyMaterialPayloadDecoder {
    /// Imports a PKCS#12 archive in isolation (using an ephemeral temporary
    /// `SecKeychain` on macOS so nothing is ever added to the user's default
    /// login Keychain) and returns its identity, supporting intermediate CA
    /// certificates, and lifetime guard.
    public static func importPKCS12(
        _ data: Data,
        passphrase: String
    ) -> IsolatedPKCS12ImportResult? {
        #if os(macOS)
        guard let lease = EphemeralMacOSKeychainLease() else { return nil }
        let options: [String: Any] = [
            kSecImportExportPassphrase as String: passphrase,
            kSecImportExportKeychain as String: lease.keychain
        ]
        let lifetimeToken: (any Sendable)? = lease
        #else
        let options: [String: Any] = [
            kSecImportExportPassphrase as String: passphrase
        ]
        let lifetimeToken: (any Sendable)? = nil
        #endif

        var itemsOpt: CFArray?
        let status = SecPKCS12Import(data as CFData, options as CFDictionary, &itemsOpt)
        guard status == errSecSuccess, let items = itemsOpt as? [[String: Any]] else {
            return nil
        }

        for item in items {
            guard let value = item[kSecImportItemIdentity as String],
                  let identity = extractSecIdentity(from: value) else {
                continue
            }
            var leafCertOpt: SecCertificate?
            let leafDER: Data? = if SecIdentityCopyCertificate(identity, &leafCertOpt) == errSecSuccess,
                                    let leafCert = leafCertOpt {
                SecCertificateCopyData(leafCert) as Data
            } else {
                nil
            }
            let rawChain = (item[kSecImportItemCertChain as String] as? [Any])?
                .compactMap(extractSecCertificate(from:)) ?? []
            // Re-materialize supporting certs as pure in-memory DER SecCertificates.
            let intermediates: [SecCertificate] = rawChain.compactMap { cert in
                let certDER = SecCertificateCopyData(cert) as Data
                if let leafDER, certDER == leafDER { return nil }
                return SecCertificateCreateWithData(nil, certDER as CFData)
            }
            return IsolatedPKCS12ImportResult(
                identity: identity,
                intermediateCertificates: intermediates,
                lifetimeToken: lifetimeToken
            )
        }
        return nil
    }

    /// What the certificate in a PKCS#12 file says, or nothing when the
    /// password does not open the file.
    static func certificate(inPKCS12 data: Data, passphrase: String) -> SecurityCertificate? {
        guard let imported = importPKCS12(data, passphrase: passphrase) else { return nil }
        var certificate: SecCertificate?
        guard SecIdentityCopyCertificate(imported.identity, &certificate) == errSecSuccess, let certificate else { return nil }
        return SecurityCertificate(der: SecCertificateCopyData(certificate) as Data)
    }

    /// Verifies the CoreFoundation type ID before bridging so a malformed
    /// `SecPKCS12Import` item can never trigger a force-cast crash or CF type confusion.
    static func extractSecIdentity(from value: Any) -> SecIdentity? {
        let cfValue = value as CFTypeRef
        guard CFGetTypeID(cfValue) == SecIdentityGetTypeID() else { return nil }
        return withExtendedLifetime(cfValue) {
            Unmanaged<SecIdentity>.fromOpaque(Unmanaged.passUnretained(cfValue).toOpaque()).takeUnretainedValue()
        }
    }

    /// Verifies the CoreFoundation type ID before bridging a certificate chain entry.
    static func extractSecCertificate(from value: Any) -> SecCertificate? {
        let cfValue = value as CFTypeRef
        guard CFGetTypeID(cfValue) == SecCertificateGetTypeID() else { return nil }
        return withExtendedLifetime(cfValue) {
            Unmanaged<SecCertificate>.fromOpaque(Unmanaged.passUnretained(cfValue).toOpaque()).takeUnretainedValue()
        }
    }
}
