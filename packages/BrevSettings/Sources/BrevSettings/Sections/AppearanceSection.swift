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

struct AppearanceSection: View {
    @State private var showsWindowDetails = false
    @Environment(\.settingsSearchTarget) private var searchTarget
    @Environment(\.brevTheme) private var theme
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @AppStorage(AppearancePreferenceKey.transparentMainTitlebar)
    private var transparentMainTitlebar = true
    @Binding var activeTheme: BrevTheme
    @State private var themeSettings: AppearanceThemeSettings
    @State private var windowAppearance: WindowAppearancePreferences
    @State private var mailboxSettings: MailboxViewSettings
    @State private var pickerSlot: BrevTheme?
    @State private var isResetConfirmationPresented = false

    private let appearanceControls = AppearanceControlsPolicy.current
    private let settingsStore: SettingsPersistenceStore

    private var prefersDarkTheme: Bool {
        colorScheme == .dark
    }

    init(
        activeTheme: Binding<BrevTheme>,
        settingsStore: SettingsPersistenceStore = .standard
    ) {
        _activeTheme = activeTheme
        self.settingsStore = settingsStore
        _themeSettings = State(initialValue: settingsStore.appearanceThemeSettings())
        _windowAppearance = State(initialValue: settingsStore.windowAppearancePreferences())
        _mailboxSettings = State(initialValue: settingsStore.mailboxViewSettings())
    }

    var body: some View {
        SectionScaffold(
            title: String(localized: "Appearance", bundle: .module),
            subtitle: appearanceSubtitle
        ) {
            SettingsGroupStack {
                themeGroup
                #if os(macOS)
                DesktopInterfaceSettings(settingsStore: settingsStore)
                #endif
                FontSectionSettings(settingsStore: settingsStore)
                #if os(iOS)
                Section {
                    SettingsMailPreview(settings: mailboxSettings)
                } header: {
                    Text("Mail preview", bundle: .module)
                        .textCase(nil)
                        .brevFont(.footnote)
                        .foregroundStyle(theme.textSecondary.color)
                }
                #endif
                if appearanceControls.showsWindowTranslucencyControls {
                    WindowAppearanceControls(
                        preferences: $windowAppearance,
                        unifiedTitlebar: $transparentMainTitlebar,
                        showsAdvanced: $showsWindowDetails,
                        onChange: { settingsStore.save(windowAppearance) }
                    )
                }

                resetRow
            }
        }
        .defaultAppStorage(settingsStore.defaults)
        .brevDesktopSizing()
        .onChange(of: searchTarget, initial: true) { _, target in
            if target != nil { showsWindowDetails = true }
        }
        .onChange(of: colorScheme) { _, _ in
            applyResolvedTheme()
        }
        .onChange(of: colorSchemeContrast) { _, _ in applyResolvedTheme() }
        .onReceive(NotificationCenter.default.publisher(for: .brevAppearanceThemeSettingsDidChange)) { _ in
            themeSettings = settingsStore.appearanceThemeSettings()
        }
        .sheet(item: $pickerSlot) { slot in
            ThemePickerSheet(
                themeSettings: $themeSettings,
                initialMode: slot.mode,
                onSettingsChanged: persistAndApplyThemeSettings
            )
        }
    }

    @ViewBuilder
    private var resetRow: some View {
        #if os(iOS)
        Section {
            Button(role: .destructive) {
                isResetConfirmationPresented = true
            } label: {
                Text("Reset to Defaults", bundle: .module)
            }
            .confirmationDialog(
                String(localized: "Reset appearance to defaults?", bundle: .module),
                isPresented: $isResetConfirmationPresented,
                titleVisibility: .visible
            ) {
                Button(String(localized: "Reset Appearance", bundle: .module), role: .destructive) {
                    resetToDefaults()
                }
                Button(String(localized: "Cancel", bundle: .module), role: .cancel) {}
            } message: {
                Text(resetMessage)
            }
        } footer: {
            Text(resetMessage)
                .brevFont(.footnote)
                .foregroundStyle(theme.textSecondary.color)
        }
        .listRowBackground(theme.bgPrimary.color)
        #else
        macResetRow
        #endif
    }

