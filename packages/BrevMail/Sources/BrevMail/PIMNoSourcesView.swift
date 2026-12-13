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
import BrevSettings
import BrevThemes
import SwiftUI

/// The shared empty state for Calendar, Contacts and Tasks without sources.
struct PIMNoSourcesView: View {
    @Environment(\.brevTheme) private var theme

    let kind: PIMNoSourcesPresentation.Kind
    let symbol: String
    /// Opens the Settings pane; nil hides the button.
    let onOpenSettings: ((SettingsSection) -> Void)?

    var body: some View {
        let copy = PIMNoSourcesPresentation.copy(for: kind)
        #if os(macOS)
        VStack(spacing: BrevSpacing.xl) {
            Image(systemName: symbol)
                .font(.system(size: 48, weight: .regular))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(theme.semanticAccent.color)
                .accessibilityHidden(true)
            VStack(spacing: BrevSpacing.sm) {
                Text(copy.title)
                    .brevFont(.title, desktopSize: 24)
                    .foregroundStyle(theme.textPrimary.color)
                    .accessibilityAddTraits(.isHeader)
                Text(copy.message)
                    .brevFont(.body, desktopSize: 15)
                    .foregroundStyle(theme.textSecondary.color)
            }
            if let onOpenSettings {
                BrevButton(verbatim: copy.actionTitle) {
                    onOpenSettings(PIMNoSourcesPresentation.settingsSection)
                }
                .environment(\.brevTheme, theme.withAccent(theme.semanticAccent))
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 420)
        .padding(BrevSpacing.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(BrevWindowSurfaceBackground(role: .content).ignoresSafeArea())
        #else
        ContentUnavailableView {
            Label {
                Text(copy.title)
                    .foregroundStyle(theme.textPrimary.color)
            } icon: {
                Image(systemName: symbol)
                    .foregroundStyle(theme.semanticAccent.color)
            }
        } description: {
            Text(copy.message)
                .foregroundStyle(theme.textSecondary.color)
        } actions: {
            if let onOpenSettings {
                Button(copy.actionTitle) {
                    onOpenSettings(PIMNoSourcesPresentation.settingsSection)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .frame(minHeight: 44)
                .tint(theme.semanticAccent.color)
                .foregroundStyle(theme.semanticAccent.contrastingForeground.color)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.bgPrimary.color)
        #endif
    }
}
