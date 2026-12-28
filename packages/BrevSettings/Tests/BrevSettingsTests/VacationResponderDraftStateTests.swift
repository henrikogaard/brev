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

@Suite("Auto-Reply draft state")
struct VacationResponderDraftStateTests {
    private let all: AutoReplyFeatures = [.subject, .schedule, .weekdayRecurrence, .excludedRecipients]

    @Test("the subject loads from settings and goes into the draft")
    func subjectRoundTrip() {
        let settings = VacationResponderSettings(
            id: "r", name: "n", isEnabled: true, message: "Hi", subject: "Away"
        )
        let state = VacationResponderDraftState(settings: settings)
        #expect(state.subject == "Away")
        #expect(state.makeDraft(features: all).subject == "Away")
        #expect(VacationResponderDraftState(settings: VacationResponderSettings(
            id: "r", name: "n", isEnabled: true, message: "Hi"
        )).subject.isEmpty)
    }

    @Test("fields the provider does not store are left out of the draft")
    func unsupportedFieldsAreDropped() {
        var state = VacationResponderDraftState.empty
        state.message = "Hi"
        state.subject = "Away"
        state.startsAt = Date(timeIntervalSince1970: 1)
        state.endsAt = Date(timeIntervalSince1970: 2)
        state.recurrenceEnabled = true
        state.primaryWeekday = .friday
        state.excludedRecipientsText = "a@b.co"

        let gmail = state.makeDraft(features: [.subject, .schedule])
        #expect(gmail.subject == "Away")
        #expect(gmail.startsAt != nil && gmail.endsAt != nil)
        #expect(gmail.recurrence == .none)
        #expect(gmail.excludedRecipients.isEmpty)

        let basic = state.makeDraft(features: [.weekdayRecurrence, .excludedRecipients])
        #expect(basic.subject == nil)
        #expect(basic.startsAt == nil && basic.endsAt == nil)
        #expect(basic.recurrence == .weekly(days: [.friday]))
        #expect(basic.excludedRecipients == ["a@b.co"])
    }

    @Test("a cleared subject is sent as empty so the provider clears it")
    func clearedSubject() {
        var state = VacationResponderDraftState.empty
        state.message = "Hi"
        state.subject = "  "
        #expect(state.makeDraft(features: .subject).subject == "")
    }

    @Test("a reply needs a message, but can be turned off without one")
    func messageIsNeededOnlyWhenOn() {
        var state = VacationResponderDraftState.empty
        #expect(state.canSave)
        state.isEnabled = true
        #expect(!state.canSave)
        state.message = "Hi"
        #expect(state.canSave)
    }

    @Test("saving a disabled responder says it is disabled")
    func savedMessage() {
        #expect(VacationResponderDraftState.savedMessage(isEnabled: false) == "Vacation responder disabled.")
        #expect(VacationResponderDraftState.savedMessage(isEnabled: true) == "Vacation responder saved.")
    }

    @Test("providers store dates, weekday repeats and skipped recipients unless they say otherwise")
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
