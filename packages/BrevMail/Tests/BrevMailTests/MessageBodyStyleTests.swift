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
@testable import BrevMail
import BrevThemes
import Foundation
import SwiftUI
import Testing

#if canImport(AppKit)
import AppKit

private typealias BodyTestFont = NSFont
#elseif canImport(UIKit)
import UIKit

private typealias BodyTestFont = UIFont
#endif

@Suite("MessageBodyStyle", .serialized)
@MainActor
struct MessageBodyStyleTests {
    @Test("Repeated renders reuse quote parsing and fold only long trailing history")
    func quoteCache() {
        let cache = PlainReaderCache()
        let history = String(repeating: "> Previous reply\n", count: 7)
        let text = "Answer\n" + history
        let parts = cache.resolve(text, revision: 1)
        #expect(cache.resolve(text, revision: 1).sharesRetainedBuffer(with: parts))
        #expect(PlainReaderCache.folds(parts, at: 1))
        #expect(!PlainReaderCache.folds([.quote(history)], at: 0))
        #expect(!PlainReaderCache.folds([.text("answer"), .quote("short")], at: 1))
        #expect(!PlainReaderCache.folds([.text("answer"), .quote(history), .text("more")], at: 1))
        #expect(cache.resolve("Updated", revision: 2) == [.text("Updated")])
    }

    @Test("Find highlights every literal match while preserving message text")
    func findMatches() {
        let body = AttributedString("Åse and ASE")
        let result = ReaderText.highlight(body, query: "ase", color: .clear)
        #expect(result.characters.elementsEqual(body.characters))
        #expect(result.runs.filter { $0.backgroundColor != nil }.count == 2)
        #expect(ReaderText.highlight(body, query: "", color: .clear) == body)
    }

    @Test("Find waits for every segment before reporting a count, then navigates across quoted replies")
    func findAcrossRuns() {
        let body = UUID()
        let quote = UUID()
        let first = ReaderMatchGroup(id: body, query: "tea", count: 2)
        let pending = ReaderMatchGroup(id: quote, query: "tea", count: nil)
        let last = ReaderMatchGroup(id: quote, query: "tea", count: 1)
        #expect(ReaderMatchList(query: "tea", groups: [first, pending]) == nil)
        #expect(ReaderMatchList(query: "teapot", groups: [first, last]) == nil)
        let list = ReaderMatchList(query: "tea", groups: [first, last])
        #expect(list?.count == 3)
        #expect(list?.target(at: 1) == ReaderMatchTarget(id: body, index: 1))
        #expect(list?.target(at: 2) == ReaderMatchTarget(id: quote, index: 0))
        #expect(list?.target(at: -1) == list?.target(at: 2))
        #expect(list?.target(at: 3) == list?.target(at: 0))
        let empty = ReaderMatchList(query: "tea", groups: [.init(id: body, query: "tea", count: 0)])
        #expect(empty?.count == 0)
        #expect(empty?.target(at: 0) == nil)
    }

    @Test("Find counts adjacent matches and preserves Unicode boundaries and native attributes")
    func adjacentMatches() {
        var value = AttributedString("🌍 ÅseASE")
        value.link = URL(string: "https://example.test")
        let results = ReaderText.matches(value, query: "ase", color: .clear)
        #expect(results.ranges.count == 2)
        #expect(results.value.link == value.link)
        #expect(results.ranges.map { String(results.value[$0].characters) } == ["Åse", "ASE"])
    }

    @Test("Large plain messages prepare and fold quote history outside the view update")
    func longMessage() async {
        let answer = String(repeating: "Here is the reply. ", count: 5000)
        let text = answer + "\n" + String(repeating: "> Quote\n", count: 200)
        let prepared = await PlainReaderCache.prepare(text)
        #expect(prepared?.parts.first == .text(answer))
        #expect(prepared?.foldedIndex == 1)
    }

