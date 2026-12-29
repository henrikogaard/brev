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

/// The calendars, contact groups or task lists of one connected account.
struct PIMSidebarSection: Identifiable, Equatable {
    struct Item: Identifiable, Equatable {
        let collection: PIMCollection
        var count: Int?

        var id: PIMCollection.ID { collection.id }
    }

    let id: PIMSource.ID
    let title: String
    var items: [Item]

    /// Sections in account order. Accounts without anything to list are left out.
    static func make(
        sourceIDs: [PIMSource.ID],
        title: (PIMSource.ID) -> String,
        collections: [PIMSource.ID: [PIMCollection]],
        counts: [PIMCollection.ID: Int]? = nil
    ) -> [Self] {
        let sections = sourceIDs.compactMap { sourceID -> Self? in
            let sorted = (collections[sourceID] ?? []).sorted {
                $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
            }
            guard !sorted.isEmpty else { return nil }
            return Self(
                id: sourceID,
                title: title(sourceID),
                items: sorted.map { collection in
                    Item(collection: collection, count: counts.map { $0[collection.id] ?? 0 })
                }
            )
        }
        // By name, so an account keeps its place. Two with the same name go by ID.
        return sections.sorted {
            switch $0.title.localizedStandardCompare($1.title) {
            case .orderedAscending: true
            case .orderedDescending: false
            case .orderedSame: $0.id < $1.id
            }
        }
    }
}

#if os(macOS)
/// The leading column of the Calendar, Contacts and Tasks windows on the Mac.
///
/// Calendars have a checkbox in their own color, because several can show at
/// once. Contact groups and task lists are one choice, like folders in Mail.
struct PIMSourceSidebar: View {
    /// The row above the groups or lists that shows everything.
    struct AllRow {
        let title: String
        let symbol: String
        let count: Int
    }

    enum Mode {
        case visibility((PIMCollection, Bool) -> Void)
        case filter(Binding<PIMCollection.ID?>, all: AllRow)
    }

    @Environment(\.brevTheme) private var theme

    /// Names the column for VoiceOver: "Calendars", "Groups" or "Lists".
    let title: String
    let sections: [PIMSidebarSection]
    let mode: Mode

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: BrevSpacing.lg) {
                if case .filter(let selection, let all) = mode {
                    PIMSidebarFilterRow(
                        title: all.title, count: all.count, isSelected: selection.wrappedValue == nil,
                        icon: { Image(systemName: all.symbol) },
                        action: { selection.wrappedValue = nil }
                    )
                }
                ForEach(sections) { section in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: section.title)
                            .brevFont(.caption, desktopSize: 11)
                            .fontWeight(.semibold)
                            .foregroundStyle(theme.textSecondary.color)
                            .lineLimit(1)
                            .padding(.horizontal, BrevSpacing.sm)
                            .padding(.bottom, BrevSpacing.xs)
                            .accessibilityAddTraits(.isHeader)
                        ForEach(section.items) { row(for: $0) }
                    }
                }
            }
            .padding(.horizontal, BrevSpacing.sm)
            .padding(.vertical, BrevSpacing.md)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(title)
    }

    @ViewBuilder
    private func row(for item: PIMSidebarSection.Item) -> some View {
        switch mode {
        case .visibility(let setVisible):
            Toggle(isOn: Binding(
                get: { item.collection.isVisible },
                set: { setVisible(item.collection, $0) }
            )) {
                Text(verbatim: item.collection.displayName)
            }
            .toggleStyle(PIMCalendarCheckboxStyle(color: color(of: item.collection)))
            .help(item.collection.displayName)
        case .filter(let selection, _):
            PIMSidebarFilterRow(
                title: item.collection.displayName, count: item.count ?? 0,
                isSelected: selection.wrappedValue == item.id,
                icon: {
                    if item.collection.kind == .tasks {
                        Circle().fill(color(of: item.collection).color).frame(width: 9, height: 9)
                    } else {
                        Image(systemName: "person.2")
                    }
                },
                action: { selection.wrappedValue = item.id }
            )
        }
    }

    /// The provider's color, or the theme's when it sends none.
    private func color(of collection: PIMCollection) -> BrevColor {
        collection.colorHex.map { BrevColor($0) } ?? theme.info
    }
}

/// A calendar row: the whole row is the checkbox, filled with the calendar's color.
private struct PIMCalendarCheckboxStyle: ToggleStyle {
    let color: BrevColor

    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            PIMSidebarRowLabel(isSelected: false) {
                let shape = RoundedRectangle(cornerRadius: 4, style: .continuous)
                shape
                    .fill(configuration.isOn ? color.color : Color.clear)
                    .overlay { shape.strokeBorder(color.color, lineWidth: 1.5) }
                    .overlay {
                        if configuration.isOn {
                            Image(systemName: "checkmark")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(color.contrastingForeground.color)
                        }
                    }
                    .frame(width: 14, height: 14)
            } label: {
                configuration.label
            }
        }
        .brevPlainButtonStyle()
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(configuration.isOn
            ? String(localized: "Shown", bundle: .module)
            : String(localized: "Hidden", bundle: .module))
    }
}

