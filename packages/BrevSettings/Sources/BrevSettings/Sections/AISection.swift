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
import BrevDesign
import SwiftUI

/// What the AI page shows on top of itself.
enum AISheet: Hashable, Identifiable {
    /// Everything else that can be added.
    case add
    /// A provider that is set up already.
    case provider(AIProviderID)
    #if os(macOS)
    /// The connector an app on this Mac needs, and its size.
    case connector(clientID: String, bytes: Int64)
    #endif

    var id: Self { self }
}

/// Who helps with mail, what they help with and what they may see.
struct AISection: View {
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    let model: AIAssistantsModel
    let settingsStore: SettingsPersistenceStore
    /// Nil in sessions without a memory.
    var memoryController: AgentMemorySettingsController?
    @State private var sheet: AISheet?
    @State private var memory: AgentMemorySettingsSnapshot?
    @State private var removal: AIAssistantsModel.Entry?
    #if os(macOS)
    @State private var isOpenToOtherApps = false
    #endif

    var body: some View {
        SectionScaffold(title: SettingsPage.ai.title) {
            SettingsGroupStack {
                assistants
                helpsWith
                maySee
                #if os(macOS)
                more
                #endif
                SettingsFootnote(String(
                    localized: "Brev sends text only when you ask it to, and only to the one you have chosen.",
                    bundle: .module
                ), endsPage: true)
            }
        }
        .settingsForm(item: $sheet) { sheet, isPushed in
            switch sheet {
            case .add: AddAssistantSheet(model: model, isPushed: isPushed) { self.sheet = nil }
            case .provider(let id): AIProviderEditor(id: id, assistants: model, isPushed: isPushed) { self.sheet = nil }
            #if os(macOS)
            case .connector(let clientID, let bytes): ConnectorSheet(clientID: clientID, bytes: bytes, model: model)
            #endif
            }
        }
        .modifier(AIProviderRemovalQuestion(
            name: removal?.name ?? "",
            isPresented: Binding(get: { removal != nil }, set: { if !$0 { removal = nil } }),
            remove: { [removal] in remove(removal) }
        ))
        .onAppear(perform: load)
        .task(id: scenePhase) {
            // Someone may have been in another app to install one or to sign in.
            guard scenePhase == .active else { return }
            load()
            await model.refresh()
        }
        .task { memory = await memoryController?.load() }
    }

    private func load() {
        model.load()
        #if os(macOS)
        isOpenToOtherApps = AgentAccessSettings.load(from: settingsStore.defaults).isEnabled
        #endif
    }

    // MARK: - Assistants

    private var assistants: some View {
        SettingsListGroup(
            title: Self.assistantsTitle,
            note: settingsText(mac: String(localized: "Found on this Mac", bundle: .module), phone: "")
        ) {
            rows
        } actions: {
            SettingsButton(
                String(localized: "Add Another…", bundle: .module), systemImage: SettingsButton.addSymbol
            ) { sheet = .add }
        }
    }

    static let assistantsTitle = String(localized: "Assistant", bundle: .module)

    private var rows: some View {
        ForEach(model.entries) { entry in
            AIAssistantRow(
                entry: entry,
                isInUse: model.isInUse(entry),
                isBusy: model.busyID == entry.id,
                problem: model.problem?.id == entry.id ? model.problem?.message : nil,
                signInCommand: model.problem?.id == entry.id ? model.problem?.signInCommand : nil,
                actions: actions(for: entry),
                choose: { choose(entry) }
            )
            .disabled(model.busyID != nil && model.busyID != entry.id)
        }
    }

    private func choose(_ entry: AIAssistantsModel.Entry) {
        switch (entry.state, entry.id) {
        case (.needsNode, _):
            if let website = URL(string: "https://nodejs.org") { openURL(website) }
        #if os(macOS)
        case (.needsConnector(let bytes), .assistant(.client(let clientID))):
            sheet = .connector(clientID: clientID, bytes: bytes)
        #endif
        default:
            Task { await model.use(entry.id) }
        }
    }

    private func actions(for entry: AIAssistantsModel.Entry) -> [AIAssistantRow.Action] {
        guard case .assistant(let assistant) = entry.id, assistant != AIAssistantsModel.appleIntelligence else { return [] }
        switch assistant {
        case .provider(let id):
            let isEditable = model.providers.first { $0.id == id }?.kind.isOnDevice == false
            return (isEditable ? [
                .init(title: String(localized: "Edit", bundle: .module).askingFirst) { sheet = .provider(id) }
            ] :
                [])
                +
                [.init(title: String(localized: "Remove", bundle: .module).askingFirst, isDestructive: true) {
                    removal = entry
                }]
        case .client(let clientID):
            #if os(macOS)
            var actions: [AIAssistantRow.Action] = []
            if model.isInUse(entry), entry.state == .ready {
                actions.append(.init(title: String(localized: "Check Connection", bundle: .module)) {
                    Task { await model.use(entry.id) }
                })
            }
            if entry.hasConnector {
                actions.append(.init(title: String(localized: "Remove Connector", bundle: .module), isDestructive: true) {
                    Task { await model.removeConnector(for: clientID) }
                })
            }
            return actions
            #else
            return []
            #endif
        }
    }

