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
import BrevCalendar
import BrevDesign
import BrevThemes
import SwiftUI

/// Everything about one account: what it is used for, its signature, automatic
/// reply and stored mail, and the way out of it.
struct AccountSection: View {
    @Environment(\.brevTheme) private var theme
    let account: BrevAccount
    let model: AccountsSettingsModel
    /// Calendar, contact and task sources. Nil in sessions without them.
    let sourceModel: PIMSourceSettingsModel?

    private let settingsStore: SettingsPersistenceStore
    @State private var signatures: SignatureSettings
    @State private var syncSettings: AccountMailboxSyncSettings
    @State private var question: Question?
    @State private var consequences = AccountLeavingConsequences()
    @State private var connecting = PIMServiceConnecting()
    /// Nil when the provider does not let Brev set up automatic replies.
    @State private var autoReply: AutoReplyModel?
    @State private var editedReply: AutoReplyModel?
    /// Nil until the account has told how its mail is doing.
    @State private var mailStatus: AccountMailStatus?

    /// What Brev asks before the account goes.
    private enum Question { case signOut, remove }

    init(
        account: BrevAccount,
        model: AccountsSettingsModel,
        sourceModel: PIMSourceSettingsModel? = nil,
        settingsStore: SettingsPersistenceStore = .standard
    ) {
        self.account = account
        self.model = model
        self.sourceModel = sourceModel
        self.settingsStore = settingsStore
        _signatures = State(initialValue: settingsStore.signatureSettings())
        _syncSettings = State(initialValue: settingsStore.accountMailboxSyncSettings())
        _autoReply = State(initialValue: model.backend(account.id)?.extensionService(AutoReplyManaging.self).map {
            AutoReplyModel(account: account, service: $0)
        })
    }

    private var mailboxes: [Mailbox] { model.mailboxes(of: account.id) }

    var body: some View {
        if let sourceModel {
            page
                .connectsPIMServices($connecting.request, with: sourceModel)
                .loadsPIMSources(sourceModel)
        } else {
            page
        }
    }

    // Dialogs and sheets hang off the page, never off a group (see `SettingsGroup`).
    private var page: some View {
        SectionScaffold(
            title: AccountsSectionPresentation.title(for: account),
            subtitle: account.displayName.isEmpty ? nil : account.emailAddress
        ) {
            SettingsGroupStack {
                failedChangesGroup
                if let mailStatus, !mailStatus.isEmpty {
                    AccountMailStatusGroup(status: mailStatus) {
                        await model.refreshMail(of: account)
                        self.mailStatus = await model.mailStatus(of: account)
                    }
                }
                AccountUsesGroup(account: account, model: model, sourceModel: sourceModel, connecting: $connecting)
                mailboxesGroup
                ownChoicesGroup
                leaveGroup
            }
        }
        .task(id: account.id) { await model.load() }
        .task(id: account.id) {
            // Follows along while the page is open.
            while !Task.isCancelled {
                mailStatus = await model.mailStatus(of: account)
                try? await Task.sleep(for: .seconds(2))
            }
        }
        .autoReplyEditor($editedReply, settingsStore: settingsStore)
        .onAppear {
            // A page opened from this one may have changed either.
            signatures = settingsStore.signatureSettings()
            syncSettings = settingsStore.accountMailboxSyncSettings()
        }
        .confirmationDialog(
            String(localized: "Sign out of \(account.emailAddress)?", bundle: .module),
            isPresented: isAsking(.signOut),
            titleVisibility: .visible
        ) {
            Button(String(localized: "Sign Out", bundle: .module), role: .destructive) { model.signOut(account) }
            Button(String(localized: "Cancel", bundle: .module), role: .cancel) {}
        } message: {
            Text(verbatim: AccountsSectionPresentation.signOutMessage(consequences))
        }
        .confirmationDialog(
            String(localized: "Remove \(account.emailAddress)?", bundle: .module),
            isPresented: isAsking(.remove),
            titleVisibility: .visible
        ) {
            removalButtons
        } message: {
            // No accessibility label: VoiceOver must read what will be lost.
            Text(verbatim: AccountsSectionPresentation.removalMessage(consequences))
        }
    }

    // MARK: - Mailboxes

