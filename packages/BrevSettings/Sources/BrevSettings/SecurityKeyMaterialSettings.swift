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

public enum SecurityKeyMaterialFamily: String, Codable, CaseIterable, Sendable {
    case smime
}

public enum SecurityKeyMaterialTrustState: String, Codable, CaseIterable, Sendable {
    case trusted
    case untrusted
    case revoked
    case expired
}

/// Provider-neutral local catalog metadata for imported key and certificate
/// material. This model persists *descriptors* only; private key bytes stay in
/// Keychain-backed storage in the crypto pipeline.
public struct SecurityKeyMaterialSettings: Equatable, Codable, Sendable {
    public enum Key {
        public static let storage = "security.keyMaterial.settings"
    }

    public var records: [Record]

    public static let defaults = SecurityKeyMaterialSettings(records: [])

    public init(records: [Record]) {
        self.records = records
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let legacyRecords = try container.decodeIfPresent([LegacyRecord].self, forKey: .records) ?? []
        records = legacyRecords.compactMap(\.currentRecord)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(records, forKey: .records)
    }

    public static func load(from defaults: UserDefaults = .standard) -> SecurityKeyMaterialSettings {
        guard let data = defaults.data(forKey: Key.storage),
              let settings = try? JSONDecoder().decode(SecurityKeyMaterialSettings.self, from: data)
        else {
            return .defaults
        }
        return settings
    }

    /// Identifiers for material recorded by a retired security family. The
    /// caller uses these to delete the corresponding Keychain payloads before
    /// the sanitized S/MIME-only catalog is persisted.
    public static func retiredRecordIDs(from defaults: UserDefaults = .standard) -> [String] {
        guard let data = defaults.data(forKey: Key.storage),
              let catalog = try? JSONDecoder().decode(LegacyCatalog.self, from: data)
        else {
            return []
        }
        return catalog.records.filter { $0.family != SecurityKeyMaterialFamily.smime.rawValue }.map(\.id)
    }

    public func save(to defaults: UserDefaults = .standard) {
        guard let data = try? JSONEncoder().encode(self) else { return }
        defaults.set(data, forKey: Key.storage)
    }

    public mutating func upsert(_ record: Record) {
        if let index = records.firstIndex(where: { $0.id == record.id }) {
            records[index] = record
            return
        }
        records.append(record)
    }

    @discardableResult
    public mutating func removeRecord(id: String) -> Bool {
        let originalCount = records.count
        records.removeAll { $0.id == id }
        return records.count != originalCount
    }

    public var trustedSigningRecordCount: Int {
        trustedRecordCount(needsSigning: true)
    }

    public var trustedEncryptionRecordCount: Int {
        trustedRecordCount(needsEncryption: true)
    }

    private func trustedRecordCount(
        needsSigning: Bool = false,
        needsEncryption: Bool = false
    ) -> Int {
        records.filter { record in
            guard record.isUsable() else { return false }
            if needsSigning, !record.canSign {
                return false
            }
            if needsEncryption, !record.canEncrypt {
                return false
            }
            return true
        }.count
    }

    public struct Record: Equatable, Hashable, Codable, Sendable, Identifiable {
        public let id: String
        public var family: SecurityKeyMaterialFamily
        public var label: String
        public var emailAddress: String?
        public var fingerprint: String
        public var algorithm: String
        public var canSign: Bool
        public var canEncrypt: Bool
        public var hasPrivateMaterial: Bool
        public var trust: SecurityKeyMaterialTrustState
        public var importedAt: Date
        public var expiresAt: Date?

        public init(
            id: String,
            family: SecurityKeyMaterialFamily,
            label: String,
            emailAddress: String? = nil,
            fingerprint: String,
            algorithm: String,
            canSign: Bool,
            canEncrypt: Bool,
            hasPrivateMaterial: Bool,
            trust: SecurityKeyMaterialTrustState,
            importedAt: Date,
            expiresAt: Date? = nil
        ) {
            self.id = id
            self.family = family
            self.label = label
            self.emailAddress = emailAddress
            self.fingerprint = fingerprint
            self.algorithm = algorithm
            self.canSign = canSign
            self.canEncrypt = canEncrypt
            self.hasPrivateMaterial = hasPrivateMaterial
            self.trust = trust
            self.importedAt = importedAt
            self.expiresAt = expiresAt
        }

        /// Whether Brev may sign or encrypt with it: trusted, and not past its
        /// last day, after which other mail apps reject it.
        public func isUsable(at date: Date = Date()) -> Bool {
            trust == .trusted && !(expiresAt.map { $0 < date } ?? false)
        }
    }

    private enum CodingKeys: String, CodingKey {
        case records
    }

    private struct LegacyCatalog: Decodable {
        let records: [LegacyRecord]
    }

    private struct LegacyRecord: Decodable {
        let id: String
        let family: String
        let label: String
        let emailAddress: String?
        let fingerprint: String
        let algorithm: String
        let canSign: Bool
        let canEncrypt: Bool
        let hasPrivateMaterial: Bool
        let trust: SecurityKeyMaterialTrustState
        let importedAt: Date
        let expiresAt: Date?

        var currentRecord: Record? {
            guard family == SecurityKeyMaterialFamily.smime.rawValue else { return nil }
            return Record(
                id: id,
                family: .smime,
                label: label,
                emailAddress: emailAddress,
                fingerprint: fingerprint,
                algorithm: algorithm,
                canSign: canSign,
                canEncrypt: canEncrypt,
                hasPrivateMaterial: hasPrivateMaterial,
                trust: trust,
                importedAt: importedAt,
                expiresAt: expiresAt
            )
        }
    }
}
