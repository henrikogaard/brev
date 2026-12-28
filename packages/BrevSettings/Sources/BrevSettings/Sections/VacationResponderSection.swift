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
import BrevDesign
import BrevThemes
import SwiftUI

// MARK: - VacationResponderSection

/// Vacation auto-reply, per account.
///
/// State comes from the `AutoReplyManaging` extension service when the
/// account supports it. A forwarding pane used to live here too, but it
/// only ever wrote to UserDefaults — no provider endpoint was ever wired,
/// so it told the user their mail was being forwarded when it was not.
public struct VacationResponderSection: View {
    @Environment(\.brevTheme) private var theme

    private let settingsStore: SettingsPersistenceStore
    private let accounts: [BrevAccount]
    private let backendProvider: @MainActor (BrevAccount.ID) -> (any MailBackend)?

    public init(
        settingsStore: SettingsPersistenceStore,
        accounts: [BrevAccount],
        backendProvider: @escaping @MainActor (BrevAccount.ID) -> (any MailBackend)?
    ) {
        self.settingsStore = settingsStore
        self.accounts = accounts
        self.backendProvider = backendProvider
    }

    public var body: some View {
        SectionScaffold(title: SettingsSubpage.autoReply(nil).title, subtitle: Self.subtitle) {
            SettingsGroupStack {
                if accounts.isEmpty {
                    note(String(localized: "Sign in to at least one account to manage automatic replies.", bundle: .module))
                } else {
                    ForEach(accounts) { account in
                        if let backend = backendProvider(account.id),
                           let service = backend.extensionService(AutoReplyManaging.self) {
                            VacationResponderPane(
                                // The page says which account it is about when there is only one.
                                title: accounts.count > 1 ? account.emailAddress : "",
                                backend: backend,
                                service: service
                            )
                        }
                    }
                    unsupportedAccountsNote
                }
            }
        }
    }

    private static let subtitle = String(
        localized: "Send an automatic reply while you are away. Your mail provider sends it, so it works even when Brev is closed.",
        bundle: .module
    )

    /// One neutral note for every account whose provider has no auto-reply,
    /// instead of a warning per account.
    @ViewBuilder
    private var unsupportedAccountsNote: some View {
        let addresses = accounts.filter {
            backendProvider($0.id)?.extensionService(AutoReplyManaging.self) == nil
        }
        .map(\.emailAddress)
        if !addresses.isEmpty {
            note(String(localized: "Not available for \(addresses.formatted(.list(type: .and))).", bundle: .module))
        }
    }

