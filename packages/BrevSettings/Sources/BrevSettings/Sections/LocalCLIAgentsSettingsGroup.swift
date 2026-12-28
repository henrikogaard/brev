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
import BrevThemes
import SwiftUI

/// Turns on agents that run in a terminal on this Mac. The agents themselves
/// are choices in "Who does the writing", so this group is one switch, the step
/// that connects them and a command of the user's own.
struct LocalCLIAgentsSettingsGroup: View {
    static let title = String(localized: "Command-line agents", bundle: .module)

    @Environment(\.brevTheme) private var theme

    let model: LocalCLIAgentsModel

    @State private var customCommand = ""
    @State private var customArguments = ""
    @State private var isCustomExpanded = false
    @State private var copiedInstallCommand = false

    var body: some View {
        SettingsGroup(title: Self.title, subtitle: "", symbolName: "terminal") {
            SettingsRowStack {
                if let status = model.status {
                    BrevInlineStatus(
                        message: status.message, tone: status.tone, onDismiss: model.dismissStatus, lineLimit: nil
                    )
                    .settingsStatusPlacement()
                }
                SettingsToggleRow(
                    symbolName: "terminal",
                    title: String(localized: "Use agents on this Mac", bundle: .module),
                    subtitle: String(
                        localized: "Lets Claude Code, Codex or OpenCode do the writing. They connect privately, without opening the network.",
                        bundle: .module
                    ),
                    isOn: Binding(
                        get: { model.isEnabled },
                        set: { isOn in Task { await model.setEnabled(isOn) } }
                    )
                )
                if model.isEnabled {
                    if model.snapshot.isBridgeConnected {
                        foundAgents
                        customAgent
                    } else {
                        connectSteps
                    }
                }
            }
            .disabled(model.isWorking)
            .onChange(of: model.snapshot, initial: true) { _, snapshot in
                customCommand = snapshot.settings.customCommand
                customArguments = snapshot.settings.customArguments
            }
        }
    }

    /// What is left to do before an agent can be used: one command, once.
    private var connectSteps: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            Text("Run this once in Terminal to finish:", bundle: .module)
                .settingsListDetail()
                .foregroundStyle(theme.textSecondary.color)
            Text(verbatim: model.snapshot.installCommand)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(theme.textPrimary.color)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(BrevSpacing.sm)
                .settingsInlineSurface(cornerRadius: BrevRadius.sm)
            SettingsButtonRow {
                SettingsButton(
                    copiedInstallCommand
                        ? String(localized: "Copied", bundle: .module)
                        : String(localized: "Copy", bundle: .module)
                ) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(model.snapshot.installCommand, forType: .string)
                    copiedInstallCommand = true
                }
                SettingsButton(String(localized: "Check Again", bundle: .module)) {
                    Task { await model.refresh() }
                }
            }
        }
        .settingsStackedControl()
    }

    @ViewBuilder
    private var foundAgents: some View {
        let names = model.available.map(\.name)
        VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
            if names.isEmpty {
                Text("No agents found on this Mac.", bundle: .module)
            } else {
                Text(
                    "Found \(names.formatted(.list(type: .and))). Choose one under “Who does the writing”.",
                    bundle: .module
                )
            }
            if !model.missingNames.isEmpty {
                Text("Not installed: \(model.missingNames.formatted(.list(type: .and)))", bundle: .module)
            }
        }
        .settingsListDetail()
        .foregroundStyle(theme.textSecondary.color)
        .fixedSize(horizontal: false, vertical: true)
        .settingsStackedControl()
        if model.available.contains(where: { $0.id == ACPHarnessCatalog.mistralVibeID }) {
            SettingsToggleRow(
                symbolName: "person.crop.circle",
                title: String(localized: "Use my Le Chat login", bundle: .module),
                subtitle: String(localized: "For Mistral Vibe, instead of an API key.", bundle: .module),
                isOn: Binding(
                    get: { model.snapshot.settings.mistralVibePreferSubscriptionAuth },
                    set: { isOn in Task { await model.setPrefersVibeSubscription(isOn) } }
                )
            )
        }
    }

    @ViewBuilder
    private var customAgent: some View {
        SettingsDisclosureRow(
            symbolName: "plus",
            title: String(localized: "Another agent", bundle: .module),
            isExpanded: $isCustomExpanded
        )
        if isCustomExpanded {
            VStack(alignment: .leading, spacing: BrevSpacing.sm) {
                BrevTextField(
                    String(localized: "Command or full path", bundle: .module), text: $customCommand,
                    prompt: String(localized: "Command or full path", bundle: .module)
                )
                BrevTextField(
                    String(localized: "Arguments (optional)", bundle: .module), text: $customArguments,
                    prompt: String(localized: "Arguments (optional)", bundle: .module)
                )
                SettingsButton(String(localized: "Save", bundle: .module)) {
                    Task { await model.saveCustomCommand(customCommand, arguments: customArguments) }
                }
                .disabled(
                    customCommand == model.snapshot.settings.customCommand
                        && customArguments == model.snapshot.settings.customArguments
                )
            }
            .autocorrectionDisabled()
            .settingsStackedControl()
        }
    }
}
#endif
