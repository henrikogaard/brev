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

import BrevAI
import BrevAvatars
import BrevDesign
import BrevThemes
import SwiftUI

/// The optional features that contact a service or work in the background, each
/// with one switch and one line on what it does. Shown once after the first
/// account is added, and again from Settings > Privacy.
///
/// Every feature is off until the user turns it on here or on its own page.
public struct PrivacyOnboardingSheet: View {
    @Environment(\.brevTheme) private var theme
    @State private var choices: PrivacyOnboardingChoices

    private let mode: PrivacyOnboardingMode
    private let initialChoices: PrivacyOnboardingChoices
    private let settingsStore: SettingsPersistenceStore
    private var modelAvailability: SettingsModelAvailability
    private var appleIntelligenceAvailability: AppleIntelligenceAvailability { modelAvailability.value }
    /// Plain text shows no images, so there is nothing to load.
    private let showsFormatting: Bool
    private let onDeviceAIBlockReason: PrivacyOnboardingAIControlBlockReason?
    private let onAIProviderConfigurationChanged: () async -> Void
    private let onAvatarPreferencesChanged: @Sendable (AvatarPreferences) async -> Void
    private let onDismiss: () -> Void

    /// Creates the sheet.
    ///
    /// Resolves `BrevAI` and `BrevAvatars` defaults inside `BrevSettings` so callers such as
    /// `BrevIOS` do not emit direct linker references to transitive packages.
    ///
    /// - Parameters:
    ///   - mode: Whether the sheet follows the first account setup or is opened from Settings.
    ///   - settingsStore: Persistence boundary backing the switches.
    ///   - onAIProviderConfigurationChanged: Runs when the on-device AI settings change.
    ///   - onDismiss: Runs after saving or cancelling.
    public init(
        mode: PrivacyOnboardingMode = .firstRun,
        settingsStore: SettingsPersistenceStore = .standard,
        onAIProviderConfigurationChanged: @escaping () async -> Void = {},
        onDismiss: @escaping () -> Void = {}
    ) {
        self.init(
            mode: mode,
            settingsStore: settingsStore,
            appleIntelligenceAvailability: nil,
            onAIProviderConfigurationChanged: onAIProviderConfigurationChanged,
            onAvatarPreferencesChanged: { preferences in
                await AvatarResolver.shared.updatePreferences(preferences)
            },
            onDismiss: onDismiss
        )
    }

    init(
        mode: PrivacyOnboardingMode = .firstRun,
        settingsStore: SettingsPersistenceStore = .standard,
        appleIntelligenceAvailability: AppleIntelligenceAvailability?,
        onAIProviderConfigurationChanged: @escaping () async -> Void = {},
        onAvatarPreferencesChanged: @escaping @Sendable (AvatarPreferences) async -> Void,
        onDismiss: @escaping () -> Void = {}
    ) {
        self.mode = mode
        self.settingsStore = settingsStore
        modelAvailability = SettingsModelAvailability(appleIntelligenceAvailability)
        self.onAIProviderConfigurationChanged = onAIProviderConfigurationChanged
        self.onAvatarPreferencesChanged = onAvatarPreferencesChanged
        self.onDismiss = onDismiss
        showsFormatting = settingsStore.mailboxViewSettings().useRichRenderer
        onDeviceAIBlockReason = PrivacyOnboardingChoices.onDeviceAIBlockReason(in: settingsStore)
        // The draft keeps what is stored while the answer about this device is
        // on its way. Saving checks the answer itself.
        let loaded = PrivacyOnboardingChoices.load(
            from: settingsStore,
            appleIntelligenceAvailability: .available
        )
        initialChoices = loaded
        _choices = State(initialValue: loaded)
    }

    static let title = String(localized: "Privacy Choices", bundle: .module)
    static let explanation = String(
        localized: "Off until you turn them on. You find them again in Settings.",
        bundle: .module
    )

    private var saveTitle: String {
        mode == .firstRun
            ? String(localized: "Continue", bundle: .module)
            : String(localized: "Save", bundle: .module)
    }

    public var body: some View {
        sheet.task(id: modelAvailability.phase) { await modelAvailability.refresh() }
    }

