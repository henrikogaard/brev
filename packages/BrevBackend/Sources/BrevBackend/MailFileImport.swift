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

import Foundation

/// What was picked to import mail from.
public enum MailImportSourceFormat: String, Equatable, Sendable {
    /// One file with many messages.
    case mbox
    /// One file with one message.
    case eml
    /// A folder with one file for each message.
    case maildir
}

/// A file or folder whose mail is copied into a folder in Brev.
public struct MailImportRequest: Equatable, Sendable {
    /// Where the mail is read from.
    public let url: URL
    /// How the mail is stored there.
    public let format: MailImportSourceFormat

    /// Creates a request for a source whose format is known.
    public init(url: URL, format: MailImportSourceFormat) {
        self.url = url
        self.format = format
    }

    /// Creates a request for what the user picked. A folder is a Maildir, a file
    /// that ends in `eml` is one message, and any other file is an MBOX archive.
    public init(picked url: URL) {
        let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        let isMessage = url.pathExtension.lowercased() == "eml"
        self.init(url: url, format: isFolder ? .maildir : isMessage ? .eml : .mbox)
    }

    /// The picked item's name, without the ending of a file.
    public var sourceName: String {
        let name = format == .maildir ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent
        return name.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A name for a new folder with the mail, which none of `names` has already.
    public func folderName(avoiding names: some Sequence<String>) -> String {
        let taken = Set(names.map { $0.lowercased() })
        let name = String(localized: "Imported \(sourceName)", bundle: .module)
        var candidate = name
        var number = 2
        while taken.contains(candidate.lowercased()) {
            candidate = "\(name) \(number)"
            number += 1
        }
        return candidate
    }

    /// Reads the mail and copies it into a folder, a batch at a time.
    /// - Parameters:
    ///   - folder: Where the mail goes.
    ///   - importer: The account or device store the folder belongs to.
    ///   - onProgress: Called with the number of messages copied so far.
    /// - Returns: How many messages were copied, and what could not be read.
    public func importMessages(
        into folder: Folder,
        using importer: any MailImporting,
        onProgress: @escaping @Sendable (Int) async -> Void = { _ in }
    ) async throws -> MailImportStreamSummary {
        var count = 0
        var errors: [String] = []
        let copy: ([ImportedMessage]) async throws -> Void = { batch in
            try Task.checkCancellation()
            let summary = try await importer.importMessages(batch, into: folder)
            count += summary.importedCount
            errors += summary.errors
            await onProgress(count)
        }
        let unreadable: [String]
        switch format {
        case .mbox:
            unreadable = try await MBOXParser().parseBatches(contentsOf: url, onBatch: copy).parseErrors
        case .maildir:
            unreadable = try await MaildirReader().readBatches(contentsOf: url, onBatch: copy).parseErrors
        case .eml:
            let result = EMLReader().read(contentsOf: url)
            if !result.messages.isEmpty { try await copy(result.messages) }
            unreadable = result.parseErrors
        }
        return MailImportStreamSummary(messageCount: count, parseErrors: unreadable + errors, sourceURL: url)
    }
}
