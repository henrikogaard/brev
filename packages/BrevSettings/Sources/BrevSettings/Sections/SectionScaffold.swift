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

/// Shared chrome for a settings detail pane: title at the top, scroll
/// region beneath, padded by the standard rhythm.
struct SectionScaffold<Content: View>: View {
    @AppStorage(MailboxViewPreferenceKey.listDensity) private var interfaceDensityRaw = MailboxListDensity.platformDefault
        .rawValue
    private var interfaceDensity: MailboxListDensity { MailboxListDensity(rawValue: interfaceDensityRaw) ?? .comfortable }
    @Environment(\.brevTheme) private var theme
    @Environment(\.settingsSearchTarget) private var searchTarget
    @Environment(\.settingsScopeCaption) private var scopeCaption
    @Environment(\.settingsScopeAccessory) private var scopeAccessory
    @Environment(\.settingsTabNamesPane) private var tabNamesPane
    let title: String
    let subtitle: String?
    /// The page's main action, at the trailing end of the Mac's page title.
    let titleAccessory: AnyView?
    let content: Content

    init(
        title: String,
        subtitle: String? = nil,
        titleAccessory: AnyView? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.subtitle = subtitle
        self.titleAccessory = titleAccessory
        self.content = content()
    }

    var body: some View {
        #if os(iOS)
        formBody
        #else
        scrollBody
        #endif
    }

    #if os(iOS)
    /// iPhone and iPad panes render as an inset-grouped `Form` like the iOS
    /// Settings app: explanatory copy sits in section footers, not in cards.
    private var formBody: some View {
        ScrollViewReader { proxy in
            Form {
                if hasPaneHeader {
                    Section {
                        if let scopeAccessory {
                            scopeAccessory
                        }
                    } footer: {
                        VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                            if let subtitle {
                                Text(subtitle)
                            }
                            if let scopeCaption {
                                Text(scopeCaption)
                            }
                        }
                        .brevFont(.footnote)
                        .foregroundStyle(theme.textSecondary.color)
                    }
                    .listRowBackground(theme.bgPrimary.color)
                }
                content
            }
            .scrollContentBackground(.hidden)
            .settingsScrollEdgeChrome()
            .background(theme.bgSecondary.color.ignoresSafeArea())
            .task(id: searchTarget) {
                guard let searchTarget else { return }
                await Task.yield()
                proxy.scrollTo(searchTarget, anchor: .top)
            }
        }
    }

    private var hasPaneHeader: Bool {
        subtitle != nil || scopeCaption != nil || scopeAccessory != nil
    }
    #endif

    private var scrollBody: some View {
        ScrollViewReader { proxy in
            ScrollView {
                // Pane title, then groups. The gap below the title is wider
                // than the gap between groups so the pane reads as titled
                // content rather than as one more group in the stack.
                VStack(alignment: .leading, spacing: interfaceDensity.desktopSpacing(BrevSpacing.xl)) {
                    if !tabNamesPane || subtitle != nil || scopeCaption != nil {
                        VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                            if !tabNamesPane {
                                HStack(alignment: .center, spacing: BrevSpacing.md) {
                                    SettingsPaneTitle(title: title)
                                    if let titleAccessory {
                                        Spacer(minLength: BrevSpacing.md)
                                        titleAccessory
                                    }
                                }
                            }
                            if let introduction {
                                Text(verbatim: introduction)
                                    .brevFont(.callout)
                                    .foregroundStyle(theme.textSecondary.color)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    if let scopeAccessory {
                        scopeAccessory
                    }
                    content
                }
                .frame(maxWidth: SettingsLayout.contentMaxWidth, alignment: .leading)
                .padding(.horizontal, horizontalPadding)
                .padding(.top, topPadding)
                .padding(.bottom, BrevSpacing.xl)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .id(Self.topID)
            }
            .task(id: searchTarget) {
                guard let searchTarget else { return }
                await Task.yield()
                // A result named like the pane is the pane itself, from the top.
                if searchTarget == title {
                    proxy.scrollTo(Self.topID, anchor: .top)
                } else {
                    proxy.scrollTo(searchTarget, anchor: .top)
                }
            }
        }
        .background(BrevWindowSurfaceBackground(role: .content).ignoresSafeArea())
    }

    /// What the page is for and which mailboxes it applies to, as one text.
    private var introduction: String? {
        let sentences = [subtitle, scopeCaption].compactMap(\.self).filter { !$0.isEmpty }
        guard !sentences.isEmpty else { return nil }
        return sentences.map { $0.hasSuffix(".") ? $0 : $0 + "." }.joined(separator: " ")
    }

    private var horizontalPadding: CGFloat {
        SettingsLayout.paneHorizontalInset(interfaceDensity)
    }

    /// Where a search result named like the pane lands.
    private static var topID: String { "settings-pane-top" }

    /// A pane that draws its own title puts it where the tabbed panes' header
    /// has theirs, so the title does not jump between categories.
    private var topPadding: CGFloat {
        tabNamesPane ? BrevSpacing.sm : BrevSpacing.lg
    }
}

/// The page heading shared by standalone and tabbed Mac settings panes.
struct SettingsPaneTitle: View {
    @Environment(\.brevTheme) private var theme
    let title: String

    var body: some View {
        Text(title)
            .brevFont(.title, desktopSize: 28)
            .fontWeight(.bold)
            .foregroundStyle(theme.textPrimary.color)
            .accessibilityAddTraits(.isHeader)
    }
}

#if os(iOS)
extension View {
    /// Theme chrome for a `Form` pushed below a settings pane (account
    /// details, per-account switches): hidden system background over the
    /// grouped theme surface, matching `SectionScaffold`.
    func settingsFormChrome() -> some View {
        modifier(SettingsFormChrome())
    }

    /// Soft top scroll-edge transition beneath the translucent iOS navigation
    /// bar so scrolled rows dissolve smoothly rather than clipping abruptly.
    @ViewBuilder
    func settingsScrollEdgeChrome() -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            scrollEdgeEffectStyle(.soft, for: .top)
        } else {
            self
        }
        #else
        self
        #endif
    }
}

private struct SettingsFormChrome: ViewModifier {
    @Environment(\.brevTheme) private var theme

    func body(content: Content) -> some View {
        content
            .scrollContentBackground(.hidden)
            .settingsScrollEdgeChrome()
            .background(theme.bgSecondary.color.ignoresSafeArea())
    }
}
#endif
