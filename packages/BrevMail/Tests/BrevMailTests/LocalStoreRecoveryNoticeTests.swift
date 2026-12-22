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

@Suite("Local store recovery notice")
struct LocalStoreRecoveryNoticeTests {
    @Test("the notice names each account and what it lost")
    func namesLosses() {
        let message = LocalStoreRecoveryNotice.message(for: [
            LocalStoreRecoveryLoss(accountName: "writer@example.test", localDrafts: 2, scheduledSends: 1),
            LocalStoreRecoveryLoss(accountName: "other@example.test", savedDrafts: 3)
        ])
        let lines = message.split(separator: "\n")
        #expect(lines.count == 3)
        #expect(lines[1].hasPrefix("writer@example.test: "))
        #expect(lines[1].contains("2") && lines[1].contains("1"))
        #expect(lines[2].hasPrefix("other@example.test: "))
        #expect(lines[2].contains("3") && !lines[2].contains("0"))
    }

    @Test("the notice is translated to Norwegian", arguments: [
        "The encryption key for mail saved on this device was missing. This can happen after restoring a backup. "
            + "Your mail is downloaded again, but some items could not be fully restored.",
        "Drafts stored only on this device: %lld.",
        "Saved drafts that may lack your latest changes: %lld.",
        "Scheduled messages that will not be sent: %lld."
    ])
    func translated(key: String) throws {
        let entry = try #require(LocalizationCatalogTestSupport.loadCatalogStrings()[key] as? [String: Any])
        let localizations = entry["localizations"] as? [String: Any]
        let unit = (localizations?["nb"] as? [String: Any])?["stringUnit"] as? [String: Any]
        let value = try #require(unit?["value"] as? String)
        #expect(!value.isEmpty && value != key)
        #expect(value.contains("%lld") == key.contains("%lld"))
    }
}