    #if os(macOS)
    @Test("Changing Find text replaces the entire ordered result, including quoted sections", arguments: [0, 2048])
    func replacePlainQuery(padding: Int) async throws {
        let style = MessageBodyStyle.resolve(theme: .brevMonoDark, fontFamily: .system, textSize: .medium,
                                             renderingMode: .dark, bodyInsetPoints: 0)
        let text = String(repeating: "x", count: padding) + "First\n> Second\nFirst again\n> Second and second"
        var groups: [ReaderMatchGroup] = []
        var sawPending = false
        func content(_ query: String) -> some View {
            PlainReaderBody(text: text, revision: 1, style: style)
                .environment(\.readerFindQuery, query)
                .onPreferenceChange(ReaderMatchPreference.self) { updates in
                    if updates.contains(where: { $0.count == nil }) { sawPending = true }
                    groups = updates
                }
                .frame(width: 380, height: 240)
        }
        let host = NSHostingController(rootView: content("First"))
        let window = NSWindow(contentViewController: host)
        window.isReleasedWhenClosed = false
        // Find depends on SwiftUI appearance tasks. Give the host a display
        // pass on screen without making the test window key.
        window.center()
        window.orderFront(nil)
        window.display()
        defer { window.close() }
        for (query, counts) in [("First", [1, 0, 1, 0]), ("Second", [0, 1, 0, 2])] {
            if query == "Second" { host.rootView = content(query) }
            // The async matcher publishes a pending group first. Count display
            // passes so other suites occupying the main actor don't consume the wait.
            for _ in 0 ..< 200 {
                if ReaderMatchList(query: query, groups: groups) != nil { break }
                window.layoutIfNeeded()
                window.displayIfNeeded()
                try await Task.sleep(for: .milliseconds(25))
            }
            let results = try #require(ReaderMatchList(query: query, groups: groups))
            if padding == 0 { #expect(!sawPending) }
            #expect(results.groups.compactMap(\.count) == counts)
            #expect(Set(results.groups.map(\.id)).count == counts.count)
        }
    }

    @Test("Find scrolls to a match within a long native run and returns to the first match")
    func navigateLongMessage() async throws {
        let text = "First target\n" + String(repeating: "An ordinary paragraph.\n", count: 120) + "Last target"
        var group: ReaderMatchGroup?
        var top = CGFloat.zero
        func content(_ target: ReaderMatchTarget?) -> some View {
            ScrollView {
                ReaderText(text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named("reader")).minY } action: { top = $0 }
            }
            .coordinateSpace(name: "reader")
            .environment(\.readerFindQuery, "target")
            .environment(\.readerMatchTarget, target)
            .onPreferenceChange(ReaderMatchPreference.self) { group = $0.first }
            .frame(width: 380, height: 240)
        }
        let host = NSHostingController(rootView: content(nil))
        let window = NSWindow(contentViewController: host)
        window.isReleasedWhenClosed = false
        // Find depends on SwiftUI appearance tasks. Give the host a display
        // pass on screen without making the test window key.
        window.center()
        window.orderFront(nil)
        window.display()
        defer { window.close() }
        for _ in 0 ..< 100 where group?.count != 2 {
            try await Task.sleep(for: .milliseconds(30))
        }
        let hits = try #require(group)
        #expect(hits.count == 2)
        host.rootView = content(ReaderMatchTarget(id: hits.id, index: 1))
        for _ in 0 ..< 100 where top > -500 {
            try await Task.sleep(for: .milliseconds(30))
        }
        #expect(top < -500)
        host.rootView = content(ReaderMatchTarget(id: hits.id, index: 0))
        for _ in 0 ..< 100 where top < -1 {
            try await Task.sleep(for: .milliseconds(30))
        }
        #expect(top >= -1)
    }
    #endif

