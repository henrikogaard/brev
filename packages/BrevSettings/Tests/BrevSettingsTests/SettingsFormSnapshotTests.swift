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
import BrevCalendar
@testable import BrevSettings
import BrevThemes
import SnapshotTesting
import SwiftUI
import Testing
import UIKit

/// Compact Settings uses grouped forms. Regular width keeps the category list beside the pane.
@Suite("Settings forms on iOS", .serialized)
@MainActor
struct SettingsFormSnapshotTests {
    enum Variant: String, CaseIterable {
        case light
        case dark
        case ax3

        var isDark: Bool { self == .dark }
        var height: CGFloat { self == .ax3 ? 1800 : 812 }
    }

    private struct Fixture {
        let defaults: UserDefaults
        let store: SettingsPersistenceStore
        let theme: BrevTheme
        let account: BrevAccount
        let accountStore: InMemoryAccountStore
        let suite: String

        init(variant: Variant) throws {
            suite = "SettingsForm-" + UUID().uuidString
            defaults = try #require(UserDefaults(suiteName: suite))
            store = SettingsPersistenceStore(defaults: defaults)
            var settings = AppearanceThemeSettings.defaults
            settings.mode = variant.isDark ? .alwaysDark : .alwaysLight
            settings.save(to: defaults)
            theme = settings.resolvedTheme(prefersDark: variant.isDark)
            account = BrevAccount(id: "demo", displayName: "Henrik Øgård", emailAddress: "henrik@ogard.example")
            accountStore = InMemoryAccountStore(accounts: [account], current: account)
        }

        func cleanUp() { defaults.removePersistentDomain(forName: suite) }
    }

    private func snapshot(
        _ name: String,
        variant: Variant,
        sizeClass: UIUserInterfaceSizeClass = .compact,
        height: CGFloat? = nil,
        _ content: (Fixture) -> some View
    ) throws {
        let fixture = try Fixture(variant: variant)
        defer { fixture.cleanUp() }
        let size = CGSize(width: sizeClass == .regular ? 1024 : 375, height: height ?? variant.height)
        compare(host(content(fixture), fixture, variant), name, variant: variant, sizeClass: sizeClass, size: size)
    }

    /// Like `snapshot`, for a page that fills its rows in `.task`. They run while a window shows it.
    private func loadedSnapshot(_ name: String, height: CGFloat, _ content: (Fixture) -> some View) async throws {
        let fixture = try Fixture(variant: .light)
        defer { fixture.cleanUp() }
        try await loadedSnapshot(host(content(fixture), fixture, .light), name, height: height)
    }

    /// A view with content of its own, once its `.task`s have filled it.
    /// - Parameter startsOver: Whether the view loads everything anew each time it appears. The library shows a view in a
    ///   window of its own to draw it, so this one is drawn where it is.
    func loadedSnapshot(_ view: some View, _ name: String, height: CGFloat, startsOver: Bool = false) async throws {
        let theme = BrevTheme.brevPaper
        try await loadedSnapshot(
            UIHostingController(rootView: view
                .brevTheme(theme)
                .tint(theme.accent.color)
                .environment(\.colorScheme, .light)
                .environment(\.dynamicTypeSize, .large)
                .environment(\.locale, Locale(identifier: "en_US"))
                .environment(\.timeZone, .gmt)),
            name, height: height, startsOver: startsOver
        )
    }