    private func note(_ text: String) -> some View {
        SettingsGroup {
            Text(verbatim: text)
                .settingsListTitle()
                .foregroundStyle(theme.textSecondary.color)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Vacation responder pane

private struct VacationResponderPane: View {
    @Environment(\.brevTheme) private var theme
    /// The account's address, when the page lists several.
    let title: String
    let backend: any MailBackend
    let service: any AutoReplyManaging

    @State private var draft: VacationResponderDraftState
    /// What the provider has, to tell whether there is anything to save.
    @State private var savedDraft: VacationResponderDraftState
    @State private var loadError: String?
    @State private var saveMessage: String?
    @State private var isLoading = false
    @State private var isSaving = false
    @State private var isResettingCounter = false
    @State private var lastLoadedAccountID: String?
    @State private var permissionRequirement: AccountPermissionRequiredError?

    init(title: String, backend: any MailBackend, service: any AutoReplyManaging) {
        self.title = title
        self.backend = backend
        self.service = service
        _draft = State(initialValue: VacationResponderDraftState.empty)
        _savedDraft = State(initialValue: VacationResponderDraftState.empty)
    }

    /// The switch comes first and stands alone while the reply is off. The rest
    /// appears once there is something to write or save.
    var body: some View {
        SettingsGroup(title: title) {
            if lastLoadedAccountID != backend.account.id {
                if let loadError {
                    SettingsInfoCallout(symbolName: "exclamationmark.triangle", message: loadError, tone: .warning)
                    SettingsButton(String(localized: "Try again", bundle: .module)) {
                        Task { await load(force: true) }
                    }
                    .disabled(isLoading)
                } else {
                    // One row loads for the group, see `SettingsGroup`.
                    SettingsProgressRow(String(localized: "Loading vacation responder…", bundle: .module))
                        .task(id: backend.account.id) { await load() }
                }
            } else {
                toggleRow
                if draft.isEnabled || draft != savedDraft {
                    details
                }
                if let loadError {
                    SettingsInfoCallout(symbolName: "exclamationmark.triangle", message: loadError, tone: .warning)
                }
                if let saveMessage, draft == savedDraft {
                    SettingsInfoCallout(symbolName: "checkmark.circle", message: saveMessage, tone: .success)
                }
            }
        }
    }

    @ViewBuilder
    private var details: some View {
        if features.contains(.subject) { subjectRow }
        messageRow
        if features.contains(.schedule) || features.contains(.weekdayRecurrence) { scheduleRows }
        if features.contains(.excludedRecipients) { excludedRecipientsRow }
        SettingsButtonRow {
            SettingsButton(
                isSaving ? String(localized: "Saving…", bundle: .module) : String(localized: "Save", bundle: .module),
                style: .primary
            ) {
                Task { await save() }
            }
            .disabled(isVacationBusy || draft == savedDraft || !draft.canSave || draft.hasInvalidDates)
            .accountPermissionPrompt($permissionRequirement) { await save(afterGrant: true) }

            if features.contains(.counterReset), savedDraft.isEnabled, savedDraft.id != nil {
                SettingsButton(
                    isResettingCounter ? String(localized: "Resetting…", bundle: .module) : String(
                        localized: "Reset counter",
                        bundle: .module
                    ),
                    style: .tertiary
                ) {
                    Task { await resetCounter() }
                }
                .disabled(isVacationBusy)
                .help(String(localized: "Reply again to people who already got an automatic reply.", bundle: .module))
            }
        }
    }

    private var features: AutoReplyFeatures { service.autoReplyFeatures }

    private var isVacationBusy: Bool {
        isLoading || isSaving || isResettingCounter
    }

    private var toggleRow: some View {
        SettingsToggleRow(
            title: String(localized: "Send automatic reply", bundle: .module),
            isOn: $draft.isEnabled
        )
    }

    private func dateRow(_ title: String, _ selection: Binding<Date>) -> some View {
        #if os(iOS)
        DatePicker(selection: selection, displayedComponents: [.date, .hourAndMinute]) {
            Text(title)
                .brevFont(.body)
                .foregroundStyle(theme.textPrimary.color)
        }
        #else
        HStack(spacing: BrevSpacing.md) {
            SettingsRowLabel(title: title, subtitle: "")
                .frame(maxWidth: .infinity, alignment: .leading)
            DatePicker(title, selection: selection, displayedComponents: [.date, .hourAndMinute])
                .labelsHidden()
        }
        #endif
    }

    @ViewBuilder
    private var scheduleRows: some View {
        if features.contains(.schedule) {
            SettingsToggleRow(
                title: String(localized: "Only between two dates", bundle: .module),
                isOn: datesEnabledBinding
            )
            if draft.startsAt != nil {
                dateRow(String(localized: "From", bundle: .module), startsAtBinding)
            }
            if draft.endsAt != nil {
                dateRow(String(localized: "Until", bundle: .module), endsAtBinding)
            }
            if draft.hasInvalidDates {
                Text("End date must be after the start date.", bundle: .module)
                    .brevFont(.caption)
                    .foregroundStyle(theme.danger.color)
            }
        }
        if features.contains(.weekdayRecurrence) {
            SettingsToggleRow(
                title: String(localized: "Repeats on weekdays", bundle: .module),
                subtitle: String(localized: "Send the auto-reply only on these weekdays.", bundle: .module),
                isOn: $draft.recurrenceEnabled
            )
            if draft.recurrenceEnabled {
                Picker(String(localized: "Days", bundle: .module), selection: weekdayBinding) {
                    ForEach(MailWeekday.allCases, id: \.self) { day in
                        Text(weekdayLabel(day)).tag(day)
                    }
                }
                .pickerStyle(.segmented)
            }
        }
    }

    private var subjectRow: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            SettingsRowLabel(title: String(localized: "Subject", bundle: .module))
            SettingsTextField(String(localized: "Subject of the automatic reply", bundle: .module), text: $draft.subject)
        }
    }

    private var messageRow: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            SettingsRowLabel(
                title: String(localized: "Reply message", bundle: .module),
                subtitle: String(localized: "Plain text. Leave a blank line between paragraphs.", bundle: .module)
            )
            TextEditor(text: $draft.message)
                .brevFont(.body)
                .frame(minHeight: 120)
                .settingsEditorSurface()
                .accessibilityLabel(String(localized: "Reply message", bundle: .module))
            if !draft.canSave {
                Text("Add a message before saving.", bundle: .module)
                    .brevFont(.callout)
                    .foregroundStyle(theme.danger.color)
            }
        }
    }

    private var excludedRecipientsRow: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            SettingsRowLabel(
                title: String(localized: "Skip these recipients (optional)", bundle: .module),
                subtitle: String(
                    localized: "Comma-separated. The auto-reply won't be sent to these addresses.", bundle: .module
                )
            )
            SettingsTextField(
                String(localized: "Skip these recipients (optional)", bundle: .module),
                text: $draft.excludedRecipientsText,
                prompt: "name@example.org, other@example.org"
            )
            #if os(iOS)
            .keyboardType(.emailAddress)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            #endif
        }
    }

    // MARK: - Bindings

    private var datesEnabledBinding: Binding<Bool> {
        Binding(
            get: { draft.startsAt != nil || draft.endsAt != nil },
            set: { isOn in
                let now = Date()
                draft.startsAt = isOn ? now : nil
                draft.endsAt = isOn ? now.addingTimeInterval(60 * 60 * 24 * 7) : nil
            }
        )
    }

    private var startsAtBinding: Binding<Date> {
        Binding(
            get: { draft.startsAt ?? Date() },
            set: { draft.startsAt = $0 }
        )
    }

    private var endsAtBinding: Binding<Date> {
        Binding(
            get: { draft.endsAt ?? Date().addingTimeInterval(60 * 60 * 24 * 7) },
            set: { draft.endsAt = $0 }
        )
    }

    private var weekdayBinding: Binding<MailWeekday> {
        Binding(
            get: { draft.primaryWeekday ?? .monday },
            set: { draft.primaryWeekday = $0 }
        )
    }

    // MARK: - Load / save

    private func load(force: Bool = false) async {
        guard !isLoading, force || lastLoadedAccountID != backend.account.id else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let settings = try await service.vacationResponderSettings(for: currentSourceID)
            draft = settings.first.map(VacationResponderDraftState.init(settings:)) ?? .empty
            savedDraft = draft
            lastLoadedAccountID = backend.account.id
            loadError = nil
        } catch {
            // The row that loads left the screen. It starts over when it comes back.
            guard !Task.isCancelled else { return }
            loadError = String(localized: "Couldn't load vacation responder: \(error.localizedDescription)", bundle: .module)
        }
    }

    private func save(afterGrant: Bool = false) async {
        guard draft.canSave else { return }
        isSaving = true
        defer { isSaving = false }
        do {
            let payload = draft.makeDraft(features: features)
            let saved = try await service.saveVacationResponder(payload, sourceID: currentSourceID)
            draft = VacationResponderDraftState(settings: saved)
            savedDraft = draft
            saveMessage = VacationResponderDraftState.savedMessage(isEnabled: saved.isEnabled)
            loadError = nil
        } catch {
            if !afterGrant, let requirement = AccountPermissionRetry.requirement(in: error) {
                permissionRequirement = requirement
                return
            }
            loadError = String(localized: "Couldn't save vacation responder: \(error.localizedDescription)", bundle: .module)
        }
    }

    private func resetCounter() async {
        guard let id = draft.id else { return }
        isResettingCounter = true
        defer { isResettingCounter = false }
        do {
            try await service.resetVacationResponderCounter(id: id, sourceID: currentSourceID)
            saveMessage = String(localized: "Counter reset. New replies will be sent to incoming messages.", bundle: .module)
            loadError = nil
        } catch {
            saveMessage = nil
            loadError = String(localized: "Couldn't reset counter: \(error.localizedDescription)", bundle: .module)
        }
    }

    private var currentSourceID: MailSourceID {
        MailSourceID(accountID: backend.account.id, mailboxID: backend.account.id)
    }

    private func weekdayLabel(_ day: MailWeekday) -> String {
        switch day {
        case .monday: return String(localized: "Mon", bundle: .module)
        case .tuesday: return String(localized: "Tue", bundle: .module)
        case .wednesday: return String(localized: "Wed", bundle: .module)
        case .thursday: return String(localized: "Thu", bundle: .module)
        case .friday: return String(localized: "Fri", bundle: .module)
        case .saturday: return String(localized: "Sat", bundle: .module)
        case .sunday: return String(localized: "Sun", bundle: .module)
        }
    }
}

