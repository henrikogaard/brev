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

import BrevBackend
@testable import BrevSettings
import Foundation
import Testing

@Suite("Rules in Brev, as Settings changes them")
@MainActor
struct LocalRulesModelTests {
    private static func rule(_ id: String, _ name: String) -> ServerRule {
        ServerRule(id: id, name: name, isEnabled: true, conditions: [.subjectContains(name)], actions: [.markRead])
    }

    private func withStore(_ body: (SettingsPersistenceStore) throws -> Void) throws {
        let suite = "LocalRulesModel-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(SettingsPersistenceStore(defaults: defaults))
    }

    @Test("saving adds a new rule and changes one that is there")
    func saving() throws {
        try withStore { store in
            let model = LocalRulesModel(store: store, accountIDs: [])
            model.save(Self.rule("1", "Receipts"))
            model.save(Self.rule("2", "Travel"))
            model.save(Self.rule("1", "Invoices"))
            #expect(model.settings.rules.map(\.name) == ["Invoices", "Travel"])
            #expect(store.localRulesSettings() == model.settings)
        }
    }

    @Test("the first rule switches automatic running on, and a later one leaves that choice alone")
    func firstRuleRuns() throws {
        try withStore { store in
            let model = LocalRulesModel(store: store, accountIDs: [])
            #expect(!model.settings.isAutomaticExecutionEnabled)
            model.save(Self.rule("1", "Receipts"))
            #expect(model.settings.isAutomaticExecutionEnabled)
            model.settings.isAutomaticExecutionEnabled = false
            model.save(Self.rule("2", "Travel"))
            #expect(!model.settings.isAutomaticExecutionEnabled)
        }
    }

    @Test("rules run in the order they are dragged into")
    func order() throws {
        try withStore { store in
            let model = LocalRulesModel(store: store, accountIDs: [])
            for (id, name) in [("1", "One"), ("2", "Two"), ("3", "Three")] {
                model.save(Self.rule(id, name))
            }
            model.move(from: IndexSet(integer: 2), to: 0)
            #expect(store.localRulesSettings().rules.map(\.id) == ["3", "1", "2"])
        }
    }

    @Test("a change from another window shows after a reload")
    func reload() throws {
        try withStore { store in
            let model = LocalRulesModel(store: store, accountIDs: [])
            var other = LocalRulesSettings.defaults
            other.add(Self.rule("1", "Receipts"))
            store.save(other)
            #expect(model.settings.rules.isEmpty)
            model.reload()
            #expect(model.settings.rules.map(\.id) == ["1"])
        }
    }
}
