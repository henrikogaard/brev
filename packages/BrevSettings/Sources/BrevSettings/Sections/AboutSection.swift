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
    static let repositoryURL = URL(string: "https://github.com/henrikogaard/brev")!
    static let privacyURL = URL(string: "https://github.com/henrikogaard/brev/blob/main/PRIVACY.md")!
    static let newIssueURL = URL(string: "https://github.com/henrikogaard/brev/issues/new/choose")!

    /// Sparkle ships in the Mac app only, and its licence asks for the notice
    /// to travel with the binary.
    static var sparkleLicense: String? {
        guard let url = Bundle.module.url(forResource: "Sparkle-LICENSE", withExtension: "txt") else { return nil }
        return (try? String(contentsOf: url, encoding: .utf8)).map(unwrapped)
    }

    /// The same text without the line breaks inside paragraphs, which the file has for a fixed width.
    /// Short lines, such as names and headings, keep theirs.
    static func unwrapped(_ text: String) -> String {
        var paragraphs: [String] = []
        var isOpen = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let words = line.trimmingCharacters(in: .whitespaces)
            let startsParagraph = words.first.map { $0.isNumber || $0 == "=" } ?? true
            if isOpen, !startsParagraph {
                paragraphs[paragraphs.count - 1] += " " + words
            } else {
                paragraphs.append(words)
            }
            isOpen = words.count >= 55 && !words.hasSuffix(":")
        }
        return paragraphs.joined(separator: "\n")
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

    /// The version without the build number, for the row that opens the page.
    static var shortVersion: String {
        displayVersion(bundleIdentifier: Bundle.main.bundleIdentifier, infoDictionary: Bundle.main.infoDictionary)
            .components(separatedBy: " ").first ?? ""
    }

    /// The name this build goes by, such as "Brev Nightly".
    static func appName(bundleIdentifier: String?, infoDictionary: [String: Any]?) -> String {
        guard isApp(bundleIdentifier) else { return "Brev" }
        return infoDictionary?["CFBundleDisplayName"] as? String
            ?? infoDictionary?["CFBundleName"] as? String ?? "Brev"
    }

    /// The icon from the Dock or the Home Screen, or nothing where another program hosts the view.
    #if os(macOS)
    @MainActor
    static func appIcon(bundleIdentifier: String?, infoDictionary _: [String: Any]?) -> NSImage? {
        isApp(bundleIdentifier) ? NSApplication.shared.applicationIconImage : nil
    }
    #else
    static func appIcon(bundleIdentifier: String?, infoDictionary: [String: Any]?) -> UIImage? {
        guard isApp(bundleIdentifier),
              let icons = infoDictionary?["CFBundleIcons"] as? [String: Any],
              let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
              let files = primary["CFBundleIconFiles"] as? [String]
        else { return nil }
        return files.last.flatMap(UIImage.init(named:))
    }
    #endif

    private static func isApp(_ bundleIdentifier: String?) -> Bool {
        guard let bundleIdentifier else { return false }
        return !bundleIdentifier.hasPrefix("com.apple.")
    }

    static var infoRows: [AboutSectionInfoRow] {
        [
            AboutSectionInfoRow(label: String(localized: "Author", bundle: .module), value: authorName),
            AboutSectionInfoRow(label: String(localized: "Provided by", bundle: .module), value: providerName),
            AboutSectionInfoRow(label: String(localized: "License", bundle: .module), value: "MIT"),
        ]
    }
}

/// What this copy of Brev is, who makes it, and where to read more or report a problem.
struct AboutSection: View {
    @Environment(\.brevTheme) private var theme
    #if os(macOS)
    @State private var showsLicenses = false
    #endif

    private let updateActions: SettingsUpdateActions
    /// Nil where updates come from the App Store.
    private let ring: UpdateRing?

    init(updateActions: SettingsUpdateActions = .unavailable, ring: UpdateRing? = nil) {
        self.updateActions = updateActions
        self.ring = ring
    }

