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

/// Automatic replies while the user is away: a switch for each account whose
/// provider can send them. An account's own page has the same switch.
struct AutoReplySection: View {
    @State private var models: [AutoReplyModel]
    @State private var edited: AutoReplyModel?
    private let accounts: [BrevAccount]
    private let settingsStore: SettingsPersistenceStore
    private let now: () -> Date

    /// - Parameter service: What sets up replies for an account, or nil when its
    ///   provider does not let Brev do that.
    init(
        settingsStore: SettingsPersistenceStore,
        accounts: [BrevAccount],
        now: @escaping () -> Date = Date.init,
        service: @MainActor (BrevAccount.ID) -> (any AutoReplyManaging)?
    ) {
        self.settingsStore = settingsStore
        self.accounts = accounts
        self.now = now
        _models = State(initialValue: accounts.compactMap { account in
            service(account.id).map { AutoReplyModel(account: account, service: $0) }
        })
    }

    var body: some View {
        SectionScaffold(
            title: SettingsSubpage.autoReply.title,
            subtitle: String(
                localized: "Your mail provider answers new mail while you're away, even when Brev is closed.",
                bundle: .module
            )
        ) {
            SettingsGroup {
                if accounts.isEmpty {
                    SettingsEmptyRow(String(localized: "Add an account to set up automatic replies.", bundle: .module))
                }
                ForEach(accounts) { account in
                    if let model = models.first(where: { $0.id == account.id }) {
                        AutoReplyRow(model: model, title: account.emailAddress, showsBadge: true, now: now, edited: $edited)
                    } else {
                        SettingsRowLabel(
                            title: account.emailAddress,
                            subtitle: String(
                                localized: "Not available in Brev. Use the provider's website instead.", bundle: .module
                            ),
                            account: account
                        )
                    }
                }
            }
        }
        .autoReplyEditor($edited, settingsStore: settingsStore, now: now)
    }
}

extension View {
    /// Shows the editor of the automatic reply an ``AutoReplyRow`` on the page asks for.
    func autoReplyEditor(
        _ edited: Binding<AutoReplyModel?>,
        settingsStore: SettingsPersistenceStore,
        now: @escaping () -> Date = Date.init
    ) -> some View {
        settingsForm(item: edited) { model, isPushed in
            AutoReplyEditor(model: model, settingsStore: settingsStore, isPushed: isPushed, now: now) {
                edited.wrappedValue = nil
            }
        }
    }
}

/// Whether an account answers for the user, and for how long. The switch needs
/// a message first, so turning it on opens the editor.
struct AutoReplyRow: View {
    @Bindable var model: AutoReplyModel
    let title: String
    /// Draws the account's badge on macOS, in a list of accounts.
    var showsBadge = false
    var now: () -> Date = Date.init
    @Binding var edited: AutoReplyModel?

    private var isEditing: Bool { edited == model }

    var body: some View {
        SettingsItemRow(
            title: title,
            detail: status,
            onEdit: model.isLoaded ? { edited = model } : nil,
            leading: {
                #if os(macOS)
                if showsBadge { SettingsAccountBadge(account: model.account, diameter: SettingsLayout.symbolWidth) }
                #endif
            },
            trailing: {
                // Until the provider has answered, a switch would claim that no reply is sent.
                if model.isLoaded {
                    SettingsSwitch(
                        label: String(localized: "Automatic reply from \(model.account.emailAddress)", bundle: .module),
                        isOn: Binding(
                            get: { model.reply?.isActive(at: now()) ?? false },
                            set: { isOn in
                                if isOn { edited = model } else { Task { await model.turnOff() } }
                            }
                        )
                    )
                    .disabled(model.isBusy)
                }
            },
            menuItems: { EmptyView() }
        )
        // Not each time the page shows again: the switch would fade while the provider answers.
        .task { if !model.isLoaded { await model.load() } }
        // The editor asks by itself while it is open.
        .accountPermissionPrompt(Binding(
            get: { isEditing ? nil : model.permission }, set: { model.permission = $0 }
        )) { await model.retry() }
        if let problem = model.problem, !isEditing {
            BrevInlineStatus(
                message: problem,
                tone: .danger,
                actionTitle: model.isLoaded ? nil : String(localized: "Try Again", bundle: .module),
                onAction: model.isLoaded ? nil : { Task { await model.load() } },
                onDismiss: model.isLoaded ? { model.dismissProblem() } : nil,
                lineLimit: nil
            )
            .settingsStatusPlacement()
        }
    }

