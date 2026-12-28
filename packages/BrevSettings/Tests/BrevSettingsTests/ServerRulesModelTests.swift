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

/// The rules an account's mail service runs, as the Rules page changes them.
@Suite("Server rules in Settings")
@MainActor
struct ServerRulesModelTests {
    private static let receipts = rule("1", "Receipts")
    private static let travel = rule("2", "Travel")

    private static func rule(_ id: String, _ name: String, isEnabled: Bool = true) -> ServerRule {
        ServerRule(
            id: id, name: name, isEnabled: isEnabled,
            conditions: [.subjectContains(name)], actions: [.markRead]
        )
    }

    private struct Refused: LocalizedError {
        var errorDescription: String? { "The server refused." }
    }

    private static func service(_ capabilities: BackendCapabilities = .serverRules) -> SampleMailBackend {
        let service = SampleMailBackend(capabilities: capabilities)
        service.rules = [receipts, travel]
        return service
    }

    private static func loaded(_ service: SampleMailBackend) async -> ServerRulesModel {
        let model = ServerRulesModel(backend: service)
        await model.load()
        return model
    }

    @Test("the list is asked for once")
    func loading() async {
        let service = Self.service()
        let model = ServerRulesModel(backend: service)
        #expect(model.isLoading && model.isSupported && model.canTurnRulesOff)
        await model.load()
        #expect(!model.isLoading && model.rules == [Self.receipts, Self.travel])
        #expect(service.timesRulesWereLoaded == 1)
    }

    @Test("a service without rules is never asked")
    func unsupported() async {
        let service = Self.service([])
        let model = await Self.loaded(service)
        #expect(!model.isSupported && !model.isLoading && model.rules.isEmpty)
        #expect(service.timesRulesWereLoaded == 0)
    }

    @Test("Gmail's filters cannot be turned off, only deleted")
    func filtersWithoutSwitch() {
        #expect(!ServerRulesModel(backend: SampleMailBackend(capabilities: .serverRules, ruleFeatures: [])).canTurnRulesOff)
    }

    @Test("a rule keeps its place when it changes, also when the service gives it a new ID")
    func changing() async {
        let service = Self.service()
        let model = await Self.loaded(service)
        model.setEnabled(false, Self.receipts)
        await eventually { model.rules.first?.isEnabled == false }
        #expect(model.rules == [Self.rule("1", "Receipts", isEnabled: false), Self.travel])

        service.newRuleID = "9"
        model.setEnabled(true, model.rules[0])
        await eventually { model.rules.first?.isEnabled == true }
        #expect(model.rules == [Self.rule("9", "Receipts"), Self.travel])

        model.replace(nil, with: Self.rule("3", "News"))
        #expect(model.rules.map(\.name) == ["Receipts", "Travel", "News"])
    }

    @Test("a change the service refuses leaves the list as it was and says why")
    func refused() async {
        let service = Self.service()
        let model = await Self.loaded(service)
        service.ruleFailures = [Refused()]
        model.delete(Self.receipts.id)
        await eventually { model.errorMessage != nil }
        #expect(model.rules == [Self.receipts, Self.travel])
        #expect(model.errorMessage?.contains("The server refused.") == true)
        #expect(model.permissionRequirement == nil)

        model.delete(Self.receipts.id)
        await eventually { model.rules == [Self.travel] }
        #expect(model.errorMessage == nil)
    }

    @Test("a change that needs a permission is made once it is given, and asks only once")
    func permission() async {
        let service = Self.service()
        let model = await Self.loaded(service)
        let missing = AccountPermissionRequiredError(kind: .mailSettings, accountID: service.account.id)

        service.ruleFailures = [missing]
        model.setEnabled(false, Self.travel)
        await eventually { model.permissionRequirement == missing }
        #expect(model.pendingChange?.ruleID == Self.travel.id && model.errorMessage == nil)
        #expect(model.rules == [Self.receipts, Self.travel])
        await model.retryPendingChange()
        #expect(model.rules == [Self.receipts, Self.rule("2", "Travel", isEnabled: false)])

        // Still missing after the question: say so instead of asking again.
        model.permissionRequirement = nil
        service.ruleFailures = [missing, missing]
        model.delete(Self.receipts.id)
        await eventually { model.permissionRequirement == missing }
        model.permissionRequirement = nil
        await model.retryPendingChange()
        #expect(model.permissionRequirement == nil && model.errorMessage != nil)
        #expect(model.rules.count == 2)
    }
}
