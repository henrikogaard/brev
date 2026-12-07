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

@Suite("PushWatchManaging & PushDeviceTokenStore")
struct PushWatchManagingTests {
    @Test("GmailPubSubTopicValidator accepts canonical topic paths and rejects invalid values")
    func validatesGmailPubSubTopics() throws {
        let valid = try GmailPubSubTopicValidator.validate("  projects/brev-push-prod/topics/gmail-wakes  ")
        #expect(valid == "projects/brev-push-prod/topics/gmail-wakes")

        for invalid in [
            "",
            "gmail-wakes",
            "https://pubsub.googleapis.com/projects/brev-push-prod/topics/gmail-wakes",
            "projects/a/topics/ok",
            "projects/UPPER/topics/gmail-wakes",
            "projects/brev-push-prod/subscriptions/sub-1",
            "projects/brev-push-prod/topics/1starts-with-digit",
            "projects/brev-push-prod/topics/has space",
            "projects/brev-push-prod/topics/topic?key=secret"
        ] {
            #expect(throws: GmailPubSubTopicValidationError.invalidFormat) {
                _ = try GmailPubSubTopicValidator.validate(invalid)
            }
        }
    }

    @Test("PushWatchRenewalPolicy renews within 24 hours of Gmail 7-day expiry")
    func renewsBeforeExpiry() {
        let now = Date(timeIntervalSince1970: 1_760_000_000)
        #expect(PushWatchRenewalPolicy.shouldRenew(expiresAt: nil, now: now))
        #expect(!PushWatchRenewalPolicy.shouldRenew(
            expiresAt: now.addingTimeInterval(3 * 24 * 60 * 60),
            now: now
        ))
        #expect(PushWatchRenewalPolicy.shouldRenew(
            expiresAt: now.addingTimeInterval(23 * 60 * 60),
            now: now
        ))
        #expect(PushWatchRenewalPolicy.shouldRenew(
            expiresAt: now.addingTimeInterval(-60),
            now: now
        ))
    }

    @Test("PushDeviceTokenStore hex-encodes raw device bytes and clears cleanly")
    func deviceTokenStoreLifecycle() {
        let store = PushDeviceTokenStore()
        #expect(store.currentTokenHex == nil)
        #expect(store.lastRegistrationError == nil)

        store.recordRegistrationFailure("Simulator does not support remote push")
        #expect(store.lastRegistrationError == "Simulator does not support remote push")

        store.update(deviceTokenData: Data([0xDE, 0xAD, 0xBE, 0xEF, 0x01, 0x0A]))
        #expect(store.currentTokenHex == "deadbeef010a")
        #expect(store.lastRegistrationError == nil)

        store.clear()
        #expect(store.currentTokenHex == nil)
        #expect(store.lastRegistrationError == nil)
    }
}
