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

import BrevAvatars
import BrevBackend
import BrevDesign
import BrevThemes
import SwiftUI

#if canImport(Contacts)
import Contacts
#endif

/// What Brev fetches from the internet for a message, and what of the mail
/// others on this device can see.
struct PrivacySection: View {
    @Environment(\.brevTheme) private var theme
    @State private var avatarSettings: AvatarPrivacySettings
    @State private var mailboxSettings: MailboxViewSettings
    @State private var remoteContentPolicy: RemoteContentPolicy
    @State private var spotlightSettings: SpotlightIndexingSettings
    @State private var isShowingPrivacyOnboarding = false
    @State private var showsAllowedSenders = false

    private let settingsStore: SettingsPersistenceStore
    private let onAIProviderConfigurationChanged: () async -> Void

    init(
        settingsStore: SettingsPersistenceStore = .standard,
        onAIProviderConfigurationChanged: @escaping () async -> Void = {}
    ) {
        self.settingsStore = settingsStore
        self.onAIProviderConfigurationChanged = onAIProviderConfigurationChanged
        _avatarSettings = State(initialValue: settingsStore.avatarPrivacySettings())
        _mailboxSettings = State(initialValue: settingsStore.mailboxViewSettings())
        _remoteContentPolicy = State(initialValue: settingsStore.remoteContentPolicy())
        _spotlightSettings = State(initialValue: settingsStore.spotlightIndexingSettings())
    }

    static let imagesTitle = String(localized: "Images in mail", bundle: .module)
    static let loadImagesTitle = String(localized: "Load images from the internet", bundle: .module)
    static let trackingTitle = String(localized: "Remove tracking pixels", bundle: .module)
    static let allowedTitle = String(localized: "Senders you always allow", bundle: .module)
    static let picturesTitle = String(localized: "Pictures of senders", bundle: .module)
    static let contactsTitle = String(localized: "Photos from Contacts", bundle: .module)
    static let gravatarTitle = String(localized: "Gravatar", bundle: .module)
    static let logosTitle = String(localized: "Company logos (BIMI)", bundle: .module)
    static let websiteTitle = String(localized: "Website icons", bundle: .module)
    static let spotlightTitle = String(localized: "Show mail in Spotlight", bundle: .module)
    static let reviewTitle = String(localized: "Review Privacy Choices…", bundle: .module)

    var body: some View {
        SectionScaffold(title: String(localized: "Privacy", bundle: .module)) {
            SettingsGroupStack {
                imagesGroup
                picturesGroup
                SettingsGroup(
                    title: String(localized: "Spotlight", bundle: .module),
                    subtitle: "",
                    symbolName: "magnifyingglass"
                ) {
                    SettingsToggleRow(
                        symbolName: "magnifyingglass",
                        title: Self.spotlightTitle,
                        subtitle: String(
                            localized: "Finds the mail stored on this device, except Trash and Spam. Nothing is sent anywhere.",
                            bundle: .module
                        ),
                        isOn: Binding(
                            get: { spotlightSettings.isEnabled },
                            set: { newValue in
                                spotlightSettings.isEnabled = newValue
                                settingsStore.save(spotlightSettings)
                            }
                        ),
                        alwaysExplains: true
                    )
                }
                SettingsGroup(title: "", subtitle: "", symbolName: "lock.shield") {
                    SettingsButtonRow {
                        SettingsButton(Self.reviewTitle) { isShowingPrivacyOnboarding = true }
                            .id(Self.reviewTitle)
                    }
                }
            }
        }
        .onAppear { refreshState() }
        .sheet(isPresented: $isShowingPrivacyOnboarding, onDismiss: refreshState) {
            PrivacyOnboardingSheet(
                mode: .reviewFromSettings,
                settingsStore: settingsStore,
                onAIProviderConfigurationChanged: onAIProviderConfigurationChanged,
                onDismiss: {
                    isShowingPrivacyOnboarding = false
                    refreshState()
                }
            )
            .environment(\.brevTheme, theme)
            .tint(theme.accent.color)
            #if os(iOS)
                .presentationBackground(theme.bgPrimary.color)
            #endif
        }
    }

    private func refreshState() {
        avatarSettings = settingsStore.avatarPrivacySettings()
        mailboxSettings = settingsStore.mailboxViewSettings()
        remoteContentPolicy = settingsStore.remoteContentPolicy()
        spotlightSettings = settingsStore.spotlightIndexingSettings()
    }

    // MARK: Images

    /// When images from the internet load by themselves. Stored as two switches.
    enum ImageLoading: CaseIterable, Identifiable {
        case ask
        case known
        case always

