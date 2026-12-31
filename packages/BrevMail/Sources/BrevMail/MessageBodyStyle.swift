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

#if canImport(AppKit)
import AppKit
#elseif canImport(UIKit)
import UIKit
#endif

/// Shared typography and color tokens for HTML and native message bodies.
///
/// Reader WKWebView CSS, plain/attributed SwiftUI bodies, print wrappers,
/// and compose chrome should all resolve through this type so theme and
/// mailbox font prefs stay aligned (read/compose parity design).
struct MessageBodyStyle: Equatable, Sendable {
    let fontFamily: MailboxFontFamily
    let textSize: MailboxTextSize
    let bodyPointSize: CGFloat
    let textColorHex: String
    let linkColorHex: String
    /// `nil` means a transparent canvas (SwiftUI/WebKit host shows through).
    let backgroundColorHex: String?
    let mutedTextColorCSS: String
    let borderColorCSS: String
    let metadataBackgroundCSS: String
    let metadataTextColorCSS: String
    let codeBackgroundCSS: String
    let bodyInsetPoints: CGFloat
    let lineHeight: Double
    let renderingMode: HTMLBodyRenderingMode
    let colorSchemeMeta: String
    let forcesOriginalLightCanvas: Bool

    static let defaultLineHeight = 1.55

    /// How wide plain text gets, scaled with the reader's resolved font size. The Mac's
    /// measure matches the 72 characters an HTML plain-text body gets in the same reader.
    var maximumReadingWidth: CGFloat {
        #if os(macOS)
        bodyPointSize * 44
        #else
        bodyPointSize * 36
        #endif
    }

    /// Extra line spacing for native SwiftUI plain-text bodies so their
    /// vertical rhythm aligns with the HTML reader's `line-height`.
    var swiftUILineSpacing: CGFloat {
        max(0, (bodyPointSize * CGFloat(lineHeight - 1.25)).rounded())
    }

    /// Resolves the HTML document body inset, adding breathing room inside the
    /// rounded light paper card only when `.original` forces a white canvas in
    /// a dark theme.
    static func resolvedBodyInsetPoints(
        requested: CGFloat,
        forcesOriginalLightCanvas: Bool
    ) -> CGFloat {
        forcesOriginalLightCanvas ? max(requested, BrevSpacing.md) : requested
    }

    static func resolve(
        theme: BrevTheme,
        fontFamily: MailboxFontFamily,
        textSize: MailboxTextSize,
        renderingMode: HTMLBodyRenderingMode,
        bodyInsetPoints: CGFloat,
        bodyScale: CGFloat = 1
    ) -> MessageBodyStyle {
        let bodyPointSize = max(1, (textSize.bodyPointSize * max(bodyScale, 0.5)).rounded())
        let textHex = cssColor(theme.textPrimary.hex)
        let linkHex = cssColor(theme.semanticAccent.hex)
        let borderHex = cssColor(theme.border.hex)
        let mutedHex = cssColor(theme.textSecondary.hex)
        let metadataTextHex = cssColor(theme.textTertiary.hex)
        let metadataBackground = cssColor(theme.bgTertiary.hex)
        let codeBackground = cssColor(theme.bgSecondary.hex)

        switch renderingMode {
        case .dark:
            return MessageBodyStyle(
                fontFamily: fontFamily,
                textSize: textSize,
                bodyPointSize: bodyPointSize,
                textColorHex: textHex,
                linkColorHex: linkHex,
                backgroundColorHex: nil,
                mutedTextColorCSS: mutedHex,
                borderColorCSS: borderHex,
                metadataBackgroundCSS: metadataBackground,
                metadataTextColorCSS: metadataTextHex,
                codeBackgroundCSS: codeBackground,
                bodyInsetPoints: bodyInsetPoints,
                lineHeight: defaultLineHeight,
                renderingMode: renderingMode,
                colorSchemeMeta: "dark light",
                forcesOriginalLightCanvas: false
            )
        case .original:
            let forcesLightCanvas = isLightColor(textHex)
            let resolvedLinkHex = (forcesLightCanvas && isLightColor(linkHex))
                ? cssColor(BrevTheme.brevMonoLight.semanticAccent.hex)
                : linkHex
            let resolvedMutedHex = (forcesLightCanvas && isLightColor(mutedHex))
                ? cssColor(BrevTheme.brevMonoLight.textSecondary.hex)
                : mutedHex
            let resolvedBorderHex = (forcesLightCanvas && isLightColor(borderHex))
                ? cssColor(BrevTheme.brevMonoLight.border.hex)
                : borderHex
            let resolvedMetadataBackground = forcesLightCanvas
                ? cssColor(BrevTheme.brevMonoLight.bgTertiary.hex)
                : metadataBackground
            let resolvedMetadataTextHex = (forcesLightCanvas && isLightColor(metadataTextHex))
                ? cssColor(BrevTheme.brevMonoLight.textTertiary.hex)
                : metadataTextHex
            return MessageBodyStyle(
                fontFamily: fontFamily,
                textSize: textSize,
                bodyPointSize: bodyPointSize,
                textColorHex: forcesLightCanvas ? cssColor(theme.textPrimary.hex) : textHex,
                linkColorHex: resolvedLinkHex,
                backgroundColorHex: forcesLightCanvas ? "#FFFFFF" : nil,
                mutedTextColorCSS: resolvedMutedHex,
                borderColorCSS: resolvedBorderHex,
                metadataBackgroundCSS: resolvedMetadataBackground,
                metadataTextColorCSS: resolvedMetadataTextHex,
                codeBackgroundCSS: "transparent",
                bodyInsetPoints: bodyInsetPoints,
                lineHeight: defaultLineHeight,
                renderingMode: renderingMode,
                colorSchemeMeta: "light",
                forcesOriginalLightCanvas: forcesLightCanvas
            )
        }
    }

