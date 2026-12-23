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

/// A single decoded part of a Gmail HTTP batch response.
struct GmailBatchResponsePart: Equatable {
    /// HTTP status code of the embedded response.
    let statusCode: Int
    /// Optional `Retry-After` delay from the embedded response headers.
    let retryAfter: TimeInterval?
    /// Embedded response body, with surrounding whitespace removed.
    let body: Data

    init(statusCode: Int, retryAfter: TimeInterval? = nil, body: Data) {
        self.statusCode = statusCode
        self.retryAfter = retryAfter
        self.body = body
    }
}

/// Builds and parses `multipart/mixed` bodies for Gmail's HTTP batch endpoint.
///
/// Parsing is deliberately strict: it never follows URLs found in a part,
/// matches parts by `Content-ID` only, and treats anything it cannot parse as
/// "no result" so callers fall back to single requests.
enum GmailBatchMultipart {
    /// Parts sent per batch request. Gmail accepts up to 50; 25 keeps requests
    /// and responses small (125 quota units per metadata batch).
    static let maxPartsPerRequest = 25
    /// Upper bound on concurrent batch requests for one fetch. Keeping batches
    /// sequential prevents two 25-part requests from saturating Gmail's
    /// 250 quota-units/second per-user ceiling in a single burst.
    static let maxConcurrentBatches = 1

    /// Creates a boundary that cannot collide with Gmail JSON bodies.
    static func makeBoundary() -> String { "brev-batch-" + UUID().uuidString }

    /// Content-ID used for the request part at `index`.
    static func contentID(at index: Int) -> String { "item-\(index)" }

    /// Builds a multipart body of GET requests; each entry is an origin-form request target.
    static func makeBody(boundary: String, requestTargets: [String]) -> Data {
        var text = ""
        for (index, target) in requestTargets.enumerated() {
            text += "--\(boundary)\r\n"
            text += "Content-Type: application/http\r\n"
            text += "Content-ID: <\(contentID(at: index))>\r\n"
            text += "\r\n"
            text += "GET \(target)\r\n"
            text += "\r\n"
        }
        text += "--\(boundary)--\r\n"
        return Data(text.utf8)
    }

    /// Extracts the boundary parameter from a `Content-Type` header, or `nil` when it is absent or implausible.
    static func boundary(fromContentType contentType: String?) -> String? {
        guard let contentType else { return nil }
        let pieces = contentType.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let type = pieces.first, type.lowercased().hasPrefix("multipart/") else { return nil }
        for piece in pieces.dropFirst() {
            guard let equals = piece.firstIndex(of: "=") else { continue }
            guard piece[..<equals].trimmingCharacters(in: .whitespaces).lowercased() == "boundary" else { continue }
            var value = piece[piece.index(after: equals)...].trimmingCharacters(in: .whitespaces)
            if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") { value = String(value.dropFirst().dropLast()) }
            return (1 ... 200).contains(value.count) ? value : nil
        }
        return nil
    }

