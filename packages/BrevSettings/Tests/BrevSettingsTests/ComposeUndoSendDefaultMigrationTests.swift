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

@testable import BrevSettings
import Foundation
import Testing

@Suite("Undo Send default migration")
struct ComposeUndoSendDefaultMigrationTests {
    @Test("an install that finished onboarding before the new default keeps Undo Send off")
    func existingInstallKeepsUndoSendOff() throws {
        let defaults = try Self.makeDefaults()
        PrivacyOnboardingSettings(hasCompletedOnboarding: true).save(to: defaults)

        ComposeUndoSendDefaultMigration.run(defaults: defaults, hasExistingAccounts: false)

        #expect(ComposeSettings.load(from: defaults).undoSendDelay == .off)
    }

    // People who already had accounts when onboarding shipped never see it, so
    // a stored account is the install marker that covers them.
    @Test("an install with accounts that never saw onboarding keeps Undo Send off")
    func existingAccountsKeepUndoSendOff() throws {
        let defaults = try Self.makeDefaults()

        ComposeUndoSendDefaultMigration.run(defaults: defaults, hasExistingAccounts: true)

        #expect(ComposeSettings.load(from: defaults).undoSendDelay == .off)
    }

    @Test("a new install gets the five-second default")
    func newInstallGetsFiveSeconds() throws {
        let defaults = try Self.makeDefaults()

        ComposeUndoSendDefaultMigration.run(defaults: defaults, hasExistingAccounts: false)

        #expect(defaults.object(forKey: ComposeSettings.Key.undoSendDelay) == nil)
        #expect(ComposeSettings.load(from: defaults).undoSendDelay == .fiveSeconds)
    }

    @Test("an explicit choice is never overwritten")
    func explicitChoiceIsKept() throws {
        let defaults = try Self.makeDefaults()
        PrivacyOnboardingSettings(hasCompletedOnboarding: true).save(to: defaults)
        defaults.set(ComposeUndoSendDelay.tenSeconds.rawValue, forKey: ComposeSettings.Key.undoSendDelay)

        ComposeUndoSendDefaultMigration.run(defaults: defaults, hasExistingAccounts: true)

        #expect(ComposeSettings.load(from: defaults).undoSendDelay == .tenSeconds)
    }

    @Test("the migration runs once, so adding an account or finishing onboarding later keeps the new default")
    func runsOnce() throws {
        let defaults = try Self.makeDefaults()
        ComposeUndoSendDefaultMigration.run(defaults: defaults, hasExistingAccounts: false)
        PrivacyOnboardingSettings(hasCompletedOnboarding: true).save(to: defaults)

        ComposeUndoSendDefaultMigration.run(defaults: defaults, hasExistingAccounts: true)

        #expect(ComposeSettings.load(from: defaults).undoSendDelay == .fiveSeconds)
    }

    private static func makeDefaults() throws -> UserDefaults {
        let suiteName = "ComposeUndoSendDefaultMigrationTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defaults.removePersistentDomain(forName: suiteName)
        return defaults
    }
}
