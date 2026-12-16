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

/// Keeps Undo Send off on installs that existed before it defaulted to five seconds.
public enum ComposeUndoSendDefaultMigration {
    static let completionKey = "compose.undoSendDefaultMigration.v1"

    /// Runs once per install. An existing install that never chose a delay used
    /// to send at once, so it gets an explicit Off. A new install is left unset
    /// and gets the five-second default.
    ///
    /// - Parameters:
    ///   - defaults: Where the compose and onboarding settings live.
    ///   - hasExistingAccounts: Whether the persisted account store held a real
    ///     (non-demo) account at launch. Onboarding alone is not an install
    ///     marker: people who already had accounts when it shipped never see it.
    public static func run(defaults: UserDefaults = .standard, hasExistingAccounts: Bool) {
        guard !defaults.bool(forKey: completionKey) else { return }
        let isExistingInstall = hasExistingAccounts
            || PrivacyOnboardingSettings.load(from: defaults).hasCompletedOnboarding
        if defaults.object(forKey: ComposeSettings.Key.undoSendDelay) == nil, isExistingInstall {
            defaults.set(ComposeUndoSendDelay.off.rawValue, forKey: ComposeSettings.Key.undoSendDelay)
        }
        defaults.set(true, forKey: completionKey)
    }
}
