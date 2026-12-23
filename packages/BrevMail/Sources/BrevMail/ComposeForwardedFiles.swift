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
import Foundation
import Observation

/// The original message's files on their way into a forward.
///
/// The composer opens at once and shows every file here until its bytes have arrived. Then the file is an
/// ordinary attachment of the new message. While a file is `missing`, Send refuses and Save keeps the composer
/// open.
@Observable
@MainActor
final class ComposeForwardedFiles {
    struct File: Identifiable, Equatable {
        let id = UUID()
        /// `nil` in the row that stands for all files until the original message has loaded.
        let attachment: Attachment?
        /// Why the file did not load. `nil` while it waits or loads.
        var errorMessage: String?

        init(_ attachment: Attachment?) {
            self.attachment = attachment
        }

        var filename: String {
            guard let attachment else { return String(localized: "Files from the original message", bundle: .module) }
            return MessageAttachmentDownloadFilenamePolicy.safeFilename(suggestedName: attachment.name)
        }

        var formattedSize: String? {
            guard let attachment, attachment.sizeBytes > 0 else { return nil }
            return ByteCountFormatter.string(fromByteCount: Int64(attachment.sizeBytes), countStyle: .file)
        }
    }

    /// Where the files come from and where they go. It holds the composer, so it is passed on every start and
    /// let go of when nothing is loading.
    struct Transfer {
        let original: @MainActor () async -> MessageBody?
        let download: @MainActor (Attachment) async throws -> Data
        /// The files the message has now.
        let attached: @MainActor () -> [PendingAttachment]
        let attach: @MainActor (PendingAttachment) -> Void
    }

    /// The files that are not in the message yet, in the order of the original message.
    private(set) var missing: [File]
    /// The user tried to send or save without these files.
    private var isRefused = false
    /// Whether the message list saw files. The row for the original message then shows before it has loaded.
    private let expectsFiles: Bool
    private var loading: (file: File.ID, task: Task<Void, Never>)?

    /// - Parameter original: The message to forward, or `nil` when the composer forwards nothing.
    init(of original: MessageHeader?) {
        missing = original == nil ? [] : [File(nil)]
        expectsFiles = original?.hasAttachments == true
    }

    /// The files to show in the composer.
    var rows: [File] {
        missing.filter { $0.attachment != nil || $0.errorMessage != nil || expectsFiles || isRefused }
    }

    /// Why the message was not sent or saved, until the last file is here or removed.
    var refusal: String? {
        guard isRefused, !missing.isEmpty else { return nil }
        guard missing.allSatisfy({ $0.errorMessage == nil }) else {
            return String(localized: "Retry or remove failed attachments before saving or sending.", bundle: .module)
        }
        return String(
            localized: "The files from the original message are still loading. Wait for them or remove them, then try again.",
            bundle: .module
        )
    }

    /// Returns whether the message must not be sent or closed yet, and shows why.
    func refuse() -> Bool {
        isRefused = !missing.isEmpty
        return isRefused
    }

    func dismissRefusal() {
        isRefused = false
    }

    /// Loads one file after the other. Does nothing while files are loading or when none is left.
    func load(_ transfer: Transfer) {
        guard loading == nil, let file = missing.first(where: { $0.errorMessage == nil }) else { return }
        loading = (file.id, Task {
            let errorMessage = await add(file, with: transfer)
            guard !Task.isCancelled else { return }
            loading = nil
            if let index = missing.firstIndex(where: { $0.id == file.id }) {
                if let errorMessage {
                    missing[index].errorMessage = errorMessage
                } else {
                    missing.remove(at: index)
                }
            }
            load(transfer)
        })
    }

    /// Tries a file again that did not load.
    func retry(_ id: File.ID, _ transfer: Transfer) {
        guard let index = missing.firstIndex(where: { $0.id == id }) else { return }
        missing[index].errorMessage = nil
        load(transfer)
    }

    /// Continues without a file. The next one does not wait for it.
    func remove(_ id: File.ID, _ transfer: Transfer) {
        missing.removeAll { $0.id == id }
        guard loading?.file == id else { return }
        cancel()
        load(transfer)
    }

    /// Stops loading. `load` continues where it stopped.
    func cancel() {
        loading?.task.cancel()
        loading = nil
    }

    /// Waits until every file has loaded or failed.
    func finishLoading() async {
        while await finishNextFile() {}
    }

    /// Waits until the file that loads now has loaded or failed.
    /// - Returns: `false` when nothing was loading.
    func finishNextFile() async -> Bool {
        guard let task = loading?.task else { return false }
        await task.value
        return true
    }

    /// Returns why the file could not be added.
    private func add(_ file: File, with transfer: Transfer) async -> String? {
        guard let attachment = file.attachment else {
            guard let original = await transfer.original() else {
                return String(localized: "Couldn't load the original message, so its files are missing.", bundle: .module)
            }
            if !Task.isCancelled { missing += original.attachments.map(File.init) }
            return nil
        }
        // A size from the server can be the encoded one, which is up to 1.4 times the file.
        guard attachment.sizeBytes / 14 * 10 <= Self.freeByteCount(transfer) else {
            return ComposeAttachmentImport.attachmentBudgetExceededMessage(filename: file.filename)
        }
        do {
            let data = try await transfer.download(attachment)
            guard !Task.isCancelled else { return nil }
            guard data.count <= Self.freeByteCount(transfer) else {
                return ComposeAttachmentImport.attachmentBudgetExceededMessage(filename: file.filename)
            }
            let usedNames = Set(transfer.attached().map(\.filename))
            transfer.attach(PendingAttachment(
                filename: MessageAttachmentDownloadFilenamePolicy.uniqueFilename(
                    baseName: file.filename, fileExists: usedNames.contains
                ),
                mimeType: Self.mimeType(attachment.mimeType),
                data: data
            ))
            return nil
        } catch {
            return MessageDetailPresentation.attachmentDownloadErrorMessage(filename: attachment.name, error: error)
        }
    }

    private static func freeByteCount(_ transfer: Transfer) -> Int {
        ComposeAttachmentImport.maxAttachmentByteCount - transfer.attached().reduce(0) { $0 + $1.data.count }
    }

    /// The type comes from a received message and ends up in a header of the new one, so only a plain type passes.
    static func mimeType(_ received: String) -> String {
        let type = received.prefix { $0 != ";" }.trimmingCharacters(in: .whitespacesAndNewlines)
        let pattern = #"\A(?!multipart/)[A-Za-z0-9!#$&^_.+-]+/[A-Za-z0-9!#$&^_.+-]+\z"#
        return type.range(of: pattern, options: [.regularExpression, .caseInsensitive]) == nil
            ? "application/octet-stream" : type
    }
}
