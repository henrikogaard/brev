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

@testable import BrevSettings
import Testing

@Suite("NotificationPanePresentation")
struct NotificationPanePresentationTests {
    @Test("the page says what stands in the way of an alert, and nothing when all is well")
    func permission() {
        #expect(NotificationPanePresentation.permissionMessage(for: .notDetermined)?.contains("permission") == true)
        #expect(NotificationPanePresentation.permissionMessage(for: .provisional)?.contains("quietly") == true)
        #expect(NotificationPanePresentation.permissionMessage(for: .authorized) == nil)
        #expect(NotificationPanePresentation.permissionMessage(for: .ephemeral) == nil)
    }

    @Test("a blocked app names the place where it can be allowed")
    func denied() {
        let message = NotificationPanePresentation.permissionMessage(for: .denied)
        #if os(macOS)
        #expect(message == "Notifications from Brev are turned off in System Settings.")
        #else
        #expect(message == "Notifications from Brev are turned off in Settings.")
        #endif
    }

    @Test("the page says why no alert comes while Brev is closed, and nothing when iOS allows it")
    func background() {
        #expect(NotificationPanePresentation.backgroundMessage(for: .available) == nil)
        #expect(NotificationPanePresentation.backgroundMessage(for: .lowPowerMode)?.contains("Low Power Mode") == true)
        #expect(NotificationPanePresentation.backgroundMessage(for: .off)?.contains("is off") == true)
        #expect(NotificationPanePresentation.backgroundMessage(for: .restricted)?.contains("doesn't allow") == true)
    }
}
