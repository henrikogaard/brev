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

#if os(macOS)
/// The profiles a person has made. Each shows a chosen set of mailboxes in the
/// sidebar and Unified Inbox. iPhone and iPad have their own sheet for this.
struct MailProfilesSection: View {
    @AppStorage(MailProfileStorage.storageKey) private var storedProfiles = ""
    @State private var editing: MailProfile?

    private let mailboxes: [SettingsMailbox]

    init(mailboxes: [SettingsMailbox], settingsStore: SettingsPersistenceStore = .standard) {
        self.mailboxes = mailboxes
        _storedProfiles = AppStorage(wrappedValue: "", MailProfileStorage.storageKey, store: settingsStore.defaults)
    }

    static let newTitle = String(localized: "newProfile.action", defaultValue: "New Profile…", bundle: .module)

    var body: some View {
        SectionScaffold(
            title: String(localized: "Profiles", bundle: .module),
            subtitle: String(
                localized: "A profile shows only some of your mailboxes, such as those for work.",
                bundle: .module
            )
        ) {
            SettingsGroup(title: "", subtitle: "", symbolName: "person.crop.rectangle.stack") {
                let profiles = MailProfileStorage.decode(storedProfiles)
                if !profiles.isEmpty {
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
                SettingsButtonRow {
                    SettingsButton(Self.newTitle, systemImage: SettingsButton.addSymbol) {
                        editing = MailProfile(name: "", sourceIDs: mailboxes.map(\.id))
                    }
                    .disabled(mailboxes.isEmpty)
                }
                if mailboxes.isEmpty {
                    SettingsEmptyNote(String(
                        localized: "Open the mail window to choose mailboxes for a profile.",
                        bundle: .module
                    ))
                }
            }
        }
        .sheet(item: $editing) { profile in
            MailProfileEditorSheet(profile: profile, mailboxes: mailboxes) { saved in
                var profiles = MailProfileStorage.decode(storedProfiles)
                if let index = profiles.firstIndex(where: { $0.id == saved.id }) {
                    profiles[index] = saved
                } else {
                    profiles.append(saved)
                }
                save(profiles)
            }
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

    private func save(_ profiles: [MailProfile]) {
        storedProfiles = MailProfileStorage.encode(MailProfileSelectionPolicy.normalizedCustomProfiles(
            profiles, availableSourceIDs: mailboxes.map(\.id)
        ))
    }
}

/// Names one profile and picks its mailboxes.
struct MailProfileEditorSheet: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @State private var draft: MailProfile

    private let isNew: Bool
    private let mailboxes: [SettingsMailbox]
    private let onSave: (MailProfile) -> Void

    init(profile: MailProfile, mailboxes: [SettingsMailbox], onSave: @escaping (MailProfile) -> Void) {
        _draft = State(initialValue: profile)
        isNew = profile.name.isEmpty
        self.mailboxes = mailboxes
        self.onSave = onSave
    }

    var body: some View {
        BrevDialog(
            isNew ? String(localized: "New Profile", bundle: .module) : String(localized: "Edit Profile", bundle: .module),
            systemImage: "person.crop.rectangle.stack"
        ) {
            VStack(alignment: .leading, spacing: BrevSpacing.lg) {
                BrevFormField(String(localized: "Name", bundle: .module)) {
                    BrevTextField(
                        String(localized: "Profile name", bundle: .module),
                        text: $draft.name,
                        prompt: String(localized: "Work, for example", bundle: .module)
                    )
                }
                BrevFormField(
                    String(localized: "Mailboxes", bundle: .module),
                    note: draft.sourceIDs.isEmpty
                        ? String(localized: "Choose at least one mailbox.", bundle: .module)
                        : String(localized: "These appear in the sidebar and Unified Inbox.", bundle: .module)
                ) {
                    VStack(alignment: .leading, spacing: BrevSpacing.sm) {
                        ForEach(mailboxes) { mailbox in
                            Toggle(isOn: membership(of: mailbox.id)) {
                                HStack(alignment: .firstTextBaseline, spacing: BrevSpacing.sm) {
                                    // Level with the checkbox and the name.
                                    SettingsAccountBadge(mailbox: mailbox, diameter: SettingsLayout.symbolWidth)
                                        .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 5 }
                                    VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                                        Text(verbatim: mailbox.profileTitle)
                                            .brevFont(.body)
                                            .foregroundStyle(theme.textPrimary.color)
                                        Text(verbatim: mailbox.mailbox.email)
                                            .brevFont(.footnote)
                                            .foregroundStyle(theme.textSecondary.color)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                }
                            }
                            .toggleStyle(.checkbox)
                        }
                    }
                    .padding(.vertical, BrevSpacing.xs)
                }
                if !missingIDs.isEmpty {
                    BrevInlineStatus(
                        message: String(
                            localized: "\(missingIDs.count) mailboxes in this profile are not connected right now.",
                            bundle: .module
                        ),
                        actionTitle: String(localized: "Remove Them", bundle: .module),
                        onAction: {
                            let missing = Set(missingIDs)
                            draft.sourceIDs.removeAll { missing.contains($0) }
                        },
                        lineLimit: nil
                    )
                }
            }
        } footer: {
            BrevDialogActions(
                cancelTitle: String(localized: "Cancel", bundle: .module),
                confirmTitle: String(localized: "Save", bundle: .module),
                canConfirm: draft.isValidForSaving,
                onCancel: { dismiss() },
                onConfirm: {
                    onSave(draft)
                    dismiss()
                }
            )
        }
        .brevDialogSize(width: 440, maxHeight: 560)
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
#endif
