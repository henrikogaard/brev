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
import BrevSettings
import SwiftUI

/// The clock chosen in Settings, with the calendar that grids and event ranges are written in.
struct CalendarDisplayClock: DynamicProperty {
    @BrevPreference(CalendarClockFormat.key) private var format = CalendarClockFormat.system
    @Environment(\.locale) private var locale
    @Environment(\.calendar) private var calendar

    var displayLocale: Locale { format.locale(for: locale) }

    var displayCalendar: Calendar {
        var result = calendar
        result.locale = displayLocale
        return result
    }
}

/// Native pickers use the locale. Grid labels and event ranges use the calendar.
struct CalendarClockModifier: ViewModifier {
    private var clock = CalendarDisplayClock()

    func body(content: Content) -> some View {
        content
            .environment(\.locale, clock.displayLocale)
            .environment(\.calendar, clock.displayCalendar)
    }
}