        var id: Self { self }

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
            settings.allowRemoteContentForTrustedSenders = self == .known
        }
    }

    private var imagesGroup: some View {
        SettingsGroup(
            title: Self.imagesTitle,
            subtitle: String(
                localized: "Loading an image tells the sender that you opened the message, and roughly where you are.",
                bundle: .module
            ),
            symbolName: "photo"
        ) {
            SettingsRowStack(spacing: BrevSpacing.md) {
                SettingsPickerRow(
                    symbolName: "photo",
                    title: Self.loadImagesTitle,
                    subtitle: ImageLoading(mailboxSettings) == .known
                        ? String(localized: "People in Contacts and people you have written to.", bundle: .module)
                        : "",
                    selection: Binding(
                        get: { ImageLoading(mailboxSettings) },
                        set: { choice in changeMailbox { choice.apply(to: &$0) } }
                    )
                ) {
                    ForEach(ImageLoading.allCases) { Text(verbatim: $0.title).tag($0) }
                }
                SettingsToggleRow(
                    symbolName: "eye.slash",
                    title: Self.trackingTitle,
                    subtitle: String(
                        localized: "Leaves out images that seem to be there only to track you.",
                        bundle: .module
                    ),
                    isOn: Binding(
                        get: { mailboxSettings.stripTrackingPixels },
                        set: { isOn in changeMailbox { $0.stripTrackingPixels = isOn } }
                    ),
                    alwaysExplains: true
                )
                if !allowed.isEmpty {
                    SettingsDisclosureRow(
                        symbolName: "person.crop.circle.badge.checkmark",
                        title: Self.allowedTitle,
                        count: allowed.count,
                        isExpanded: $showsAllowedSenders
                    )
                    if showsAllowedSenders {
                        SettingsList(allowed, id: \.title) { entry in
                            SettingsItemRow(
                                title: entry.title,
                                deleteTitle: String(localized: "Remove", bundle: .module),
                                deleteQuestion: String(
                                    localized: "Stop loading images from \(entry.title) without asking?",
                                    bundle: .module
                                ),
                                onDelete: {
                                    if entry.isDomain {
                                        remoteContentPolicy.revoke(domain: entry.title)
                                    } else {
                                        remoteContentPolicy.revoke(senderEmail: entry.title)
                                    }
                                    settingsStore.save(remoteContentPolicy)
                                }
                            )
                        }
                    }
                }
            }
        }
    }

    private var allowed: [(title: String, isDomain: Bool)] {
        remoteContentPolicy.allowedSenderEntries.map { ($0, false) }
            + remoteContentPolicy.allowedDomainEntries.map { ($0, true) }
    }

    // MARK: Pictures of senders

    private var picturesGroup: some View {
        SettingsGroup(
            title: Self.picturesTitle,
            subtitle: mailboxSettings.showSenderAvatars
                ? String(localized: "Brev shows initials when it finds no picture.", bundle: .module)
                : String(localized: "Pictures are hidden. Show them in Mailbox View.", bundle: .module),
            symbolName: "person.crop.circle"
        ) {
            SettingsRowStack(spacing: BrevSpacing.md) {
                pictureRow(
                    "person.crop.square", Self.contactsTitle,
                    String(localized: "Looked up on this device.", bundle: .module),
                    \.useContacts
                )
                pictureRow(
                    "number.circle", Self.gravatarTitle,
                    String(localized: "Asks gravatar.com, with the address in scrambled form.", bundle: .module),
                    \.useGravatar
                )
                pictureRow(
                    "checkmark.seal", Self.logosTitle,
                    String(localized: "Asks the domain the message came from.", bundle: .module),
                    \.useBIMI
                )
                pictureRow(
                    "globe", Self.websiteTitle,
                    String(localized: "Asks the sender’s website.", bundle: .module),
                    \.useFavicon
                )
                SettingsButtonRow {
                    SettingsButton(String(localized: "Delete Saved Pictures", bundle: .module)) {
                        Task { await AvatarResolver.shared.clearCache() }
                    }
                }
                .disabled(!mailboxSettings.showSenderAvatars)
            }
        }
    }

    private func pictureRow(
        _ symbolName: String,
        _ title: String,
        _ subtitle: String,
        _ keyPath: WritableKeyPath<AvatarPrivacySettings, Bool>
    ) -> some View {
        SettingsToggleRow(
            symbolName: symbolName,
            title: title,
            subtitle: subtitle,
            isOn: avatarBinding(for: keyPath),
            isEnabled: mailboxSettings.showSenderAvatars,
            alwaysExplains: true
        )
    }

    private func avatarBinding(
        for keyPath: WritableKeyPath<AvatarPrivacySettings, Bool>
    ) -> Binding<Bool> {
        Binding(
            get: { avatarSettings[keyPath: keyPath] },
            set: { newValue in
                updateAvatarSettings { $0[keyPath: keyPath] = newValue }
            }
        )
    }

    private func updateAvatarSettings(
        _ mutate: (inout AvatarPrivacySettings) -> Void
    ) {
        let previouslyUsedContacts = avatarSettings.useContacts
        mutate(&avatarSettings)
        settingsStore.save(avatarSettings)
        let turnedOnContacts = !previouslyUsedContacts && avatarSettings.useContacts
        let preferences = avatarSettings.avatarPreferences
        Task {
            await AvatarResolver.shared.updatePreferences(preferences)
            guard turnedOnContacts, await requestContactsAccessFromExplicitSettingsAction() else { return }
            // Senders looked up without access are cached with initials for a week.
            await AvatarResolver.shared.clearCache()
        }
    }

    /// Asks for Contacts access unless the user has already answered. Returns whether Brev may read Contacts.
    private func requestContactsAccessFromExplicitSettingsAction() async -> Bool {
        #if canImport(Contacts)
        if CNContactStore.authorizationStatus(for: .contacts) == .notDetermined {
            _ = try? await CNContactStore().requestAccess(for: .contacts)
        }
        return CNContactStore.authorizationStatus(for: .contacts) == .authorized
        #else
        return false
        #endif
    }

    private func changeMailbox(_ change: (inout MailboxViewSettings) -> Void) {
        change(&mailboxSettings)
        settingsStore.save(mailboxSettings)
    }
}
