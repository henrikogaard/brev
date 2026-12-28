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

/// Errors raised while managing keys or encrypting/decrypting local SQLite payloads.
public enum LocalStoreCipherError: Error, LocalizedError, Sendable, Equatable {
    /// Key material did not match the required 256-bit (32-byte) AES-GCM length.
    case invalidKeyLength(expected: Int, actual: Int)
    /// Reading, creating, or deleting the encryption key in Keychain failed.
    case keychain(status: OSStatus)
    /// Generating cryptographically random key bytes failed.
    case keyGenerationFailed(status: OSStatus)
    /// Sealing a plaintext payload with AES-256-GCM failed.
    case encryptionFailed
    /// Authenticating or decrypting a sealed `BRV1` payload failed.
    case decryptionFailed
    /// A `BRV1`-prefixed payload was truncated, non-UTF-8, or structurally invalid.
    case malformedEnvelope

    /// Safe user-facing description without exposing raw key material or payloads.
    public var errorDescription: String? {
        switch self {
        case .invalidKeyLength:
            return String(localized: "The key that protects Brev's data on this device is damaged.", bundle: .module)
        case .keychain:
            return String(localized: "Brev couldn't read its encryption key from the keychain.", bundle: .module)
        case .keyGenerationFailed:
            return String(localized: "Brev couldn't create the key that protects its data on this device.", bundle: .module)
        case .encryptionFailed:
            return String(localized: "Couldn't encrypt local mailbox data.", bundle: .module)
        case .decryptionFailed, .malformedEnvelope:
            return String(localized: "Couldn't decrypt local mailbox data.", bundle: .module)
        }
    }
}

/// Supplies the 256-bit symmetric key used by `LocalStoreCipher` for Layer B encryption at rest.
public protocol LocalStoreKeyProviding: Sendable {
    /// Returns the 256-bit symmetric key, creating and persisting one if needed.
    func symmetricKey() throws -> SymmetricKey
    /// False for a key that only lives in this process. Such a key can never prove
    /// that the key of a store on disk was lost.
    var isPersistent: Bool { get }
}

public extension LocalStoreKeyProviding {
    /// Keys are expected to outlive the process unless a provider says otherwise.
    var isPersistent: Bool { true }
}

/// In-memory `LocalStoreKeyProviding` backed by a fixed 256-bit `SymmetricKey`.
public final class StaticLocalStoreKeyProvider: LocalStoreKeyProviding, @unchecked Sendable {
    /// Required symmetric key length in bytes (256 bits).
    public static let keyByteCount = 32

    private let key: SymmetricKey

    /// False for `ephemeral()` keys.
    public let isPersistent: Bool

    /// Creates a provider from an existing 256-bit `SymmetricKey`.
    public init(key: SymmetricKey) throws {
        let actualBytes = key.bitCount / 8
        guard key.bitCount == Self.keyByteCount * 8 else {
            throw LocalStoreCipherError.invalidKeyLength(expected: Self.keyByteCount, actual: actualBytes)
        }
        self.key = key
        isPersistent = true
    }

    /// Creates a provider from raw 32-byte key material.
    public init(rawKeyData: Data) throws {
        guard rawKeyData.count == Self.keyByteCount else {
            throw LocalStoreCipherError.invalidKeyLength(expected: Self.keyByteCount, actual: rawKeyData.count)
        }
        key = SymmetricKey(data: rawKeyData)
        isPersistent = true
    }

    private init(ephemeralKey: SymmetricKey) {
        key = ephemeralKey
        isPersistent = false
    }

    /// Creates a provider with a freshly generated random in-memory 256-bit key.
    public static func ephemeral() -> StaticLocalStoreKeyProvider {
        StaticLocalStoreKeyProvider(ephemeralKey: SymmetricKey(size: .bits256))
    }

    /// Returns the fixed 256-bit symmetric key.
    public func symmetricKey() throws -> SymmetricKey {
        key
    }
}

