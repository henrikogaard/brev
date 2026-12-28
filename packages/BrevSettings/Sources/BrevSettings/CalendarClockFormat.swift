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

import Foundation

/// Whether Brev writes times with 12 or 24 hours, independent of the device language and time zone.
public enum CalendarClockFormat: String, CaseIterable, Sendable {
    case system
    case twentyFourHour
    case twelveHour

    /// Where this device keeps the choice. The name is from when only the calendar followed it.
    public static let key = "calendar.clockFormat"

    static var settingTitle: String { String(localized: "Time format", bundle: .module) }

    var title: String {
        switch self {
        case .system: String(localized: "System", bundle: .module)
        case .twentyFourHour: String(localized: "24-hour", bundle: .module)
        case .twelveHour: String(localized: "12-hour", bundle: .module)
        }
    }

    /// Preserve the system's live preferences unless the user explicitly overrides the hour cycle.
    public func locale(for locale: Locale) -> Locale {
        guard self != .system else { return locale }
        var components = Locale.Components(locale: locale)
        components.hourCycle = self == .twentyFourHour ? .zeroToTwentyThree : .oneToTwelve
        return Locale(components: components)
    }

    /// The saved choice, or the system's when there is none.
    static func saved(in defaults: UserDefaults) -> CalendarClockFormat {
        defaults.string(forKey: key).flatMap(CalendarClockFormat.init(rawValue:)) ?? .system
    }

    /// The locale to write a time in where no view passes one on, such as in a toast.
    public static func displayLocale(defaults: UserDefaults = .standard) -> Locale {
        saved(in: defaults).locale(for: .autoupdatingCurrent)
    }
}

extension SettingsPersistenceStore {
    /// The locale to write times in on settings pages, so they look the way
    /// the user reads times everywhere else in Brev.
    func clockLocale(for locale: Locale) -> Locale {
        CalendarClockFormat.saved(in: defaults).locale(for: locale)
    }
}
