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

@testable import BrevWidgets
import Foundation
import Testing

@Suite("WidgetSnapshotStore")
struct WidgetSnapshotStoreTests {
    private func temporaryStore() throws -> (WidgetSnapshotStore, URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("brev-widget-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return (WidgetSnapshotStore(directory: directory), directory)
    }

    @Test("snapshot round-trips through the shared container")
    func snapshotRoundTrip() throws {
        let (store, directory) = try temporaryStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        let snapshot = WidgetSnapshot(
            generatedAt: Date(timeIntervalSince1970: 1_700_000_000),
            totalUnread: 7,
            previews: [
                WidgetMessagePreview(
                    senderName: "Ina",
                    subject: "Hei",
                    receivedAt: Date(timeIntervalSince1970: 1_700_000_000),
                    accountName: "Privat"
                )
            ],
            showsPreviews: true
        )
        store.save(snapshot)
        #expect(store.load() == snapshot)
    }

    @Test("two messages with the same subject in the same second are two rows")
    func distinctRows() {
        let rows = ["a", "b"].map { id in
            WidgetMessagePreview(
                senderName: "CI",
                subject: "Build failed",
                receivedAt: Date(timeIntervalSince1970: 1_700_000_000),
                link: URL(string: "brev://message/\(id)")
            )
        }
        #expect(Set(rows.map(\.id)).count == 2)
    }

    @Test("turning previews off is a change, also when no message is shown")
    func previewSettingIsContent() {
        let snapshot = WidgetSnapshot(totalUnread: 3, previews: [], showsPreviews: true)
        #expect(!snapshot.sameContent(as: WidgetSnapshot(totalUnread: 3, previews: [], showsPreviews: false)))
        #expect(snapshot.sameContent(as: WidgetSnapshot(totalUnread: 3, previews: [], showsPreviews: true)))
    }

    #if canImport(WidgetKit)
    @Test("a widget without messages gives the real reason", arguments: [
        (nil, nil, "Open Brev to see your mail."),
        (7, false, "Message previews are off in Brev's settings."),
        // Not downloaded yet, or written by an older version of Brev.
        (7, true, "Open Brev to see your mail."),
        (7, nil, "Open Brev to see your mail."),
        (0, true, "You're all caught up."),
        (0, false, "You're all caught up.")
    ] as [(Int?, Bool?, String)])
    func emptyReason(unread: Int?, showsPreviews: Bool?, text: String) {
        let snapshot = unread.map { WidgetSnapshot(totalUnread: $0, previews: [], showsPreviews: showsPreviews) }
        #expect(MailSummaryEmptyNote(snapshot).text == text)
    }
    #endif

    @Test("missing file and missing container both read as nil")
    func missingReadsNil() throws {
        let (store, directory) = try temporaryStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        #expect(store.load() == nil)
        #expect(WidgetSnapshotStore(directory: nil).load() == nil)
    }

    @Test("clear removes the snapshot file and tolerates a missing one")
    func clearRemovesFile() throws {
        let (store, directory) = try temporaryStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        store.save(WidgetSnapshot(totalUnread: 3, previews: []))
        store.clear()
        #expect(store.load() == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
        store.clear()
        WidgetSnapshotStore(directory: nil).clear()
    }

    @Test("a newer major schema version falls back to the empty state")
    func futureVersionReadsNil() throws {
        let (store, directory) = try temporaryStore()
        defer { try? FileManager.default.removeItem(at: directory) }
        var snapshot = WidgetSnapshot(totalUnread: 1, previews: [])
        snapshot.version = WidgetSnapshot.currentVersion + 1
        store.save(snapshot)
        #expect(store.load() == nil)
    }
}
