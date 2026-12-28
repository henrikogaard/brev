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
        SectionScaffold(title: String(localized: "Appearance", bundle: .module)) {
            SettingsGroupStack {
                themeGroup
                #if os(macOS)
                DesktopInterfaceSettings(settingsStore: settingsStore)
                #else
                SettingsGroup(
                    title: String(localized: "Fonts", bundle: .module), subtitle: "", symbolName: "textformat"
                ) {
                    FontSettingsRows(settingsStore: settingsStore)
                }
                Section {
                    SettingsMailPreview(settings: mailboxSettings)
                } header: {
                    Text("Mail preview", bundle: .module)
                        .textCase(nil)
                        .brevFont(.footnote)
                        .foregroundStyle(theme.textSecondary.color)
                }
                #endif
                SettingsGroup(
                    title: String(localized: "Calendar", bundle: .module), subtitle: "", symbolName: "calendar"
                ) {
                    ClockFormatSettingsRow(settingsStore: settingsStore)
                }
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

    private var themeGroup: some View {
        SettingsGroup(
            title: String(localized: "Color and themes", bundle: .module),
            subtitle: "",
            symbolName: "paintpalette"
        ) {
            SettingsRowStack {
                SettingsSegmentedRow(
                    symbolName: "circle.lefthalf.filled",
                    title: String(localized: "Mode", bundle: .module),
                    subtitle: "",
                    selection: themeSettingsBinding(for: \.mode),
                    segments: AppearanceThemeMode.allCases.map { BrevSegment($0.title, value: $0) }
                )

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

    @ViewBuilder
    private var accentOptions: some View {
        ForEach(AppearanceAccentSource.availableSources) { source in
            Text(source.title).tag(AppearanceAccentChoice.source(source))
        }
        Divider()
        ForEach(AppearanceAccentPreset.allCases) { preset in
            Label {
                Text(preset.title)
            } icon: {
                Image(systemName: "circle.fill")
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(preset.color(for: activeTheme.mode).color)
            }
            .tag(AppearanceAccentChoice.preset(preset))
        }
    }

    #if os(iOS)
    /// Accent source as a native menu row; a custom color follows as its own row.
    @ViewBuilder
    private var iOSAccentRows: some View {
        Picker(selection: accentSourceBinding) {
            accentOptions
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
        if AppearanceAccentChoice(themeSettings) == .source(.custom) {
            ColorPicker(
                String(localized: "Accent color", bundle: .module),
                selection: accentColorBinding,
                supportsOpacity: false
            )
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
            subtitle: ""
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
                    accentOptions
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
                .id(String(localized: "Accent source", bundle: .module))
            }

            if AppearanceAccentChoice(themeSettings) == .source(.custom) {
                ColorPicker(
                    String(localized: "Accent color", bundle: .module),
                    selection: accentColorBinding,
                    supportsOpacity: false
                )
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var accentSourceBinding: Binding<AppearanceAccentChoice> {
        Binding(
            get: { AppearanceAccentChoice(themeSettings) },
            set: { choice in
                updateThemeSettings { choice.apply(to: &$0, fallbackHex: activeTheme.accent.hex) }
            }
        )
    }

    /// The two themes Brev switches between, as they look.
    private var themePairRow: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: BrevSpacing.lg))
            : AnyLayout(HStackLayout(alignment: .top, spacing: BrevSpacing.md))
        return layout {
            themeChoice(.light)
            themeChoice(.dark)
        }
        .padding(.vertical, BrevSpacing.xs)
    }

    private func themeChoice(_ mode: BrevThemeMode) -> some View {
        let candidate = themeSettings.preview(
            of: themeSettings.selectedTheme(for: mode),
            increasedContrast: colorSchemeContrast == .increased
        )
        return Button { pickerSlot = candidate } label: {
            VStack(alignment: .leading, spacing: BrevSpacing.sm) {
                ThemeSwatch(candidate: candidate)
                    .frame(height: 88)
                HStack(alignment: .firstTextBaseline, spacing: BrevSpacing.xs) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(candidate.mode.pickerLabel)
                            .brevFont(.footnote)
                            .foregroundStyle(theme.textSecondary.color)
                        Text(candidate.name)
                            .brevFont(.body)
                            .foregroundStyle(theme.textPrimary.color)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: BrevSpacing.xs)
                    Image(systemName: "chevron.right")
                        .brevFont(.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
            .accessibilityElement(children: .combine)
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
                    $0.accentPreset = nil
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

enum AppearanceAccentChoice: Hashable {
    case source(AppearanceAccentSource)
    case preset(AppearanceAccentPreset)

    init(_ settings: AppearanceThemeSettings) {
        if settings.accentSource == .custom, let preset = settings.accentPreset {
            self = .preset(preset)
        } else {
            let source = settings.accentSource
            self = .source(AppearanceAccentSource.availableSources.contains(source) ? source : .theme)
        }
    }

    func apply(to settings: inout AppearanceThemeSettings, fallbackHex: String) {
        switch self {
        case .source(let source):
            settings.accentSource = source
            if source == .custom {
                settings.accentPreset = nil
                settings.accentHex = settings.accentHex ?? fallbackHex
            }
        case .preset(let preset):
            settings.accentSource = .custom
            settings.accentPreset = preset
        }
    }
}

private extension BrevThemeMode {
    var pickerLabel: String {
        self == .light ? String(localized: "Light", bundle: .module) : String(localized: "Dark", bundle: .module)
    }
}

/// Keep only edits in the sheet. Dismissal drops them and Apply preserves unrelated settings changes.
struct ThemePickerDraft {
    var filter: BrevThemeMode?
    var query = ""
    private var choices: [BrevThemeMode: BrevTheme] = [:]

    init(filter: BrevThemeMode?) {
        self.filter = filter
    }

    func candidates(in group: BrevThemeGroup) -> [BrevTheme] {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return BrevTheme.brevBuiltIns.filter {
            $0.group == group && (filter == nil || $0.mode == filter)
                && (search.isEmpty || $0.name.localizedStandardContains(search))
        }
    }

    mutating func select(_ candidate: BrevTheme) {
        choices[candidate.mode] = candidate
    }

    mutating func reset(_ mode: BrevThemeMode) {
        select(AppearanceThemeSettings.defaults.selectedTheme(for: mode))
    }

    func applying(to settings: AppearanceThemeSettings) -> AppearanceThemeSettings {
        var result = settings
        for candidate in choices.values {
            result.selectTheme(candidate)
        }
        return result
    }
}

extension AppearanceThemeSettings {
    /// Preview both slots with their resolved accents even when the app is pinned to one mode.
    func preview(of candidate: BrevTheme, increasedContrast: Bool) -> BrevTheme {
        var preview = self
        preview.mode = .followSystem
        preview.selectTheme(candidate)
        return preview.resolvedTheme(prefersDark: candidate.mode == .dark, increasedContrast: increasedContrast)
    }
}

private extension BrevThemeGroup {
    var pickerTitle: String {
        switch self {
        case .neutrals: String(localized: "Neutrals", bundle: .module)
        case .warm: String(localized: "Warm", bundle: .module)
        case .color: String(localized: "Color", bundle: .module)
        case .highContrast: String(localized: "High Contrast", bundle: .module)
        }
    }
}

struct ThemePickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.brevTheme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.colorSchemeContrast) private var contrast
    @Binding var themeSettings: AppearanceThemeSettings
    @State private var draft: ThemePickerDraft
    let onSettingsChanged: () -> Void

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
        _draft = State(initialValue: ThemePickerDraft(filter: initialMode))
        self.onSettingsChanged = onSettingsChanged
    }

    private var preview: AppearanceThemeSettings { draft.applying(to: themeSettings) }

    /// The slots a choice in the list below can change.
    private var previewedModes: [BrevThemeMode] {
        draft.filter.map { [$0] } ?? [.light, .dark]
    }

    var body: some View {
        #if os(macOS)
        BrevDialog(String(localized: "All Themes", bundle: .module), systemImage: "paintpalette", scrolls: false) {
            VStack(spacing: BrevSpacing.md) {
                HStack(spacing: BrevSpacing.md) {
                    modeFilter(expands: false)
                    Spacer(minLength: 0)
                    BrevSearchField(text: $draft.query, prompt: String(localized: "Search themes", bundle: .module))
                        .frame(width: 220)
                }
                choices
            }
            .padding([.horizontal, .top], BrevSpacing.lg)
        } footer: {
            BrevDialogActions(
                cancelTitle: String(localized: "Cancel", bundle: .module),
                confirmTitle: String(localized: "Apply", bundle: .module),
                canConfirm: themeSettings != preview,
                onCancel: { dismiss() },
                onConfirm: apply
            )
        }
        .frame(width: 660)
        .frame(minHeight: 480, idealHeight: 640, maxHeight: 720)
        #else
        NavigationStack {
            VStack(spacing: BrevSpacing.sm) {
                phoneSearch
                modeFilter(expands: true)
                choices
            }
            .padding(BrevSpacing.lg)
            .background(theme.bgPrimary.color.ignoresSafeArea())
            .tint(theme.semanticAccent.color)
            .navigationTitle(String(localized: "All Themes", bundle: .module))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel", bundle: .module)) { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Apply", bundle: .module), action: apply)
                        .keyboardShortcut(.defaultAction)
                        .disabled(themeSettings == preview)
                }
            }
        }
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
        #endif
    }

    #if os(iOS)
    private var phoneSearch: some View {
        HStack(spacing: BrevSpacing.sm) {
            Image(systemName: "magnifyingglass").accessibilityHidden(true)
            TextField(
                String(localized: "Search themes", bundle: .module), text: $draft.query,
                prompt: Text("Search themes", bundle: .module).foregroundStyle(theme.textSecondary.color)
            )
            .foregroundStyle(theme.textPrimary.color)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .submitLabel(.search)
            if !draft.query.isEmpty {
                SettingsIconButton(
                    systemName: "xmark.circle.fill",
                    label: String(localized: "Clear search", bundle: .module)
                ) {
                    draft.query = ""
                }
            }
        }
        .foregroundStyle(theme.textSecondary.color)
        .padding(.leading, BrevSpacing.md)
        .frame(minHeight: BrevHitTarget.minimum)
        .background(theme.bgSecondary.color, in: RoundedRectangle(cornerRadius: BrevRadius.md))
    }
    #endif

    private func modeFilter(expands: Bool) -> some View {
        BrevSegmentedControl(
            String(localized: "Theme appearance", bundle: .module), selection: $draft.filter,
            segments: [
                .init(String(localized: "Theme filter: All", bundle: .module), value: BrevThemeMode?.none),
                .init(String(localized: "Light", bundle: .module), value: .light),
                .init(String(localized: "Dark", bundle: .module), value: .dark)
            ],
            expands: expands
        )
    }

    private var choices: some View {
        GeometryReader { proxy in
            // Let the previews scroll away when the keyboard or large text needs the space.
            let wide = proxy.size.width >= 540 && !dynamicTypeSize.isAccessibilitySize
            let pinned = dynamicTypeSize <= .xLarge && proxy.size.height > (wide || previewedModes.count == 1 ? 240 : 380)
            VStack(spacing: BrevSpacing.sm) {
                if pinned { comparison(wide: wide) }
                ScrollView {
                    if !pinned, draft.query.isEmpty { comparison(wide: wide) }
                    themes
                    if !pinned, !draft.query.isEmpty { comparison(wide: wide) }
                }
                .id(draft.filter)
                .id(draft.query)
                #if os(iOS)
                    .scrollDismissesKeyboard(.interactively)
                #endif
            }
        }
    }

    private func apply() {
        themeSettings = preview
        onSettingsChanged()
        dismiss()
    }

    private func comparison(wide: Bool) -> some View {
        let layout = wide ? AnyLayout(HStackLayout(spacing: BrevSpacing.md)) : AnyLayout(VStackLayout(spacing: BrevSpacing.sm))
        return layout {
            ForEach(previewedModes, id: \.self) { mode in
                let current = preview.selectedTheme(for: mode)
                let resetLabel = mode == .dark ? String(localized: "Reset dark theme", bundle: .module)
                    : String(localized: "Reset light theme", bundle: .module)
                VStack(spacing: BrevSpacing.xs) {
                    HStack(spacing: BrevSpacing.xs) {
                        Text(mode.pickerLabel)
                            .foregroundStyle(theme.textSecondary.color)
                        Text(current.name)
                            .fontWeight(.semibold)
                            .foregroundStyle(theme.textPrimary.color)
                        Spacer(minLength: 0)
                        SettingsIconButton(systemName: "arrow.counterclockwise", label: resetLabel) { draft.reset(mode) }
                            .disabled(current.id == AppearanceThemeSettings.defaults.selectedTheme(for: mode).id)
                    }
                    .brevFont(.subheadline)
                    if dynamicTypeSize.isAccessibilitySize {
                        ThemeSwatch(candidate: resolved(current)).frame(height: 66)
                    } else {
                        ThemeMailPreview(candidate: resolved(current))
                    }
                }
            }
        }
    }

    private var themes: some View {
        let groups = BrevThemeGroup.allCases.map { (group: $0, items: draft.candidates(in: $0)) }.filter { !$0.items.isEmpty }
        return LazyVStack(alignment: .leading, spacing: BrevSpacing.sm) {
            if groups.isEmpty {
                Text("No matching themes", bundle: .module)
                    .foregroundStyle(theme.textSecondary.color)
                    .frame(maxWidth: .infinity)
            }
            ForEach(groups, id: \.group) { group, items in
                Text(group.pickerTitle)
                    .brevFont(.headline)
                    .foregroundStyle(theme.textPrimary.color)
                    .accessibilityAddTraits(.isHeader)
                    .padding(.top, BrevSpacing.sm)
                LazyVGrid(columns: columns, alignment: .leading, spacing: BrevSpacing.sm) {
                    ForEach(items) { candidate in
                        let selected = preview.selectedTheme(for: candidate.mode).id == candidate.id
                        Button {
                            draft.select(candidate)
                        } label: {
                            ThemeTile(candidate: resolved(candidate), isSelected: selected)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(candidate.name)
                        .accessibilityValue(candidate.mode.pickerLabel)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
        }
    }

    private func resolved(_ candidate: BrevTheme) -> BrevTheme {
        themeSettings.preview(of: candidate, increasedContrast: contrast == .increased)
    }
}

enum AppearancePreferenceKey {
    static let transparentMainTitlebar = "window.transparentMainTitlebar"
}

/// Local sample mail keeps the selected row, reader and action on the same canvas.
private struct ThemeMailPreview: View {
    let candidate: BrevTheme

    var body: some View {
        HStack(spacing: BrevSpacing.sm) {
            VStack(alignment: .leading, spacing: BrevSpacing.sm) {
                Text("Alex Morgan", bundle: .module)
                    .fontWeight(.semibold)
                    .padding(BrevSpacing.sm)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(candidate.selection.color)
                    .overlay(alignment: .leading) { candidate.accent.color.frame(width: 2) }
                    .clipShape(RoundedRectangle(cornerRadius: BrevRadius.sm))
                Text("Design team", bundle: .module)
                    .padding(.horizontal, BrevSpacing.sm)
            }
            .fixedSize(horizontal: true, vertical: false)
            candidate.separator.color.frame(width: 1)
            VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                HStack(spacing: BrevSpacing.xs) {
                    Text("Updated project notes", bundle: .module)
                        .fontWeight(.semibold)
                        .lineLimit(2)
                    Spacer(minLength: 0)
                    Image(systemName: "arrowshape.turn.up.left")
                        .foregroundStyle(candidate.accent.color)
                        .padding(BrevSpacing.xs)
                        .background(candidate.bgSecondary.color, in: RoundedRectangle(cornerRadius: BrevRadius.sm))
                }
                Text("Thanks for the update. I'll send the details before our next meeting.", bundle: .module)
                    .foregroundStyle(candidate.textSecondary.color)
                    .lineLimit(3)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .brevFont(.caption)
        .foregroundStyle(candidate.textPrimary.color)
        .padding(BrevSpacing.sm)
        .background(candidate.bgPrimary.color)
        .clipShape(RoundedRectangle(cornerRadius: BrevRadius.md))
        .overlay(RoundedRectangle(cornerRadius: BrevRadius.md).strokeBorder(candidate.border.color))
        .accessibilityHidden(true)
    }
}

private struct ThemeTile: View {
    @Environment(\.brevTheme) private var theme
    let candidate: BrevTheme
    let isSelected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            ThemeSwatch(candidate: candidate)
                .frame(height: 48)
            HStack(spacing: BrevSpacing.xs) {
                Image(systemName: candidate.mode == .light ? "sun.max" : "moon")
                    .brevFont(.caption)
                    .foregroundStyle(theme.textSecondary.color)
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
        .background(isSelected ? theme.selection.color : theme.bgSecondary.color)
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
        let accent = candidate.accent.color
        GeometryReader { proxy in
            let unit = proxy.size.height / 10
            HStack(spacing: 0) {
                VStack(spacing: unit) {
                    Capsule().fill(candidate.textPrimary.color)
                        .padding(unit * 0.6)
                        .background(candidate.selection.color)
                        .overlay(alignment: .leading) { accent.frame(width: 2) }
                    Capsule().fill(candidate.textSecondary.color.opacity(0.6))
                    Capsule().fill(candidate.textSecondary.color.opacity(0.6))
                }
                .padding(unit)
                .frame(width: proxy.size.width * 0.40)
                candidate.separator.color.frame(width: 1)
                VStack(alignment: .leading, spacing: unit) {
                    Capsule().fill(candidate.textPrimary.color).frame(width: proxy.size.width * 0.33)
                    HStack(spacing: unit) {
                        Circle().fill(accent)
                        Capsule().fill(candidate.textSecondary.color).frame(height: unit)
                    }
                    .padding(unit * 0.6)
                    .background(candidate.bgSecondary.color, in: RoundedRectangle(cornerRadius: unit * 0.6))
                    Capsule().fill(candidate.textSecondary.color.opacity(0.65))
                }
                .padding(.vertical, unit * 1.4)
                .padding(.horizontal, unit)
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
/// Text size, spacing and font for the whole Mac app, with a sample of the result.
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
            subtitle: "",
            symbolName: "textformat.size"
        ) {
            SettingsSegmentedRow(
                symbolName: "textformat.size",
                title: String(localized: "Text size", bundle: .module),
                subtitle: "",
                selection: $textSizeRaw,
                segments: MailboxTextSize.allCases.map { BrevSegment($0.title, value: $0.rawValue) },
                controlWidth: SettingsLayout.segmentedControlWidth
            )
            SettingsSegmentedRow(
                symbolName: "rectangle.compress.vertical",
                title: String(localized: "Interface density", bundle: .module),
                subtitle: "",
                selection: $densityRaw,
                segments: MailboxListDensity.allCases.map { BrevSegment($0.title, value: $0.rawValue) },
                controlWidth: SettingsLayout.segmentedControlWidth
            )
            FontSettingsRows(settingsStore: settingsStore)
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
