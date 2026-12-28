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

#if os(iOS)
import BrevAI
import BrevBackend
@testable import BrevSettings
import SwiftUI
import Testing

/// The pages behind the main ones and the AI page with something on it, all with sample content.
extension SettingsFormSnapshotTests {
    /// A page and how much room its content needs.
    struct Subpage: Sendable, CustomTestStringConvertible {
        let name: String
        let place: SettingsSubpage
        let height: CGFloat
        /// The search result that led here, which opens the rows it is in.
        let row: String?
        /// Whether the page loads everything anew each time it appears.
        let startsOver: Bool

        var testDescription: String { name }

        init(
            _ name: String, _ place: SettingsSubpage, _ height: CGFloat = 812, row: String? = nil, startsOver: Bool = false
        ) {
            self.name = name
            self.place = place
            self.height = height
            self.row = row
            self.startsOver = startsOver
        }
    }

    @Test("a page behind another keeps the theme and leads back", arguments: [
        Subpage("account", .account("personal"), 1300),
        Subpage("auto-reply", .autoReply("personal"), 1100),
        Subpage("folders", .folders("personal"), 1300),
        Subpage("appearance-details", .appearanceDetails, 1300),
        Subpage("sidebar-folders", .sidebarFolders),
        Subpage("smart-views", .smartViews, 1100),
        Subpage("signatures", .signatures, 900),
        Subpage("templates", .templates),
        Subpage("writing-details", .writingDetails),
        Subpage("notification-accounts", .notificationAccounts),
        Subpage("mail-rules", .mailRules, 1000, startsOver: true),
        Subpage("follow-ups", .followUps),
        Subpage("vip-senders", .vipSenders),
        Subpage("trusted-senders", .trustedSenders),
        Subpage("blocked-senders", .blockedSenders),
        Subpage("sender-images", .senderImages),
        Subpage("encryption", .encryption, 1300),
        Subpage("encryption-details", .encryption, 2000, row: SecuritySection.certificatesTitle),
        Subpage("export-mail", .exportMail, startsOver: true),
        Subpage("backup", .backup),
        Subpage("storage-details", .storageDetails, 1300),
        Subpage("about", .about, 900)
    ])
    func subpage(_ page: Subpage) async throws {
        let sample = try SettingsFixture()
        defer { sample.cleanUp() }
        try await sample.fillServer()
        try await loadedSnapshot(
            sample.settings(at: SettingsPlace(page.place), theme: .brevPaper, row: page.row), "subpage-" + page.name,
            height: page.height, startsOver: page.startsOver
        )
    }

    @Test("a rule has the same form on this device and on the server, and a template has its own")
    func editors() async throws {
        let rule = ServerRule(
            id: "1", name: "Receipts", isEnabled: true,
            conditions: [.senderContains("shop@example.org"), .hasAttachment],
            actions: [.moveToFolder(id: "receipts"), .markRead]
        )
        let local = LocalRuleEditorSheet(
            draft: RuleEditorDraft(rule: rule), loadFolders: { SettingsFixture.folders }, onSave: { _ in }, onClose: {}
        )
        try await loadedSnapshot(local, "rule-local", height: 900)
        let server = ServerRuleEditorView(
            draft: .newServerRule(), backend: MockBackend(), onSave: { _ in }, onClose: {}
        )
        try await loadedSnapshot(server, "rule-server", height: 812)
        let template = TemplateEditorView(
            template: MessageTemplate(name: "Meeting", body: "Can we meet on Thursday?", subject: "Meeting"),
            accounts: SettingsFixture.accounts, onSave: { _ in }, onClose: {}
        )
        try await loadedSnapshot(template, "template", height: 812)
    }

    enum AssistantPage: String, CaseIterable {
        case inUse = "in-use", accounts, memory, add, key, edit, fact
    }

    @Test("the assistant in use stands out, and a form says where text goes", arguments: AssistantPage.allCases)
    func assistants(_ page: AssistantPage) async throws {
        let sample = try SettingsFixture()
        defer { sample.cleanUp() }
        let view = NavigationStack {
            content(of: page, sample)
                .navigationBarTitleDisplayMode(.inline)
        }
        .environment(SettingsNavigationState(selected: .aiWriter))
        .defaultAppStorage(sample.store.defaults)
        try await loadedSnapshot(view, "ai-" + page.rawValue, height: page == .inUse ? 1100 : 812)
    }

    @ViewBuilder
    private func content(of page: AssistantPage, _ sample: SettingsFixture) -> some View {
        let model = sample.assistants()
        switch page {
        case .inUse:
            AISection(model: model, settingsStore: sample.store, memoryController: sample.memory)
                .navigationTitle(SettingsPage.ai.title)
        case .accounts:
            AIAccountsSection(model: model, accounts: SettingsFixture.accounts)
                .navigationTitle(SettingsSubpage.aiAccounts.title)
        case .memory:
            AIMemorySection(controller: sample.memory)
                .navigationTitle(SettingsSubpage.aiMemory.title)
        case .add: AddAssistantSheet(model: model, isPushed: true) {}
        case .key: AIProviderEditor(kind: .anthropic, assistants: model, isPushed: true, back: {}, close: {})
        case .edit: AIProviderEditor(id: SettingsFixture.anthropic.id, assistants: model, isPushed: true) {}
        case .fact: AIMemoryFactForm(fact: EditedFact(), isPushed: true, close: {}, save: { _ in })
        }
    }
}
#endif
