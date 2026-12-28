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

    private let settingsStore: SettingsPersistenceStore
    private let onAIProviderConfigurationChanged: () async -> Void

    /// When the images of a message load from the web.
    private enum ImageLoading: CaseIterable {
        case never, trustedSenders, always

        var title: String {
            switch self {
            case .never: String(localized: "Never", bundle: .module)
            case .trustedSenders: String(localized: "Only from trusted senders", bundle: .module)
            case .always: String(localized: "Always", bundle: .module)
            }
        }
    }

    /// The name search finds it by.
    static let imagesTitle = settingsText(
        mac: String(localized: "Load images in mail", bundle: .module),
        phone: String(localized: "Load images", bundle: .module)
    )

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
                        subtitle: String(localized: "S/MIME certificates and keys", bundle: .module),
                        value: settingsOnOff(usesEncryption),
                        to: .encryption
                    )
                }
                SettingsButtonRow {
                    SettingsButton(String(localized: "Review your choices…", bundle: .module)) {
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
        SettingsGroup(subtitle: settingsPhoneNote(String(
            localized: "Likely tracking images are removed before they show, even when images are allowed. Spotlight finds mail only on this device, without Trash and Spam.",
            bundle: .module
        ))) {
            SettingsPickerRow(
                title: Self.imagesTitle,
                subtitle: imageNote,
                selection: imageLoading
            ) {
                ForEach(ImageLoading.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .disabled(!mailbox.useRichRenderer)
            SettingsToggleRow(
                title: String(localized: "Remove tracking", bundle: .module),
                subtitle: String(
                    localized: "Remove likely tracking images before they render, even when remote content is allowed.",
                    bundle: .module
                ),
                isOn: $mailbox.stripTrackingPixels
            )
            SettingsNavigationRow(SettingsSubpage.senderImages.title, value: senderImageSummary, to: .senderImages)
            SettingsToggleRow(
                title: String(localized: "Find mail in Spotlight", bundle: .module),
                subtitle: String(
                    localized: "Only on this device, without Trash and Spam. Turning it off clears the index.",
                    bundle: .module
                ),
                isOn: $spotlight.isEnabled
            )
        }
    }

    private var imageLoading: Binding<ImageLoading> {
        Binding(
            get: {
                guard mailbox.useRichRenderer else { return .never }
                if mailbox.allowRemoteContent { return .always }
                return mailbox.allowRemoteContentForTrustedSenders ? .trustedSenders : .never
            },
            set: { choice in
                $mailbox.update {
                    $0.allowRemoteContent = choice == .always
                    $0.allowRemoteContentForTrustedSenders = choice != .never
                }
            }
        )
    }

    private var imageNote: String {
        guard mailbox.useRichRenderer else {
            return String(
                localized: "Messages show as plain text. Turn on formatting in Settings → Mailboxes first.",
                bundle: .module
            )
        }
        return imageLoading.wrappedValue == .trustedSenders
            ? Self.trustedSendersSubtitle(stripTrackingPixels: mailbox.stripTrackingPixels) : ""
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

    static let resourceBundle: Bundle = .module

    /// Who counts as trusted, and whether tracking is still removed for them.
    static func trustedSendersSubtitle(stripTrackingPixels: Bool) -> String {
        if stripTrackingPixels {
            return String(
                localized: "Automatically load remote images from your Contacts and people you have emailed. Known tracking pixels remain blocked.",
                bundle: .module
            )
        }
        return String(
            localized: "Automatically load remote images from your Contacts and people you have emailed. Tracking-pixel removal is currently off.",
            bundle: .module
        )
    }
}
