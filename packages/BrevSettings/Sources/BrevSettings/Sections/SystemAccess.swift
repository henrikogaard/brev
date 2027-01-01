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
import Contacts
import Observation
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Brev's pages in the system's own settings, for what only the user can allow
/// there.
@MainActor
enum SystemSettingsPage {
    case notifications
    /// Brev's page in the iOS settings, which has the Background App Refresh switch.
    case app
    case contacts

    static let openTitle = settingsText(
        mac: String(localized: "Open System Settings", bundle: .module),
        phone: String(localized: "Open Settings", bundle: .module)
    )

    func open() {
        #if os(macOS)
        let address = switch self {
        case .notifications:
            "x-apple.systempreferences:com.apple.Notifications-Settings.extension"
                + (Bundle.main.bundleIdentifier.map { "?id=" + $0 } ?? "")
        case .app:
            "x-apple.systempreferences:"
        case .contacts:
            "x-apple.systempreferences:com.apple.preference.security?Privacy_Contacts"
        }
        if let url = URL(string: address) { NSWorkspace.shared.open(url) }
        #else
        let address = switch self {
        case .notifications: UIApplication.openNotificationSettingsURLString
        case .app, .contacts: UIApplication.openSettingsURLString
        }
        if let url = URL(string: address) { UIApplication.shared.open(url) }
        #endif
    }
}

/// Whether the system lets Brev check for mail while it is closed. The Mac app
/// has no such limit.
enum BackgroundMailStatus: Equatable, Sendable {
    case available
    case lowPowerMode
    case off
    case restricted

    @MainActor static var current: Self {
        #if os(iOS)
        // First, because iOS pauses background refresh in this mode whatever the switch says.
        if ProcessInfo.processInfo.isLowPowerModeEnabled { return .lowPowerMode }
        return switch UIApplication.shared.backgroundRefreshStatus {
        case .denied: .off
        case .restricted: .restricted
        case .available: .available
        @unknown default: .available
        }
        #else
        return .available
        #endif
    }
}

extension View {
    /// Runs `action` when the user comes back to Brev, such as from the
    /// system's settings.
    func onReturnToApp(perform action: @escaping () -> Void) -> some View {
        #if os(macOS)
        let returned = NSApplication.didBecomeActiveNotification
        #else
        let returned = UIApplication.didBecomeActiveNotification
        #endif
        return onReceive(NotificationCenter.default.publisher(for: returned)) { _ in action() }
    }
}

/// Whether the system lets Brev read Contacts.
@MainActor
@Observable
final class ContactsAccess {
    private(set) var status: CNAuthorizationStatus
    @ObservationIgnored private let read: () -> CNAuthorizationStatus

    init(read: @escaping () -> CNAuthorizationStatus = { CNContactStore.authorizationStatus(for: .contacts) }) {
        self.read = read
        status = read()
    }

    /// The user or the owner of the device said no, so asking again does nothing.
    var isDenied: Bool { status == .denied || status == .restricted }

    func refresh() {
        status = read()
    }

    /// Asks the first time a switch needs Contacts.
    /// - Returns: Whether Brev may read them.
    func request() async -> Bool {
        if read() == .notDetermined { _ = try? await CNContactStore().requestAccess(for: .contacts) }
        refresh()
        return status != .notDetermined && !isDenied
    }
}

/// Says why a switch that needs Contacts does nothing.
struct ContactsAccessNotice: View {
    let access: ContactsAccess

    var body: some View {
        if access.isDenied {
            BrevInlineStatus(
                message: String(localized: "The system doesn't let Brev read your contacts.", bundle: .module),
                tone: .warning,
                actionTitle: SystemSettingsPage.openTitle,
                onAction: { SystemSettingsPage.contacts.open() },
                lineLimit: nil
            )
            .settingsStatusPlacement()
        }
    }
}
