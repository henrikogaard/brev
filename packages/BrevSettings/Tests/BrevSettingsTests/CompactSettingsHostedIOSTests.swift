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
import SwiftUI
import Testing
import UIKit

/// Exercises the native controls independently of the runtime-specific pixel baselines.
@Suite("Compact Settings on iOS", .serialized)
@MainActor
struct CompactSettingsHostedIOSTests {
    private let eligible = BrevAccount(id: "eligible", displayName: "Home", emailAddress: "a@example.test")
    private let unavailable = BrevAccount(id: "unavailable", displayName: "Work", emailAddress: "b@example.test")

    @Test("Notifications search reaches the eligible account and its switches save independent consent")
    func notificationConsent() throws {
        let suite = "NotificationConsent-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let title = String(localized: "Sign-in codes and links", bundle: .module)
        let result = try #require(SettingsSearchResult.results(for: title, sections: [.notifications]).first)
        let target = try #require(result.target)
        var changes: [BrevAccount.ID] = []
        let pane = NotificationSection(
            settingsStore: SettingsPersistenceStore(defaults: defaults),
            accounts: [eligible, unavailable],
            signInAssessmentAvailable: { $0 == eligible.id },
            onSignInCodeConsentChanged: { changes.append($0) },
            authorizationStatus: { .denied }
        )
        .environment(\.settingsSearchTarget, target)

        try withWindow(pane, defaults: defaults, size: CGSize(width: 320, height: 568)) { window in
            let form = try #require(descendants(of: window).compactMap { $0 as? UIScrollView }.first)
            try #require(form.contentOffset.y > 0)
            let controls = switches(in: form).filter { window.bounds.contains($0.convert($0.bounds, to: window)) }
            try #require(controls.count == 2)
            let codes = controls[0]
            let links = controls[1]
            #expect(codes.isEnabled && links.isEnabled)
            #expect(!codes.isOn && !links.isOn)
            #expect(codes.convert(codes.bounds, to: window).maxY <= links.convert(links.bounds, to: window).minY)

            codes.setOn(true, animated: false)
            codes.sendActions(for: .valueChanged)
            let first = SignInCodeSettings.load(from: defaults).accountOverride(for: eligible.id)
            #expect(first.codesEnabled && !first.linksEnabled)

            links.setOn(true, animated: false)
            links.sendActions(for: .valueChanged)
            codes.setOn(false, animated: false)
            codes.sendActions(for: .valueChanged)
            #expect(changes == [eligible.id, eligible.id, eligible.id])
        }

        let reopened = try #require(UserDefaults(suiteName: suite))
        let saved = SignInCodeSettings.load(from: reopened)
        #expect(saved.accountOverrides[unavailable.id] == nil)
        let consent = saved.accountOverride(for: eligible.id)
        #expect(!consent.codesEnabled && consent.linksEnabled)

        // A saved preference must never grant the capability to present a switch.
        for available in [true, false] {
            let form = Form {
                SignInCodeSettingsGroup(
                    accounts: [eligible],
                    settingsStore: SettingsPersistenceStore(defaults: reopened),
                    isAvailable: { _ in available }
                )
            }
            withWindow(form, defaults: reopened, size: CGSize(width: 320, height: 852), accessibility: true) { window in
                let controls = switches(in: window)
                #expect(controls.map(\.isOn) == (available ? [false, true] : []))
                #expect(controls.allSatisfy { window.bounds.contains($0.convert($0.bounds, to: window)) })
            }
        }
        #expect(SignInCodeSettings.load(from: reopened) == saved)
    }

