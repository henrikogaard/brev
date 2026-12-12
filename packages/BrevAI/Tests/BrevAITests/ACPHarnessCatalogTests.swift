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
}
