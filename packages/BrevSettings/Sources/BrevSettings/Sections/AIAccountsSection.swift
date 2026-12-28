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
import BrevBackend
import SwiftUI

/// Which assistant may see the mail of each account.
struct AIAccountsSection: View {
    let model: AIAssistantsModel
    let accounts: [BrevAccount]

    var body: some View {
        SectionScaffold(title: SettingsSubpage.aiAccounts.title) {
            SettingsGroup(subtitle: Self.explanation) {
                if accounts.isEmpty {
                    SettingsEmptyRow(String(localized: "No accounts signed in.", bundle: .module))
                }
                ForEach(accounts) { account in
                    SettingsPickerRow(
                        title: AccountsSectionPresentation.title(for: account),
                        selection: exception(for: account.id),
                        account: account
                    ) {
                        Text("Like all accounts (\(mainName))", bundle: .module)
                            .tag(AIAssistantChoice.Exception?.none)
                        ForEach(others) { provider in
                            Text(verbatim: model.name(of: .provider(provider.id)))
                                .tag(AIAssistantChoice.Exception?.some(.provider(provider.id)))
                        }
                        Text(verbatim: Self.noAI)
                            .tag(AIAssistantChoice.Exception?.some(.noAI))
                    }
                }
            }
        }
        .onAppear { model.load() }
    }

    private static let noAI = String(localized: "No AI", bundle: .module)

    /// Said here because "No AI" could be read as a promise about every program on the Mac.
    private static let explanation = settingsText(
        mac: String(
            localized: "If an assistant stops working, Brev never moves an account to another one. What AI apps outside Brev may read is set under “Use Brev from other AI apps”.",
            bundle: .module
        ),
        phone: String(
            localized: "If an assistant stops working, Brev never moves an account to another one.", bundle: .module
        )
    )

    private var mainName: String {
        model.choice.main.map(model.name(of:)) ?? Self.noAI
    }

    /// Everything set up in Brev except the main assistant. Only one app on the Mac can be in use at a time.
    private var others: [AIProviderConfiguration] {
        model.providers.filter { .provider($0.id) != model.choice.main }
    }

    private func exception(for accountID: BrevAccount.ID) -> Binding<AIAssistantChoice.Exception?> {
        Binding(
            get: { model.choice.exceptions[accountID] },
            set: { exception in Task { await model.setException(exception, accountID: accountID) } }
        )
    }
}
