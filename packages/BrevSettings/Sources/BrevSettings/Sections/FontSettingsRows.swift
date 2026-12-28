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

/// The font of the mail window: one choice for everything, or one per part
/// (ADR-0086).
struct FontSettingsRows: View {
    static let title = String(localized: "Font", bundle: .module)

    @SectionFontFamily private var sidebarFamily: MailboxFontFamily
    @SectionFontFamily private var listFamily: MailboxFontFamily
    @SectionFontFamily private var readerFamily: MailboxFontFamily
    /// Keeps the rows for each part open while they still have the same font.
    @State private var choosesPerPart = false
    private let defaults: UserDefaults

    init(settingsStore: SettingsPersistenceStore = .standard) {
        defaults = settingsStore.defaults
        _sidebarFamily = SectionFontFamily(.sidebar, store: settingsStore.defaults)
        _listFamily = SectionFontFamily(.messageList, store: settingsStore.defaults)
        _readerFamily = SectionFontFamily(.reader, store: settingsStore.defaults)
    }

    /// Writes `family` to every section key.
    static func applyToAll(_ family: MailboxFontFamily, in defaults: UserDefaults) {
        for section in BrevFontSection.allCases {
            defaults.set(family.rawValue, forKey: section.preferenceKey)
        }
    }

    /// The font every part shares, or `nil` when they differ.
    static func sharedFamily(of families: [MailboxFontFamily]) -> MailboxFontFamily? {
        guard let first = families.first, families.allSatisfy({ $0 == first }) else { return nil }
        return first
    }

    private var sharedFamily: MailboxFontFamily? {
        choosesPerPart ? nil : Self.sharedFamily(of: BrevFontSection.allCases.map(family(for:)))
    }

    var body: some View {
        SettingsRowStack {
            SettingsPickerRow(
                symbolName: "textformat",
                title: Self.title,
                subtitle: "",
                selection: sharedBinding
            ) {
                families(tag: { Optional($0) })
                Divider()
                Text("Different for each part", bundle: .module).tag(MailboxFontFamily?.none)
            }

            if sharedFamily == nil {
                ForEach(BrevFontSection.allCases) { section in
                    SettingsPickerRow(
                        symbolName: section.symbolName,
                        title: section.title,
                        subtitle: "",
                        selection: binding(for: section)
                    ) {
                        families(tag: { $0 })
                    }
                }
            }
        }
    }

    private func families(tag: @escaping (MailboxFontFamily) -> some Hashable) -> some View {
        ForEach(MailboxFontFamily.allCases) { family in
            Text(family.title).tag(tag(family))
        }
    }

    private var sharedBinding: Binding<MailboxFontFamily?> {
        Binding(
            get: { sharedFamily },
            set: { family in
                choosesPerPart = family == nil
                if let family { Self.applyToAll(family, in: defaults) }
            }
        )
    }

    private func family(for section: BrevFontSection) -> MailboxFontFamily {
        switch section {
        case .sidebar: sidebarFamily
        case .messageList: listFamily
        case .reader: readerFamily
        }
    }

    private func binding(for section: BrevFontSection) -> Binding<MailboxFontFamily> {
        Binding(
            get: { family(for: section) },
            set: { defaults.set($0.rawValue, forKey: section.preferenceKey) }
        )
    }
}
