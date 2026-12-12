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
import ImageIO

/// Keep the original attachment separate from the editor's smaller bitmap.
struct ComposeImageImport: Sendable {
    enum Failure: LocalizedError {
        case unreadable, unsupported, tooLarge

        var errorDescription: String? {
            switch self {
            case .unreadable: String(localized: "Couldn’t read this image. Check the file and try again.", bundle: .module)
            case .unsupported: ComposeInlineImagePolicy.unsupportedFormatMessage
            case .tooLarge: ComposeInlineImagePolicy.sizeLimitExceededMessage
            }
        }
    }

    let data: Data
    let mimeType: String
    let preview: CGImage

    static func read(_ url: URL) async throws -> Self {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let limit = ComposeInlineImagePolicy.maxBytes
        let data: Data
        do {
            let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard info.isRegularFile == true else { throw Failure.unreadable }
            if let bytes = info.fileSize, bytes > limit { throw Failure.tooLarge }
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            // The file can change between stat and read. Bound the actual read too.
            var bytes = Data()
            while bytes.count <= limit {
                try Task.checkCancellation()
                guard let part = try handle.read(upToCount: limit + 1 - bytes.count), !part.isEmpty else { break }
                bytes.append(part)
            }
            data = bytes
        } catch let error as Failure {
            throw error
        } catch {
            try Task.checkCancellation()
            throw Failure.unreadable
        }
        return try await prepare(data)
    }

    static func prepare(_ data: Data, convertPhoto: Bool = false) async throws -> Self {
        try Task.checkCancellation()
        let mime = ComposeInlineImageData.mimeType(for: data)
        let oversize = data.count > ComposeInlineImagePolicy.maxBytes
        if oversize, !convertPhoto { throw Failure.tooLarge }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { throw Failure.unsupported }
        func thumbnail(limit: Int) throws -> CGImage {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: limit
            ]
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                throw Failure.unsupported
            }
            return image
        }
        if let mime, !oversize {
            return try Self(data: data, mimeType: mime, preview: thumbnail(limit: 1600))
        }
        // Preserve the Photos picker's JPEG fallback for HEIC and large photos.
        guard convertPhoto else { throw Failure.unsupported }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil) else {
            throw Failure.unsupported
        }
        let options = [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary
        try CGImageDestinationAddImage(destination, thumbnail(limit: 4096), options)
        guard CGImageDestinationFinalize(destination) else { throw Failure.unsupported }
        return try await prepare(output as Data)
    }
}
