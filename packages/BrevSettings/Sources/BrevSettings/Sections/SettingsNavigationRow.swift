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

import BrevBackend
import BrevDesign
import BrevThemes
import SwiftUI

/// One step in the navigation stacks on iPhone and iPad.
enum SettingsRoute: Hashable {
    case page(SettingsPage)
    case subpage(SettingsSubpage)

    var subpage: SettingsSubpage? {
        if case .subpage(let subpage) = self { subpage } else { nil }
    }
}

/// The way from a Mac subpage to the page before it.
struct SettingsBackLink: Sendable {
    /// The name of the page it leads to.
    let title: String
    let action: @MainActor @Sendable () -> Void
}

private struct SettingsBackLinkKey: EnvironmentKey {
    static let defaultValue: SettingsBackLink? = nil
}

extension EnvironmentValues {
    /// The link `SectionScaffold` draws above the title of a Mac subpage.
    var settingsBackLink: SettingsBackLink? {
        get { self[SettingsBackLinkKey.self] }
        set { self[SettingsBackLinkKey.self] = newValue }
    }
}

/// How many things a page holds, for the value of the row that opens it.
func settingsCount(_ count: Int) -> String {
    count == 0 ? String(localized: "None", bundle: .module) : count.formatted()
}

/// Whether what a page sets up is on, for the value of the row that opens it.
func settingsOnOff(_ isOn: Bool) -> String {
    isOn ? String(localized: "On", bundle: .module) : String(localized: "Off", bundle: .module)
}

/// A row that opens another page: a title, the current choice there and a chevron.
struct SettingsNavigationRow<Label: View>: View {
    private let value: String
    private let needsAttention: Bool
    private let destination: SettingsSubpage
    private let label: Label

    /// Creates a row with its own leading content, such as an account's badge and address.
    /// - Parameter needsAttention: The value says that something on the page waits for the user.
    init(
        value: String = "",
        needsAttention: Bool = false,
        to destination: SettingsSubpage,
        @ViewBuilder label: () -> Label
    ) {
        self.value = value
        self.needsAttention = needsAttention
        self.destination = destination
        self.label = label()
    }

    var body: some View {
        #if os(iOS)
        NavigationLink(value: SettingsRoute.subpage(destination)) {
            SettingsNavigationRowContent(value: value, needsAttention: needsAttention, label: label)
        }
        #else
        SettingsPlainRowButton(value: value, needsAttention: needsAttention, destination: destination) { label }
        #endif
    }
}

extension SettingsNavigationRow where Label == SettingsRowLabel {
    /// Creates a row with a title, and a subtitle only when the title does not say enough.
    init(
        _ title: String,
        subtitle: String = "",
        value: String = "",
        needsAttention: Bool = false,
        to destination: SettingsSubpage
    ) {
        self.init(value: value, needsAttention: needsAttention, to: destination) {
            SettingsRowLabel(title: title, subtitle: subtitle)
        }
    }
}

private struct SettingsNavigationRowContent<Label: View>: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let value: String
    let needsAttention: Bool
    let label: Label

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                label
                valueText
            }
        } else {
            HStack(spacing: BrevSpacing.sm) {
                label.frame(maxWidth: .infinity, alignment: .leading)
                valueText
            }
        }
    }

    @ViewBuilder
    private var valueText: some View {
        if !value.isEmpty {
            Text(verbatim: value)
                .brevFont(.body, desktopSize: SettingsLayout.rowTitleSize)
                .foregroundStyle((needsAttention ? theme.warning : theme.textSecondary).color)
        }
    }
}

#if os(macOS)
/// The whole row is the button, up to the edges of the card.
private struct SettingsPlainRowButton<Label: View>: View {
    @BrevPreference(MailboxViewPreferenceKey.listDensity) private var densityRaw = MailboxListDensity.platformDefault.rawValue
    @Environment(\.brevTheme) private var theme
    @Environment(SettingsNavigationState.self) private var navigation: SettingsNavigationState?
    @State private var isHovered = false
    let value: String
    let needsAttention: Bool
    let destination: SettingsSubpage
    @ViewBuilder let label: Label

    private var density: MailboxListDensity { MailboxListDensity(rawValue: densityRaw) ?? .comfortable }

    var body: some View {
        Button { navigation?.open(destination) } label: {
            HStack(spacing: BrevSpacing.sm) {
                SettingsNavigationRowContent(value: value, needsAttention: needsAttention, label: label)
                Image(systemName: "chevron.right")
                    .brevFont(.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: SettingsLayout.rowContentHeight(density))
            .padding(rowInsets)
            .background(theme.textPrimary.color.opacity(isHovered ? 0.05 : 0))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        // The card adds these insets around every row; the button covers them.
        .padding(rowInsets.negated)
    }

    private var rowInsets: EdgeInsets {
        let vertical = SettingsLayout.rowPadding(density)
        return EdgeInsets(
            top: vertical, leading: SettingsLayout.rowInset, bottom: vertical, trailing: SettingsLayout.rowInset
        )
    }
}

private extension EdgeInsets {
    var negated: EdgeInsets {
        EdgeInsets(top: -top, leading: -leading, bottom: -bottom, trailing: -trailing)
    }
}
#endif
