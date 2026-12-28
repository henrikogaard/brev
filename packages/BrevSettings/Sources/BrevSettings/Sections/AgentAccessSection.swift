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
import BrevDesign
import BrevThemes
import SwiftUI

/// Titles that settings search needs on every platform.
enum AgentAccessText {
    static let title = String(localized: "Agent Access", bundle: .module)
    static let switchTitle = String(localized: "Let agents on this Mac read mail", bundle: .module)
    static let scopeTitle = String(localized: "What agents can read", bundle: .module)
    static let toolsTitle = String(localized: "What agents can do", bundle: .module)
    static let connectTitle = String(localized: "Connect an agent", bundle: .module)
    static let activityTitle = String(localized: "Activity", bundle: .module)
}

#if os(macOS)
/// Lets AI agents on this Mac use the mail Brev has downloaded (ADR-0095, #305).
/// While it is off the page is the switch and what it means.
struct AgentAccessSection: View {
    @Environment(\.brevTheme) private var theme
    @State private var settings: AgentAccessSettings
    @State private var entries: [AgentAccessAuditEntry]
    @State private var clientFormat: AgentAccessClientFormat = .json
    @State private var hasCopied = false
    @State private var showsTools = false
    @State private var showsActivity = false

    private let settingsStore: SettingsPersistenceStore
    private let auditStore: AgentAccessAuditLogStore
    private let accounts: [BrevAccount]
    private let helperPath: String
    private let socketPath: String
    private let onSettingsChanged: (AgentAccessSettings) -> Void

    init(
        settingsStore: SettingsPersistenceStore = .standard,
        auditStore: AgentAccessAuditLogStore = .shared,
        accounts: [BrevAccount] = [],
        helperPath: String = AgentAccessSocketConfiguration.defaultHelperPath(),
        socketPath: String = AgentAccessSocketConfiguration.defaultSocketURL().path,
        onSettingsChanged: @escaping (AgentAccessSettings) -> Void = { _ in }
    ) {
        self.settingsStore = settingsStore
        self.auditStore = auditStore
        self.accounts = accounts
        self.helperPath = helperPath
        self.socketPath = socketPath
        self.onSettingsChanged = onSettingsChanged
        _settings = State(initialValue: AgentAccessSettings.load(from: settingsStore.defaults))
        _entries = State(initialValue: auditStore.entries())
    }

    /// The page shows the newest; the rest are one press away.
    private static let recentCount = 4

    var body: some View {
        SectionScaffold(
            title: AgentAccessText.title,
            subtitle: String(
                localized: "For AI agents such as Claude or Codex. An agent may send what it reads to its own AI provider.",
                bundle: .module
            )
        ) {
            SettingsGroupStack {
                switchGroup
                if settings.isEnabled {
                    scopeGroup
                    toolsGroup
                    connectGroup
                }
                // Turning access off does not hide what happened before.
                if settings.isEnabled || !entries.isEmpty { activityGroup }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .brevAgentAccessAuditLogDidChange)) { _ in
            entries = auditStore.entries()
        }
        .sheet(isPresented: $showsActivity) {
            AgentActivitySheet(entries: entries, locale: settingsStore.clockLocale(for: .current), onClear: {
                auditStore.clear()
                entries = []
            }, onClose: { showsActivity = false })
        }
    }

    private var switchGroup: some View {
        SettingsGroup(title: "", subtitle: "", symbolName: "bolt.shield") {
            SettingsRowStack {
                SettingsToggleRow(
                    symbolName: "bolt.shield",
                    title: AgentAccessText.switchTitle,
                    subtitle: String(
                        localized: "Only while Brev is open, and only for you. Nothing can connect over the network.",
                        bundle: .module
                    ),
                    isOn: binding(\.isEnabled)
                )
                if settings.isEnabled, !accounts.contains(where: { settings.isAccountEnabled($0.id) }) {
                    BrevInlineStatus(
                        message: String(localized: "Turn on an account below. Until then agents see no mail.", bundle: .module),
                        tone: .info,
                        lineLimit: nil
                    )
                    .settingsStatusPlacement()
                }
            }
        }
    }

    private var scopeGroup: some View {
        SettingsGroup(title: AgentAccessText.scopeTitle, subtitle: "", symbolName: "eye") {
            SettingsRowStack {
                ForEach(accounts) { account in
                    SettingsToggleRow(
                        symbolName: "envelope",
                        title: account.displayName.isEmpty ? account.emailAddress : account.displayName,
                        subtitle: account.displayName.isEmpty ? "" : account.emailAddress,
                        isOn: Binding(
                            get: { settings.enabledAccountIDs.contains(account.id) },
                            set: { isOn in change { $0.setAccount(account.id, enabled: isOn) } }
                        ),
                        account: account
                    )
                }
                SettingsToggleRow(
                    symbolName: "calendar",
                    title: String(localized: "Calendar and tasks", bundle: .module),
                    subtitle: "",
                    isOn: binding(\.allowCalendarAndTasksRead)
                )
                SettingsToggleRow(
                    symbolName: "brain",
                    title: String(localized: "What the Assistant remembers", bundle: .module),
                    subtitle: String(localized: "Agents can read it but not change it.", bundle: .module),
                    isOn: binding(\.allowAgentMemoryRead)
                )
            }
        }
    }

