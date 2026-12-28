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

/// Looks for a new version now. A copy that cannot update itself reads the GitHub
/// release feed instead, only when asked.
struct UpdateCheckGroup: View {
    @Environment(\.brevTheme) private var theme
    @State private var githubUpdateState: GitHubUpdateState = .idle

    let updateActions: SettingsUpdateActions
    /// The installed app version, sourced from CFBundleShortVersionString.
    var installedVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"

    var body: some View {
        if updateActions.isManualCheckAvailable {
            SettingsButtonRow {
                SettingsButton(
                    String(localized: "Check for Updates", bundle: .module), systemImage: "arrow.triangle.2.circlepath"
                ) {
                    updateActions.performManualCheckIfAvailable()
                }
            }
        } else {
            SettingsGroup(
                title: String(localized: "Updates", bundle: .module),
                subtitle: String(
                    localized: "This copy of Brev can't update itself. The check asks api.github.com for the latest version and installs nothing.",
                    bundle: .module
                )
            ) {
                githubUpdateResult
                SettingsButton(
                    githubUpdateState == .checking
                        ? String(localized: "Checking…", bundle: .module)
                        : String(localized: "Check now", bundle: .module),
                    systemImage: "arrow.triangle.2.circlepath"
                ) {
                    Task { await runGitHubCheck() }
                }
                .disabled(githubUpdateState == .checking)
            }
        }
    }

    @ViewBuilder
    private var githubUpdateResult: some View {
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

    private func runGitHubCheck() async {
        guard githubUpdateState != .checking else { return }
        githubUpdateState = .checking
        let checker = GitHubReleaseChecker(repository: GitHubReleaseChecker.brevRepository)
        let state = await checker.check(
            installedVersion: installedVersion,
            throttleInterval: 0
        )
        githubUpdateState = state
    }
}

/// Which of the two apps this is, Stable or Nightly, and where to get the other (ADR-0080).
struct VersionTypeGroup: View {
    @Environment(\.brevTheme) private var theme
    let ring: UpdateRing

    var body: some View {
        SettingsGroup(
            title: String(localized: "Version type", bundle: .module),
            subtitle: String(
                localized: "Stable and Nightly are separate apps. Download the other one to switch.",
                bundle: .module
            )
        ) {
            SettingsRowLabel(title: ring.title, subtitle: ring.subtitle)
            Link(destination: ring.otherRingDownloadURL) {
                Label(otherRingLinkTitle, systemImage: "arrow.down.circle")
                    .brevFont(.body, desktopSize: SettingsLayout.rowTitleSize)
                    .foregroundStyle(theme.semanticAccent.color)
            }
        }
    }

    private var otherRingLinkTitle: String {
        switch ring {
        case .stable: String(localized: "Get Brev Nightly", bundle: .module)
        case .nightly: String(localized: "Get Brev Stable", bundle: .module)
        }
    }
}
