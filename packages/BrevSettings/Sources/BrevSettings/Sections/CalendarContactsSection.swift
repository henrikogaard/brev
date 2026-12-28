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
import BrevCalendar
import BrevDesign
import BrevThemes
import SwiftUI

/// Every calendar, contact and task source in one place, also the ones without
/// a mail account. An account's own page has the switches for its sources.
struct CalendarContactsSection: View {
    @Environment(\.brevTheme) private var theme
    /// Nil in sessions without sources.
    let model: PIMSourceSettingsModel?
    let accounts: [BrevAccount]
    @State private var connection: PIMSourceConnection?

    init(model: PIMSourceSettingsModel? = nil, accounts: [BrevAccount] = []) {
        self.model = model
        self.accounts = accounts
    }

    var body: some View {
        if let model {
            page(model)
                .modifier(PIMSourceForms(model: model, connection: $connection))
                .loadsPIMSources(model)
        } else {
            SectionScaffold(title: SettingsSubpage.otherSources.title) {
                SettingsGroup {
                    Text("Calendar, contact and task sources are unavailable right now.", bundle: .module)
                        .settingsListTitle()
                        .foregroundStyle(theme.textSecondary.color)
                }
            }
        }
    }

    private func page(_ model: PIMSourceSettingsModel) -> some View {
        SectionScaffold(title: SettingsSubpage.otherSources.title) {
            SettingsGroupStack {
                if let error = model.lastError {
                    SettingsGroup {
                        SettingsInfoCallout(symbolName: "exclamationmark.triangle", message: error, tone: .warning)
                    }
                }
                ForEach(model.sources) { PIMSourceGroup(source: $0, model: model) }
                addGroup(model)
            }
        }
    }

    private func addGroup(_ model: PIMSourceSettingsModel) -> some View {
        SettingsGroup(
            title: String(localized: "Connect", bundle: .module),
            subtitle: String(
                localized: "Use the account's own page when the source belongs to a mail account.",
                bundle: .module
            )
        ) {
            ForEach(accountsToConnect(model)) { account in
                SettingsNavigationRow(to: .account(account.id)) {
                    SettingsRowLabel(
                        title: AccountsSectionPresentation.title(for: account),
                        subtitle: AccountsSectionPresentation.detail(for: account, sources: model.sources),
                        account: account
                    )
                }
            }
            SettingsButton(String(localized: "Add DAV Source…", bundle: .module), systemImage: SettingsButton.addSymbol) {
                connection = PIMSourceConnection()
            }
            .accessibilityHint(String(localized: "Connect a CalDAV or CardDAV source", bundle: .module))
        }
    }

    /// The accounts that do not have every kind of source yet.
    private func accountsToConnect(_ model: PIMSourceSettingsModel) -> [BrevAccount] {
        accounts.filter { account in
            Set(model.sources.filter { $0.linkedAccountID == account.id }.map(\.kind)).count < PIMSourceKind.allCases.count
        }
    }
}
