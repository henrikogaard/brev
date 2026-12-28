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

import SwiftUI

/// Picks 12 or 24 hours for the calendar, on the Appearance page.
struct ClockFormatSettingsRow: View {
    @AppStorage private var clockFormat: CalendarClockFormat

    /// The Mac's menu shows the choice itself.
    private static func selectionTitle(_ format: CalendarClockFormat) -> String? {
        #if os(macOS)
        nil
        #else
        format.title
        #endif
    }

    init(settingsStore: SettingsPersistenceStore = .standard) {
        _clockFormat = AppStorage(
            wrappedValue: .system, CalendarClockFormat.key, store: settingsStore.defaults
        )
    }

    var body: some View {
        SettingsPickerRow(
            symbolName: "clock",
            title: CalendarClockFormat.settingTitle,
            subtitle: "",
            selection: $clockFormat,
            selectionTitle: Self.selectionTitle(clockFormat)
        ) {
            ForEach(CalendarClockFormat.allCases, id: \.self) { format in
                Text(format.title).tag(format)
            }
        }
    }
}
