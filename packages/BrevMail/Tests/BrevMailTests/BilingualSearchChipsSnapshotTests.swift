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
import AppKit
import BrevBackend
import BrevDesign
@testable import BrevMail
import BrevThemes
import SnapshotTesting
import SwiftUI
import Testing

/// macOS snapshot coverage for the search prompt and bilingual query chips (#296).
/// Set `RECORD_SNAPSHOTS=YES` to record or refresh baselines on macOS 26+.
@Suite("Bilingual search chips snapshots")
@MainActor
struct BilingualSearchChipsSnapshotTests {
    @Test("search field prompt and removable English/Norwegian chips render cleanly", arguments: ["light", "dark"])
    func searchFieldAndBilingualChips(_ mode: String) {
        let theme = mode == "dark" ? BrevTheme.brevMonoDark : .brevMonoLight
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 12, hour: 10, minute: 0))!
        let englishPlan = NaturalLanguageSearchPlanner.plan(
            for: "offer from Maya with attachment last week",
            execution: .cacheOnly,
            now: now,
            calendar: calendar
        )
        let norwegianPlan = NaturalLanguageSearchPlanner.plan(
            for: "offer fra Maya med vedlegg forrige uke",
            execution: .cacheOnly,
            now: now,
            calendar: calendar
        )
        #expect(!englishPlan.chips.isEmpty)
        #expect(!norwegianPlan.chips.isEmpty)

        let view = VStack(alignment: .leading, spacing: 12) {
            MessageListSearchField(
                text: .constant(""),
                prompt: MessageListSearchFieldPolicy.searchPrompt(platform: .macOS, searchesInbox: true)
            )
            VStack(spacing: BrevSpacing.xxs) {
                MessageListSearchField(
                    text: .constant("from Maya last week"),
                    prompt: MessageListSearchFieldPolicy.searchPrompt(platform: .macOS, searchesInbox: true)
                )
                .padding(.horizontal, BrevSpacing.md)
                MailSearchOptionsBar(
                    execution: .constant(.cacheThenServer),
                    availableExecutions: [.cacheOnly, .cacheThenServer, .serverOnly],
                    isUnifiedInbox: true,
                    resultCount: 1
                )
            }
            .frame(width: 360)
            HStack(spacing: 6) {
                NaturalLanguageSearchChipStrip(chips: englishPlan.chips, onRemove: { _ in })
            }
            HStack(spacing: 6) {
                NaturalLanguageSearchChipStrip(chips: norwegianPlan.chips, onRemove: { _ in })
            }
        }
        .padding(16)
        .frame(width: 520, height: 232, alignment: .topLeading)
        .background(theme.bgPrimary.color)
        .brevTheme(theme)
        .environment(\.colorScheme, theme.mode.colorScheme)
        .environment(\.locale, Locale(identifier: "en_US"))

        let host = NSHostingController(rootView: view)
        host.view.appearance = NSAppearance(named: mode == "dark" ? .darkAqua : .aqua)
        assertSnapshot(
            of: host,
            as: .image(precision: 0.99, perceptualPrecision: 0.98, size: CGSize(width: 520, height: 232)),
            named: "bilingual-search-chips-" + mode,
            record: ProcessInfo.processInfo.environment["RECORD_SNAPSHOTS"] == "YES" ? .all : nil
        )
    }
}
#endif