/// Device-only Keychain-backed `LocalStoreKeyProviding` for production SQLite stores.
///
/// Stores a random 32-byte symmetric key as `kSecClassGenericPassword` with
/// `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly` (never synchronized via
/// iCloud Keychain or portable backups) and caches the resolved key in memory
/// under a lock so hot-path SQLite reads and writes incur zero repeated Keychain IPC.
public final class KeychainLocalStoreKeyProvider: LocalStoreKeyProviding, @unchecked Sendable {
    #if os(iOS)
    /// Default device-only Keychain service name on iOS.
    public static let defaultService = "eu.brevmail.brev.ios"
    #else
    /// Default device-only Keychain service name on macOS.
    public static let defaultService = "eu.brevmail.brev"
    #endif

    /// Default Keychain account identifier for the Layer B v1 encryption key.
    public static let defaultAccount = "local-store-encryption-key-v1"

    /// Shared process-wide provider so all production SQLite stores share one cached Keychain lookup.
    public static let shared = KeychainLocalStoreKeyProvider()

    private let service: String
    private let account: String
    private let lock = NSLock()
    private var cachedKey: SymmetricKey?

    /// Creates a Keychain key provider scoped to `service` and `account`.
    public init(
        service: String = KeychainLocalStoreKeyProvider.defaultService,
        account: String = KeychainLocalStoreKeyProvider.defaultAccount
    ) {
        self.service = service
        self.account = account
    }

    /// Returns the device-only 256-bit key, creating and storing it atomically on first use.
    public func symmetricKey() throws -> SymmetricKey {
        try lock.withLock {
            if let cachedKey {
                return cachedKey
            }

            if let existingData = try readExistingKeyData() {
                let resolved = try validateKeyData(existingData)
                cachedKey = resolved
                return resolved
            }

            let generatedData = try generateRandomKeyData()
            var addQuery = baseQuery()
            addQuery[kSecValueData as String] = generatedData
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly

            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            switch addStatus {
            case errSecSuccess:
                let resolved = SymmetricKey(data: generatedData)
                cachedKey = resolved
                return resolved
            case errSecDuplicateItem:
                // Another thread or process won the first-time creation race; adopt its persisted key.
                guard let racedData = try readExistingKeyData() else {
                    throw LocalStoreCipherError.keychain(status: errSecItemNotFound)
                }
                let resolved = try validateKeyData(racedData)
                cachedKey = resolved
                return resolved
            default:
                throw LocalStoreCipherError.keychain(status: addStatus)
            }
        }
    }

    /// Clears the in-memory cached key without removing the persisted Keychain item.
    public func clearCachedKey() {
        lock.withLock {
            cachedKey = nil
        }
    }

    /// Removes the persisted Keychain item and clears the in-memory cache.
    public func deleteStoredKey() throws {
        try lock.withLock {
            cachedKey = nil
            let status = SecItemDelete(baseQuery() as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw LocalStoreCipherError.keychain(status: status)
            }
        }
    }

    private func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
    }

    private func readExistingKeyData() throws -> Data? {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        switch status {
        case errSecSuccess:
            guard let data = item as? Data else {
                throw LocalStoreCipherError.malformedEnvelope
            }
            return data
        case errSecItemNotFound:
            return nil
        default:
            throw LocalStoreCipherError.keychain(status: status)
        }
    }

    private func validateKeyData(_ data: Data) throws -> SymmetricKey {
        guard data.count == StaticLocalStoreKeyProvider.keyByteCount else {
            throw LocalStoreCipherError.invalidKeyLength(
                expected: StaticLocalStoreKeyProvider.keyByteCount,
                actual: data.count
            )
        }
        return SymmetricKey(data: data)
    }

    private func generateRandomKeyData() throws -> Data {
        var bytes = Data(count: StaticLocalStoreKeyProvider.keyByteCount)
        let status = bytes.withUnsafeMutableBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else {
                return errSecAllocate
            }
            return SecRandomCopyBytes(kSecRandomDefault, StaticLocalStoreKeyProvider.keyByteCount, baseAddress)
        }
        guard status == errSecSuccess else {
            throw LocalStoreCipherError.keyGenerationFailed(status: status)
        }
        return bytes
    }
}

/// Application-level AES-256-GCM envelope cipher for Layer B SQLite payload encryption at rest.
///
/// Binary payloads use the versioned `BRV1` envelope (`"BRV1"` + 12-byte random nonce +
/// ciphertext + 16-byte GCM authentication tag). SQLite `TEXT` columns use `"BRV1:"` +
/// base64-encoded combined AES-GCM bytes. Pre-upgrade legacy plaintext rows without the
/// `BRV1` marker pass through untouched on read; any `BRV1`-marked payload that fails
/// authentication or decoding fails closed by throwing `LocalStoreCipherError`.
public struct LocalStoreCipher: Sendable {
    /// 4-byte ASCII magic header (`"BRV1"`) identifying an AES-256-GCM encrypted binary payload.
    public static let binaryMagic = Data([0x42, 0x52, 0x56, 0x31])

