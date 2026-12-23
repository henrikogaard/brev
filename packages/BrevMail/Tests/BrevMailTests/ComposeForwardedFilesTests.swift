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
import Foundation
import SwiftUI
import Testing

/// The rules for each file of a forwarded message. `ComposeDraftPreservationTests` covers the composer.
@Suite("ComposeForwardedFiles")
@MainActor
struct ComposeForwardedFilesTests {
    /// A composer that only holds files.
    @MainActor
    private final class Composer {
        let files: ComposeForwardedFiles
        private(set) var attached: [PendingAttachment] = []
        private(set) var downloads: [String] = []
        private let original: [BrevBackend.Attachment]
        private let byteCount: Int

        init(_ original: [BrevBackend.Attachment], byteCount: Int = 4, attached: [PendingAttachment] = []) {
            let header = MessageHeader(
                id: "m", threadID: "t", folderID: "f", from: Correspondent(email: "a@example.org"), to: [],
                subject: "Files", snippet: "", date: Date(timeIntervalSince1970: 0), messageID: nil
            )
            files = ComposeForwardedFiles(of: header)
            self.original = original
            self.byteCount = byteCount
            self.attached = attached
        }

        func load() async {
            files.load(ComposeForwardedFiles.Transfer(
                original: { MessageBody(messageID: "m", attachments: self.original) },
                download: { file in
                    self.downloads.append(file.name)
                    return Data(count: self.byteCount)
                },
                attached: { self.attached },
                attach: { self.attached.append($0) }
            ))
            await files.finishLoading()
        }
    }

    private func attachment(_ name: String, type: String = "application/pdf", sizeBytes: Int = 4) -> BrevBackend.Attachment {
        BrevBackend.Attachment(id: UUID().uuidString, name: name, mimeType: type, sizeBytes: sizeBytes)
    }

    @Test("a file over the size limit is named, and the next one still arrives")
    func sizeLimit() async {
        let own = PendingAttachment(
            filename: "own.pdf", mimeType: "application/pdf",
            data: Data(count: ComposeAttachmentImport.maxAttachmentByteCount - 4)
        )
        let known = Composer([attachment("large.pdf", sizeBytes: 60_000_000), attachment("small.pdf")], attached: [own])
        await known.load()
        #expect(known.attached.map(\.filename) == ["own.pdf", "small.pdf"])
        #expect(known.downloads == ["small.pdf"], "A file that cannot fit is not downloaded.")
        #expect(known.files.rows.map(\.errorMessage)
            == [ComposeAttachmentImport.attachmentBudgetExceededMessage(filename: "large.pdf")])

        // The account did not know the size.
        let unknown = Composer([attachment("large.pdf", sizeBytes: 0)], byteCount: 5, attached: [own])
        await unknown.load()
        #expect(unknown.attached.count == 1)
        #expect(unknown.files.rows.map(\.errorMessage)
            == [ComposeAttachmentImport.attachmentBudgetExceededMessage(filename: "large.pdf")])
    }

    @Test("received names and types are safe in the new message")
    func namesAndTypes() async {
        let composer = Composer([
            attachment("a.pdf"), attachment("a.pdf"), attachment("../b\r\nBcc: x.pdf"),
            attachment("c.txt", type: "Text/Plain; charset=utf-8"),
            attachment("d.bin", type: "application/pdf\r\nBcc: x@example.org"),
            attachment("e.eml", type: "multipart/mixed"), attachment("f", type: ""),
        ])

        await composer.load()

        #expect(composer.files.missing.isEmpty)
        #expect(composer.attached.map(\.mimeType) == [
            "application/pdf", "application/pdf", "application/pdf", "Text/Plain",
            "application/octet-stream", "application/octet-stream", "application/octet-stream",
        ])
        let names = composer.attached.map(\.filename)
        #expect(Set(names).count == 7)
        #expect(names.first == "a.pdf")
        #expect(names.allSatisfy { !$0.contains("/") && !$0.contains("\r") && !$0.contains("\n") })
    }

    @Test("a message without files shows no row, and only a forward waits for one")
    func noFiles() async {
        let composer = Composer([])
        #expect(composer.files.rows.isEmpty)
        #expect(composer.files.refuse())
        #expect(composer.files.rows.count == 1, "A refused Send shows what it waits for.")
        await composer.load()
        #expect(composer.files.missing.isEmpty)
        #expect(!composer.files.refuse())

        #expect(!ComposeForwardedFiles(of: nil).refuse())
    }

    #if os(macOS)
    @Test("a loading file takes one compact row, and a failed one adds its reason below")
    func rowHeight() async {
        func height(_ files: [ComposeForwardedFiles.File]) -> CGFloat {
            let rows = ComposeAttachmentRows(
                attachments: [], retry: { _ in }, remove: { _ in }, onFailure: { _ in }, forwarded: files
            )
            return NSHostingController(rootView: rows).sizeThatFits(in: CGSize(width: 680, height: 380)).height
        }
        var file = ComposeForwardedFiles.File(attachment("Brief.pdf"))
        let loading = height([file])
        #expect((28 ... 44).contains(loading))
        file.errorMessage = "Couldn't download \"Brief.pdf\": Offline"
        #expect(height([file]) > loading + 8)
    }
    #endif
}
