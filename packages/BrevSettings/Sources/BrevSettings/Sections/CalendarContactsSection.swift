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

enum CalendarContactsScopeDirection: Sendable, Hashable {
    /// ADR-0072: calendar and contacts arrive through optional Google and
    /// DAV sources; available actions depend on the connected source.
    case optionalConnectedSources
}

enum CalendarContactsCapabilityStatus: Sendable, Hashable {
    case available
    case notAvailableYet
    case outOfScope
}

enum CalendarContactsCapabilityKind: Sendable, Hashable {
    case calendarInvites
    case caldavInviteWrite
    case carddavComposeAutocomplete
    case davSourceConnect
    case googleSourceEnablement
    case readOnlyCalendarBrowsing
    case readOnlyContactsBrowsing
    case tasksBrowsing
    case unifiedPIMSearch
    case eventAuthoring
    case contactAuthoring
    case tasksAuthoring
}

struct CalendarContactsCapabilityPresentation: Sendable, Hashable, Identifiable {
    let kind: CalendarContactsCapabilityKind
    let title: String
    let detail: String
    let status: CalendarContactsCapabilityStatus
    let symbolName: String

    var id: CalendarContactsCapabilityKind { kind }
}

struct CalendarContactsScopeSummary: Sendable, Hashable {
    let direction: CalendarContactsScopeDirection
    let currentCapabilities: [CalendarContactsCapabilityPresentation]
    let unavailableCapabilities: [CalendarContactsCapabilityPresentation]
}

enum CalendarContactsScopePresentation {
    static let summary = CalendarContactsScopeSummary(
        direction: .optionalConnectedSources,
        currentCapabilities: [
            CalendarContactsCapabilityPresentation(
                kind: .calendarInvites,
                title: String(localized: "Calendar invites", bundle: .module),
                detail: String(
                    localized: "Brev renders incoming invites in mail and lets supported accounts reply from the message.",
                    bundle: .module
                ),
                status: .available,
                symbolName: "envelope.badge"
            ),
            CalendarContactsCapabilityPresentation(
                kind: .caldavInviteWrite,
                title: String(localized: "Invite responses", bundle: .module),
                detail: String(
                    localized: "When you answer an invite that is already in a connected calendar, Brev updates your response there.",
                    bundle: .module
                ),
                status: .available,
                symbolName: "calendar.badge.plus"
            ),
            CalendarContactsCapabilityPresentation(
                kind: .carddavComposeAutocomplete,
                title: String(localized: "Compose contact suggestions", bundle: .module),
                detail: String(
                    localized: "CardDAV contact data is used for recipient autocomplete and stays scoped to mail workflows.",
                    bundle: .module
                ),
                status: .available,
                symbolName: "person.crop.circle.badge.plus"
            ),
            CalendarContactsCapabilityPresentation(
                kind: .davSourceConnect,
                title: String(localized: "DAV source connections", bundle: .module),
                detail: String(
                    localized: "Connect CalDAV and CardDAV sources with standards discovery or a manual endpoint; credentials stay in Keychain.",
                    bundle: .module
                ),
                status: .available,
                symbolName: "person.crop.rectangle.stack"
            ),

            CalendarContactsCapabilityPresentation(
                kind: .googleSourceEnablement,
                title: String(localized: "Google Calendar, Contacts & Tasks", bundle: .module),
                detail: PIMSourceSetupCopy.googleGuidance,
                status: .available,
                symbolName: "g.circle"
            ),
            CalendarContactsCapabilityPresentation(
                kind: .readOnlyCalendarBrowsing,
                title: String(localized: "Calendar browsing", bundle: .module),
                detail: String(
                    localized: "Day, week, and month views over connected calendar sources.",
                    bundle: .module
                ),
                status: .available,
                symbolName: "calendar"
            ),
            CalendarContactsCapabilityPresentation(
                kind: .readOnlyContactsBrowsing,
                title: String(localized: "Contacts browsing", bundle: .module),
                detail: String(
                    localized: "People browsing over connected contact sources with names, email addresses, organizations, and groups.",
                    bundle: .module
                ),
                status: .available,
                symbolName: "person.2"
            ),
            CalendarContactsCapabilityPresentation(
                kind: .tasksBrowsing,
                title: String(localized: "Tasks browsing", bundle: .module),
                detail: String(
                    localized: "Task lists from connected sources, grouped by collection with completion state.",
                    bundle: .module
                ),
                status: .available,
                symbolName: "checklist"
            ),
            CalendarContactsCapabilityPresentation(
                kind: .eventAuthoring,
                title: String(localized: "Event editing", bundle: .module),
                detail: String(
                    localized: "Create and manage events on writable calendar sources.",
                    bundle: .module
                ),
                status: .available,
                symbolName: "calendar.badge.plus"
            ),
            CalendarContactsCapabilityPresentation(
                kind: .contactAuthoring,
                title: String(localized: "Contact editing", bundle: .module),
                detail: String(
                    localized: "Create and manage contacts on writable contact sources.",
                    bundle: .module
                ),
                status: .available,
                symbolName: "person.crop.circle.badge.plus"
            ),
            CalendarContactsCapabilityPresentation(
                kind: .tasksAuthoring,
                title: String(localized: "Task editing", bundle: .module),
                detail: String(
                    localized: "Create, complete, and manage tasks on writable task sources.",
                    bundle: .module
                ),
                status: .available,
                symbolName: "checklist"
            )
        ],
        unavailableCapabilities: [
            CalendarContactsCapabilityPresentation(
                kind: .unifiedPIMSearch,
                title: String(localized: "Calendar/contact search results", bundle: .module),
                detail: String(
                    localized: "Scoped calendar and contact result groups inside mail search without mixing provider semantics.",
                    bundle: .module
                ),
                status: .notAvailableYet,
                symbolName: "magnifyingglass"
            )
        ]
    )
}

