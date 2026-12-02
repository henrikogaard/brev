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

@testable import BrevBackend
import CryptoKit
import Foundation
import Security
import Testing

@Suite("LocalStoreCipher Layer B envelope encryption")
struct LocalStoreCipherTests {
    private struct FailingKeyProvider: LocalStoreKeyProviding {
        let status: OSStatus

        func symmetricKey() throws -> SymmetricKey {
            throw LocalStoreCipherError.keychain(status: status)
        }
    }

    @Test("round-trips binary payloads with BRV1 magic, random nonces, and zero plaintext leakage")
    func binaryRoundTripAndNonceUniqueness() throws {
        let cipher = LocalStoreCipher.ephemeral()
        let secret = Data("Sensitive quarterly roadmap payload — confidential".utf8)

        let sealedA = try cipher.seal(secret)
        let sealedB = try cipher.seal(secret)

        #expect(LocalStoreCipher.isEncrypted(sealedA))
        #expect(LocalStoreCipher.isEncrypted(sealedB))
        #expect(!LocalStoreCipher.isEncrypted(secret))
        #expect(sealedA.starts(with: LocalStoreCipher.binaryMagic))
        #expect(sealedA != sealedB)

        // 4-byte BRV1 header followed by 12-byte random AES-GCM nonce.
        let nonceA = sealedA.subdata(in: 4 ..< 16)
        let nonceB = sealedB.subdata(in: 4 ..< 16)
        #expect(nonceA != nonceB)

        #expect(sealedA.range(of: Data("Sensitive quarterly".utf8)) == nil)
        #expect(sealedA.range(of: Data("confidential".utf8)) == nil)

        #expect(try cipher.open(sealedA) == secret)
        #expect(try cipher.open(sealedB) == secret)
    }

    @Test("round-trips empty payloads and payloads that begin with BRV1 magic")
    func edgePayloadsRoundTrip() throws {
        let cipher = LocalStoreCipher.ephemeral()

        let emptySealed = try cipher.seal(Data())
        #expect(LocalStoreCipher.isEncrypted(emptySealed))
        #expect(emptySealed.count == 4 + 12 + 16)
        #expect(try cipher.open(emptySealed) == Data())

        let prefixedPlaintext = Data("BRV1-literal-user-attachment-bytes".utf8)
        let prefixedSealed = try cipher.seal(prefixedPlaintext)
        #expect(prefixedSealed != prefixedPlaintext)
        #expect(try cipher.open(prefixedSealed) == prefixedPlaintext)

        let emptyStringSealed = try cipher.sealString("")
        #expect(LocalStoreCipher.isEncryptedString(emptyStringSealed))
        #expect(try cipher.openString(emptyStringSealed) == "")

        let prefixedString = "BRV1:literal-user-subject"
        let prefixedStringSealed = try cipher.sealString(prefixedString)
        #expect(prefixedStringSealed != prefixedString)
        #expect(try cipher.openString(prefixedStringSealed) == prefixedString)
    }

    @Test("round-trips string payloads with BRV1: prefix and distinct random nonces")
    func stringRoundTripAndNonceUniqueness() throws {
        let cipher = LocalStoreCipher.ephemeral()
        let secret = "Hemmelig møteplan — Q4 oppkjøp"

        let sealedA = try cipher.sealString(secret)
        let sealedB = try cipher.sealString(secret)

        #expect(LocalStoreCipher.isEncryptedString(sealedA))
        #expect(LocalStoreCipher.isEncryptedString(sealedB))
        #expect(!LocalStoreCipher.isEncryptedString(secret))
        #expect(sealedA != sealedB)
        #expect(!sealedA.contains("Hemmelig"))
        #expect(!sealedA.contains("oppkjøp"))

        #expect(try cipher.openString(sealedA) == secret)
        #expect(try cipher.openString(sealedB) == secret)
    }

    @Test("passes legacy plaintext binary and string rows through unchanged")
    func legacyPlaintextPassthrough() throws {
        let cipher = LocalStoreCipher.ephemeral()
        let legacyJSON = Data(#"{"id":"INBOX:1","subject":"Legacy row"}"#.utf8)
        let legacyText = "Legacy unencrypted RFC 5322 raw source"

        #expect(!LocalStoreCipher.isEncrypted(legacyJSON))
        #expect(try cipher.open(legacyJSON) == legacyJSON)

        #expect(!LocalStoreCipher.isEncryptedString(legacyText))
        #expect(try cipher.openString(legacyText) == legacyText)
    }

    @Test("fails closed on wrong key, tampered ciphertext, tampered tag, and truncated envelopes")
    func failClosedOnWrongKeyAndTampering() throws {
        let writer = LocalStoreCipher.ephemeral()
        let wrongReader = LocalStoreCipher.ephemeral()

        let sealed = try writer.seal(Data("Top secret mail body".utf8))
        #expect(throws: LocalStoreCipherError.decryptionFailed) {
            _ = try wrongReader.open(sealed)
        }

        // Flip a ciphertext byte (right after 4-byte magic + 12-byte nonce).
        var tamperedCiphertext = sealed
        tamperedCiphertext[16] ^= 0xFF
        #expect(throws: LocalStoreCipherError.decryptionFailed) {
            _ = try writer.open(tamperedCiphertext)
        }

