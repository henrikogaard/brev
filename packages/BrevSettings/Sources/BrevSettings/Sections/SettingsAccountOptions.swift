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

/// The same few choices for every account: a table on macOS, and one page for
/// each account on iPhone and iPad.
struct SettingsAccountOptions<Extra: View>: View {
    @Environment(\.brevTheme) private var theme
    let accounts: [BrevAccount]
    let options: [SettingsAccountOption]
    /// Says why an account has no choices, in their place.
    var note: (BrevAccount) -> String? = { _ in nil }
    /// Explains the choices on an account's page on iPhone and iPad.
    var explanation = ""
    /// Names the control after the switches.
    var extraTitle: String?
    @ViewBuilder let extra: (BrevAccount) -> Extra

    private func name(of account: BrevAccount) -> String {
        account.displayName.isEmpty ? account.emailAddress : account.displayName
    }

    /// What stands under the account's name.
    private func detail(of account: BrevAccount) -> String {
        note(account) ?? (account.displayName.isEmpty ? "" : account.emailAddress)
    }

    #if os(macOS)
    var body: some View {
        Grid(alignment: .leading, horizontalSpacing: BrevSpacing.lg, verticalSpacing: BrevSpacing.sm) {
            GridRow {
                Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
                ForEach(options) { Text(verbatim: $0.title).gridColumnAlignment(.center) }
                if let extraTitle { Text(verbatim: extraTitle) }
            }
            .brevFont(.caption)
            .fontWeight(.semibold)
            .foregroundStyle(theme.textSecondary.color)
            // Every control says what it is for.
            .accessibilityHidden(true)
            ForEach(accounts) { account in
                BrevDivider().gridCellUnsizedAxes(.horizontal)
                GridRow {
                    SettingsRowLabel(
                        symbolName: "person.crop.circle",
                        title: name(of: account),
                        subtitle: detail(of: account),
                        account: account
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                    if note(account) == nil {
                        ForEach(options) { option in
                            Toggle(isOn: option.isOn(account.id)) {
                                Text("\(option.title), \(name(of: account))", bundle: .module)
                            }
                            .toggleStyle(.checkbox)
                            .labelsHidden()
                        }
                        if extraTitle != nil { extra(account) }
                    }
                }
            }
        }
    }
    #else
    var body: some View {
        ForEach(accounts) { account in
            if note(account) != nil {
                label(for: account)
            } else {
                NavigationLink { page(for: account) } label: {
                    HStack(spacing: BrevSpacing.sm) {
                        label(for: account)
                        Spacer(minLength: BrevSpacing.sm)
                        Text(verbatim: summary(of: account))
                            .brevFont(.footnote)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    private func label(for account: BrevAccount) -> some View {
        let detail = detail(of: account)
        return VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
            Text(verbatim: name(of: account))
                .brevFont(.body)
                .foregroundStyle(theme.textPrimary.color)
            if !detail.isEmpty {
                Text(verbatim: detail)
                    .brevFont(.footnote)
                    .foregroundStyle(theme.textSecondary.color)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// What is on, so an account that differs is found without opening each.
    private func summary(of account: BrevAccount) -> String {
        let active = options.filter { $0.isOn(account.id).wrappedValue }
        if active.isEmpty { return String(localized: "Off", bundle: .module) }
        if active.count == options.count { return String(localized: "service.on", defaultValue: "On", bundle: .module) }
        return active.map(\.title).formatted(.list(type: .and, width: .narrow))
    }

    private func page(for account: BrevAccount) -> some View {
        Form {
            Group {
                Section {
                    ForEach(options) { option in
                        Toggle(isOn: option.isOn(account.id)) {
                            Text(verbatim: option.title).foregroundStyle(theme.textPrimary.color)
                        }
                        .tint(theme.accent.color)
                    }
                } footer: {
                    Text(verbatim: explanation)
                        .brevFont(.footnote)
                        .foregroundStyle(theme.textSecondary.color)
                }
                if extraTitle != nil {
                    Section { extra(account) }
                }
            }
            .listRowBackground(theme.bgPrimary.color)
        }
        .settingsFormChrome()
        .navigationTitle(name(of: account))
        .navigationBarTitleDisplayMode(.inline)
    }
    #endif
}

extension SettingsAccountOptions where Extra == EmptyView {
    /// Choices that are all switches.
    init(accounts: [BrevAccount], options: [SettingsAccountOption], explanation: String = "") {
        self.init(accounts: accounts, options: options, explanation: explanation) { _ in EmptyView() }
    }
}
