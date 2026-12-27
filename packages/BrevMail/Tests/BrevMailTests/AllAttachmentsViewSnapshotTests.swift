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

import BrevBackend
@testable import BrevMail
import BrevThemes
import SnapshotTesting
import SwiftUI
import Testing
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif

/// Snapshots for the attachment browser and its filtered empty state.
@Suite("All Attachments snapshots", .serialized)
@MainActor
struct AllAttachmentsViewSnapshotTests {
    private static let theme = BrevTheme.brevBuiltIns.first!

    @Test("Populated attachment list renders")
    func populated() async throws {
        try await assert(records: Self.populatedRecords, named: "populated")
    }

    @Test("Empty attachment list renders the empty state")
    func emptyState() async throws {
        try await assert(records: [], named: "emptyState")
    }

    @Test("Degraded attachment renders the download-required badge")
    func degraded() async throws {
        try await assert(records: [Self.degradedRecord], named: "degraded")
    }

    @Test("Query-filtered list narrows to matching attachments")
    func queryFiltered() async throws {
        try await assert(
            records: Self.populatedRecords,
            filter: AttachmentSearchFilter(query: "report"),
            named: "queryFiltered"
        )
    }

    @Test("A filter with no matches offers to restore all attachments")
    func noMatches() async throws {
        try await assert(records: Self.populatedRecords, filter: AttachmentSearchFilter(query: "missing"), named: "noMatches")
    }

    #if os(macOS)
    private actor InterruptibleProvider: AttachmentSearchRecordProviding {
        var interrupted = false

        func visitRecords(_ receive: ([AttachmentSearchRecord]) async -> Void) async {
            let records = await AllAttachmentsViewSnapshotTests.populatedRecords
            await receive([records[interrupted ? 1 : 0]])
            guard !interrupted else { return }
            try? await Task.sleep(for: .seconds(10))
            interrupted = Task.isCancelled
        }
    }