    @Test("dark mode CSS uses theme hexes and bans legacy hardcoded palette")
    func darkModeUsesThemeHexes() {
        let theme = BrevTheme.brevSlate
        let style = MessageBodyStyle.resolve(
            theme: theme,
            fontFamily: .system,
            textSize: .medium,
            renderingMode: .dark,
            bodyInsetPoints: 16
        )
        let css = style.documentCSS
        #expect(css.contains(normalizedHex(theme.textPrimary.hex)))
        #expect(css.contains(normalizedHex(theme.accent.hex)))
        #expect(!css.contains("#111114"))
        #expect(!css.contains("#E5E7EB"))
        #expect(!css.contains("#93C5FD"))
        #expect(css.contains("padding:16px"))
        #expect(css.contains("font-weight:400"))
        #expect(css.contains("-webkit-font-smoothing:antialiased"))
        #expect(css.contains("line-height:1.55"))
        #expect(css.contains(":where(body>:is(p,ul,ol):not([style],[class],[width])){max-inline-size:72ch"))
        #expect(css.contains("white-space:pre;overflow-x:auto"))
        #expect(css.contains(":where(a,blockquote,li,p){overflow-wrap:anywhere}"))
        #expect(css.contains("::highlight(brev-current)"))
        #expect(css.contains("pre code{padding:0;background:transparent;border:0;white-space:inherit}"))
        #expect(style.swiftUILineSpacing > 0)
        #expect(style.backgroundColorHex == nil)
        #expect(!style.forcesOriginalLightCanvas)
        #expect(css.contains("background:transparent!important"))
    }

