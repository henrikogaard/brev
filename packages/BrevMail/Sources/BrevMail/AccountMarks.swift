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
import BrevSettings
import BrevThemes
import BrevWidgets

/// The name and colour an account has outside Brev's windows: in the widget
/// and in an expanded notification. There are none while Brev has one account,
/// because then every message is from the same one.
@MainActor
enum AccountMarks {
    struct Mark: Equatable {
        let name: String
        let color: WidgetColor?
    }

    private static var marks: [BrevAccount.ID: Mark] = [:]

    /// The mark of an account, from the mailboxes the sidebar listed last.
    static func mark(for accountID: BrevAccount.ID) -> Mark? { marks[accountID] }

    /// Reads the accounts in the order the sidebar lists them.
    static func update(from sections: [MailSourceSection]) {
        marks = marks(of: sections)
    }

    static func marks(of sections: [MailSourceSection]) -> [BrevAccount.ID: Mark] {
        guard Set(sections.map(\.account.id)).count > 1 else { return [:] }
        return Dictionary(sections.map { section in
            (section.account.id, Mark(name: section.title, color: color(of: section.id, in: sections.map(\.id))))
        }, uniquingKeysWith: { first, _ in first })
    }

    /// The colour the sidebar gives a mailbox, in the light and the dark theme.
    static func color(of sourceID: MailSourceID, in orderedSourceIDs: [MailSourceID]) -> WidgetColor? {
        let category = MailIdentityColorPolicy.sourceCategory(sourceID: sourceID, orderedSourceIDs: orderedSourceIDs)
        return category.map { category in
            let themes = themes()
            return WidgetColor(
                light: themes.light.categoryColor(category).hex,
                dark: themes.dark.categoryColor(category).hex
            )
        }
    }

    /// The themes Brev uses while the system is light and while it is dark.
    static func themes() -> (light: BrevTheme, dark: BrevTheme) {
        let settings = AppearanceThemeSettings.load()
        return (settings.resolvedTheme(prefersDark: false), settings.resolvedTheme(prefersDark: true))
    }
}
