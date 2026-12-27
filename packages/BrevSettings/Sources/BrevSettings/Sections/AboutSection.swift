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
import Foundation
import SwiftUI

struct AboutSectionInfoRow: Equatable {
    let label: String
    let value: String
}

enum AboutSectionPresentation {
    static let authorName = "Henrik Øgård"
    /// The company that provides Brev. The terms and the privacy policy name the same one.
    static let providerName = "Ogard Labs AS"
    static let repositoryDisplayName = "henrikogaard/brev"
    static let repositoryURL = URL(string: "https://github.com/henrikogaard/brev")!
    static let privacyURL = URL(string: "https://github.com/henrikogaard/brev/blob/main/PRIVACY.md")!
    static let newIssueURL = URL(string: "https://github.com/henrikogaard/brev/issues/new/choose")!

    /// Sparkle ships in the Mac app only, and its licence asks for the notice
    /// to travel with the binary.
    static var sparkleLicense: String? {
        guard let url = Bundle.module.url(forResource: "Sparkle-LICENSE", withExtension: "txt") else { return nil }
        return try? String(contentsOf: url, encoding: .utf8)
    }

    static func displayVersion(
        bundleIdentifier: String?,
        infoDictionary: [String: Any]?
    ) -> String {
        // Test-runner hosts (e.g. `xcodebuild`'s `xctest`) expose Xcode's own
        // version in `Bundle.main`, causing snapshot baselines to drift between
        // `swift test` and `xcodebuild` and across Xcode upgrades.
        if let bundleIdentifier, bundleIdentifier.hasPrefix("com.apple.dt.xctest") {
            return "0.0 (0)"
        }
        let short = infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0"
        let build = infoDictionary?["CFBundleVersion"] as? String ?? "0"
        return "\(short) (\(build))"
    }

    #if os(macOS)
    /// The name this build goes by, such as "Brev Nightly".
    static func appName(bundleIdentifier: String?, infoDictionary: [String: Any]?) -> String {
        guard isApp(bundleIdentifier) else { return "Brev" }
        return infoDictionary?["CFBundleDisplayName"] as? String
            ?? infoDictionary?["CFBundleName"] as? String ?? "Brev"
    }

    /// The icon from the Dock, or nothing where another program hosts the view.
    @MainActor
    static func appIcon(bundleIdentifier: String?) -> NSImage? {
        isApp(bundleIdentifier) ? NSApplication.shared.applicationIconImage : nil
    }

    private static func isApp(_ bundleIdentifier: String?) -> Bool {
        guard let bundleIdentifier else { return false }
        return !bundleIdentifier.hasPrefix("com.apple.")
    }
    #endif

    static func infoRows(version: String) -> [AboutSectionInfoRow] {
        [
            AboutSectionInfoRow(label: String(localized: "Version", bundle: .module), value: version),
            AboutSectionInfoRow(label: String(localized: "License", bundle: .module), value: "MIT"),
            AboutSectionInfoRow(label: String(localized: "Author", bundle: .module), value: authorName),
            AboutSectionInfoRow(label: String(localized: "Provided by", bundle: .module), value: providerName)
        ]
    }
}

struct AboutSection: View {
    @Environment(\.brevTheme) private var theme
    #if os(macOS)
    @State private var showsLicenses = false
    #endif
    @Environment(\.openURL) private var openURL

    private var version: String {
        AboutSectionPresentation.displayVersion(
            bundleIdentifier: Bundle.main.bundleIdentifier,
            infoDictionary: Bundle.main.infoDictionary
        )
    }