    /// CSS rules injected into `HTMLBodyDocument` (colors from theme tokens).
    var documentCSS: String {
        let inset = max(0, Int(bodyInsetPoints.rounded()))
        let baseBackground = backgroundColorHex ?? "transparent"
        let bodyTextColor: String
        if forcesOriginalLightCanvas {
            bodyTextColor = "#111827"
        } else {
            bodyTextColor = textColorHex
        }
        // Scope table borders and cell padding strictly to semantic data tables
        // while excluding presentation/layout wrappers (`role="presentation"/"none"`,
        // zero-width border attributes, nested layout tables, and single-column or
        // `<th>`-only Foundation/Microsoft responsive stacks). Wrapping default
        // borders in `:where(...)` keeps specificity at (0,0,0) so email resets
        // (`td,th{border:0}`) always win while bare semantic tables stay bordered.
        let layoutExclusions =
            #":not([role="presentation" i]):not([role="none" i])"#
                + #":not([border~="0"]):not([border^="0" i]):not([border="none" i]):not([border="false" i])"#
                + ":not(:has(>thead>tr>:is(th,td) table))"
                + ":not(:has(>tbody>tr>:is(th,td) table))"
                + ":not(:has(>tr>:is(th,td) table))"
        let theadDataTable = "table\(layoutExclusions):has(>thead)"
        let tbodyHeaderDataTable =
            "table\(layoutExclusions):has(>tbody>tr>th):has(>tbody>tr>td)"
                + ":has(>tbody>tr>:is(th,td)+:is(th,td))"
        let directHeaderDataTable =
            "table\(layoutExclusions):has(>tr>th):has(>tr>td)"
                + ":has(>tr>:is(th,td)+:is(th,td))"
        let explicitBorderDataTable = #"table\#(layoutExclusions)[border]:not([border=""])"#
        let dataTableSelector =
            "\(theadDataTable),\(tbodyHeaderDataTable),\(directHeaderDataTable),\(explicitBorderDataTable)"
        let dataTableHeaderCellSelector =
            "\(theadDataTable)>thead>tr>th,\(theadDataTable)>tbody>tr>th,\(theadDataTable)>tr>th,"
                + "\(tbodyHeaderDataTable)>tbody>tr>th,\(directHeaderDataTable)>tr>th,"
                + "\(explicitBorderDataTable)>thead>tr>th,\(explicitBorderDataTable)>tbody>tr>th,"
                + "\(explicitBorderDataTable)>tr>th"
        let dataTableCellSelector =
            "\(theadDataTable)>tbody>tr>td,\(theadDataTable)>tr>td,\(theadDataTable)>tfoot>tr>td,"
                + "\(tbodyHeaderDataTable)>tbody>tr>td,\(directHeaderDataTable)>tr>td,"
                + "\(explicitBorderDataTable)>tbody>tr>td,\(explicitBorderDataTable)>tr>td"
        let darkOverrides: String
        if renderingMode == .dark {
            darkOverrides = """
            html{--brev-text:\(bodyTextColor);--brev-link:\(linkColorHex);--brev-line:\(borderColorCSS)}\
            html,body{background:\(baseBackground)!important;\
            color:\(bodyTextColor)!important;}\
            :where(body *:not(img):not(video):not(canvas):not(iframe):not(object):not(embed):not(svg)){\
            background-color:transparent!important;\
            color:inherit!important;}\
            a{color:\(linkColorHex)!important}\
            body a[href][style*="padding" i]:is([style*="background" i],[bgcolor]){\
            border:1px solid \(linkColorHex)!important;border-radius:6px;text-decoration:none!important;}\
            body a *{color:\(linkColorHex)!important}\
            blockquote{border-left:3px solid \(borderColorCSS)!important;\
            color:\(mutedTextColorCSS)!important}\
            pre,code{background:\(codeBackgroundCSS)!important;\
            color:inherit!important}\
            pre,hr,\(dataTableSelector),\(dataTableHeaderCellSelector),\(dataTableCellSelector){\
            border-color:\(borderColorCSS)!important}\
            .brev-mail-metadata{background:\(metadataBackgroundCSS)!important;\
            color:\(metadataTextColorCSS)!important;\
            border-color:\(borderColorCSS)!important}\
            .brev-mail-metadata *{color:inherit!important}
            """
        } else {
            darkOverrides = ""
        }

        return """
        html,body{margin:0;padding:0;background:\(baseBackground);\
        color:\(bodyTextColor);\
        font:\(Int(bodyPointSize))px \(fontFamily.cssFamily);\
        font-weight:400;-webkit-font-smoothing:antialiased;\
        line-height:\(lineHeight);-webkit-text-size-adjust:100%;}\
        body{box-sizing:border-box;padding:\(inset)px;}\
        .brev-plain-text{max-width:72ch;overflow-wrap:anywhere;}\
        .brev-blocked-img{display:inline-block;color:\(mutedTextColorCSS);\
        font-size:.85em;font-weight:500;letter-spacing:.01em;vertical-align:baseline}\
        img,video{max-width:100%;height:auto}\
        :where(a,blockquote,li,p){overflow-wrap:anywhere}\
        :where(blockquote:not([class],[style])){padding-block:.25em}\
        ::highlight(brev-matches){background-color:color-mix(in srgb,\(linkColorHex) 32%,transparent)}\
        ::highlight(brev-current){background-color:color-mix(in srgb,\(linkColorHex) 58%,transparent);text-decoration:underline}\
        :where(p){margin:0 0 1em}:where(p:last-child){margin-bottom:0}\
        :where(body>:is(p,ul,ol):not([style],[class],[width])){max-inline-size:72ch;overflow-wrap:anywhere}\
        blockquote{border-left:3px solid \(borderColorCSS);\
        margin:0 0 0 4px;padding-left:10px;color:\(mutedTextColorCSS)}\
        a{color:\(linkColorHex)}\
        hr{border:0;border-top:1px solid \(borderColorCSS);\
        margin:16px 0 12px}\
        .brev-mail-metadata{box-sizing:border-box;margin:0 0 14px;\
        padding:8px 10px;border-left:3px solid \(borderColorCSS);\
        background:\(metadataBackgroundCSS);color:\(metadataTextColorCSS);\
        font-size:.92em;line-height:1.4}\
        .brev-mail-metadata b,.brev-mail-metadata strong{font-weight:600;\
        color:inherit}\
        pre,code{font-family:ui-monospace,SFMono-Regular,Menlo,monospace;\
        white-space:pre-wrap;word-break:break-word;tab-size:4;\
        background:\(codeBackgroundCSS)}\
        pre{padding:10px 12px;border-radius:6px;border:1px solid \(borderColorCSS);\
        margin:8px 0;max-width:100%;box-sizing:border-box;white-space:pre;overflow-x:auto}\
        code{padding:1px 4px;border-radius:4px}\
        pre code{padding:0;background:transparent;border:0;white-space:inherit}\
        :where(td[data-brev-amount]){text-align:right}\
        :where(table){--brev-data:0}\
        table{border-collapse:collapse;max-width:100%}\
        :where(\(dataTableSelector)){--brev-data:1;margin:8px 0}\
        td,th{vertical-align:top}\
        :where(\(dataTableHeaderCellSelector)){border-bottom:1px solid \(borderColorCSS);padding:6px 10px;\
        vertical-align:top;font-weight:600;font-variant-numeric:tabular-nums;\
        background:\(metadataBackgroundCSS)}\
        :where(\(dataTableHeaderCellSelector)):where(:not([align])){text-align:inherit}\
        :where(\(dataTableCellSelector)){border-bottom:1px solid \(borderColorCSS);\
        padding:6px 10px;vertical-align:top;font-variant-numeric:tabular-nums}\
        h1{font-size:1.5em;margin:.6em 0 .35em}\
        h2{font-size:1.3em;margin:.55em 0 .3em}\
        h3{font-size:1.15em;margin:.5em 0 .25em}\
        \(darkOverrides)
        """
    }