    private var macResetRow: some View {
        HStack {
            Spacer(minLength: 0)
            SettingsButton(String(localized: "Reset to Defaults", bundle: .module)) {
                isResetConfirmationPresented = true
            }
            .help(resetMessage)
            .confirmationDialog(
                String(localized: "Reset appearance to defaults?", bundle: .module),
                isPresented: $isResetConfirmationPresented,
                titleVisibility: .visible
            ) {
                Button(String(localized: "Reset Appearance", bundle: .module), role: .destructive) {
                    resetToDefaults()
                }
                Button(String(localized: "Cancel", bundle: .module), role: .cancel) {}
            } message: {
                Text(resetMessage)
            }
        }
    }

    private var resetMessage: String {
        #if os(macOS)
        String(
            localized: "Restores the default themes, accent, window style, text size, density, and fonts.",
            bundle: .module
        )
        #else
        String(localized: "Restores the default themes, accent, and fonts.", bundle: .module)
        #endif
    }

    private func resetToDefaults() {
        AppearanceReset.apply(to: settingsStore)
        themeSettings = settingsStore.appearanceThemeSettings()
        windowAppearance = settingsStore.windowAppearancePreferences()
        mailboxSettings = settingsStore.mailboxViewSettings()
        transparentMainTitlebar = true
        applyResolvedTheme()
        NotificationCenter.default.post(name: .brevAppearanceThemeSettingsDidChange, object: nil)
    }

    private var appearanceSubtitle: String {
        #if os(macOS)
        String(localized: "Choose Brev's colors and window style.", bundle: .module)
        #else
        String(localized: "Choose Brev's colors.", bundle: .module)
        #endif
    }

