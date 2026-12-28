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
import Foundation
import SwiftUI

/// Something settings search can find: a page, or one row on it.
struct SettingsSearchEntry: Identifiable, Sendable {
    struct ID: Hashable {
        let place: SettingsPlace
        let title: String
    }

    /// The link the entry belongs to. Without that link in this build, the entry is left out.
    let section: SettingsSection
    let place: SettingsPlace
    let title: String
    /// The title of the row to scroll to. Nil opens the page from the top.
    let row: String?
    /// Whether the entry is the page itself and not something on it.
    let isPage: Bool
    fileprivate let searchTitle: SettingsSearchText
    fileprivate let searchTerms: SettingsSearchText

    /// - Parameter terms: Other words people use for it, separated by commas. Searched, never shown.
    init(
        section: SettingsSection,
        place: SettingsPlace,
        title: String,
        row: String? = nil,
        isPage: Bool = false,
        terms: String = ""
    ) {
        self.section = section
        self.place = place
        self.title = title
        self.row = row
        self.isPage = isPage
        searchTitle = SettingsSearchText(title)
        searchTerms = SettingsSearchText(terms)
    }

    var id: ID { ID(place: place, title: title) }

    /// The pages that lead to it, such as "Storage › Advanced".
    var trail: String {
        let names = [place.page.title] + place.path.map(\.title)
        return names.dropLast(isPage ? 1 : 0).joined(separator: " › ")
    }
}

/// Text made easy to compare with what someone types: no case, accents or punctuation.
/// "E-post" is found as "e-post", "e post" and "epost".
struct SettingsSearchText: Sendable {
    /// The words with one space before each, so a word's start is easy to find.
    let words: String
    /// The same, with hyphenated words also written as one.
    let looseWords: String

    init(_ text: String) {
        words = Self.words(in: text)
        looseWords = text.contains("-") ? words + Self.words(in: text.replacingOccurrences(of: "-", with: "")) : words
    }

    static func words(in text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: .current)
            .split { !$0.isLetter && !$0.isNumber }
            .map { " " + $0 }
            .joined()
    }
}

/// Finds settings by their name, by the page they are on and by other words for them.
enum SettingsSearch {
    /// The entries that match, best first. Equally good ones keep the order of the sidebar.
    static func results(for query: String, in entries: [SettingsSearchEntry]) -> [SettingsSearchEntry] {
        let query = SettingsSearchText.words(in: query)
        guard !query.isEmpty else { return [] }
        return entries.enumerated()
            .compactMap { offset, entry in rank(entry, for: query).map { (rank: $0, offset: offset, entry: entry) } }
            .sorted { ($0.rank, $0.offset) < ($1.rank, $1.offset) }
            .map(\.entry)
    }

    /// Whether a link leads to something that matches, for the command palette.
    static func matches(_ query: String, section: SettingsSection) -> Bool {
        let query = SettingsSearchText.words(in: query)
        guard !query.isEmpty else { return false }
        return pageEntries.contains { $0.section == section && rank($0, for: query) != nil }
    }

    /// How well an entry matches, from 0 for its exact name. Nil when it does not.
    ///
    /// One or two letters only match the start of a word: "ai" is not looked for in "email".
    private static func rank(_ entry: SettingsSearchEntry, for query: String) -> Int? {
        let title = entry.searchTitle
        if title.words == query { return 0 }
        if title.words.hasPrefix(query) { return 1 }
        if title.looseWords.contains(query) { return 2 }
        let words = query.split(separator: " ")
        let phrase = String(query.dropFirst())
        if phrase.count > 2, title.words.contains(phrase) { return 3 }
        let text = title.looseWords + entry.searchTerms.looseWords
        return words.allSatisfy { text.contains(($0.count > 2 ? "" : " ") + $0) } ? 4 : nil
    }
}

private struct SettingsSearchTargetKey: EnvironmentKey {
    static let defaultValue: String? = nil
}

extension EnvironmentValues {
    /// The title of the row a search result leads to. `SectionScaffold` scrolls to it.
    var settingsSearchTarget: String? {
        get { self[SettingsSearchTargetKey.self] }
        set { self[SettingsSearchTargetKey.self] = newValue }
    }
}
