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

/// Simple coverage choices mapped to the existing stored material preferences.
enum WindowTransparencySelection: CaseIterable, Identifiable {
    case off, sidebars, fullWindows

    var id: Self { self }

    init(_ preferences: WindowAppearancePreferences) {
        self = preferences.mode == .solid ? .off : preferences.scope == .sidebarOnly ? .sidebars : .fullWindows
    }

    var title: String {
        switch self {
        case .off: String(localized: "Off", bundle: .module)
        case .sidebars: String(localized: "Sidebars only", bundle: .module)
        case .fullWindows: String(localized: "Full windows", bundle: .module)
        }
    }

    var detail: String {
        switch self {
        case .off: String(localized: "All window backgrounds are solid.", bundle: .module)
        case .sidebars:
            String(localized: "Only the Mail and Settings sidebars are transparent. Messages and compose windows stay solid.",
                   bundle: .module)
        case .fullWindows:
            String(
                localized: "Applies to Mail, Settings, compose windows, and messages opened in separate windows.",
                bundle: .module
            )
        }
    }

    func apply(to preferences: inout WindowAppearancePreferences) {
        if self == .off {
            preferences.mode = .solid
        } else {
            if preferences.mode == .solid { preferences.mode = .subtle }
            preferences.scope = self == .sidebars ? .sidebarOnly : .allWindows
        }
    }
}

/// How much of what is behind them Brev's windows let through. The window with
/// these controls shows each change right away.
struct WindowAppearanceControls: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Binding var preferences: WindowAppearancePreferences
    @Binding var unifiedTitlebar: Bool

    private var selection: WindowTransparencySelection { WindowTransparencySelection(preferences) }

    var body: some View {
        SettingsGroup(title: String(localized: "Window transparency", bundle: .module)) {
            SettingsSegmentedRow(
                title: String(localized: "Transparency", bundle: .module),
                subtitle: selection.detail,
                selection: Binding(get: { selection }, set: { $0.apply(to: &preferences) })
            ) {
                ForEach(WindowTransparencySelection.allCases) { Text($0.title).tag($0) }
            }

            if selection != .off {
                opacityRow(
                    String(localized: "Sidebar background opacity", bundle: .module),
                    value: $preferences.sidebarOpacity,
                    range: WindowAppearancePreferences.sidebarOpacityRange
                )
                if selection == .fullWindows {
                    opacityRow(
                        String(localized: "Window background opacity", bundle: .module),
                        value: $preferences.surfaceOpacity,
                        range: WindowAppearancePreferences.surfaceOpacityRange
                    )
                }
                SettingsPickerRow(
                    title: String(localized: "Background effect", bundle: .module),
                    selection: $preferences.mode
                ) {
                    ForEach(WindowTranslucencyMode.allCases.filter { $0 != .solid }) { Text($0.title).tag($0) }
                }
                .disabled(reduceTransparency)
            }

            SettingsToggleRow(
                title: String(localized: "Unified title bar", bundle: .module),
                subtitle: String(
                    localized: "Extend content behind the title bar. This does not change transparency.",
                    bundle: .module
                ),
                isOn: $unifiedTitlebar
            )

            if reduceTransparency {
                SettingsInfoCallout(
                    symbolName: "accessibility",
                    message: String(
                        localized: "macOS Reduce Transparency is enabled. Backgrounds stay solid until it is turned off in System Settings.",
                        bundle: .module
                    ),
                    tone: .warning
                )
            }
        }
    }

    private func opacityRow(_ title: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        let percent = Int((value.wrappedValue * 100).rounded())
        return HStack(spacing: BrevSpacing.md) {
            SettingsRowLabel(title: title)
                .frame(maxWidth: .infinity, alignment: .leading)
            Slider(value: value, in: range)
                .frame(width: SettingsLayout.trailingControlWidth)
                .accessibilityLabel(title)
                .accessibilityValue(String(localized: "\(percent)% opaque", bundle: .module))
            Text(verbatim: (Double(percent) / 100).formatted(.percent.precision(.fractionLength(0))))
                .brevFont(.callout)
                .monospacedDigit()
                .foregroundStyle(theme.textSecondary.color)
                .frame(minWidth: 40, alignment: .trailing)
                .accessibilityHidden(true)
        }
        .disabled(reduceTransparency)
    }
}
