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

// MARK: - Presentation

enum FetchSchedulePresentation {
    /// Summary shown beneath the interval picker in the fetch group.
    static func intervalSubtitle(_ interval: FetchInterval) -> String {
        switch interval {
        case .manual:
            #if os(macOS)
            return String(
                localized: "No scheduled checks. New mail can still arrive when the server announces it.",
                bundle: .module
            )
            #else
            return String(localized: "Only check when you pull to refresh or press Get Mail.", bundle: .module)
            #endif
        default:
            return interval.subtitle
        }
    }
}

enum AccountsSectionPresentation {
    static let signOutTitle = String(localized: "signOut.action", defaultValue: "Sign Out…", bundle: .module)
    static let removeTitle = String(localized: "Remove Account…", bundle: .module)

    /// Human name first; the address only when the account has no display name.
    static func title(for account: BrevAccount) -> String {
        account.displayName.isEmpty ? account.emailAddress : account.displayName
    }

    /// The line under the name: the address, unless the name already is it, and what the account is used for.
    static func detail(for account: BrevAccount, sources: [PIMSource]) -> String {
        let kinds = Set(sources.filter { $0.linkedAccountID == account.id && $0.syncEnabled }.map(\.kind))
        let uses = [String(localized: "Mail", bundle: .module)]
            + PIMSourceKind.allCases.filter(kinds.contains).map(\.serviceTitle)
        let parts = account.displayName.isEmpty ? [] : [account.emailAddress]
        return (parts + [uses.joined(separator: ", ")]).joined(separator: " · ")
    }

    /// Why an account's mailboxes are missing.
    static func mailboxProblem(_ reason: String) -> String {
        String(localized: "Couldn't load the mailboxes. \(reason)", bundle: .module)
    }

    /// Removal-dialog copy. Lists linked PIM sources so the user sees what
    /// is removed with the account; the empty case keeps the historical
    /// single-line message (ADR-0072). Both end with what only this device has.
    static func removalMessage(_ consequences: AccountLeavingConsequences) -> String {
        guard !consequences.linkedSources.isEmpty else {
            return message(
                String(
                    localized: "Brev removes this account. Text from attachments can remain in search. To clear it first, go to Storage. Nothing is deleted from the server.",
                    bundle: .module
                ),
                consequences
            )
        }
        let names = consequences.linkedSources.map(\.kind.serviceTitle).formatted(.list(type: .and))
        return message(
            String(
                localized: "Brev removes this account. Text from attachments can remain in search. To clear it first, go to Storage. Nothing is deleted from the server. The account also has \(names). A copy you keep on this device stays readable but is no longer updated.",
                bundle: .module
            ),
            consequences
        )
    }

    /// Sign-out keeps the readable caches of linked sources.
    static func signOutMessage(_ consequences: AccountLeavingConsequences) -> String {
        var notice = String(localized: "You will need to sign in again to read this account's mail in Brev.", bundle: .module)
        if !consequences.linkedSources.isEmpty {
            notice += " " + String(
                localized: "Linked calendars, contacts and tasks stay on this device as read-only copies.",
                bundle: .module
            )
        }
        return message(notice, consequences)
    }

    /// Both dialogs revoke Brev's access at Google for a Google account, and Google then ends it for every
    /// Brev app the account is signed in to.
    private static func message(_ message: String, _ consequences: AccountLeavingConsequences) -> String {
        guard consequences.affectsOtherDevices else { return consequences.unsyncedChanges.appended(to: message) }
        let notice = String(
            localized: "If you use Brev with this Google account on other devices, you may need to sign in again there.",
            bundle: .module
        )
        return consequences.unsyncedChanges.appended(to: "\(message) \(notice)")
    }
}

/// What someone loses by signing out of an account or removing it, for the question Brev asks first.
struct AccountLeavingConsequences {
    var linkedSources: [PIMSource] = []
    /// Whether Brev may be signed out of the account on other devices too.
    var affectsOtherDevices = false
    var unsyncedChanges = AccountUnsyncedChanges()
}

