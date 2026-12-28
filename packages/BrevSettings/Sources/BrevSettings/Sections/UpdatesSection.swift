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

/// Which version this is, when Brev looks for a new one, and where the other kind of version is.
struct UpdatesSection: View {
    @State private var settings: UpdateSettings
    @State private var githubUpdateState: GitHubUpdateState
    @Environment(\.openURL) private var openURL

    private let settingsStore: SettingsPersistenceStore
    private let updateActions: SettingsUpdateActions
    /// The installed app version, sourced from CFBundleShortVersionString.
    private let installedVersion: String
    /// Build-time release ring (ADR-0080); read-only in the UI.
    private let ring: UpdateRing

    static let versionTitle = String(localized: "Installed version", bundle: .module)
    static let scheduleTitle = String(localized: "Check for updates", bundle: .module)

    init(
        settingsStore: SettingsPersistenceStore = .standard,
        updateActions: SettingsUpdateActions = .unavailable,
        installedVersion: String = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0",
        ring: UpdateRing = .stable,
        initialCheck: GitHubUpdateState = .idle
    ) {
        self.settingsStore = settingsStore
        self.updateActions = updateActions
        self.installedVersion = installedVersion
        self.ring = ring
        _settings = State(initialValue: settingsStore.updateSettings())
        _githubUpdateState = State(initialValue: initialCheck)
    }

    /// Names the server that is asked, since every check leaves this Mac.
    private var subtitle: String {
        updateActions.isManualCheckAvailable
            ? String(localized: "Brev looks for new versions at henrikogaard.github.io.", bundle: .module)
            : String(
                localized: "This copy can’t update itself. Check Now asks api.github.com for the newest version and installs nothing.",
                bundle: .module
            )
    }

    var body: some View {
        SectionScaffold(title: String(localized: "Updates", bundle: .module), subtitle: subtitle) {
            SettingsGroupStack {
                versionGroup
                otherRingGroup
            }
        }
        .task {
            guard GitHubReleaseCheckPolicy.shouldRunOnSettingsOpen else { return }
            await runGitHubCheck(forced: false)
        }
    }

    private var versionGroup: some View {
        SettingsGroup(title: "", subtitle: "", symbolName: "clock.arrow.circlepath") {
            SettingsRowStack {
                SettingsValueRow(
                    symbolName: "app.badge.checkmark", title: Self.versionTitle, value: "\(installedVersion) · \(ring.title)"
                ) {
                    SettingsButton(
                        githubUpdateState == .checking
                            ? String(localized: "Checking…", bundle: .module)
                            : String(localized: "Check Now", bundle: .module)
                    ) {
                        if updateActions.isManualCheckAvailable {
                            updateActions.performManualCheckIfAvailable()
                        } else {
                            Task { await runGitHubCheck(forced: true) }
                        }
                    }
                    .disabled(githubUpdateState == .checking)
                }
                checkResult
                if updateActions.isManualCheckAvailable {
                    SettingsPickerRow(
                        symbolName: "timer", title: Self.scheduleTitle, subtitle: "", selection: binding(for: \.cadence)
                    ) {
                        ForEach(UpdateCheckCadence.allCases) { Text(verbatim: $0.title).tag($0) }
                    }
                }
            }
        }
    }

    /// What the check at GitHub found. A copy that updates itself shows this in its own window.
    @ViewBuilder
    private var checkResult: some View {
        switch githubUpdateState {
        case .idle, .checking:
            EmptyView()
        case .upToDate:
            BrevInlineStatus(message: String(localized: "This is the newest version.", bundle: .module), tone: .success)
                .settingsStatusPlacement()
        case .updateAvailable(let latest, let page, _):
            BrevInlineStatus(
                message: String(localized: "Brev \(latest) is available.", bundle: .module),
                tone: .info,
                actionTitle: page == nil ? nil : String(localized: "Open Download Page", bundle: .module),
                onAction: page.map { page in { openURL(page) } }
            )
            .settingsStatusPlacement()
        case .failed(let message):
            BrevInlineStatus(
                message: String(localized: "Couldn’t check for updates. \(message)", bundle: .module), tone: .warning,
                lineLimit: nil
            )
            .settingsStatusPlacement()
        }
    }

    private var otherRingGroup: some View {
        let other: UpdateRing = ring == .stable ? .nightly : .stable
        return SettingsGroup(title: "", subtitle: "", symbolName: "shippingbox") {
            SettingsLinkRow(
                symbolName: "arrow.down.circle",
                title: other.downloadTitle,
                subtitle: other.subtitle,
                destination: ring.otherRingDownloadURL
            )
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
