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

@Suite("Automatic replies")
@MainActor
struct AutoReplyModelTests {
    /// Thursday 28 May 2026, 09:30 UTC.
    private static let now = Date(timeIntervalSince1970: 1_779_960_600)
    private static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        return calendar
    }()

    private struct Refused: LocalizedError {
        var errorDescription: String? { "The server refused." }
    }

    private static func reply(
        _ isEnabled: Bool = true, from start: Double? = nil, to end: Double? = nil, subject: String? = "Away"
    ) -> VacationResponderSettings {
        VacationResponderSettings(
            id: "r", name: "Reply", isEnabled: isEnabled, message: "Hi",
            schedule: VacationResponderSchedule(
                startsAt: start.map { now.addingTimeInterval($0 * 86400) }, endsAt: end.map { now.addingTimeInterval($0 * 86400) }
            ),
            subject: subject
        )
    }

    private static func model(_ provider: SampleAutoReplyService) async -> AutoReplyModel {
        let model = AutoReplyModel(
            account: BrevAccount(id: "a", displayName: "Me", emailAddress: "me@example.org"), service: provider
        )
        await model.load()
        return model
    }

    // MARK: - What the page says

    @Test("the state is told in a few words")
    func status() {
        func status(_ reply: VacationResponderSettings) -> String {
            reply.status(at: Self.now, calendar: Self.calendar, locale: Locale(identifier: "en_US"))
        }
        #expect(status(Self.reply(false)) == "Off")
        #expect(status(Self.reply(to: 12)) == "On until June 9")
        #expect(status(Self.reply(from: 5, to: 19)) == "From June 2 to June 16")
        #expect(status(Self.reply(from: 5)) == "Starts June 2")
        #expect(status(Self.reply(to: -3)) == "Ended May 25")
        #expect(status(Self.reply(to: 365)).contains("2027"))
    }

    /// Gmail leaves its switch on after the last day.
    @Test("a reply whose last day has passed is no longer active")
    func active() {
        #expect(Self.reply().isActive(at: Self.now) && Self.reply(to: 1).isActive(at: Self.now))
        #expect(!Self.reply(to: -1).isActive(at: Self.now) && !Self.reply(false).isActive(at: Self.now))
    }

    // MARK: - Writing one

    @Test("the form starts with what the provider has, without the dates of a trip that is over")
    func draft() {
        let running = AutoReplyDraft(reply: Self.reply(to: 12), now: Self.now)
        #expect(running.subject == "Away" && running.message == "Hi" && running.endsAt != nil)
        let over = AutoReplyDraft(reply: Self.reply(from: -9, to: -3), now: Self.now)
        #expect(over.message == "Hi" && over.startsAt == nil && over.endsAt == nil)
        #expect(AutoReplyDraft(reply: nil, now: Self.now).message.isEmpty)
    }

    @Test("a reply needs a text and dates that make sense")
    func problems() {
        var draft = AutoReplyDraft(reply: nil, now: Self.now)
        draft.message = "  "
        #expect(!draft.canSave(at: Self.now))
        draft.message = "Hi"
        #expect(draft.canSave(at: Self.now))
        draft.endsAt = Self.now.addingTimeInterval(-60)
        #expect(draft.dateProblem(at: Self.now) != nil && !draft.canSave(at: Self.now))
        draft.endsAt = Self.now.addingTimeInterval(86400)
        #expect(draft.dateProblem(at: Self.now) == nil)
        draft.startsAt = Self.now.addingTimeInterval(2 * 86400)
        #expect(draft.dateProblem(at: Self.now) != nil)
    }

    @Test("what the provider does not store is left out, and what Brev has no control for is kept")
    func request() {
        let stored = VacationResponderSettings(
            id: "r", name: "Reply", isEnabled: true, message: "Hi",
            schedule: VacationResponderSchedule(
                startsAt: Self.now.addingTimeInterval(86400), endsAt: Self.now.addingTimeInterval(2 * 86400),
                recurrence: .weekly(days: [.friday])
            ),
            excludedRecipients: ["a@b.co"], subject: "Away"
        )
        var draft = AutoReplyDraft(reply: stored, now: Self.now)
        draft.subject = "  "

        let gmail = draft.request(features: [.subject, .schedule], replacing: stored)
        // An empty subject is sent, so the provider clears it.
        #expect(gmail.subject == "" && gmail.startsAt != nil && gmail.endsAt != nil)
        #expect(gmail.recurrence == .none && gmail.excludedRecipients.isEmpty)

        let other = draft.request(features: [.weekdayRecurrence, .excludedRecipients], replacing: stored)
        #expect(other.subject == nil && other.startsAt == nil && other.endsAt == nil)
        #expect(other.recurrence == .weekly(days: [.friday]) && other.excludedRecipients == ["a@b.co"])
        #expect(other.id == "r" && other.isEnabled)
    }

    // MARK: - Saving

    @Test("turning the reply off keeps its text for the next time")
    func turnOff() async {
        let model = await Self.model(SampleAutoReplyService(Self.reply()))
        await model.turnOff()
        #expect(model.reply?.isEnabled == false && model.reply?.message == "Hi")
    }

    @Test("a reply the provider refuses is not shown as saved")
    func refused() async {
        let provider = SampleAutoReplyService()
        let model = await Self.model(provider)
        var draft = AutoReplyDraft(reply: nil, now: Self.now)
        draft.message = "Hi"
        provider.failures = [Refused()]
        #expect(await !model.save(draft))
        #expect(model.reply == nil && model.problem?.contains("The server refused.") == true)
        model.dismissProblem()
        #expect(model.problem == nil)
        #expect(await model.save(draft))
        #expect(model.reply?.message == "Hi")
    }

    @Test("a missing permission is asked for once, and then the same reply is saved")
    func permission() async {
        let provider = SampleAutoReplyService()
        let model = await Self.model(provider)
        let missing = AccountPermissionRequiredError(kind: .mailSettings, accountID: "a")
        var draft = AutoReplyDraft(reply: nil, now: Self.now)
        draft.message = "Hi"
        provider.failures = [missing]
        #expect(await !model.save(draft))
        #expect(model.permission == missing && model.problem == nil)
        model.permission = nil
        #expect(await model.retry())
        #expect(model.reply?.message == "Hi")
        #expect(provider.requests.map(\.message) == ["Hi", "Hi"])
    }

    @Test("a reply that could not be read says so")
    func loading() async {
        let provider = SampleAutoReplyService(Self.reply())
        provider.failures = [Refused()]
        let model = await Self.model(provider)
        #expect(!model.isLoaded && model.problem != nil)
        await model.load()
        #expect(model.isLoaded && model.problem == nil && model.reply?.id == "r")
    }

    @Test("providers store dates, weekday repeats, skipped recipients and a counter unless they say otherwise")
    func defaultFeatures() {
        struct Plain: AutoReplyManaging {
            func vacationResponderSettings(for sourceID: MailSourceID) async throws -> [VacationResponderSettings] { [] }
            func saveVacationResponder(_ draft: VacationResponderDraft, sourceID: MailSourceID) async throws
                -> VacationResponderSettings { fatalError() }
            func deleteVacationResponder(id: String, sourceID: MailSourceID) async throws {}
            func resetVacationResponderCounter(id: String, sourceID: MailSourceID) async throws {}
        }
        #expect(Plain().autoReplyFeatures == [.schedule, .weekdayRecurrence, .excludedRecipients, .counterReset])
    }
}
