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
import WebKit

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

    @Test("iPad accessibility headings fit the list toolbar with Compose in either location", arguments: [
        (CGFloat(320), false, DynamicTypeSize.accessibility3),
        (CGFloat(340), true, DynamicTypeSize.accessibility5),
        (CGFloat(460), true, DynamicTypeSize.accessibility5)
    ])
    func regularAccessibilityHeading(column: CGFloat, showsCompose: Bool, size: DynamicTypeSize) {
        let budget = MailRootMessageListTitlePolicy.regularAccessibilityHeadingWidth(
            columnWidth: column, showsCompose: showsCompose
        )
        let view = MailCompactListHeading(
            title: "Innboks", subtitle: "11 uleste · Studio", unreadCount: 11,
            isCompactWidth: false, maxWidth: budget
        )
        .brevTheme(.graphite)
        .environment(\.horizontalSizeClass, .regular)
        .environment(\.dynamicTypeSize, size)
        let host = UIHostingController(rootView: view)
        host.view.traitOverrides.horizontalSizeClass = .regular
        let fitted = host.sizeThatFits(in: CGSize(width: column, height: 44))
        let traits = UITraitCollection(preferredContentSizeCategory: .extraLarge)
        let font = UIFont.preferredFont(forTextStyle: .headline, compatibleWith: traits)
        let titleWidth = ("Innboks" as NSString).size(withAttributes: [.font: font]).width
        #expect(fitted.width >= titleWidth - 1)
        #expect(fitted.width <= budget + 0.5)
        #expect(fitted.height > 0 && fitted.height <= 44.5)
    }

    @Test("The hint in the mail search field uses the theme's secondary text", arguments: [BrevTheme.graphite, .paper])
    func searchHintColor(theme: BrevTheme) throws {
        let page = NavigationStack {
            List { Text(verbatim: "Message") }
                .mailListSearch(
                    navigation: MailNavigationState(),
                    configuration: MailListSearchConfiguration(
                        showsMailboxScope: true, offersFieldTokens: true, offersSuggestions: false, availableExecutions: []
                    )
                )
        }
        .brevTheme(theme)
        let host = UIHostingController(rootView: page)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        Self.settle(window: window, duration: 0.5)

        var pages: [UIViewController] = [host]
        var search: UISearchController?
        while search == nil, let page = pages.popLast() {
            search = page.navigationItem.searchController
            pages.append(contentsOf: page.children)
        }
        let hint = try #require(search?.searchBar.searchTextField.attributedPlaceholder)
        #expect(hint.string == MessageListSearchFieldPolicy.searchPrompt(platform: .iOS))
        #expect(hint.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? UIColor == UIColor(theme.textSecondary.color))
    }

    @Test("An attached marker inside a hidden reusable cell cannot steal a scroll correction")
    func hiddenCellMarker() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        let scroll = UIScrollView(frame: window.bounds)
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.contentSize = CGSize(width: 390, height: 1500)
        window.addSubview(scroll)
        let viewport = MessageListViewport()
        let cells = [160, 420].map { y in
            let cell = UIView(frame: CGRect(x: 0, y: y, width: 390, height: 64))
            let marker = UIView(frame: cell.bounds)
            cell.addSubview(marker)
            scroll.addSubview(cell)
            viewport.register(marker, id: "message")
            return cell
        }
        for cell in cells {
            for candidate in cells {
                candidate.isHidden = candidate !== cell
            }
            #expect(viewport.correctOffset(of: "message", to: -13))
            #expect(abs(scroll.contentOffset.y - cell.frame.minY - 13) <= 0.5)
        }
        withExtendedLifetime(window) {}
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

    @available(iOS 18, *)
    @Test(
        "The native reader shows its text, blocked images notice and attachment in every font and size",
        arguments: MailboxFontFamily.allCases, MailboxTextSize.allCases
    )
    func nativeReader(family: MailboxFontFamily, size: MailboxTextSize) throws {
        for viewport in Self.viewports {
            let reader = try Self.readerPrints(family: family, size: size, viewport: viewport)
            let text = try #require(try Self.prints(of: ReaderFixture.text(family: family, size: size)).first)
            #expect(reader.contains { $0.matches(text) }, "Body \(text) missing from \(reader)")
            for expected in try Self.prints(of: ReaderFixture.chrome) {
                #expect(reader.contains { $0.matches(expected) }, "\(expected) missing from \(reader)")
            }
        }
    }

    @available(iOS 18, *)
    @Test("Every reader font and size has its own text width, so the native check can tell them apart")
    func nativeReaderPrintsDiffer() throws {
        let prints = try MailboxFontFamily.allCases.flatMap { family in
            try MailboxTextSize.allCases.map { size in
                try #require(try Self.prints(of: ReaderFixture.text(family: family, size: size)).first)
            }
        }
        for (index, first) in prints.enumerated() {
            for (other, second) in prints.enumerated().dropFirst(index + 1) {
                #expect(!second.matches(first), "Variants \(index) and \(other) both show \(first)")
            }
        }
        // The notice belongs to blocked images only.
        let notice = try #require(try Self.prints(of: ReaderFixture.chrome).first)
        let unblocked = try Self.readerPrints(family: .system, size: .medium, viewport: Self.viewports[0], blocked: false)
        #expect(!unblocked.contains { $0.matches(notice) })
    }

    @available(iOS 18, *)
    @Test(
        "The web reader uses the chosen font and size, keeps emphasis and links and blocks remote images",
        .timeLimit(.minutes(5))
    )
    func webReader() async throws {
        // One test, so a WebKit that never starts costs one timeout instead of twelve.
        for family in MailboxFontFamily.allCases {
            for size in MailboxTextSize.allCases {
                try await expectWebReader(family: family, size: size)
            }
        }
    }

    @available(iOS 18, *)
    private func expectWebReader(family: MailboxFontFamily, size: MailboxTextSize) async throws {
        let defaults = try Self.readerDefaults(family: family, size: size, rich: true)
        let recorder = TextRecorder()
        let view = ReaderFixture.reader(defaults: defaults, blocked: true).recordingText(in: recorder)
        let window = Self.present(view, viewport: Self.viewports[0])
        defer { Self.dismiss(window) }

        let script = """
        (() => {
          const style = getComputedStyle(document.body);
          const link = document.querySelector('a[href]');
          const strong = getComputedStyle(document.querySelector('strong'));
          const em = getComputedStyle(document.querySelector('em'));
          return JSON.stringify([
            style.fontSize, style.fontFamily.split(',')[0], link?.textContent, link?.getAttribute('href'),
            style.fontWeight, style.fontStyle, strong.fontWeight, strong.fontStyle, em.fontWeight, em.fontStyle,
            document.querySelectorAll('.brev-blocked-img').length,
            document.querySelectorAll('img[src^="http"]').length
          ].map(String));
        })()
        """
        let expected = [
            "\(Int(size.bodyPointSize))px", String(family.cssFamily.prefix { $0 != "," }),
            "DNSSEC Portal", "https://example.invalid/dnssec",
            "400", "normal", "700", "normal", "400", "italic", "1", "0"
        ]
        var rendered: [String] = []
        var problem = "The web view was never mounted"
        // The first WebKit process on a cold simulator can take several seconds.
        let deadline = ContinuousClock.now + .seconds(30)
        repeat {
            // The reader mounts and loads its web view in main-actor work. A nested
            // run loop never gets to that work, so give the actor up on every round.
            try await Task.sleep(for: .milliseconds(100))
            window.layoutIfNeeded()
            guard let web = Self.descendants(of: window).lazy.compactMap({ $0 as? WKWebView }).first else { continue }
            do {
                let json = try #require(try await web.evaluateJavaScript(script) as? String)
                rendered = try JSONDecoder().decode([String].self, from: Data(json.utf8))
                problem = "The page never matched"
            } catch {
                problem = "\(error)"
            }
        } while rendered != expected && ContinuousClock.now < deadline
        try #require(rendered == expected, "\(family) \(size): \(problem), last \(rendered)")
        for chrome in try Self.prints(of: ReaderFixture.chrome) {
            #expect(recorder.prints.contains { $0.matches(chrome) }, "\(chrome) missing from \(recorder.prints)")
        }
    }

    @Test("Reduce Motion puts a newly arrived row in place without sliding it in", arguments: [false, true])
    func arrivalMotion(reduced: Bool) throws {
        // The long delay keeps an animated row at its start position.
        let row = MarkerRow()
            .frame(width: 200, height: 40)
            .messageListRowContent(isArrival: true, delay: 60)
            .environment(\._accessibilityReduceMotion, reduced)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .ignoresSafeArea()
        let window = Self.present(row, viewport: Self.viewports[0])
        defer { Self.dismiss(window) }
        Self.settle(window: window, duration: 0.2)
        let marker = try #require(Self.descendants(of: window).first { $0 is MarkerRow.Marker })
        #expect(marker.convert(marker.bounds, to: window).minY == (reduced ? 0 : -12))
    }

    // MARK: - Reader fixture

    private static let viewports = [CGSize(width: 390, height: 844), CGSize(width: 844, height: 390)]

    private enum ReaderFixture {
        /// Its width differs by more than two points between any two of the reader's fonts and sizes.
        private static let plainText = "DNSSEC summary Friday"
        private static let attachmentName = "renewal-report.pdf"

        /// The native body as the reader has to lay it out.
        @MainActor
        static func text(family: MailboxFontFamily, size: MailboxTextSize) -> some View {
            Text(plainText).font(family.font(size: size.bodyPointSize))
        }

        /// The title of the blocked images notice and the attachment name.
        @MainActor
        static var chrome: some View {
            VStack {
                Text(verbatim: "Images aren't loaded").brevFont(.callout)
                Text(verbatim: attachmentName).brevFont(.callout)
            }
        }

        @MainActor
        static func reader(defaults: UserDefaults, blocked: Bool) -> some View {
            let header = MessageHeader(
                id: "qa-remote-msg",
                threadID: "qa-remote-thread",
                folderID: "inbox",
                from: Correspondent(name: "Porkbun Support", email: "support@porkbun.example"),
                to: [Correspondent(email: "henrik@ogard.example")],
                subject: "Domain report",
                snippet: "Your report is ready.",
                date: Date(timeIntervalSince1970: 1_780_100_000),
                isRead: false,
                hasAttachments: true
            )
            let image = "<img src=\"https://cdn.example.invalid/logo.png\" alt=\"Logo\" width=\"160\" height=\"40\">"
            let body = RenderedBody(
                html: """
                <p><strong>Renewal</strong> and <em>DNSSEC</em>:
                <a href="https://example.invalid/dnssec">DNSSEC Portal</a>.</p>\(blocked ? image : "")
                """,
                plainText: plainText,
                attachments: [
                    Attachment(id: "att-1", name: attachmentName, mimeType: "application/pdf", sizeBytes: 42180)
                ]
            )
            return ThreadConversationView(
                threadHeaders: [header],
                backend: MockBackend(),
                mailboxLabel: "henrik@ogard.example",
                navigation: MailNavigationState(selectedMessageID: header.id),
                preloadedBodies: [header.id: body],
                showsAvatars: true,
                autoScrollsToExpandedMessage: false,
                dateTextProvider: { _ in "10:38" }
            )
            .brevPreferenceStore(defaults)
        }
    }

    private static func readerDefaults(
        family: MailboxFontFamily, size: MailboxTextSize, rich: Bool
    ) throws -> UserDefaults {
        let defaults = try #require(UserDefaults(suiteName: "IOSAcceptanceReader-\(UUID().uuidString)"))
        defaults.set(false, forKey: MailboxViewPreferenceKey.allowRemoteContent)
        defaults.set(family.rawValue, forKey: MailboxViewPreferenceKey.fontFamily)
        defaults.set(size.rawValue, forKey: MailboxViewPreferenceKey.textSize)
        defaults.set(rich, forKey: MailboxViewPreferenceKey.useRichRenderer)
        return defaults
    }

    @available(iOS 18, *)
    private static func readerPrints(
        family: MailboxFontFamily, size: MailboxTextSize, viewport: CGSize, blocked: Bool = true
    ) throws -> [TextPrint] {
        let defaults = try readerDefaults(family: family, size: size, rich: false)
        let recorder = TextRecorder()
        let view = ReaderFixture.reader(defaults: defaults, blocked: blocked).recordingText(in: recorder)
        let window = present(view, viewport: viewport)
        defer { dismiss(window) }
        captureIfRequested(
            window: window,
            name: "reader-\(family.rawValue)-\(size.rawValue)-plain-\(Int(viewport.width))x\(Int(viewport.height))"
        )
        return recorder.prints
    }

    @available(iOS 18, *)
    private static func prints(of view: some View) throws -> [TextPrint] {
        let recorder = TextRecorder()
        let window = present(view.recordingText(in: recorder), viewport: viewports[0])
        defer { dismiss(window) }
        try #require(!recorder.prints.isEmpty)
        return recorder.prints
    }

    // MARK: - Helpers

    private static func present(_ view: some View, viewport: CGSize) -> UIWindow {
        let host = UIHostingController(
            rootView: view
                .brevTheme(.brevPaper)
                .environment(\.dynamicTypeSize, .large)
                .environment(\.locale, Locale(identifier: "en_US"))
        )
        let window = UIWindow(frame: CGRect(origin: .zero, size: viewport))
        window.overrideUserInterfaceStyle = .light
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.traitOverrides.horizontalSizeClass = .compact
        host.view.traitOverrides.verticalSizeClass = viewport.height < 500 ? .compact : .regular
        settle(window: window, duration: 0.4)
        return window
    }

    private static func dismiss(_ window: UIWindow) {
        window.endEditing(true)
        window.resignKey()
        window.isHidden = true
        window.rootViewController = nil
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    }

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

