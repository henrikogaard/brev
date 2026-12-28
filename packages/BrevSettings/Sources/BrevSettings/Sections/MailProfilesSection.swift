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

/// The profiles a person has made. Each shows a chosen set of mailboxes in the
/// mailbox list and All Inboxes.
struct MailProfilesSection: View {
    @AppStorage(MailProfileStorage.storageKey) private var storedProfiles = ""
    @State private var editing: MailProfile?

    private let mailboxes: [SettingsMailbox]
    private let hasAccounts: Bool

    init(mailboxes: [SettingsMailbox], hasAccounts: Bool, settingsStore: SettingsPersistenceStore = .standard) {
        self.mailboxes = mailboxes
        self.hasAccounts = hasAccounts
        _storedProfiles = AppStorage(wrappedValue: "", MailProfileStorage.storageKey, store: settingsStore.defaults)
    }

    static let newTitle = String(localized: "newProfile.action", defaultValue: "New Profile…", bundle: .module)

    var body: some View {
        SectionScaffold(
            title: SettingsSubpage.profiles.title,
            subtitle: String(
                localized: "A profile shows only some of your mailboxes, such as those for work.",
                bundle: .module
            )
        ) {
            SettingsListGroup {
                if profiles.isEmpty { emptyRow } else { profileList }
            } actions: {
                SettingsButton(Self.newTitle, systemImage: SettingsButton.addSymbol) {
                    editing = MailProfile(name: "", sourceIDs: mailboxes.map(\.id))
                }
                .disabled(mailboxes.isEmpty)
            }
        }
        .settingsForm(item: $editing) { profile, isPushed in
            MailProfileEditorSheet(profile: profile, mailboxes: mailboxes, isPushed: isPushed) {
                editing = nil
            } onSave: { store($0) }
        }
    }

    private var profiles: [MailProfile] { MailProfileStorage.decode(storedProfiles) }

    @ViewBuilder
    private var emptyRow: some View {
        if !mailboxes.isEmpty {
            SettingsEmptyRow(String(localized: "No profiles yet.", bundle: .module))
        } else if hasAccounts {
            SettingsEmptyRow(SettingsMailbox.notLoadedText)
        } else {
            SettingsEmptyRow(String(localized: "Add an account to choose mailboxes for a profile.", bundle: .module))
        }
    }

    private var profileList: some View {
        SettingsList(profiles, onMove: { source, destination in
            var moved = profiles
            moved.move(fromOffsets: source, toOffset: destination)
            save(moved)
        }) { profile in
            SettingsItemRow(
                title: profile.name,
                detail: mailboxNames(of: profile),
                onEdit: { editing = profile },
                deleteQuestion: String(
                    localized: "Delete the profile “\(profile.name)”? No mailboxes or messages are removed.",
                    bundle: .module
                ),
                onDelete: { save(profiles.filter { $0.id != profile.id }) }
            )
        }
    }

    /// The profile's mailboxes by name, with the ones that are not connected
    /// right now counted at the end.
    private func mailboxNames(of profile: MailProfile) -> String {
        let shown = mailboxes.filter { profile.sourceIDs.contains($0.id) }
        var names = shown.map(\.profileTitle)
        let missing = profile.sourceIDs.count - shown.count
        if missing > 0, !mailboxes.isEmpty {
            names.append(String(localized: "\(missing) unavailable", bundle: .module))
        }
        return names.formatted(.list(type: .and, width: .narrow))
    }

    private func store(_ saved: MailProfile) {
        var profiles = profiles
        if let index = profiles.firstIndex(where: { $0.id == saved.id }) {
            profiles[index] = saved
        } else {
            profiles.append(saved)
        }
        save(profiles)
        editing = nil
    }

    private func save(_ profiles: [MailProfile]) {
        storedProfiles = MailProfileStorage.encode(MailProfileSelectionPolicy.normalizedCustomProfiles(
            profiles, availableSourceIDs: mailboxes.map(\.id)
        ))
    }
}

/// Names one profile and picks its mailboxes.
struct MailProfileEditorSheet: View {
    @Environment(\.brevTheme) private var theme
    @State private var draft: MailProfile

    private let isNew: Bool
    private let mailboxes: [SettingsMailbox]
    private let isPushed: Bool
    private let onCancel: () -> Void
    private let onSave: (MailProfile) -> Void

    init(
        profile: MailProfile,
        mailboxes: [SettingsMailbox],
        isPushed: Bool = false,
        onCancel: @escaping () -> Void,
        onSave: @escaping (MailProfile) -> Void
    ) {
        _draft = State(initialValue: profile)
        isNew = profile.name.isEmpty
        self.mailboxes = mailboxes
        self.isPushed = isPushed
        self.onCancel = onCancel
        self.onSave = onSave
    }

