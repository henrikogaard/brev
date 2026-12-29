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

@testable import BrevAI
import Foundation
import Testing

@Suite("What people read when AI fails")
struct AIErrorTextTests {
    @Test("Each failure has one plain text, without words from the service's protocol", arguments: [
        (AIBackendError.networkError("The request timed out."), "The request timed out."),
        (AIBackendError.networkError(""), "Couldn't connect to the AI service."),
        (AIBackendError.serverError(statusCode: 502, message: ""), "The AI service answered with an error (502)."),
        (
            AIBackendError.serverError(statusCode: 400, message: "Bad request"),
            "The AI service answered with an error (400): Bad request"
        ),
        (
            AIBackendError.serverError(statusCode: 200, message: "Quota exceeded"),
            "The AI service reported a problem: Quota exceeded"
        ),
        (
            AIBackendError.answerCutOff(detail: "finish_reason: length"),
            "The AI service stopped before the answer was finished. Try again."
        ),
        (
            AIBackendError.credentialRejected,
            "The AI service didn't accept your key or sign-in. Check it in Settings → AI."
        ),
        (
            AIBackendError.signInExpired,
            "The ChatGPT sign-in no longer works. Sign in again in Settings → AI."
        ),
    ] as [(AIBackendError, String)])
    func text(error: AIBackendError, expected: String) {
        #expect(error.localizedDescription == expected)
    }

    @Test("An assistant app that gives no reason still gives its code")
    func assistantAppWithoutReason() {
        #expect(ACPError.remoteError(code: -32603, message: "").localizedDescription
            == "The assistant app reported a problem (error -32603).")
    }
}
