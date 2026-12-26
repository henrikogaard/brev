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
@testable import BrevMail
import BrevSettings
import SwiftUI
import Testing

/// A new closure in the environment redraws every view that reads it. On the iPhone
/// that could keep the reader in an endless update loop.
@Suite("Shared actions keep one identity")
@MainActor
struct EnvironmentIdentityTests {
    @Test("render deadline policy packs four Doubles with zero struct padding")
    func renderDeadlinePolicyHasZeroPadding() {
        #expect(MemoryLayout<HTMLBodyRenderDeadlinePolicy>.size == 4 * MemoryLayout<Double>.size)
        #expect(MemoryLayout<HTMLBodyRenderDeadlinePolicy>.stride == 4 * MemoryLayout<Double>.size)
    }

    @Test("Ask AI stays the same object and runs the latest closure")
    func askAI() throws {
        let model = PassModel()
        let host = host(AskAIWriter(model: model))
        let first = try #require(model.askAI)
        first.perform()
        #expect(model.performed == [0])

        redraw(host, model)
        #expect(model.askAI === first)
        #expect(model.readerPasses == 1)
        first.perform()
        #expect(model.performed == [0, 1])
    }

    @Test("the window's workspace stays the same object when the window redraws")
    func workspace() throws {
        let model = PassModel()
        let host = host(WorkspaceWriter(model: model, session: Self.session()))
        let first = try #require(model.workspace)

        redraw(host, model)
        #expect(model.workspace === first)
        #expect(model.readerPasses == 1)

        first.open(.calendar)
        #expect(first.route.section == .calendar)
    }

    @Test("closing a window lets go of its workspace")
    func workspaceIsReleased() throws {
        let model = PassModel()
        weak var workspace: BrevWorkspace?
        try autoreleasepool {
            let window = host(WorkspaceWriter(model: model, session: Self.session()))
            redraw(window, model)
            workspace = try #require(model.workspace)
            model.workspace = nil
        }
        let limit = Date().addingTimeInterval(3)
        while workspace != nil, Date() < limit {
            autoreleasepool { _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.02)) }
        }
        #expect(workspace == nil)
    }

    @Test("a binding with closures follows its value and ignores the rest of the environment")
    func stableBinding() {
        let model = PassModel()
        let host = host(FilterWriter(model: model))
        #expect(model.filters == ["all"])

        redraw(host, model)
        #expect(model.filters == ["all"])

        model.filter = "unread"
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        host.layoutSubtreeIfNeeded()
        #expect(model.filters == ["all", "unread"])
    }

    @Test("the root shares one permission action, so a new pass does not redraw its readers")
    func permissionGrant() throws {
        let suite = "EnvironmentIdentityTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = PassModel()
        let session = Self.session()
        let host = host(PermissionWriter(model: model, session: session, defaults: defaults))
        #expect(model.permission === session.accountPermissionGrant)

        redraw(host, model)
        #expect(model.permission === session.accountPermissionGrant)
        #expect(model.readerPasses == 1)
    }

    @Test("navigationDestination with $state and closure-free MailboxFilterMenu skips environment redraws")
    func navigationDestinationStateBindingAndFilterMenu() {
        let model = PassModel()
        let host = host(NavigationDestinationWriter(model: model))
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        host.layoutSubtreeIfNeeded()
        let initialPasses = model.readerPasses
        #expect(initialPasses >= 1)

        redraw(host, model)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        host.layoutSubtreeIfNeeded()
        #expect(model.readerPasses == initialPasses)
    }

    private func host(_ root: some View) -> NSView {
        let host = NSHostingView(rootView: root)
        host.frame = NSRect(x: 0, y: 0, width: 200, height: 100)
        host.layoutSubtreeIfNeeded()
        return host
    }

    private func redraw(_ host: NSView, _ model: PassModel) {
        model.pass += 1
        RunLoop.main.run(until: Date().addingTimeInterval(0.02))
        host.layoutSubtreeIfNeeded()
        #expect(model.writerPasses == 2)
    }

    private static func session() -> AppSession {
        AppSession(
            accountStore: InMemoryAccountStore(),
            tokenStore: NoTokenStore(),
            loginCoordinator: { AppSession.LoginResult(backend: MockBackend(), account: MockBackend().account) }
        )
    }
}

private actor NoTokenStore: TokenStore {
    func token(for accountID: String) -> Token? { nil }
    func setToken(_ token: Token, for accountID: String) {}
    func clearToken(for accountID: String) {}
}

@MainActor
@Observable
private final class PassModel {
    var pass = 0
    var filter = "all"
    @ObservationIgnored var filters: [String] = []
    @ObservationIgnored var writerPasses = 0
    @ObservationIgnored var readerPasses = 0
    @ObservationIgnored var askAI: ReaderAskAIAction?
    @ObservationIgnored var workspace: BrevWorkspace?
    @ObservationIgnored var permission: AccountPermissionGrantAction?
    @ObservationIgnored var performed: [Int] = []
}

