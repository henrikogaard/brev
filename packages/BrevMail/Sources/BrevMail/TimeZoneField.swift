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

/// Names time zones the way people do: the city and how far it is from GMT.
enum TimeZonePresentation {
    /// One zone in the list.
    struct Choice: Identifiable, Hashable {
        /// The IANA identifier.
        let id: String
        let city: String
        /// Everything before the city, for example “Europe”.
        let region: String
        let offset: String
    }

    /// “Oslo (GMT+2)”, or the identifier itself when the system doesn't know it.
    static func title(for identifier: String, at date: Date) -> String {
        guard let zone = TimeZone(identifier: identifier) else { return identifier }
        let distance = offset(of: zone, at: date)
        // UTC and GMT are not cities, and their names already say the rest.
        guard identifier.contains("/") || distance != "GMT" else { return identifier }
        return "\(city(in: identifier)) (\(distance))"
    }

    /// The time zone that no country's clocks change.
    static let utc = "UTC"

    static func choices(at date: Date) -> [Choice] {
        ([utc] + TimeZone.knownTimeZoneIdentifiers).compactMap { identifier in
            guard identifier == utc || identifier.contains("/"), let zone = TimeZone(identifier: identifier) else { return nil }
            return Choice(
                id: identifier,
                city: city(in: identifier),
                region: identifier.split(separator: "/").dropLast().map(readable).joined(separator: ", "),
                offset: offset(of: zone, at: date)
            )
        }
        .sorted { $0.city.localizedStandardCompare($1.city) == .orderedAscending }
    }

