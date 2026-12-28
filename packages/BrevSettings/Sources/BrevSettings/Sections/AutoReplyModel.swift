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
import Foundation
import Observation

/// One account's automatic reply. The mail provider keeps it and sends it, so
/// nothing here is stored in Brev.
@MainActor
@Observable
final class AutoReplyModel: Identifiable {
    let account: BrevAccount
    private(set) var reply: VacationResponderSettings?
    private(set) var isLoaded = false
    private(set) var isBusy = false
    private(set) var problem: String?
    /// The permission a change needs before it can be made.
    var permission: AccountPermissionRequiredError?

    @ObservationIgnored private let service: any AutoReplyManaging
    @ObservationIgnored private var pendingChange: Change?

    private enum Change {
        case save(AutoReplyDraft)
        case turnOff
    }

    init(account: BrevAccount, service: any AutoReplyManaging) {
        self.account = account
        self.service = service
    }

    nonisolated var id: BrevAccount.ID { account.id }

    var features: AutoReplyFeatures { service.autoReplyFeatures }

    private var sourceID: MailSourceID { MailSourceID(accountID: account.id, mailboxID: account.id) }

    func load() async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        do {
            reply = try await service.vacationResponderSettings(for: sourceID).first
            isLoaded = true
            problem = nil
        } catch {
            problem = String(
                localized: "Couldn’t load the automatic reply. \(error.localizedDescription)", bundle: .module
            )
        }
    }

    /// Turns the reply on, or changes the one that is on.
    /// - Returns: Whether the provider has it.
    @discardableResult
    func save(_ draft: AutoReplyDraft) async -> Bool {
        await perform(.save(draft))
    }

    /// Stops the replies. The provider keeps the text for the next time.
    func turnOff() async {
        await perform(.turnOff)
    }

    /// Repeats the change that asked for a permission.
    @discardableResult
    func retry() async -> Bool {
        guard let pendingChange else { return false }
        return await perform(pendingChange, afterGrant: true)
    }

    func dismissProblem() {
        problem = nil
    }

    @discardableResult
    private func perform(_ change: Change, afterGrant: Bool = false) async -> Bool {
        guard !isBusy else { return false }
        isBusy = true
        problem = nil
        defer { isBusy = false }
        do {
            switch change {
            case .save(let draft):
                reply = try await service.saveVacationResponder(
                    draft.request(features: features, replacing: reply), sourceID: sourceID
                )
            case .turnOff:
                // Not a save without the switch: Gmail would lose the formatting
                // of a text written on its website.
                if let id = reply?.id { try await service.deleteVacationResponder(id: id, sourceID: sourceID) }
                reply?.isEnabled = false
            }
            pendingChange = nil
            return true
        } catch {
            if !afterGrant, let requirement = AccountPermissionRetry.requirement(in: error) {
                pendingChange = change
                permission = requirement
                return false
            }
            problem = switch change {
            case .save:
                String(localized: "Couldn’t save the automatic reply. \(error.localizedDescription)", bundle: .module)
            case .turnOff:
                String(localized: "Couldn’t turn the automatic reply off. \(error.localizedDescription)", bundle: .module)
            }
            return false
        }
    }
}

extension AutoReplyModel: Hashable {
    nonisolated static func == (one: AutoReplyModel, other: AutoReplyModel) -> Bool { one === other }

    nonisolated func hash(into hasher: inout Hasher) {
        hasher.combine(ObjectIdentifier(self))
    }
}

extension VacationResponderSettings {
    /// Whether people get the reply, now or once it starts. Gmail leaves the
    /// switch on after the last day.
    func isActive(at now: Date) -> Bool {
        isEnabled && schedule.endsAt.map { $0 > now } ?? true
    }

    /// What the provider does with it, in a few words.
    func status(at now: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        func day(_ date: Date) -> String {
            let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
                .day().month(.wide)
            return date.formatted(calendar.isDate(date, equalTo: now, toGranularity: .year) ? style : style.year())
        }
        guard isEnabled else { return String(localized: "Off", bundle: .module) }
        if let end = schedule.endsAt, end <= now {
            return String(localized: "Ended \(day(end))", bundle: .module)
        }
        switch (schedule.startsAt.flatMap { $0 > now ? $0 : nil }, schedule.endsAt) {
        case (let start?, let end?): return String(localized: "From \(day(start)) to \(day(end))", bundle: .module)
        case (let start?, nil): return String(localized: "Starts \(day(start))", bundle: .module)
        case (nil, let end?): return String(localized: "On until \(day(end))", bundle: .module)
        case (nil, nil): return String(localized: "service.on", defaultValue: "On", bundle: .module)
        }
    }
}

/// What the user writes before an automatic reply is turned on.
struct AutoReplyDraft: Equatable {
    var subject = ""
    var message = ""
    var startsAt: Date?
    var endsAt: Date?

    /// Starts from what the provider has, without the dates of a trip that is over.
    init(reply: VacationResponderSettings?, now: Date) {
        guard let reply else { return }
        subject = reply.subject ?? ""
        message = reply.message
        if reply.schedule.endsAt.map({ $0 > now }) ?? true {
            startsAt = reply.schedule.startsAt
            endsAt = reply.schedule.endsAt
        }
    }

    /// The morning `days` after `now`, as a first guess at a date.
    static func morning(in days: Int, after now: Date, calendar: Calendar = .current) -> Date {
        let day = calendar.date(byAdding: .day, value: days, to: now) ?? now
        return calendar.date(bySettingHour: 8, minute: 0, second: 0, of: day) ?? day
    }

    /// Why the dates cannot be used.
    func dateProblem(at now: Date) -> String? {
        guard let endsAt else { return nil }
        if endsAt <= now { return String(localized: "The end has already passed.", bundle: .module) }
        guard let startsAt, endsAt <= startsAt else { return nil }
        return String(localized: "The end must be after the start.", bundle: .module)
    }

    func canSave(at now: Date) -> Bool {
        !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && dateProblem(at: now) == nil
    }

    /// Leaves out what the provider does not store, and keeps what Brev has no
    /// control for.
    func request(features: AutoReplyFeatures, replacing reply: VacationResponderSettings?) -> VacationResponderDraft {
        VacationResponderDraft(
            id: reply?.id,
            name: reply?.name ?? String(localized: "Automatic Reply", bundle: .module),
            isEnabled: true,
            message: message,
            startsAt: features.contains(.schedule) ? startsAt : nil,
            endsAt: features.contains(.schedule) ? endsAt : nil,
            recurrence: features.contains(.weekdayRecurrence) ? reply?.schedule.recurrence ?? .none : .none,
            excludedRecipients: features.contains(.excludedRecipients) ? reply?.excludedRecipients ?? [] : [],
            replyFrom: nil,
            subject: features.contains(.subject) ? subject.trimmingCharacters(in: .whitespacesAndNewlines) : nil
        )
    }
}
