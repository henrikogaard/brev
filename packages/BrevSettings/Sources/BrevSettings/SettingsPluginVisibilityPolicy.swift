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

import BrevPlugins
import Foundation

enum SettingsPluginVisibilityPolicy {
    static let defaultIsDebugBuild: Bool = {
        #if DEBUG
        true
        #else
        false
        #endif
    }()

    /// Filters settings panel contributions so the built-in Example Plugin stays
    /// hidden from default/production Settings unless running a debug build with
    /// an explicit opt-in (`BREV_SHOW_EXAMPLE_PLUGIN=1` or Developer → Show
    /// Example Plugin).
    static func visibleSettingsContributions(
        _ contributions: [RegisteredContribution],
        isDebugBuild: Bool = defaultIsDebugBuild,
        defaults: UserDefaults = .standard,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [RegisteredContribution] {
        let allowsExamplePlugin = DeveloperSettings.isExamplePluginEnabled(
            environment: environment,
            defaults: defaults,
            isDeveloperBuild: isDebugBuild
        )
        return contributions.filter { contribution in
            contribution.pluginID != DeveloperSettings.examplePluginIdentifier || allowsExamplePlugin
        }
    }
}
