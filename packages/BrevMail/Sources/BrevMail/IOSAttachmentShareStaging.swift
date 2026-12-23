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

import CoreGraphics
import Foundation
import UniformTypeIdentifiers

/// Staged attachment file handed to an iOS system sheet, to share it or to choose where to save it.
struct PendingAttachmentShare: Identifiable, Equatable, Sendable {
    let id: UUID
    let fileURL: URL

    init(id: UUID = UUID(), fileURL: URL) {
        self.id = id
        self.fileURL = fileURL
    }
}

/// Pure file-staging, filename sanitization, and cleanup helpers for native iOS attachment sharing.
enum AttachmentShareStaging {
    /// Seconds after which an abandoned share staging folder is pruned.
    static let staleShareMaxAge: TimeInterval = 3600

    /// Default temporary folder holding per-share attachment staging directories.
    static var defaultShareStagingRoot: URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("BrevAttachmentShare", isDirectory: true)
    }

    /// Returns a path-safe filename preserving the original extension or inferring one from `mimeType`.
    static func sanitizedShareFilename(
        suggestedName: String,
        mimeType: String = ""
    ) -> String {
        var safeName = MessageAttachmentDownloadFilenamePolicy.safeFilename(
            suggestedName: suggestedName
        )
        while safeName.hasPrefix(".") {
            safeName.removeFirst()
        }
        safeName = safeName.trimmingCharacters(in: .whitespacesAndNewlines)
        if safeName.isEmpty || safeName == "." || safeName == ".." {
            safeName = "attachment"
        }

        let currentExtension = (safeName as NSString).pathExtension
        if !hasPlausibleExtension(currentExtension),
           let inferred = preferredExtension(forMIMEType: mimeType) {
            safeName = MessageAttachmentDownloadFilenamePolicy.safeFilename(
                suggestedName: "\(safeName).\(inferred)"
            )
        }
        return safeName
    }

    private static func hasPlausibleExtension(_ ext: String) -> Bool {
        !ext.isEmpty
            && ext.count <= 10
            && ext.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
            && ext.contains(where: \.isLetter)
    }

    /// Writes attachment bytes into `<stagingRoot>/<uuid>/<sanitized filename>` for system Share Sheet handoff.
    static func stageForShare(
        data: Data,
        filename: String,
        mimeType: String = "",
        stagingRoot: URL = defaultShareStagingRoot
    ) throws -> URL {
        let directory = stagingRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let safeFilename = sanitizedShareFilename(suggestedName: filename, mimeType: mimeType)
        let destination = directory.appendingPathComponent(safeFilename)
        try data.write(to: destination, options: .atomic)
        return destination
    }

    /// Removes the per-share temporary directory containing `url` when it resides inside `stagingRoot`.
    static func cleanupStagedFile(
        at url: URL,
        stagingRoot: URL = defaultShareStagingRoot
    ) {
        let standardizedRoot = stagingRoot.standardizedFileURL
        let standardizedURL = url.standardizedFileURL
        let rootPrefix = standardizedRoot.path.hasSuffix("/")
            ? standardizedRoot.path
            : standardizedRoot.path + "/"
        guard standardizedURL.path.hasPrefix(rootPrefix) else { return }

        let parent = standardizedURL.deletingLastPathComponent()
        let removalTarget = parent.path == standardizedRoot.path ? standardizedURL : parent
        try? FileManager.default.removeItem(at: removalTarget)
    }

    /// Best-effort cleanup for abandoned share staging folders older than `maxAge`.
    static func pruneStaleStaging(
        stagingRoot: URL = defaultShareStagingRoot,
        olderThan maxAge: TimeInterval = staleShareMaxAge,
        now: Date = Date()
    ) {
        let fileManager = FileManager.default
        guard let entries = try? fileManager.contentsOfDirectory(
            at: stagingRoot,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: []
        ) else {
            return
        }
        let cutoff = now.addingTimeInterval(-maxAge)
        for entry in entries {
            let modified = (try? entry.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate
            if let modified, modified < cutoff {
                try? fileManager.removeItem(at: entry)
            }
        }
    }

    private static func preferredExtension(forMIMEType mimeType: String) -> String? {
        let normalized = mimeType
            .split(separator: ";", maxSplits: 1)
            .first
            .map { String($0).trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            ?? ""
        guard !normalized.isEmpty,
              normalized != "application/octet-stream",
              let ext = UTType(mimeType: normalized)?.preferredFilenameExtension,
              !ext.isEmpty,
              ext.count <= 10,
              ext.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) })
        else {
            return nil
        }
        return ext.lowercased()
    }
}

/// Computes a non-degenerate popover anchor rect for `UIActivityViewController` on iPad and foldables.
enum IOSPopoverAnchorPolicy {
    /// Returns a centered 1×1 anchor rect inside `bounds`, or `(0, 0, 1, 1)` when bounds are empty/invalid.
    static func sourceRect(for bounds: CGRect) -> CGRect {
        guard !bounds.isNull,
              !bounds.isInfinite,
              bounds.width > 0,
              bounds.height > 0
        else {
            return CGRect(x: 0, y: 0, width: 1, height: 1)
        }
        return CGRect(x: bounds.midX, y: bounds.midY, width: 1, height: 1)
    }
}
