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

#if os(iOS)
import BrevBackend
@testable import BrevSettings
import BrevThemes
import SnapshotTesting
import SwiftUI
import Testing
import UIKit

@Suite("Compact settings rows", .serialized)
@MainActor
struct CompactSettingsRowSnapshotTests {
    private static var recording: SnapshotTestingConfiguration.Record? {
        ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
    }

    @Test("appearance controls stay readable with an accent of the page's own color", arguments: [false, true])
    func customAccentAppearance(dark: Bool) throws {
        let suite = "CustomAccentAppearance-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var settings = AppearanceThemeSettings.defaults
        settings.mode = dark ? .alwaysDark : .alwaysLight
        settings.accentSource = .custom
        settings.accentHex = dark ? "#000000" : "#FFFFFF"
        settings.save(to: defaults)
        let theme = settings.resolvedTheme(prefersDark: dark)
        let view = AppearanceSection(
            activeTheme: .constant(theme),
            settingsStore: SettingsPersistenceStore(defaults: defaults)
        )
        .brevTheme(theme)
        .tint(theme.accent.color)
        .environment(\.colorScheme, dark ? .dark : .light)
        .background(theme.bgPrimary.color)
        let host = UIHostingController(rootView: view)
        assertSnapshot(of: host, as: .image(size: CGSize(width: 375, height: 1100),
                                            traits: .init(displayScale: 2)),
                       named: dark ? "custom-accent-dark" : "custom-accent-light", record: Self.recording)
    }

    @Test("a value too long for the line starts where its title does")
    func longChoice() {
        let choices = [
            ("Undo send", "10 seconds"),
            ("Default mailbox", "henrik.with.a.long.name@ogard.example"),
            ("Keep mail", "Everything from the last 12 months, with attachments")
        ]
        let view = SectionScaffold(title: "Choices") {
            SettingsGroup {
                ForEach(choices, id: \.0) { title, value in
                    SettingsPickerRow(title: title, selection: .constant(value)) {
                        Text(verbatim: value).tag(value)
                    }
                }
            }
        }
        .brevTheme(.brevPaper)
        .tint(BrevTheme.brevPaper.accent.color)
        .environment(\.colorScheme, .light)
        let host = UIHostingController(rootView: view)
        assertSnapshot(of: host, as: .image(size: CGSize(width: 375, height: 300),
                                            traits: .init(displayScale: 2)),
                       named: "long-choice", record: Self.recording)
    }

    @Test("signature name and controls fit a narrow phone", arguments: [320.0, 375.0])
    func compactSignature(width: Double) throws {
        let defaults = try #require(UserDefaults(suiteName: "CompactSignatures-" + UUID().uuidString))
        let store = SettingsPersistenceStore(defaults: defaults)
        var settings = SignatureSettings.defaults
        _ = settings.addSignature(name: "Work signature", body: "Best regards", isEnabled: true)
        store.save(settings)
        let host = UIHostingController(rootView: SignatureSection(settingsStore: store)
            .brevTheme(.brevMonoLight).environment(\.colorScheme, .light))
        assertSnapshot(of: host, as: .image(size: CGSize(width: width, height: 900),
                                            traits: .init(displayScale: 2)),
                       named: "signature-\(Int(width))", record: Self.recording)
    }

    @Test("templates and rules fit a narrow phone", arguments: ["templates", "rules"])
    func compactItems(page: String) throws {
        let suite = "CompactItems-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = SettingsPersistenceStore(defaults: defaults)
        var templates = MessageTemplateSettings.defaults
        templates.templates = [
            MessageTemplate(name: "Delivery follow-up", body: "Thanks for the update. Please confirm delivery.")
        ]
        store.save(templates)
        var rules = LocalRulesSettings.defaults
        rules.add(ServerRule(id: "rule", name: "Invoices from suppliers", isEnabled: true,
                             conditions: [.subjectContains("Invoice")], actions: [.flag]))
        store.save(rules)
        let view = NavigationStack {
            if page == "templates" {
                TemplatesSection(settingsStore: store)
            } else {
                RulesSection(settingsStore: store, accounts: [], currentAccountID: nil) { _ in nil }
            }
        }
        .brevTheme(.brevMonoLight)
        .environment(\.colorScheme, .light)
        let host = UIHostingController(rootView: view)
        assertSnapshot(of: host, as: .image(size: CGSize(width: 320, height: 568),
                                            traits: .init(displayScale: 2)),
                       named: "\(page)-320", record: Self.recording)
    }
}
#endif
