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

/// How new mail starts out, what Brev checks before it is sent, and who it
/// suggests as recipients.
struct ComposeSection: View {
    @State private var settings: ComposeSettings
    @State private var suggestions: RecipientSuggestionSettings
    @State private var recentRecipients: [RecentRecipient]
    @State private var showsRecentRecipients = false
    @State private var contacts: ContactsAccess

    private let settingsStore: SettingsPersistenceStore
    private let recentRecipientStore: RecentRecipientStore

    /// - Parameter contacts: Whether the system lets Brev read Contacts; tests give a fixed answer.
    init(settingsStore: SettingsPersistenceStore = .standard, contacts: ContactsAccess? = nil) {
        self.settingsStore = settingsStore
        let recentRecipientStore = RecentRecipientStore(defaults: settingsStore.defaults)
        self.recentRecipientStore = recentRecipientStore
        _contacts = State(initialValue: contacts ?? ContactsAccess())
        _settings = State(initialValue: settingsStore.composeSettings())
        _suggestions = State(initialValue: RecipientSuggestionSettings.load(from: settingsStore.defaults))
        _recentRecipients = State(initialValue: recentRecipientStore.allRecipients())
    }

    // Shared with settings search, which scrolls to a row by its title.
    static let formatTitle = String(localized: "Message format", bundle: .module)
    static let quoteTitle = String(localized: "Original message in replies", bundle: .module)
    static let spellingTitle = String(localized: "Check spelling and grammar", bundle: .module)
    static let attachmentTitle = String(localized: "Remind me about missing attachments", bundle: .module)
    static let domainTitle = String(localized: "Ask before sending outside my domain", bundle: .module)
    static let undoTitle = String(localized: "Undo send delay", bundle: .module)
    static let contactsTitle = String(localized: "Suggest people from Contacts", bundle: .module)
    static let recentTitle = String(localized: "Recent recipients", bundle: .module)

    var body: some View {
        SectionScaffold(title: String(localized: "Compose", bundle: .module)) {
            SettingsGroupStack {
                writingGroup
                sendingGroup
                peopleGroup
            }
        }
        .onAppear(perform: refreshRecentRecipients)
        .onReturnToApp { contacts.refresh() }
        #if os(macOS)
            .sheet(isPresented: $showsRecentRecipients) {
                RecentRecipientsPage(recipients: recentRecipients, onRemove: remove, onRemoveAll: removeAll) {
                    showsRecentRecipients = false
                }
            }
        #else
            .navigationDestination(isPresented: $showsRecentRecipients) {
                RecentRecipientsPage(recipients: recentRecipients, onRemove: remove, onRemoveAll: removeAll)
            }
        #endif
    }

    private var writingGroup: some View {
        SettingsGroup(title: "", subtitle: "", symbolName: "square.and.pencil") {
            SettingsRowStack {
                SettingsPickerRow(
                    symbolName: "textformat",
                    title: Self.formatTitle,
                    subtitle: "",
                    selection: Binding(
                        // Two stored values mean rich text.
                        get: { settings.messageFormat == .plainText ? .plainText : .automatic },
                        set: { change(\.messageFormat, to: $0) }
                    )
                ) {
                    ForEach(ComposeMessageFormat.choices, id: \.self) { Text(verbatim: $0.title).tag($0) }
                }
                SettingsPickerRow(
                    symbolName: "quote.bubble",
                    title: Self.quoteTitle,
                    subtitle: "",
                    selection: binding(for: \.quotePlacement)
                ) {
                    ForEach(ComposeQuotePlacement.allCases, id: \.self) { Text(verbatim: $0.title).tag($0) }
                }
                SettingsToggleRow(
                    symbolName: "textformat.abc",
                    title: Self.spellingTitle,
                    subtitle: String(localized: "Common typing mistakes are corrected as you type.", bundle: .module),
                    isOn: binding(for: \.textCheckingEnabled)
                )
            }
        }
    }

    private static let undoNote = String(
        localized: "After you press Send, the message waits on this device so you can change your mind.", bundle: .module
    )

    private var sendingGroup: some View {
        SettingsGroup(
            title: String(localized: "Before sending", bundle: .module),
            subtitle: settingsText(mac: "", phone: Self.undoNote),
            symbolName: "checkmark.shield"
        ) {
            SettingsRowStack {
                SettingsToggleRow(
                    symbolName: "paperclip",
                    title: Self.attachmentTitle,
                    subtitle: String(
                        localized: "When the text mentions an attachment and there is none.", bundle: .module
                    ),
                    isOn: binding(for: \.attachmentReminderEnabled)
                )
                SettingsToggleRow(
                    symbolName: "person.crop.circle.badge.exclamationmark",
                    title: Self.domainTitle,
                    subtitle: "",
                    isOn: binding(for: \.externalRecipientWarningEnabled)
                )
                SettingsPickerRow(
                    symbolName: "arrow.uturn.backward",
                    title: Self.undoTitle,
                    subtitle: Self.undoNote,
                    selection: binding(for: \.undoSendDelay)
                ) {
                    ForEach(ComposeUndoSendDelay.allCases, id: \.self) { Text(verbatim: $0.title).tag($0) }
                }
            }
        }
    }

    private var peopleGroup: some View {
        SettingsGroup(
            title: String(localized: "Suggested recipients", bundle: .module), subtitle: "", symbolName: "person.crop.circle"
        ) {
            SettingsRowStack {
                SettingsToggleRow(
                    symbolName: "person.crop.circle",
                    title: Self.contactsTitle,
                    subtitle: String(localized: "Brev reads the Contacts app but never changes it.", bundle: .module),
                    isOn: Binding(
                        get: { suggestions.useAppleContacts },
                        set: { isOn in
                            suggestions.useAppleContacts = isOn
                            suggestions.save(to: settingsStore.defaults)
                            if isOn { Task { await contacts.request() } }
                        }
                    ),
                    alwaysExplains: true
                )
                if suggestions.useAppleContacts { ContactsAccessNotice(access: contacts) }
                if !recentRecipients.isEmpty {
                    SettingsPageRow(
                        symbolName: "clock.arrow.circlepath",
                        title: Self.recentTitle,
                        value: recentRecipients.count.formatted()
                    ) { showsRecentRecipients = true }
                        .id(Self.recentTitle)
                }
            }
        }
    }

    private func remove(_ recipient: RecentRecipient) {
        recentRecipientStore.remove(email: recipient.email)
        refreshRecentRecipients()
    }

    private func removeAll() {
        recentRecipientStore.removeAll()
        refreshRecentRecipients()
        showsRecentRecipients = false
    }

    private func refreshRecentRecipients() {
        recentRecipients = recentRecipientStore.allRecipients()
    }

    private func change<Value>(_ keyPath: WritableKeyPath<ComposeSettings, Value>, to value: Value) {
        settings[keyPath: keyPath] = value
        settingsStore.save(settings)
    }

    private func binding<Value>(for keyPath: WritableKeyPath<ComposeSettings, Value>) -> Binding<Value> {
        Binding(get: { settings[keyPath: keyPath] }, set: { change(keyPath, to: $0) })
    }
}
