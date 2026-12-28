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

import CryptoKit
import Foundation
import Security

/// What an S/MIME certificate says about itself, read from the certificate so
/// nobody has to type it.
public struct SecurityCertificate: Equatable, Sendable {
    /// Whom the certificate is for.
    public let name: String
    /// The addresses it is for. Most have one, and some old ones have none.
    public let emailAddresses: [String]
    /// Who vouches for it, or nothing when the holder made it.
    public let issuer: String?
    /// The last day it can be used.
    public let expiresAt: Date?
    /// The kind and size of its key, such as "RSA 2048".
    public let algorithm: String
    /// Its SHA-256 in groups of four, to compare with the person it belongs to.
    public let fingerprint: String
    /// It is made for signing mail.
    public let canSign: Bool
    /// It is made for encrypting mail, with a key Brev can use on this device.
    public let canEncrypt: Bool
    /// The certificate itself. This never holds a private key.
    public let der: Data

    /// Reads a certificate, or returns nothing when the data is not one.
    public init?(der: Data) {
        guard let certificate = SecCertificateCreateWithData(nil, der as CFData),
              let body = CertificateBody(der)
        else { return nil }

        var found: CFArray?
        SecCertificateCopyEmailAddresses(certificate, &found)
        var seen: Set<String> = []
        emailAddresses = (found as? [String] ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }

        name = body.subject ?? SecCertificateCopySubjectSummary(certificate) as String? ?? emailAddresses.first ?? ""
        issuer = body.isSelfSigned ? nil : body.issuer
        expiresAt = body.expiresAt
        fingerprint = Self.grouped(SHA256.hash(data: der).map { String(format: "%02X", $0) }.joined())
        self.der = der

        let key = Self.key(of: certificate)
        algorithm = key.map { "\($0.name) \($0.bits)" } ?? ""
        canSign = body.allowsMail && body.allowsSigning && key != nil
        canEncrypt = body.allowsMail && body.allowsEncryption && key?.canEncrypt == true
    }

    /// Whether its last day has passed.
    public func isExpired(at date: Date = Date()) -> Bool {
        expiresAt.map { $0 < date } ?? false
    }

    /// Whether two fingerprints are the same, however they are written.
    static func isSameFingerprint(_ first: String, _ second: String) -> Bool {
        func digits(_ text: String) -> String { text.uppercased().filter(\.isHexDigit) }
        return !digits(first).isEmpty && digits(first) == digits(second)
    }

    private static func grouped(_ digits: String) -> String {
        stride(from: 0, to: digits.count, by: 4)
            .map { String(digits.dropFirst($0).prefix(4)) }
            .joined(separator: " ")
    }

    private static func key(of certificate: SecCertificate) -> (name: String, bits: Int, canEncrypt: Bool)? {
        guard let key = SecCertificateCopyKey(certificate),
              let attributes = SecKeyCopyAttributes(key) as? [String: Any],
              let type = attributes[kSecAttrKeyType as String] as? String,
              let bits = attributes[kSecAttrKeySizeInBits as String] as? Int
        else { return nil }
        if type == kSecAttrKeyTypeRSA as String { return ("RSA", bits, true) }
        guard type == kSecAttrKeyTypeECSECPrimeRandom as String else { return nil }
        #if os(macOS)
        return ("EC", bits, true)
        #else
        // Brev's own encoder on iPhone and iPad encrypts to RSA keys only.
        return ("EC", bits, false)
        #endif
    }
}

/// The parts of a certificate that Security does not tell on every system Brev
/// runs on: its dates, who issued it and what it may be used for (RFC 5280).
private struct CertificateBody {
    let subject: String?
    let issuer: String?
    let isSelfSigned: Bool
    let expiresAt: Date?
    let allowsMail: Bool
    let allowsSigning: Bool
    let allowsEncryption: Bool

    private enum Identifier {
        static let commonName: [UInt8] = [0x55, 0x04, 0x03]
        static let organization: [UInt8] = [0x55, 0x04, 0x0A]
        static let keyUsage: [UInt8] = [0x55, 0x1D, 0x0F]
        static let purposes: [UInt8] = [0x55, 0x1D, 0x25]
        static let anyPurpose: [UInt8] = [0x55, 0x1D, 0x25, 0x00]
        static let mail: [UInt8] = [0x2B, 0x06, 0x01, 0x05, 0x05, 0x07, 0x03, 0x04]
    }

    init?(_ der: Data) {
        guard let body = DERElement.read(der).first?.children.first else { return nil }
        var fields = body.children
        if fields.first?.tag == DERElement.Tag.version { fields.removeFirst() }
        // Serial number, algorithm, issuer, dates, subject and key, then the optional ones.
        guard fields.count >= 6 else { return nil }
        issuer = Self.name(in: fields[2])
        subject = Self.name(in: fields[4])
        isSelfSigned = fields[2].content == fields[4].content
        expiresAt = fields[3].children.last?.date

        let extensions = fields.dropFirst(6).first { $0.tag == DERElement.Tag.extensions }?.children.first?.children ?? []
        func value(_ identifier: [UInt8]) -> DERElement? {
            let parts = extensions.map(\.children).first { $0.first.map { Array($0.content) } == identifier }
            return parts?.last.flatMap { DERElement.read($0.content).first }
        }
        // A certificate that does not limit its use can be used for anything.
        let purposes = value(Identifier.purposes)?.children.map { Array($0.content) }
        allowsMail = purposes.map { $0.contains(Identifier.mail) || $0.contains(Identifier.anyPurpose) } ?? true
        // The first byte says how many bits at the end do not count.
        let usage = value(Identifier.keyUsage)?.content.dropFirst().first
        allowsSigning = usage.map { $0 & 0b1100_0000 != 0 } ?? true
        allowsEncryption = usage.map { $0 & 0b0010_1000 != 0 } ?? true
    }

    /// The common name, or the organization for a certificate without one.
    private static func name(in element: DERElement) -> String? {
        let parts = element.children.flatMap(\.children).map(\.children).filter { $0.count == 2 }
        for identifier in [Identifier.commonName, Identifier.organization] {
            if let text = parts.first(where: { Array($0[0].content) == identifier })?[1].text, !text.isEmpty { return text }
        }
        return nil
    }
}
