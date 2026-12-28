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

@testable import BrevMail
import Testing

@Suite("ComposeSecurityPresentation")
struct ComposeSecurityPresentationTests {
    @Test("missing key warning prefers signing warning first")
    func missingKeyWarningPrefersSigningWarningFirst() {
        #expect(ComposeSecurityPresentation.missingKeyWarning(
            isSigningEnabled: true,
            hasTrustedSigningIdentity: false,
            isEncryptionEnabled: true,
            hasTrustedEncryptionIdentity: false
        ) == "You have no certificate to sign with. Add yours in Settings → Privacy, or turn off signing.")
    }

    @Test("missing key warning reports encryption warning when signing is satisfied")
    func missingKeyWarningReportsEncryptionWarning() {
        #expect(ComposeSecurityPresentation.missingKeyWarning(
            isSigningEnabled: true,
            hasTrustedSigningIdentity: true,
            isEncryptionEnabled: true,
            hasTrustedEncryptionIdentity: false
        ) == "You have no certificates to encrypt with. Add them in Settings → Privacy, or turn off encryption.")
    }

    @Test("missing key warning is nil when required identities exist")
    func missingKeyWarningIsNilWhenIdentitiesExist() {
        #expect(ComposeSecurityPresentation.missingKeyWarning(
            isSigningEnabled: true,
            hasTrustedSigningIdentity: true,
            isEncryptionEnabled: true,
            hasTrustedEncryptionIdentity: true
        ) == nil)
    }
}
