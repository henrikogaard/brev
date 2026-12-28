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

/// What senders and other apps can learn from the mail someone reads in Brev.
struct PrivacySection: View {
    @Environment(\.brevTheme) private var theme
    @StoredSettings private var mailbox: MailboxViewSettings
    @StoredSettings private var senderImages: AvatarPrivacySettings
    @StoredSettings private var spotlight: SpotlightIndexingSettings
    @State private var usesEncryption: Bool
    @State private var isReviewingChoices = false

    static let loadImagesTitle = settingsText(
        mac: String(localized: "Load images from the internet", bundle: .module),
        phone: String(localized: "Load images", bundle: .module)
    )
    static let trackingTitle = String(localized: "Remove tracking pixels", bundle: .module)
    static let spotlightTitle = String(localized: "Show mail in Spotlight", bundle: .module)
    static let reviewTitle = String(localized: "Review Privacy Choices…", bundle: .module)

    private let settingsStore: SettingsPersistenceStore
    private let onAIProviderConfigurationChanged: () async -> Void

    /// When images from the internet load by themselves. Stored as two switches.
    enum ImageLoading: CaseIterable {
        case ask, known, always

        var title: String {
            switch self {
            case .ask: String(localized: "Ask each time", bundle: .module)
            case .known: String(localized: "From people I know", bundle: .module)
            case .always: String(localized: "loadImages.always", defaultValue: "Always", bundle: .module)
            }
        }

        init(_ settings: MailboxViewSettings) {
            self = settings.allowRemoteContent ? .always : settings.allowRemoteContentForTrustedSenders ? .known : .ask
        }

        func apply(to settings: inout MailboxViewSettings) {
            settings.allowRemoteContent = self == .always
            settings.allowRemoteContentForTrustedSenders = self != .ask
        }
    }

    init(
        settingsStore: SettingsPersistenceStore = .standard,
        onAIProviderConfigurationChanged: @escaping () async -> Void = {}
    ) {
        self.settingsStore = settingsStore
        self.onAIProviderConfigurationChanged = onAIProviderConfigurationChanged
        _mailbox = StoredSettings(settingsStore)
        _senderImages = StoredSettings(settingsStore)
        _spotlight = StoredSettings(settingsStore)
        _usesEncryption = State(initialValue: settingsStore.encryptionSettings().smimeEnabled)
    }

    var body: some View {
        SectionScaffold(title: SettingsPage.privacy.title) {
            SettingsGroupStack {
                mailGroup
                SettingsGroup {
                    SettingsNavigationRow(
                        SettingsSubpage.encryption.title,
                        subtitle: String(localized: "Your certificates and other people’s", bundle: .module),
                        value: settingsOnOff(usesEncryption),
                        to: .encryption
                    )
                }
                SettingsActionGroup {
                    SettingsButton(Self.reviewTitle) {
                        isReviewingChoices = true
                    }
                }
            }
        }
        // The pages below this one and the review sheet change what these rows say.
        .onAppear(perform: reload)
        .sheet(isPresented: $isReviewingChoices, onDismiss: reload) {
            PrivacyOnboardingSheet(
                mode: .reviewFromSettings,
                settingsStore: settingsStore,
                onAIProviderConfigurationChanged: onAIProviderConfigurationChanged,
                onDismiss: { isReviewingChoices = false }
            )
            .environment(\.brevTheme, theme)
            .tint(theme.accent.color)
            #if os(iOS)
                .presentationBackground(theme.bgPrimary.color)
            #endif
        }
    }

    private var mailGroup: some View {
        SettingsGroup(subtitle: settingsPhoneNote(imageNote + " " + String(
            localized: "Spotlight finds the mail stored on this device, except Trash and Spam. Nothing is sent anywhere.",
            bundle: .module
        ))) {
            SettingsPickerRow(title: Self.loadImagesTitle, subtitle: imageNote, selection: imageLoading) {
                ForEach(ImageLoading.allCases, id: \.self) { Text(verbatim: $0.title).tag($0) }
            }
            .disabled(!mailbox.useRichRenderer)
            SettingsToggleRow(
                title: Self.trackingTitle,
                subtitle: String(
                    localized: "Leaves out images that seem to be there only to track you.",
                    bundle: .module
                ),
                isOn: $mailbox.stripTrackingPixels
            )
            SettingsNavigationRow(SettingsSubpage.senderImages.title, value: senderImageSummary, to: .senderImages)
            SettingsToggleRow(
                title: Self.spotlightTitle,
                subtitle: String(
                    localized: "Finds the mail stored on this device, except Trash and Spam. Nothing is sent anywhere.",
                    bundle: .module
                ),
                isOn: $spotlight.isEnabled
            )
        }
    }

    private var imageLoading: Binding<ImageLoading> {
        Binding(
            get: { ImageLoading(mailbox) },
            set: { choice in $mailbox.update { choice.apply(to: &$0) } }
        )
    }

    private var imageNote: String {
        guard mailbox.useRichRenderer else {
            return String(
                localized: "Messages show as plain text. Turn on formatting in Settings → Mailboxes first.",
                bundle: .module
            )
        }
        return ImageLoading(mailbox) == .known
            ? String(localized: "People in Contacts and people you have written to.", bundle: .module)
            : String(
                localized: "Images can tell the sender when you read a message, and roughly where you are.",
                bundle: .module
            )
    }

    private var senderImageSummary: String {
        if !mailbox.showSenderAvatars { return settingsOnOff(false) }
        if senderImages.usesExternalSources {
            return senderImages.useContacts
                ? String(localized: "From Contacts and the web", bundle: .module)
                : String(localized: "From the web", bundle: .module)
        }
        return senderImages.useContacts
            ? String(localized: "From Contacts", bundle: .module)
            : String(localized: "Initials only", bundle: .module)
    }

    private func reload() {
        $mailbox.reload()
        $senderImages.reload()
        $spotlight.reload()
        usesEncryption = settingsStore.encryptionSettings().smimeEnabled
    }
}
