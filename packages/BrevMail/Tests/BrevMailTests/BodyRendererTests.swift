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
import BrevCrypto
@testable import BrevMail
import Foundation
import Testing

@Suite("BodyRenderer")
struct BodyRendererTests {
    @Test("privacy controls follow the rendered document after inline HTML replacement")
    func updatesAnalysisWithDocument() async {
        let renderer = BodyRenderer()
        let html = #"<img src="https://mailtrack.io/open.gif" width="1" height="1">"#
        let original = await renderer.render(MessageBody(messageID: "privacy", html: html))
        #expect(original.htmlAnalysis.assets.hosts == ["mailtrack.io"])
        #expect(original.htmlAnalysis.trackerCount == 1)
        let replaced = await renderer.replacingHTML(in: original, with: "<p>Local</p>")
        #expect(replaced.htmlAnalysis.assets == .empty)
        #expect(replaced.htmlAnalysis.trackerCount == 0)
    }

    @Test("conversation card receives authentication from the original message")
    func preservesAuthenticationHeader() async {
        let original = "mx.example; dmarc=fail header.from=example.org"
        let body = MessageBody(messageID: "auth", authenticationResults: original)
        let rendered = await BodyRenderer().render(body)
        #expect(rendered.authenticationResults == original)
        let enriched = rendered.replacingHTML("<p>Inline attachment resolved</p>")
        #expect(enriched.html != rendered.html)
        #expect(enriched.authenticationResults == original)
    }

    @Test("default renderer surfaces encrypted state from crypto processor")
    func defaultRendererSurfacesEncryptedState() async {
        let renderer = BodyRenderer()
        let body = MessageBody(
            messageID: "m-1",
            attachments: [
                Attachment(
                    id: "encrypted",
                    name: "smime.p7m",
                    mimeType: "application/pkcs7-mime",
                    sizeBytes: 42
                )
            ]
        )

        let rendered = await renderer.render(body)
        #expect(rendered.securityState == .encrypted)
    }

    @Test("fixture directive surfaces decrypted signature state")
    func fixtureDirectiveSurfacesDecryptedState() async {
        let renderer = BodyRenderer(
            cryptoProcessor: BrevCryptoProcessor(fixtureDirectivesEnabledForTesting: true)
        )
        let plaintext = Data("hello".utf8).base64EncodedString()
        let body = MessageBody(
            messageID: "m-2",
            plainText: """
            [[BREV_CRYPTO:state=decrypted;signature=verified;signer=Alice;plaintext_base64=\(plaintext)]]
            """
        )

        let rendered = await renderer.render(body)
        #expect(rendered.securityState == .decrypted(signatureState: .verified(signer: "Alice")))
        #expect(rendered.plainText == "hello")
    }
}
