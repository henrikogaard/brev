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

#if os(macOS)
import BrevBackend
import BrevDesign
import BrevThemes
import SwiftUI

/// The pages of the Mac message details window.
enum MessageDetailsTab: String, CaseIterable, Identifiable, Sendable {
    case properties
    case headers
    case source

    var id: String { rawValue }

    /// Localized tab name.
    var title: String {
        switch self {
        case .properties: String(localized: "messageDetails.properties", bundle: .module)
        case .headers: String(localized: "Headers", bundle: .module)
        case .source: String(localized: "Source", bundle: .module)
        }
    }

    /// The part of the raw message this page shows, or `nil` for a page that
    /// needs only the loaded header.
    var rawSourceMode: MessageRawSourceMode? {
        switch self {
        case .properties: nil
        case .headers: .headersOnly
        case .source: .fullSource
        }
    }
}

/// One Mac window for everything there is to inspect about a message: its
/// properties, its header block and its raw source.
///
/// The raw message is loaded the first time a page needs it and shared by both
/// pages, so opening Properties makes no backend request.
struct MessageDetailsSheet: View {
    @Environment(\.brevTheme) private var theme

    let header: MessageHeader
    let loadSource: () async throws -> String
    let onClose: () -> Void

    @State private var tab: MessageDetailsTab
    @State private var source: SourceState = .notLoaded
    /// The page whose text was copied last.
    @State private var copiedTab: MessageDetailsTab?

    private enum SourceState: Equatable {
        case notLoaded
        case loaded(String)
        case failed(String)
    }

    init(
        header: MessageHeader,
        tab: MessageDetailsTab,
        loadSource: @escaping () async throws -> String,
        onClose: @escaping () -> Void
    ) {
        self.header = header
        self.loadSource = loadSource
        self.onClose = onClose
        _tab = State(initialValue: tab)
    }

    var body: some View {
        BrevDialog(
            String(localized: "Message Details", bundle: .module),
            subtitle: header.subject.isEmpty ? String(localized: "(No subject)", bundle: .module) : header.subject,
            systemImage: "info.circle",
            scrolls: false,
            onClose: onClose
        ) {
            VStack(spacing: 0) {
                HStack(spacing: BrevSpacing.md) {
                    BrevSegmentedTabs(
                        label: String(localized: "Message Details", bundle: .module),
                        options: MessageDetailsTab.allCases,
                        title: \.title,
                        selection: $tab
                    )
                    Spacer(minLength: 0)
                    if let text = visibleSource {
                        BrevButton(
                            copiedTab == tab ? "Copied" : "Copy",
                            systemImage: copiedTab == tab ? "checkmark" : "doc.on.doc",
                            style: .secondary,
                            size: .compact,
                            bundle: .module
                        ) {
                            TextClipboard.copy(text)
                            copiedTab = tab
                        }
                    }
                }
                .padding(.horizontal, BrevSpacing.lg)
                .padding(.vertical, BrevSpacing.md)
                page
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 440, idealWidth: 600, minHeight: 360, idealHeight: 540)
        .task(id: tab.rawSourceMode != nil) {
            guard tab.rawSourceMode != nil, source == .notLoaded else { return }
            await load()
        }
    }

    @ViewBuilder
    private var page: some View {
        if let mode = tab.rawSourceMode {
            sourcePage(mode)
        } else {
            ScrollView {
                MessagePropertyFields(header: header)
                    .padding(.horizontal, BrevSpacing.lg)
                    .padding(.bottom, BrevSpacing.lg)
            }
        }
    }

    @ViewBuilder
    private func sourcePage(_ mode: MessageRawSourceMode) -> some View {
        switch source {
        case .notLoaded:
            MessageRawSourceStatus(problem: nil)
        case .failed(let message):
            MessageRawSourceStatus(problem: message) {
                source = .notLoaded
                Task { await load() }
            }
        case .loaded(let raw):
            MessageRawSourceText(text: MessageRawSourcePresentation.body(from: raw, mode: mode))
                .background(theme.bgSecondary.color)
        }
    }

    /// The text of the page on screen, once it is loaded.
    private var visibleSource: String? {
        guard let mode = tab.rawSourceMode, case .loaded(let raw) = source else { return nil }
        let text = MessageRawSourcePresentation.body(from: raw, mode: mode)
        return text.isEmpty ? nil : text
    }

    private func load() async {
        do {
            source = try await .loaded(loadSource())
        } catch {
            // Another page was chosen first. The next visit loads again.
            guard !Task.isCancelled, !(error is CancellationError) else { return }
            source = .failed(MessageRawSourceErrorText.message(for: error))
        }
    }
}
#endif
