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
@testable import BrevMail
import Testing

@Suite("Signature and encryption notice")
struct MessageSecurityNoticeTests {
    private func notice(_ state: MessageSecurityState) -> MessageSecurityNotice.Presentation? {
        MessageSecurityNotice.Presentation(state)
    }

    @Test("an ordinary message gets no notice")
    func ordinaryMessagesGetNoNotice() {
        #expect(notice(.none) == nil)
        #expect(notice(.signed(state: .unsigned)) == nil)
    }

    @Test("a good signature names who signed, without a warning")
    func goodSignaturesNameTheSigner() {
        let signed = notice(.signed(state: .verified(signer: "Ada")))
        #expect(signed?.title == "Signed by Ada")
        #expect(signed?.detail == nil)
        #expect(signed?.tone == .info)

        let decrypted = notice(.decrypted(signatureState: .verified(signer: "Ada")))
        #expect(decrypted?.title == "This message was encrypted")
        #expect(decrypted?.detail == "Signed by Ada")
    }

    @Test("a broken signature warns, one Brev can't check does not")
    func brokenSignaturesWarn() {
        #expect(notice(.signed(state: .failed(reason: "digest mismatch")))?.tone == .warning)
        #expect(notice(.decrypted(signatureState: .failed(reason: "digest mismatch")))?.tone == .warning)
        #expect(notice(.signed(state: .unverified(reason: "unknown issuer")))?.tone == .info)
    }

    @Test("a message Brev can't open says where to read it, without the technical reason")
    func unreadableMessagesSayWhereToReadThem() {
        for state in [MessageSecurityState.encrypted, .decryptionFailed(reason: "errSecItemNotFound")] {
            let notice = notice(state)
            #expect(notice?.tone == .warning)
            #expect(notice?.detail?.contains("certificate") == true)
            #expect(notice?.detail?.contains("errSec") == false)
        }
    }
}