private struct AskAIWriter: View {
    let model: PassModel

    var body: some View {
        let pass = model.pass
        let _ = model.writerPasses += 1
        AskAIPane()
            .readerAskAIAction { model.performed.append(pass) }
            .environment(model)
    }
}

/// Has no input, so only the environment can redraw what is inside.
private struct AskAIPane: View {
    var body: some View { AskAIReader() }
}

private struct AskAIReader: View {
    @Environment(\.readerAskAIAction) private var action
    @Environment(PassModel.self) private var model

    var body: some View {
        let _ = model.readerPasses += 1
        let _ = model.askAI = action
        Color.clear
    }
}

private struct PermissionWriter: View {
    let model: PassModel
    let session: AppSession
    let defaults: UserDefaults

    var body: some View {
        let _ = model.pass
        let _ = model.writerPasses += 1
        PermissionPane()
            .brevRootAppearance(session: session, defaults: defaults)
            .environment(model)
    }
}

/// Has no input, so only the environment can redraw what is inside.
private struct PermissionPane: View {
    var body: some View { PermissionReader() }
}

private struct PermissionReader: View {
    @Environment(\.accountPermissionGrant) private var grant
    @Environment(PassModel.self) private var model

    var body: some View {
        let _ = model.readerPasses += 1
        let _ = model.permission = grant
        Color.clear
    }
}

private struct FilterWriter: View {
    let model: PassModel

    var body: some View {
        let pass = model.pass
        let _ = model.writerPasses += 1
        FilterPane()
            .environment(\.locale, Locale(identifier: pass == 0 ? "en_US" : "nb_NO"))
            .environment(model)
    }
}

/// Has no input, so only the environment can redraw what is inside.
private struct FilterPane: View {
    var body: some View { FilterOwner() }
}

private struct FilterOwner: View {
    @Environment(PassModel.self) private var model

    var body: some View {
        FilterReader(filter: StableBinding(Binding(get: { model.filter }, set: { model.filter = $0 })))
    }
}

/// Reads the environment, but not the locale that changes.
private struct FilterReader: View {
    @Environment(\.brevTheme) private var theme
    @Environment(PassModel.self) private var model
    @StableBinding var filter: String

    var body: some View {
        let _ = model.filters.append(filter)
        Text(verbatim: filter).foregroundStyle(theme.textPrimary.color)
    }
}

private struct WorkspaceWriter: View {
    let model: PassModel
    let session: AppSession
    @State private var calendar: CalendarBrowsingModel
    @State private var contacts: ContactsBrowsingModel
    @State private var tasks: TasksBrowsingModel

    init(model: PassModel, session: AppSession) {
        self.model = model
        self.session = session
        _calendar = State(initialValue: CalendarBrowsingModel(
            coordinator: session.pimSourceCoordinator, eventSyncService: session.pimEventSyncService
        ))
        _contacts = State(initialValue: ContactsBrowsingModel(
            coordinator: session.pimSourceCoordinator, contactSyncService: session.pimContactSyncService
        ))
        _tasks = State(initialValue: TasksBrowsingModel(
            coordinator: session.pimSourceCoordinator, taskSyncService: session.pimTaskSyncService
        ))
    }

    var body: some View {
        let pass = model.pass
        let _ = model.writerPasses += 1
        WorkspacePane()
            .brevWorkspace(session: session, calendar: calendar, contacts: contacts, tasks: tasks) { _ in
                model.performed.append(pass)
            }
            .environment(model)
    }
}

/// Has no input, so only the environment can redraw what is inside.
private struct WorkspacePane: View {
    var body: some View { WorkspaceReader() }
}

private struct WorkspaceReader: View {
    @Environment(\.brevWorkspace) private var workspace
    @Environment(PassModel.self) private var model

    var body: some View {
        let _ = model.readerPasses += 1
        let _ = model.workspace = workspace
        Color.clear
    }
}

private struct NavigationDestinationWriter: View {
    let model: PassModel
    @State private var isPresented = true
    @State private var navigation = MailNavigationState()

    var body: some View {
        let pass = model.pass
        let _ = model.writerPasses += 1
        NavigationStack {
            Color.clear
                .navigationDestination(isPresented: $isPresented) {
                    NavigationDestinationReader(navigation: navigation)
                }
        }
        .environment(\.locale, Locale(identifier: pass == 0 ? "en_US" : "nb_NO"))
        .environment(model)
    }
}

private struct NavigationDestinationReader: View {
    @Environment(\.brevTheme) private var theme
    @Environment(PassModel.self) private var model
    let navigation: MailNavigationState

    var body: some View {
        let _ = model.readerPasses += 1
        MailboxFilterMenu(
            activeFilter: StableBinding(Binding(
                get: { navigation.mailboxFilter },
                set: { navigation.mailboxFilter = $0 }
            )),
            sortOrder: StableBinding(.constant(.newestFirst)),
            homeNavigation: navigation
        )
        .foregroundStyle(theme.textPrimary.color)
    }
}
#endif