// MARK: - Vacation responder draft state

struct VacationResponderDraftState: Equatable {
    var id: String?
    var name: String
    var isEnabled: Bool
    var message: String
    var startsAt: Date?
    var endsAt: Date?
    var recurrenceEnabled: Bool
    var primaryWeekday: MailWeekday?
    var excludedRecipientsText: String
    var subject: String

    /// Confirmation shown after a save, which turns the responder off when it is disabled.
    static func savedMessage(isEnabled: Bool) -> String {
        isEnabled
            ? String(localized: "Vacation responder saved.", bundle: .module)
            : String(localized: "Vacation responder disabled.", bundle: .module)
    }

    static let empty = VacationResponderDraftState(
        id: nil,
        name: String(localized: "Vacation responder", bundle: .module),
        isEnabled: false,
        message: "",
        startsAt: nil,
        endsAt: nil,
        recurrenceEnabled: false,
        primaryWeekday: nil,
        excludedRecipientsText: "",
        subject: ""
    )

    init(settings: VacationResponderSettings) {
        id = settings.id
        name = settings.name
        isEnabled = settings.isEnabled
        message = settings.message
        startsAt = settings.schedule.startsAt
        endsAt = settings.schedule.endsAt
        switch settings.schedule.recurrence {
        case .none:
            recurrenceEnabled = false
            primaryWeekday = nil
        case .weekly(let days):
            recurrenceEnabled = true
            primaryWeekday = days.sorted(by: Self.weekdayOrder).first
        }
        excludedRecipientsText = settings.excludedRecipients.joined(separator: ", ")
        subject = settings.subject ?? ""
    }

