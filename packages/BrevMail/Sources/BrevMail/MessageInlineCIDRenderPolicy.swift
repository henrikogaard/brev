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

struct MessageInlineCIDImagePayload: Equatable, Sendable {
    let contentID: String
    let mimeType: String
    let data: Data
}

enum MessageInlineCIDRenderPolicy {
    private struct ParsedCIDMatch {
        let fullRange: Range<String.Index>
        let prefixRange: Range<String.Index>
        let cidRange: Range<String.Index>
        let suffixRange: Range<String.Index>?
    }

    private static let contentIDTrimCharacters = CharacterSet(charactersIn: "<>")
        .union(.whitespacesAndNewlines)

    private static let allowedMIMETypeCharacters = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-+./"
    )

    /// Precompiled regex matching HTML `src` attributes referencing `cid:` URIs:
    /// double-quoted (with optional whitespace inside quotes), single-quoted
    /// (with optional whitespace inside quotes), or unquoted (`src=cid:...`).
    private static let cidSourceRegex: NSRegularExpression = {
        let pattern = #"(?:((?<![A-Za-z0-9_-])src\s*=\s*")\s*cid:([^"]+?)(")|((?<![A-Za-z0-9_-])src\s*=\s*')\s*cid:([^']+?)(')|((?<![A-Za-z0-9_-])src\s*=\s*)cid:([^\s"'=<>`]+))"#
        do {
            return try NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
        } catch {
            preconditionFailure("Invalid CID source regular expression: \(error)")
        }
    }()

    /// Extracts the normalized `cid:` identifiers referenced by HTML `src` attributes.
    static func referencedContentIDs(in html: String?) -> Set<String> {
        guard let html,
              html.range(of: "cid:", options: [.caseInsensitive]) != nil
        else {
            return []
        }
        var ids: Set<String> = []
        let matches = cidSourceRegex.matches(
            in: html,
            range: NSRange(html.startIndex..., in: html)
        )
        for match in matches {
            guard let parsed = parseCIDMatch(match, in: html) else {
                continue
            }
            let normalized = normalizedContentID(String(html[parsed.cidRange]))
            if !normalized.isEmpty {
                ids.insert(normalized)
            }
        }
        return ids
    }

    /// Resolves a safe image MIME type for inline `cid:` rendering, falling back
    /// to safe raster extensions when the MIME type is empty or `application/octet-stream`.
    /// Never infers `image/svg+xml` from generic octet-stream payloads.
    static func resolvedImageMIMEType(for attachment: Attachment) -> String? {
        let baseMIMEType = baseMIMEType(from: attachment.mimeType)
        if baseMIMEType.hasPrefix("image/") {
            return sanitizedImageMIMEType(baseMIMEType)
        }
        guard baseMIMEType.isEmpty || baseMIMEType == "application/octet-stream" else {
            return nil
        }
        switch URL(fileURLWithPath: attachment.name).pathExtension.lowercased() {
        case "png":
            return "image/png"
        case "jpg", "jpeg":
            return "image/jpeg"
        case "gif":
            return "image/gif"
        case "webp":
            return "image/webp"
        default:
            return nil
        }
    }

    static func rewriteCIDImageSources(
        in html: String,
        payloads: [MessageInlineCIDImagePayload]
    ) -> String {
        guard html.range(of: "cid:", options: [.caseInsensitive]) != nil else {
            return html
        }
        var payloadsByContentID: [String: MessageInlineCIDImagePayload] = [:]
        for payload in payloads {
            guard baseMIMEType(from: payload.mimeType).hasPrefix("image/") else {
                continue
            }
            let contentID = normalizedContentID(payload.contentID)
            guard !contentID.isEmpty, payloadsByContentID[contentID] == nil else {
                continue
            }
            payloadsByContentID[contentID] = payload
        }
        guard !payloadsByContentID.isEmpty else { return html }

        let matches = cidSourceRegex.matches(
            in: html,
            range: NSRange(html.startIndex..., in: html)
        )
        var cursor = html.startIndex
        var rewritten = ""
        rewritten.reserveCapacity(html.count)
        for match in matches {
            guard let parsed = parseCIDMatch(match, in: html) else {
                continue
            }
            let cid = normalizedContentID(String(html[parsed.cidRange]))
            guard let payload = payloadsByContentID[cid] else { continue }
            rewritten.append(contentsOf: html[cursor ..< parsed.fullRange.lowerBound])
            rewritten.append(contentsOf: html[parsed.prefixRange])
            if let suffixRange = parsed.suffixRange {
                rewritten.append(dataURL(for: payload))
                rewritten.append(contentsOf: html[suffixRange])
            } else {
                rewritten.append("\"")
                rewritten.append(dataURL(for: payload))
                rewritten.append("\"")
            }
            cursor = parsed.fullRange.upperBound
        }
        guard cursor > html.startIndex else { return html }
        rewritten.append(contentsOf: html[cursor...])
        return rewritten
    }

    static func payloads(
        from attachments: [Attachment],
        referencedContentIDs: Set<String>,
        download: (Attachment) async throws -> Data
    ) async -> [MessageInlineCIDImagePayload] {
        guard !referencedContentIDs.isEmpty else { return [] }
        var payloads: [MessageInlineCIDImagePayload] = []
        var downloadedContentIDs: Set<String> = []
        for attachment in attachments {
            guard let rawContentID = attachment.contentID,
                  attachment.resource != nil,
                  let resolvedMIMEType = resolvedImageMIMEType(for: attachment)
            else {
                continue
            }
            let normalizedID = normalizedContentID(rawContentID)
            guard !normalizedID.isEmpty,
                  referencedContentIDs.contains(normalizedID),
                  !downloadedContentIDs.contains(normalizedID)
            else {
                continue
            }
            guard let data = try? await download(attachment) else {
                continue
            }
            downloadedContentIDs.insert(normalizedID)
            payloads.append(MessageInlineCIDImagePayload(
                contentID: rawContentID,
                mimeType: resolvedMIMEType,
                data: data
            ))
        }
        return payloads
    }

    static func payloads(
        from attachments: [Attachment],
        download: (Attachment) async throws -> Data
    ) async -> [MessageInlineCIDImagePayload] {
        var payloads: [MessageInlineCIDImagePayload] = []
        for attachment in attachments where attachment.isInline {
            guard let contentID = attachment.contentID,
                  !normalizedContentID(contentID).isEmpty,
                  let resolvedMIMEType = resolvedImageMIMEType(for: attachment),
                  attachment.resource != nil
            else {
                continue
            }
            guard let data = try? await download(attachment) else {
                continue
            }
            payloads.append(MessageInlineCIDImagePayload(
                contentID: contentID,
                mimeType: resolvedMIMEType,
                data: data
            ))
        }
        return payloads
    }

    static func rewriteCIDImageSources(
        in html: String?,
        attachments: [Attachment],
        download: (Attachment) async throws -> Data
    ) async -> String? {
        guard let html else { return nil }
        let referenced = referencedContentIDs(in: html)
        guard !referenced.isEmpty else { return html }
        let payloads = await payloads(
            from: attachments,
            referencedContentIDs: referenced,
            download: download
        )
        return rewriteCIDImageSources(in: html, payloads: payloads)
    }

    static func normalizedContentID(_ contentID: String) -> String {
        (contentID.removingPercentEncoding ?? contentID)
            .trimmingCharacters(in: contentIDTrimCharacters)
            .lowercased()
    }

    private static func parseCIDMatch(
        _ match: NSTextCheckingResult,
        in html: String
    ) -> ParsedCIDMatch? {
        if let fullRange = Range(match.range(at: 0), in: html),
           let prefixRange = Range(match.range(at: 1), in: html),
           let cidRange = Range(match.range(at: 2), in: html),
           let suffixRange = Range(match.range(at: 3), in: html) {
            return ParsedCIDMatch(
                fullRange: fullRange,
                prefixRange: prefixRange,
                cidRange: cidRange,
                suffixRange: suffixRange
            )
        }
        if let fullRange = Range(match.range(at: 0), in: html),
           let prefixRange = Range(match.range(at: 4), in: html),
           let cidRange = Range(match.range(at: 5), in: html),
           let suffixRange = Range(match.range(at: 6), in: html) {
            return ParsedCIDMatch(
                fullRange: fullRange,
                prefixRange: prefixRange,
                cidRange: cidRange,
                suffixRange: suffixRange
            )
        }
        if var fullRange = Range(match.range(at: 0), in: html),
           let prefixRange = Range(match.range(at: 7), in: html),
           var cidRange = Range(match.range(at: 8), in: html) {
            if html[cidRange].hasSuffix("/"),
               fullRange.upperBound < html.endIndex,
               html[fullRange.upperBound] == ">" {
                let trimmedEnd = html.index(before: cidRange.upperBound)
                guard trimmedEnd > cidRange.lowerBound else { return nil }
                cidRange = cidRange.lowerBound ..< trimmedEnd
                fullRange = fullRange.lowerBound ..< trimmedEnd
            }
            return ParsedCIDMatch(
                fullRange: fullRange,
                prefixRange: prefixRange,
                cidRange: cidRange,
                suffixRange: nil
            )
        }
        return nil
    }

    private static func dataURL(for payload: MessageInlineCIDImagePayload) -> String {
        let mimeType = sanitizedImageMIMEType(payload.mimeType)
        return "data:\(mimeType);base64,\(payload.data.base64EncodedString())"
    }

    private static func baseMIMEType(from mimeType: String) -> String {
        mimeType
            .split(separator: ";", maxSplits: 1).first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? ""
    }

    private static func sanitizedImageMIMEType(_ mimeType: String) -> String {
        let trimmed = baseMIMEType(from: mimeType)
        guard trimmed.hasPrefix("image/"),
              !trimmed.isEmpty,
              trimmed.unicodeScalars.allSatisfy({ allowedMIMETypeCharacters.contains($0) }) else {
            return "image/png"
        }
        return trimmed
    }
}
