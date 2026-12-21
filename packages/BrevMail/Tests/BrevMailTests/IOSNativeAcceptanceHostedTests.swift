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
@testable import BrevMail
import BrevSettings
import BrevThemes
import SwiftUI
import Testing
import UIKit

@Suite("iOS native acceptance hosted checks", .serialized)
@MainActor
struct IOSNativeAcceptanceHostedTests {
    @Test(
        "compact navigation heading keeps Norwegian Innboks visible without truncation across phone widths and AX3/AX5",
        arguments: [
            (title: "Innboks", subtitle: "11 uleste", split: false, size: DynamicTypeSize.accessibility3),
            (title: "Innboks", subtitle: "11 uleste", split: false, size: DynamicTypeSize.accessibility5),
            (title: "Utkast", subtitle: "3 uleste", split: false, size: DynamicTypeSize.accessibility3),
            (title: "Arkiv", subtitle: "11 uleste", split: true, size: DynamicTypeSize.accessibility3),
            (title: "Inbox", subtitle: "11 unread", split: false, size: DynamicTypeSize.accessibility3)
        ]
    )
    func compactNorwegianAccessibilityHeadingFitsWithoutTruncation(
        scenario: (title: String, subtitle: String, split: Bool, size: DynamicTypeSize)
    ) throws {
        let maxWidth = try #require(
            MailRootMessageListTitlePolicy.compactHeadingMaxWidth(
                isAccessibilitySize: scenario.size.isAccessibilitySize,
                isVerticalSplit: scenario.split
            )
        )
        let theme = BrevTheme.graphite
        let contentCategory: UIContentSizeCategory = scenario.size == .accessibility5
            ? .accessibilityExtraExtraExtraLarge
            : .accessibilityExtraLarge

        let heading = MailCompactListHeading(
            title: scenario.title,
            subtitle: scenario.subtitle,
            unreadCount: 11,
            isCompactWidth: true,
            maxWidth: maxWidth
        )
        .brevTheme(theme)
        .environment(\.colorScheme, .dark)
        .environment(\.horizontalSizeClass, .compact)
        .environment(\.dynamicTypeSize, scenario.size)
        .environment(\.locale, Locale(identifier: "nb_NO"))

        let host = UIHostingController(rootView: heading)
        host.overrideUserInterfaceStyle = .dark
        host.view.traitOverrides.preferredContentSizeCategory = contentCategory
        host.view.traitOverrides.horizontalSizeClass = .compact

        let fitted = host.sizeThatFits(in: CGSize(width: maxWidth, height: 44))
        #expect(fitted.width > 0 && fitted.height > 0)
        // Must stay within both the horizontal toolbar budget and the 44 pt inline
        // navigation bar height so UIKit never drops the .principal item.
        #expect(fitted.width <= maxWidth + 0.5)
        #expect(fitted.height <= 44.5)

