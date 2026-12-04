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

import BrevDesign
import BrevThemes
import SwiftUI

public struct SettingsUpdateActions {
    public static let unavailable = SettingsUpdateActions(
        isManualCheckAvailable: false,
        checkForUpdates: {},
        settingsDidChange: { _ in }
    )

    public var isManualCheckAvailable: Bool
    public var checkForUpdates: @MainActor () -> Void
    public var settingsDidChange: @MainActor (UpdateSettings) -> Void

    public init(
        isManualCheckAvailable: Bool,
        checkForUpdates: @escaping @MainActor () -> Void,
        settingsDidChange: @escaping @MainActor (UpdateSettings) -> Void
    ) {
        self.isManualCheckAvailable = isManualCheckAvailable
        self.checkForUpdates = checkForUpdates
        self.settingsDidChange = settingsDidChange
    }

    @MainActor
    public func performManualCheckIfAvailable() {
        guard isManualCheckAvailable else { return }
        checkForUpdates()
    }
}

public enum GitHubReleaseCheckPolicy {
    public static let shouldRunOnSettingsOpen = false
}

struct UpdatesSection: View {
    @Environment(\.brevTheme) private var theme
    @State private var settings: UpdateSettings
    @State private var githubUpdateState: GitHubUpdateState = .idle

    private let settingsStore: SettingsPersistenceStore
    private let updateActions: SettingsUpdateActions
    /// The installed app version, sourced from CFBundleShortVersionString.
    private let installedVersion: String
    /// Build-time release ring (ADR-0080); read-only in the UI.
    private let ring: UpdateRing

    init(
        settingsStore: SettingsPersistenceStore = .standard,
        updateActions: SettingsUpdateActions = .unavailable,
        installedVersion: String = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0",
        ring: UpdateRing = .stable
    ) {
        self.settingsStore = settingsStore
        self.updateActions = updateActions
        self.installedVersion = installedVersion
        self.ring = ring
        _settings = State(initialValue: settingsStore.updateSettings())
    }

    var body: some View {
        SectionScaffold(
            title: String(localized: "Updates", bundle: .module),
            subtitle: updateActions.isManualCheckAvailable
                ? String(localized: "Choose how Brev keeps itself up to date.", bundle: .module)
                : nil
        ) {
            SettingsGroupStack {
                automaticUpdatesGroup
                versionTypeGroup
            }
        }
        .task {
            guard GitHubReleaseCheckPolicy.shouldRunOnSettingsOpen else { return }
            await runGitHubCheck(forced: false)
        }
    }

    private var automaticUpdatesGroup: some View {
        SettingsGroup(
            title: String(localized: "Automatic updates", bundle: .module),
            subtitle: updateActions.isManualCheckAvailable
                ? String(localized: "Choose when Brev looks for a new version.", bundle: .module)
                : String(localized: "This copy of Brev can't update itself.", bundle: .module),
            symbolName: "clock.arrow.circlepath"
        ) {
            SettingsRowStack(spacing: BrevSpacing.md) {
                if updateActions.isManualCheckAvailable {
                    scheduledCheckRows
                } else {
                    githubCheckRows
                }
            }
        }
    }

    @ViewBuilder
    private var scheduledCheckRows: some View {
        SettingsPickerRow(
            symbolName: "timer",
            title: String(localized: "Update checks", bundle: .module),
            subtitle: settings.cadence.subtitle,
            selection: binding(for: \.cadence)
        ) {
            ForEach(UpdateCheckCadence.allCases) { cadence in
                Text(cadence.title).tag(cadence)
            }
        }

        SettingsInfoCallout(
            symbolName: "network",
            message: String(
                localized: "Update checks contact henrikogaard.github.io.",
                bundle: .module
            ),
            tone: .info
        )

        SettingsButtonRow {
            SettingsButton(
                String(localized: "Check for Updates", bundle: .module),
                systemImage: "arrow.triangle.2.circlepath"
            ) {
                updateActions.performManualCheckIfAvailable()
            }
        }
        .settingsStackedControl()
    }

