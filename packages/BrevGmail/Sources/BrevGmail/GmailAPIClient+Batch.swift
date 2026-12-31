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

extension GmailAPIClient {
    /// Fetches many messages through Gmail's HTTP batch endpoint, 25 per request
    /// and one at a time, so that one fetch doesn't use up what Gmail lets a user
    /// have open at once. The transport counts their quota. A 404 part becomes a `.httpFailure(404)` result exactly
    /// like a single request; rate-limited parts retry serially after a short
    /// backoff (or pause immediately on long `Retry-After` / daily quota), and
    /// any other failed, missing, or undecodable part is refetched through
    /// `getMessage`, which owns retry deadlines and re-authentication.
    public func getMessages(
        ids: [String],
        format: GmailMessageFormat,
        metadataHeaders: [String],
        maxConcurrentRequests: Int
    ) async throws -> [String: Result<GmailMessage, GmailAPIError>] {
        var seen = Set<String>()
        let unique = ids.filter { seen.insert($0).inserted }
        guard !unique.isEmpty else { return [:] }
        let size = GmailBatchMultipart.maxPartsPerRequest
        let chunks = stride(from: 0, to: unique.count, by: size).map { Array(unique[$0 ..< min($0 + size, unique.count)]) }
        var merged: [String: Result<GmailMessage, GmailAPIError>] = [:]
        for (index, chunk) in chunks.enumerated() {
            try Task.checkCancellation()
            if let pauseError = transport.activePauseError() {
                for remainingChunk in chunks[index...] {
                    for id in remainingChunk {
                        merged[id] = .failure(pauseError)
                    }
                }
                break
            }
            let startedAt = transport.currentDate()
            let partial = try await fetchBatch(
                chunk,
                format: format,
                metadataHeaders: metadataHeaders,
                maxConcurrent: maxConcurrentRequests
            )
            merged.merge(partial) { current, _ in current }
            if index + 1 < chunks.count, chunk.count > 1, transport.activePauseError() == nil {
                let elapsed = transport.currentDate().timeIntervalSince(startedAt)
                let remaining = transport.batchMinInterval - elapsed
                if remaining > 0 {
                    try await transport.sleepForBackoff(remaining)
                }
            }
        }
        return merged
    }

    private func fetchBatch(
        _ ids: [String],
        format: GmailMessageFormat,
        metadataHeaders: [String],
        maxConcurrent: Int
    ) async throws -> [String: Result<GmailMessage, GmailAPIError>] {
        let single: @Sendable (String) async throws -> GmailMessage = { id in
            try await getMessage(id: id, format: format, metadataHeaders: metadataHeaders)
        }
        try Task.checkCancellation()
        if let pauseError = transport.activePauseError() {
            return Dictionary(uniqueKeysWithValues: ids.map { ($0, .failure(pauseError)) })
        }
        guard ids.count > 1,
              let parts = await sendBatch(ids, format: format, metadataHeaders: metadataHeaders)
        else {
            try Task.checkCancellation()
            if let pauseError = transport.activePauseError() {
                return Dictionary(uniqueKeysWithValues: ids.map { ($0, .failure(pauseError)) })
            }
            return try await gmailFetchIndividually(ids: ids, maxConcurrent: maxConcurrent, fetch: single)
        }
        var results: [String: Result<GmailMessage, GmailAPIError>] = [:]
        var rateLimitedPending: [(id: String, part: GmailBatchResponsePart)] = []
        var otherPending: [String] = []
        for (index, id) in ids.enumerated() {
            guard let part = parts[GmailBatchMultipart.contentID(at: index)] else {
                otherPending.append(id)
                continue
            }
            if part.statusCode == 200, let message = try? JSONDecoder().decode(GmailMessage.self, from: part.body) {
                results[id] = .success(message)
            } else if part.statusCode == 404 {
                results[id] = .failure(.httpFailure(statusCode: 404))
            } else if GmailBatchMultipart.isRateLimited(part) {
                rateLimitedPending.append((id: id, part: part))
            } else {
                otherPending.append(id)
            }
        }
        if !rateLimitedPending.isEmpty {
            if let immediatePause = Self.immediatePauseForRateLimitedParts(
                rateLimitedPending.map(\.part),
                maxInRequestWait: min(2, transport.batchRetryMaxDelay)
            ) {
                transport.recordRateLimitPause(delay: immediatePause.delay, error: immediatePause.error)
                for item in rateLimitedPending {
                    results[item.id] = .failure(immediatePause.error)
                }
            } else {
                let inlineDelay = rateLimitedPending.compactMap(\.part.retryAfter).max() ?? 0
                let backoff = max(inlineDelay, min(transport.batchRetryBaseDelay, 0.5))
                if backoff > 0 {
                    try await transport.sleepForBackoff(backoff)
                }
                for item in rateLimitedPending {
                    try Task.checkCancellation()
                    if let pauseError = transport.activePauseError() {
                        results[item.id] = .failure(pauseError)
                        continue
                    }
                    do {
                        results[item.id] = try await .success(single(item.id))
                    } catch let error as GmailAPIError {
                        results[item.id] = .failure(error)
                    }
                }
            }
        }
        if !otherPending.isEmpty {
            if let pauseError = transport.activePauseError() {
                for id in otherPending {
                    results[id] = .failure(pauseError)
                }
            } else {
                let fallbackConcurrency = rateLimitedPending.isEmpty ? maxConcurrent : 1
                try await results.merge(
                    gmailFetchIndividually(ids: otherPending, maxConcurrent: fallbackConcurrency, fetch: single)
                ) { current, _ in current }
            }
        }
        return results
    }

