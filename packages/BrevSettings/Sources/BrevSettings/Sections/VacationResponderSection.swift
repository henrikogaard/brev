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
        SectionScaffold(
            title: String(localized: "Auto-Reply", bundle: .module),
            subtitle: Self.subtitle
        ) {
            SettingsGroupStack {
                if accounts.isEmpty {
                    SettingsInfoCallout(
                        symbolName: "person.crop.circle.badge.questionmark",
                        message: String(
                            localized: "Sign in to at least one account to manage automatic replies.",
                            bundle: .module
                        ),
                        tone: .info
                    )
                } else {
                    ForEach(accounts) { account in
                        #if os(macOS)
                        if supportsAutoReply(account) {
                            accountCard(for: account)
                        }
                        #else
                        accountCard(for: account)
                        #endif
                    }
                    #if os(macOS)
                    unsupportedAccountsCallout
                    #endif
                }
            }
        }
    }

    private static let subtitle: String = {
        #if os(macOS)
        String(
            localized: "Send an automatic reply while you are away. Your mail provider sends it, so it works even when Brev is closed.",
            bundle: .module
        )
        #else
        String(localized: "Send an automatic reply while you are away.", bundle: .module)
        #endif
    }()

    @ViewBuilder
    private func accountCard(for account: BrevAccount) -> some View {
        let backend = backendProvider(account.id)
        #if os(iOS)
        Section {
            accountHeader(account)
        }
        .listRowBackground(theme.bgPrimary.color)
        vacationCard(account: account, backend: backend)
        #else
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            accountHeader(account)
            vacationCard(account: account, backend: backend)
        }
        #endif
    }

    #if os(macOS)
    private func supportsAutoReply(_ account: BrevAccount) -> Bool {
        backendProvider(account.id)?.extensionService(AutoReplyManaging.self) != nil
    }

    /// One neutral note for every account whose provider has no auto-reply,
    /// instead of a warning card per account.
    @ViewBuilder
    private var unsupportedAccountsCallout: some View {
        let addresses = accounts.filter { !supportsAutoReply($0) }.map(\.emailAddress)
        if !addresses.isEmpty {
            SettingsInfoCallout(
                symbolName: "info.circle",
                message: String(
                    localized: "Not available for \(addresses.formatted(.list(type: .and))).",
                    bundle: .module
                ),
                tone: .info
            )
        }
    }
    #endif

    private func accountHeader(_ account: BrevAccount) -> some View {
        HStack(alignment: .center, spacing: BrevSpacing.sm) {
            #if os(macOS)
            SettingsAccountBadge(account: account, diameter: SettingsLayout.symbolWidth)
            #endif
            VStack(alignment: .leading, spacing: 2) {
                Text(account.displayName)
                    .brevFont(.headline)
                    .foregroundStyle(theme.textPrimary.color)
                Text(account.emailAddress)
                    .brevFont(.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
            Spacer(minLength: BrevSpacing.md)
        }
    }

    @ViewBuilder
    private func vacationCard(account: BrevAccount, backend: (any MailBackend)?) -> some View {
        if let backend,
           let service = backend.extensionService(AutoReplyManaging.self) {
            VacationResponderPane(
                backend: backend,
                service: service
            )
        } else {
            unsupportedVacationCallout
        }
    }

    private var unsupportedVacationCallout: some View {
        SettingsInfoCallout(
            symbolName: "exclamationmark.triangle",
            message: String(localized: "Automatic replies are not supported by this account.", bundle: .module),
            tone: .warning
        )
    }
}

// MARK: - Vacation responder pane

private struct VacationResponderPane: View {
    @Environment(\.brevTheme) private var theme
    let backend: any MailBackend
    let service: any AutoReplyManaging

    @State private var settings: [VacationResponderSettings] = []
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
    @State private var pendingAction: PendingAction?

    private enum PendingAction { case save, disable }

    init(backend: any MailBackend, service: any AutoReplyManaging) {
        self.backend = backend
        self.service = service
        _draft = State(initialValue: VacationResponderDraftState.empty)
        _savedDraft = State(initialValue: VacationResponderDraftState.empty)
    }

    var body: some View {
        Group {
            #if os(macOS)
            macPane
            #else
            phonePane
            #endif
        }
        .task(id: backend.account.id) { await load() }
    }

    #if os(macOS)
    /// The switch comes first and stands alone while the reply is off. The rest
    /// appears once there is something to write or save.
    private var macPane: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.lg) {
            if lastLoadedAccountID != backend.account.id {
                if let loadError {
                    SettingsInfoCallout(symbolName: "exclamationmark.triangle", message: loadError, tone: .warning)
                    SettingsButton(String(localized: "Try Again", bundle: .module)) {
                        Task { await load(force: true) }
                    }
                    .disabled(isLoading)
                } else {
                    HStack(spacing: BrevSpacing.sm) {
                        ProgressView().controlSize(.small)
                        Text("Loading vacation responder…", bundle: .module)
                            .brevFont(.body)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                }
            } else {
                toggleRow
                if draft.isEnabled || draft != savedDraft {
                    macDetails
                }
                if let loadError {
                    SettingsInfoCallout(symbolName: "exclamationmark.triangle", message: loadError, tone: .warning)
                }
                if let saveMessage {
                    SettingsInfoCallout(symbolName: "checkmark.circle", message: saveMessage, tone: .success)
                }
            }
        }
        .settingsGroupedSurface()
        .id(String(localized: "Vacation responder", bundle: .module))
        .onChange(of: draft) {
            if draft != savedDraft { saveMessage = nil }
        }
    }

    @ViewBuilder
    private var macDetails: some View {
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
            .accountPermissionPrompt(permissionBinding(for: .save)) { await save(afterGrant: true) }

            if savedDraft.isEnabled, savedDraft.id != nil {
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

            Spacer(minLength: 0)

            SettingsIconButton(
                systemName: "arrow.clockwise", label: String(localized: "Refresh", bundle: .module)
            ) {
                Task { await load(force: true) }
            }
            .disabled(isVacationBusy)
        }
    }
    #endif

    #if os(iOS)
    private var phonePane: some View {
        SettingsGroup(
            title: String(localized: "Vacation responder", bundle: .module),
            subtitle: String(localized: "Provider-side automatic reply for this account.", bundle: .module),
            symbolName: "airplane.departure"
        ) {
            SettingsRowStack(spacing: BrevSpacing.md) {
                if isLoading && settings.isEmpty {
                    HStack(spacing: BrevSpacing.sm) {
                        ProgressView().controlSize(.small)
                        Text("Loading vacation responder…", bundle: .module)
                            .brevFont(.body)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                } else {
                    toggleRow
                    if features.contains(.schedule) || features.contains(.weekdayRecurrence) {
                        scheduleRows
                    }
                    if features.contains(.subject) { subjectRow }
                    messageRow
                    if features.contains(.excludedRecipients) { excludedRecipientsRow }
                }

                if let loadError {
                    SettingsInfoCallout(
                        symbolName: "exclamationmark.triangle",
                        message: loadError,
                        tone: .warning
                    )
                }
                if let saveMessage {
                    SettingsInfoCallout(
                        symbolName: "checkmark.circle",
                        message: saveMessage,
                        tone: .success
                    )
                }

                SettingsButtonRow {
                    SettingsButton(
                        isSaving ? String(localized: "Saving…", bundle: .module) : String(
                            localized: "Save vacation responder",
                            bundle: .module
                        ),
                        style: .primary
                    ) {
                        Task { await save() }
                    }
                    .disabled(isVacationBusy || !draft.canSave)
                    .accountPermissionPrompt(permissionBinding(for: .save)) { await save(afterGrant: true) }

                    SettingsButton(
                        isLoading ? String(localized: "Refreshing…", bundle: .module) : String(
                            localized: "Refresh",
                            bundle: .module
                        ),
                        style: .secondary
                    ) {
                        Task { await load(force: true) }
                    }
                    .disabled(isVacationBusy)

                    SettingsButton(
                        isResettingCounter ? String(localized: "Resetting…", bundle: .module) : String(
                            localized: "Reset counter",
                            bundle: .module
                        ),
                        style: .tertiary
                    ) {
                        Task { await resetCounter() }
                    }
                    .disabled(isVacationBusy || draft.id == nil)

                    SettingsButton(String(localized: "Disable", bundle: .module), style: .destructive) {
                        Task { await disable() }
                    }
                    .disabled(isVacationBusy || draft.id == nil)
                    .accountPermissionPrompt(permissionBinding(for: .disable)) { await disable(afterGrant: true) }
                }
            }
        }
    }
    #endif

    /// The missing permission for the button that asked for it, so only that row
    /// presents the prompt (see `SettingsGroup`).
    private func permissionBinding(for action: PendingAction) -> Binding<AccountPermissionRequiredError?> {
        Binding(
            get: { pendingAction == action ? permissionRequirement : nil },
            set: { permissionRequirement = $0 }
        )
    }

    private var features: AutoReplyFeatures { service.autoReplyFeatures }

    private var isVacationBusy: Bool {
        isLoading || isSaving || isResettingCounter
    }

    /// The Mac page already says this above the switch.
    private static let toggleSubtitle: String = {
        #if os(macOS)
        ""
        #else
        String(localized: "Reply to incoming messages while you're away.", bundle: .module)
        #endif
    }()

    private var toggleRow: some View {
        SettingsToggleRow(
            symbolName: "moon",
            title: String(localized: "Send automatic reply", bundle: .module),
            subtitle: Self.toggleSubtitle,
            isOn: $draft.isEnabled
        )
    }

    @ViewBuilder
    private func scheduleDateRow(symbolName: String, title: String, selection: Binding<Date>) -> some View {
        #if os(iOS)
        DatePicker(selection: selection, displayedComponents: [.date, .hourAndMinute]) {
            Text(title)
                .brevFont(.body)
                .foregroundStyle(theme.textPrimary.color)
        }
        #else
        macScheduleDateRow(symbolName: symbolName, title: title, selection: selection)
        #endif
    }

    private func macScheduleDateRow(symbolName: String, title: String, selection: Binding<Date>) -> some View {
        HStack(alignment: .center, spacing: BrevSpacing.md) {
            HStack(alignment: .firstTextBaseline, spacing: SettingsLayout.symbolSpacing) {
                SettingsSymbol(symbolName: symbolName)
                Text(title)
                    .brevFont(.body)
                    .foregroundStyle(theme.textPrimary.color)
            }
            Spacer(minLength: BrevSpacing.md)
            DatePicker(title, selection: selection, displayedComponents: [.date, .hourAndMinute])
                .labelsHidden()
        }
    }

    private var scheduleRows: some View {
        SettingsRowStack(spacing: BrevSpacing.sm) {
            #if os(macOS)
            if features.contains(.schedule) {
                SettingsToggleRow(
                    symbolName: "calendar",
                    title: String(localized: "Only between two dates", bundle: .module),
                    subtitle: "",
                    isOn: datesEnabledBinding
                )
                if draft.startsAt != nil {
                    scheduleDateRow(
                        symbolName: "arrow.right.to.line",
                        title: String(localized: "Active from", bundle: .module),
                        selection: startsAtBinding
                    )
                }
                if draft.endsAt != nil {
                    scheduleDateRow(
                        symbolName: "arrow.left.to.line",
                        title: String(localized: "Active until", bundle: .module),
                        selection: endsAtBinding
                    )
                }
                if draft.hasInvalidDates {
                    Text("End date must be after the start date.", bundle: .module)
                        .brevFont(.caption)
                        .foregroundStyle(theme.danger.color)
                }
            }
            #else
            if features.contains(.schedule) {
                scheduleDateRow(
                    symbolName: "calendar",
                    title: String(localized: "Active from", bundle: .module),
                    selection: startsAtBinding
                )
                scheduleDateRow(
                    symbolName: "calendar.badge.checkmark",
                    title: String(localized: "Active until", bundle: .module),
                    selection: endsAtBinding
                )
            }
            #endif
            if features.contains(.weekdayRecurrence) {
                SettingsToggleRow(
                    symbolName: "calendar.badge.clock",
                    title: String(localized: "Repeats on weekdays", bundle: .module),
                    subtitle: String(localized: "Send the auto-reply only on these weekdays.", bundle: .module),
                    isOn: recurrenceEnabledBinding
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
    }

    private var subjectRow: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xs) {
            Text("Subject", bundle: .module)
                .brevFont(.subheadline)
                .foregroundStyle(theme.textPrimary.color)
            TextField(
                String(localized: "Subject of the automatic reply", bundle: .module),
                text: $draft.subject
            )
            .textFieldStyle(.roundedBorder)
        }
    }

    private var messageRow: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xs) {
            Text("Reply message", bundle: .module)
                .brevFont(.subheadline)
                .foregroundStyle(theme.textPrimary.color)
            Text("Plain text. Leave a blank line between paragraphs.", bundle: .module)
                .brevFont(.caption)
                .foregroundStyle(theme.textSecondary.color)
            TextEditor(text: $draft.message)
                .frame(minHeight: 120)
            #if os(iOS)
                .scrollContentBackground(.hidden)
                .padding(BrevSpacing.xs)
                .settingsInlineSurface(cornerRadius: BrevRadius.sm)
            #else
                .settingsEditorSurface()
            #endif
            if draft.isEnabled, let validationError {
                Text(validationError)
                    .brevFont(.caption)
                    .foregroundStyle(theme.danger.color)
            }
        }
    }

    private var validationError: String? {
        #if os(macOS)
        // The dates carry their own error beside them.
        draft.canSave ? nil : draft.firstValidationError
        #else
        draft.firstValidationError
        #endif
    }

    private var excludedRecipientsRow: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xs) {
            Text("Skip these recipients (optional)", bundle: .module)
                .brevFont(.subheadline)
                .foregroundStyle(theme.textPrimary.color)
            Text("Comma-separated. The auto-reply won't be sent to these addresses.", bundle: .module)
                .brevFont(.caption)
                .foregroundStyle(theme.textSecondary.color)
            TextField("name@example.org, other@example.org", text: $draft.excludedRecipientsText)
                .textFieldStyle(.roundedBorder)
        }
    }

    // MARK: - Bindings

    #if os(macOS)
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
    #endif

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

    private var recurrenceEnabledBinding: Binding<Bool> {
        Binding(
            get: { draft.recurrenceEnabled },
            set: { draft.recurrenceEnabled = $0 }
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
            let sourceID = currentSourceID
            let fetched = try await service.vacationResponderSettings(for: sourceID)
            settings = fetched
            let selected = fetched.first
            draft = selected.map(VacationResponderDraftState.init(settings:)) ?? .empty
            savedDraft = draft
            lastLoadedAccountID = backend.account.id
            loadError = nil
        } catch {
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
            settings = settings
                .filter { $0.id != saved.id }
                + [saved]
            draft = VacationResponderDraftState(settings: saved)
            savedDraft = draft
            saveMessage = VacationResponderDraftState.savedMessage(isEnabled: saved.isEnabled)
            loadError = nil
        } catch {
            if !afterGrant, let requirement = AccountPermissionRetry.requirement(in: error) {
                pendingAction = .save
                permissionRequirement = requirement
                return
            }
            loadError = String(localized: "Couldn't save vacation responder: \(error.localizedDescription)", bundle: .module)
        }
    }

    private func disable(afterGrant: Bool = false) async {
        guard let id = draft.id else { return }
        do {
            try await service.deleteVacationResponder(id: id, sourceID: currentSourceID)
            settings = settings.filter { $0.id != id }
            draft = .empty
            savedDraft = .empty
            saveMessage = String(localized: "Vacation responder disabled.", bundle: .module)
        } catch {
            if !afterGrant, let requirement = AccountPermissionRetry.requirement(in: error) {
                pendingAction = .disable
                permissionRequirement = requirement
                return
            }
            loadError = String(localized: "Couldn't disable vacation responder: \(error.localizedDescription)", bundle: .module)
        }
    }

    private func resetCounter() async {
        guard let id = draft.id else { return }
        isResettingCounter = true
        defer { isResettingCounter = false }
        do {
            try await service.resetVacationResponderCounter(id: id, sourceID: currentSourceID)
            saveMessage = String(localized: "Counter reset. New replies will be sent to incoming messages.", bundle: .module)
        } catch {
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

    var canSave: Bool {
        !message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Whether the reply would stop before it starts.
    var hasInvalidDates: Bool {
        guard let startsAt, let endsAt else { return false }
        return endsAt < startsAt
    }

    var firstValidationError: String? {
        if message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return String(localized: "Add a message before saving.", bundle: .module)
        }
        if hasInvalidDates {
            return String(localized: "End date must be after the start date.", bundle: .module)
        }
        return nil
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