/// One group or list. Only one is chosen at a time.
private struct PIMSidebarFilterRow<Icon: View>: View {
    @Environment(\.brevTheme) private var theme

    let title: String
    let count: Int
    let isSelected: Bool
    @ViewBuilder let icon: () -> Icon
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            PIMSidebarRowLabel(isSelected: isSelected) {
                icon()
                    .brevFont(.body, desktopSize: 13)
                    .foregroundStyle(theme.textSecondary.color)
            } label: {
                HStack(spacing: BrevSpacing.sm) {
                    Text(verbatim: title)
                        .fontWeight(isSelected ? .semibold : .regular)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if count > 0 {
                        Text(count, format: .number)
                            .brevFont(.caption, desktopSize: 12)
                            .monospacedDigit()
                            .foregroundStyle(theme.textSecondary.color)
                    }
                }
            }
        }
        .brevPlainButtonStyle()
        .help(title)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(count.formatted())
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default, action)
    }
}

/// Icon column, name and the hover and selection fill of the Mail sidebar.
private struct PIMSidebarRowLabel<Icon: View, Name: View>: View {
    @Environment(\.brevTheme) private var theme
    @State private var isHovered = false

    let isSelected: Bool
    @ViewBuilder let icon: () -> Icon
    @ViewBuilder let label: () -> Name

    var body: some View {
        HStack(spacing: BrevSpacing.sm) {
            icon().frame(width: 20)
            label()
                .brevFont(.body, desktopSize: 13)
                .foregroundStyle(theme.textPrimary.color)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, BrevSpacing.sm)
        .frame(minHeight: 28)
        .background {
            let shape = RoundedRectangle(
                cornerRadius: FolderSidebarSelectionPresentation.cornerRadius, style: .continuous
            )
            if isSelected {
                shape.fill(BrevSelectionPalette(theme: theme).background.color)
            } else if isHovered {
                shape.fill(theme.textPrimary.color.opacity(0.06))
            }
        }
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
    }
}

/// Names what the list shows, with room for a menu at the end.
struct PIMListHeader<Accessory: View>: View {
    @Environment(\.brevTheme) private var theme

    let title: String
    let count: Int
    @ViewBuilder let accessory: () -> Accessory

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: BrevSpacing.sm) {
            Text(verbatim: title)
                .brevFont(.headline, desktopSize: 15)
                .foregroundStyle(theme.textPrimary.color)
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            Text(count, format: .number)
                .brevFont(.caption, desktopSize: 12)
                .monospacedDigit()
                .foregroundStyle(theme.textSecondary.color)
            Spacer(minLength: BrevSpacing.sm)
            accessory()
        }
        .padding(.horizontal, BrevSpacing.lg)
        .frame(minHeight: 32)
    }
}

#endif

extension CalendarBrowsingModel {
    /// Every calendar, also the hidden ones, so they can be shown again.
    var sidebarSections: [PIMSidebarSection] {
        PIMSidebarSection.make(sourceIDs: cacheSourceIDs, title: sourceName, collections: collectionsBySource)
    }
}

extension ContactsBrowsingModel {
    /// The groups that show, with the number of people in each.
    var sidebarSections: [PIMSidebarSection] {
        var idsByKey: [PIMSource.ID: [String: PIMCollection.ID]] = [:]
        for collection in collectionsBySource.values.joined() {
            idsByKey[collection.sourceID, default: [:]][collection.providerKey] = collection.id
        }
        var counts: [PIMCollection.ID: Int] = [:]
        for contact in shownContacts {
            if let collectionID = contact.collectionID {
                counts[collectionID, default: 0] += 1
            } else {
                for key in Set(contact.groupKeys) {
                    if let id = idsByKey[contact.sourceID]?[key] { counts[id, default: 0] += 1 }
                }
            }
        }
        return PIMSidebarSection.make(
            sourceIDs: cacheSourceIDs, title: sourceName,
            collections: collectionsBySource.mapValues { $0.filter(\.isVisible) }, counts: counts
        )
    }
}

extension TasksBrowsingModel {
    /// The lists that show, with the number of open tasks in each.
    var sidebarSections: [PIMSidebarSection] {
        PIMSidebarSection.make(
            sourceIDs: cacheSourceIDs, title: sourceName,
            collections: collectionsBySource.mapValues { $0.filter(\.isVisible) },
            counts: Dictionary(grouping: openTasks, by: \.collectionID).mapValues(\.count)
        )
    }

    /// Open tasks in the lists that show, whatever is chosen or searched for.
    var openTasks: [PIMTask] {
        let hidden = Set(collectionsBySource.values.joined().filter { !$0.isVisible }.map(\.id))
        return tasks.filter { !$0.isCompleted && !hidden.contains($0.collectionID) }
    }
}