    static let reportTitle = String(localized: "Report a Problem", bundle: .module)
    static let licensesTitle = String(localized: "Third-party licenses", bundle: .module)

    private var version: String {
        AboutSectionPresentation.displayVersion(
            bundleIdentifier: Bundle.main.bundleIdentifier,
            infoDictionary: Bundle.main.infoDictionary
        )
    }

    var body: some View {
        SectionScaffold(title: SettingsSubpage.about.title) {
            SettingsGroupStack {
                identity
                if let ring { UpdateGroup(updateActions: updateActions, ring: ring) }
                linksGroup
                factsGroup
            }
        }
        #if os(macOS)
        .sheet(isPresented: $showsLicenses) { ThirdPartyLicensesSheet { showsLicenses = false } }
        #endif
    }

    private var linksGroup: some View {
        SettingsGroup {
            SettingsLinkRow(title: Self.reportTitle, destination: AboutSectionPresentation.newIssueURL)
            SettingsLinkRow(
                title: String(localized: "Privacy promise", bundle: .module),
                destination: AboutSectionPresentation.privacyURL
            )
            SettingsLinkRow(
                title: String(localized: "Source code", bundle: .module),
                destination: AboutSectionPresentation.repositoryURL
            )
        }
    }

    private var factsGroup: some View {
        SettingsGroup {
            ForEach(AboutSectionPresentation.infoRows, id: \.label) { row in
                SettingsValueRow(title: row.label, value: row.value)
            }
            #if os(macOS)
            SettingsValueRow(title: Self.licensesTitle, value: "") {
                SettingsButton(String(localized: "Show", bundle: .module)) { showsLicenses = true }
                    .accessibilityLabel(Self.licensesTitle)
            }
            #endif
        }
    }

    /// The icon, the name and the version, as About windows show them.
    private var identity: some View {
        HStack(alignment: .center, spacing: BrevSpacing.lg) {
            icon
                .frame(width: 64, height: 64)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                Text(verbatim: AboutSectionPresentation.appName(
                    bundleIdentifier: Bundle.main.bundleIdentifier, infoDictionary: Bundle.main.infoDictionary
                ))
                .brevFont(.title)
                .foregroundStyle(theme.textPrimary.color)
                Text(String(localized: "about.version", defaultValue: "Version \(version)", bundle: .module))
                    .settingsListDetail()
                    .foregroundStyle(theme.textSecondary.color)
                    .textSelection(.enabled)
            }
        }
        .accessibilityElement(children: .combine)
        .frame(maxWidth: .infinity, alignment: .leading)
        #if os(iOS)
            .listRowBackground(Color.clear)
        #endif
    }

    @ViewBuilder
    private var icon: some View {
        if let image = AboutSectionPresentation.appIcon(
            bundleIdentifier: Bundle.main.bundleIdentifier, infoDictionary: Bundle.main.infoDictionary
        ) {
            #if os(macOS)
            Image(nsImage: image).resizable()
            #else
            Image(uiImage: image).resizable()
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            #endif
        } else {
            Image(systemName: "envelope.fill")
                .resizable()
                .scaledToFit()
                .foregroundStyle(theme.accent.color)
                .padding(BrevSpacing.sm)
        }
    }
}

#if os(macOS)
/// Licence text for software that ships inside the Mac app.
struct ThirdPartyLicensesSheet: View {
    @Environment(\.brevTheme) private var theme
    let onClose: () -> Void

    static let title = String(localized: "licenses.title", defaultValue: "Third-Party Licenses", bundle: .module)

    var body: some View {
        BrevDialog(
            Self.title,
            subtitle: String(localized: "Brev uses Sparkle to install updates.", bundle: .module),
            systemImage: "doc.text",
            onClose: onClose
        ) {
            Text(verbatim: AboutSectionPresentation.sparkleLicense ?? "")
                .brevFont(.callout)
                .foregroundStyle(theme.textSecondary.color)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .brevDialogSize(width: 560)
    }
}
#endif
