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
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// What Delete asks before it removes a record, and the ways it can be done.
struct PIMDeletion {
    /// One way to delete, as a button in the question.
    struct Choice: Identifiable {
        let title: String
        let perform: () -> Void

        var id: String { title }
    }

    let question: String
    var message: String?
    let choices: [Choice]
}

/// The page for one event, contact or task.
///
/// Every page has the same order: what it is, the facts, and where it is saved. iOS shows the
/// facts in a grouped list and has Edit in the navigation bar, as in the system's own apps. The
/// Mac shows labelled lines and has Edit beside the title. Copy Link and Delete are in one menu.
struct PIMDetailPage<Header: View, Facts: View, MenuItems: View>: View {
    @Environment(\.brevTheme) private var theme
    @State private var asksToDelete = false

    /// What VoiceOver calls the page.
    private let label: String
    private let onEdit: (() -> Void)?
    private let deletion: PIMDeletion?
    private let link: URL?
    private let linkHint: String
    private let menuItems: MenuItems
    private let header: Header
    private let facts: Facts

    /// Creates a page.
    /// - Parameters:
    ///   - label: Already-localized name of the page for VoiceOver.
    ///   - onEdit: Opens the editor; `nil` hides Edit.
    ///   - deletion: What Delete asks; `nil` hides Delete.
    ///   - link: The `brev://` link that reopens the record.
    ///   - linkHint: What the link does, for VoiceOver.
    ///   - menuItems: More items at the top of the menu.
    ///   - header: What the record is.
    ///   - facts: ``PIMDetailSection`` values.
    init(
        label: String,
        onEdit: (() -> Void)?,
        deletion: PIMDeletion?,
        link: URL?,
        linkHint: String = "",
        @ViewBuilder menuItems: () -> MenuItems = { EmptyView() },
        @ViewBuilder header: () -> Header,
        @ViewBuilder facts: () -> Facts
    ) {
        self.label = label
        self.onEdit = onEdit
        self.deletion = deletion
        self.link = link
        self.linkHint = linkHint
        self.menuItems = menuItems()
        self.header = header()
        self.facts = facts()
    }

    var body: some View {
        page
            .background(BrevWindowSurfaceBackground(role: .content).ignoresSafeArea())
            .accessibilityElement(children: .contain)
            .accessibilityLabel(label)
    }

    #if os(iOS)
    private var page: some View {
        List {
            Section {
                header
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 0, leading: BrevSpacing.xs, bottom: BrevSpacing.xs, trailing: BrevSpacing.xs))
            }
            facts
        }
        .listStyle(.insetGrouped)
        .listSectionSpacing(BrevSpacing.lg)
        .contentMargins(.top, BrevSpacing.sm, for: .scrollContent)
        .scrollContentBackground(.hidden)
        .toolbar {
            if let onEdit {
                ToolbarItem(placement: .primaryAction) {
                    Button(String(localized: "Edit", bundle: .module), action: onEdit)
                }
            }
            if hasMenu {
                ToolbarItem(placement: .primaryAction) { menu }
            }
        }
    }
    #else
    private var page: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: BrevSpacing.lg) {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top, spacing: BrevSpacing.md) {
                        header
                            .frame(idealWidth: Self.headerWidth, maxWidth: .infinity, alignment: .leading)
                        actions
                    }
                    VStack(alignment: .leading, spacing: BrevSpacing.md) {
                        header
                            .frame(maxWidth: .infinity, alignment: .leading)
                        actions
                    }
                }
                facts
            }
            .frame(maxWidth: 680, alignment: .leading)
            .frame(maxWidth: .infinity)
            .padding(BrevSpacing.xl)
        }
        .brevInlineStatusPlacement(.form)
    }

    /// The room a name or title needs. In a narrower window the buttons go under it.
    private static var headerWidth: CGFloat { 200 }

    private var actions: some View {
        HStack(spacing: BrevSpacing.sm) {
            if let onEdit {
                BrevButton("Edit", style: .secondary, size: .compact, bundle: .module, action: onEdit)
            }
            if hasMenu { menu }
        }
        .fixedSize()
    }
    #endif

    private var hasMenu: Bool {
        link != nil || deletion != nil || MenuItems.self != EmptyView.self
    }

    private var menu: some View {
        Menu {
            menuItems
            if let link {
                Button { PIMDeepLinkCopy.copy(link) } label: {
                    Label(String(localized: "Copy Link", bundle: .module), systemImage: "link")
                }
                .accessibilityHint(linkHint)
            }
            if deletion != nil {
                Divider()
                Button(role: .destructive) {
                    asksToDelete = true
                } label: {
                    Label(String(localized: "delete.ellipsis", bundle: .module), systemImage: "trash")
                }
            }
        } label: {
            #if os(iOS)
            Label(String(localized: "More actions", bundle: .module), systemImage: "ellipsis")
            #else
            Image(systemName: "ellipsis.circle")
                .brevFont(.body, desktopSize: 16)
                .foregroundStyle(theme.textSecondary.color)
            #endif
        }
        #if os(macOS)
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(String(localized: "More actions", bundle: .module))
        #endif
        .accessibilityLabel(String(localized: "More actions", bundle: .module))
        .confirmationDialog(
            deletion?.question ?? "", isPresented: $asksToDelete, titleVisibility: .visible, presenting: deletion
        ) { deletion in
            ForEach(deletion.choices) { choice in
                Button(choice.title, role: .destructive, action: choice.perform)
            }
            Button(String(localized: "Cancel", bundle: .module), role: .cancel) {}
        } message: { deletion in
            if let message = deletion.message { Text(verbatim: message) }
        }
    }
}