    private static func immediatePauseForRateLimitedParts(
        _ parts: [GmailBatchResponsePart],
        maxInRequestWait: TimeInterval
    ) -> (delay: TimeInterval, error: GmailAPIError)? {
        for part in parts where part.statusCode == 403 {
            if GmailBatchMultipart.quotaReason(in: part.body) == .dailyLimitExceeded {
                let delay = part.retryAfter.flatMap { $0 > 0 ? $0 : nil } ?? 3600
                return (delay, .quotaExceeded(reason: .dailyLimitExceeded, retryAfter: part.retryAfter))
            }
        }
        guard let longestPart = parts.max(by: { ($0.retryAfter ?? 0) < ($1.retryAfter ?? 0) }),
              let retryAfter = longestPart.retryAfter,
              retryAfter > maxInRequestWait
        else {
            return nil
        }
        let error: GmailAPIError
        if longestPart.statusCode == 403, let reason = GmailBatchMultipart.quotaReason(in: longestPart.body) {
            error = .quotaExceeded(reason: reason, retryAfter: retryAfter)
        } else {
            error = .retryable(statusCode: longestPart.statusCode, retryAfter: retryAfter)
        }
        return (retryAfter, error)
    }

    /// Returns parsed batch parts, or `nil` when the batch request failed or could not be parsed.
    private func sendBatch(
        _ ids: [String],
        format: GmailMessageFormat,
        metadataHeaders: [String]
    ) async -> [String: GmailBatchResponsePart]? {
        do {
            let targets = try ids.map { id -> String in
                guard !id.isEmpty, id != ".", id != ".." else { throw GmailAPIError.invalidRequest }
                var queryItems = [URLQueryItem(name: "format", value: format.rawValue)]
                queryItems += metadataHeaders.map { URLQueryItem(name: "metadataHeaders", value: $0) }
                return try transport.batchRequestTarget(for: GmailAPIRequest(
                    method: .get,
                    path: "/users/\(GmailAPIPathComponentEncoder.encode(userID))/messages/\(GmailAPIPathComponentEncoder.encode(id))",
                    queryItems: queryItems
                ))
            }
            let boundary = GmailBatchMultipart.makeBoundary()
            let response = try await transport.sendBatch(
                body: GmailBatchMultipart.makeBody(boundary: boundary, requestTargets: targets),
                boundary: boundary,
                quotaUnits: ids.count * GmailQuotaCost.message(format: format)
            )
            return GmailBatchMultipart.parseResponse(
                response.data,
                boundary: response.boundary,
                now: transport.currentDate()
            )
        } catch {
            return nil
        }
    }
}
