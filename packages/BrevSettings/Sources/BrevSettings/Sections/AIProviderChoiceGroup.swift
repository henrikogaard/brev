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
import BrevBackend
import BrevDesign
import BrevThemes
import SwiftUI

/// The pages the AI Writer pane opens: dialogs on the Mac, pushed on iPhone and iPad.
enum AIWriterPage: Identifiable, Hashable {
    case addProvider
    case provider(AIProviderID)
    case downloadedModels
    case memory

    var id: Self { self }
}

/// Who does the writing: this device, a downloaded model or an added provider.
/// One of them is always marked, so there is no separate "default" to set.
struct AIProviderChoiceGroup: View {
    static let title = String(localized: "Who does the writing", bundle: .module)

    let model: AIProviderPanelModel
    let open: (AIWriterPage) -> Void
    @State private var showsAccounts: Bool

    init(model: AIProviderPanelModel, open: @escaping (AIWriterPage) -> Void) {
        self.model = model
        self.open = open
        _showsAccounts = State(initialValue: model.accounts.contains { model.assignedChoice(accountID: $0.id) != nil })
    }

    var body: some View {
        SettingsGroup(title: Self.title, subtitle: "", symbolName: "sparkles") {
            SettingsRowStack {
                if let problem = model.listProblem {
                    BrevInlineStatus(
                        message: problem, tone: .danger, onDismiss: model.dismissListProblem, lineLimit: nil
                    )
                    .settingsStatusPlacement()
                }
                ForEach(model.choices) { choice in
                    SettingsChoiceRow(
                        title: choice.title,
                        detail: choice.detail,
                        needsAttention: choice.needsAttention,
                        isSelected: choice.isSelected,
                        canSelect: choice.canSelect,
                        select: { select(choice) }
                    ) {
                        accessory(of: choice)
                    }
                    .disabled(isWorking)
                }
                SettingsButtonRow {
                    SettingsButton(
                        String(localized: "addProvider.action", bundle: .module),
                        systemImage: SettingsButton.addSymbol
                    ) { open(.addProvider) }
                    if model.isLocalModelPlatformSupported || !model.installedModelIDs.isEmpty {
                        SettingsButton(
                            model.installedModelIDs.isEmpty
                                ? String(localized: "Download a model…", bundle: .module)
                                : String(localized: "downloadedModels.action", bundle: .module)
                        ) { open(.downloadedModels) }
                    }
                }
                if model.accounts.count > 1 { accountChoices }
            }
        }
    }

    private func select(_ choice: AIProviderChoice) {
        // Without a key or a sign-in the provider can't answer, so its form opens instead.
        if case .provider(let id) = choice.kind, choice.needsAttention {
            open(.provider(id))
        } else {
            Task { await model.select(choice) }
        }
    }

    private var isWorking: Bool {
        #if os(macOS)
        model.isWorking || model.agents?.isWorking == true
        #else
        model.isWorking
        #endif
    }

    @ViewBuilder
    private func accessory(of choice: AIProviderChoice) -> some View {
        switch choice.kind {
        case .appleIntelligence, .downloadedModel:
            EmptyView()
        case .provider(let id):
            AIProviderEditButton(name: choice.title) { open(.provider(id)) }
        #if os(macOS)
        case .agent(let id):
            SettingsButton(String(localized: "signInToCLI.action", defaultValue: "Sign in…", bundle: .module)) {
                Task { await model.agents?.signIn(to: id) }
            }
            .accessibilityLabel(String(localized: "Sign in to \(choice.title)", bundle: .module))
        #else
        case .agent:
            // Command-line agents only run on the Mac.
            EmptyView()
        #endif
        }
    }

    // MARK: - One account

    @ViewBuilder
    private var accountChoices: some View {
        let title = String(localized: "Use something else for an account", bundle: .module)
        #if os(macOS)
        SettingsDisclosureRow(symbolName: "person.2", title: title, isExpanded: $showsAccounts)
        if showsAccounts { accountPickers }
        #else
        DisclosureGroup(title, isExpanded: $showsAccounts) { accountPickers }
        #endif
    }

    private var accountPickers: some View {
        ForEach(model.accounts) { account in
            SettingsPickerRow(
                symbolName: "person.crop.circle",
                title: account.emailAddress,
                subtitle: "",
                selection: assignment(of: account),
                account: account
            ) {
                Text("Same as above", bundle: .module).tag(AIProviderChoice.Kind?.none)
                Divider()
                // An agent writes for every account that has no choice of its own.
                ForEach(model.choices.filter { $0.canSelect && $0.providerID != nil }) { choice in
                    Text(verbatim: choice.title).tag(Optional(choice.kind))
                }
                // Never quietly another provider: the mail of this account may
                // have been kept on the device on purpose.
                if let assigned = model.assignedChoice(accountID: account.id),
                   !model.choices.contains(where: { $0.kind == assigned && $0.canSelect }) {
                    Text("Not available", bundle: .module).tag(Optional(assigned))
                }
            }
        }
        .disabled(isWorking)
    }

    private func assignment(of account: BrevAccount) -> Binding<AIProviderChoice.Kind?> {
        Binding(
            get: { model.assignedChoice(accountID: account.id) },
            set: { kind in Task { await model.assign(kind, toAccountID: account.id) } }
        )
    }
}

/// Opens the form of a provider the user has added.
private struct AIProviderEditButton: View {
    @Environment(\.brevTheme) private var theme
    let name: String
    let edit: () -> Void

    var body: some View {
        #if os(macOS)
        SettingsButton(String(localized: "edit.action", bundle: .module), action: edit)
            .accessibilityLabel(String(localized: "Edit \(name)", bundle: .module))
        #else
        Button(action: edit) {
            Image(systemName: "info.circle")
                .imageScale(.large)
                .foregroundStyle(theme.semanticAccent.color)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(String(localized: "Edit \(name)", bundle: .module))
        #endif
    }
}