/// A laid-out `Text` as seen from outside: how many characters it shows and how
/// wide they are together. The width identifies both the string and its font.
struct TextPrint: CustomStringConvertible {
    let characters: Int
    let width: CGFloat
    let isTruncated: Bool

    var description: String { "\(characters) characters, \(width) pt\(isTruncated ? ", truncated" : "")" }

    func matches(_ other: TextPrint) -> Bool {
        characters == other.characters && abs(width - other.width) < 0.5 && !isTruncated && !other.isTruncated
    }
}

@MainActor
final class TextRecorder {
    var prints: [TextPrint] = []
}

extension View {
    @available(iOS 18, *)
    func recordingText(in recorder: TextRecorder) -> some View {
        onPreferenceChange(Text.LayoutKey.self) { layouts in
            let prints = layouts.map { proxy in
                let runs = proxy.layout.flatMap { line in line.map { $0 } }
                return TextPrint(
                    characters: runs.reduce(0) { $0 + $1.characterIndices.count },
                    width: runs.reduce(0) { $0 + $1.typographicBounds.width },
                    isTruncated: proxy.layout.isTruncated
                )
            }
            MainActor.assumeIsolated { recorder.prints = prints }
        }
    }
}

private struct MarkerRow: UIViewRepresentable {
    final class Marker: UIView {}

    func makeUIView(context: Context) -> Marker { Marker() }
    func updateUIView(_ view: Marker, context: Context) {}
}
#endif
