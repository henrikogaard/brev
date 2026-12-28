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

enum InitialMailboxSelectionPresentation {
    static let guidanceText = String(
        localized: "Choose the mailboxes to show in Brev. You can change this later in Settings.",
        bundle: .module
    )

    static let defaultMailboxNote = String(
        localized: "Brev opens this one first and sends new messages from it.",
        bundle: .module
    )

    /// The address under a mailbox's name, left out when it says the same.
    static func detail(of section: MailSourceSection) -> String? {
        section.subtitle.isEmpty || section.subtitle == section.title ? nil : section.subtitle
    }

    struct SelectionState: Equatable, Sendable {
        var selectedSourceIDs: Set<MailSourceID>
        var defaultSourceID: MailSourceID?
    }

    static func initialState(
        availableSourceIDs: [MailSourceID],
        preferredDefaultSourceID: MailSourceID?,
        preferences: MailboxSourcePreferences
    ) -> SelectionState {
        let enabledSourceIDs = MailboxSourcePreferencesPolicy.enabledSourceIDs(
            availableSourceIDs: availableSourceIDs,
            preferences: preferences
        )
        return SelectionState(
            selectedSourceIDs: Set(enabledSourceIDs),
            defaultSourceID: MailboxSourcePreferencesPolicy.defaultSourceID(
                availableSourceIDs: availableSourceIDs,
                preferences: preferences,
                preferredDefaultSourceID: preferredDefaultSourceID
            )
        )
    }

    static func setSource(
        _ sourceID: MailSourceID,
        isEnabled: Bool,
        in state: SelectionState,
        orderedSourceIDs: [MailSourceID]
    ) -> SelectionState {
        var updated = state
        if isEnabled {
            updated.selectedSourceIDs.insert(sourceID)
            updated.defaultSourceID = updated.defaultSourceID ?? sourceID
            return updated
        }

        guard updated.selectedSourceIDs.count > 1 else { return state }
        updated.selectedSourceIDs.remove(sourceID)
        if updated.defaultSourceID == sourceID {
            updated.defaultSourceID = orderedSourceIDs.first {
                updated.selectedSourceIDs.contains($0)
            }
        }
        return updated
    }

    static func makeDefault(
        _ sourceID: MailSourceID,
        in state: SelectionState
    ) -> SelectionState {
        var updated = state
        updated.defaultSourceID = sourceID
        updated.selectedSourceIDs.insert(sourceID)
        return updated
    }
}

struct InitialMailboxSelectionPresentationModifier: ViewModifier {
    @Binding var isPresented: Bool
    let sourceSections: [MailSourceSection]
    let initialPreferences: MailboxSourcePreferences
    let theme: BrevTheme
    let onSave: (MailboxSourcePreferences) -> Void
    /// Leaves the sheet without choosing; the defaults (every mailbox, the
    /// primary one as default) stay in place.
    let onSkip: () -> Void

    func body(content: Content) -> some View {
        content.sheet(isPresented: $isPresented) {
            InitialMailboxSelectionSheet(
                sourceSections: sourceSections,
                initialPreferences: initialPreferences,
                onSave: onSave,
                onSkip: onSkip
            )
            .brevSheetAppearance(theme)
            .interactiveDismissDisabled(true)
        }
    }
}

struct InitialMailboxSelectionSheet: View {
    @Environment(\.brevTheme) private var theme

    let sourceSections: [MailSourceSection]
    let onSave: (MailboxSourcePreferences) -> Void
    let onSkip: () -> Void

    @State private var selectionState: InitialMailboxSelectionPresentation.SelectionState

    init(
        sourceSections: [MailSourceSection],
        initialPreferences: MailboxSourcePreferences,
        onSave: @escaping (MailboxSourcePreferences) -> Void,
        onSkip: @escaping () -> Void
    ) {
        self.sourceSections = sourceSections
        self.onSave = onSave
        self.onSkip = onSkip
        let availableSourceIDs = sourceSections.map(\.id)
        let preferredDefault = sourceSections.first { $0.mailbox.isPrimary }?.id
        _selectionState = State(initialValue: InitialMailboxSelectionPresentation.initialState(
            availableSourceIDs: availableSourceIDs,
            preferredDefaultSourceID: preferredDefault,
            preferences: initialPreferences
        ))
    }

    var body: some View {
        #if os(iOS)
        nativeBody
        #else
        desktopBody
        #endif
    }

    private var canContinue: Bool {
        !selectionState.selectedSourceIDs.isEmpty && selectionState.defaultSourceID != nil
    }

    private var selectedSections: [MailSourceSection] {
        sourceSections.filter { selectionState.selectedSourceIDs.contains($0.id) }
    }

    private var defaultPicker: some View {
        Picker(String(localized: "Default mailbox", bundle: .module), selection: defaultSelection) {
            ForEach(selectedSections) { section in
                Text(verbatim: menuTitle(section)).tag(Optional(section.id))
            }
        }
    }

