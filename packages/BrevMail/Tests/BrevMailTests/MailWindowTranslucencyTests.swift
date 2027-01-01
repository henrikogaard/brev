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
import BrevDesign
@testable import BrevMail
import BrevThemes
import SwiftUI
import Testing

@Suite("MailWindowTranslucency", .serialized)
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

        let splitViewScene = NavigationSplitView(columnVisibility: .constant(.all)) {
            List { Text(verbatim: "Inbox") }
                .scrollContentBackground(.hidden)
                .brevMailPaneSurface(.sidebar)
        } content: {
            List { Text(verbatim: "Message row") }
                .scrollContentBackground(.hidden)
                .brevMailPaneSurface(.messageList)
        } detail: {
            ScrollView { Text(verbatim: "Reader body") }
                .brevMailPaneSurface(.content)
        }
        .frame(width: 960, height: 600)
        .brevTheme(.brevMonoGrey)
        .background(
            BrevWindowSurfaceBackground(role: .mainWindow)
                .ignoresSafeArea()
                .brevPreferenceStore(defaults)
        )
        .background(
            BrevWindowTranslucencyConfigurator(windowRole: .mainWindow)
                .brevPreferenceStore(defaults)
        )
        .brevPreferenceStore(defaults)

        let host = NSHostingView(rootView: splitViewScene)
        host.frame = NSRect(x: 0, y: 0, width: 960, height: 600)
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

        await Self.waitUntil(in: window) {
            let views = Self.collectViews(in: host)
            guard let split = views.first(where: { $0 is NSSplitView }) as? NSSplitView else {
                return false
            }
            let descendants = Self.collectViews(in: split)
            let scrollViews = descendants.compactMap { $0 as? NSScrollView }
            let clipViews = descendants.compactMap { $0 as? NSClipView }
            guard !scrollViews.isEmpty,
                  scrollViews.allSatisfy({ !$0.drawsBackground }),
                  clipViews.allSatisfy({ !$0.drawsBackground }) else {
                return false
            }
            if NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
                return true
            }
            let effects = views.compactMap { $0 as? NSVisualEffectView }
            return !window.isOpaque
                && effects.contains { $0.blendingMode == .behindWindow && $0.material == expectedMainMaterial }
        }

        let allViews = Self.collectViews(in: host)
        let visualEffectViews = allViews.compactMap { $0 as? NSVisualEffectView }

        // Headless CI VMs may run with macOS Reduce Transparency enabled, in
        // which case Brev intentionally forces solid surfaces.
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency {
            #expect(!window.isOpaque)
            #expect(window.backgroundColor.alphaComponent == 0)
            #expect(visualEffectViews.contains {
                $0.blendingMode == .behindWindow && $0.material == expectedMainMaterial
            })
            #expect(!visualEffectViews.contains {
                $0.blendingMode == .behindWindow && $0.material == .windowBackground
            })
        }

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

    @Test("mail list and reader pane surfaces transmit backdrop colour in full-window mode and stay solid when off")
    func mailListAndReaderPaneSurfacesTransmitBackdropColorWhenTranslucent() throws {
        let solidListChroma = try Self.samplePaneChroma(
            policy: .messageList,
            preferences: WindowAppearancePreferences(
                mode: .solid,
                scope: .allWindows,
                surfaceOpacity: 0.25,
                sidebarOpacity: 0.13
            )
        )
        let solidReaderChroma = try Self.samplePaneChroma(
            policy: .content,
            preferences: WindowAppearancePreferences(
                mode: .solid,
                scope: .allWindows,
                surfaceOpacity: 0.25,
                sidebarOpacity: 0.13
            )
        )
        #expect(solidListChroma < 0.05)
        #expect(solidReaderChroma < 0.05)

        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency else { return }

        let translucentListChroma = try Self.samplePaneChroma(
            policy: .messageList,
            preferences: WindowAppearancePreferences(
                mode: .subtle,
                scope: .allWindows,
                surfaceOpacity: 0.25,
                sidebarOpacity: 0.13
            )
        )
        let translucentReaderChroma = try Self.samplePaneChroma(
            policy: .content,
            preferences: WindowAppearancePreferences(
                mode: .subtle,
                scope: .allWindows,
                surfaceOpacity: 0.25,
                sidebarOpacity: 0.13
            )
        )
        #expect(translucentListChroma > 0.35)
        #expect(translucentReaderChroma > 0.35)
    }

    private static func samplePaneChroma(
        policy: MailPaneSurfacePolicy,
        preferences: WindowAppearancePreferences
    ) throws -> CGFloat {
        let suiteName = "MailWindowTranslucency-Pane-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        preferences.save(to: defaults)

        let pane = Color.clear
            .brevMailPaneSurface(policy)
            .frame(width: 200, height: 200)
            .brevTheme(.brevMonoGrey)
            .background(Color(nsColor: .magenta))
            .brevPreferenceStore(defaults)

        let host = NSHostingController(rootView: pane)
        host.view.frame = NSRect(x: 0, y: 0, width: 200, height: 200)
        host.view.layoutSubtreeIfNeeded()

        let bitmap = try #require(host.view.bitmapImageRepForCachingDisplay(in: host.view.bounds))
        host.view.cacheDisplay(in: host.view.bounds, to: bitmap)

        let sample = try #require(
            bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.sRGB)
        )
        return min(
            sample.redComponent - sample.greenComponent,
            sample.blueComponent - sample.greenComponent
        )
    }

    private static func waitUntil(
        in window: NSWindow,
        maxSteps: Int = 80,
        condition: () -> Bool
    ) async {
        for _ in 0 ..< maxSteps {
            window.layoutIfNeeded()
            if condition() {
                return
            }
            // Flush one non-blocking RunLoop turn then suspend off @MainActor so
            // sibling Swift Concurrency tests on @MainActor are never starved.
            flushMainRunLoopOnce()
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    private static func flushMainRunLoopOnce() {
        RunLoop.main.run(mode: .default, before: .distantPast)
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