    /// Parses a batch response into parts keyed by request Content-ID (for example `item-3`).
    /// Returns `nil` when the body is not parseable multipart.
    static func parseResponse(_ data: Data, boundary: String, now: Date = Date()) -> [String: GmailBatchResponsePart]? {
        guard !boundary.isEmpty, let raw = String(data: data, encoding: .utf8) else { return nil }
        let text = raw.replacingOccurrences(of: "\r\n", with: "\n")
        let segments = text.components(separatedBy: "--" + boundary)
        guard segments.count > 1 else { return nil }
        var parts: [String: GmailBatchResponsePart] = [:]
        for segment in segments.dropFirst() {
            if segment.hasPrefix("--") { break }
            // Drop the remainder of the delimiter line.
            guard let lineEnd = segment.firstIndex(of: "\n") else { continue }
            let content = String(segment[segment.index(after: lineEnd)...])
            let (partHeaders, embedded) = split(content)
            guard let id = contentID(in: partHeaders) else { continue }
            let (statusHead, body) = split(embedded)
            guard let status = statusCode(in: statusHead) else { continue }
            parts[id] = GmailBatchResponsePart(
                statusCode: status,
                retryAfter: retryAfter(in: statusHead, now: now),
                body: Data(body.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
            )
        }
        return parts
    }

    /// Returns an allowlisted Gmail quota reason parsed from an embedded part error body.
    static func quotaReason(in body: Data) -> GmailAPIQuotaReason? {
        guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let error = object["error"] as? [String: Any],
              let errors = error["errors"] as? [[String: Any]],
              let reason = errors.compactMap({ $0["reason"] as? String }).first
        else { return nil }
        return GmailAPIQuotaReason(rawValue: reason)
    }

    /// Whether an embedded batch part indicates Gmail rate-limit or quota throttling.
    static func isRateLimited(_ part: GmailBatchResponsePart) -> Bool {
        if part.statusCode == 429 { return true }
        return part.statusCode == 403 && quotaReason(in: part.body) != nil
    }

    private static func split(_ text: String) -> (head: String, rest: String) {
        guard let range = text.range(of: "\n\n") else { return (text, "") }
        return (String(text[..<range.lowerBound]), String(text[range.upperBound...]))
    }

    /// Maps `<response-item-3>` to `item-3`.
    private static func contentID(in headers: String) -> String? {
        for line in headers.split(separator: "\n") {
            guard let colon = line.firstIndex(of: ":"),
                  line[..<colon].trimmingCharacters(in: .whitespaces).lowercased() == "content-id" else { continue }
            var value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if value.hasPrefix("<"), value.hasSuffix(">") { value = String(value.dropFirst().dropLast()) }
            if value.hasPrefix("response-") { value = String(value.dropFirst("response-".count)) }
            return value.isEmpty ? nil : value
        }
        return nil
    }

    private static func retryAfter(in head: String, now: Date) -> TimeInterval? {
        for line in head.split(separator: "\n").dropFirst() {
            guard let colon = line.firstIndex(of: ":"),
                  line[..<colon].trimmingCharacters(in: .whitespaces).lowercased() == "retry-after" else { continue }
            let value = String(line[line.index(after: colon)...])
            return GmailAPITransport.parseRetryAfter(value, now: now)
        }
        return nil
    }

    private static func statusCode(in head: String) -> Int? {
        let line = head.split(separator: "\n", omittingEmptySubsequences: true).first.map(String.init) ?? ""
        let words = line.split(separator: " ")
        guard words.count >= 2, words[0].hasPrefix("HTTP/") else { return nil }
        return Int(words[1])
    }
}

/// Runs `fetch` for every ID with at most `maxConcurrent` calls in flight.
/// Gmail API errors become per-ID failures; any other error (including
/// cancellation) aborts the whole fetch.
func gmailFetchIndividually(
    ids: [String],
    maxConcurrent: Int,
    fetch: @escaping @Sendable (String) async throws -> GmailMessage
) async throws -> [String: Result<GmailMessage, GmailAPIError>] {
    guard !ids.isEmpty else { return [:] }
    return try await withThrowingTaskGroup(of: (String, Result<GmailMessage, GmailAPIError>).self) { group in
        var next = 0
        var results: [String: Result<GmailMessage, GmailAPIError>] = [:]
        func enqueue(_ id: String) {
            group.addTask {
                try Task.checkCancellation()
                do {
                    return try await (id, .success(fetch(id)))
                } catch let error as GmailAPIError {
                    return (id, .failure(error))
                }
            }
        }
        while next < min(max(1, maxConcurrent), ids.count) {
            enqueue(ids[next]); next += 1
        }
        while let (id, result) = try await group.next() {
            results[id] = result
            if next < ids.count { enqueue(ids[next]); next += 1 }
        }
        return results
    }
}
