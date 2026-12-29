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

/// A choice every account makes for itself.
struct SettingsAccountOption: Identifiable {
    /// The column heading on macOS and the switch's title on iPhone and iPad.
    let title: String
    let isOn: (BrevAccount.ID) -> Binding<Bool>

    var id: String { title }
}

/// The same few choices for every account: a table in one card on macOS, and a
/// group of switches for each account on iPhone and iPad.
struct SettingsAccountOptions<Extra: View>: View {
    @Environment(\.brevTheme) private var theme
    let accounts: [BrevAccount]
    let options: [SettingsAccountOption]
    /// Says why an account has no choices, in their place.
    var note: (BrevAccount) -> String? = { _ in nil }
    /// Names the control after the switches.
    var extraTitle: String?
    @ViewBuilder let extra: (BrevAccount) -> Extra

    private func name(of account: BrevAccount) -> String {
        AccountsSectionPresentation.title(for: account)
    }

    #if os(macOS)
    private static var columnWidth: CGFloat { 84 }
    private static var extraWidth: CGFloat { 190 }

    var body: some View {
        SettingsGroup {
            header
            ForEach(accounts) { row($0) }
        }
    }

    private var header: some View {
        HStack(spacing: BrevSpacing.md) {
            Text("Account", bundle: .module).frame(maxWidth: .infinity, alignment: .leading)
            ForEach(options) { option in
                Text(verbatim: option.title)
                    .multilineTextAlignment(.center)
                    .frame(width: Self.columnWidth)
            }
            if let extraTitle {
                Text(verbatim: extraTitle).frame(width: Self.extraWidth, alignment: .leading)
            }
        }
        .brevFont(.caption)
        .fontWeight(.semibold)
        .foregroundStyle(theme.textSecondary.color)
        // Every control says what it is for.
        .accessibilityHidden(true)
    }

    private func row(_ account: BrevAccount) -> some View {
        let note = note(account)
        let name = name(of: account)
        let detail = note ?? (name == account.emailAddress ? "" : account.emailAddress)
        return HStack(spacing: BrevSpacing.md) {
            SettingsRowLabel(title: name, subtitle: detail, account: account)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)
            if note == nil {
                ForEach(options) { option in
                    Toggle(isOn: option.isOn(account.id)) {
                        Text("\(option.title), \(name)", bundle: .module)
                    }
                    .toggleStyle(.checkbox)
                    .labelsHidden()
                    .frame(width: Self.columnWidth)
                }
                if extraTitle != nil { extra(account).frame(width: Self.extraWidth, alignment: .leading) }
            }
        }
    }
    #else
    var body: some View {
        ForEach(accounts) { account in
            SettingsGroup(title: name(of: account)) {
                if let note = note(account) {
                    SettingsEmptyRow(note)
                } else {
                    ForEach(options) { SettingsToggleRow(title: $0.title, isOn: $0.isOn(account.id)) }
                    if extraTitle != nil { extra(account) }
                }
            }
        }
    }
    #endif
}

extension SettingsAccountOptions where Extra == EmptyView {
    /// Choices that are all switches.
    init(accounts: [BrevAccount], options: [SettingsAccountOption]) {
        self.init(accounts: accounts, options: options) { _ in EmptyView() }
    }
}
