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

/// The frame of a Settings page: the way back, the title, then the groups.
struct SectionScaffold<Content: View>: View {
    @BrevPreference(MailboxViewPreferenceKey.listDensity) private var interfaceDensityRaw = MailboxListDensity.platformDefault
        .rawValue
    private var interfaceDensity: MailboxListDensity { MailboxListDensity(rawValue: interfaceDensityRaw) ?? .comfortable }
    @Environment(\.brevTheme) private var theme
    @Environment(\.settingsSearchTarget) private var searchTarget
    @Environment(\.settingsBackLink) private var backLink
    let title: String
    let subtitle: String?
    let content: Content

    init(
        title: String,
        subtitle: String? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.subtitle = subtitle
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
    /// iPhone and iPad pages render as an inset-grouped `Form` like the iOS
    /// Settings app: explanatory copy sits in section footers, not in cards.
    private var formBody: some View {
        ScrollViewReader { proxy in
            Form {
                if let subtitle {
                    SettingsFootnote(subtitle)
                }
                content
            }
            .settingsFormChrome()
            .task(id: searchTarget) {
                guard let searchTarget else { return }
                await Task.yield()
                proxy.scrollTo(searchTarget, anchor: .top)
            }
        }
    }
    #endif

    private var scrollBody: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: interfaceDensity.desktopSpacing(BrevSpacing.lg)) {
                    VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                        if let backLink {
                            SettingsBackButton(link: backLink)
                        }
                        SettingsPaneTitle(title: title)
                        if let subtitle, !subtitle.isEmpty {
                            Text(verbatim: subtitle)
                                .brevFont(.body, desktopSize: SettingsLayout.rowTitleSize)
                                .foregroundStyle(theme.textSecondary.color)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    content
                }
                .frame(maxWidth: SettingsLayout.contentMaxWidth, alignment: .leading)
                .padding(.horizontal, SettingsLayout.paneHorizontalInset(interfaceDensity))
                .padding(.top, BrevSpacing.lg)
                .padding(.bottom, BrevSpacing.xxl)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .id(Self.topID)
            }
            .task(id: searchTarget) {
                guard let searchTarget else { return }
                await Task.yield()
                // A result named like the page is the page itself, from the top.
                if searchTarget == title {
                    proxy.scrollTo(Self.topID, anchor: .top)
                } else {
                    proxy.scrollTo(searchTarget, anchor: .top)
                }
            }
        }
        .background(BrevWindowSurfaceBackground(role: .content).ignoresSafeArea())
    }

    /// Where a search result named like the page lands.
    private static var topID: String { "settings-pane-top" }
}

/// Leads from a Mac subpage to the page before it, like the back button of a phone.
private struct SettingsBackButton: View {
    @Environment(\.brevTheme) private var theme
    let link: SettingsBackLink

    var body: some View {
        Button { link.action() } label: {
            HStack(spacing: BrevSpacing.xs) {
                Image(systemName: "chevron.left").imageScale(.small)
                Text(verbatim: link.title)
            }
            .brevFont(.body, desktopSize: SettingsLayout.rowTitleSize)
            .foregroundStyle(theme.semanticAccent.color)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "Back to \(link.title)", bundle: .module))
    }
}

/// The heading of a Mac Settings page.
struct SettingsPaneTitle: View {
    @Environment(\.brevTheme) private var theme
    let title: String

    var body: some View {
        Text(title)
            .brevFont(.title, desktopSize: SettingsLayout.pageTitleSize)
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

    #if os(iOS)
    /// The field that narrows a long page. In the wide bar on iPad the system puts it after Done,
    /// so there it stands under the title. An iPhone keeps the system's own place for it.
    func settingsFilter(text: Binding<String>, prompt: String) -> some View {
        searchable(
            text: text,
            placement: UIDevice.current.userInterfaceIdiom == .pad ? .navigationBarDrawer(displayMode: .always) : .automatic,
            prompt: Text(verbatim: prompt)
        )
        .brevSearchHint()
    }
    #endif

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
