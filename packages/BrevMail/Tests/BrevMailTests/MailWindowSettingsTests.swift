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
import BrevSettings
import BrevThemes
import SwiftUI
import Testing

@Suite("Settings in the mail window", .serialized)
@MainActor
struct MailWindowSettingsTests {
    @Test("Settings leads back to the section it was opened from")
    func leadsBack() {
        let route = BrevWorkspaceRoute()
        route.open(.calendar)
        #expect(route.openSettings(nil))
        #expect(route.section == .settings)
        #expect(route.sectionBehindSettings == .calendar)
        // A link to another page while Settings is open must not lead back to Settings itself.
        #expect(route.openSettings(.aiWriter))
        #expect(route.settingsRequest == .aiWriter)
        #expect(route.sectionBehindSettings == .calendar)
        #expect(!BrevSection.switcher.contains(.settings))
    }

    @Test("Settings never takes the place of an open editor or a docked reply")
    func leavesUnsavedText() {
        let route = BrevWorkspaceRoute()
        route.open(.contacts)
        route.isEditing = true
        #expect(!route.openSettings(.accounts))
        route.isEditing = false
        #expect(route.section == .contacts)
        #expect(route.settingsRequest == nil)

        route.open(.mail)
        route.hasDockedReply = true
        #expect(!route.openSettings(nil))
        route.hasDockedReply = false
        #expect(route.openSettings(nil))
    }

    @Test("A mail window shows Settings, goes back to the mail and remembers the page")
    func opensInTheMailWindow() async throws {
        let mail = try MailWindow()
        defer { mail.close() }
        _ = try await MailHostedControl.element(in: mail.window, containing: "New Message")

        #expect(mail.windows.open(.aiWriter))
        let back = try await MailHostedControl.element(in: mail.window, containing: "Back to Mail")
        _ = try await MailHostedControl.element(in: mail.window, containing: "Search Settings")
        #expect(MailHostedControl.find(in: mail.window.contentView, containing: "New Message") == nil)
        // The switcher stays, so Calendar is one click away from Settings too.
        for section in BrevSection.switcher {
            #expect(MailHostedControl.find(in: mail.window.contentView, containing: section.title, role: .button) != nil)
        }
        #expect(mail.workspace.route.settingsRequest == nil)

        #expect(back.press())
        _ = try await MailHostedControl.element(in: mail.window, containing: "New Message")
        #expect(mail.workspace.route.section == .mail)

        #expect(mail.windows.open())
        _ = try await MailHostedControl.element(in: mail.window, containing: "Write and improve drafts")
    }

    @Test("A docked reply keeps the mail on screen until it is closed")
    func dockedReplyKeepsTheMail() async throws {
        let mail = try MailWindow()
        defer { mail.close() }
        _ = try await MailHostedControl.element(in: mail.window, containing: "New Message")
        let header = try #require(MockBackend.previewMessages.values.first?.first)
        mail.navigation.presentInlineReply(to: header, sourceID: nil, prefillBodyText: nil)
        try await mail.wait { mail.workspace.route.hasDockedReply }
        #expect(!mail.windows.open(.accounts))
        #expect(mail.workspace.route.section == .mail)

        mail.navigation.dismissInlineReply()
        try await mail.wait { !mail.workspace.route.hasDockedReply }
        #expect(mail.windows.open(.accounts))
    }

    @Test("A mail window that opens again stores no setting that is still the same")
    func storesOnlyChanges() async throws {
        let suiteName = "MailWindowSettings-" + UUID().uuidString
        let defaults = try #require(RecordingDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        for _ in 1 ... 2 {
            let mail = try MailWindow(defaults: defaults)
            defer { mail.window.close() }
            try await mail.wait { mail.navigation.selectedMessageID != nil }
        }
        // Every stored setting updates the whole window, changed or not.
        #expect(defaults.keysStoredAgain == [])
    }

    @Test("Without a mail window Settings needs a window of its own")
    func noMailWindow() throws {
        #expect(!MailWindowSettings().open())
        let mail = try MailWindow()
        mail.close()
        #expect(!mail.windows.open())
    }
}

/// Remembers which settings are stored with the value they already have.
private final class RecordingDefaults: UserDefaults, @unchecked Sendable {
    private(set) var keysStoredAgain: [String] = []

    override func set(_ value: Any?, forKey key: String) {
        if let value = value as? NSObject, value == object(forKey: key) as? NSObject { keysStoredAgain.append(key) }
        super.set(value, forKey: key)
    }

    override func set(_ value: Bool, forKey key: String) {
        set(value as Any?, forKey: key)
    }

    override func set(_ value: Double, forKey key: String) {
        set(value as Any?, forKey: key)
    }
}

/// A mail window off screen, put together like the app's.
@MainActor
private final class MailWindow {
    let window: NSWindow
    let windows = MailWindowSettings()
    let navigation = MailNavigationState()
    let workspace: BrevWorkspace
    private let defaults: UserDefaults
    private let suiteName = "MailWindowSettings-" + UUID().uuidString

    init(defaults: UserDefaults? = nil) throws {
        let defaults = try defaults ?? #require(UserDefaults(suiteName: suiteName))
        self.defaults = defaults
        let store = SettingsPersistenceStore(defaults: defaults)
        let route = BrevWorkspaceRoute()
        workspace = BrevWorkspace(
            route: route, selection: Binding(get: { route.section }, set: { route.open($0) }),
            organizer: { _ in AnyView(Color.clear) }
        )
        let root = BrevMailRootView(testingBackend: MockBackend(), navigation: navigation, settingsStore: store)
            .settingsInMailWindow(windows) { host, sectionRequest in
                SettingsView(
                    accountStore: InMemoryAccountStore(accounts: [.preview], current: .preview),
                    activeTheme: .constant(.brevMonoLight),
                    sectionRequest: sectionRequest,
                    initialAccounts: [.preview],
                    settingsStore: store
                )
                .hosted(in: host)
            }
            .environment(\.brevWorkspace, workspace)
            .brevTheme(.brevMonoLight)
            .brevPreferenceStore(defaults)
        window = NSWindow(contentViewController: NSHostingController(rootView: root))
        window.styleMask = [.titled, .closable, .resizable, .fullSizeContentView]
        window.setContentSize(NSSize(width: 1200, height: 760))
        window.setFrameOrigin(CGPoint(x: -4000, y: 0))
        window.isReleasedWhenClosed = false
        window.orderBack(nil)
    }

    func close() {
        window.close()
        defaults.removePersistentDomain(forName: suiteName)
    }

    func wait(until condition: () -> Bool) async throws {
        for _ in 0 ..< 400 where !condition() {
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(condition())
    }
}
#endif