/// Facts that belong together: one group in the list on iOS, and lines under a rule on the Mac.
struct PIMDetailSection<Rows: View>: View {
    @Environment(\.brevTheme) private var theme
    private let title: String?
    private let rows: Rows

    /// Creates a section. Leave out `title` when the lines explain themselves.
    init(_ title: String? = nil, @ViewBuilder rows: () -> Rows) {
        self.title = title
        self.rows = rows()
    }

    var body: some View {
        #if os(iOS)
        Section {
            rows.brevSheetRow()
        } header: {
            if let title {
                Text(verbatim: title)
                    .brevFont(.subheadline)
                    .foregroundStyle(theme.textSecondary.color)
                    .textCase(nil)
            }
        }
        #else
        VStack(alignment: .leading, spacing: BrevSpacing.md) {
            BrevDivider()
            if let title {
                Text(verbatim: title)
                    .brevFont(.subheadline)
                    .fontWeight(.semibold)
                    .foregroundStyle(theme.textPrimary.color)
                    .accessibilityAddTraits(.isHeader)
            }
            rows
        }
        #endif
    }
}

/// Something to know about the record before its facts, such as that it can't be changed.
struct PIMDetailNotice: View {
    let message: String

    var body: some View {
        #if os(iOS)
        Section {
            BrevInlineStatus(message: message, tone: .info, lineLimit: nil)
                .brevInlineStatusPlacement(.row)
                .brevSheetRow()
        }
        #else
        BrevInlineStatus(message: message, tone: .info, lineLimit: nil)
        #endif
    }
}

/// One fact: what it is called, its value, and a way to copy it.
///
/// iOS has the name above the value and Copy in the touch-and-hold menu. The Mac has the names in
/// a column of their own, and a copy button while the pointer is over the line.
struct PIMDetailRow<Value: View, Accessory: View>: View {
    @Environment(\.brevTheme) private var theme
    @State private var isHovered = false

    private let label: String
    private let copies: String?
    private let value: Value
    private let accessory: Accessory

    /// Creates a line.
    /// - Parameters:
    ///   - label: Already-localized name of the fact.
    ///   - copies: The text Copy puts on the clipboard; `nil` for no Copy.
    ///   - value: The fact itself.
    ///   - accessory: A button at the end of the line.
    init(
        _ label: String,
        copies: String? = nil,
        @ViewBuilder value: () -> Value,
        @ViewBuilder accessory: () -> Accessory = { EmptyView() }
    ) {
        self.label = label
        self.copies = copies
        self.value = value()
        self.accessory = accessory()
    }

