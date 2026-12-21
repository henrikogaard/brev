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
    func notificationConsent() async throws {
        let suite = "NotificationConsent-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let title = String(localized: "Sign-in codes and links", bundle: .module)
        let result = try #require(SettingsSearchResult.results(for: title, sections: [.notifications]).first)
        let target = try #require(result.target)
        #expect(target == title)
        var changes: [BrevAccount.ID] = []
        let pane = NotificationSection(
            settingsStore: SettingsPersistenceStore(defaults: defaults),
            accounts: [eligible, unavailable],
            signInAssessmentAvailable: { $0 == eligible.id },
            onSignInCodeConsentChanged: { changes.append($0) },
            authorizationStatus: { .denied }
        )
        .environment(\.settingsSearchTarget, target)

        try await withWindow(pane, defaults: defaults, size: CGSize(width: 320, height: 568)) { window in
            let controls = try await consentSwitchesAfterSearch(in: window)
            let codes = controls[0]
            let links = controls[1]
            try #require(codes.isEnabled && links.isEnabled)
            try #require(!codes.isOn && !links.isOn)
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
            try await withWindow(form, defaults: reopened, size: CGSize(width: 320, height: 852), accessibility: true) { window in
                let controls = switches(in: window)
                #expect(controls.map(\.isOn) == (available ? [false, true] : []))
                try expectVisible(controls, in: window)
            }
        }
        #expect(SignInCodeSettings.load(from: reopened) == saved)
    }

    @available(iOS 18, *)
    @Test("An unavailable account retains its explanation at AX3")
    func unavailableExplanation() async throws {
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
        try await withWindow(row, defaults: defaults, size: CGSize(width: 271, height: 1200), accessibility: true) { window in
            #expect(switches(in: window).isEmpty)
            #expect(lines.count >= 3)
            #expect(!lines.contains(0))
            #expect(lines.contains { $0 > 2 })
        }
    }

    @available(iOS 18, *)
    @Test("Consent titles and the unavailable reason wrap without truncating at AX3", arguments: ["en", "nb"])
    func compactConsentCopy(language: String) async throws {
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
        // The account card gives its rows 216 points inside a 320-point phone.
        // Let the explanation extend down the scroll view as it does in the form.
        let cardWidth: CGFloat = 216
        let card = ScrollView {
            rows.frame(width: cardWidth).frame(maxWidth: .infinity)
        }
        try await withWindow(card, defaults: defaults, size: CGSize(width: 320, height: 852), accessibility: true) { window in
            #expect(lines.count >= 3)
            #expect(lines.filter { $0 > 1 }.count >= 3)
            #expect(!lines.contains(0))
            let controls = switches(in: window)
            #expect(controls.count == 2)
            try expectVisible(controls, in: window, contentWidth: cardWidth)
        }
    }

    private func withWindow(
        _ view: some View,
        defaults: UserDefaults,
        size: CGSize,
        accessibility: Bool = false,
        check: @MainActor (UIWindow) async throws -> Void
    ) async throws {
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
        host.view.frame = CGRect(origin: .zero, size: size)
        host.view.layoutIfNeeded()
        window.layoutIfNeeded()
        // SwiftUI's search and preference tasks need a turn on the main actor.
        try await Task.sleep(for: .milliseconds(400))
        window.layoutIfNeeded()
        try await check(window)
    }

    private func consentSwitchesAfterSearch(in window: UIWindow) async throws -> [UISwitch] {
        let scrollViews = descendants(of: window).compactMap { $0 as? UIScrollView }
        let form = try #require(scrollViews.max(by: { $0.bounds.height < $1.bounds.height }))
        let deadline = ContinuousClock.now + .seconds(5)
        // Let SectionScaffold perform the search scroll. The form starts at
        // -adjustedContentInset.top, and can keep offscreen controls mounted.
        var controls: [UISwitch] = []
        repeat {
            window.layoutIfNeeded()
            let viewport = form.bounds.inset(by: form.adjustedContentInset)
            // Only the eligible account puts both switches in one form row.
            // Never send a value change to the general notification controls.
            let cells = descendants(of: form).filter { $0 is UICollectionViewCell || $0 is UITableViewCell }
            let pair = cells.lazy.map { switches(in: $0) }.first { $0.count == 2 } ?? []
            controls = pair.filter { control in
                let frame = control.convert(control.bounds, to: form)
                return !frame.isEmpty && viewport.contains(frame)
            }
            if form.contentOffset.y + form.adjustedContentInset.top > 0, controls.count == 2 { break }
            try await Task.sleep(for: .milliseconds(20))
        } while ContinuousClock.now < deadline

        let frames = switches(in: form).map { $0.convert($0.bounds, to: window) }
        let detail = "Offset \(form.contentOffset), insets \(form.adjustedContentInset), switch frames \(frames)"
        try #require(form.contentOffset.y + form.adjustedContentInset.top > 0, "\(detail)")
        try #require(controls.count == 2, "\(detail)")
        try expectVisible(controls, in: window)
        return controls
    }

    private func expectVisible(_ controls: [UISwitch], in window: UIWindow, contentWidth: CGFloat? = nil) throws {
        let inset = contentWidth.map { (window.bounds.width - $0) / 2 } ?? 0
        let viewport = window.bounds.insetBy(dx: inset, dy: 0)
        for control in controls {
            let frame = control.convert(control.bounds, to: window)
            try #require(!frame.isEmpty && viewport.contains(frame), "Switch \(frame) outside viewport \(viewport)")
        }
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