    private var status: String {
        guard model.isLoaded else {
            return model.isBusy ? String(localized: "Loading…", bundle: .module) : ""
        }
        return model.reply?.status(at: now()) ?? String(localized: "Off", bundle: .module)
    }
}

/// Writes the reply and says when it is sent.
struct AutoReplyEditor: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.locale) private var locale
    @Bindable private var model: AutoReplyModel
    @State private var draft: AutoReplyDraft
    private let settingsStore: SettingsPersistenceStore
    private let isPushed: Bool
    private let now: () -> Date
    private let isOn: Bool
    private let onClose: () -> Void

    init(
        model: AutoReplyModel,
        settingsStore: SettingsPersistenceStore,
        isPushed: Bool = false,
        now: @escaping () -> Date = Date.init,
        onClose: @escaping () -> Void
    ) {
        self.model = model
        self.settingsStore = settingsStore
        self.isPushed = isPushed
        self.now = now
        self.onClose = onClose
        isOn = model.reply?.isActive(at: now()) ?? false
        _draft = State(initialValue: AutoReplyDraft(reply: model.reply, now: now()))
    }

    private static let messageTitle = String(localized: "Message", bundle: .module)

    var body: some View {
        SettingsEditorFrame(
            title: String(localized: "Automatic Reply", bundle: .module),
            subtitle: model.account.emailAddress,
            systemImage: "airplane.departure",
            confirmTitle: isOn || model.isBusy ? nil : String(localized: "Turn On", bundle: .module),
            canSave: draft.canSave(at: now()),
            isSaving: model.isBusy,
            problem: model.problem,
            isPushed: isPushed,
            onCancel: {
                model.dismissProblem()
                onClose()
            },
            onSave: { Task { if await model.save(draft) { onClose() } } }
        ) {
            SettingsEditorField(Self.messageTitle) {
                SettingsEditorTextArea(label: Self.messageTitle, text: $draft.message)
            }
            if model.features.contains(.subject) {
                SettingsEditorField(String(localized: "Subject (optional)", bundle: .module)) {
                    SettingsEditorTextField(label: String(localized: "Subject", bundle: .module), text: $draft.subject)
                }
            }
            if model.features.contains(.schedule) {
                SettingsEditorField(String(localized: "When", bundle: .module), isGroup: true) { dates }
            }
        }
        .accountPermissionPrompt($model.permission) { if await model.retry() { onClose() } }
    }

    @ViewBuilder
    private var dates: some View {
        dateRow(String(localized: "Start on a date", bundle: .module), $draft.startsAt, inDays: 1)
        dateRow(String(localized: "End on a date", bundle: .module), $draft.endsAt, inDays: 7)
        if let problem = draft.dateProblem(at: now()) {
            Text(verbatim: problem)
                .brevFont(.callout)
                .foregroundStyle(theme.danger.color)
        } else if draft.endsAt == nil {
            Text("People get the reply until you turn it off.", bundle: .module)
                .brevFont(.callout)
                .foregroundStyle(theme.textSecondary.color)
        }
    }

    /// Without a date the reply starts at once, or goes on until it is turned off.
    private func dateRow(_ title: String, _ date: Binding<Date?>, inDays days: Int) -> some View {
        let isSet = Binding(
            get: { date.wrappedValue != nil },
            set: { date.wrappedValue = $0 ? AutoReplyDraft.morning(in: days, after: draft.startsAt ?? now()) : nil }
        )
        let picker = DatePicker(
            selection: Binding(get: { date.wrappedValue ?? now() }, set: { date.wrappedValue = $0 }),
            displayedComponents: [.date, .hourAndMinute]
        ) {
            Text(verbatim: title)
        }
        .environment(\.locale, settingsStore.clockLocale(for: locale))
        #if os(macOS)
        return HStack(spacing: BrevSpacing.md) {
            Toggle(isOn: isSet) { Text(verbatim: title).brevFont(.body, desktopSize: 13) }
                .toggleStyle(.checkbox)
            Spacer(minLength: 0)
            picker
                .datePickerStyle(.compact)
                .labelsHidden()
                .opacity(isSet.wrappedValue ? 1 : 0)
                .disabled(!isSet.wrappedValue)
                .accessibilityHidden(!isSet.wrappedValue)
        }
        #else
        return Group {
            Toggle(isOn: isSet) { Text(verbatim: title) }
                .tint(theme.accent.color)
            if isSet.wrappedValue { picker.labelsHidden() }
        }
        #endif
    }
}
