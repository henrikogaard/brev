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
import BrevDesign
import BrevThemes
import SwiftUI
#if os(macOS)
import BrevAgentKit
#endif

/// Something that can be added to the assistants.
struct AIAssistantOffer: Identifiable, Equatable {
    enum Action: Equatable {
        /// An app to install first.
        case website(URL)
        /// A provider to set up in Brev.
        case setUp(AIProviderKind)
        /// Models to download, on a page of their own.
        case downloadedModels
    }

    let name: String
    /// Who makes it, or what it takes.
    let detail: String
    let action: Action

    var id: String { name }
}

/// Offers of one kind, below a heading.
struct AIAssistantOfferGroup: Identifiable {
    let title: String
    var offers: [AIAssistantOffer]
    var note = ""

    var id: String { title }

    /// Everything that can be added on this device and isn't in the list yet.
    @MainActor
    static func all(for model: AIAssistantsModel) -> [AIAssistantOfferGroup] {
        var groups: [AIAssistantOfferGroup] = []
        #if os(macOS)
        let missing = Set(model.clients.filter { $0.state == .missing }.map(\.id))
        groups.append(AIAssistantOfferGroup(
            title: String(localized: "AI apps for Mac", bundle: .module),
            offers: AgentClientCatalog.all.filter { missing.contains($0.id) }.compactMap { client in
                client.website.map { AIAssistantOffer(name: client.name, detail: client.maker, action: .website($0)) }
            },
            note: String(localized: "An app shows up in Brev once it is installed.", bundle: .module)
        ))
        #endif
        groups.append(AIAssistantOfferGroup(
            title: String(localized: "With your own key or sign-in", bundle: .module), offers: hosted
        ))
        #if os(macOS)
        // On iPhone and iPad these would look for the program on the device itself.
        let ownModels = String(localized: "Your own models", bundle: .module)
        groups.append(AIAssistantOfferGroup(
            title: String(localized: "Without internet", bundle: .module),
            offers: [AIProviderKind.ollamaLocal, .lmStudio].map {
                AIAssistantOffer(name: $0.settingsDisplayName, detail: ownModels, action: .setUp($0))
            } + [AIAssistantOffer(
                name: String(localized: "Downloaded models", bundle: .module),
                detail: String(localized: "Brev downloads them", bundle: .module),
                action: .downloadedModels
            )]
        ))
        #endif
        return groups
    }

    private static var hosted: [AIAssistantOffer] {
        let withKey = String(localized: "API key", bundle: .module)
        let withSignIn = String(localized: "offer.signIn", defaultValue: "Sign-in", bundle: .module)
        let kinds: [AIProviderKind] = [.anthropic, .openAIResponses, .gemini, .mistral, .openRouter, .openCode]
            + (ChatGPTOAuthConfiguration.fromBundle().isConfigured ? [.chatGPTOAuth] : [])
        return kinds.map {
            AIAssistantOffer(
                name: $0.settingsDisplayName, detail: $0.supportsOAuthSignIn ? withSignIn : withKey, action: .setUp($0)
            )
        } + [AIAssistantOffer(
            name: AIProviderKind.customOpenAICompatible.settingsDisplayName,
            detail: String(localized: "Address and API key", bundle: .module),
            action: .setUp(.customOpenAICompatible)
        )]
    }

    /// Only the offers that match a search. A group without any goes away.
    static func matching(_ query: String, in groups: [AIAssistantOfferGroup]) -> [AIAssistantOfferGroup] {
        let words = query.split(whereSeparator: \.isWhitespace)
        return groups.compactMap { group in
            var group = group
            group.offers = group.offers.filter { offer in
                words.allSatisfy { "\(offer.name) \(offer.detail)".localizedStandardContains($0) }
            }
            return group.offers.isEmpty ? nil : group
        }
    }
}

