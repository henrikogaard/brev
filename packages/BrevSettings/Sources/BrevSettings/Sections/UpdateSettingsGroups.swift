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

/// The version on this Mac, a check for a newer one, and where the other app is (ADR-0080).
///
/// A copy that cannot update itself reads the GitHub release feed, only when asked.
struct UpdateGroup: View {
    @Environment(\.openURL) private var openURL
    @State private var check: GitHubUpdateState

    private let updateActions: SettingsUpdateActions
    private let ring: UpdateRing
    private let installedVersion: String

    /// - Parameters:
    ///   - ring: Which of the two apps this is, Stable or Nightly.
    ///   - installedVersion: The app's version, from CFBundleShortVersionString.
    ///   - initialCheck: What the last check found; tests start with an answer.
    init(
        updateActions: SettingsUpdateActions,
        ring: UpdateRing,
        installedVersion: String = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0",
        initialCheck: GitHubUpdateState = .idle
    ) {
        self.updateActions = updateActions
        self.ring = ring
        self.installedVersion = installedVersion
        _check = State(initialValue: initialCheck)
    }

    private var other: UpdateRing { ring == .stable ? .nightly : .stable }

    var body: some View {
        SettingsGroup(
            title: String(localized: "Updates", bundle: .module),
            subtitle: updateActions.isManualCheckAvailable
                ? ""
                : String(
                    localized: "This copy can’t update itself. Check Now asks api.github.com for the newest version and installs nothing.",
                    bundle: .module
                )
        ) {
            SettingsValueRow(
                title: String(localized: "Installed version", bundle: .module), value: "\(installedVersion) · \(ring.title)"
            ) {
                SettingsButton(
                    check == .checking
                        ? String(localized: "Checking…", bundle: .module)
                        : String(localized: "Check Now", bundle: .module)
                ) {
                    if updateActions.isManualCheckAvailable {
                        updateActions.performManualCheckIfAvailable()
                    } else {
                        Task { await checkGitHub() }
                    }
                }
                .disabled(check == .checking)
            }
            result
            SettingsLinkRow(title: other.downloadTitle, subtitle: other.subtitle, destination: ring.otherRingDownloadURL)
        }
    }

    /// What the check at GitHub found. A copy that updates itself shows this in its own window.
    @ViewBuilder
    private var result: some View {
        switch check {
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

    private func checkGitHub() async {
        guard check != .checking else { return }
        check = .checking
        check = await GitHubReleaseChecker(repository: GitHubReleaseChecker.brevRepository)
            .check(installedVersion: installedVersion, throttleInterval: 0)
    }
}
