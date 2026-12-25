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
@testable import BrevThemes
import SwiftUI
import Testing
#if os(macOS)
import AppKit
#endif

/// SwiftUI compares a shared value byte by byte until it has prepared the value's
/// type in the background. A busy device can delay that for minutes. Every view that
/// reads the theme then redraws on each pass, which froze the iPhone reader.
@Suite("Theme in the environment")
@MainActor
struct BrevThemeEnvironmentTests {
    @Test("a theme is one pointer, and equal themes are the same one")
    func equalThemesShareStorage() {
        let first = BrevTheme.brevMonoLight.withAccent(BrevColor("#112233"))
        let second = BrevTheme.brevMonoLight.withAccent(BrevColor("#112233"))
        #expect(MemoryLayout<BrevTheme>.size == MemoryLayout<UnsafeRawPointer>.size)
        #expect(bytes(of: first) == bytes(of: second))
        #expect(bytes(of: first) != bytes(of: .brevMonoLight))
    }

    @Test("many custom accents keep their own theme")
    func manyAccents() {
        let accents = (0 ..< 200).map { BrevColor(String(format: "#%06X", $0)) }
        let themes = accents.map { BrevTheme.brevMonoLight.withAccent($0) }
        for (theme, accent) in zip(themes, accents) {
            #expect(theme.accent == accent)
            #expect(theme == BrevTheme.brevMonoLight.withAccent(accent))
        }
    }

    private func bytes(of theme: BrevTheme) -> [UInt8] {
        withUnsafeBytes(of: theme) { Array($0) }
    }

    #if os(macOS)
    @Test("setting an equal theme again redraws nothing, another theme does")
    func equalThemeDoesNotRedraw() {
        let model = PassModel()
        let host = NSHostingView(rootView: ThemeWriter(model: model))
        host.frame = NSRect(x: 0, y: 0, width: 200, height: 100)
        host.layoutSubtreeIfNeeded()
        #expect(model.themesDrawn == ["brev-mono-light"])

        for _ in 0 ..< 3 {
            model.pass += 1
            settle(host)
        }
        #expect(model.themesDrawn == ["brev-mono-light"])

        model.theme = .brevMonoDark
        settle(host)
        #expect(model.themesDrawn == ["brev-mono-light", "brev-mono-dark"])
    }

    private func settle(_ host: NSView) {
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        host.layoutSubtreeIfNeeded()
    }
    #endif
}

#if os(macOS)
@MainActor
@Observable
private final class PassModel {
    var pass = 0
    var theme = BrevTheme.brevMonoLight
    @ObservationIgnored var themesDrawn: [String] = []
}

private struct ThemeWriter: View {
    let model: PassModel

    var body: some View {
        let _ = model.pass
        // Built anew on each pass, like a theme resolved from the settings.
        UnchangedPane()
            .environment(\.brevTheme, model.theme.withAccent(BrevColor(model.theme.accent.hex)))
            .environment(model)
    }
}

/// Has no input, so only the environment can redraw what is inside.
private struct UnchangedPane: View {
    var body: some View {
        ThemeReader()
    }
}

private struct ThemeReader: View {
    @Environment(\.brevTheme) private var theme
    @Environment(PassModel.self) private var model

    var body: some View {
        let _ = model.themesDrawn.append(theme.id)
        Text(verbatim: theme.id)
    }
}
#endif
