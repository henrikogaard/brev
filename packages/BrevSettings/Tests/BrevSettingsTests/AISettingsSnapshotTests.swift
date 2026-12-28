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

#if os(macOS)
import AppKit
import BrevAI
import BrevDesign
@testable import BrevSettings
import BrevThemes
import SnapshotTesting
import SwiftUI
import Testing

/// AI in Settings on the Mac: its page, the pages behind it and the dialogs they open.
@Suite("AI settings snapshots", .serialized)
@MainActor
struct AISettingsSnapshotTests {
    // MARK: - Pages

    @Test("the AI page shows who can help, with what and what they may see", arguments: ["light", "dark"])
    func page(_ mode: String) async throws {
        let fixture = try SettingsFixture()
        defer { fixture.cleanUp() }
        let model = fixture.assistants()
        await model.refresh()
        try await snapshot(
            .init(.ai), named: mode, height: 1140, showing: "What you have asked Brev to remember",
            in: fixture, model: model
        )
    }

    @Test("with nothing to choose from, what an assistant does is off")
    func nothingFound() async throws {
        let fixture = try SettingsFixture(isEmpty: true)
        defer { fixture.cleanUp() }
        let model = fixture.assistants(clients: [], servers: [], availability: .deviceNotEligible)
        await model.refresh()
        #expect(model.isOff)
        try await snapshot(.init(.ai), named: "light", height: 740, showing: "AI is off", in: fixture, model: model)
    }

    @Test("what can't be used says why, and the one in use stays", arguments: ["light", "dark"])
    func problems(_ mode: String) async throws {
        let fixture = try SettingsFixture()
        defer { fixture.cleanUp() }
        let model = fixture.assistants(
            availability: .appleIntelligenceNotEnabled,
            startProblem: "opencode isn't signed in. Open it, sign in and try again."
        )
        await model.refresh()
        await model.use(.assistant(.client("opencode")))
        #expect(model.current == .client("codex"))
        try await snapshot(
            .init(.ai), named: mode, height: 640, showing: "opencode isn't signed in", in: fixture, model: model
        )
    }

    @Test("each account can have its own assistant")
    func accounts() async throws {
        let fixture = try SettingsFixture()
        defer { fixture.cleanUp() }
        try await snapshot(.init(.aiAccounts), named: "light", height: 210, showing: "If an assistant stops", in: fixture)
    }

    @Test("memory shows what Brev remembers, with a search field when there is much", arguments: ["light", "empty", "many"])
    func memory(_ name: String) async throws {
        let fixture = try SettingsFixture(isEmpty: name == "empty")
        defer { fixture.cleanUp() }
        if name == "many" { fixture.projectFacts = 6 }
        let text = fixture.isEmpty ? "Nothing yet" : "Kim Dahl is the contact"
        try await snapshot(.init(.aiMemory), named: name, height: name == "many" ? 790 : 430, showing: text, in: fixture)
    }

    @Test("AI apps outside Brev have a page of their own", arguments: ["light", "dark"])
    func otherApps(_ mode: String) async throws {
        let fixture = try SettingsFixture()
        defer { fixture.cleanUp() }
        try await snapshot(.init(.agentAccess), named: mode, height: 1060, showing: "archive_messages", in: fixture)
    }

    @Test("downloaded models need llama.cpp", arguments: ["light", "missing-program"])
    func details(_ name: String) async throws {
        let fixture = try SettingsFixture()
        defer { fixture.cleanUp() }
        let model = fixture.assistants(canRunDownloadedModels: name == "light")
        try await snapshot(
            .init(.aiDetails), named: name, height: 610, showing: "Downloaded models", in: fixture, model: model
        )
    }

    /// Draws a page as wide as it is in the window, without the sidebar.
    private func snapshot(
        _ place: SettingsPlace, named name: String, height: CGFloat, showing text: String,
        in fixture: SettingsFixture, model: AIAssistantsModel? = nil, testName: String = #function
    ) async throws {
        let image = try await fixture.picture(
            of: place, theme: name == "dark" ? .brevMonoDark : .brevMonoLight, model: model, height: height, showing: text
        )
        LoadedSettingsImage.assert(image, named: name, testName: testName)
    }

    // MARK: - Dialogs

    /// What the AI page can open.
    enum Dialog: String, CaseIterable, Sendable {
        case add, connector, key, signIn, ownService, modelServer, edit, fact

        /// Something the dialog only shows once it has loaded.
        var text: String {
            switch self {
            case .add: "Without internet"
            case .connector: "226 MB"
            case .key, .ownService: "Kept in the keychain"
            case .signIn: "OpenRouter"
            case .modelServer: "Ollama"
            case .edit: "Remove"
            case .fact: "For example"
            }
        }
    }

    @Test("dialogs say where text goes before anything is entered", arguments: Dialog.allCases, ["light", "dark"])
    func dialog(_ dialog: Dialog, _ mode: String) async throws {
        let fixture = try SettingsFixture()
        defer { fixture.cleanUp() }
        let image = try await LoadedSettingsImage.capture(
            SettingsFixture.host(
                content(of: dialog, model: fixture.assistants()), theme: mode == "dark" ? .brevMonoDark : .brevMonoLight
            ),
            size: CGSize(width: 560, height: 560), showing: dialog.text
        )
        LoadedSettingsImage.assert(image, named: "\(dialog.rawValue)-\(mode)", testName: #function)
    }

    @ViewBuilder
    private func content(of dialog: Dialog, model: AIAssistantsModel) -> some View {
        switch dialog {
        case .add: AddAssistantSheet(model: model, isPushed: false) {}
        case .connector: ConnectorSheet(clientID: "claude-code", bytes: 226_018_613, model: model)
        case .key: editor(.anthropic, model)
        case .signIn: editor(.openRouter, model)
        case .ownService: editor(.customOpenAICompatible, model)
        case .modelServer: editor(.ollamaLocal, model)
        case .edit: AIProviderEditor(id: SettingsFixture.anthropic.id, assistants: model, isPushed: false) {}
        case .fact: AIMemoryFactForm(fact: EditedFact(), isPushed: false, close: {}, save: { _ in })
        }
    }

    private func editor(_ kind: AIProviderKind, _ model: AIAssistantsModel) -> some View {
        AIProviderEditor(kind: kind, assistants: model, isPushed: false, back: {}, close: {})
    }
}
#endif
