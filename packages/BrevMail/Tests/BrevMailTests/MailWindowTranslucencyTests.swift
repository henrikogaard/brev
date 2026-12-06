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

#if os(macOS)
import AppKit
import BrevBackend
import BrevDesign
@testable import BrevMail
import BrevThemes
import SwiftUI
import Testing

@Suite("MailWindowTranslucency")
@MainActor
struct MailWindowTranslucencyTests {
    @Test(
        "full-window transparency uses behind-window translucent materials and clears split-view column fills",
        arguments: [
            (WindowTranslucencyMode.subtle, NSVisualEffectView.Material.underWindowBackground),
            (WindowTranslucencyMode.frosted, NSVisualEffectView.Material.sidebar),
            (WindowTranslucencyMode.glass, NSVisualEffectView.Material.sidebar)
        ]
    )
    func fullWindowTransparencyClearsColumnsAndAvoidsOpaqueWindowBackground(
        mode: WindowTranslucencyMode,
        expectedMainMaterial: NSVisualEffectView.Material
    ) async throws {
        let suiteName = "MailWindowTranslucency-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        WindowAppearancePreferences(
            mode: mode,
            scope: .allWindows,
            surfaceOpacity: 0.32,
            sidebarOpacity: 0.13
        ).save(to: defaults)

        let rootView = BrevMailRootView(
            backend: MockBackend(),
            onChangeTheme: { _ in }
        )
        .frame(width: 1120, height: 700)
        .brevTheme(.brevMonoGrey)
        .background(BrevWindowSurfaceBackground(role: .mainWindow).ignoresSafeArea())
        .brevWindowTranslucency(windowRole: .mainWindow)
        .defaultAppStorage(defaults)

        let host = NSHostingView(rootView: rootView)
        host.frame = NSRect(x: 0, y: 0, width: 1120, height: 700)
        let window = NSWindow(
            contentRect: host.frame,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFront(nil)
        defer { window.close() }

        await Self.settleLayout()

        // Window backing itself must be transparent so behind-window materials show through.
        #expect(!window.isOpaque)
        #expect(window.backgroundColor.alphaComponent == 0)

        let allViews = Self.collectViews(in: host)
        let visualEffectViews = allViews.compactMap { $0 as? NSVisualEffectView }

        // Root `.mainWindow` material must be translucent behind-window, never opaque `.windowBackground`.
        #expect(visualEffectViews.contains {
            $0.blendingMode == .behindWindow && $0.material == expectedMainMaterial
        })
        #expect(!visualEffectViews.contains {
            $0.blendingMode == .behindWindow && $0.material == .windowBackground
        })

        // Split view columns (mail list and reader) must not keep opaque scroll/clip backgrounds.
        let splitView = try #require(allViews.first { $0 is NSSplitView } as? NSSplitView)
        let splitDescendants = Self.collectViews(in: splitView)
        let opaqueScrollViews = splitDescendants.compactMap { $0 as? NSScrollView }.filter(\.drawsBackground)
        let opaqueClipViews = splitDescendants.compactMap { $0 as? NSClipView }.filter(\.drawsBackground)
        #expect(opaqueScrollViews.isEmpty)
        #expect(opaqueClipViews.isEmpty)

        // None of the split-view column wrappers themselves may carry an opaque layer fill.
        for column in splitView.subviews where column.frame.width > 100 && column.frame.height > 100 {
            let alpha = column.layer?.backgroundColor?.alpha ?? 0
            #expect(alpha == 0)
        }
    }

    @Test("mail list and reader columns transmit backdrop colour in full-window mode and stay solid when off")
    func mailListAndReaderTransmitBackdropColorWhenTranslucent() async throws {
        let translucent = try await Self.sampleColumnChroma(
            preferences: WindowAppearancePreferences(
                mode: .subtle,
                scope: .allWindows,
                surfaceOpacity: 0.25,
                sidebarOpacity: 0.13
            )
        )
        let solid = try await Self.sampleColumnChroma(
            preferences: WindowAppearancePreferences(
                mode: .solid,
                scope: .allWindows,
                surfaceOpacity: 0.25,
                sidebarOpacity: 0.13
            )
        )

        #expect(translucent.listChroma > 0.35)
        #expect(translucent.readerChroma > 0.35)
        #expect(solid.listChroma < 0.05)
        #expect(solid.readerChroma < 0.05)
    }

    private static func sampleColumnChroma(
        preferences: WindowAppearancePreferences
    ) async throws -> (listChroma: CGFloat, readerChroma: CGFloat) {
        let suiteName = "MailWindowTranslucency-Backdrop-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        preferences.save(to: defaults)

        let rootView = BrevMailRootView(
            backend: MockBackend(),
            onChangeTheme: { _ in }
        )
        .frame(width: 1120, height: 700)
        .brevTheme(.brevMonoGrey)
        .background(Color(nsColor: .magenta))
        .defaultAppStorage(defaults)

        let host = NSHostingView(rootView: rootView)
        host.frame = NSRect(x: 0, y: 0, width: 1120, height: 700)
        let window = NSWindow(
            contentRect: host.frame,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFront(nil)
        defer { window.close() }

        await settleLayout()
        host.layoutSubtreeIfNeeded()

        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)

        let scaleX = CGFloat(bitmap.pixelsWide) / host.bounds.width
        let scaleY = CGFloat(bitmap.pixelsHigh) / host.bounds.height

        let listSample = try #require(
            bitmap.colorAt(x: Int(380 * scaleX), y: Int(620 * scaleY))?.usingColorSpace(.sRGB)
        )
        let readerSample = try #require(
            bitmap.colorAt(x: Int(900 * scaleX), y: Int(620 * scaleY))?.usingColorSpace(.sRGB)
        )

        let listChroma = min(
            listSample.redComponent - listSample.greenComponent,
            listSample.blueComponent - listSample.greenComponent
        )
        let readerChroma = min(
            readerSample.redComponent - readerSample.greenComponent,
            readerSample.blueComponent - readerSample.greenComponent
        )
        return (listChroma, readerChroma)
    }

    private static func settleLayout() async {
        for _ in 0 ..< 25 {
            pumpMainRunLoopStep()
            await Task.yield()
        }
    }

    private static func pumpMainRunLoopStep() {
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
    }

    private static func collectViews(in root: NSView) -> [NSView] {
        var result: [NSView] = [root]
        for subview in root.subviews {
            result.append(contentsOf: collectViews(in: subview))
        }
        return result
    }
}
#endif