    var body: some View {
        content
            .contextMenu {
                if let copies {
                    Button { TextClipboard.copy(copies) } label: {
                        Label(String(localized: "Copy", bundle: .module), systemImage: "doc.on.doc")
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityActions {
                if let copies {
                    Button(String(localized: "Copy", bundle: .module)) { TextClipboard.copy(copies) }
                }
            }
    }

    #if os(iOS)
    private var content: some View {
        HStack(spacing: BrevSpacing.sm) {
            VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                name
                valueText
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            accessory
        }
        .padding(.vertical, BrevSpacing.xxs)
        .contentShape(Rectangle())
    }
    #else
    private var content: some View {
        HStack(alignment: .firstTextBaseline, spacing: BrevSpacing.md) {
            name.frame(width: 104, alignment: .leading)
            valueText.frame(maxWidth: .infinity, alignment: .leading)
            if let copies {
                Button { TextClipboard.copy(copies) } label: {
                    Image(systemName: "doc.on.doc")
                        .foregroundStyle(theme.textSecondary.color)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(String(localized: "Copy", bundle: .module))
                .opacity(isHovered ? 1 : 0)
                .accessibilityHidden(true)
            }
            // Last, so it lines up with the other rows' ends.
            accessory
        }
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
    }
    #endif

    private var name: some View {
        Text(verbatim: label)
            .brevFont(.caption, desktopSize: 13)
            .foregroundStyle(theme.textSecondary.color)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var valueText: some View {
        value
            .brevFont(.body)
            .foregroundStyle(theme.textPrimary.color)
            .multilineTextAlignment(.leading)
    }
}

/// A value that opens something, such as a draft to an address or a website.
struct PIMDetailLink: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.openURL) private var openURL
    let text: String
    let url: URL?

    var body: some View {
        if let url {
            Button { openURL(url) } label: {
                Text(verbatim: PIMDetailText.breakable(text))
                    .accessibilityLabel(text)
                    .foregroundStyle(theme.semanticAccent.color)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        } else {
            Text(verbatim: text).textSelection(.enabled)
        }
    }
}

/// Opens a place in Maps. Nothing is sent before it is pressed.
struct PIMMapsButton: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.openURL) private var openURL
    let place: String

    /// `nil` for an empty place and for a web address, such as a video call in the location field.
    static func url(for place: String) -> URL? {
        let place = place.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !place.isEmpty, PIMDetailText.webURL(place) == nil else { return nil }
        var parts = URLComponents()
        parts.scheme = "maps"
        parts.host = ""
        parts.queryItems = [URLQueryItem(name: "q", value: place)]
        return parts.url
    }

    var body: some View {
        if let url = Self.url(for: place) {
            Button { openURL(url) } label: {
                Image(systemName: "map")
                    .foregroundStyle(theme.semanticAccent.color)
                #if os(iOS)
                    .frame(width: 44, height: 44)
                #endif
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(String(localized: "Show in Maps", bundle: .module))
            .accessibilityLabel(String(localized: "Show in Maps", bundle: .module))
        }
    }
}

/// Notes and other running text, with working links.
struct PIMDetailNotes: View {
    @Environment(\.brevTheme) private var theme
    let text: String

    /// The links are underlined too, because colour alone is hard to see in the quiet themes.
    private var styledText: AttributedString {
        let linked = PIMDetailText.linked(PIMDetailText.plain(text))
        var styled = linked
        for run in linked.runs where run.link != nil {
            styled[run.range].foregroundColor = theme.semanticAccent.color
            styled[run.range].underlineStyle = .single
        }
        return styled
    }

    var body: some View {
        Text(styledText)
            .brevFont(.body)
            .textSelection(.enabled)
            .frame(maxWidth: .infinity, alignment: .leading)
        #if os(iOS)
            .padding(.vertical, BrevSpacing.xxs)
        #endif
    }
}

/// A main thing to do, such as writing to the person. More than one address opens a menu.
struct PIMQuickAction: View {
    /// Something the action can use.
    struct Target: Identifiable {
        let title: String
        let url: URL

        var id: URL { url }
    }

    @Environment(\.brevTheme) private var theme
    @Environment(\.openURL) private var openURL
    let title: String
    let symbol: String
    let targets: [Target]

    var body: some View {
        if targets.count > 1 {
            Menu {
                ForEach(targets) { target in
                    Button(target.title) { openURL(target.url) }
                }
            } label: { face }
            #if os(macOS)
                .menuStyle(.button)
                .menuIndicator(.hidden)
                .fixedSize()
            #endif
                .buttonStyle(.plain)
        } else if let target = targets.first {
            Button { openURL(target.url) } label: { face }
                .buttonStyle(.plain)
        }
    }

    private var face: some View {
        #if os(iOS)
        VStack(spacing: BrevSpacing.xs) {
            Image(systemName: symbol).imageScale(.large)
            Text(verbatim: title).brevFont(.caption)
        }
        .foregroundStyle(theme.semanticAccent.color)
        .frame(maxWidth: 160, minHeight: 60)
        .background(theme.bgSecondary.color, in: RoundedRectangle(cornerRadius: BrevRadius.lg, style: .continuous))
        .contentShape(Rectangle())
        #else
        Label(title, systemImage: symbol)
            .brevFont(.body)
            .fontWeight(.medium)
            .foregroundStyle(theme.textPrimary.color)
            .padding(.horizontal, BrevSpacing.md)
            .frame(minHeight: 28)
            .background(
                theme.textPrimary.color.opacity(0.06),
                in: RoundedRectangle(cornerRadius: BrevRadius.md, style: .continuous)
            )
            .contentShape(Rectangle())
        #endif
    }
}

/// Where a record is saved: the calendar, list or address book, and the account when it has
/// another name.
struct PIMDetailOrigin: View {
    @Environment(\.brevTheme) private var theme
    let label: String
    let collection: PIMCollection?
    let source: PIMSource?
    /// The calendar's own colour.
    var color: Color?

    var body: some View {
        if let place = Self.text(collection: collection, source: source) {
            PIMDetailRow(label) {
                HStack(alignment: .firstTextBaseline, spacing: BrevSpacing.xs) {
                    if let color {
                        Circle()
                            .fill(color)
                            .frame(width: 8, height: 8)
                            .accessibilityHidden(true)
                    }
                    Text(verbatim: place)
                }
            }
        }
    }

    static func text(collection: PIMCollection?, source: PIMSource?) -> String? {
        let names = [collection?.displayName, source?.displayName].compactMap { $0 }.filter { !$0.isEmpty }
        guard let first = names.first else { return nil }
        return names.count == 2 && names[0] != names[1] ? "\(names[0]) · \(names[1])" : first
    }
}

/// Text helpers for the pages.
enum PIMDetailText {
    /// Calendar services save descriptions as HTML. Text without tags stays as it is, and a named
    /// link keeps its address after the name.
    static func plain(_ text: String) -> String {
        guard text.range(
            of: #"</?(a|b|i|u|p|br|div|span|ul|ol|li|strong|em|html|body)\b[^>]*>"#, options: [
                .regularExpression,
                .caseInsensitive
            ]
        ) != nil else { return text }
        let addressed = text.replacingOccurrences(
            of: #"<a\b[^>]*\bhref\s*=\s*["']([^"']+)["'][^>]*>(.*?)</a>"#, with: "$2 $1 ", options: [
                .regularExpression,
                .caseInsensitive
            ]
        )
        let stripped = HTMLTextStripper.plainText(from: addressed)
            .replacingOccurrences(of: #"(\S+://\S+)\s+\1(?=\s|$)"#, with: "$1", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return stripped.isEmpty ? text : stripped
    }

    /// Makes the web and email addresses in `text` open when they are pressed.
    static func linked(_ text: String) -> AttributedString {
        var result = AttributedString(text)
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return result }
        for match in detector.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            guard let url = match.url, ["http", "https", "mailto"].contains(url.scheme?.lowercased() ?? ""),
                  let range = Range(match.range, in: text),
                  let start = AttributedString.Index(range.lowerBound, within: result),
                  let end = AttributedString.Index(range.upperBound, within: result) else { continue }
            result[start ..< end].link = url
        }
        return result
    }

