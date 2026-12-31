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
import Foundation
import Testing

@Suite("Snippet base64 runs")
struct SnippetBase64RunDecoderTests {
    @Test("only a long run is decoded, on its own or wrapped")
    func decodesRuns() {
        let text = "This is an ordinary paragraph that was sent as base64 by the mail program."
        let encoded = Data(text.utf8).base64EncodedString()
        let wrapped = String(encoded.prefix(48)) + " " + encoded.dropFirst(48)
        #expect(SnippetBase64RunDecoder.decodingBase64Runs(in: "Hi: \(encoded)") == "Hi: \(text)")
        #expect(SnippetBase64RunDecoder.decodingBase64Runs(in: wrapped) == text)
        for untouched in [
            "",
            "Short",
            String(encoded.prefix(40)),
            "Digest 0123456789abcdef0123456789abcdef in a sentence of enough length to look at."
        ] {
            #expect(SnippetBase64RunDecoder.decodingBase64Runs(in: untouched) == untouched)
        }
    }
}