    #if os(macOS)
    private var sheet: some View {
        BrevDialog(
            Self.title,
            subtitle: mode == .firstRun ? Self.explanation : nil,
            systemImage: "lock.shield"
        ) {
            VStack(alignment: .leading, spacing: BrevSpacing.md) { groups }
        } footer: {
            BrevDialogActions(
                // Nothing is on to begin with, so the first time there is nothing to cancel.
                cancelTitle: mode == .firstRun ? nil : String(localized: "Cancel", bundle: .module),
                confirmTitle: saveTitle,
                onCancel: onDismiss,
                onConfirm: save
            )
        }
        .brevDialogSize(width: 560, maxHeight: 720)
    }
    #else
    private var sheet: some View {
        NavigationStack {
            Form {
                if mode == .firstRun {
                    Section {
                        EmptyView()
                    } footer: {
                        Text(verbatim: Self.explanation)
                            .brevFont(.subheadline)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                }
                groups
            }
            .settingsFormChrome()
            .navigationTitle(Self.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if mode == .reviewFromSettings {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(String(localized: "Cancel", bundle: .module), action: onDismiss)
                            .brevBarButton()
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saveTitle, action: save)
                }
            }
        }
    }
    #endif

    // MARK: Choices

    @ViewBuilder
    private var groups: some View {
        SettingsGroup(subtitle: settingsPhoneNote(String(
            localized: "People in Contacts and people you have written to count as people you know. Other senders can't see that you opened their mail. Logos come from the domain the message came from. Gravatar gets the address in scrambled form.",
            bundle: .module
        ))) {
            if showsFormatting {
                SettingsToggleRow(
                    title: String(localized: "Load images from people I know", bundle: .module),
                    subtitle: String(
                        localized: "People in Contacts and people you have written to. Other senders can't see that you opened their mail.",
                        bundle: .module
                    ),
                    isOn: $choices.allowRemoteContentForTrustedSenders
                )
            }
            SettingsToggleRow(
                title: String(localized: "Show company logos", bundle: .module),
                subtitle: String(
                    localized: "Asks the domain the message came from for its logo or website icon.", bundle: .module
                ),
                isOn: $choices.useDomainAvatars
            )
            SettingsToggleRow(
                title: String(localized: "Show photos from Gravatar", bundle: .module),
                subtitle: SenderImagesSection.gravatarNote,
                isOn: $choices.useGravatar
            )
        }
        SettingsGroup(subtitle: settingsPhoneNote(String(
            localized: "Searchable mail is downloaded to this device, except Trash and Spam. Your settings sync through your own iCloud, never your mail or passwords.",
            bundle: .module
        ))) {
            #if os(macOS)
            SettingsToggleRow(
                title: String(localized: "Check mail when no window is open", bundle: .module),
                subtitle: String(localized: "Brev stays in the menu bar.", bundle: .module),
                isOn: $choices.backgroundMailEnabled
            )
            #endif
            SettingsToggleRow(
                title: String(localized: "Make recent mail searchable", bundle: .module),
                subtitle: String(
                    localized: "Downloads recent mail and attachments to this device, except Trash and Spam.",
                    bundle: .module
                ),
                isOn: $choices.backgroundIndexingEnabled
            )
            SettingsToggleRow(
                title: String(localized: "Sync settings with iCloud", bundle: .module),
                subtitle: String(
                    localized: "Signatures, VIP senders, Smart Views and more. Never mail or passwords.", bundle: .module
                ),
                isOn: $choices.iCloudPreferenceSyncEnabled
            )
        }
        // A device without Apple Intelligence has nothing to choose here.
        if appleIntelligenceAvailability.isSelectable { intelligenceGroup }
    }

    private var intelligenceGroup: some View {
        let explanation = onDeviceAIBlockReason?.message
            ?? String(localized: "Helps you write and sums up mail. Everything happens on this device.", bundle: .module)
        return SettingsGroup(subtitle: settingsPhoneNote(explanation)) {
            SettingsToggleRow(
                title: String(localized: "Use Apple Intelligence", bundle: .module),
                subtitle: explanation,
                isOn: onDeviceAIBinding,
                isEnabled: onDeviceAIBlockReason == nil
            )
            if choices.onDeviceAIEnabled, onDeviceAIBlockReason == nil {
                SettingsToggleRow(
                    title: String(localized: "Sum up new mail by itself", bundle: .module),
                    subtitle: String(localized: "Also marks mail that is urgent or needs a reply.", bundle: .module),
                    isOn: $choices.proactiveOnDeviceTriageEnabled
                )
            }
        }
    }

    private var onDeviceAIBinding: Binding<Bool> {
        Binding(
            get: { choices.onDeviceAIEnabled },
            set: { isOn in
                choices.onDeviceAIEnabled = isOn
                if !isOn { choices.proactiveOnDeviceTriageEnabled = false }
            }
        )
    }

    // MARK: Actions

    private func save() {
        let result = choices.apply(
            to: settingsStore,
            relativeTo: initialChoices,
            appleIntelligenceAvailability: appleIntelligenceAvailability
        )
        if let updatedAvatars = result.updatedAvatarPreferences {
            Task { await onAvatarPreferencesChanged(updatedAvatars) }
        }
        if result.aiConfigurationChanged {
            Task { await onAIProviderConfigurationChanged() }
        }
        onDismiss()
    }
}
