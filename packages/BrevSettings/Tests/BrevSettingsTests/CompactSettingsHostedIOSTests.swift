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
import BrevDesign
@testable import BrevSettings
import BrevThemes
import SwiftUI
import Testing
import UIKit

// SwiftUI can handle a switch gesture without registering a UIKit valueChanged
// action. Keep the native switch and expose its mounted binding to the test.
private struct HostedSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Toggle(configuration)
            .toggleStyle(.switch)
            .background(SwitchBindingProbe(binding: configuration.$isOn))
    }
}

private struct SwitchBindingProbe: UIViewRepresentable {
    final class Marker: UIView {
        var binding: Binding<Bool>?
    }

    let binding: Binding<Bool>

    func makeUIView(context: Context) -> Marker {
        let marker = Marker()
        marker.isUserInteractionEnabled = false
        return marker
    }

    func updateUIView(_ marker: Marker, context: Context) {
        marker.binding = binding
    }
}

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
        .toggleStyle(HostedSwitchStyle())

        try await withWindow(pane, defaults: defaults, size: CGSize(width: 320, height: 568)) { window in
            let row = try await consentRowAfterSearch(in: window)
            let controls = switches(in: row)
            try #require(controls.count == 2)
            try #require(controls.allSatisfy { $0.isEnabled && !$0.isOn })
            try expectVisible(controls, in: window)
            let bindings = descendants(of: row).compactMap { $0 as? SwitchBindingProbe.Marker }
                .sorted { $0.convert($0.bounds, to: row).midY < $1.convert($1.bounds, to: row).midY }
                .compactMap(\.binding)
            try #require(bindings.count == 2)
            let codes = bindings[0]
            let links = bindings[1]

            codes.wrappedValue = true
            let first = SignInCodeSettings.load(from: defaults).accountOverride(for: eligible.id)
            #expect(first.codesEnabled && !first.linksEnabled)

            links.wrappedValue = true
            let both = SignInCodeSettings.load(from: defaults).accountOverride(for: eligible.id)
            #expect(both.codesEnabled && both.linksEnabled)
            codes.wrappedValue = false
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

    @Test("Compose format choices use the selected language and retain the same stored values", arguments: ["en", "nb"])
    func composeFormatCopy(language: String) throws {
        let path = try #require(Bundle.module.path(forResource: language, ofType: "lproj"))
        let bundle = try #require(Bundle(path: path))
        let formats = ComposeMessageFormat.allCases
        let titles = formats.map { $0.localizedTitle(in: bundle) }
        #expect(formats.map(\.rawValue) == ["automatic", "richText", "plainText"])
        if language == "nb" {
            #expect(titles == ["Automatisk", "Rik tekst", "Ren tekst"])
        } else {
            #expect(titles == ["Automatic", "Rich Text", "Plain Text"])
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
        // Match accountCard's padding. The narrow text proposal is inside the
        // card and the native switch can draw into that padding.
        let rowWidth: CGFloat = 216
        let cardWidth = rowWidth + 2 * BrevSpacing.md
        let card = ScrollView {
            rows.frame(width: rowWidth).padding(BrevSpacing.md).frame(maxWidth: .infinity)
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

    enum Pane: String, CaseIterable {
        case accounts, notifications, appearance, sources
    }

    private nonisolated static let viewports = [CGSize(width: 390, height: 844), CGSize(width: 844, height: 390)]

    @Test(
        "The last row of each pane scrolls fully into view at AX3 in portrait and landscape",
        arguments: Pane.allCases, viewports
    )
    func lastRowIsReachable(pane: Pane, viewport: CGSize) async throws {
        let suite = "LastRow-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let content = try await paneView(pane, store: SettingsPersistenceStore(defaults: defaults))
        try await withWindow(NavigationStack { content }, defaults: defaults, size: viewport, accessibility: true) { window in
            try await expectLastRowReachable(in: window)
        }
    }

    @Test("The last page in the Settings list clears the search bar at AX3 in portrait and landscape", arguments: viewports)
    func lastPageIsReachable(viewport: CGSize) async throws {
        let suite = "LastPage-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let root = SettingsView(
            accountStore: InMemoryAccountStore(accounts: [eligible], current: eligible),
            activeTheme: .constant(.graphite),
            settingsStore: SettingsPersistenceStore(defaults: defaults)
        )
        try await withWindow(root, defaults: defaults, size: viewport, accessibility: true) { window in
            try await expectLastRowReachable(in: window, minimumRows: 6)
        }
    }

    private func expectLastRowReachable(in window: UIWindow, minimumRows: Int = 1) async throws {
        let lists = descendants(of: window).compactMap { $0 as? UICollectionView }
        let list = try #require(lists.max { $0.contentSize.height < $1.contentSize.height })
        let rows = (0 ..< list.numberOfSections).reduce(0) { $0 + list.numberOfItems(inSection: $1) }
        #expect(rows >= minimumRows, "The list has only \(rows) rows")
        func end() -> CGFloat {
            max(
                list.contentSize.height + list.adjustedContentInset.bottom - list.bounds.height,
                -list.adjustedContentInset.top
            )
        }
        // Rows get their real height when they appear, so the end can move.
        for pass in 0 ..< 40 where pass < 10 || abs(list.contentOffset.y - end()) > 1 {
            list.setContentOffset(CGPoint(x: 0, y: end()), animated: false)
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(abs(list.contentOffset.y - end()) <= 1, "Offset \(list.contentOffset.y) is not the end \(end())")
        let section = try #require((0 ..< list.numberOfSections).last { list.numberOfItems(inSection: $0) > 0 })
        let last = IndexPath(item: list.numberOfItems(inSection: section) - 1, section: section)
        let visible = list.convert(list.bounds.inset(by: list.adjustedContentInset), to: window)
            .intersection(window.bounds)
            .insetBy(dx: -0.5, dy: -0.5)
        func lastRow() throws -> CGRect {
            let cell = try #require(list.cellForItem(at: last), "The last row is not on screen")
            return cell.convert(cell.bounds, to: window)
        }
        var row = try lastRow()
        #expect(row.maxY <= visible.maxY, "Row \(row) ends below \(visible)")
        // A long footer after the last row can push the top of the row off the
        // screen at the very end. People scroll back up to it, so do the same.
        // Offsets round to whole pixels, so aim a point below the edge.
        for _ in 0 ..< 10 where row.minY < visible.minY && row.height <= visible.height {
            list.setContentOffset(CGPoint(x: 0, y: list.contentOffset.y + row.minY - visible.minY - 1), animated: false)
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(50))
            row = try lastRow()
        }
        #expect(row.height > 0 && row.width > 0)
        #expect(row.maxY <= visible.maxY, "Row \(row) ends below \(visible)")
        #expect(row.minX >= visible.minX && row.maxX <= visible.maxX, "Row \(row) is wider than \(visible)")
        // A wrapped row can be taller than a landscape phone.
        #expect(row.minY >= visible.minY || row.height > visible.height, "Row \(row) starts above \(visible)")
        // Setting the offset also works on a list that people cannot scroll.
        #expect(list.isScrollEnabled || list.contentSize.height <= visible.height)
        // A bar drawn over the list without an inset leaves every frame above intact.
        let touched = window.hitTest(CGPoint(x: row.midX, y: row.maxY - 4), with: nil)
        #expect(touched?.isDescendant(of: list) == true, "\(String(describing: touched)) covers the last row")
    }

    @ViewBuilder
    private func paneView(_ pane: Pane, store: SettingsPersistenceStore) async throws -> some View {
        switch pane {
        case .accounts:
            AccountsSection(
                accounts: [eligible, unavailable],
                currentAccountID: eligible.id,
                settingsStore: store,
                onAddAccount: {},
                onSetDefault: { _ in },
                onSignOut: { _ in },
                onRemoveAccount: { _, _ in }
            )
        case .notifications:
            NotificationSection(
                settingsStore: store,
                accounts: [eligible, unavailable],
                authorizationStatus: { .denied }
            )
        case .appearance:
            AppearanceSection(activeTheme: .constant(.graphite), settingsStore: store)
        case .sources:
            try await CalendarContactsSection(model: PIMSourcesFixture.model())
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

    private func consentRowAfterSearch(in window: UIWindow) async throws -> UIView {
        let scrollViews = descendants(of: window).compactMap { $0 as? UIScrollView }
        let form = try #require(scrollViews.max(by: { $0.bounds.height < $1.bounds.height }))
        let deadline = ContinuousClock.now + .seconds(5)
        // Let SectionScaffold perform the search scroll. The form starts at
        // -adjustedContentInset.top, and can keep offscreen controls mounted.
        var row: UIView?
        repeat {
            window.layoutIfNeeded()
            let viewport = form.bounds.inset(by: form.adjustedContentInset)
            // Only the eligible account puts both switches in one form row.
            // Never send a value change to the general notification controls.
            let cells = descendants(of: form).filter { $0 is UICollectionViewCell || $0 is UITableViewCell }
            row = cells.first { cell in
                let controls = switches(in: cell)
                return controls.count == 2 && controls.allSatisfy { control in
                    let frame = control.convert(control.bounds, to: form)
                    return !frame.isEmpty && viewport.contains(frame)
                }
            }
            if form.contentOffset.y + form.adjustedContentInset.top > 0, row != nil { break }
            try await Task.sleep(for: .milliseconds(20))
        } while ContinuousClock.now < deadline

        let frames = switches(in: form).map { $0.convert($0.bounds, to: window) }
        let detail = "Offset \(form.contentOffset), insets \(form.adjustedContentInset), switch frames \(frames)"
        try #require(form.contentOffset.y + form.adjustedContentInset.top > 0, "\(detail)")
        return try #require(row, "\(detail)")
    }

    private func expectVisible(_ controls: [UISwitch], in window: UIWindow, contentWidth: CGFloat? = nil) throws {
        let inset = contentWidth.map { (window.bounds.width - $0) / 2 } ?? 0
        let viewport = window.bounds.insetBy(dx: inset, dy: 0)
        let frames = controls.map { $0.convert($0.bounds, to: window) }
        for frame in frames {
            try #require(!frame.isEmpty && viewport.contains(frame), "Switch \(frame) outside viewport \(viewport)")
        }
        let pixel = 1 / max(window.traitCollection.displayScale, 1)
        for (top, bottom) in zip(frames, frames.dropFirst()) {
            #expect(top.maxY <= bottom.minY)
            #expect(abs(top.maxX - bottom.maxX) <= pixel)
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