/// What only this device has for an account. Removing the account or signing out deletes it.
struct AccountUnsyncedChanges: Equatable, Sendable {
    /// Drafts and queued mail changes. `nil` when the account is not running, so Brev
    /// cannot count them.
    var mail: Int? = 0
    /// Queued calendar, contact and task changes in the sources linked to the account.
    var linkedSources = 0

    @MainActor
    static func load(
        backend: (any MailBackend)?,
        linkedSources: [PIMSource],
        linkedSourceCount: ([PIMSource.ID]) async -> Int
    ) async -> AccountUnsyncedChanges {
        await AccountUnsyncedChanges(
            mail: backend?.unsyncedChangeCount(),
            linkedSources: linkedSourceCount(linkedSources.map(\.id))
        )
    }

    func appended(to message: String) -> String {
        var sentences = [message]
        if let mail {
            if mail > 0 {
                sentences.append(String(
                    localized: "\(mail) mail drafts and changes exist only on this device and will be lost.",
                    bundle: .module
                ))
            }
        } else {
            sentences.append(String(
                localized: "Brev can't count this account's unsynced mail right now. Drafts and changes that exist only on this device will be lost.",
                bundle: .module
            ))
        }
        if linkedSources > 0 {
            sentences.append(String(
                localized: "\(linkedSources) unsynced calendar, contact and task changes will be lost.",
                bundle: .module
            ))
        }
        return sentences.joined(separator: " ")
    }
}

struct AccountMailboxRowPresentation: Equatable {
    let isEnabled: Bool
    /// False for the last mailbox that is on. At least one stays.
    let canToggle: Bool
    let isDefault: Bool
}

/// A mailbox that can be the default of an account.
struct AccountDefaultMailboxChoice: Equatable {
    let mailboxID: String
    let title: String
    let isSelected: Bool
}

enum AccountMailboxSelectionPresentation {
    /// Enabled mailboxes of one account as a pick-one list. A disabled mailbox
    /// can never be the default, so it is absent.
    static func defaultChoices(
        accountID: BrevAccount.ID,
        mailboxes: [Mailbox],
        availableSourceIDs: [MailSourceID],
        preferences: MailboxSourcePreferences
    ) -> [AccountDefaultMailboxChoice] {
        mailboxes.compactMap { mailbox in
            let sourceID = MailSourceID(accountID: accountID, mailboxID: mailbox.id)
            let row = Self.row(sourceID: sourceID, availableSourceIDs: availableSourceIDs, preferences: preferences)
            guard row.isEnabled else { return nil }
            return AccountDefaultMailboxChoice(
                mailboxID: mailbox.id,
                title: title(of: mailbox),
                isSelected: row.isDefault
            )
        }
    }

    static func row(
        sourceID: MailSourceID,
        availableSourceIDs: [MailSourceID],
        preferences: MailboxSourcePreferences
    ) -> AccountMailboxRowPresentation {
        let enabled = MailboxSourcePreferencesPolicy.enabledSourceIDs(
            availableSourceIDs: availableSourceIDs,
            preferences: preferences
        )
        let isEnabled = enabled.contains(sourceID)
        return AccountMailboxRowPresentation(
            isEnabled: isEnabled,
            canToggle: !isEnabled || enabled.count > 1,
            isDefault: sourceID == MailboxSourcePreferencesPolicy.defaultSourceID(
                availableSourceIDs: availableSourceIDs,
                preferences: preferences
            )
        )
    }

    static func title(of mailbox: Mailbox) -> String {
        mailbox.displayName.isEmpty ? mailbox.email : mailbox.displayName
    }
}

// MARK: - Page

