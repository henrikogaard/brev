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

import BrevCalendar
import BrevDesign
import BrevThemes
import SwiftUI

/// The directory under letter headings. A long list also gets the system's letter index, or a
/// letter menu where the system has none. On the Mac that menu is in the heading above the list.
public struct ContactsListView: View {
    @Environment(\.brevTheme) private var theme
    /// Letter buckets in alphabetical order ("#" trails).
    let sections: [ContactsBrowsingModel.LetterSection]
    /// Selection shared with the detail pane.
    @Binding var selectedContactID: PIMContact.ID?
    /// Set to a contact to put it at the top of the list. The list sets it back to nil.
    @Binding var scrollTarget: PIMContact.ID?

    public init(
        sections: [ContactsBrowsingModel.LetterSection],
        selectedContactID: Binding<PIMContact.ID?>,
        scrollTarget: Binding<PIMContact.ID?> = .constant(nil)
    ) {
        self.sections = sections
        _selectedContactID = selectedContactID
        _scrollTarget = scrollTarget
    }

    public var body: some View {
        ScrollViewReader { proxy in
            List {
                ForEach(sections) { section in
                    Section {
                        rows(of: section)
                    } header: {
                        Text(verbatim: section.letter)
                            .brevFont(.caption, desktopSize: 12)
                            .fontWeight(.semibold)
                            .foregroundStyle(theme.textSecondary.color)
                            .textCase(nil)
                            .pimSectionHeadingInset()
                    }
                    .letterIndexLabel(section.letter)
                }
            }
            .listStyle(.plain)
            #if os(iOS)
                .contentMargins(.top, 0, for: .scrollContent)
                .listSectionSpacing(.compact)
            #endif
                .letterIndex(isShown: Self.isLong(sections))
                .scrollContentBackground(.hidden)
                .accessibilityLabel(String(localized: "Contacts", bundle: .module))
                .modifier(DirectorySelection(selection: $selectedContactID, proxy: proxy) {
                    sections.flatMap { $0.contacts.map(\.id) }
                })
                .onChange(of: scrollTarget) { _, target in
                    guard let target else { return }
                    proxy.scrollTo(target, anchor: .top)
                    scrollTarget = nil
                }
            #if os(iOS)
                .toolbar {
                    if Self.isLong(sections), !Self.systemHasLetterIndex {
                        ToolbarItem(placement: .secondaryAction) {
                            ContactsLetterMenu(sections: sections) { proxy.scrollTo($0, anchor: .top) }
                        }
                    }
                }
            #endif
        }
    }

    /// Whether scrolling alone is a slow way through the list.
    static func isLong(_ sections: [ContactsBrowsingModel.LetterSection]) -> Bool {
        sections.count > 1 && sections.reduce(0) { $0 + $1.contacts.count } >= 20
    }

    #if os(iOS)
    private static var systemHasLetterIndex: Bool {
        #if compiler(>=6.2)
        if #available(iOS 26, *) { return true }
        #endif
        return false
    }
    #endif

    private func rows(of section: ContactsBrowsingModel.LetterSection) -> some View {
        ForEach(section.contacts) { contact in
            let selected = selectedContactID == contact.id
            Button { selectedContactID = contact.id } label: {
                ContactRowView(contact: contact, isSelected: selected)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .listRowInsets(EdgeInsets(top: 2, leading: 16, bottom: 2, trailing: 16))
            #if os(iOS)
                .listRowSeparator(selected ? .hidden : .visible)
                // The headings already part the letters.
                .listRowSeparator(contact.id == section.contacts.first?.id ? .hidden : .automatic, edges: .top)
                .listRowSeparator(contact.id == section.contacts.last?.id ? .hidden : .automatic, edges: .bottom)
                .listRowSeparatorTint(theme.separator.color)
                .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] + 32 + BrevSpacing.md }
            #else
                .listRowSeparator(.hidden)
            #endif
                .listRowBackground(PIMSelectionRowBackground(isSelected: selected))
        }
    }
}

