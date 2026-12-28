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

    private var draftGroup: some View {
        SettingsGroup {
            SettingsPickerRow(
                title: String(localized: "Message format", bundle: .module),
                selection: $settings.messageFormat
            ) {
                ForEach(ComposeMessageFormat.allCases, id: \.self) { format in
                    Text(format.title).tag(format)
                }
            }
            SettingsToggleRow(
                title: String(localized: "Check spelling while typing", bundle: .module),
                isOn: $settings.textCheckingEnabled
            )
        }
    }

    private var sendGroup: some View {
        SettingsGroup(
            title: String(localized: "Before you send", bundle: .module),
            subtitle: settingsPhoneNote(String(
                localized: "Brev asks before sending when the text mentions an attachment but there is none, or when a recipient is outside your own domain.",
                bundle: .module
            ))
        ) {
            SettingsPickerRow(
                title: String(localized: "Undo send", bundle: .module),
                selection: $settings.undoSendDelay
            ) {
                ForEach(ComposeUndoSendDelay.allCases, id: \.self) { delay in
                    Text(delay.title).tag(delay)
                }
            }
            SettingsToggleRow(
                title: String(localized: "Remind me about attachments", bundle: .module),
                subtitle: String(
                    localized: "Asks before sending when the text mentions an attachment but there is none.",
                    bundle: .module
                ),
                isOn: $settings.attachmentReminderEnabled
            )
            SettingsToggleRow(
                title: String(localized: "Warn about external recipients", bundle: .module),
                subtitle: String(localized: "Asks before sending to someone outside your own domain.", bundle: .module),
                isOn: $settings.externalRecipientWarningEnabled
            )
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