    private var themeGroup: some View {
        SettingsGroup(
            title: String(localized: "Color and themes", bundle: .module),
            subtitle: String(localized: "Choose how Brev follows your system and colors its controls.", bundle: .module),
            symbolName: "paintpalette"
        ) {
            SettingsRowStack {
                SettingsSegmentedRow(
                    symbolName: "circle.lefthalf.filled",
                    title: String(localized: "Mode", bundle: .module),
                    subtitle: themeSettings.mode.subtitle,
                    selection: themeSettingsBinding(for: \.mode)
                ) {
                    ForEach(AppearanceThemeMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }

                themePairRow
                    .id(String(localized: "Themes", bundle: .module))

                accentColorRow
            }
        }
    }

    @ViewBuilder
    private var accentColorRow: some View {
        #if os(iOS)
        iOSAccentRows
        #else
        macAccentColorRow
        #endif
    }

    #if os(iOS)
    /// Accent source as a native menu row; the custom color and the way back
    /// to the theme accent follow as plain rows.
    @ViewBuilder
    private var iOSAccentRows: some View {
        Picker(selection: accentSourceBinding) {
            ForEach(AppearanceAccentSource.availableSources) { source in
                Text(source.title).tag(source)
            }
        } label: {
            HStack(spacing: BrevSpacing.sm) {
                accentSample
                Text("Accent", bundle: .module)
                    .foregroundStyle(theme.textPrimary.color)
            }
        }
        .pickerStyle(.menu)
        .tint(theme.textSecondary.color)
        .id(String(localized: "Accent source", bundle: .module))
        .accessibilityLabel(String(localized: "Accent source", bundle: .module))
        .accessibilityHint(accentColorSubtitle)
        if themeSettings.accentSource == .custom {
            ColorPicker(
                String(localized: "Accent color", bundle: .module),
                selection: accentColorBinding,
                supportsOpacity: false
            )
        }
        if themeSettings.accentSource != .theme {
            Button(String(localized: "Follow theme", bundle: .module)) {
                updateThemeSettings { $0.accentSource = .theme }
            }
            .foregroundStyle(theme.accent.color)
        }
    }
    #endif

    @ViewBuilder
    private var macAccentColorRow: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: BrevSpacing.sm) {
                accentColorLabel
                accentColorControls
                    .settingsStackedControl(isMenu: true)
            }
        } else {
            #if os(iOS)
            HStack(alignment: .center, spacing: BrevSpacing.md) {
                accentColorLabel.frame(maxWidth: .infinity, alignment: .leading)
                accentColorControls.fixedSize()
                    .padding(.trailing, -SettingsLayout.menuButtonInset)
            }
            #else
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: BrevSpacing.md) {
                    accentColorLabel
                    Spacer(minLength: BrevSpacing.md)
                    accentColorControls
                }

                VStack(alignment: .leading, spacing: BrevSpacing.sm) {
                    accentColorLabel
                    accentColorControls
                        .settingsStackedControl(isMenu: true)
                }
            }
            #endif
        }
    }

    private var accentColorLabel: some View {
        SettingsRowLabel(
            symbolName: "paintbrush.pointed",
            title: String(localized: "Accent", bundle: .module),
            subtitle: accentColorSubtitle
        )
        .id(String(localized: "Accent color", bundle: .module))
    }

    private var accentSample: some View {
        Circle().fill(activeTheme.semanticAccent.color)
            .frame(width: 16, height: 16)
            .accessibilityHidden(true)
    }

    private var accentColorControls: some View {
        VStack(alignment: .trailing, spacing: BrevSpacing.sm) {
            HStack(spacing: BrevSpacing.sm) {
                accentSample
                Picker(String(localized: "Accent source", bundle: .module), selection: accentSourceBinding) {
                    ForEach(AppearanceAccentSource.availableSources) { source in
                        Text(source.title).tag(source)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .id(String(localized: "Accent source", bundle: .module))
            }

            if themeSettings.accentSource == .custom {
                ColorPicker(
                    String(localized: "Accent color", bundle: .module),
                    selection: accentColorBinding,
                    supportsOpacity: false
                )
                .fixedSize(horizontal: false, vertical: true)
            }

            if themeSettings.accentSource != .theme {
                #if os(macOS)
                SettingsButton(String(localized: "Follow theme", bundle: .module), style: .tertiary) {
                    updateThemeSettings { $0.accentSource = .theme }
                }
                #else
                Button(String(localized: "Follow theme", bundle: .module)) {
                    updateThemeSettings { $0.accentSource = .theme }
                }
                .buttonStyle(.borderless)
                .foregroundStyle(theme.textPrimary.color)
                #endif
            }
        }
    }

    private var accentColorSubtitle: String {
        switch themeSettings.accentSource {
        case .theme:
            String(localized: "Follows \(effectiveBaseTheme.name) and changes with your theme.", bundle: .module)
        case .system:
            #if os(macOS)
            String(localized: "Uses the macOS accent, adjusted for readable controls.", bundle: .module)
            #else
            String(localized: "Follows \(effectiveBaseTheme.name) and changes with your theme.", bundle: .module)
            #endif
        case .custom:
            String(localized: "Your color is saved unchanged. Controls adjust for contrast when needed.", bundle: .module)
        }
    }

    private var accentSourceBinding: Binding<AppearanceAccentSource> {
        Binding(
            get: {
                #if os(iOS)
                themeSettings.accentSource == .system ? .theme : themeSettings.accentSource
                #else
                themeSettings.accentSource
                #endif
            },
            set: { source in
                updateThemeSettings {
                    if source == .custom, $0.accentHex == nil {
                        $0.accentHex = activeTheme.accent.hex
                    }
                    $0.accentSource = source
                }
            }
        )
    }

    private var effectiveBaseTheme: BrevTheme {
        themeSettings.selectedTheme(
            for: themeSettings.resolvedThemeMode(prefersDark: prefersDarkTheme)
        )
    }

    private var themePairRow: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: BrevSpacing.md) {
                themeChoice(.light)
                themeChoice(.dark)
            }

            VStack(alignment: .leading, spacing: BrevSpacing.sm) {
                themeChoice(.light)
                themeChoice(.dark)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func themeChoice(_ mode: BrevThemeMode) -> some View {
        let candidate = themeSettings.selectedTheme(for: mode)
        return Button { pickerSlot = candidate } label: {
            HStack(spacing: BrevSpacing.sm) {
                SelectedThemeSummary(
                    label: mode == .light ? String(localized: "Light", bundle: .module) : String(
                        localized: "Dark",
                        bundle: .module
                    ),
                    candidate: candidate
                )
                Spacer(minLength: BrevSpacing.xs)
                Image(systemName: "chevron.right")
                    .brevFont(.caption)
                    .foregroundStyle(theme.textTertiary.color)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func themeSettingsBinding<Value>(
        for keyPath: WritableKeyPath<AppearanceThemeSettings, Value>
    ) -> Binding<Value> {
        Binding(
            get: { themeSettings[keyPath: keyPath] },
            set: { newValue in
                updateThemeSettings { $0[keyPath: keyPath] = newValue }
            }
        )
    }

    private var accentColorBinding: Binding<Color> {
        Binding(
            get: {
                AccentColorCodec.color(from: themeSettings.accentHex ?? activeTheme.accent.hex)
            },
            set: { color in
                updateThemeSettings {
                    $0.accentHex = AccentColorCodec.hex(from: color)
                    $0.accentSource = .custom
                }
            }
        )
    }

    private func updateThemeSettings(
        _ mutate: (inout AppearanceThemeSettings) -> Void
    ) {
        mutate(&themeSettings)
        persistAndApplyThemeSettings()
    }

    private func persistAndApplyThemeSettings() {
        settingsStore.save(themeSettings)
        applyResolvedTheme()
    }

    private func applyResolvedTheme() {
        activeTheme = themeSettings.resolvedTheme(
            in: BrevTheme.brevBuiltIns,
            prefersDark: prefersDarkTheme,
            increasedContrast: colorSchemeContrast == .increased
        )
    }
}

private struct SelectedThemeSummary: View {
    @Environment(\.brevTheme) private var theme
    let label: String
    let candidate: BrevTheme

    var body: some View {
        HStack(spacing: BrevSpacing.xs) {
            ThemeSwatch(candidate: candidate)
                .frame(width: 58, height: 40)

            VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                Text(label)
                    .brevFont(.caption)
                    .foregroundStyle(theme.textTertiary.color)
                Text(candidate.name)
                    .brevFont(.footnote)
                    .foregroundStyle(theme.textPrimary.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(String(localized: "\(label) theme, \(candidate.name)", bundle: .module))
    }
}

struct ThemePickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.brevTheme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Binding var themeSettings: AppearanceThemeSettings
    @State private var selectedMode: BrevThemeMode
    let onSettingsChanged: () -> Void

    private var modeLabel: String {
        selectedMode == .dark ? String(localized: "Dark", bundle: .module) : String(localized: "Light", bundle: .module)
    }

    private var columns: [GridItem] {
        dynamicTypeSize.isAccessibilitySize
            ? [GridItem(.flexible())]
            : [GridItem(.adaptive(minimum: 145, maximum: 240), spacing: BrevSpacing.sm)]
    }

    init(
        themeSettings: Binding<AppearanceThemeSettings>,
        initialMode: BrevThemeMode,
        onSettingsChanged: @escaping () -> Void
    ) {
        _themeSettings = themeSettings
        _selectedMode = State(initialValue: initialMode)
        self.onSettingsChanged = onSettingsChanged
    }

    private var candidates: [BrevTheme] {
        BrevTheme.brevBuiltIns.filter { $0.mode == selectedMode }
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: BrevSpacing.md) {
                Text(
                    "Pick one light and one dark palette. Brev uses the appropriate theme for the selected mode.",
                    bundle: .module
                )
                .brevFont(.subheadline)
                .foregroundStyle(theme.textSecondary.color)
                .fixedSize(horizontal: false, vertical: true)

                Picker(String(localized: "Theme appearance", bundle: .module), selection: $selectedMode) {
                    Text("Light", bundle: .module).tag(BrevThemeMode.light)
                    Text("Dark", bundle: .module).tag(BrevThemeMode.dark)
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                ScrollView {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: BrevSpacing.sm) {
                        ForEach(candidates) { candidate in
                            Button {
                                themeSettings.selectTheme(candidate)
                                onSettingsChanged()
                            } label: {
                                ThemeTile(
                                    candidate: candidate,
                                    isSelected: themeSettings.selectedTheme(for: selectedMode).id == candidate.id
                                )
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(String(
                                localized: "\(candidate.name), \(modeLabel) theme",
                                bundle: .module
                            ))
                            .accessibilityValue(
                                themeSettings.selectedTheme(for: selectedMode).id == candidate.id
                                    ? String(localized: "Selected", bundle: .module)
                                    : ""
                            )
                        }
                    }
                }
            }
            .padding(BrevSpacing.lg)
            .background(theme.bgSecondary.color.ignoresSafeArea())
            .tint(theme.semanticAccent.color)
            .navigationTitle(String(localized: "Choose themes", bundle: .module))
            #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
            #endif
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(String(localized: "Done", bundle: .module)) { dismiss() }
                            .foregroundStyle(theme.textPrimary.color)
                    }
                }
        }
        #if os(macOS)
        .frame(minWidth: 620, minHeight: 520)
        #else
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        #endif
    }
}

enum AppearancePreferenceKey {
    static let transparentMainTitlebar = "window.transparentMainTitlebar"
}

private struct ThemeTile: View {
    @Environment(\.brevTheme) private var theme
    let candidate: BrevTheme
    let isSelected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            ThemeSwatch(candidate: candidate)
                .frame(height: 66)
            HStack(spacing: BrevSpacing.xs) {
                Text(candidate.name)
                    .brevFont(.footnote)
                    .foregroundStyle(theme.textPrimary.color)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(theme.semanticAccent.color)
                }
            }
        }
        .padding(.horizontal, BrevSpacing.sm)
        .padding(.vertical, BrevSpacing.sm)
        .background(isSelected ? theme.selection.color : theme.bgPrimary.color)
        .clipShape(RoundedRectangle(cornerRadius: BrevRadius.md))
        .overlay {
            RoundedRectangle(cornerRadius: BrevRadius.md)
                .strokeBorder(isSelected ? theme.semanticAccent.color : theme.border.color, lineWidth: isSelected ? 2 : 1)
        }
        .contentShape(RoundedRectangle(cornerRadius: BrevRadius.md))
    }
}