/// Leads to the first contact under each letter.
struct ContactsLetterMenu: View {
    let sections: [ContactsBrowsingModel.LetterSection]
    let onSelect: (PIMContact.ID) -> Void

    var body: some View {
        Menu {
            ForEach(sections) { section in
                if let first = section.contacts.first {
                    Button(section.letter) { onSelect(first.id) }
                }
            }
        } label: {
            Label(String(localized: "Jump to letter", bundle: .module), systemImage: "textformat.abc")
        }
    }
}

private extension View {
    /// The letter for this section in the index at the edge of the list.
    @ViewBuilder
    func letterIndexLabel(_ letter: String) -> some View {
        #if os(iOS) && compiler(>=6.2)
        if #available(iOS 26, *) {
            sectionIndexLabel(Text(verbatim: letter))
        } else {
            self
        }
        #else
        self
        #endif
    }

    @ViewBuilder
    func letterIndex(isShown: Bool) -> some View {
        #if os(iOS) && compiler(>=6.2)
        if #available(iOS 26, *) {
            listSectionIndexVisibility(isShown ? .visible : .hidden)
        } else {
            self
        }
        #else
        self
        #endif
    }
}

/// Organizer rows use separate plain buttons so List never paints over
/// the theme selection or selects a task through its completion control.
struct DirectorySelection: ViewModifier {
    @Binding var selection: String?
    let proxy: ScrollViewProxy
    let rowIDs: () -> [String]

    func body(content: Content) -> some View {
        content
            .onChange(of: selection, initial: true) { _, id in
                if let id { proxy.scrollTo(id) }
            }
        #if os(macOS)
            .focusable()
            .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { key in
                let ids = rowIDs()
                guard !ids.isEmpty else { return .ignored }
                let down = key.key == .downArrow
                let index = selection.flatMap { ids.firstIndex(of: $0) } ?? (down ? -1 : ids.count)
                selection = ids[min(ids.count - 1, max(0, index + (down ? 1 : -1)))]
                return .handled
            }
        #endif
    }
}

/// One contact row in the list — monogram, display name, and a
/// secondary line (title · organization, else first email/phone).
/// Extracted so the row renders identically in the List and in
/// snapshot fixtures (List cells never materialize inside a bare
/// hosting controller).
public struct ContactRowView: View {
    @Environment(\.brevTheme) private var theme

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let contact: PIMContact
    let isSelected: Bool

    public init(contact: PIMContact, isSelected: Bool = false) {
        self.isSelected = isSelected
        self.contact = contact
    }

    public var body: some View {
        HStack(spacing: BrevSpacing.md) {
            ContactMonogram(contact: contact, diameter: 32)

            VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                Text(contact.displayName)
                    .brevFont(.subheadline, desktopSize: 13)
                    .fontWeight(isSelected ? .semibold : .medium)
                    .foregroundStyle(theme.textPrimary.color)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                if let subtitle = ContactPresentation.subtitle(
                    for: contact
                ) {
                    Text(subtitle)
                        .brevFont(.caption, desktopSize: 12)
                        .foregroundStyle(theme.textSecondary.color)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                }
            }
        }
        #if os(iOS)
        .multilineTextAlignment(.leading)
        .padding(.vertical, BrevSpacing.sm)
        #else
        .padding(.vertical, BrevSpacing.xxs)
        #endif
        .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// Keep the same monogram and contrast in the directory and contact header.
struct ContactMonogram: View {
    @Environment(\.brevTheme) private var theme
    let contact: PIMContact
    let diameter: CGFloat

    var body: some View {
        Text(ContactPresentation.initials(for: contact))
            .brevFont(diameter > 32 ? .title : .subheadline)
            .fontWeight(.semibold)
            .lineLimit(1)
            .minimumScaleFactor(0.4)
            .dynamicTypeSize(...DynamicTypeSize.xLarge)
            .foregroundStyle(theme.textOnNeutralFill.color)
            .frame(width: diameter, height: diameter)
            .background(theme.neutralFill(), in: Circle())
            .accessibilityHidden(true)
    }
}
