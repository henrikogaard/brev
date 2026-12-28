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

import BrevAI
import SwiftUI

/// One result per presented view. Avoid reading the system model in a view
/// initializer, which SwiftUI can run on every unrelated session update.
struct SettingsModelAvailability: DynamicProperty {
    @Environment(\.scenePhase) private var scenePhase
    @State private var resolved: AppleIntelligenceAvailability?
    private let fixed: AppleIntelligenceAvailability?

    init(_ fixed: AppleIntelligenceAvailability?) {
        self.fixed = fixed
    }

    var phase: ScenePhase { scenePhase }

    var value: AppleIntelligenceAvailability {
        fixed ?? resolved ?? .unavailable(reason: String(localized: "Checking…", bundle: .module))
    }

    @MainActor
    func refresh() async {
        guard fixed == nil, phase == .active else { return }
        let result = await Self.read()
        guard !Task.isCancelled else { return }
        resolved = result
    }

    static func read(
        using probe: @escaping @Sendable () -> AppleIntelligenceAvailability = { .current() }
    ) async -> AppleIntelligenceAvailability {
        await Task.detached(priority: .userInitiated) { probe() }.value
    }
}