    @available(iOS 18, *)
    @Test("An unavailable account retains its explanation at AX3")
    func unavailableExplanation() throws {
        let suite = "UnavailableConsent-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let group = SignInCodeSettingsGroup(
            accounts: [unavailable],
            settingsStore: SettingsPersistenceStore(defaults: defaults),
            isAvailable: { _ in false }
        )
        // Read just the account row. The section footer also wraps, even if the reason disappears.
        var lines: [Int] = []
        let row = VStack {
            ForEach(sections: group) { section in
                section.content
            }
        }
        .onPreferenceChange(Text.LayoutKey.self) { layouts in
            lines = layouts.map { $0.layout.isTruncated ? 0 : $0.layout.count }
        }
        withWindow(row, defaults: defaults, size: CGSize(width: 271, height: 1200), accessibility: true) { window in
            #expect(switches(in: window).isEmpty)
            #expect(lines.count >= 3)
            #expect(!lines.contains(0))
            #expect(lines.contains { $0 > 2 })
        }
    }

    @available(iOS 18, *)
    @Test("Consent titles and the unavailable reason wrap without truncating at AX3", arguments: ["en", "nb"])
    func compactConsentCopy(language: String) throws {
        let suite = "ConsentCopy-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        // The pane passes resolved Strings to its rows. Changing the SwiftUI locale alone
        // would still measure the process language in both cases.
        let path = try #require(Bundle.module.path(forResource: language, ofType: "lproj"))
        let bundle = try #require(Bundle(path: path))
        let codes = String(localized: "Show one-time codes", bundle: bundle)
        let links = String(localized: "Show sign-in links", bundle: bundle)
        let reason = String(
            localized: "Not available for this account yet. Brev only enables this where the provider's sender checks have been verified.",
            bundle: bundle
        )
        if language == "nb" {
            #expect(codes == "Vis engangskoder")
            #expect(links == "Vis innloggingslenker")
            #expect(reason.hasPrefix("Ikke tilgjengelig"))
        }
        var lines: [Int] = []
        let rows = VStack {
            SettingsToggleRow(symbolName: "number", title: codes, subtitle: "", isOn: .constant(false))
            SettingsToggleRow(symbolName: "link", title: links, subtitle: "", isOn: .constant(false))
            SettingsInfoCallout(symbolName: "lock.shield", message: reason, tone: .info)
        }
        .environment(\.locale, Locale(identifier: language))
        .onPreferenceChange(Text.LayoutKey.self) { layouts in
            lines = layouts.map { $0.layout.isTruncated ? 0 : $0.layout.count }
        }
        // Padded content width on a 320 pt phone, with room for every line vertically.
        withWindow(rows, defaults: defaults, size: CGSize(width: 216, height: 1600), accessibility: true) { window in
            #expect(lines.count >= 3)
            #expect(lines.filter { $0 > 1 }.count >= 3)
            #expect(!lines.contains(0))
            let controls = switches(in: window)
            #expect(controls.count == 2)
            #expect(controls.allSatisfy { window.bounds.contains($0.convert($0.bounds, to: window)) })
        }
    }

    private func withWindow(
        _ view: some View,
        defaults: UserDefaults,
        size: CGSize,
        accessibility: Bool = false,
        check: (UIWindow) throws -> Void
    ) rethrows {
        let content = view
            .defaultAppStorage(defaults)
            .brevTheme(accessibility ? .graphite : .brevPaper)
            .environment(\.horizontalSizeClass, .compact)
            .environment(\.dynamicTypeSize, accessibility ? .accessibility3 : .large)
            .environment(\.colorScheme, accessibility ? .dark : .light)
        let host = UIHostingController(rootView: content)
        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        window.overrideUserInterfaceStyle = accessibility ? .dark : .light
        window.rootViewController = host
        host.view.traitOverrides.horizontalSizeClass = .compact
        host.view.traitOverrides.preferredContentSizeCategory = accessibility ? .accessibilityExtraLarge : .large
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        window.layoutIfNeeded()
        try check(window)
    }

    private func switches(in view: UIView) -> [UISwitch] {
        descendants(of: view).compactMap { $0 as? UISwitch }
            .sorted { $0.convert($0.bounds, to: view).midY < $1.convert($1.bounds, to: view).midY }
    }

    private func descendants(of view: UIView) -> [UIView] {
        view.subviews.flatMap { [$0] + descendants(of: $0) }
    }
}
#endif
