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
import BrevBackend
import BrevDesign
import BrevThemes
import SwiftUI

/// Lets AI apps outside Brev read mail in it, over MCP and only on this Mac (ADR-0095, #305).
/// While it is off the page is the switch and what it means.
///
/// The assistant someone chose on the AI page has nothing to do with this page.
struct AgentAccessSection: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.locale) private var locale
    @StoredSettings private var settings: AgentAccessSettings
    @State private var log: [AgentAccessAuditEntry]
    @State private var format = AgentAccessClientFormat.json
    @State private var hasCopied = false
    @State private var showsTools = false
    @State private var showsActivity = false

    private let settingsStore: SettingsPersistenceStore
    private let auditStore: AgentAccessAuditLogStore
    private let accounts: [BrevAccount]
    private let helperPath: String
    private let socketPath: String

    static let activityTitle = String(localized: "Activity", bundle: .module)

    /// The page shows the newest; the rest are one press away.
    private static let recentCount = 4

    init(
        settingsStore: SettingsPersistenceStore = .standard,
        auditStore: AgentAccessAuditLogStore = .shared,
        accounts: [BrevAccount] = [],
        helperPath: String = AgentAccessSocketConfiguration.defaultHelperPath(),
        socketPath: String = AgentAccessSocketConfiguration.defaultSocketURL().path
    ) {
        _settings = StoredSettings(settingsStore)
        _log = State(initialValue: auditStore.entries())
        self.settingsStore = settingsStore
        self.auditStore = auditStore
        self.accounts = accounts
        self.helperPath = helperPath
        self.socketPath = socketPath
    }

    var body: some View {
        SectionScaffold(title: SettingsSubpage.agentAccess.title) {
            SettingsGroupStack {
                access
                if settings.isEnabled {
                    accountGroup
                    otherData
                    connection
                    permissions
                }
                // Turning access off does not hide what happened before.
                if settings.isEnabled || !log.isEmpty { activity }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .brevAgentAccessAuditLogDidChange)) { _ in
            log = auditStore.entries()
        }
        .onReceive(NotificationCenter.default.publisher(for: .brevAgentAccessSettingsDidChange)) { _ in
            $settings.reload()
        }
        .sheet(isPresented: $showsActivity) {
            AgentActivitySheet(entries: log, locale: settingsStore.clockLocale(for: locale), onClear: {
                auditStore.clear()
                log = []
            }, onClose: { showsActivity = false })
        }
    }

    // MARK: - What they may see

    private var access: some View {
        SettingsGroup(subtitle: String(
            localized: "Apps can read downloaded mail and indexed attachment excerpts from enabled accounts without asking each time. They may send what they read to their AI provider.",
            bundle: .module
        )) {
            SettingsToggleRow(
                title: String(localized: "Let other AI apps read mail", bundle: .module),
                subtitle: String(
                    localized: "This access is separate from chat in Brev. Apps on this Mac need your approval for each change.",
                    bundle: .module
                ),
                isOn: $settings.isEnabled
            )
        }
    }

    private var accountGroup: some View {
        SettingsGroup(
            title: String(localized: "Accounts", bundle: .module),
            subtitle: String(localized: "These choices apply to mail only.", bundle: .module)
        ) {
            if accounts.isEmpty {
                SettingsEmptyRow(String(localized: "No accounts yet.", bundle: .module))
            }
            ForEach(accounts) { account in
                SettingsToggleRow(
                    title: AccountsSectionPresentation.title(for: account),
                    subtitle: account.displayName.isEmpty ? "" : account.emailAddress,
                    isOn: Binding(
                        get: { settings.enabledAccountIDs.contains(account.id) },
                        set: { isOn in $settings.update { $0.setAccount(account.id, enabled: isOn) } }
                    ),
                    account: account
                )
            }
        }
    }

    private var otherData: some View {
        SettingsGroup(title: String(localized: "May also see", bundle: .module)) {
            SettingsToggleRow(
                title: String(localized: "Calendar and tasks", bundle: .module),
                subtitle: String(
                    localized: "Events, availability and tasks across sources, even when mail access is off for an account.",
                    bundle: .module
                ),
                isOn: $settings.allowCalendarAndTasksRead
            )
            SettingsToggleRow(
                title: String(localized: "Memory", bundle: .module),
                subtitle: String(
                    localized: "Other apps can read saved facts while memory is on. They can't change them.", bundle: .module
                ),
                isOn: $settings.allowAgentMemoryRead
            )
        }
    }

    // MARK: - Connecting

    private var connection: some View {
        let snippet = AgentAccessSocketConfiguration.clientConfigSnippet(
            for: format, helperPath: helperPath, socketPath: socketPath
        )
        return SettingsGroup(
            title: String(localized: "Connect an app", bundle: .module),
            subtitle: String(
                localized: "Paste this into the settings of Claude, Codex, Cursor or another app that supports MCP.",
                bundle: .module
            )
        ) {
            VStack(alignment: .leading, spacing: BrevSpacing.sm) {
                HStack(spacing: BrevSpacing.sm) {
                    SettingsChipPicker(
                        label: String(localized: "App", bundle: .module),
                        options: AgentAccessClientFormat.allCases,
                        title: \.title,
                        selection: $format.onSet { _ in hasCopied = false }
                    )
                    Spacer(minLength: 0)
                    SettingsButton(
                        hasCopied ? String(localized: "Copied", bundle: .module) : String(localized: "Copy", bundle: .module),
                        systemImage: hasCopied ? "checkmark" : "doc.on.doc"
                    ) {
                        NSPasteboard.general.clearContents()
                        hasCopied = NSPasteboard.general.setString(snippet, forType: .string)
                    }
                }
                Text(verbatim: snippet)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(theme.textPrimary.color)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(BrevSpacing.md)
                    .settingsInlineSurface(cornerRadius: BrevRadius.md)
            }
        }
    }

    // MARK: - What they can do

    private var permissions: some View {
        let tools = AgentAccessToolSpec.exposedTools(for: settings)
        return SettingsGroup(title: String(localized: "What other apps can do", bundle: .module)) {
            SettingsRowLabel(
                title: String(localized: "Search and read downloaded mail", bundle: .module),
                subtitle: String(
                    localized: "Includes indexed attachment excerpts. Brev filters detected sign-in codes and links.",
                    bundle: .module
                )
            )
            SettingsRowLabel(
                title: String(localized: "Archive messages, move them and save drafts", bundle: .module),
                subtitle: String(localized: "Brev asks you every time.", bundle: .module)
            )
            SettingsRowLabel(
                title: String(localized: "Send or delete mail, or change accounts and settings", bundle: .module),
                subtitle: String(localized: "Never.", bundle: .module)
            )
            SettingsDisclosureRow(
                title: String(localized: "Tool names", bundle: .module), count: tools.count, isExpanded: $showsTools
            )
            if showsTools { toolTable(tools) }
        }
    }

    /// The tools as other apps show them, and what each one means.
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
    }

    // MARK: - Activity

    private var activity: some View {
        SettingsListGroup(
            title: Self.activityTitle,
            subtitle: String(localized: "Kept on this Mac, without the text of your mail.", bundle: .module)
        ) {
            if log.isEmpty {
                SettingsEmptyRow(String(localized: "No app has asked for anything yet.", bundle: .module))
            }
            ForEach(log.prefix(Self.recentCount)) {
                AgentActivityRow(entry: $0, locale: settingsStore.clockLocale(for: locale))
            }
        } actions: {
            if !log.isEmpty {
                SettingsButton(String(localized: "showAll.action", defaultValue: "Show All…", bundle: .module)) {
                    showsActivity = true
                }
            }
        }
    }
}
#endif