    /// The fallback check for a copy that cannot update itself: the GitHub
    /// release feed, run only when the user chooses it.
    @ViewBuilder
    private var githubCheckRows: some View {
        SettingsRowLabel(
            symbolName: "arrow.down.circle.dotted",
            title: String(localized: "Latest release", bundle: .module),
            subtitle: String(
                localized: "See whether a newer version is listed on GitHub. Nothing is installed.",
                bundle: .module
            )
        )
        // Where a search for "Update checks" lands in a copy without a schedule.
        .id(String(localized: "Update checks", bundle: .module))

        githubUpdateStateView
            .settingsStackedControl()

        SettingsButtonRow {
            SettingsButton(
                githubUpdateState == .checking ? String(localized: "Checking…", bundle: .module) : String(
                    localized: "Check now",
                    bundle: .module
                ),
                systemImage: "arrow.triangle.2.circlepath"
            ) {
                Task { await runGitHubCheck(forced: true) }
            }
            .disabled(githubUpdateState == .checking)
        }
        .settingsStackedControl()

        SettingsInfoCallout(
            symbolName: "network",
            message: String(
                localized: "Checks api.github.com for the latest Brev release. Only runs when you choose Check now.",
                bundle: .module
            ),
            tone: .info
        )
    }

    private var versionTypeGroup: some View {
        SettingsGroup(
            title: String(localized: "Version type", bundle: .module),
            subtitle: String(
                localized: "Stable and Nightly are separate apps. Download the other one to switch.",
                bundle: .module
            ),
            symbolName: "shippingbox"
        ) {
            SettingsRowStack(spacing: BrevSpacing.md) {
                SettingsRowLabel(symbolName: "shippingbox", title: ring.title, subtitle: ring.subtitle)

                Link(destination: ring.otherRingDownloadURL) {
                    Label(otherRingLinkTitle, systemImage: "arrow.down.circle")
                        .brevFont(.body)
                        .foregroundStyle(theme.semanticAccent.color)
                }
                .settingsStackedControl()
            }
        }
    }

    private var otherRingLinkTitle: String {
        switch ring {
        case .stable:
            return String(localized: "Get Brev Nightly", bundle: .module)
        case .nightly:
            return String(localized: "Get Brev Stable", bundle: .module)
        }
    }

    @ViewBuilder
    private var githubUpdateStateView: some View {
        switch githubUpdateState {
        case .idle:
            EmptyView()
        case .checking:
            HStack(spacing: BrevSpacing.sm) {
                ProgressView().controlSize(.small)
                Text("Checking for updates…", bundle: .module)
                    .brevFont(.body)
                    .foregroundStyle(theme.textSecondary.color)
            }
        case .upToDate(let version):
            Label(String(localized: "Brev \(version) is up to date.", bundle: .module), systemImage: "checkmark.circle.fill")
                .brevFont(.body)
                .foregroundStyle(theme.success.color)
        case .updateAvailable(let latest, let url, _):
            VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                Label(String(localized: "Brev \(latest) is available.", bundle: .module), systemImage: "arrow.down.circle.fill")
                    .brevFont(.subheadline)
                    .foregroundStyle(theme.semanticAccent.color)
                if let url {
                    Link(String(localized: "View release notes →", bundle: .module), destination: url)
                        .brevFont(.body)
                        .foregroundStyle(theme.semanticAccent.color)
                }
            }
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.triangle")
                .brevFont(.caption)
                .foregroundStyle(theme.textSecondary.color)
        }
    }

    private func binding<Value>(
        for keyPath: WritableKeyPath<UpdateSettings, Value>
    ) -> Binding<Value> {
        Binding(
            get: { settings[keyPath: keyPath] },
            set: { newValue in
                settings[keyPath: keyPath] = newValue
                settingsStore.save(settings)
                updateActions.settingsDidChange(settings)
            }
        )
    }

    private func runGitHubCheck(forced: Bool) async {
        guard githubUpdateState != .checking else { return }
        githubUpdateState = .checking
        let checker = GitHubReleaseChecker(repository: GitHubReleaseChecker.brevRepository)
        let state = await checker.check(
            installedVersion: installedVersion,
            throttleInterval: forced ? 0 : 43200
        )
        githubUpdateState = state
    }
}
