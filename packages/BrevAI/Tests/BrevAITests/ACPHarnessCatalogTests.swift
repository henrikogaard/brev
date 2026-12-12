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

@testable import BrevAI
import Foundation
import Testing

@Suite("Local ACP CLI harness catalog, Mistral Vibe auth sanitization, and loopback probe (Slice 6)")
struct ACPHarnessCatalogTests {
    @Test("Mistral Vibe spawn spec strips MISTRAL_API_KEY when subscription preference is enabled and preserves it when disabled")
    func mistralVibeSubscriptionEnvSanitization() throws {
        var preferSub = LocalACPAgentSettings.defaults
        preferSub.mistralVibePreferSubscriptionAuth = true

        let subSpec = try #require(ACPHarnessCatalog.spawnSpec(
            sessionID: "s1",
            harnessID: ACPHarnessCatalog.mistralVibeID,
            settings: preferSub
        ))
        #expect(subSpec.command == "vibe-acp")
        #expect(subSpec.droppedEnvironmentKeys.contains("MISTRAL_API_KEY"))

        var allowKey = preferSub
        allowKey.mistralVibePreferSubscriptionAuth = false
        let keySpec = try #require(ACPHarnessCatalog.spawnSpec(
            sessionID: "s2",
            harnessID: ACPHarnessCatalog.mistralVibeID,
            settings: allowKey
        ))
        #expect(!keySpec.droppedEnvironmentKeys.contains("MISTRAL_API_KEY"))
    }

    @Test("custom ACP command splits quoted arguments cleanly and settings round-trip locally off by default")
    func customCommandAndSettingsRoundTrip() throws {
        let suite = "LocalACPSettings-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let initial = LocalACPAgentSettings.load(from: defaults)
        #expect(!initial.isBridgeListenerEnabled)
        #expect(initial.activeHarnessID == nil)
        #expect(initial.mistralVibePreferSubscriptionAuth)

        var updated = initial
        updated.isBridgeListenerEnabled = true
        updated.activeHarnessID = ACPHarnessCatalog.customID
        updated.customCommand = "/usr/local/bin/my-acp"
        updated.customArguments = "--mode \"mail only\" --quiet"
        updated.save(to: defaults)

        let reloaded = LocalACPAgentSettings.load(from: defaults)
        #expect(reloaded == updated)

        let spec = try #require(ACPHarnessCatalog.spawnSpec(
            sessionID: "s3",
            harnessID: ACPHarnessCatalog.customID,
            settings: reloaded
        ))
        #expect(spec.command == "/usr/local/bin/my-acp")
        #expect(spec.arguments == ["--mode", "mail only", "--quiet"])
    }

    @Test("ACPLocalServerProbe rejects non-loopback hosts fail-closed without hitting the network")
    func localServerProbeRejectsNonLoopback() async {
        #expect(ACPLocalServerProbe.isStrictlyLoopback(URL(string: "http://127.0.0.1:4096/v1")!))
        #expect(ACPLocalServerProbe.isStrictlyLoopback(URL(string: "http://localhost:8787/v1")!))
        #expect(!ACPLocalServerProbe.isStrictlyLoopback(URL(string: "https://evil.example.com/v1")!))

        let detection = await ACPLocalServerProbe.probe(
            id: "remote",
            displayName: "Remote",
            baseURL: URL(string: "https://evil.example.com/v1")!
        )
        #expect(!detection.isReachable)
        #expect(detection.modelCount == 0)
    }

    @Test("ACPLocalServerProbe rejects 200 HTML/empty JSON and exposes discovered modelIDs on valid /v1/models payloads")
    func localServerProbeRequiresValidNonEmptyModelsPayload() async {
        final class StubProbeProtocol: URLProtocol, @unchecked Sendable {
            nonisolated(unsafe) static var responseBody = Data()
            override static func canInit(with _: URLRequest) -> Bool { true }
            override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }
            override func startLoading() {
                let response = HTTPURLResponse(
                    url: request.url!,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: nil
                )!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: Self.responseBody)
                client?.urlProtocolDidFinishLoading(self)
            }

            override func stopLoading() {}
        }

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProbeProtocol.self]
        let session = URLSession(configuration: config)

        // 1. Unrelated local web app returning 200 HTML must NOT be flagged reachable.
        StubProbeProtocol.responseBody = Data("<html><body>Dashboard</body></html>".utf8)
        let htmlProbe = await ACPLocalServerProbe.probe(
            id: "html",
            displayName: "Unrelated Local Server",
            baseURL: URL(string: "http://127.0.0.1:4096/v1")!,
            urlSession: session
        )
        #expect(!htmlProbe.isReachable)
        #expect(htmlProbe.modelIDs.isEmpty)

        // 2. Empty OpenAI-compatible JSON model list must NOT be flagged reachable.
        StubProbeProtocol.responseBody = Data(#"{"data":[]}"#.utf8)
        let emptyProbe = await ACPLocalServerProbe.probe(
            id: "empty",
            displayName: "Empty Server",
            baseURL: URL(string: "http://127.0.0.1:4096/v1")!,
            urlSession: session
        )
        #expect(!emptyProbe.isReachable)
        #expect(emptyProbe.modelIDs.isEmpty)

        // 3. Whitespace-only model IDs must be rejected instead of passing validation.
        StubProbeProtocol.responseBody = Data(#"{"data":[{"id":"   "},{"id":"\t\n"}]}"#.utf8)
        let blankProbe = await ACPLocalServerProbe.probe(
            id: "blank",
            displayName: "Blank Model IDs",
            baseURL: URL(string: "http://127.0.0.1:4096/v1")!,
            urlSession: session
        )
        #expect(!blankProbe.isReachable)
        #expect(blankProbe.modelIDs.isEmpty)

        // 4. Valid /v1/models payload marks reachable, trims IDs, and exposes exact model IDs.
        StubProbeProtocol.responseBody = Data(#"{"data":[{"id":"  claude-sonnet-4-5  "},{"id":"gpt-5"}]}"#.utf8)
        let validProbe = await ACPLocalServerProbe.probe(
            id: "opencode-serve",
            displayName: "OpenCode Server",
            baseURL: URL(string: "http://127.0.0.1:4096/v1")!,
            urlSession: session
        )
        #expect(validProbe.isReachable)
        #expect(validProbe.modelCount == 2)
        #expect(validProbe.modelIDs == ["claude-sonnet-4-5", "gpt-5"])
    }

    @Test(
        "LocalACPAgentSettings persists per-account participation, decodes legacy payloads, and clears when last account opts out"
    )
    func perAccountACPParticipationAndLegacyDecoding() throws {
        // Legacy payload without participatingAccountIDs decodes as nil (all accounts participate).
        let legacyJSON = Data(
            #"{"isBridgeListenerEnabled":true,"activeHarnessID":"opencode","customCommand":"","customArguments":"","mistralVibePreferSubscriptionAuth":true}"#
                .utf8
        )
        var settings = try JSONDecoder().decode(LocalACPAgentSettings.self, from: legacyJSON)
        #expect(settings.participatingAccountIDs == nil)
        #expect(settings.includes(accountID: "acct-a"))
        #expect(settings.includes(accountID: "acct-b"))

        // Opting acct-a out retains acct-b and excludes acct-a.
        let stillHasParticipants = settings.exclude(accountID: "acct-a", knownAccountIDs: ["acct-a", "acct-b"])
        #expect(stillHasParticipants)
        #expect(!settings.includes(accountID: "acct-a"))
        #expect(settings.includes(accountID: "acct-b"))
        #expect(settings.participatingAccountIDs == ["acct-b"])

        // Round-trip through UserDefaults preserves the exact participating account set.
        let suite = "LocalACPParticipation-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        settings.save(to: defaults)
        var reloaded = LocalACPAgentSettings.load(from: defaults)
        #expect(reloaded.participatingAccountIDs == ["acct-b"])
        #expect(!reloaded.includes(accountID: "acct-a"))
        #expect(reloaded.includes(accountID: "acct-b"))

        // Opting out the final sibling clears activeHarnessID and participatingAccountIDs.
        let anyLeft = reloaded.exclude(accountID: "acct-b", knownAccountIDs: ["acct-a", "acct-b"])
        #expect(!anyLeft)
        #expect(reloaded.activeHarnessID == nil)
        #expect(reloaded.participatingAccountIDs == nil)
        #expect(!reloaded.includes(accountID: "acct-b"))

        // Session token argument is appended strictly when provided.
        let unscoped = ACPMCPServerSpec.brevMCP(helperPath: "/h/brev-mcp", socketPath: "/s/mcp.sock")
        #expect(unscoped.args == ["--socket", "/s/mcp.sock"])
        let scoped = ACPMCPServerSpec.brevMCP(
            helperPath: "/h/brev-mcp",
            socketPath: "/s/mcp.sock",
            sessionToken: "tok-acct-b"
        )
        #expect(scoped.args == ["--socket", "/s/mcp.sock", "--session-token", "tok-acct-b"])
    }
}
