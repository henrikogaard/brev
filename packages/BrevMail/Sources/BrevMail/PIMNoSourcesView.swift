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

/// A consistent focal point for unconfigured organizers and an idle reader.
struct WorkspacePlaceholderIcon: View {
    @Environment(\.brevTheme) private var theme
    let symbol: String

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 34, weight: .medium))
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(theme.semanticAccent.color)
            .frame(width: 76, height: 76)
            .background(theme.semanticAccent.color.opacity(0.12), in: RoundedRectangle(cornerRadius: 22))
            .accessibilityHidden(true)
    }
}

/// The shared page while Calendar, Contacts or Tasks opens.
struct PIMLoadingState: View {
    /// What is loading, already localized.
    let title: String

    var body: some View {
        BrevLoadingState(title)
        #if os(iOS)
            // A column without a list has the system's own background, not the theme's.
            .background(BrevWindowSurfaceBackground(role: .content).ignoresSafeArea())
        #endif
    }
}

/// The shared empty state for Calendar, Contacts and Tasks without sources.
struct PIMNoSourcesView: View {
    @Environment(\.brevTheme) private var theme

    #if os(macOS)
    @Environment(\.brevWorkspace) private var workspace
    #else
    @Environment(\.organizerHinge) private var hinge
    #endif

    let kind: PIMNoSourcesPresentation.Kind
    let symbol: String
    /// Opens the Settings pane; nil hides the button.
    let onOpenSettings: ((SettingsSection) -> Void)?

    var body: some View {
        let copy = PIMNoSourcesPresentation.copy(for: kind)
        #if os(macOS)
        VStack(spacing: BrevSpacing.xl) {
            WorkspacePlaceholderIcon(symbol: symbol)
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
                BrevButton(verbatim: copy.actionTitle, expands: true) {
                    onOpenSettings(PIMNoSourcesPresentation.settingsSection)
                }
                .frame(maxWidth: 220)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 420)
        .padding(BrevSpacing.xl)
        .padding(.bottom, workspace == nil ? 0 : BrevSectionSwitcher.desktopHeight)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(BrevWindowSurfaceBackground(role: .content).ignoresSafeArea())
        #else
        ContentUnavailableView {
            VStack(spacing: BrevSpacing.lg) {
                WorkspacePlaceholderIcon(symbol: symbol)
                Text(copy.title)
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(theme.textPrimary.color)
                    .accessibilityAddTraits(.isHeader)
            }
        } description: {
            Text(copy.message)
                .font(.callout)
                .foregroundStyle(theme.textSecondary.color)
                .frame(maxWidth: 340)
        } actions: {
            if let onOpenSettings {
                BrevButton(verbatim: copy.actionTitle, expands: true) {
                    onOpenSettings(PIMNoSourcesPresentation.settingsSection)
                }
                .frame(maxWidth: 260)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(hinge.organizerSetupInsets)
        .background(BrevWindowSurfaceBackground(role: .content).ignoresSafeArea())
        #endif
    }
}