private struct ThemeSwatch: View {
    let candidate: BrevTheme

    var body: some View {
        let accent = candidate.withActionAccent.readableAccent.color
        GeometryReader { proxy in
            let unit = proxy.size.height / 10
            HStack(spacing: unit) {
                VStack(spacing: unit) {
                    Capsule().fill(accent)
                    Capsule().fill(candidate.textSecondary.color.opacity(0.6))
                    Capsule().fill(candidate.textSecondary.color.opacity(0.6))
                }
                .padding(unit)
                .frame(width: proxy.size.width * 0.30)
                .background(candidate.bgSecondary.color)
                VStack(alignment: .leading, spacing: unit) {
                    Capsule().fill(candidate.textPrimary.color).frame(width: proxy.size.width * 0.33)
                    HStack(spacing: unit) {
                        Circle().fill(accent)
                        Capsule().fill(candidate.textSecondary.color).frame(height: unit)
                    }
                    .padding(unit * 0.6)
                    .background(candidate.selection.color, in: RoundedRectangle(cornerRadius: unit * 0.6))
                    Capsule().fill(candidate.textSecondary.color.opacity(0.65))
                }
                .padding(.vertical, unit * 1.4)
                .padding(.trailing, unit)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .background(candidate.bgPrimary.color)
        .clipShape(RoundedRectangle(cornerRadius: BrevRadius.sm))
        .overlay(RoundedRectangle(cornerRadius: BrevRadius.sm).strokeBorder(candidate.border.color))
        .accessibilityHidden(true)
    }
}

#if os(macOS)
/// One control pair for desktop content and interface sizing, backed by existing preferences.
struct DesktopInterfaceSettings: View {
    @AppStorage private var textSizeRaw: String
    @AppStorage private var densityRaw: String
    private let settingsStore: SettingsPersistenceStore

    init(settingsStore: SettingsPersistenceStore = .standard) {
        self.settingsStore = settingsStore
        _textSizeRaw = AppStorage(wrappedValue: MailboxTextSize.medium.rawValue,
                                  MailboxViewPreferenceKey.textSize, store: settingsStore.defaults)
        _densityRaw = AppStorage(wrappedValue: MailboxListDensity.platformDefault.rawValue,
                                 MailboxViewPreferenceKey.listDensity, store: settingsStore.defaults)
    }

    var body: some View {
        SettingsGroup(
            title: String(localized: "Text and spacing", bundle: .module),
            subtitle: String(localized: "Customize the whole desktop app without changing message formatting.", bundle: .module),
            symbolName: "textformat.size"
        ) {
            SettingsEqualWidthSegmentedRow(
                symbolName: "textformat.size",
                title: String(localized: "Text size", bundle: .module),
                subtitle: String(localized: "Applies to sidebars, lists, reading, composing, and settings.", bundle: .module),
                selection: $textSizeRaw,
                segments: MailboxTextSize.allCases.map { SettingsSegment(title: $0.title, value: $0.rawValue) },
                controlWidth: SettingsLayout.segmentedControlWidth
            )
            SettingsEqualWidthSegmentedRow(
                symbolName: "rectangle.compress.vertical",
                title: String(localized: "Interface density", bundle: .module),
                subtitle: String(
                    localized: "Adjust spacing in sidebars, mail views, and settings independently of text size.",
                    bundle: .module
                ),
                selection: $densityRaw,
                segments: MailboxListDensity.allCases.map { SettingsSegment(title: $0.title, value: $0.rawValue) },
                controlWidth: SettingsLayout.segmentedControlWidth
            )
            SettingsMailPreview(settings: previewSettings)
        }
    }

    private var previewSettings: MailboxViewSettings {
        var settings = settingsStore.mailboxViewSettings()
        settings.textSize = MailboxTextSize(rawValue: textSizeRaw) ?? .medium
        settings.listDensity = MailboxListDensity(rawValue: densityRaw) ?? .comfortable
        return settings
    }
}
#endif

/// Restores every preference the Appearance pane owns to its shipped default.
enum AppearanceReset {
    static func apply(to store: SettingsPersistenceStore) {
        store.save(AppearanceThemeSettings.defaults)
        // Clear override keys rather than writing `.solid` so macOS 26 returns
        // to automatic native Liquid Glass instead of an explicit Off choice.
        store.resetWindowAppearancePreferences()
        store.defaults.set(true, forKey: AppearancePreferenceKey.transparentMainTitlebar)
        for section in BrevFontSection.allCases {
            store.defaults.removeObject(forKey: section.preferenceKey)
        }
        // Without this, cleared list and reader fonts fall back to the old message font.
        store.defaults.removeObject(forKey: MailboxViewPreferenceKey.fontFamily)
        #if os(macOS)
        store.defaults.removeObject(forKey: MailboxViewPreferenceKey.textSize)
        store.defaults.removeObject(forKey: MailboxViewPreferenceKey.listDensity)
        #endif
    }
}
