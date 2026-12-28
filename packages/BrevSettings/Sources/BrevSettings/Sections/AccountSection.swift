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
    @State private var isReviewingConflicts = false
    @State private var newService = NewAccountService()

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
    }

    private var mailboxes: [Mailbox] { model.mailboxes(of: account.id) }

    var body: some View {
        if let sourceModel {
            page
                .modifier(PIMSourceForms(model: sourceModel, connection: $newService.form))
                .modifier(PIMGoogleAccessQuestion(kind: $newService.googleKind) { kind, editing in
                    connectGoogle(kind, editing: editing, with: sourceModel)
                })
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
                conflictsGroup
                AccountUsesGroup(account: account, model: model, sourceModel: sourceModel, newService: $newService)
                mailboxesGroup
                ownChoicesGroup
                leaveGroup
            }
        }
        .task(id: account.id) { await model.load() }
        .onAppear {
            // A page opened from this one may have changed either.
            signatures = settingsStore.signatureSettings()
            syncSettings = settingsStore.accountMailboxSyncSettings()
        }
        .sheet(isPresented: $isReviewingConflicts) { conflictReview }
        .confirmationDialog(
            String(localized: "Sign out of this account?", bundle: .module),
            isPresented: isAsking(.signOut)
        ) {
            Button(String(localized: "Sign out of \(account.emailAddress)", bundle: .module), role: .destructive) {
                model.signOut(account)
            }
            Button(String(localized: "Cancel", bundle: .module), role: .cancel) {}
        } message: {
            Text(verbatim: AccountsSectionPresentation.signOutMessage(consequences))
        }
        .confirmationDialog(
            String(localized: "Remove this account?", bundle: .module),
            isPresented: isAsking(.remove)
        ) {
            removalButtons
        } message: {
            // No accessibility label: VoiceOver must read what will be lost.
            Text(verbatim: AccountsSectionPresentation.removalMessage(consequences))
        }
    }

    /// Runs Google's sign-in for one more service.
    private func connectGoogle(_ kind: PIMSourceKind, editing: Bool, with sourceModel: PIMSourceSettingsModel) {
        newService.connectingKind = kind
        Task {
            await sourceModel.enableGoogleFeature(accountID: account.id, kind: kind, allowEditing: editing)
            newService.connectingKind = nil
        }
    }

    // MARK: - Mailboxes

    /// Only for an account with several mailboxes, or one whose mailboxes did not load.
    @ViewBuilder
    private var mailboxesGroup: some View {
        let title = String(localized: "Mailboxes", bundle: .module)
        if model.isLoadingMailboxes(of: account.id) {
            SettingsGroup(title: title) {
                HStack(spacing: BrevSpacing.sm) {
                    ProgressView().controlSize(.small).tint(theme.accent.color)
                    Text("Loading mailboxes…", bundle: .module)
                        .settingsListTitle()
                        .foregroundStyle(theme.textSecondary.color)
                }
            }
        } else if let error = model.mailboxErrors[account.id] {
            SettingsGroup(title: title) {
                SettingsInfoCallout(symbolName: "exclamationmark.triangle", message: error, tone: .warning)
            }
        } else if mailboxes.count > 1 {
            SettingsGroup(
                title: title,
                subtitle: String(
                    localized: "Choose which mailboxes appear in Mail. At least one stays on.",
                    bundle: .module
                )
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
            if model.backend(account.id)?.extensionService(AutoReplyManaging.self) != nil {
                SettingsNavigationRow(SettingsSubpage.autoReply(nil).title, to: .autoReply(account.id))
            }
            SettingsPickerRow(
                title: settingsText(
                    mac: StorageSection.retentionTitle,
                    phone: String(localized: "Keep mail", bundle: .module)
                ),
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
                Text(verbatim: settingsLikeAll(syncSettings.offlineRetentionPolicy.displayName))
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

    // MARK: - Conflicts

    @ViewBuilder
    private var conflictsGroup: some View {
        if let title = ConflictReviewPresentation.reviewButtonTitle(
            conflictCount: model.conflicts[account.id]?.count ?? 0
        ) {
            SettingsGroup {
                SettingsInfoCallout(
                    symbolName: "exclamationmark.triangle",
                    message: String(
                        localized: "Some changes you made offline did not reach the server.",
                        bundle: .module
                    ),
                    tone: .warning
                )
                SettingsButton(title) { isReviewingConflicts = true }
                    .accessibilityHint(String(localized: "Opens the list of sync conflicts.", bundle: .module))
            }
        }
    }

    private var conflictReview: some View {
        ConflictReviewSheet(
            conflicts: Binding(
                get: { model.conflicts[account.id] ?? [] },
                set: { model.conflicts[account.id] = $0 }
            ),
            onDismissConflict: { await model.dismissConflict($0, of: account) },
            onDismissAll: { await model.dismissAllConflicts(of: account) },
            onRetryConflict: { await model.retryConflict($0, of: account) },
            onRetryAll: { await model.retrySync(of: account) }
        )
    }

    // MARK: - Leaving

    private var leaveGroup: some View {
        SettingsGroup {
            SettingsValueRow(
                title: String(localized: "Account type", bundle: .module),
                value: account.backendDisplayName
            )
            SettingsButtonRow {
                if account.id != model.currentAccountID {
                    SettingsButton(String(localized: "Make default account", bundle: .module)) {
                        model.setDefault(account)
                    }
                }
                SettingsButton(
                    model.leavingAccountIDs.contains(account.id)
                        ? String(localized: "Signing out…", bundle: .module)
                        : String(localized: "Sign out", bundle: .module)
                ) {
                    ask(.signOut)
                }
                SettingsButton(String(localized: "Remove account", bundle: .module), style: .destructive) {
                    ask(.remove)
                }
            }
            .disabled(model.isBusy)
        }
    }

    @ViewBuilder
    private var removalButtons: some View {
        if consequences.linkedSources.isEmpty {
            Button(String(localized: "Remove \(account.emailAddress)", bundle: .module), role: .destructive) {
                model.remove(account, deletingCachedData: false)
            }
        } else {
            Button(String(localized: "Remove, keep cached copies", bundle: .module)) {
                model.remove(account, deletingCachedData: false)
            }
            Button(String(localized: "Remove and delete cached data", bundle: .module), role: .destructive) {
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

/// The service someone is switching on for an account that did not have it.
private struct NewAccountService {
    /// Waits for an answer about editing before Google's sign-in.
    var googleKind: PIMSourceKind?
    /// Google's sign-in and the first sync are running.
    var connectingKind: PIMSourceKind?
    /// Waits for a server and a password.
    var form: PIMSourceConnection?

    func isConnecting(_ kind: PIMSourceKind) -> Bool {
        googleKind == kind || connectingKind == kind || form?.kind == kind
    }
}

/// Shows one mailbox in Mail or hides it.
private struct AccountMailboxToggle: View {
    let mailbox: Mailbox
    let account: BrevAccount
    let model: AccountsSettingsModel
    /// Stands in for the mailbox's own name when the account has only one.
    var title: String?

    var body: some View {
        let row = model.mailboxRow(mailbox, of: account)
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
        if !model.knowsEveryMailbox, !model.isLoading {
            return String(localized: "Can be changed when all your accounts are connected.", bundle: .module)
        }
        return title == nil && !mailbox.displayName.isEmpty ? mailbox.email : ""
    }
}

/// The switches for what an account is used for. Switching a service on for the
/// first time connects it.
private struct AccountUsesGroup: View {
    let account: BrevAccount
    let model: AccountsSettingsModel
    let sourceModel: PIMSourceSettingsModel?
    @Binding var newService: NewAccountService

    var body: some View {
        let mailboxes = model.mailboxes(of: account.id)
        if mailboxes.count == 1 || sourceModel != nil {
            SettingsGroup(title: String(localized: "Used for", bundle: .module)) {
                if mailboxes.count == 1, let mailbox = mailboxes.first {
                    AccountMailboxToggle(
                        mailbox: mailbox,
                        account: account,
                        model: model,
                        title: String(localized: "Mail", bundle: .module)
                    )
                }
                if let sourceModel { serviceRows(sourceModel) }
            }
        }
    }

    @ViewBuilder
    private func serviceRows(_ sourceModel: PIMSourceSettingsModel) -> some View {
        let sources = sourceModel.sources.filter { $0.linkedAccountID == account.id }
        ForEach(PIMSourceKind.allCases, id: \.self) { kind in
            if let source = sources.first(where: { $0.kind == kind }) {
                connectedRow(source, sourceModel)
            } else {
                newRow(kind, sourceModel)
            }
        }
        if !sources.isEmpty {
            SettingsNavigationRow(
                String(localized: "Choose calendars and lists", bundle: .module),
                to: .otherSources
            )
        }
        // The form shows its own errors.
        if let error = sourceModel.lastError, newService.form == nil {
            SettingsInfoCallout(symbolName: "exclamationmark.triangle", message: error, tone: .warning)
        }
    }

    @ViewBuilder
    private func connectedRow(_ source: PIMSource, _ sourceModel: PIMSourceSettingsModel) -> some View {
        let row = PIMSourceRowPresentation(source: source)
        let isWell = source.status == .ready || source.status == .syncing
        if row.canToggleSync {
            SettingsToggleRow(
                title: source.kind.settingsTitle,
                subtitle: isWell ? "" : row.statusDetail ?? row.statusTitle,
                isOn: Binding(
                    get: { source.syncEnabled },
                    set: { isOn in Task { await sourceModel.setSyncEnabled(isOn, for: source.id) } }
                ),
                isEnabled: sourceModel.pendingSourceID != source.id
            )
        } else {
            let label = SettingsRowLabel(title: source.kind.settingsTitle, subtitle: row.statusDetail ?? row.statusTitle)
            #if os(iOS)
            label
            if row.canReconnect { reconnectButton(row, sourceModel) }
            #else
            HStack(spacing: BrevSpacing.sm) {
                label.frame(maxWidth: .infinity, alignment: .leading)
                if row.canReconnect { reconnectButton(row, sourceModel) }
            }
            #endif
        }
    }

    private func reconnectButton(
        _ row: PIMSourceRowPresentation,
        _ sourceModel: PIMSourceSettingsModel
    ) -> some View {
        SettingsButton(row.reconnectTitle) { Task { await sourceModel.reconnect(row.id) } }
            .disabled(sourceModel.pendingSourceID == row.id || sourceModel.pendingGoogleAccountID != nil)
    }

    private func newRow(_ kind: PIMSourceKind, _ sourceModel: PIMSourceSettingsModel) -> some View {
        SettingsToggleRow(
            title: kind.settingsTitle,
            subtitle: newService.connectingKind == kind ? String(localized: "Connecting…", bundle: .module) : "",
            isOn: Binding(
                // Stays on while the question or the form is open, and goes back if it is cancelled.
                get: { newService.isConnecting(kind) },
                set: { isOn in
                    guard isOn else { return }
                    // Google grants its services through the mail account's own sign-in.
                    if sourceModel.canEnableGoogleFeatures,
                       account.backendIdentifier == BrevAccount.gmailAPIBackendIdentifier {
                        newService.googleKind = kind
                    } else {
                        newService.form = PIMSourceConnection(account: account, kind: kind)
                    }
                }
            ),
            isEnabled: newService.connectingKind == nil && !sourceModel.isConnecting
        )
    }
}
