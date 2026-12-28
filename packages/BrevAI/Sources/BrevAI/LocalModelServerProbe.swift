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

/// Result of probing a user-run OpenAI-compatible loopback HTTP server (Ollama / LM Studio).
public struct ACPLocalServerDetection: Identifiable, Equatable, Sendable {
    public let id: String
    public let displayName: String
    public let baseURL: URL
    public let isReachable: Bool
    public let modelCount: Int
    public let modelIDs: [String]

    /// Creates a loopback local-server probe result.
    public init(
        id: String,
        displayName: String,
        baseURL: URL,
        isReachable: Bool,
        modelCount: Int,
        modelIDs: [String] = []
    ) {
        self.id = id
        self.displayName = displayName
        self.baseURL = baseURL
        self.isReachable = isReachable
        self.modelCount = modelCount
        self.modelIDs = modelIDs
    }
}

/// Strictly loopback-only (`127.0.0.1` / `localhost`) probe for already-running OpenAI-compatible
/// local servers (such as Ollama on `127.0.0.1:11434` or LM Studio on `127.0.0.1:1234`).
///
/// Invoked ONLY on explicit user button press — never runs in the background.
public enum ACPLocalServerProbe {
    public static let ollamaLocalURL = URL(string: "http://127.0.0.1:11434/v1")!
    public static let lmStudioLocalURL = URL(string: "http://127.0.0.1:1234/v1")!

    /// Verifies that `url` targets strictly a loopback host (`127.0.0.1`, `localhost`, or `::1`).
    public static func isStrictlyLoopback(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host == "127.0.0.1" || host == "localhost" || host == "::1"
    }

    /// Probes Ollama and LM Studio OpenAI-compatible servers on loopback only.
    public static func probeKnownLocalServers(
        urlSession: URLSession = AIProviderModelDiscovery.makeNoRedirectSession()
    ) async -> [ACPLocalServerDetection] {
        let targets: [(id: String, name: String, url: URL)] = [
            ("ollama", "Ollama (127.0.0.1:11434)", ollamaLocalURL),
            ("lm-studio", "LM Studio (127.0.0.1:1234)", lmStudioLocalURL),
        ]
        var results: [ACPLocalServerDetection] = []
        for target in targets {
            let result = await probe(
                id: target.id,
                displayName: target.name,
                baseURL: target.url,
                urlSession: urlSession
            )
            results.append(result)
        }
        return results
    }

    /// Probes a single loopback server's `/models` endpoint; fails closed on non-loopback hosts.
    public static func probe(
        id: String,
        displayName: String,
        baseURL: URL,
        urlSession: URLSession = AIProviderModelDiscovery.makeNoRedirectSession()
    ) async -> ACPLocalServerDetection {
        guard isStrictlyLoopback(baseURL) else {
            return ACPLocalServerDetection(
                id: id,
                displayName: displayName,
                baseURL: baseURL,
                isReachable: false,
                modelCount: 0
            )
        }
        let modelsURL = baseURL.appendingPathComponent("models")
        var request = URLRequest(url: modelsURL)
        request.httpMethod = "GET"
        request.timeoutInterval = 2.5
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await urlSession.data(for: request)
            guard let http = response as? HTTPURLResponse,
                  (200 ..< 300).contains(http.statusCode)
            else {
                return ACPLocalServerDetection(
                    id: id,
                    displayName: displayName,
                    baseURL: baseURL,
                    isReachable: false,
                    modelCount: 0
                )
            }
            let models = try AIProviderModelDiscovery.parseModels(data: data, kind: .customOpenAICompatible)
            guard !models.isEmpty else {
                return ACPLocalServerDetection(
                    id: id,
                    displayName: displayName,
                    baseURL: baseURL,
                    isReachable: false,
                    modelCount: 0,
                    modelIDs: []
                )
            }
            return ACPLocalServerDetection(
                id: id,
                displayName: displayName,
                baseURL: baseURL,
                isReachable: true,
                modelCount: models.count,
                modelIDs: models.map(\.id)
            )
        } catch {
            return ACPLocalServerDetection(
                id: id,
                displayName: displayName,
                baseURL: baseURL,
                isReachable: false,
                modelCount: 0
            )
        }
    }
}