/// The accounts Brev is signed in to, each a row that opens its own page, and
/// how often all of them look for new mail.
struct AccountsSection: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let model: AccountsSettingsModel
    /// Calendar, contact and task sources. Nil in sessions without them.
    let sourceModel: PIMSourceSettingsModel?

    private let settingsStore: SettingsPersistenceStore
    private let restoredStore: PendingRestoredAccountsStore
    @State private var restoredEntries: [AccountBackupEntry] = []
    @State private var connecting = PIMServiceConnecting()
    @State private var fetchSettings: FetchScheduleSettings
    @State private var gmailInstantPushEnabled: Bool

    init(
        model: AccountsSettingsModel,
        sourceModel: PIMSourceSettingsModel? = nil,
        settingsStore: SettingsPersistenceStore = .standard,
        restoredStore: PendingRestoredAccountsStore = .init()
    ) {
        self.model = model
        self.sourceModel = sourceModel
        self.settingsStore = settingsStore
        self.restoredStore = restoredStore
        _fetchSettings = State(initialValue: settingsStore.fetchScheduleSettings())
        _gmailInstantPushEnabled = State(initialValue: GmailInstantPushPreference.isEnabled(in: settingsStore.defaults))
    }

    var body: some View {
        if let sourceModel {
            page
                .connectsPIMServices($connecting.request, with: sourceModel)
                .loadsPIMSources(sourceModel)
        } else {
            page
        }
    }

    private var page: some View {
        SectionScaffold(title: SettingsPage.accounts.title) {
            SettingsGroupStack {
                accountsGroup
                restoredAccountsGroup
                otherServersGroup
                newMailGroup
            }
        }
        .task(id: model.accounts.map(\.id)) { await model.load() }
        .task { restoredEntries = restoredStore.entries() }
        // Dedicated store notification — a blanket UserDefaults observer
        // would re-decode the pending list on every unrelated defaults write.
        .onReceive(NotificationCenter.default.publisher(for: .brevPendingRestoredAccountsDidChange)) { _ in
            restoredEntries = restoredStore.entries()
        }
    }

    // MARK: - Accounts

    private var accountsGroup: some View {
        SettingsListGroup { accountRows } actions: { addAccountButton }
    }

    @ViewBuilder
    private var accountRows: some View {
        if model.accounts.isEmpty {
            SettingsEmptyRow(String(localized: "Add an account to read your mail here.", bundle: .module))
        } else {
            ForEach(model.accounts) { account in
                SettingsNavigationRow(value: isDefault(account) ? Self.defaultTag : "", to: .account(account.id)) {
                    accountLabel(account)
                }
            }
        }
    }

    private static let defaultTag = String(localized: "Default", bundle: .module)

    /// One account needs no tag to tell it apart from the others.
    private func isDefault(_ account: BrevAccount) -> Bool {
        model.accounts.count > 1 && account.id == model.currentAccountID
    }

    private func accountLabel(_ account: BrevAccount) -> some View {
        HStack(spacing: BrevSpacing.md) {
            // At accessibility sizes the badge would squeeze the address into a column.
            if !dynamicTypeSize.isAccessibilitySize {
                SettingsAccountBadge(account: account, diameter: Self.badgeDiameter)
            }
            VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                Text(verbatim: AccountsSectionPresentation.title(for: account))
                    .brevFont(.body, desktopSize: SettingsLayout.rowTitleSize)
                    .foregroundStyle(theme.textPrimary.color)
                Text(verbatim: AccountsSectionPresentation.detail(for: account, sources: sourceModel?.sources ?? []))
                    .brevFont(.callout)
                    .foregroundStyle(theme.textSecondary.color)
                if let failed = FailedChangesSection.summary(count: model.conflicts[account.id]?.count ?? 0) {
                    Text(verbatim: failed)
                        .brevFont(.callout)
                        .foregroundStyle(theme.warning.color)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private static let badgeDiameter: CGFloat = {
        #if os(iOS)
        36
        #else
        28
        #endif
    }()

    @ViewBuilder
    private var addAccountButton: some View {
        if model.isAddAvailable {
            SettingsButton(
                model.isAdding
                    ? String(localized: "Adding…", bundle: .module)
                    : String(localized: "Add Account…", bundle: .module),
                systemImage: SettingsButton.addSymbol
            ) {
                model.add()
            }
            .disabled(model.isBusy)
        }
    }

    // MARK: - Restored accounts

    /// Accounts parked by a backup restore until the user signs in again
    /// (ADR-0076 decision 5). Entries whose email is already signed in are
    /// hidden — restore drops them, and a later manual sign-in removes the
    /// row without touching the store.
    @ViewBuilder
    private var restoredAccountsGroup: some View {
        let entries = restoredEntries.filter { entry in
            !model.accounts.contains {
                $0.emailAddress.caseInsensitiveCompare(entry.account.emailAddress) == .orderedSame
            }
        }
        if !entries.isEmpty {
            SettingsGroup(
                title: String(localized: "Restored from a backup", bundle: .module),
                subtitle: String(
                    localized: "A backup never holds passwords. Sign in to use these accounts again.",
                    bundle: .module
                )
            ) {
                SettingsList(entries) { restoredAccountRow($0) }
            }
        }
    }

    private func restoredAccountRow(_ entry: AccountBackupEntry) -> some View {
        let address = entry.account.emailAddress
        return SettingsItemRow(
            title: AccountsSectionPresentation.title(for: entry.account),
            detail: entry.account.displayName.isEmpty ? "" : address,
            deleteTitle: String(localized: "Remove", bundle: .module),
            deleteQuestion: String(localized: "Remove \(address) from the list?", bundle: .module),
            onDelete: { restoredStore.remove(accountID: entry.account.id) },
            trailing: {
                SettingsButton(String(localized: "Sign In", bundle: .module)) { model.actions.signInRestored(entry) }
            }
        )
    }

    // MARK: - Servers without a mail account

    static let connectServerTitle = String(
        localized: "connectServer.action", defaultValue: "Connect a Server…", bundle: .module
    )

    @ViewBuilder
    private var otherServersGroup: some View {
        if let sourceModel, !sourceModel.supportedSyncKinds.isEmpty {
            let sources = AccountServiceItem.otherSources(sourceModel.sources, accounts: model.accounts)
            SettingsListGroup(
                title: String(localized: "Other calendars and contacts", bundle: .module),
                subtitle: String(
                    localized: "For a server that isn't tied to a mail account, such as Nextcloud.",
                    bundle: .module
                )
            ) {
                if sources.isEmpty { SettingsEmptyRow(String(localized: "No servers yet.", bundle: .module)) }
                ForEach(sources) {
                    PIMServiceRow(title: $0.displayName, subtitle: $0.kind.serviceTitle, source: $0)
                }
            } actions: {
                SettingsButton(Self.connectServerTitle, systemImage: SettingsButton.addSymbol) {
                    connecting.start(PIMServiceRequest())
                }
                .disabled(sourceModel.isBusyConnecting)
            }
        }
    }

    // MARK: - New mail

    static let fetchTitle = String(localized: "Check for mail", bundle: .module)

    private var hasGmail: Bool {
        model.accounts.contains { $0.backendIdentifier == BrevAccount.gmailAPIBackendIdentifier }
    }

    private static let instantGmailNote = String(
        localized: "Keeps a read-only connection to imap.gmail.com open with your Google sign-in, so new mail arrives in a second or two.",
        bundle: .module
    )

    private var newMailGroup: some View {
        let intervalNote = FetchSchedulePresentation.intervalSubtitle(fetchSettings.interval)
        return SettingsGroup(
            title: String(localized: "New mail", bundle: .module),
            subtitle: settingsPhoneNote(
                [intervalNote, hasGmail ? Self.instantGmailNote : nil].compactMap(\.self).joined(separator: " ")
            )
        ) {
            SettingsPickerRow(
                title: Self.fetchTitle,
                subtitle: intervalNote,
                selection: Binding(
                    get: { fetchSettings.interval },
                    set: { interval in
                        fetchSettings.interval = interval
                        settingsStore.save(fetchSettings)
                    }
                )
            ) {
                ForEach(FetchInterval.allCases) { interval in
                    Text(interval.title).tag(interval)
                }
            }

            if hasGmail {
                SettingsToggleRow(
                    title: String(localized: "Instant delivery for Gmail", bundle: .module),
                    subtitle: Self.instantGmailNote,
                    isOn: Binding(
                        get: { gmailInstantPushEnabled },
                        set: { isOn in
                            gmailInstantPushEnabled = isOn
                            GmailInstantPushPreference.setEnabled(isOn, in: settingsStore.defaults)
                        }
                    ),
                    isEnabled: fetchSettings.interval == .automatic
                )
            }
        }
    }
}
