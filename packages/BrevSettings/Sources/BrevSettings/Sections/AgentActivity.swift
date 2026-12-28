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
import BrevDesign
import BrevThemes
import SwiftUI

/// One thing another app asked for, and what Brev answered.
struct AgentActivityRow: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.timeZone) private var timeZone
    let entry: AgentAccessAuditEntry
    let locale: Locale
    /// Adds the details Brev noted, such as the number of results.
    var showsDetails = false

    /// Tool names in plain words. An app can also ask for a tool that does not exist.
    private static let summaries: [String: String] = Dictionary(
        AgentAccessToolSpec.exposedTools(
            for: AgentAccessSettings(isEnabled: true, allowCalendarAndTasksRead: true, allowAgentMemoryRead: true)
        ).map { ($0.name, $0.summary) },
        uniquingKeysWith: { first, _ in first }
    )

    private var time: String {
        entry.timestamp.formatted(
            Date.FormatStyle(date: .abbreviated, time: .shortened, locale: locale, timeZone: timeZone)
        )
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: BrevSpacing.md) {
            VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                Text(verbatim: Self.summaries[entry.toolName] ?? entry.toolName)
                    .settingsListTitle()
                    .foregroundStyle(theme.textPrimary.color)
                Text(verbatim: "\(entry.clientName) · \(time)")
                    .settingsListDetail()
                    .foregroundStyle(theme.textSecondary.color)
                if showsDetails, !entry.parameterSummary.isEmpty {
                    Text(verbatim: entry.parameterSummary)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(theme.textSecondary.color)
                        .textSelection(.enabled)
                }
            }
            Spacer(minLength: BrevSpacing.sm)
            Text(verbatim: entry.outcome.displayTitle)
                .settingsListDetail()
                .foregroundStyle((entry.outcome.isRejected ? theme.warning : theme.textSecondary).color)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Everything other apps have asked for, newest first.
struct AgentActivitySheet: View {
    @State private var filter: Filter = .all
    @State private var limit = Self.pageSize
    @State private var isConfirming = false

    let entries: [AgentAccessAuditEntry]
    let locale: Locale
    let onClear: () -> Void
    let onClose: () -> Void

    private static let pageSize = 50

    private enum Filter: String, CaseIterable, Identifiable {
        case all, allowed, approved, rejected

        var id: String { rawValue }

        var title: String {
            switch self {
            case .all: String(localized: "activityFilter.all", defaultValue: "All", bundle: .module)
            case .allowed: AgentAccessAuditOutcome.allowed.displayTitle
            case .approved: AgentAccessAuditOutcome.approved.displayTitle
            case .rejected: String(localized: "Refused", bundle: .module)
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

    var body: some View {
        let matches = entries.filter { filter.matches($0.outcome) }
        BrevDialog(
            AgentAccessSection.activityTitle,
            subtitle: String(
                localized: "The last \(AgentAccessAuditLogStore.maxEntries) requests, without the text of your mail",
                bundle: .module
            ),
            systemImage: "list.bullet.clipboard",
            onClose: onClose
        ) {
            VStack(alignment: .leading, spacing: BrevSpacing.md) {
                HStack(spacing: BrevSpacing.sm) {
                    SettingsChipPicker(
                        label: String(localized: "Show", bundle: .module), options: Filter.allCases, title: \.title,
                        selection: $filter
                    )
                    Spacer(minLength: BrevSpacing.sm)
                    SettingsButton(String(localized: "clearActivity.action", defaultValue: "Clear…", bundle: .module)) {
                        isConfirming = true
                    }
                    .disabled(entries.isEmpty)
                }
                if matches.isEmpty {
                    SettingsEmptyRow(String(localized: "Nothing here.", bundle: .module))
                } else {
                    SettingsList(Array(matches.prefix(limit))) {
                        AgentActivityRow(entry: $0, locale: locale, showsDetails: true)
                    }
                }
                if matches.count > limit {
                    SettingsButton(String(localized: "Show More", bundle: .module)) { limit += Self.pageSize }
                }
            }
        }
        .brevDialogSize(width: 560)
        .onChange(of: filter) { limit = Self.pageSize }
        .settingsConfirmation(
            String(localized: "Clear the list of what other apps have asked for?", bundle: .module),
            confirm: String(localized: "Clear", bundle: .module),
            isPresented: $isConfirming,
            action: onClear
        )
    }
}
#endif