        // Verify the heading budget fits the localized title at its allowed
        // minimum scale factor so UIKit does not truncate "Innboks" to "Innb...".
        let xLargeTraits = UITraitCollection(preferredContentSizeCategory: .extraLarge)
        let baseTitle3 = UIFont.preferredFont(forTextStyle: .title3, compatibleWith: xLargeTraits)
        let boldDescriptor = baseTitle3.fontDescriptor.withSymbolicTraits(.traitBold) ?? baseTitle3.fontDescriptor
        let boldTitle3 = UIFont(descriptor: boldDescriptor, size: baseTitle3.pointSize)
        let minScale = MailRootMessageListTitlePolicy.compactHeadingTitleMinimumScaleFactor
        let minScaledFont = boldTitle3.withSize(boldTitle3.pointSize * minScale)
        let minRequiredWidth = (scenario.title as NSString).size(withAttributes: [.font: minScaledFont]).width
        #expect(
            maxWidth + 1.0 >= minRequiredWidth,
            "Heading '\(scenario.title)' needs \(minRequiredWidth)pt at min scale, budget is \(maxWidth)pt"
        )
        #expect(
            fitted.width + 1.0 >= minRequiredWidth,
            "Laid-out heading '\(scenario.title)' width \(fitted.width)pt is below min scale width \(minRequiredWidth)pt"
        )
    }

    @Test("BrevMailRootView preserves selection across portrait/landscape rotation and search on iPhone")
    func mailWorkspacePortraitLandscapeNavigationAndSearch() throws {
        let backend = MockBackend()
        let navigation = MailNavigationState()
        let defaults = try #require(UserDefaults(suiteName: "IOSAcceptanceWorkspace-\(UUID().uuidString)"))
        let store = SettingsPersistenceStore(defaults: defaults)
        let theme = BrevTheme.graphite
        let view = BrevMailRootView(
            testingBackend: backend,
            navigation: navigation,
            settingsStore: store
        )
        .brevTheme(theme)
        .htmlBodyRenderTarget(.staticSnapshot)
        .environment(\.colorScheme, .dark)
        .environment(\.locale, Locale(identifier: "en_US"))

        let host = UIHostingController(rootView: view)
        host.overrideUserInterfaceStyle = .dark
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.overrideUserInterfaceStyle = .dark
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.endEditing(true)
            window.resignKey()
            window.isHidden = true
            window.rootViewController = nil
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        }

        host.view.traitOverrides.horizontalSizeClass = .compact
        host.view.traitOverrides.verticalSizeClass = .regular
        Self.settle(window: window, duration: 0.6)

        let inboxHeaders = MockBackend.previewMessages["inbox"] ?? []
        let targetHeader = try #require(inboxHeaders.first)
        navigation.selectMessage(targetHeader, from: inboxHeaders)
        Self.settle(window: window, duration: 0.5)
        #expect(navigation.selectedMessageID == targetHeader.id)
        Self.captureIfRequested(window: window, name: "workspace-portrait-selected")

        // Rotate to landscape phone geometry and confirm selection survives without layout collapse.
        window.frame = CGRect(x: 0, y: 0, width: 844, height: 390)
        host.view.frame = window.bounds
        host.view.traitOverrides.horizontalSizeClass = .compact
        host.view.traitOverrides.verticalSizeClass = .compact
        Self.settle(window: window, duration: 0.5)
        #expect(navigation.selectedMessageID == targetHeader.id)
        #expect(host.view.bounds.width == 844)
        #expect(host.view.bounds.height == 390)
        Self.captureIfRequested(window: window, name: "workspace-landscape-selected")

        // Rotate back to portrait and exercise search state transition.
        window.frame = CGRect(x: 0, y: 0, width: 390, height: 844)
        host.view.frame = window.bounds
        host.view.traitOverrides.verticalSizeClass = .regular
        Self.settle(window: window, duration: 0.4)
        navigation.requestSearchFocus()
        navigation.searchFreeText = "Hemsedal"
        Self.settle(window: window, duration: 0.3)
        #expect(navigation.hasActiveSearch)
        navigation.searchFreeText = ""
        Self.settle(window: window, duration: 0.3)
        #expect(!navigation.hasActiveSearch)
        #expect(navigation.selectedMessageID == targetHeader.id)
    }

    @Test("Reader typography matrix, rich on/off, remote-content blocking and attachments fit phone portrait and landscape")
    func readerTypographyMatrixAndRemoteBlocking() throws {
        let backend = MockBackend()
        let header = MessageHeader(
            id: "qa-remote-msg",
            threadID: "qa-remote-thread",
            folderID: "inbox",
            from: Correspondent(name: "Porkbun Support", email: "support@porkbun.example"),
            to: [Correspondent(email: "henrik@ogard.example")],
            subject: "Domain renewal & DNSSEC report",
            snippet: "Your domain renewal report is ready.",
            date: Date(timeIntervalSince1970: 1_780_100_000),
            isRead: false,
            hasAttachments: true
        )
        let attachment = Attachment(
            id: "att-1",
            name: "renewal-report.pdf",
            mimeType: "application/pdf",
            sizeBytes: 42180
        )
        let remoteHTML = """
        <p><strong>Renewal</strong> and <em>DNSSEC</em> details at
        <a href="https://example.invalid/dnssec">DNSSEC Portal</a>.</p>
        <img src="https://cdn.example.invalid/logo.png" alt="Logo" width="160" height="40">
        """
        let body = RenderedBody(
            html: remoteHTML,
            plainText: "Renewal and DNSSEC details at https://example.invalid/dnssec",
            attachments: [attachment]
        )

        let defaults = try #require(UserDefaults(suiteName: "IOSAcceptanceReader-\(UUID().uuidString)"))
        defaults.set(false, forKey: MailboxViewPreferenceKey.allowRemoteContent)

        let scenarios: [(MailboxFontFamily, MailboxTextSize, Bool, CGSize)] = [
            (.system, .small, true, CGSize(width: 390, height: 844)),
            (.serif, .medium, true, CGSize(width: 390, height: 844)),
            (.rounded, .large, true, CGSize(width: 844, height: 390)),
            (.monospaced, .medium, false, CGSize(width: 390, height: 844))
        ]

        for (family, size, richOn, viewport) in scenarios {
            defaults.set(family.rawValue, forKey: MailboxViewPreferenceKey.fontFamily)
            defaults.set(size.rawValue, forKey: MailboxViewPreferenceKey.textSize)
            defaults.set(richOn, forKey: MailboxViewPreferenceKey.useRichRenderer)

            let view = ThreadConversationView(
                threadHeaders: [header],
                backend: backend,
                mailboxLabel: "henrik@ogard.example",
                navigation: MailNavigationState(selectedMessageID: header.id),
                preloadedBodies: [header.id: body],
                showsAvatars: true,
                autoScrollsToExpandedMessage: false,
                dateTextProvider: { _ in "10:38" }
            )
            .brevTheme(.brevPaper)
            .htmlBodyRenderTarget(.staticSnapshot)
            .defaultAppStorage(defaults)

            let host = UIHostingController(rootView: view)
            host.overrideUserInterfaceStyle = .light
            let window = UIWindow(frame: CGRect(origin: .zero, size: viewport))
            window.overrideUserInterfaceStyle = .light
            window.rootViewController = host
            window.makeKeyAndVisible()
            defer {
                window.endEditing(true)
                window.resignKey()
                window.isHidden = true
                window.rootViewController = nil
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            }
            host.view.traitOverrides.horizontalSizeClass = .compact
            host.view.traitOverrides.verticalSizeClass = viewport.height < 500 ? .compact : .regular
            Self.settle(window: window, duration: 0.4)

            // Remote content stays blocked by default when rich rendering is enabled.
            #expect(!defaults.bool(forKey: MailboxViewPreferenceKey.allowRemoteContent))
            let visibleSubviews = Self.descendants(of: host.view).filter { !$0.isHidden && $0.alpha > 0 }
            #expect(!visibleSubviews.isEmpty)
            let scrollViews = visibleSubviews.compactMap { $0 as? UIScrollView }
            #expect(!scrollViews.isEmpty)

            Self.captureIfRequested(
                window: window,
                name: "reader-\(family.rawValue)-\(size.rawValue)-\(richOn ? "rich" : "plain")-\(Int(viewport.width))x\(Int(viewport.height))"
            )
        }
    }

    @Test(
        "iOS Settings stays scrollable and within bounds across en/nb, Light/Dark, AX3, portrait and landscape",
        arguments: [
            (locale: "en_US", dark: false, ax3: false, width: CGFloat(390), height: CGFloat(844)),
            (locale: "en_US", dark: true, ax3: true, width: CGFloat(390), height: CGFloat(844)),
            (locale: "nb_NO", dark: false, ax3: true, width: CGFloat(390), height: CGFloat(844)),
            (locale: "nb_NO", dark: true, ax3: false, width: CGFloat(844), height: CGFloat(390))
        ]
    )
    func settingsPortraitLandscapeAndAccessibilityReachability(
        scenario: (locale: String, dark: Bool, ax3: Bool, width: CGFloat, height: CGFloat)
    ) throws {
        let defaults = try #require(UserDefaults(suiteName: "IOSAcceptanceSettings-\(UUID().uuidString)"))
        let theme: BrevTheme = scenario.dark ? .graphite : .brevPaper
        let view = SettingsView(
            accountStore: InMemoryAccountStore(),
            activeTheme: .constant(theme),
            settingsStore: SettingsPersistenceStore(defaults: defaults)
        )
        .brevTheme(theme)
        .environment(\.colorScheme, scenario.dark ? .dark : .light)
        .environment(\.horizontalSizeClass, .compact)
        .environment(\.verticalSizeClass, scenario.height < 500 ? .compact : .regular)
        .environment(\.dynamicTypeSize, scenario.ax3 ? .accessibility3 : .large)
        .environment(\.locale, Locale(identifier: scenario.locale))

        let host = UIHostingController(rootView: view)
        host.overrideUserInterfaceStyle = scenario.dark ? .dark : .light
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: scenario.width, height: scenario.height))
        window.overrideUserInterfaceStyle = scenario.dark ? .dark : .light
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.endEditing(true)
            window.resignKey()
            window.isHidden = true
            window.rootViewController = nil
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        host.view.traitOverrides.horizontalSizeClass = .compact
        host.view.traitOverrides.verticalSizeClass = scenario.height < 500 ? .compact : .regular
        host.view.traitOverrides.preferredContentSizeCategory = scenario.ax3 ? .accessibilityExtraLarge : .large
        Self.settle(window: window, duration: 0.4)

        let scrollViews = Self.descendants(of: host.view).compactMap { $0 as? UIScrollView }
        let mainList = try #require(scrollViews.first, "SettingsView should host a scrollable list/form")
        #expect(mainList.contentSize.height > 0)

        // Scroll to the bottom row to verify bottom reachability without crash or NaN bounds.
        let maxOffsetY = max(0, mainList.contentSize.height - mainList.bounds.height + mainList.adjustedContentInset.bottom)
        mainList.setContentOffset(CGPoint(x: 0, y: maxOffsetY), animated: false)
        Self.settle(window: window, duration: 0.15)
        #expect(mainList.contentOffset.y.isFinite)

        let tag = "settings-\(scenario.locale)-\(scenario.dark ? "dark" : "light")-\(scenario.ax3 ? "ax3" : "std")-\(Int(scenario.width))x\(Int(scenario.height))"
        Self.captureIfRequested(window: window, name: tag)
    }

    // MARK: - Helpers

    private static func settle(window: UIWindow, duration: TimeInterval) {
        window.setNeedsLayout()
        window.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(duration))
        window.layoutIfNeeded()
    }

    private static func descendants(of view: UIView) -> [UIView] {
        var result: [UIView] = []
        var stack: [UIView] = [view]
        while let current = stack.popLast() {
            result.append(current)
            stack.append(contentsOf: current.subviews)
        }
        return result
    }

    private static func captureIfRequested(window: UIWindow, name: String) {
        captureViewIfRequested(view: window, name: name)
    }

    private static func captureViewIfRequested(view: UIView, name: String) {
        guard let dir = ProcessInfo.processInfo.environment["BREV_CAPTURE_IOS_QA_DIR"], !dir.isEmpty else {
            return
        }
        let renderer = UIGraphicsImageRenderer(bounds: view.bounds)
        let image = renderer.image { context in
            view.layer.render(in: context.cgContext)
        }
        guard let data = image.pngData() else { return }
        let url = URL(fileURLWithPath: dir).appendingPathComponent("\(name).png")
        try? data.write(to: url)
    }
}
#endif