    private var defaultSelection: Binding<MailSourceID?> {
        Binding(
            get: { selectionState.defaultSourceID },
            set: { sourceID in
                guard let sourceID else { return }
                selectionState = InitialMailboxSelectionPresentation.makeDefault(sourceID, in: selectionState)
            }
        )
    }

    /// Two mailboxes can have the same name, so the address follows.
    private func menuTitle(_ section: MailSourceSection) -> String {
        let hasTwin = sourceSections.contains { $0.id != section.id && $0.title == section.title }
        guard hasTwin, let detail = InitialMailboxSelectionPresentation.detail(of: section) else { return section.title }
        return section.title + " – " + detail
    }

    private func mailboxToggle(_ section: MailSourceSection) -> some View {
        let isEnabled = selectionState.selectedSourceIDs.contains(section.id)
        return Toggle(isOn: Binding(
            get: { isEnabled },
            set: { setEnabled($0, for: section.id) }
        )) {
            VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                Text(section.title)
                    .brevFont(.body)
                    .foregroundStyle(theme.textPrimary.color)
                if let detail = InitialMailboxSelectionPresentation.detail(of: section) {
                    Text(verbatim: detail)
                        .brevFont(.footnote)
                        .foregroundStyle(theme.textSecondary.color)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            // Pushes the switch to the trailing edge.
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .tint(theme.accent.color)
        // One mailbox always stays on.
        .disabled(isEnabled && selectionState.selectedSourceIDs.count == 1)
    }

    #if os(iOS)
    /// iOS: a standard sheet with Skip / Continue in the navigation bar.
    private var nativeBody: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(sourceSections) { section in
                        mailboxToggle(section).brevSheetRow()
                    }
                } header: {
                    note(InitialMailboxSelectionPresentation.guidanceText)
                        .padding(.bottom, BrevSpacing.xs)
                }

                if selectedSections.count > 1 {
                    Section {
                        defaultPicker
                            .foregroundStyle(theme.textPrimary.color)
                            .brevSheetRow()
                    } footer: {
                        note(InitialMailboxSelectionPresentation.defaultMailboxNote)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(Text("Choose Mailboxes", bundle: .module))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Skip", bundle: .module), action: onSkip)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Continue", bundle: .module), action: save)
                        .disabled(!canContinue)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func note(_ text: String) -> some View {
        Text(verbatim: text)
            .brevFont(.footnote)
            .foregroundStyle(theme.textSecondary.color)
            .textCase(nil)
            .fixedSize(horizontal: false, vertical: true)
    }
    #else
    private var desktopBody: some View {
        BrevDialog(String(localized: "Choose Mailboxes", bundle: .module), systemImage: "tray.2") {
            VStack(alignment: .leading, spacing: BrevSpacing.lg) {
                Text(verbatim: InitialMailboxSelectionPresentation.guidanceText)
                    .brevFont(.body)
                    .foregroundStyle(theme.textSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
                VStack(spacing: 0) {
                    ForEach(sourceSections) { section in
                        mailboxToggle(section)
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .padding(.horizontal, BrevSpacing.md)
                            .padding(.vertical, BrevSpacing.sm)
                        if section.id != sourceSections.last?.id {
                            BrevDivider().padding(.leading, BrevSpacing.md)
                        }
                    }
                }
                .brevQuietSurface()
                if selectedSections.count > 1 {
                    BrevFormField(
                        String(localized: "Default mailbox", bundle: .module),
                        note: InitialMailboxSelectionPresentation.defaultMailboxNote
                    ) {
                        defaultPicker.labelsHidden().brevFittedWidth()
                    }
                }
            }
        } footer: {
            BrevDialogActions(
                cancelTitle: String(localized: "Skip", bundle: .module),
                confirmTitle: String(localized: "Continue", bundle: .module),
                canConfirm: canContinue,
                onCancel: onSkip,
                onConfirm: save
            )
        }
        .brevDialogSize(width: 460, maxHeight: 560)
    }
    #endif

    private func setEnabled(_ isEnabled: Bool, for sourceID: MailSourceID) {
        selectionState = InitialMailboxSelectionPresentation.setSource(
            sourceID,
            isEnabled: isEnabled,
            in: selectionState,
            orderedSourceIDs: sourceSections.map(\.id)
        )
    }

    private func save() {
        let availableSourceIDs = sourceSections.map(\.id)
        let enabledSourceIDs = sourceSections
            .map(\.id)
            .filter { selectionState.selectedSourceIDs.contains($0) }
        let preferredDefault = sourceSections.first { $0.mailbox.isPrimary }?.id
        let preferences = MailboxSourcePreferencesPolicy.normalized(
            availableSourceIDs: availableSourceIDs,
            enabledSourceIDs: enabledSourceIDs,
            defaultSourceID: selectionState.defaultSourceID,
            preferredDefaultSourceID: preferredDefault
        )
        onSave(preferences)
    }
}