/// Lists what can be added to the assistants, and sets up what needs a key or a sign-in.
struct AddAssistantSheet: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.openURL) private var openURL
    @Environment(SettingsNavigationState.self) private var navigation: SettingsNavigationState?
    let model: AIAssistantsModel
    let isPushed: Bool
    let close: () -> Void
    @State private var query = ""
    /// The provider being set up.
    @State private var kind: AIProviderKind?

    private var groups: [AIAssistantOfferGroup] {
        AIAssistantOfferGroup.matching(query, in: AIAssistantOfferGroup.all(for: model))
    }

    private static let title = String(localized: "Add AI", bundle: .module)
    private static let searchTitle = String(localized: "Search", bundle: .module)

    private func choose(_ offer: AIAssistantOffer) {
        switch offer.action {
        case .website(let website): openURL(website)
        case .setUp(let kind): self.kind = kind
        case .downloadedModels:
            close()
            navigation?.open(.aiDetails)
        }
    }

    private func actionTitle(for offer: AIAssistantOffer) -> String {
        if case .website = offer.action { return String(localized: "Get", bundle: .module) }
        return String(localized: "Add", bundle: .module)
    }

    #if os(macOS)
    var body: some View {
        if let kind {
            AIProviderEditor(kind: kind, assistants: model, isPushed: false, back: { self.kind = nil }, close: close)
        } else {
            BrevDialog(Self.title, scrolls: false, onClose: close) {
                VStack(alignment: .leading, spacing: 0) {
                    BrevSearchField(text: $query, prompt: Self.searchTitle)
                        .padding(BrevSpacing.lg)
                    ScrollView {
                        VStack(alignment: .leading, spacing: BrevSpacing.lg) {
                            ForEach(groups) { group($0) }
                            if groups.isEmpty {
                                SettingsEmptyRow(String(localized: "No matches", bundle: .module))
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding([.horizontal, .bottom], BrevSpacing.lg)
                    }
                }
            }
            .frame(width: 560, height: 560)
        }
    }

    private func group(_ group: AIAssistantOfferGroup) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            Text(verbatim: group.title)
                .brevFont(.headline, desktopSize: SettingsLayout.rowTitleSize)
                .foregroundStyle(theme.textPrimary.color)
                .accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: BrevSpacing.sm) {
                ForEach(group.offers) { offer in
                    AIAssistantOfferButton(offer: offer, actionTitle: actionTitle(for: offer)) { choose(offer) }
                }
            }
            if !group.note.isEmpty { SettingsFootnote(group.note) }
        }
    }
    #else
    var body: some View {
        if isPushed {
            list
        } else {
            NavigationStack { list }
        }
    }

    private var list: some View {
        Form {
            ForEach(groups) { group in
                Section {
                    ForEach(group.offers) { offer in
                        Button { choose(offer) } label: {
                            HStack(spacing: BrevSpacing.md) {
                                AIAssistantTile(name: offer.name)
                                SettingsRowLabel(title: offer.name, subtitle: offer.detail)
                                Spacer(minLength: 0)
                                Image(systemName: "chevron.right")
                                    .brevFont(.caption)
                                    .foregroundStyle(theme.textSecondary.color)
                                    .accessibilityHidden(true)
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                } header: {
                    Text(verbatim: group.title).brevGroupCaption()
                }
                .listRowBackground(theme.bgPrimary.color)
                .listRowSeparatorTint(theme.separator.color)
            }
        }
        .settingsFormChrome()
        .searchable(text: $query, prompt: Self.searchTitle)
        .brevSearchHint()
        .navigationTitle(Self.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !isPushed {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel", bundle: .module), action: close)
                        .brevBarButton()
                }
            }
        }
        .navigationDestination(item: $kind) { kind in
            AIProviderEditor(kind: kind, assistants: model, isPushed: true, back: { self.kind = nil }, close: close)
        }
    }
    #endif
}

#if os(macOS)
/// One offer in the grid. The whole tile is the button.
private struct AIAssistantOfferButton: View {
    @Environment(\.brevTheme) private var theme
    @State private var isHovered = false
    let offer: AIAssistantOffer
    let actionTitle: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: BrevSpacing.sm) {
                AIAssistantTile(name: offer.name)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: offer.name)
                        .brevFont(.body, desktopSize: SettingsLayout.rowTitleSize)
                        .foregroundStyle(theme.textPrimary.color)
                    Text(verbatim: offer.detail)
                        .brevFont(.callout)
                        .foregroundStyle(theme.textSecondary.color)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                Text(verbatim: actionTitle)
                    .brevFont(.callout)
                    .foregroundStyle(theme.semanticAccent.color)
            }
            .padding(BrevSpacing.sm)
            .background(
                theme.textPrimary.color.opacity(isHovered ? 0.09 : 0.04),
                in: RoundedRectangle(cornerRadius: BrevRadius.md, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}
#endif