    init(
        id: String?,
        name: String,
        isEnabled: Bool,
        message: String,
        startsAt: Date?,
        endsAt: Date?,
        recurrenceEnabled: Bool,
        primaryWeekday: MailWeekday?,
        excludedRecipientsText: String,
        subject: String = ""
    ) {
        self.id = id
        self.name = name
        self.isEnabled = isEnabled
        self.message = message
        self.startsAt = startsAt
        self.endsAt = endsAt
        self.recurrenceEnabled = recurrenceEnabled
        self.primaryWeekday = primaryWeekday
        self.excludedRecipientsText = excludedRecipientsText
        self.subject = subject
    }

    /// Whether there is something to send, or the reply is turned off.
    var canSave: Bool {
        !isEnabled || !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Whether the reply would stop before it starts.
    var hasInvalidDates: Bool {
        guard let startsAt, let endsAt else { return false }
        return endsAt < startsAt
    }

    /// Builds the draft to save, leaving out fields the provider does not store.
    func makeDraft(features: AutoReplyFeatures) -> VacationResponderDraft {
        let trimmedExcluded = excludedRecipientsText
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let recurrence: VacationResponderRecurrence = {
            guard features.contains(.weekdayRecurrence), recurrenceEnabled, let day = primaryWeekday else {
                return .none
            }
            return .weekly(days: [day])
        }()
        return VacationResponderDraft(
            id: id,
            name: name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? String(localized: "Vacation responder", bundle: .module)
                : name,
            isEnabled: isEnabled,
            message: message,
            startsAt: features.contains(.schedule) ? startsAt : nil,
            endsAt: features.contains(.schedule) ? endsAt : nil,
            recurrence: recurrence,
            excludedRecipients: features.contains(.excludedRecipients) ? trimmedExcluded : [],
            replyFrom: nil,
            subject: features.contains(.subject) ? subject.trimmingCharacters(in: .whitespacesAndNewlines) : nil
        )
    }

    private static func weekdayOrder(_ a: MailWeekday, _ b: MailWeekday) -> Bool {
        let order: [MailWeekday] = [.monday, .tuesday, .wednesday, .thursday, .friday, .saturday, .sunday]
        return order.firstIndex(of: a).map { aIndex in
            order.firstIndex(of: b).map { bIndex in
                aIndex < bIndex
            } ?? false
        } ?? false
    }
}