    var body: some View {
        SectionScaffold(title: String(localized: "About", bundle: .module)) {
            VStack(alignment: .leading, spacing: Self.blockSpacing) {
                #if os(macOS)
                identity
                #endif
                VStack(alignment: .leading, spacing: BrevSpacing.sm) {
                    ForEach(infoRows, id: \.label) { item in
                        row(label: item.label, value: item.value)
                        Rectangle().fill(theme.separator.color).frame(height: 1)
                    }
                    linkRow(
                        label: String(localized: "Repository", bundle: .module),
                        title: AboutSectionPresentation.repositoryDisplayName,
                        destination: AboutSectionPresentation.repositoryURL
                    )
                    #if os(macOS)
                    Rectangle().fill(theme.separator.color).frame(height: 1)
                    linkRow(
                        label: String(localized: "Privacy promise", bundle: .module),
                        title: "PRIVACY.md",
                        destination: AboutSectionPresentation.privacyURL
                    )
                    #endif
                }
                .settingsGroupedSurface()

                SettingsButtonRow {
                    SettingsButton("Report a Problem", bundle: .module) {
                        openURL(AboutSectionPresentation.newIssueURL)
                    }
                    #if os(macOS)
                    SettingsButton("Third-Party Licenses", bundle: .module) {
                        showsLicenses = true
                    }
                    #endif
                }

                #if os(iOS)
                Text("Brev is free software. You can read the source code and the privacy promise on GitHub.", bundle: .module)
                    .brevFont(.footnote)
                    .foregroundStyle(theme.textSecondary.color)
                    .padding(.top, BrevSpacing.sm)
                #endif
            }
        }
        #if os(macOS)
        .sheet(isPresented: $showsLicenses) { ThirdPartyLicensesSheet() }
        #endif
    }

    #if os(macOS)
    private static let blockSpacing = BrevSpacing.lg
    #else
    private static let blockSpacing = BrevSpacing.sm
    #endif

    /// The Mac shows the version beside the icon instead of in the list.
    private var infoRows: [AboutSectionInfoRow] {
        let rows = AboutSectionPresentation.infoRows(version: version)
        #if os(macOS)
        return Array(rows.dropFirst())
        #else
        return rows
        #endif
    }

    #if os(macOS)
    private var identity: some View {
        HStack(alignment: .center, spacing: BrevSpacing.lg) {
            Group {
                if let icon = AboutSectionPresentation.appIcon(bundleIdentifier: Bundle.main.bundleIdentifier) {
                    Image(nsImage: icon).resizable()
                } else {
                    Image(systemName: "envelope.fill")
                        .resizable()
                        .scaledToFit()
                        .foregroundStyle(theme.accent.color)
                        .padding(BrevSpacing.md)
                }
            }
            .frame(width: 72, height: 72)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                Text(verbatim: AboutSectionPresentation.appName(
                    bundleIdentifier: Bundle.main.bundleIdentifier, infoDictionary: Bundle.main.infoDictionary
                ))
                .brevFont(.title)
                .foregroundStyle(theme.textPrimary.color)
                Text(String(localized: "about.version", defaultValue: "Version \(version)", bundle: .module))
                    .brevFont(.callout)
                    .foregroundStyle(theme.textSecondary.color)
                    .textSelection(.enabled)
                Text("Free software for reading and writing mail.", bundle: .module)
                    .brevFont(.callout)
                    .foregroundStyle(theme.textSecondary.color)
            }
        }
        .accessibilityElement(children: .contain)
    }
    #endif

    private func row(label: String, value: String) -> some View {
        HStack {
            Text(label)
                .brevFont(.subheadline)
                .foregroundStyle(theme.textSecondary.color)
            Spacer()
            Text(value)
                .brevFont(.subheadline)
                .foregroundStyle(theme.textPrimary.color)
        }
    }

    private func linkRow(label: String, title: String, destination: URL) -> some View {
        HStack {
            Text(label)
                .brevFont(.subheadline)
                .foregroundStyle(theme.textSecondary.color)
            Spacer()
            Link(destination: destination) {
                HStack(spacing: BrevSpacing.xxs) {
                    Text(title)
                    #if os(macOS)
                    Image(systemName: "arrow.up.right")
                        .imageScale(.small)
                        .accessibilityHidden(true)
                    #endif
                }
                .brevFont(.subheadline)
                .foregroundStyle(theme.accent.color)
            }
        }
    }
}

#if os(macOS)
/// Licence text for software that ships inside the Mac app.
struct ThirdPartyLicensesSheet: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.md) {
            Text("Brev uses Sparkle to install updates.", bundle: .module)
                .brevFont(.headline)
                .foregroundStyle(theme.textPrimary.color)
            ScrollView {
                Text(verbatim: AboutSectionPresentation.sparkleLicense ?? "")
                    .brevFont(.footnote)
                    .foregroundStyle(theme.textSecondary.color)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack {
                Spacer()
                SettingsButton("Done", bundle: .module) { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(BrevSpacing.lg)
        .frame(width: 560, height: 480)
        .background(theme.bgPrimary.color)
    }
}
#endif