struct CalendarContactsSection: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.settingsSearchTarget) private var searchTarget

    /// Live source-list model; nil in previews and tests that only render
    /// the capability summary.
    let model: PIMSourceSettingsModel?
    /// Google mail accounts eligible for PIM feature enablement.
    let googleAccounts: [BrevAccount]

    private let summary = CalendarContactsScopePresentation.summary

    /// Roadmap detail stays collapsed; settings search expands it.
    @State private var showsCapabilities = false

    init(
        model: PIMSourceSettingsModel? = nil,
        googleAccounts: [BrevAccount] = []
    ) {
        self.model = model
        self.googleAccounts = googleAccounts
    }

    var body: some View {
        SectionScaffold(title: SettingsSection.calendarContacts.title) {
            SettingsGroupStack {
                #if os(iOS)
                SettingsGroup(title: String(localized: "Calendar", bundle: .module), subtitle: "", symbolName: "calendar") {
                    ClockFormatSettingsRow()
                }
                #endif

                if let model {
                    PIMSourcesSettingsView(
                        model: model,
                        googleAccounts: googleAccounts
                    )
                } else {
                    #if os(macOS)
                    SettingsInfoCallout(
                        symbolName: "calendar.badge.exclamationmark",
                        message: String(
                            localized: "Calendar, contact and task sources are unavailable right now.",
                            bundle: .module
                        ),
                        tone: .info
                    )
                    .settingsGroupedSurface()
                    #endif
                }

                #if os(macOS)
                capabilityDisclosure
                #endif
            }
        }
        .task {
            await model?.load()
        }
        .task {
            await model?.observeSourceChanges()
        }
        .onChange(of: searchTarget, initial: true) { _, target in
            expandCapabilities(matching: target)
        }
    }

    /// Capability lists are reference material, not the primary action, so
    /// they sit behind one disclosure; settings search opens it on demand.
    private var capabilityDisclosure: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.md) {
            SettingsDisclosureRow(
                symbolName: "checklist",
                title: String(localized: "What works with your sources", bundle: .module),
                isExpanded: $showsCapabilities
            )
            if showsCapabilities {
                capabilityGroup(
                    title: String(localized: "Available now", bundle: .module),
                    subtitle: String(localized: "Backed by your connected sources.", bundle: .module),
                    capabilities: summary.currentCapabilities
                )

                capabilityGroup(
                    title: String(localized: "Not available yet", bundle: .module),
                    subtitle: String(
                        localized: "Planned for a later version.",
                        bundle: .module
                    ),
                    capabilities: summary.unavailableCapabilities
                )
            }
        }
        .settingsGroupedSurface()
    }

    /// Expands the disclosure when settings search targets the group heading
    /// or any capability row inside it.
    private func expandCapabilities(matching target: String?) {
        guard let target else { return }
        let detailTitles = Self.capabilityGroupTitles
            + summary.currentCapabilities.map(\.title)
            + summary.unavailableCapabilities.map(\.title)
        if detailTitles.contains(target) {
            showsCapabilities = true
        }
    }

    private static let capabilityGroupTitles = [
        String(localized: "Available now", bundle: .module),
        String(localized: "Not available yet", bundle: .module),
    ]

    /// A heading and its rows. It draws no surface of its own: it sits inside
    /// the disclosure's surface, and a nested card would be a card in a card.
    private func capabilityGroup(
        title: String,
        subtitle: String,
        capabilities: [CalendarContactsCapabilityPresentation]
    ) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                Text(title)
                    .id(title)
                    .brevFont(.headline)
                    .foregroundStyle(theme.textPrimary.color)
                    .accessibilityAddTraits(.isHeader)
                Text(subtitle)
                    .brevFont(.footnote)
                    .foregroundStyle(theme.textSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ForEach(capabilities) { capability in
                capabilityRow(capability)
                if capability.id != capabilities.last?.id {
                    Divider()
                }
            }
        }
        .padding(.top, BrevSpacing.sm)
    }

    private func capabilityRow(_ capability: CalendarContactsCapabilityPresentation) -> some View {
        HStack(alignment: .top, spacing: BrevSpacing.sm) {
            #if os(macOS)
            SettingsSymbol(symbolName: capability.symbolName, color: statusColor(for: capability.status))
            #else
            Image(systemName: capability.symbolName)
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(statusColor(for: capability.status).color)
                .frame(width: 18)
            #endif
            VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                HStack(spacing: BrevSpacing.xs) {
                    Text(capability.title)
                        .settingsListTitle()
                        .foregroundStyle(theme.textPrimary.color)
                    if capability.status == .notAvailableYet {
                        notAvailableBadge
                    }
                }
                Text(capability.detail)
                    .settingsListDetail()
                    .foregroundStyle(theme.textSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var notAvailableBadge: some View {
        Text(String(localized: "Not available yet", bundle: .module))
            .brevFont(.caption)
            .foregroundStyle(theme.textTertiary.color)
            .padding(.horizontal, BrevSpacing.xxs)
            .padding(.vertical, 1)
            .settingsInlineSurface(cornerRadius: BrevRadius.sm)
    }

    private func statusColor(for status: CalendarContactsCapabilityStatus) -> BrevColor {
        switch status {
        case .available:
            return theme.success
        case .notAvailableYet, .outOfScope:
            return theme.textTertiary
        }
    }
}

/// Picks 12 or 24 hours. The Mac shows it with text and spacing in Appearance,
/// iPhone and iPad with their calendar sources.
struct ClockFormatSettingsRow: View {
    @AppStorage private var clockFormat: CalendarClockFormat

    /// The Mac's menu shows the choice itself.
    private static func selectionTitle(_ format: CalendarClockFormat) -> String? {
        #if os(macOS)
        nil
        #else
        format.title
        #endif
    }

    init(settingsStore: SettingsPersistenceStore = .standard) {
        _clockFormat = AppStorage(
            wrappedValue: .system, CalendarClockFormat.key, store: settingsStore.defaults
        )
    }

    var body: some View {
        SettingsPickerRow(
            symbolName: "clock",
            title: CalendarClockFormat.settingTitle,
            subtitle: String(localized: "System follows your device’s clock.", bundle: .module),
            selection: $clockFormat,
            selectionTitle: Self.selectionTitle(clockFormat)
        ) {
            ForEach(CalendarClockFormat.allCases, id: \.self) { format in
                Text(format.title).tag(format)
            }
        }
    }
}
