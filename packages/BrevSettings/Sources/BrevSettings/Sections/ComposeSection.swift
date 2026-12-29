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

import BrevDesign
import BrevThemes
import SwiftUI

/// How new messages start, what Brev asks before they are sent, and text to reuse.
struct ComposeSection: View {
    @StoredSettings private var settings: ComposeSettings
    @State private var signatureCount = 0
    @State private var templateCount = 0

    private let settingsStore: SettingsPersistenceStore

    init(settingsStore: SettingsPersistenceStore = .standard) {
        self.settingsStore = settingsStore
        _settings = StoredSettings(settingsStore)
    }

    var body: some View {
        SectionScaffold(title: SettingsPage.writing.title) {
            SettingsGroupStack {
                draftGroup
                sendGroup
                reuseGroup
                SettingsGroup {
                    SettingsNavigationRow(
                        SettingsSubpage.writingDetails.title,
                        subtitle: String(localized: "Quoted text and recipient suggestions", bundle: .module),
                        to: .writingDetails
                    )
                }
            }
        }
        // The pages below this one change the counts.
        .onAppear {
            signatureCount = settingsStore.signatureSettings().signatures.count
            templateCount = settingsStore.messageTemplateSettings().templates.count
        }
    }

    // Shared with settings search, which scrolls to a row by its title.
    static let formatTitle = String(localized: "Message format", bundle: .module)
    static let spellingTitle = String(localized: "Check spelling and grammar", bundle: .module)
    static let undoTitle = String(localized: "Undo send", bundle: .module)
    static let attachmentTitle = String(localized: "Remind me about missing attachments", bundle: .module)
    static let domainTitle = String(localized: "Ask before sending outside my domain", bundle: .module)

    private var draftGroup: some View {
        SettingsGroup {
            SettingsPickerRow(
                title: Self.formatTitle,
                selection: Binding(
                    // Two stored values mean rich text.
                    get: { settings.messageFormat == .plainText ? .plainText : .automatic },
                    set: { format in $settings.update { $0.messageFormat = format } }
                )
            ) {
                ForEach(ComposeMessageFormat.choices, id: \.self) { Text(verbatim: $0.title).tag($0) }
            }
            SettingsToggleRow(
                title: Self.spellingTitle,
                subtitle: String(localized: "Common typing mistakes are corrected as you type.", bundle: .module),
                isOn: $settings.textCheckingEnabled
            )
        }
    }

    private static let undoNote = String(
        localized: "After you press Send, the message waits on this device so you can change your mind.", bundle: .module
    )

    private var sendGroup: some View {
        SettingsGroup(
            title: String(localized: "Before sending", bundle: .module), subtitle: settingsPhoneNote(Self.undoNote)
        ) {
            SettingsPickerRow(title: Self.undoTitle, subtitle: Self.undoNote, selection: $settings.undoSendDelay) {
                ForEach(ComposeUndoSendDelay.allCases, id: \.self) { Text(verbatim: $0.title).tag($0) }
            }
            SettingsToggleRow(
                title: Self.attachmentTitle,
                subtitle: String(localized: "When the text mentions an attachment and there is none.", bundle: .module),
                isOn: $settings.attachmentReminderEnabled
            )
            SettingsToggleRow(title: Self.domainTitle, isOn: $settings.externalRecipientWarningEnabled)
        }
    }

    private var reuseGroup: some View {
        SettingsGroup(title: String(localized: "Reuse", bundle: .module)) {
            SettingsNavigationRow(
                SettingsSubpage.signatures.title, value: settingsCount(signatureCount), to: .signatures
            )
            SettingsNavigationRow(
                SettingsSubpage.templates.title, value: settingsCount(templateCount), to: .templates
            )
        }
    }
}