        // Flip the final GCM authentication tag byte.
        var tamperedTag = sealed
        tamperedTag[tamperedTag.count - 1] ^= 0x01
        #expect(throws: LocalStoreCipherError.decryptionFailed) {
            _ = try writer.open(tamperedTag)
        }

        // Truncated BRV1 binary envelope.
        let truncated = Data("BRV1short".utf8)
        #expect(throws: LocalStoreCipherError.malformedEnvelope) {
            _ = try writer.open(truncated)
        }

        // String envelope fail-closed checks.
        let sealedString = try writer.sealString("Secret text")
        #expect(throws: LocalStoreCipherError.decryptionFailed) {
            _ = try wrongReader.openString(sealedString)
        }
        #expect(throws: LocalStoreCipherError.malformedEnvelope) {
            _ = try writer.openString("BRV1:not-valid-base64!!!")
        }
        #expect(throws: LocalStoreCipherError.malformedEnvelope) {
            _ = try writer.openString("BRV1:" + Data("tiny".utf8).base64EncodedString())
        }
        #expect(throws: LocalStoreCipherError.malformedEnvelope) {
            _ = try writer.openString("BRV1:")
        }

        // Non-UTF-8 decrypted bytes in string envelope fail closed.
        let nonUTF8 = try writer.seal(Data([0xFF, 0xFE, 0xFD]))
        let nonUTF8StringEnvelope = LocalStoreCipher.stringPrefix + nonUTF8.dropFirst(4).base64EncodedString()
        #expect(throws: LocalStoreCipherError.malformedEnvelope) {
            _ = try writer.openString(nonUTF8StringEnvelope)
        }
    }

    @Test("rejects invalid key lengths and propagates key provider failures")
    func keyValidationAndProviderFailurePropagation() throws {
        #expect(throws: LocalStoreCipherError.invalidKeyLength(expected: 32, actual: 16)) {
            _ = try LocalStoreCipher(rawKeyData: Data(repeating: 0xAA, count: 16))
        }
        #expect(throws: LocalStoreCipherError.invalidKeyLength(expected: 32, actual: 16)) {
            _ = try LocalStoreCipher(key: SymmetricKey(size: .bits128))
        }

        let failingCipher = LocalStoreCipher(keyProvider: FailingKeyProvider(status: errSecInteractionNotAllowed))
        #expect(throws: LocalStoreCipherError.keychain(status: errSecInteractionNotAllowed)) {
            _ = try failingCipher.seal(Data("hello".utf8))
        }
        let validSealed = try LocalStoreCipher.ephemeral().seal(Data("hello".utf8))
        #expect(throws: LocalStoreCipherError.keychain(status: errSecInteractionNotAllowed)) {
            _ = try failingCipher.open(validSealed)
        }
    }

    @Test("KeychainLocalStoreKeyProvider defaults match platform service names")
    func keychainDefaultIdentifiers() {
        #if os(iOS)
        #expect(KeychainLocalStoreKeyProvider.defaultService == "eu.brevmail.brev.ios")
        #else
        #expect(KeychainLocalStoreKeyProvider.defaultService == "eu.brevmail.brev")
        #endif
        #expect(KeychainLocalStoreKeyProvider.defaultAccount == "local-store-encryption-key-v1")
    }

    @Test("defaultForDiskStore uses persistent device Keychain outside test harnesses")
    func defaultForDiskStoreSelection() {
        let production = LocalStoreCipher.defaultForDiskStore(
            environment: [:],
            processName: "Brev",
            arguments: ["/Applications/Brev.app/Contents/MacOS/Brev"]
        )
        #expect(production.usesDeviceKeychain)

        let cliTool = LocalStoreCipher.defaultForDiskStore(
            environment: [:],
            processName: "brev-helper",
            arguments: ["/usr/local/bin/brev-helper"]
        )
        #expect(cliTool.usesDeviceKeychain)

        let xcTestEnv = LocalStoreCipher.defaultForDiskStore(
            environment: ["XCTestConfigurationFilePath": "/tmp/run.xctestconfiguration"],
            processName: "Brev",
            arguments: ["/Applications/Brev.app/Contents/MacOS/Brev"]
        )
        #expect(!xcTestEnv.usesDeviceKeychain)

        let xcSessionEnv = LocalStoreCipher.defaultForDiskStore(
            environment: ["XCTestSessionIdentifier": "session-1"],
            processName: "Brev",
            arguments: ["/Applications/Brev.app/Contents/MacOS/Brev"]
        )
        #expect(!xcSessionEnv.usesDeviceKeychain)

        let swiftTestingHelper = LocalStoreCipher.defaultForDiskStore(
            environment: [:],
            processName: "swiftpm-testing-helper",
            arguments: ["/usr/bin/swiftpm-testing-helper"]
        )
        #expect(!swiftTestingHelper.usesDeviceKeychain)

        let xcTestProcess = LocalStoreCipher.defaultForDiskStore(
            environment: [:],
            processName: "xctest",
            arguments: ["/usr/bin/xctest"]
        )
        #expect(!xcTestProcess.usesDeviceKeychain)

        // Live test runner resolves to process-ephemeral without touching the host Keychain.
        #expect(!LocalStoreCipher.defaultForDiskStore().usesDeviceKeychain)
    }
}