    /// What stands beside the city: its region and how far it is from GMT.
    static func detail(of choice: Choice) -> String {
        [choice.region, choice.offset].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// Finds a zone by its city, its region or how far it is from GMT.
    static func matches(_ choice: Choice, query: String) -> Bool {
        let query = typed(query.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !query.isEmpty else { return true }
        return [choice.city, choice.region, typed(choice.offset)].contains {
            $0.range(of: query, options: [.caseInsensitive, .diacriticInsensitive]) != nil
        }
    }

    /// Keyboards have a hyphen and no minus sign.
    private static func typed(_ text: String) -> String {
        text.replacingOccurrences(of: "−", with: "-")
    }

    private static func city(in identifier: String) -> String {
        identifier.split(separator: "/").last.map(readable) ?? identifier
    }

    private static func readable(_ part: Substring) -> String {
        part.replacingOccurrences(of: "_", with: " ")
    }

    private static func offset(of zone: TimeZone, at date: Date) -> String {
        let minutes = zone.secondsFromGMT(for: date) / 60
        guard minutes != 0 else { return "GMT" }
        let sign = minutes < 0 ? "−" : "+"
        let hours = abs(minutes) / 60, rest = abs(minutes) % 60
        return rest == 0 ? "GMT\(sign)\(hours)" : "GMT\(sign)\(hours):\(String(format: "%02d", rest))"
    }
}

/// Chooses the time zone of an event from a list that can be searched. Without
/// a choice the event follows the calendar it is saved in.
///
/// iOS pushes the list, so the field has to be inside a navigation stack. macOS
/// shows it in a popover.
struct TimeZoneField: View {
    @Environment(\.brevTheme) private var theme
    /// The IANA identifier; empty for the calendar's own.
    @Binding var identifier: String
    /// Decides whether daylight saving time counts.
    let date: Date
    #if os(macOS)
    @State private var isShowingList = false
    #endif

    private var title: String {
        identifier.isEmpty
            ? String(localized: "Same as the calendar", bundle: .module)
            : TimeZonePresentation.title(for: identifier, at: date)
    }

    var body: some View {
        #if os(iOS)
        NavigationLink {
            TimeZoneList(identifier: $identifier, date: date)
                .navigationTitle(Text("Time zone", bundle: .module))
                .navigationBarTitleDisplayMode(.inline)
        } label: {
            LabeledContent(String(localized: "Time zone", bundle: .module)) {
                Text(verbatim: title)
            }
        }
        #else
        Button {
            isShowingList = true
        } label: {
            HStack(spacing: BrevSpacing.xs) {
                Text(verbatim: title)
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .imageScale(.small)
                    .foregroundStyle(theme.textSecondary.color)
                    .accessibilityHidden(true)
            }
        }
        // Grey like the menus around it, not tinted with the accent.
        .tint(nil)
        .accessibilityLabel(Text("Time zone", bundle: .module))
        .accessibilityValue(title)
        .popover(isPresented: $isShowingList, arrowEdge: .bottom) {
            TimeZoneList(identifier: $identifier, date: date) { isShowingList = false }
                .frame(width: 320, height: 360)
        }
        #endif
    }
}

struct TimeZoneList: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @Binding var identifier: String
    let date: Date
    var onChosen: (() -> Void)?
    @State private var query = ""
    @State private var choices: [TimeZonePresentation.Choice] = []

    var body: some View {
        list
            .task { choices = TimeZonePresentation.choices(at: date) }
    }

    private var matching: [TimeZonePresentation.Choice] {
        choices.filter { TimeZonePresentation.matches($0, query: query) }
    }

    /// The usual answers, above the long list.
    @ViewBuilder
    private var ownZones: some View {
        if query.isEmpty {
            row(title: String(localized: "Same as the calendar", bundle: .module), detail: nil, id: "")
            row(
                title: TimeZonePresentation.title(for: TimeZone.current.identifier, at: date),
                detail: String(localized: "This device", bundle: .module),
                id: TimeZone.current.identifier
            )
            row(
                title: TimeZonePresentation.title(for: TimeZonePresentation.utc, at: date),
                detail: nil,
                id: TimeZonePresentation.utc
            )
        }
    }

    #if os(iOS)
    private var list: some View {
        List {
            if query.isEmpty {
                Section { ownZones }
                    .brevSheetRow()
            }
            Section {
                ForEach(matching) { row(title: $0.city, detail: TimeZonePresentation.detail(of: $0), id: $0.id) }
            }
            .brevSheetRow()
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(theme.bgPrimary.color)
        .searchable(
            text: $query,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: Text("Search for a city", bundle: .module)
        )
        .brevSearchHint()
        .overlay {
            if !choices.isEmpty, matching.isEmpty { ContentUnavailableView.search(text: query) }
        }
    }
    #else
    private var list: some View {
        VStack(spacing: 0) {
            BrevSearchField(
                text: $query,
                prompt: String(localized: "Search for a city", bundle: .module),
                onCommand: { command in
                    guard command == #selector(NSResponder.insertNewline(_:)), let match = returnPick else { return false }
                    choose(match.id)
                    return true
                }
            )
            .padding(BrevSpacing.sm)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    let found = matching
                    let picked = returnPick?.id
                    ownZones
                    if query.isEmpty { BrevDivider().padding(BrevSpacing.xs) }
                    ForEach(found) {
                        row(
                            title: $0.city,
                            detail: TimeZonePresentation.detail(of: $0),
                            id: $0.id,
                            isHighlighted: $0.id == picked
                        )
                    }
                    if !choices.isEmpty, found.isEmpty {
                        BrevEmptyState(
                            title: String(localized: "No matching cities", bundle: .module), systemImage: "magnifyingglass"
                        )
                    }
                }
                .padding(.horizontal, BrevSpacing.sm)
                .padding(.bottom, BrevSpacing.sm)
            }
        }
        .background(theme.bgPrimary.color)
    }

    /// What Return picks while searching: the first city in the list.
    private var returnPick: TimeZonePresentation.Choice? {
        query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : matching.first
    }

    private func row(title: String, detail: String?, id: String, isHighlighted: Bool = false) -> some View {
        BrevChoiceRow(
            title: title,
            systemImage: "checkmark",
            iconColor: identifier == id ? nil : .clear,
            detail: detail,
            isHighlighted: isHighlighted
        ) {
            choose(id)
        }
        .accessibilityValue(detail ?? "")
        .accessibilityAddTraits(identifier == id ? .isSelected : [])
    }
    #endif

    private func choose(_ id: String) {
        identifier = id
        onChosen?()
        #if os(iOS)
        dismiss()
        #endif
    }

    #if os(iOS)
    private func row(title: String, detail: String?, id: String) -> some View {
        Button {
            choose(id)
        } label: {
            HStack(spacing: BrevSpacing.sm) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: title)
                        .brevFont(.body)
                        .foregroundStyle(theme.textPrimary.color)
                    if let detail {
                        Text(verbatim: detail)
                            .brevFont(.footnote)
                            .foregroundStyle(theme.textSecondary.color)
                    }
                }
                Spacer(minLength: BrevSpacing.sm)
                if identifier == id {
                    Image(systemName: "checkmark")
                        .foregroundStyle(theme.accent.color)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(identifier == id ? .isSelected : [])
    }
    #endif
}