    /// ASCII prefix identifying an AES-256-GCM encrypted SQLite `TEXT` payload.
    public static let stringPrefix = "BRV1:"

    /// Minimum length of `AES.GCM.SealedBox.combined` (12-byte nonce + 16-byte tag).
    private static let minimumCombinedLength = 12 + 16

    /// Shared in-memory ephemeral cipher used by low-level SQLite initializers under
    /// automated test harnesses so reopening a temp file in the same test process works
    /// without touching the host login Keychain.
    public static let processEphemeral = LocalStoreCipher(keyProvider: StaticLocalStoreKeyProvider.ephemeral())

    private let keyProvider: any LocalStoreKeyProviding

    /// True when this cipher resolves keys from the persistent device-only Keychain.
    var usesDeviceKeychain: Bool {
        keyProvider is KeychainLocalStoreKeyProvider
    }

    /// True when the key outlives the process, so a mismatch says something about the store.
    var hasPersistentKey: Bool {
        keyProvider.isPersistent
    }

    /// One-way value that identifies the key without revealing it.
    func keyFingerprint() throws -> Data {
        let purpose = Data("eu.brevmail.local-store-key-fingerprint.v1".utf8)
        return try Data(HMAC<SHA256>.authenticationCode(for: purpose, using: keyProvider.symmetricKey()))
    }

    /// Creates a cipher backed by `keyProvider`.
    public init(keyProvider: any LocalStoreKeyProviding) {
        self.keyProvider = keyProvider
    }

    /// Creates a cipher using a fixed 256-bit `SymmetricKey`.
    public init(key: SymmetricKey) throws {
        keyProvider = try StaticLocalStoreKeyProvider(key: key)
    }

    /// Creates a cipher using raw 32-byte key material.
    public init(rawKeyData: Data) throws {
        keyProvider = try StaticLocalStoreKeyProvider(rawKeyData: rawKeyData)
    }

    /// Returns a production cipher backed by the device-only Keychain symmetric key.
    public static func deviceKeychain(
        service: String = KeychainLocalStoreKeyProvider.defaultService,
        account: String = KeychainLocalStoreKeyProvider.defaultAccount
    ) -> LocalStoreCipher {
        if service == KeychainLocalStoreKeyProvider.defaultService,
           account == KeychainLocalStoreKeyProvider.defaultAccount {
            return LocalStoreCipher(keyProvider: KeychainLocalStoreKeyProvider.shared)
        }
        return LocalStoreCipher(
            keyProvider: KeychainLocalStoreKeyProvider(service: service, account: account)
        )
    }

    /// Returns the default cipher for disk-backed SQLite stores.
    ///
    /// Uses `.deviceKeychain()` in all normal runtime processes so any disk-backed store
    /// opened via `init(databaseURL:)` remains decryptable across process restarts. Under
    /// automated test harnesses (`xctest` / `swiftpm-testing-helper` / XCTest env vars),
    /// returns `.processEphemeral` so tests never read or pollute the host login Keychain
    /// unless they explicitly pass `.deviceKeychain(...)`.
    public static func defaultForDiskStore(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        processName: String = ProcessInfo.processInfo.processName,
        arguments: [String] = ProcessInfo.processInfo.arguments
    ) -> LocalStoreCipher {
        if isRunningUnderTestHarness(
            environment: environment,
            processName: processName,
            arguments: arguments
        ) {
            return .processEphemeral
        }
        return .deviceKeychain()
    }

    /// Returns `true` when executing inside XCTest or Swift Testing harnesses.
    static func isRunningUnderTestHarness(
        environment: [String: String],
        processName: String,
        arguments: [String]
    ) -> Bool {
        if environment["XCTestConfigurationFilePath"] != nil
            || environment["XCTestSessionIdentifier"] != nil
            || environment["XCTestBundlePath"] != nil {
            return true
        }
        if processName == "xctest" || processName.hasPrefix("swiftpm-testing") {
            return true
        }
        if let executable = arguments.first,
           executable.hasSuffix("/xctest")
           || executable.hasSuffix("/swiftpm-testing-helper")
           || executable.hasSuffix("/swiftpm-testing")
           || executable.contains(".xctest/")
           || executable.hasSuffix("PackageTests") {
            return true
        }
        return false
    }