    var swiftUIBodyFont: Font {
        fontFamily.font(size: bodyPointSize)
    }

    /// Resolve platform traits on the main actor, then transform the runs off it.
    /// Reading a font descriptor on a cold background thread can deadlock AppKit.
    @MainActor
    func prepareNativeBody(_ imported: AttributedString) async -> AttributedString? {
        let base = swiftUIBodyFont
        var fonts: [Font] = []
        for (index, run) in imported.runs.enumerated() {
            if index > 0, index.isMultiple(of: 32) { await Task.yield() }
            guard !Task.isCancelled else { return nil }
            var font = base
            #if canImport(AppKit)
            let traits = run.appKit.font?.fontDescriptor.symbolicTraits ?? []
            if traits.contains(.bold) { font = font.bold() }
            if traits.contains(.italic) { font = font.italic() }
            #elseif canImport(UIKit)
            let traits = run.uiKit.font?.fontDescriptor.symbolicTraits ?? []
            if traits.contains(.traitBold) { font = font.bold() }
            if traits.contains(.traitItalic) { font = font.italic() }
            #endif
            fonts.append(font)
        }
        return await Self.applying(fonts, to: imported)
    }

    private nonisolated static func applying(_ fonts: [Font], to imported: AttributedString) async -> AttributedString? {
        var displayed = imported
        for (font, run) in zip(fonts, imported.runs) {
            guard !Task.isCancelled else { return nil }
            #if canImport(AppKit)
            displayed[run.range].appKit.font = nil
            #elseif canImport(UIKit)
            displayed[run.range].uiKit.font = nil
            #endif
            displayed[run.range].font = font
        }
        return displayed
    }

    static func cssColor(_ hex: String) -> String {
        var stripped = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if stripped.hasPrefix("#") { stripped.removeFirst() }

        guard [6, 8].contains(stripped.count),
              stripped.allSatisfy(\.isHexDigit) else {
            return "currentColor"
        }

        return "#\(stripped)"
    }

    static func isLightColor(_ hex: String) -> Bool {
        var stripped = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if stripped.hasPrefix("#") { stripped.removeFirst() }
        if stripped.count == 8 {
            stripped = String(stripped.prefix(6))
        }
        guard stripped.count == 6,
              let red = Int(stripped.prefix(2), radix: 16),
              let green = Int(stripped.dropFirst(2).prefix(2), radix: 16),
              let blue = Int(stripped.dropFirst(4).prefix(2), radix: 16)
        else {
            return false
        }
        let luminance = (0.2126 * Double(red) + 0.7152 * Double(green) + 0.0722 * Double(blue)) / 255
        return luminance > 0.6
    }
}

/// Keeps native plain-text readers on the same leading-aligned readable column.
struct MessageReadingColumn: ViewModifier {
    let style: MessageBodyStyle

    func body(content: Content) -> some View {
        content.frame(maxWidth: style.maximumReadingWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