    /// Lets a long address continue on the next line at its own punctuation. The system would put a
    /// hyphen in it, which looks like a part of the address.
    static func breakable(_ address: String) -> String {
        address.replacingOccurrences(of: #"(?<=\w)(?=[@./?&=_-]\w)"#, with: "\u{200B}", options: .regularExpression)
    }

    /// The address when all of `text` is a link to the web.
    static func webURL(_ text: String) -> URL? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.contains(where: \.isWhitespace), let url = URL(string: text),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host() != nil else { return nil }
        return url
    }

    /// Opens a draft to an address in Brev.
    static func mailURL(_ address: String) -> URL? {
        var parts = URLComponents()
        parts.scheme = "mailto"
        parts.path = address.trimmingCharacters(in: .whitespacesAndNewlines)
        return parts.path.contains("@") ? parts.url : nil
    }

    /// Calls a number. Extensions and other words after it are left out.
    static func callURL(_ number: String) -> URL? {
        let dialed = number.prefix { !$0.isLetter && $0 != "," && $0 != ";" }
            .filter { $0.isASCII && ($0.isNumber || "+*#".contains($0)) }
        guard dialed.contains(where: \.isNumber) else { return nil }
        return URL(string: "tel:\(dialed.replacingOccurrences(of: "#", with: "%23"))")
    }
}

/// Puts text on the clipboard.
enum TextClipboard {
    static func copy(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }
}
