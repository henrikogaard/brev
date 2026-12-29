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
        let model = ServerRulesModel()
        await model.load(from: service)
        return model
    }

    @Test("the list is asked for once, with the names of the folders the rules use")
    func loading() async {
        let service = Self.service()
        service.folderList = [Folder(id: "f1", name: "Travel", role: .custom)]
        let model = await Self.loaded(service)
        #expect(model.isSupported && model.features.contains(.disabling))
        #expect(!model.isLoading && model.rules == [Self.receipts, Self.travel])
        #expect(model.folderNames == ["f1": "Travel"])
        #expect(service.timesRulesWereLoaded == 1)
    }

    @Test("another account starts with an empty list")
    func otherAccount() async {
        let model = await Self.loaded(Self.service())
        let other = SampleMailBackend(
            BrevAccount(id: "acct-2", displayName: "Work", emailAddress: "me@example.com"), capabilities: []
        )
        await model.load(from: other)
        #expect(model.rules.isEmpty && !model.isSupported)
    }

    private static func otherService() -> SampleMailBackend {
        let other = SampleMailBackend(
            BrevAccount(id: "acct-2", displayName: "Work", emailAddress: "me@example.com"), capabilities: .serverRules
        )
        other.rules = [rule("7", "Offers")]
        return other
    }

    @Test("what comes back for an account that is no longer shown is dropped")
    func lateAnswers() async {
        let service = Self.service(), other = Self.otherService()
        let model = ServerRulesModel()
        service.onTheWay = { await model.load(from: other) }
        await model.load(from: service)
        #expect(model.rules == other.rules && !model.isLoading)

        // A change that was accepted, and one that was refused.
        for failures in [[], [Refused()]] as [[any Error]] {
            await model.load(from: service)
            service.ruleFailures = failures
            service.onTheWay = { await model.load(from: other) }
            await model.setEnabled(false, Self.receipts)
            #expect(model.rules == other.rules && model.problem == nil)
        }

        // The editor can still be open for the first account.
        model.replace("7", with: Self.receipts, in: service.account.id)
        #expect(model.rules == other.rules)
    }

    @Test("a list that was on its way does not undo a change")
    func listBehindChange() async {
        let service = Self.service()
        let model = await Self.loaded(service)
        service.onTheWay = { await model.delete(Self.receipts) }
        await model.load(from: service)
        #expect(model.rules == [Self.travel] && !model.isLoading)

        service.onTheWay = { model.replace("2", with: Self.rule("2", "Trips"), in: service.account.id) }
        await model.load(from: service)
        #expect(model.rules.map(\.name) == ["Trips"])
    }

    @Test("a service without rules is never asked")
    func unsupported() async {
        let service = Self.service([])
        let model = await Self.loaded(service)
        #expect(!model.isSupported && !model.isLoading && model.rules.isEmpty)
        #expect(service.timesRulesWereLoaded == 0)
    }

    @Test("Gmail's filters cannot be turned off, only deleted")
    func filtersWithoutSwitch() async {
        let model = await Self.loaded(SampleMailBackend(capabilities: .serverRules, ruleFeatures: [.labels]))
        #expect(!model.features.contains(.disabling))
    }

    @Test("a rule keeps its place when it changes, also when the service gives it a new ID")
    func changing() async {
        let service = Self.service()
        let model = await Self.loaded(service)
        await model.setEnabled(false, Self.receipts)
        #expect(model.rules == [Self.rule("1", "Receipts", isEnabled: false), Self.travel])

        service.newRuleID = "9"
        await model.setEnabled(true, model.rules[0])
        #expect(model.rules == [Self.rule("9", "Receipts"), Self.travel])

        model.replace("new", with: Self.rule("3", "News"), in: service.account.id)
        #expect(model.rules.map(\.name) == ["Receipts", "Travel", "News"])
    }

    @Test("a change the service refuses leaves the list as it was and says why")
    func refused() async {
        let service = Self.service()
        let model = await Self.loaded(service)
        service.ruleFailures = [Refused()]
        await model.delete(Self.receipts)
        #expect(model.rules == [Self.receipts, Self.travel])
        #expect(model.problem?.contains("The server refused.") == true)
        #expect(model.permission == nil)

        await model.delete(Self.receipts)
        #expect(model.rules == [Self.travel])
        #expect(model.problem == nil)
    }

    @Test("a change that needs a permission is made once it is given, and asks only once")
    func permission() async {
        let service = Self.service()
        let model = await Self.loaded(service)
        let missing = AccountPermissionRequiredError(kind: .mailSettings, accountID: service.account.id)

        service.ruleFailures = [missing]
        await model.setEnabled(false, Self.travel)
        #expect(model.permission == missing && model.problem == nil)
        #expect(model.rules == [Self.receipts, Self.travel])
        await model.retry()
        #expect(model.rules == [Self.receipts, Self.rule("2", "Travel", isEnabled: false)])

        // Still missing after the question: say so instead of asking again.
        model.permission = nil
        service.ruleFailures = [missing, missing]
        await model.delete(Self.receipts)
        #expect(model.permission == missing)
        model.permission = nil
        await model.retry()
        #expect(model.permission == nil && model.problem != nil)
        #expect(model.rules.count == 2)
    }
}