    /// Only for an account with several mailboxes, or one whose mailboxes did not load.
    @ViewBuilder
    private var mailboxesGroup: some View {
        let title = String(localized: "Mailboxes", bundle: .module)
        if model.isLoadingMailboxes(of: account.id) {
            SettingsGroup(title: title) {
                SettingsProgressRow(String(localized: "Loading mailboxes…", bundle: .module))
            }
        } else if let error = model.mailboxErrors[account.id] {
            SettingsGroup(title: title) {
                BrevInlineStatus(
                    message: AccountsSectionPresentation.mailboxProblem(error),
                    tone: .warning,
                    actionTitle: String(localized: "Try Again", bundle: .module),
                    onAction: { Task { await model.load() } },
                    lineLimit: nil
                )
                .settingsStatusPlacement()
            }
        } else if mailboxes.count > 1 {
            SettingsGroup(
                title: title,
                subtitle: model.knowsEveryMailbox || model.isLoading
                    ? String(localized: "Choose which mailboxes appear in Mail. At least one stays on.", bundle: .module)
                    : AccountMailboxToggle.lockedNote
            ) {
                ForEach(mailboxes) { AccountMailboxToggle(mailbox: $0, account: account, model: model) }
                defaultMailboxPicker
            }
        }
    }

    private var defaultMailboxPicker: some View {
        let choices = model.defaultMailboxChoices(of: account)
        return SettingsPickerRow(
            title: String(localized: "Default mailbox", bundle: .module),
            subtitle: String(localized: "Brev opens the default mailbox first.", bundle: .module),
            selection: Binding(
                get: { choices.first(where: \.isSelected)?.mailboxID },
                set: { if let id = $0 { model.setDefaultMailbox(id: id, of: account) } }
            )
        ) {
            // The default can be a mailbox of another account.
            if !choices.contains(where: \.isSelected) {
                Text("Another account", bundle: .module).tag(String?.none)
            }
            ForEach(choices, id: \.mailboxID) { Text(verbatim: $0.title).tag(Optional($0.mailboxID)) }
        }
        .disabled(!model.knowsEveryMailbox)
    }

    // MARK: - The account's own choices

    private var ownChoicesGroup: some View {
        SettingsGroup(
            title: String(localized: "This account", bundle: .module),
            subtitle: settingsPhoneNote(StorageSection.retentionNote)
        ) {
            SettingsPickerRow(
                title: String(localized: "Signature", bundle: .module),
                selection: Binding(
                    get: { signatures.defaultSignatureID(forAccountID: account.id) },
                    set: { id in
                        signatures.setDefaultSignature(signatureID: id, forAccountID: account.id)
                        settingsStore.save(signatures)
                    }
                )
            ) {
                Text("No signature", bundle: .module).tag(String?.none)
                ForEach(signatures.signatures.filter(\.isEnabled)) { signature in
                    Text(signature.name.isEmpty ? String(localized: "Signature", bundle: .module) : signature.name)
                        .tag(Optional(signature.id))
                }
            }
            if let autoReply {
                AutoReplyRow(model: autoReply, title: SettingsSubpage.autoReply.title, edited: $editedReply)
            }
            SettingsPickerRow(
                title: StorageSection.retentionTitle,
                subtitle: StorageSection.retentionNote,
                selection: Binding(
                    get: { syncSettings.accountRetention?[account.id] },
                    set: { policy in
                        syncSettings = settingsStore.accountMailboxSyncSettings()
                        syncSettings.setRetentionPolicy(policy, forAccountID: account.id)
                        settingsStore.save(syncSettings)
                        NotificationCenter.default.post(name: .brevMailboxSyncSettingsDidChange, object: nil)
                    }
                )
            ) {
                Text("Default (\(syncSettings.offlineRetentionPolicy.displayName))", bundle: .module)
                    .tag(OfflineRetentionPolicy?.none)
                ForEach(OfflineRetentionPolicy.allCases) { Text($0.displayName).tag(Optional($0)) }
            }
            SettingsNavigationRow(
                SettingsSubpage.folders(nil).title,
                subtitle: String(localized: "Show, hide and keep single folders", bundle: .module),
                to: .folders(account.id)
            )
        }
    }

    // MARK: - Changes the server refused