    private func remove(_ entry: AIAssistantsModel.Entry?) {
        guard case .assistant(.provider(let id)) = entry?.id else { return }
        Task { try? await model.removeProvider(id) }
    }

    // MARK: - What it does and sees

    static let draftingTitle = String(localized: "Write and improve drafts", bundle: .module)
    static let summariesTitle = String(localized: "Summaries and priority", bundle: .module)
    static let calendarTitle = String(localized: "Calendar in summaries", bundle: .module)
    static let styleTitle = String(localized: "My writing style", bundle: .module)

    private var helpsWith: some View {
        SettingsGroup(
            title: String(localized: "Helps with", bundle: .module),
            subtitle: settingsPhoneNote(String(
                localized: "Summaries and priority work only with AI that runs on this device.", bundle: .module
            ))
        ) {
            SettingsToggleRow(
                title: Self.draftingTitle,
                isOn: setting(\.isDraftingEnabled),
                isEnabled: !model.isOff
            )
            SettingsToggleRow(
                title: Self.summariesTitle,
                subtitle: settingsText(
                    mac: String(localized: "Only with AI that runs on this Mac", bundle: .module),
                    phone: String(localized: "Only with AI that runs on this device", bundle: .module)
                ),
                isOn: setting(\.proactiveOnDeviceTriageEnabled, isPossible: model.canSummarize),
                isEnabled: model.canSummarize
            )
        }
    }

    private var maySee: some View {
        SettingsGroup(
            title: String(localized: "May see", bundle: .module),
            subtitle: settingsPhoneNote(String(
                localized: "Summaries see only meetings that belong to the conversation, and whether the time is free. Your writing style is up to three short excerpts of your earlier mail to the same recipients, with private details removed.",
                bundle: .module
            ))
        ) {
            SettingsNavigationRow(
                SettingsSubpage.aiAccounts.title,
                subtitle: hasExceptions ? String(localized: "Some have their own assistant", bundle: .module) : "",
                value: accountsValue,
                to: .aiAccounts
            )
            SettingsToggleRow(
                title: Self.calendarTitle,
                subtitle: String(
                    localized: "Only meetings that belong to the conversation, and whether the time is free.",
                    bundle: .module
                ),
                isOn: setting(\.threadSummaryCalendarContextEnabled),
                isEnabled: !model.isOff
            )
            SettingsToggleRow(
                title: Self.styleTitle,
                subtitle: String(
                    localized: "Up to three short excerpts of your earlier mail to the same recipients, with private details removed.",
                    bundle: .module
                ),
                isOn: setting(\.composeVoiceMatchingEnabled),
                isEnabled: !model.isOff
            )
            if memoryController != nil {
                SettingsNavigationRow(
                    SettingsSubpage.aiMemory.title,
                    subtitle: String(localized: "What you have asked Brev to remember", bundle: .module),
                    value: memoryValue,
                    to: .aiMemory
                )
            }
        }
    }

    /// A switch shows off while it can't do anything. What someone chose comes back with the assistant.
    private func setting(
        _ keyPath: WritableKeyPath<AIWriterSettings, Bool>, isPossible: Bool? = nil
    ) -> Binding<Bool> {
        let stored = model.setting(keyPath)
        let isPossible = isPossible ?? !model.isOff
        return Binding(get: { stored.wrappedValue && isPossible }, set: { stored.wrappedValue = $0 })
    }

    private var hasExceptions: Bool {
        !model.isOff && model.choice.exceptions.values.contains { $0 != .noAI }
    }

    private var accountsValue: String {
        let all = model.accountIDs().count
        let seen = model.isOff ? 0 : model.accountsWithAI.count
        if seen == 0 { return settingsCount(0) }
        return seen == all
            ? String(localized: "All", bundle: .module)
            : String(localized: "\(seen) of \(all)", bundle: .module)
    }

    private var memoryValue: String {
        guard let memory else { return "" }
        if memory.isPaused { return String(localized: "Off", bundle: .module) }
        return memory.entries.isEmpty ? String(localized: "Empty", bundle: .module) : memory.entries.count.formatted()
    }

    #if os(macOS)
    private var more: some View {
        SettingsGroup {
            SettingsNavigationRow(
                SettingsSubpage.agentAccess.title,
                subtitle: String(localized: "Let Claude, Codex and others read mail in Brev", bundle: .module),
                value: settingsOnOff(isOpenToOtherApps),
                to: .agentAccess
            )
            SettingsNavigationRow(
                SettingsSubpage.aiDetails.title,
                subtitle: String(localized: "Your own command and downloaded models", bundle: .module),
                to: .aiDetails
            )
        }
    }
    #endif
}
