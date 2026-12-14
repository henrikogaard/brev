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
    /// and at most two requests at a time (further bounded by
    /// `maxConcurrentRequests`). A 404 part becomes a `.httpFailure(404)`
    /// result exactly like a single request; any other failed, missing or
    /// undecodable part, or a failed batch request, is refetched through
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
        let width = min(GmailBatchMultipart.maxConcurrentBatches, max(1, maxConcurrentRequests))
        return try await withThrowingTaskGroup(of: [String: Result<GmailMessage, GmailAPIError>].self) { group in
            var next = 0
            var merged: [String: Result<GmailMessage, GmailAPIError>] = [:]
            func enqueue() {
                let chunk = chunks[next]
                next += 1
                group.addTask {
                    try await fetchBatch(
                        chunk,
                        format: format,
                        metadataHeaders: metadataHeaders,
                        maxConcurrent: maxConcurrentRequests
                    )
                }
            }
            while next < min(width, chunks.count) {
                enqueue()
            }
            while let partial = try await group.next() {
                merged.merge(partial) { current, _ in current }
                if next < chunks.count { enqueue() }
            }
            return merged
        }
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
        guard ids.count > 1, transport.retryAvailableAt == nil,
              let parts = await sendBatch(ids, format: format, metadataHeaders: metadataHeaders)
        else {
            try Task.checkCancellation()
            return try await gmailFetchIndividually(ids: ids, maxConcurrent: maxConcurrent, fetch: single)
        }
        var results: [String: Result<GmailMessage, GmailAPIError>] = [:]
        var pending: [String] = []
        for (index, id) in ids.enumerated() {
            guard let part = parts[GmailBatchMultipart.contentID(at: index)] else { pending.append(id); continue }
            if part.statusCode == 200, let message = try? JSONDecoder().decode(GmailMessage.self, from: part.body) {
                results[id] = .success(message)
            } else if part.statusCode == 404 {
                results[id] = .failure(.httpFailure(statusCode: 404))
            } else {
                pending.append(id)
            }
        }
        try await results
            .merge(gmailFetchIndividually(ids: pending, maxConcurrent: maxConcurrent, fetch: single)) { current, _ in current }
        return results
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
                boundary: boundary
            )
            return GmailBatchMultipart.parseResponse(response.data, boundary: response.boundary)
        } catch {
            return nil
        }
    }
}