    @ViewBuilder
    private var failedChangesGroup: some View {
        if let summary = FailedChangesSection.summary(count: model.conflicts[account.id]?.count ?? 0) {
            SettingsGroup {
                SettingsNavigationRow(to: .failedChanges(account.id)) {
                    HStack(alignment: .firstTextBaseline, spacing: SettingsLayout.symbolSpacing) {
                        SettingsSymbol(symbolName: "exclamationmark.triangle", color: theme.warning)
                        Text(verbatim: summary)
                            .brevFont(.body, desktopSize: SettingsLayout.rowTitleSize)
                            .foregroundStyle(theme.textPrimary.color)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    // MARK: - Leaving

    private var leaveGroup: some View {
        SettingsListGroup {
            SettingsValueRow(
                title: String(localized: "Account type", bundle: .module),
                value: account.backendDisplayName
            )
        } actions: {
            if account.id != model.currentAccountID {
                SettingsButton(String(localized: "Make Default Account", bundle: .module)) {
                    model.setDefault(account)
                }
            }
            SettingsButton(
                model.leavingAccountIDs.contains(account.id)
                    ? String(localized: "Signing out…", bundle: .module)
                    : AccountsSectionPresentation.signOutTitle
            ) {
                ask(.signOut)
            }
            SettingsButtonSpacer()
            SettingsButton(AccountsSectionPresentation.removeTitle, style: settingsDestructiveStyle) {
                ask(.remove)
            }
        }
        .disabled(model.isBusy)
    }

    @ViewBuilder
    private var removalButtons: some View {
        if consequences.linkedSources.isEmpty {
            Button(String(localized: "Remove", bundle: .module), role: .destructive) {
                model.remove(account, deletingCachedData: false)
            }
        } else {
            Button(String(localized: "Remove and Keep a Copy", bundle: .module)) {
                model.remove(account, deletingCachedData: false)
            }
            Button(String(localized: "Remove and Delete the Copy", bundle: .module), role: .destructive) {
                model.remove(account, deletingCachedData: true)
            }
        }
        Button(String(localized: "Cancel", bundle: .module), role: .cancel) {}
    }

    /// Counts what only this device has, then asks.
    private func ask(_ question: Question) {
        Task {
            consequences = await model.consequencesOfLeaving(account)
            self.question = question
        }
    }

    private func isAsking(_ question: Question) -> Binding<Bool> {
        Binding(get: { self.question == question }, set: { if !$0 { self.question = nil } })
    }
}

/// Shows one mailbox in Mail or hides it.
private struct AccountMailboxToggle: View {
    let mailbox: Mailbox
    let account: BrevAccount
    let model: AccountsSettingsModel
    /// Stands in for the mailbox's own name when the account has only one.
    var title: String?

    /// Why the switches can't be used. With several mailboxes the group says it once.
    static let lockedNote = String(
        localized: "Can be changed when all your accounts are connected.", bundle: .module
    )

    var body: some View {
        let row = model.mailboxRow(mailbox, of: account)
        if let title, row.isEnabled, !row.canToggle, model.knowsEveryMailbox {
            // The only mailbox there is always shows.
            SettingsValueRow(title: title, value: settingsOnOff(true))
        } else {
            toggle(row)
        }
    }

    private func toggle(_ row: AccountMailboxRowPresentation) -> some View {
        SettingsToggleRow(
            title: title ?? AccountMailboxSelectionPresentation.title(of: mailbox),
            subtitle: subtitle,
            isOn: Binding(
                get: { row.isEnabled },
                set: { model.setMailbox(mailbox, of: account, isShown: $0) }
            ),
            isEnabled: row.canToggle && model.knowsEveryMailbox
        )
        .accessibilityLabel(String(localized: "Show \(mailbox.email) in Mail", bundle: .module))
    }

    private var subtitle: String {
        guard title == nil else {
            return model.knowsEveryMailbox || model.isLoading ? "" : Self.lockedNote
        }
        return mailbox.displayName.isEmpty ? "" : mailbox.email
    }
}

/// What an account is used for: its mail, and the calendar, contacts and tasks
/// it has or can get.
private struct AccountUsesGroup: View {
    let account: BrevAccount
    let model: AccountsSettingsModel
    let sourceModel: PIMSourceSettingsModel?
    @Binding var connecting: PIMServiceConnecting

    var body: some View {
        let mailboxes = model.mailboxes(of: account.id)
        let services = sourceModel?.services(for: account) ?? []
        if mailboxes.count == 1 || !services.isEmpty {
            SettingsGroup(title: String(localized: "Used for", bundle: .module)) {
                if mailboxes.count == 1, let mailbox = mailboxes.first {
                    AccountMailboxToggle(
                        mailbox: mailbox,
                        account: account,
                        model: model,
                        title: String(localized: "Mail", bundle: .module)
                    )
                }
                if let sourceModel {
                    ForEach(services) {
                        AccountServiceRow(account: account, item: $0, model: sourceModel, connecting: $connecting)
                    }
                    // The form shows its own errors.
                    if let error = sourceModel.lastError, connecting.request == nil {
                        BrevInlineStatus(
                            message: error, tone: .warning, onDismiss: { sourceModel.dismissError() }, lineLimit: nil
                        )
                        .settingsStatusPlacement()
                    }
                }
            }
        }
    }
}
