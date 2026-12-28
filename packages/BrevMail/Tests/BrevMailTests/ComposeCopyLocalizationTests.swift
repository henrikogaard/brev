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
import Foundation
import Testing

/// Compose copy that native QA on #279 found in English inside the Norwegian UI.
/// Keys are the runtime keys: a source `\n` is a real line break.
@Suite("Compose copy localization")
struct ComposeCopyLocalizationTests {
    private static let keys = [
        "Send without attachment?",
        "Send to external recipients?",
        "Send to external recipients without an attachment?",
        "This draft mentions an attachment, but no file is attached.",
        "Some recipients are outside this account's email domain.",
        "Display text",
        "Cc/Bcc",
        "Save the current message as a template\nto reuse it in future conversations.",
        "Your last draft couldn't be reopened here. Any saved copy is still in Drafts.",
        "Remind Me If No Reply in 3 Days",
        "Quoted message preserved",
        "Kept intact when saving or sending",
        "Show quoted message",
        "Hide quoted message",
        "Strikethrough",
        "Heading",
        "Heading 1",
        "Heading 2",
        "Heading 3",
        "Inline Code",
        "Code Block",
        "Insert Table",
        "Heading 1",
        "Heading 2",
        "Cell 1",
        "Cell 2",
        "Only PNG, JPEG, GIF, and WebP images can be inserted inline.",
        "That image exceeds the inline image size limit.",
        // Draft restoration refusals and status (#278).
        "Restoring draft…",
        "Brev kept this draft from last time.",
        "Not sent. You left Brev before Undo Send ended, so this is now a draft.",
        "Brev couldn't open the saved draft. Close this window to leave it as it is.",
        "This draft's formatting cannot be restored safely in the current editor mode. "
            + "Close this window to leave the original unchanged.",
        "This draft has pictures in the text that Brev can't open for editing yet. The draft is unchanged.",
        "The attachments in this draft aren't on this device, so Brev can't open it for editing. The draft is unchanged.",
        // Accessibility labels and row actions audited in Norwegian UI (#281).
        "Message body",
        "Open"
    ]

    @Test("compose copy has a Norwegian translation", arguments: keys)
    func norwegian(key: String) throws {
        let strings = try LocalizationCatalogTestSupport.loadCatalogStrings()
        let entry = try #require(strings[key] as? [String: Any], "missing catalog key: \(key)")
        let nb = (entry["localizations"] as? [String: Any])?["nb"] as? [String: Any]
        let value = (nb?["stringUnit"] as? [String: Any])?["value"] as? String
        #expect(value?.isEmpty == false)
        #expect(value != key)
    }
}