    /// Creates an isolated cipher with a fresh random in-memory 256-bit key.
    public static func ephemeral() -> LocalStoreCipher {
        LocalStoreCipher(keyProvider: StaticLocalStoreKeyProvider.ephemeral())
    }

    /// Returns `true` when `data` begins with the `BRV1` encrypted envelope header.
    public static func isEncrypted(_ data: Data) -> Bool {
        data.starts(with: binaryMagic)
    }

    /// Returns `true` when `value` begins with the `BRV1:` encrypted text prefix.
    public static func isEncryptedString(_ value: String) -> Bool {
        value.hasPrefix(stringPrefix)
    }

    /// Encrypts `plaintext` into a versioned `BRV1` AES-256-GCM binary envelope.
    public func seal(_ plaintext: Data) throws -> Data {
        let key = try keyProvider.symmetricKey()
        let sealedBox: AES.GCM.SealedBox
        do {
            sealedBox = try AES.GCM.seal(plaintext, using: key)
        } catch {
            throw LocalStoreCipherError.encryptionFailed
        }
        guard let combined = sealedBox.combined else {
            throw LocalStoreCipherError.encryptionFailed
        }
        var envelope = Data(capacity: Self.binaryMagic.count + combined.count)
        envelope.append(Self.binaryMagic)
        envelope.append(combined)
        return envelope
    }

    /// Decrypts a `BRV1` binary envelope or returns legacy plaintext bytes unchanged.
    public func open(_ stored: Data) throws -> Data {
        guard Self.isEncrypted(stored) else {
            return stored
        }
        let combined = stored.dropFirst(Self.binaryMagic.count)
        guard combined.count >= Self.minimumCombinedLength else {
            throw LocalStoreCipherError.malformedEnvelope
        }
        let sealedBox: AES.GCM.SealedBox
        do {
            sealedBox = try AES.GCM.SealedBox(combined: combined)
        } catch {
            throw LocalStoreCipherError.malformedEnvelope
        }
        let key = try keyProvider.symmetricKey()
        do {
            return try AES.GCM.open(sealedBox, using: key)
        } catch {
            throw LocalStoreCipherError.decryptionFailed
        }
    }

    /// Encrypts `plaintext` into a `BRV1:` base64 AES-256-GCM string envelope for `TEXT` columns.
    public func sealString(_ plaintext: String) throws -> String {
        let key = try keyProvider.symmetricKey()
        let sealedBox: AES.GCM.SealedBox
        do {
            sealedBox = try AES.GCM.seal(Data(plaintext.utf8), using: key)
        } catch {
            throw LocalStoreCipherError.encryptionFailed
        }
        guard let combined = sealedBox.combined else {
            throw LocalStoreCipherError.encryptionFailed
        }
        return Self.stringPrefix + combined.base64EncodedString()
    }

    /// Decrypts a `BRV1:` string envelope or returns a legacy plaintext string unchanged.
    public func openString(_ stored: String) throws -> String {
        guard Self.isEncryptedString(stored) else {
            return stored
        }
        let base64 = String(stored.dropFirst(Self.stringPrefix.count))
        guard !base64.isEmpty,
              let combined = Data(base64Encoded: base64),
              combined.count >= Self.minimumCombinedLength
        else {
            throw LocalStoreCipherError.malformedEnvelope
        }
        let sealedBox: AES.GCM.SealedBox
        do {
            sealedBox = try AES.GCM.SealedBox(combined: combined)
        } catch {
            throw LocalStoreCipherError.malformedEnvelope
        }
        let key = try keyProvider.symmetricKey()
        let plaintext: Data
        do {
            plaintext = try AES.GCM.open(sealedBox, using: key)
        } catch {
            throw LocalStoreCipherError.decryptionFailed
        }
        guard let decoded = String(data: plaintext, encoding: .utf8) else {
            throw LocalStoreCipherError.malformedEnvelope
        }
        return decoded
    }
}
