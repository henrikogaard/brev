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
@testable import BrevMail
import BrevThemes
import SnapshotTesting
import SwiftUI
import Testing

@Suite("Default mail selection snapshots")
@MainActor
struct MonoMailSelectionSnapshotTests {
    @Test("selected rows and thread children keep readable metadata",
          arguments: [BrevTheme.brevMonoLight, BrevTheme.brevMonoDark], [true, false])
    func selection(theme: BrevTheme, active: Bool) {
        let view = rows(theme: theme, active: active)
        let host = NSHostingController(rootView: view)
        host.view.frame = CGRect(x: 0, y: 0, width: 420, height: 160)
        assertSnapshot(of: host, as: .image(precision: 0.99, perceptualPrecision: 0.98, size: CGSize(width: 420, height: 160)),
                       named: "\(theme.id)-\(active ? "active" : "inactive")",
                       record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil)
    }

    /// Sample the rendered rows against the token. This catches a native highlight
    /// painting over Brev's selection even if both text colours still pass contrast.
    @Test("Paper and Graphite paint the same selection in parent and child rows",
          arguments: [BrevTheme.paper, BrevTheme.graphite], [true, false])
    func defaultSelection(theme: BrevTheme, active: Bool) throws {
        // Draw the reference strip in the same AppKit bitmap as the rows so
        // the display profile transforms the token and the row fills alike.
        let token = active ? theme.selection : theme.inactiveSelection
        let view = rows(theme: theme, active: active)
            .overlay(alignment: .leading) { token.color.frame(width: 8) }
        let host = NSHostingController(rootView: view)
        host.view.frame = CGRect(x: 0, y: 0, width: 420, height: 160)
        host.view.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.view.bitmapImageRepForCachingDisplay(in: host.view.bounds))
        host.view.cacheDisplay(in: host.view.bounds, to: bitmap)
        let width = bitmap.pixelsWide
        let height = bitmap.pixelsHigh
        let expected = try #require(bitmap.colorAt(x: 3, y: height / 2)?.usingColorSpace(.sRGB))
        try #require(expected.alphaComponent > 0.99)

        // The parent extends below the midpoint. Keep each sample band
        // inside one row, excluding the reference strip and thread rail.
        for range in [height / 10 ..< height * 3 / 10, height * 7 / 10 ..< height * 9 / 10] {
            var hits = 0
            for y in stride(from: range.lowerBound, to: range.upperBound, by: 4) {
                for x in stride(from: width / 7, to: width - 8, by: 4) {
                    guard let pixel = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                    if pixel.alphaComponent > 0.99,
                       abs(pixel.redComponent - expected.redComponent) < 0.012,
                       abs(pixel.greenComponent - expected.greenComponent) < 0.012,
                       abs(pixel.blueComponent - expected.blueComponent) < 0.012 {
                        hits += 1
                    }
                }
            }
            #expect(hits > 100, "\(theme.id) active=\(active) y=\(range) matched \(hits) pixels")
        }
    }

    private func rows(theme: BrevTheme, active: Bool) -> some View {
        let header = MessageHeader(id: "same", threadID: "thread", folderID: "inbox",
                                   from: Correspondent(name: "Ingrid Halvorsen", email: "ingrid@example.com"),
                                   subject: "The launch plan is ready for review",
                                   snippet: "The rollback plan and support rota are ready.", date: .distantPast)
        return VStack(spacing: 8) {
            MessageListRow(header: header, threadCount: 2, isSelected: true, isChecked: false,
                           isInSelectionMode: false, isPinned: false, isThreadExpanded: true,
                           showAvatar: false, previewLineCount: 1, fontFamily: .system, textSize: .medium,
                           density: .comfortable, showsAbsoluteArrivalTime: false, sourceContext: "Work",
                           isBlockedSender: false, hasFollowUp: false, onActivate: {}, onToggleCheck: {}, onToggleThread: {})
            ThreadInlineChildRow(
                header: header,
                isSelected: true,
                position: .only,
                showAvatar: false,
                onSelect: {}
            )
        }
        .frame(width: 420, height: 160)
        .background(theme.bgPrimary.color)
        .brevTheme(theme)
        .environment(\.controlActiveState, active ? .key : .inactive)
    }
}
#endif
