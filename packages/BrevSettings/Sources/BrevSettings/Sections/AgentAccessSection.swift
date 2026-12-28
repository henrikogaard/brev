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
///
/// The assistant someone chose on the AI page has nothing to do with this page.
struct AgentAccessSection: View {
    enum AuditFilter: String, CaseIterable, Identifiable {
        case all, allowed, approved, rejected

        var id: String { rawValue }

        var title: String {
            switch self {
            case .all: String(localized: "All events", bundle: .module)
            case .allowed: String(localized: "Allowed", bundle: .module)
            case .approved: String(localized: "Approved", bundle: .module)
            case .rejected: String(localized: "Denied / Blocked", bundle: .module)
            }
        }

        func matches(_ outcome: AgentAccessAuditOutcome) -> Bool {
            switch self {
            case .all: true
            case .allowed: outcome == .allowed
            case .approved: outcome == .approved
            case .rejected: outcome.isRejected
            }
        }
    }

    @Environment(\.brevTheme) private var theme
    @Environment(\.locale) private var locale
    @Environment(\.timeZone) private var timeZone
    @StoredSettings private var settings: AgentAccessSettings
    @State private var log: [AgentAccessAuditEntry]
    @State private var filter = AuditFilter.all
    @State private var shownLogCount = Self.logPageSize
    @State private var format = AgentAccessClientFormat.json
    @State private var hasCopied = false
    @State private var showsTools = false

    private let auditStore: AgentAccessAuditLogStore
    private let accounts: [BrevAccount]
    private let helperPath: String
    private let socketPath: String

    private static let logPageSize = 25

    init(
        settingsStore: SettingsPersistenceStore = .standard,
        auditStore: AgentAccessAuditLogStore = .shared,
        accounts: [BrevAccount] = [],
        helperPath: String = AgentAccessSocketConfiguration.defaultHelperPath(),
        socketPath: String = AgentAccessSocketConfiguration.defaultSocketURL().path
    ) {
        _settings = StoredSettings(settingsStore)
        _log = State(initialValue: auditStore.entries())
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
                    tools
                }
                if settings.isEnabled || !log.isEmpty { activity }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .brevAgentAccessAuditLogDidChange)) { _ in
            log = auditStore.entries()
        }
        .onReceive(NotificationCenter.default.publisher(for: .brevAgentAccessSettingsDidChange)) { _ in
            $settings.reload()
        }
    }

    private var access: some View {
        SettingsGroup {
            SettingsToggleRow(
                title: String(localized: "Let other AI apps read mail", bundle: .module),
                subtitle: String(
                    localized: "Only apps you run yourself on this Mac, while Brev is open. Every change they want to make waits for your approval.",
                    bundle: .module
                ),
                isOn: $settings.isEnabled
            )
            SettingsInfoCallout(
                symbolName: "exclamationmark.shield",
                message: String(
                    localized: "An app may send the mail it reads to its own AI provider. Turn on only the accounts you are willing to share.",
                    bundle: .module
                ),
                tone: .warning
            )
        }
    }

    private var accountGroup: some View {
        SettingsGroup(
            title: String(localized: "Accounts", bundle: .module),
            subtitle: String(localized: "Other apps can't see accounts that are off.", bundle: .module)
        ) {
            if accounts.isEmpty {
                SettingsEmptyRow(String(localized: "No accounts signed in.", bundle: .module))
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
                subtitle: String(localized: "Events, free times, conflicts and tasks.", bundle: .module),
                isOn: $settings.allowCalendarAndTasksRead
            )
            SettingsToggleRow(
                title: String(localized: "Memory", bundle: .module),
                subtitle: String(
                    localized: "What you have asked Brev to remember. Other apps can't change it.", bundle: .module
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
                        label: String(localized: "Client format", bundle: .module),
                        options: AgentAccessClientFormat.allCases,
                        title: \.title,
                        selection: $format.onSet { _ in hasCopied = false }
                    )
                    Spacer(minLength: 0)
                    SettingsButton(hasCopied
                        ? String(localized: "Copied", bundle: .module)
                        : String(localized: "Copy", bundle: .module)) {
                            NSPasteboard.general.clearContents()
                            hasCopied = NSPasteboard.general.setString(snippet, forType: .string)
                        }
                }
                Text(verbatim: snippet)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(theme.textPrimary.color)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(BrevSpacing.sm)
                    .settingsInlineSurface()
            }
        }
    }

    private var tools: some View {
        SettingsGroup(
            subtitle: String(
                localized: "Other apps can never send or delete mail, or change accounts, passwords or settings.",
                bundle: .module
            )
        ) {
            let exposed = AgentAccessToolSpec.exposedTools(for: settings)
            SettingsDisclosureRow(
                title: String(localized: "What other apps can do", bundle: .module),
                count: exposed.count,
                isExpanded: $showsTools
            )
            if showsTools {
                ForEach(exposed) { tool in
                    HStack(alignment: .firstTextBaseline, spacing: BrevSpacing.md) {
                        technicalLabel(tool.name, detail: tool.summary)
                        Text(verbatim: tool.permission.badgeTitle)
                            .brevFont(.callout)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                }
            }
        }
    }

    /// The name of a tool as other apps show it, and what it means.
    private func technicalLabel(_ name: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
            Text(verbatim: name)
                .font(.system(.callout, design: .monospaced))
                .foregroundStyle(theme.textPrimary.color)
            Text(verbatim: detail)
                .brevFont(.callout)
                .foregroundStyle(theme.textSecondary.color)
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Activity

    private var activity: some View {
        let entries = log.filter { filter.matches($0.outcome) }
        return SettingsGroup(
            title: String(localized: "Activity log", bundle: .module),
            subtitle: String(
                localized: "The last 1,000 requests, kept on this Mac without message text or sign-in codes.",
                bundle: .module
            )
        ) {
            HStack(spacing: BrevSpacing.sm) {
                SettingsChipPicker(
                    label: String(localized: "Filter", bundle: .module),
                    options: AuditFilter.allCases,
                    title: \.title,
                    selection: $filter.onSet { _ in shownLogCount = Self.logPageSize }
                )
                Spacer(minLength: 0)
                SettingsButton(String(localized: "Clear log", bundle: .module)) {
                    auditStore.clear()
                    log = []
                }
                .disabled(log.isEmpty)
            }
            if entries.isEmpty {
                SettingsEmptyRow(String(localized: "No requests yet.", bundle: .module))
            }
            ForEach(entries.prefix(shownLogCount)) { entry in
                HStack(alignment: .firstTextBaseline, spacing: BrevSpacing.md) {
                    technicalLabel(entry.toolName, detail: detail(of: entry))
                    Text(verbatim: entry.outcome.displayTitle)
                        .brevFont(.callout)
                        .foregroundStyle((entry.outcome.isRejected ? theme.warning : theme.textSecondary).color)
                }
            }
            if entries.count > shownLogCount {
                SettingsButton(String(
                    localized: "Show more (\(entries.count - shownLogCount) remaining)", bundle: .module
                )) { shownLogCount += 2 * Self.logPageSize }
            }
        }
    }

    private func detail(of entry: AgentAccessAuditEntry) -> String {
        let time = entry.timestamp.formatted(
            Date.FormatStyle(date: .abbreviated, time: .shortened, locale: locale, timeZone: timeZone)
        )
        return [entry.clientName, time, entry.parameterSummary].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}
#endif