    // MARK: What they can do

    private var toolsGroup: some View {
        SettingsGroup(title: AgentAccessText.toolsTitle, subtitle: "", symbolName: "wrench.and.screwdriver") {
            SettingsRowStack {
                SettingsRowLabel(
                    symbolName: "checkmark.circle",
                    title: String(localized: "Search and read downloaded mail", bundle: .module),
                    subtitle: String(localized: "Without asking. Sign-in codes are left out.", bundle: .module)
                )
                SettingsRowLabel(
                    symbolName: "hand.raised",
                    title: String(localized: "Archive messages, move them and save drafts", bundle: .module),
                    subtitle: String(localized: "Brev asks you every time.", bundle: .module)
                )
                SettingsRowLabel(
                    symbolName: "nosign",
                    title: String(localized: "Send or delete mail, or change accounts and settings", bundle: .module),
                    subtitle: String(localized: "Never.", bundle: .module)
                )
                BrevDivider()
                let tools = AgentAccessToolSpec.exposedTools(for: settings)
                SettingsDisclosureRow(
                    symbolName: "terminal",
                    title: String(localized: "Tool names", bundle: .module),
                    count: tools.count,
                    isExpanded: $showsTools
                )
                if showsTools { toolTable(tools) }
            }
        }
    }

    private func toolTable(_ tools: [AgentAccessToolSpec]) -> some View {
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: BrevSpacing.lg, verticalSpacing: BrevSpacing.xs) {
            ForEach(tools) { tool in
                GridRow {
                    Text(verbatim: tool.name)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(theme.textPrimary.color)
                        .textSelection(.enabled)
                    Text(verbatim: tool.summary)
                        .brevFont(.callout)
                        .foregroundStyle(theme.textSecondary.color)
                }
            }
        }
        .settingsStackedControl()
    }

    // MARK: Connect

    private var connectGroup: some View {
        let snippet = AgentAccessSocketConfiguration.clientConfigSnippet(
            for: clientFormat, helperPath: helperPath, socketPath: socketPath
        )
        return SettingsGroup(
            title: AgentAccessText.connectTitle,
            subtitle: String(localized: "Paste this into the agent’s MCP settings.", bundle: .module),
            symbolName: "doc.on.clipboard"
        ) {
            HStack(spacing: BrevSpacing.sm) {
                SettingsChipPicker(
                    label: String(localized: "Agent", bundle: .module),
                    options: AgentAccessClientFormat.allCases,
                    title: \.title,
                    selection: $clientFormat
                )
                Spacer(minLength: BrevSpacing.sm)
                SettingsButton(
                    hasCopied ? String(localized: "Copied", bundle: .module) : String(localized: "Copy", bundle: .module),
                    systemImage: hasCopied ? "checkmark" : "doc.on.doc"
                ) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(snippet, forType: .string)
                    hasCopied = true
                }
            }
            .onChange(of: clientFormat) { hasCopied = false }
            Text(verbatim: snippet)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(theme.textPrimary.color)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(BrevSpacing.md)
                .settingsInlineSurface(cornerRadius: BrevRadius.md)
        }
    }

    // MARK: Activity

    private var activityGroup: some View {
        SettingsGroup(
            title: AgentAccessText.activityTitle,
            subtitle: String(localized: "Kept on this Mac, without the text of your mail.", bundle: .module),
            symbolName: "list.bullet.clipboard"
        ) {
            if entries.isEmpty {
                SettingsEmptyNote(String(localized: "No agent has asked for anything yet.", bundle: .module))
            } else {
                SettingsList(Array(entries.prefix(Self.recentCount))) {
                    AgentActivityRow(entry: $0, locale: settingsStore.clockLocale(for: .current))
                }
                SettingsButtonRow {
                    SettingsButton(String(localized: "showAll.action", defaultValue: "Show All…", bundle: .module)) {
                        showsActivity = true
                    }
                }
            }
        }
    }

    private func change(_ edit: (inout AgentAccessSettings) -> Void) {
        edit(&settings)
        settings.save(to: settingsStore.defaults)
        onSettingsChanged(settings)
    }

    private func binding(_ keyPath: WritableKeyPath<AgentAccessSettings, Bool>) -> Binding<Bool> {
        Binding(get: { settings[keyPath: keyPath] }, set: { isOn in change { $0[keyPath: keyPath] = isOn } })
    }
}
#endif