    @Test("HTML layout tables get no forced borders or padding while semantic data tables stay bordered")
    func htmlLayoutTablesStayBorderlessWhileDataTablesKeepBorders() {
        let darkStyle = MessageBodyStyle.resolve(
            theme: .brevMonoDark,
            fontFamily: .system,
            textSize: .medium,
            renderingMode: .dark,
            bodyInsetPoints: 0
        )
        let lightStyle = MessageBodyStyle.resolve(
            theme: .brevMonoLight,
            fontFamily: .system,
            textSize: .medium,
            renderingMode: .original,
            bodyInsetPoints: 0
        )

        for style in [darkStyle, lightStyle] {
            let css = style.documentCSS
            // Generic layout tables/cells (including responsive `<th>` layout cells)
            // must never receive forced borders, padding, or margin.
            #expect(css.contains("table{border-collapse:collapse;max-width:100%}"))
            #expect(css.contains("td,th{vertical-align:top}"))
            #expect(!css.contains("table{border-collapse:collapse;margin:8px 0"))
            #expect(!css.contains("th,td{border:1px solid"))
            #expect(!css.contains("th{border:1px solid"))

            // Scoped `:where(...)` data-table selectors exclude presentation/nested/
            // zero-border layout tables and `<th>`-only responsive wrappers while
            // keeping compose (`<thead>`), multi-column `<th>`+`<td>`, and explicit
            // non-zero `border` data tables cleanly bordered.
            #expect(css.contains(#":not([role="presentation" i]):not([role="none" i])"#))
            #expect(css.contains(#":not([border~="0"]):not([border^="0" i]):not([border="none" i]):not([border="false" i])"#))
            #expect(css.contains(":has(>tbody>tr>th):has(>tbody>tr>td)"))
            #expect(css.contains(":where("))
            #expect(css.contains("font-variant-numeric:tabular-nums"))
            #expect(!css.contains("table:has(th)"))
            #expect(!css.contains("table:has(thead)"))
        }

        // Monochrome themes use their curated `info` token for HTML links so
        // links and buttons stay visually distinct from monochrome body text.
        #expect(darkStyle.linkColorHex == normalizedHex(BrevTheme.brevMonoDark.info.hex))
        #expect(lightStyle.linkColorHex == normalizedHex(BrevTheme.brevMonoLight.info.hex))

        // Dark mode must not force border-color onto every DOM node (`body *`) or
        // bare layout `<th>` elements, while keeping theme border-color on real
        // semantic/data elements.
        let darkCSS = darkStyle.documentCSS
        #expect(darkCSS.contains(
            ":where(body *:not(img):not(video):not(canvas):not(iframe):not(object):not(embed):not(svg)){background-color:transparent!important;color:inherit!important;}"
        ))
        #expect(darkCSS.contains("a{color:\(darkStyle.linkColorHex)!important}"))
        #expect(darkCSS.contains("body a *{color:\(darkStyle.linkColorHex)!important}"))
        #expect(!darkCSS.contains("color:inherit!important;border-color:"))
        #expect(!darkCSS.contains("pre,hr,th,"))
        #expect(darkCSS.contains("pre,hr,table:not([role=\"presentation\" i])"))
    }

    @Test("original light paper inset applies only when a dark theme forces an original light canvas")
    func originalLightPaperInsetOnlyAppliesWhenForced() {
        let darkThemeDarkMode = MessageBodyStyle.resolve(
            theme: .brevMonoDark,
            fontFamily: .system,
            textSize: .medium,
            renderingMode: .dark,
            bodyInsetPoints: 0
        )
        let darkThemeOriginalMode = MessageBodyStyle.resolve(
            theme: .brevMonoDark,
            fontFamily: .system,
            textSize: .medium,
            renderingMode: .original,
            bodyInsetPoints: 0
        )
        let lightThemeOriginalMode = MessageBodyStyle.resolve(
            theme: .brevMonoLight,
            fontFamily: .system,
            textSize: .medium,
            renderingMode: .original,
            bodyInsetPoints: 0
        )

        #expect(!darkThemeDarkMode.forcesOriginalLightCanvas)
        #expect(darkThemeOriginalMode.forcesOriginalLightCanvas)
        #expect(darkThemeOriginalMode.backgroundColorHex == "#FFFFFF")
        #expect(!lightThemeOriginalMode.forcesOriginalLightCanvas)
        #expect(lightThemeOriginalMode.backgroundColorHex == nil)

        #expect(MessageBodyStyle.resolvedBodyInsetPoints(
            requested: 0,
            forcesOriginalLightCanvas: darkThemeDarkMode.forcesOriginalLightCanvas
        ) == 0)
        #expect(MessageBodyStyle.resolvedBodyInsetPoints(
            requested: 0,
            forcesOriginalLightCanvas: darkThemeOriginalMode.forcesOriginalLightCanvas
        ) == BrevSpacing.md)
        #expect(MessageBodyStyle.resolvedBodyInsetPoints(
            requested: 20,
            forcesOriginalLightCanvas: darkThemeOriginalMode.forcesOriginalLightCanvas
        ) == 20)
        #expect(MessageBodyStyle.resolvedBodyInsetPoints(
            requested: 0,
            forcesOriginalLightCanvas: lightThemeOriginalMode.forcesOriginalLightCanvas
        ) == 0)
    }

    @Test("forced original light canvas in dark themes maps pale link and quote accents to readable light-paper tokens")
    func forcedOriginalLightCanvasKeepsLinksReadable() {
        let lightLink = normalizedHex(BrevTheme.brevMonoLight.semanticAccent.hex)
        for darkTheme in [BrevTheme.graphite, .carbon, .obsidian, .brevMonoDark] {
            let style = MessageBodyStyle.resolve(
                theme: darkTheme,
                fontFamily: .system,
                textSize: .medium,
                renderingMode: .original,
                bodyInsetPoints: 0
            )
            #expect(style.forcesOriginalLightCanvas)
            #expect(style.backgroundColorHex == "#FFFFFF")
            #expect(style.linkColorHex == lightLink)
            #expect(!MessageBodyStyle.isLightColor(style.linkColorHex))
            #expect(!MessageBodyStyle.isLightColor(style.mutedTextColorCSS))
            #expect(style.documentCSS.contains("a{color:\(lightLink)}"))
        }
    }

    @Test("original mode embeds font size and family in CSS")
    func originalEmbedsTypography() {
        let theme = BrevTheme.brevPaper
        let style = MessageBodyStyle.resolve(
            theme: theme,
            fontFamily: .serif,
            textSize: .large,
            renderingMode: .original,
            bodyInsetPoints: 20
        )
        #expect(style.documentCSS.contains("17px"))
        #expect(style.documentCSS.contains("ui-serif"))
        #expect(style.documentCSS.contains("padding:20px"))
    }

    @Test("detail and thread body fonts resolve from the same mailbox prefs")
    func sharedBodyFontResolution() {
        let style = MessageBodyStyle.resolve(
            theme: .brevPaper,
            fontFamily: .rounded,
            textSize: .small,
            renderingMode: .original,
            bodyInsetPoints: 16
        )
        #expect(style.textSize.bodyPointSize == 14)
        #expect(style.fontFamily == .rounded)
    }

    @Test("body scaling preserves mailbox typography as its baseline")
    func bodyScalingPreservesMailboxTypography() {
        let style = MessageBodyStyle.resolve(
            theme: .brevPaper,
            fontFamily: .serif,
            textSize: .medium,
            renderingMode: .original,
            bodyInsetPoints: 0,
            bodyScale: 2
        )

        #expect(style.bodyPointSize == 30)
        #expect(style.fontFamily == .serif)
        #expect(style.textSize == .medium)
        #expect(style.documentCSS.contains("font:30px ui-serif"))
    }

    private func normalizedHex(_ hex: String) -> String {
        var stripped = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if stripped.hasPrefix("#") { stripped.removeFirst() }
        return "#\(stripped)"
    }

    @Test("native attributed bodies use reader family and size without losing emphasis",
          arguments: MailboxFontFamily.allCases, MailboxTextSize.allCases)
    func nativeAttributedTypography(family: MailboxFontFamily, size: MailboxTextSize) async throws {
        let imported = try #require(await MessageHTMLImporter.importAttributedHTML(
            "<p>Regular <strong>Bold</strong> <em>Italic</em> <strong><em>Both</em></strong></p><blockquote>Quote</blockquote>"
        ))
        let original = imported
        let style = bodyStyle(family: family, size: size)
        let displayed = try #require(await style.prepareNativeBody(imported))
        try assertNativeTypography(displayed, style: style, original: imported)

        for word in ["Regular", "Bold", "Italic", "Both", "Quote"] {
            let range = try #require(displayed.range(of: word))
            var expected = family.font(size: size.bodyPointSize)
            if ["Bold", "Both"].contains(word) { expected = expected.bold() }
            if ["Italic", "Both"].contains(word) { expected = expected.italic() }
            #expect(displayed[range].font == expected)
        }
        #expect(withoutFonts(displayed) == withoutFonts(imported))
        #expect(imported == original)
    }

    @Test("native attributed preference changes reuse the original without mutation or compounding scale")
    func nativeAttributedPreferenceChanges() async throws {
        let imported = try #require(await MessageHTMLImporter.importAttributedHTML("<p>Text <b><i>Both</i></b></p>"))
        let original = imported
        let styles = [
            bodyStyle(family: .system, size: .medium),
            bodyStyle(family: .serif, size: .large),
            bodyStyle(family: .rounded, size: .medium, scale: 2),
            bodyStyle(family: .monospaced, size: .small),
            bodyStyle(family: .system, size: .medium)
        ]
        #expect(styles[2].bodyPointSize == 30)
        var first: AttributedString?
        for style in styles {
            let displayed = try #require(await style.prepareNativeBody(imported))
            try assertNativeTypography(displayed, style: style, original: imported)
            #expect(withoutFonts(displayed) == withoutFonts(original))
            #expect(imported == original)
            if first == nil { first = displayed }
        }
        #expect(await styles.last?.prepareNativeBody(imported) == first)
    }

    @Test("native attributed transform preserves links, paragraphs and mixed or missing font attributes")
    func nativeAttributedMixedRuns() async throws {
        let text = "Bare Styled Link\n"
        let native = NSMutableAttributedString(string: text)
        let paragraph = NSMutableParagraphStyle()
        paragraph.firstLineHeadIndent = 12
        paragraph.paragraphSpacing = 9
        native.addAttribute(.paragraphStyle, value: paragraph, range: NSRange(location: 0, length: native.length))
        let styledRange = (text as NSString).range(of: "Styled")
        native.addAttribute(.font, value: expectedFont(family: .serif, size: .small), range: styledRange)
        let linkRange = (text as NSString).range(of: "Link")
        try native.addAttribute(.link, value: #require(URL(string: "mailto:qa@example.test")), range: linkRange)
        native.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: linkRange)
        var imported = AttributedString(native)
        imported.tracking = 2
        let original = imported
        let style = bodyStyle(family: .rounded, size: .large)
        let displayed = try #require(await style.prepareNativeBody(imported))
        try assertNativeTypography(displayed, style: style, original: imported)
        #expect(withoutFonts(displayed) == withoutFonts(imported))
        #expect(imported == original)

        let plain = AttributedString("No font attributes")
        let result = try #require(await style.prepareNativeBody(plain))
        try assertNativeTypography(result, style: style, original: plain)
        #expect(await style.prepareNativeBody(AttributedString())?.characters.isEmpty == true)
    }

    private func bodyStyle(family: MailboxFontFamily, size: MailboxTextSize, scale: CGFloat = 1) -> MessageBodyStyle {
        MessageBodyStyle.resolve(theme: .brevPaper, fontFamily: family, textSize: size,
                                 renderingMode: .original, bodyInsetPoints: 0, bodyScale: scale)
    }

    private func assertNativeTypography(_ value: AttributedString, style: MessageBodyStyle, original: AttributedString) throws {
        for run in original.runs {
            var expected = style.fontFamily.font(size: style.bodyPointSize)
            #if canImport(AppKit)
            let originalFont = run.appKit.font
            #expect(value[run.range].appKit.font == nil)
            #else
            let originalFont = run.uiKit.font
            #expect(value[run.range].uiKit.font == nil)
            #endif
            if let originalFont {
                if isBold(originalFont) { expected = expected.bold() }
                if isItalic(originalFont) { expected = expected.italic() }
            }
            let font = try #require(value[run.range].font)
            #expect(font == expected)
        }
    }

    private func withoutFonts(_ value: AttributedString) -> AttributedString {
        var result = value
        result.font = nil
        #if canImport(AppKit)
        result.appKit.font = nil
        #elseif canImport(UIKit)
        result.uiKit.font = nil
        #endif
        return result
    }

    private func expectedFont(family: MailboxFontFamily, size: MailboxTextSize) -> BodyTestFont {
        #if canImport(AppKit)
        ComposeEditorTypography.nsFont(family: family, textSize: size)
        #else
        ComposeEditorTypography.uiFont(family: family, textSize: size)
        #endif
    }

    private func isBold(_ font: BodyTestFont) -> Bool {
        #if canImport(AppKit)
        font.fontDescriptor.symbolicTraits.contains(.bold)
        #else
        font.fontDescriptor.symbolicTraits.contains(.traitBold)
        #endif
    }

    private func isItalic(_ font: BodyTestFont) -> Bool {
        #if canImport(AppKit)
        font.fontDescriptor.symbolicTraits.contains(.italic)
        #else
        font.fontDescriptor.symbolicTraits.contains(.traitItalic)
        #endif
    }

    @Test("reading measure scales with typography without constraining sender HTML")
    func readingMeasure() {
        let normal = MessageBodyStyle.resolve(theme: .brevMonoGrey, fontFamily: .system, textSize: .medium,
                                              renderingMode: .original, bodyInsetPoints: 0)
        let large = MessageBodyStyle.resolve(theme: .brevMonoGrey, fontFamily: .system, textSize: .medium,
                                             renderingMode: .original, bodyInsetPoints: 0, bodyScale: 2)
        #if os(macOS)
        #expect(normal.maximumReadingWidth == 660)
        #expect(large.maximumReadingWidth == 1320)
        #else
        #expect(normal.maximumReadingWidth == 540)
        #expect(large.maximumReadingWidth == 1080)
        #endif
        let plain = HTMLBodyDocument.wrap("Synthetic plain text", style: normal)
        #expect(plain.contains(#"<div class="brev-plain-text">Synthetic plain text</div>"#))
        let sender = #"<table width="1100"><tr><td>Sender HTML</td></tr></table>"#
        let rich = HTMLBodyDocument.wrap(sender, style: normal)
        #expect(rich.contains(sender))
        #expect(!rich.contains(#"<div class="brev-plain-text">"#))
    }
}