    var body: some View {
        SettingsEditorFrame(
            title: isNew
                ? String(localized: "New Profile", bundle: .module)
                : String(localized: "Edit Profile", bundle: .module),
            systemImage: "person.crop.rectangle.stack",
            width: 440,
            canSave: draft.isValidForSaving,
            isPushed: isPushed,
            onCancel: onCancel,
            onSave: { onSave(draft) }
        ) {
            SettingsEditorField(String(localized: "Name", bundle: .module)) {
                SettingsEditorTextField(
                    label: String(localized: "Profile name", bundle: .module),
                    text: $draft.name,
                    prompt: String(localized: "Work, for example", bundle: .module)
                )
            }
            SettingsEditorField(String(localized: "Mailboxes", bundle: .module), note: mailboxesNote, isGroup: true) {
                ForEach(mailboxes) { mailbox in
                    Toggle(isOn: membership(of: mailbox.id)) { label(of: mailbox) }
                    #if os(macOS)
                        .toggleStyle(.checkbox)
                    #endif
                }
            }
            if !missingIDs.isEmpty { missingNotice }
        }
    }

    private var mailboxesNote: String {
        guard !draft.sourceIDs.isEmpty else {
            return String(localized: "Choose at least one mailbox.", bundle: .module)
        }
        return settingsText(
            mac: String(localized: "These appear in the sidebar and in All Inboxes.", bundle: .module),
            phone: String(localized: "These appear in the mailbox list and in All Inboxes.", bundle: .module)
        )
    }

    private func label(of mailbox: SettingsMailbox) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: BrevSpacing.md) {
            // Level with the checkbox and the name.
            SettingsAccountBadge(mailbox: mailbox, diameter: SettingsLayout.symbolWidth)
                .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
            VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                Text(verbatim: mailbox.profileTitle)
                    .brevFont(.body)
                    .foregroundStyle(theme.textPrimary.color)
                if mailbox.profileTitle != mailbox.mailbox.email {
                    Text(verbatim: mailbox.mailbox.email)
                        .brevFont(.footnote)
                        .foregroundStyle(theme.textSecondary.color)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
        }
    }

    private var missingNotice: some View {
        let notice = BrevInlineStatus(
            message: String(
                localized: "\(missingIDs.count) mailboxes in this profile aren't connected right now.",
                bundle: .module
            ),
            actionTitle: String(localized: "Remove Them", bundle: .module),
            onAction: {
                let missing = Set(missingIDs)
                draft.sourceIDs.removeAll { missing.contains($0) }
            },
            lineLimit: nil
        )
        #if os(macOS)
        return notice
        #else
        return Section { notice.brevInlineStatusPlacement(.row) }
        #endif
    }

    private var missingIDs: [MailSourceID] {
        let available = Set(mailboxes.map(\.id))
        return draft.sourceIDs.filter { !available.contains($0) }
    }

    private func membership(of id: MailSourceID) -> Binding<Bool> {
        Binding(
            get: { draft.sourceIDs.contains(id) },
            set: { isIncluded in
                draft.sourceIDs.removeAll { $0 == id }
                if isIncluded { draft.sourceIDs.append(id) }
            }
        )
    }
}

private extension SettingsMailbox {
    /// The mailbox's own name, or its address when it has none.
    var profileTitle: String {
        mailbox.displayName.isEmpty ? mailbox.email : mailbox.displayName
    }
}

#if os(iOS)
/// The profiles page by itself, for the mailbox list on iPhone and iPad. It
/// saves every change at once, so there is nothing to cancel.
public struct MailProfilesSheet: View {
    @Environment(\.brevTheme) private var theme
    private let context: SettingsMailboxContext
    private let settingsStore: SettingsPersistenceStore
    private let onClose: () -> Void

    /// Creates the page.
    /// - Parameters:
    ///   - context: The mailboxes a profile can show.
    ///   - settingsStore: Where the profiles are kept.
    ///   - onClose: Takes the sheet away.
    public init(
        context: SettingsMailboxContext,
        settingsStore: SettingsPersistenceStore = .standard,
        onClose: @escaping () -> Void
    ) {
        self.context = context
        self.settingsStore = settingsStore
        self.onClose = onClose
    }

    /// The page with Done in its bar.
    public var body: some View {
        NavigationStack {
            // The mailbox list that opens this page is only there with an account.
            MailProfilesSection(mailboxes: context.mailboxes, hasAccounts: true, settingsStore: settingsStore)
                .environment(\.settingsAccountSources, context.colorOrder)
                .navigationTitle(String(localized: "Profiles", bundle: .module))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(String(localized: "Done", bundle: .module), action: onClose)
                    }
                }
        }
        .tint(theme.semanticAccent.color)
    }
}
#endif