    private func loadedSnapshot(
        _ host: UIViewController, _ name: String, height: CGFloat, startsOver: Bool = false
    ) async throws {
        let size = CGSize(width: 375, height: height)
        let window = UIWindow(frame: CGRect(origin: .zero, size: size))
        if startsOver {
            host.traitOverrides.displayScale = 2
            host.traitOverrides.horizontalSizeClass = .compact
            host.traitOverrides.userInterfaceStyle = .light
        }
        window.rootViewController = host
        window.makeKeyAndVisible()
        // The safe area of the simulator plays no part, as in the library.
        if startsOver { host.view.frame.origin = CGPoint(x: 10000, y: 10000) }
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(500))
        let image = startsOver ? picture(of: host.view) : nil
        window.isHidden = true
        window.rootViewController = nil
        if let image {
            assertSnapshot(of: image, as: .image, named: "\(name)-light", record: Self.record, testName: "forms")
        } else {
            compare(host, name, variant: .light, sizeClass: .compact, size: size)
        }
    }

    private func picture(of view: UIView) -> UIImage {
        view.layoutIfNeeded()
        let format = UIGraphicsImageRendererFormat(for: view.traitCollection)
        return UIGraphicsImageRenderer(bounds: view.bounds, format: format).image { view.layer.render(in: $0.cgContext) }
    }

    private func host(_ content: some View, _ fixture: Fixture, _ variant: Variant) -> UIViewController {
        UIHostingController(rootView: content
            .brevTheme(fixture.theme)
            .tint(fixture.theme.accent.color)
            .environment(\.colorScheme, variant.isDark ? .dark : .light)
            .environment(\.dynamicTypeSize, variant == .ax3 ? .accessibility3 : .large))
    }

    private static var record: SnapshotTestingConfiguration.Record? {
        ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
    }

    private func compare(
        _ host: UIViewController, _ name: String, variant: Variant, sizeClass: UIUserInterfaceSizeClass, size: CGSize
    ) {
        let traits = UITraitCollection(traitsFrom: [
            UITraitCollection(displayScale: 2),
            UITraitCollection(horizontalSizeClass: sizeClass),
            UITraitCollection(userInterfaceStyle: variant.isDark ? .dark : .light)
        ])
        assertSnapshot(
            of: host,
            as: .image(size: size, traits: traits),
            named: "\(name)-\(variant.rawValue)",
            record: Self.record,
            testName: "forms"
        )
    }

    @Test("settings root is one grouped list", arguments: Variant.allCases)
    func root(variant: Variant) throws {
        try snapshot("root", variant: variant) { fixture in
            SettingsRootHost(accountStore: fixture.accountStore, settingsStore: fixture.store)
        }
    }

    @Test("regular width shows the selected category alongside its pane")
    func splitRoot() throws {
        // About the height Settings gets on the smallest iPad on its side.
        try snapshot("split-root", variant: .dark, sizeClass: .regular, height: 700) { fixture in
            SettingsView(
                accountStore: fixture.accountStore,
                activeTheme: .constant(fixture.theme),
                initialAccounts: [fixture.account],
                initialCurrentAccountID: fixture.account.id,
                settingsStore: fixture.store
            )
        }
    }

    @Test("accounts pane is a form", arguments: Variant.allCases)
    func accounts(variant: Variant) throws {
        try snapshot("accounts", variant: variant) { fixture in
            NavigationStack {
                AccountsSection(
                    model: AccountsSettingsModel(
                        accounts: [fixture.account],
                        currentAccountID: fixture.account.id,
                        settingsStore: fixture.store
                    ),
                    settingsStore: fixture.store
                )
                .navigationTitle(SettingsPage.accounts.title)
            }
        }
    }

    @Test("notifications pane is a form", arguments: Variant.allCases)
    func notifications(variant: Variant) throws {
        try snapshot("notifications", variant: variant) { fixture in
            NavigationStack {
                NotificationSection(
                    settingsStore: fixture.store,
                    accounts: [fixture.account],
                    authorizationStatus: { .denied }
                )
                .navigationTitle("Notifications")
            }
        }
    }

    @Test("sign-in code consent shows switches only for assessed accounts", arguments: Variant.allCases)
    func signInCodes(variant: Variant) throws {
        // The after-use picker row (#239) makes the AX3 form taller than the
        // shared 1800 pt canvas, which would cut off the footer.
        try snapshot("signin-codes", variant: variant, height: variant == .ax3 ? 2000 : nil) { fixture in
            let other = BrevAccount(id: "imap", displayName: "Work IMAP", emailAddress: "work@ogard.example")
            return NavigationStack {
                SignInCodesSection(
                    accounts: [fixture.account, other],
                    settingsStore: fixture.store,
                    isAvailable: { $0 == fixture.account.id }
                )
                .navigationTitle(SettingsSubpage.signInCodes.title)
                .navigationBarTitleDisplayMode(.inline)
            }
        }
    }

    @Test("appearance pane is a form", arguments: Variant.allCases)
    func appearance(variant: Variant) throws {
        try snapshot("appearance", variant: variant) { fixture in
            NavigationStack {
                AppearanceSection(
                    activeTheme: .constant(fixture.theme),
                    settingsStore: fixture.store
                )
                .navigationTitle("Appearance")
            }
        }
    }

    @Test("the dark picker previews both terminal palettes", arguments: Variant.allCases)
    func themePicker(variant: Variant) throws {
        var settings = AppearanceThemeSettings.defaults
        settings.selectTheme(.basaltShore)
        try snapshot("themes", variant: variant) { _ in
            ThemePickerSheet(themeSettings: .constant(settings), initialMode: .dark, onSettingsChanged: {})
        }
    }

    @Test("mail setup offers optional sync for DAV services", arguments: Variant.allCases)
    func sourceSetup(variant: Variant) async throws {
        let model = try await PIMSourcesFixture.model()
        try snapshot("source-setup", variant: variant) { _ in
            PIMSourceOnboardingView(
                account: BrevAccount(id: "new", displayName: "Work", emailAddress: "work@example.org"),
                model: model,
                kinds: PIMSourceKind.allCases,
                onFinish: {}
            )
        }
    }

    @Test("the other pages are forms with what their switches do below them", arguments: [
        SettingsPage.mailboxes, .writing, .rules, .ai, .privacy, .storage, .general
    ])
    func page(_ page: SettingsPage) async throws {
        try await loadedSnapshot("page-" + page.rawValue, height: page == .ai ? 1100 : 812) { fixture in
            NavigationStack {
                Self.section(page, fixture).navigationTitle(page.title)
            }
        }
    }

    /// A page with sample answers where it would ask the system or measure files.
    @ViewBuilder
    private static func section(_ page: SettingsPage, _ fixture: Fixture) -> some View {
        let store = fixture.store
        switch page {
        case .mailboxes: MailboxViewSection(settingsStore: store)
        case .writing: ComposeSection(settingsStore: store)
        case .rules: RulesOverviewSection(settingsStore: store)
        case .ai: AISection(
                model: AIAssistantsModel(
                    settingsStore: store,
                    system: .init(availability: { .available }, canRunDownloadedModels: { false }, models: { _ in [] })
                ),
                settingsStore: store
            )
        case .privacy: PrivacySection(settingsStore: store)
        case .storage: StorageSection(
                accounts: [fixture.account],
                backendProvider: { _ in
                    MockBackend(extendedCapabilities: [.localAttachmentIndex], automaticDeliveryEnabled: false)
                },
                settingsStore: store,
                attachmentConsentStore: AttachmentIndexConsentStore(defaults: fixture.defaults),
                loadUsage: { MailStorageUsage(mailBytes: 125_000_000, localFolderBytes: 32_000_000) }
            )
        case .general: GeneralSection(settingsStore: store)
        case .accounts, .appearance, .notifications, .developer: EmptyView()
        }
    }

    @Test("source switches align and collection names wrap at accessibility sizes", arguments: Variant.allCases)
    func pimSources(variant: Variant) async throws {
        let model = try await PIMSourcesFixture.model()
        try snapshot("pim-sources", variant: variant) { fixture in
            NavigationStack {
                CalendarContactsSection(model: model)
                    .defaultAppStorage(fixture.defaults)
                    .navigationTitle(SettingsSubpage.otherSources.title)
                    .navigationBarTitleDisplayMode(.inline)
            }
        }
    }
}

private struct SettingsRootHost: View {
    let accountStore: InMemoryAccountStore
    let settingsStore: SettingsPersistenceStore
    @State private var theme = BrevTheme.brevPaper

    var body: some View {
        SettingsView(
            accountStore: accountStore,
            activeTheme: $theme,
            settingsStore: settingsStore
        )
    }
}
#endif