    @Test("Reappearing after an interrupted scan replaces an equal-sized attachment batch")
    func interruptedScan() async throws {
        let provider = InterruptibleProvider()
        let browser = AllAttachmentsView(provider: provider, navigation: MailNavigationState(), onOpen: { _ in })
        let host = NSHostingView(rootView: browser.frame(width: 390, height: 700).brevTheme(Self.theme))
        let window = NSWindow(contentRect: CGRect(x: -4000, y: 0, width: 390, height: 700),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        _ = try await MailHostedControl.element(in: window, containing: "report.pdf")
        window.contentView = nil
        for _ in 0 ..< 100 {
            if await provider.interrupted { break }
            try await Task.sleep(for: .milliseconds(30))
        }
        try #require(await provider.interrupted)
        window.contentView = host
        _ = try await MailHostedControl.element(in: window, containing: "hero.png")
    }
    #endif

    private func assert(
        records: [AttachmentSearchRecord],
        filter: AttachmentSearchFilter = .allAttachments,
        named: String
    ) async throws {
        let theme = Self.theme
        // Render the loaded state directly on both platforms. The interrupted
        // scan test above exercises asynchronous delivery in a mounted list.
        let browser = AllAttachmentsView(
            previewRecords: records,
            navigation: MailNavigationState(),
            filter: filter,
            referenceDate: Date(timeIntervalSince1970: 1_800_030_000),
            onOpen: { _ in }
        )
        // Rows show clock times, so a computer in another time zone needs the same ones.
        let utc = try #require(TimeZone(identifier: "UTC"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = utc
        let view = browser.frame(width: 390, height: 700)
            .background(theme.bgPrimary.color)
            .brevTheme(theme)
            .environment(\.locale, Locale(identifier: "en_US"))
            .environment(\.calendar, calendar)
            .environment(\.timeZone, utc)

        #if canImport(UIKit)
        let host = UIHostingController(rootView: view)
        host.view.backgroundColor = .clear

        assertSnapshot(
            of: host,
            as: .image(on: .iPhone13Pro, traits: .init(displayScale: 2)),
            named: named
        )
        #else
        let host = NSHostingView(rootView: view)
        host.appearance = NSAppearance(named: theme.mode.colorScheme == .dark ? .darkAqua : .aqua)
        // AppKit materializes native list rows only after the content enters a window.
        // Give the list a fixed viewport while it lays out the rows.
        let viewport = NSView(frame: CGRect(x: 0, y: 0, width: 390, height: 700))
        host.sizingOptions = []
        host.frame = viewport.bounds
        viewport.addSubview(host)
        let window = NSWindow(contentRect: CGRect(x: -4000, y: 0, width: 390, height: 700),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = viewport
        window.orderBack(nil)
        defer { window.close() }
        window.layoutIfNeeded()
        let rows = AttachmentSearchPresentation.rows(records: records, filter: filter)
        let expected = rows.first?.filename ?? (records.isEmpty ? "No attachments" : "Clear Filters")
        let firstControl = try await MailHostedControl.element(
            in: window,
            containing: expected,
            role: named == "noMatches" ? .button : nil
        )
        host.layoutSubtreeIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let image = NSImage(size: host.bounds.size)
        image.addRepresentation(rep)
        assertSnapshot(of: image, as: .image(precision: 0.995, perceptualPrecision: 0.98),
                       named: mailChromeSnapshotName("mac-" + named),
                       record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil)
        if named == "noMatches" {
            #expect(firstControl.press())
            _ = try await MailHostedControl.element(in: window, containing: "report.pdf")
        }
        #endif
    }

    private static let source = MailSourceID(accountID: "account-a", mailboxID: "mailbox-a")

    private static var populatedRecords: [AttachmentSearchRecord] {
        [
            AttachmentSearchRecord(
                sourceID: source,
                sourceName: "Personal",
                header: header(
                    id: "message-1",
                    folderID: "inbox",
                    subject: "Q2 report",
                    from: "finance@example.com",
                    date: Date(timeIntervalSince1970: 1_800_000_000)
                ),
                folderName: "Inbox",
                attachment: Attachment(
                    id: "attachment-1",
                    name: "report.pdf",
                    mimeType: "application/pdf",
                    sizeBytes: 4096,
                    resource: "cached://attachment-1"
                ),
                bodyCacheState: .cached,
                contentIndexState: .indexed
            ),
            AttachmentSearchRecord(
                sourceID: source,
                sourceName: "Personal",
                header: header(
                    id: "message-2",
                    folderID: "inbox",
                    subject: "Launch photos",
                    from: "design@example.com",
                    date: Date(timeIntervalSince1970: 1_799_000_000)
                ),
                folderName: "Inbox",
                attachment: Attachment(
                    id: "attachment-2",
                    name: "hero.png",
                    mimeType: "image/png",
                    sizeBytes: 8192,
                    resource: "cached://attachment-2"
                ),
                bodyCacheState: .cached,
                contentIndexState: .indexed
            ),
            AttachmentSearchRecord(
                sourceID: source,
                sourceName: "Personal",
                header: header(
                    id: "message-3",
                    folderID: "archive",
                    subject: "Signed contract",
                    from: "legal@example.com",
                    date: Date(timeIntervalSince1970: 1_798_000_000)
                ),
                folderName: "Archive",
                attachment: Attachment(
                    id: "attachment-3",
                    name: "contract.docx",
                    mimeType: "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
                    sizeBytes: 2048,
                    resource: "cached://attachment-3"
                ),
                bodyCacheState: .cached,
                contentIndexState: .indexed
            )
        ]
    }

    private static var degradedRecord: AttachmentSearchRecord {
        AttachmentSearchRecord(
            sourceID: source,
            sourceName: "Personal",
            header: header(
                id: "message-9",
                folderID: "inbox",
                subject: "Plans",
                from: "ada@example.com",
                date: Date(timeIntervalSince1970: 1_797_000_000)
            ),
            folderName: "Inbox",
            attachment: Attachment(
                id: "plans",
                name: "plans.pages",
                mimeType: "application/octet-stream",
                sizeBytes: 100,
                resource: nil
            ),
            bodyCacheState: .headerOnly,
            contentIndexState: .notIndexed
        )
    }

    private static func header(
        id: String,
        folderID: String,
        subject: String,
        from: String,
        date: Date
    ) -> MessageHeader {
        MessageHeader(
            id: id,
            threadID: "thread-\(id)",
            folderID: folderID,
            from: Correspondent(email: from),
            to: [Correspondent(email: "me@example.com")],
            subject: subject,
            snippet: "",
            date: date,
            hasAttachments: true
        )
    }
}
