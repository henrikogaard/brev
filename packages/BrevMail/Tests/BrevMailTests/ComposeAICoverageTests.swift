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

import BrevAI
@testable import BrevMail
import Foundation
import Testing

@Suite("Compose AI v1 coverage")
struct ComposeAICoverageTests {
    @Test("turning AI on says who gets the text, or that it stays on the device")
    func consentNamesTheAssistant() {
        let cloud = AIWriterDisclosure.consentMessage(
            for: ConsentAIBackend(displayName: "Sent to: Claude Code", isOnDeviceZeroNetwork: false)
        )
        let local = AIWriterDisclosure.consentMessage(for: ConsentAIBackend(displayName: "Apple", isOnDeviceZeroNetwork: true))

        #expect(cloud.contains("sends your request and relevant mail or drafts"))
        #expect(cloud.hasSuffix("Sent to: Claude Code"))
        #expect(local.contains("on this device"))
        #expect(!local.contains("sends your request"))
        #expect(!local.contains("Apple"))
        for notice in [cloud, local] {
            #expect(notice.contains("search downloaded mail"))
            #expect(notice.contains("selection and chat history"))
            #expect(notice.contains("calendar events and tasks from other accounts"))
            #expect(notice.contains("if memory is on"))
            #expect(notice.contains("Settings → AI"))
        }
    }

    @Test("manual smoke checklist covers v1 AI writer QA")
    func manualSmokeChecklistCoversV1AIWriterQA() throws {
        let checklist = try String(contentsOf: smokeChecklistURL(), encoding: .utf8)
            .replacingOccurrences(
                of: "\\s+",
                with: " ",
                options: .regularExpression
            )
        let requiredPhrases = [
            "AI Writer is off by default",
            "Enabling AI Writer requires explicit consent",
            "provider transparency label",
            "selected-text rewrite actions",
            "AI Writer output appears in the composer preview panel",
            "says that the account has no assistant"
        ]

        for phrase in requiredPhrases {
            #expect(checklist.contains(phrase))
        }
    }

    private func smokeChecklistURL() throws -> URL {
        // Resolve from the source file first so SwiftPM/Xcode runners do not
        // need to start in the repository root. The CWD fallback keeps this
        // usable when the test source is checked out through a generated path.
        let sourceDirectory = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
        var candidates: [URL] = []
        var directory = sourceDirectory
        for _ in 0 ..< 7 {
            candidates.append(
                directory
                    .appendingPathComponent("docs")
                    .appendingPathComponent("qa")
                    .appendingPathComponent("desktop-smoke.md")
            )
            directory.deleteLastPathComponent()
        }

        directory = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        for _ in 0 ..< 7 {
            candidates.append(
                directory
                    .appendingPathComponent("docs")
                    .appendingPathComponent("qa")
                    .appendingPathComponent("desktop-smoke.md")
            )
            directory.deleteLastPathComponent()
        }

        for candidate in candidates where FileManager.default.fileExists(atPath: candidate.path) {
            return candidate
        }
        throw SmokeChecklistError.notFound
    }

    private enum SmokeChecklistError: Error {
        case notFound
    }
}

private struct ConsentAIBackend: AIBackend {
    let identifier = "test"
    let displayName: String
    var transparencyLabel: String { displayName }
    let isOnDeviceZeroNetwork: Bool

    func generateReply(to _: [AIMessage], instruction _: String?) async throws -> AIResponse { throw AIBackendError.notEnabled }
    func shortcut(_: AIShortcutAction, on _: String) async throws -> AIResponse { throw AIBackendError.notEnabled }
}
