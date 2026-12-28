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
import BrevAI
import Foundation
import Observation

/// Snapshot of bridge state and detected local CLI harnesses rendered in Settings.
public struct LocalCLIAgentsSettingsSnapshot: Equatable, Sendable {
    public let isBridgeConnected: Bool
    public let bridgePID: Int32?
    public let installCommand: String
    public let uninstallCommand: String
    public let detectedAgents: [ACPBridgeDetectedAgent]
    public let settings: LocalACPAgentSettings

    /// Creates a snapshot for `LocalCLIAgentsModel`.
    public init(
        isBridgeConnected: Bool,
        bridgePID: Int32? = nil,
        installCommand: String = ACPBridgeSocketConfiguration.installCommand(),
        uninstallCommand: String = ACPBridgeSocketConfiguration.uninstallCommand(),
        detectedAgents: [ACPBridgeDetectedAgent] = [],
        settings: LocalACPAgentSettings = .defaults
    ) {
        self.isBridgeConnected = isBridgeConnected
        self.bridgePID = bridgePID
        self.installCommand = installCommand
        self.uninstallCommand = uninstallCommand
        self.detectedAgents = detectedAgents
        self.settings = settings
    }
}

/// Decoupled controller bridging macOS `ACPBridgeHost` into `BrevSettings`.
public struct LocalCLIAgentsSettingsController: Sendable {
    public let load: @Sendable () async -> LocalCLIAgentsSettingsSnapshot
    public let setBridgeListenerEnabled: @Sendable (Bool) async throws -> LocalCLIAgentsSettingsSnapshot
    public let refreshAgents: @Sendable () async throws -> LocalCLIAgentsSettingsSnapshot
    /// Lets an agent write for every account except the ones given.
    public let activateHarness: @Sendable (_ harnessID: String, _ exceptAccountIDs: Set<String>) async throws
        -> LocalCLIAgentsSettingsSnapshot
    /// Returns every account to its provider.
    public let deactivateHarness: @Sendable () async -> LocalCLIAgentsSettingsSnapshot
    /// Moves one account to the agent in use, or back to its provider.
    public let setAccountUsesHarness: @Sendable (_ accountID: String, _ usesHarness: Bool) async
        -> LocalCLIAgentsSettingsSnapshot
    public let authenticateHarness: @Sendable (_ harnessID: String) async throws -> String
    public let updateSettings: @Sendable (LocalACPAgentSettings) async throws -> LocalCLIAgentsSettingsSnapshot

    /// Creates a local CLI agents controller for Settings.
    public init(
        load: @escaping @Sendable () async -> LocalCLIAgentsSettingsSnapshot,
        setBridgeListenerEnabled: @escaping @Sendable (Bool) async throws -> LocalCLIAgentsSettingsSnapshot,
        refreshAgents: @escaping @Sendable () async throws -> LocalCLIAgentsSettingsSnapshot,
        activateHarness: @escaping @Sendable (String, Set<String>) async throws -> LocalCLIAgentsSettingsSnapshot,
        deactivateHarness: @escaping @Sendable () async -> LocalCLIAgentsSettingsSnapshot,
        setAccountUsesHarness: @escaping @Sendable (String, Bool) async -> LocalCLIAgentsSettingsSnapshot,
        authenticateHarness: @escaping @Sendable (String) async throws -> String,
        updateSettings: @escaping @Sendable (LocalACPAgentSettings) async throws -> LocalCLIAgentsSettingsSnapshot
    ) {
        self.load = load
        self.setBridgeListenerEnabled = setBridgeListenerEnabled
        self.refreshAgents = refreshAgents
        self.activateHarness = activateHarness
        self.deactivateHarness = deactivateHarness
        self.setAccountUsesHarness = setAccountUsesHarness
        self.authenticateHarness = authenticateHarness
        self.updateSettings = updateSettings
    }
}

/// The command-line agents in AI Writer: which ones are found, and the one that
/// writes instead of a provider.
@MainActor
@Observable
final class LocalCLIAgentsModel {
    private(set) var snapshot = LocalCLIAgentsSettingsSnapshot(isBridgeConnected: false)
    private(set) var isWorking = false
    /// How the last step went.
    private(set) var status: AIProviderPanelModel.FormStatus?
    private let controller: LocalCLIAgentsSettingsController

    init(controller: LocalCLIAgentsSettingsController) {
        self.controller = controller
    }

    var isEnabled: Bool { snapshot.settings.isBridgeListenerEnabled }

    /// Agents can be used only while their helper runs.
    private var isReady: Bool { isEnabled && snapshot.isBridgeConnected }

    /// The agents that can write now, with the user's own command last.
    var available: [(id: String, name: String)] {
        guard isReady else { return [] }
        let found = snapshot.detectedAgents.filter(\.isInstalled).map { (id: $0.id, name: $0.displayName) }
        let command = snapshot.settings.customCommand.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty else { return found }
        return found + [(id: ACPHarnessCatalog.customID, name: URL(fileURLWithPath: command).lastPathComponent)]
    }

    var missingNames: [String] {
        isReady ? snapshot.detectedAgents.filter { !$0.isInstalled }.map(\.displayName) : []
    }

    /// The agent that does the writing. `nil` when a provider does.
    var activeID: String? {
        guard isReady, let id = snapshot.settings.activeHarnessID, available.contains(where: { $0.id == id })
        else { return nil }
        return id
    }

    /// Whether the agent in use writes for this account.
    func writes(forAccountID accountID: String) -> Bool {
        activeID != nil && snapshot.settings.includes(accountID: accountID)
    }

    func load() async { snapshot = await controller.load() }

    func setEnabled(_ isEnabled: Bool) async {
        await run { try await $0.setBridgeListenerEnabled(isEnabled) }
    }

    func refresh() async {
        await run { try await $0.refreshAgents() }
        guard status == nil, !snapshot.isBridgeConnected else { return }
        status = .init(
            message: String(localized: "Not connected yet. Run the command in Terminal first.", bundle: .module),
            tone: .info
        )
    }

    /// Lets an agent do the writing. Accounts with a choice of their own keep it.
    func use(_ id: String, exceptAccountIDs: Set<String> = []) async {
        await run { try await $0.activateHarness(id, exceptAccountIDs) }
    }

    /// Lets the marked provider do the writing again.
    func stopUsing() async {
        guard snapshot.settings.activeHarnessID != nil else { return }
        await run { await $0.deactivateHarness() }
    }

    func setWrites(_ writes: Bool, forAccountID accountID: String) async {
        guard activeID != nil else { return }
        await run { await $0.setAccountUsesHarness(accountID, writes) }
    }

    func signIn(to id: String) async {
        isWorking = true
        defer { isWorking = false }
        do {
            status = try await .init(message: controller.authenticateHarness(id), tone: .success)
        } catch {
            report(error)
        }
    }

    /// Stores a command of the user's own, which then shows in the list. One
    /// that is writing now stops, since it was started with the old command.
    func saveCustomCommand(_ command: String, arguments: String) async {
        if activeID == ACPHarnessCatalog.customID { await stopUsing() }
        var settings = snapshot.settings
        settings.customCommand = command
        settings.customArguments = arguments
        await run { [settings] in try await $0.updateSettings(settings) }
    }

    func setPrefersVibeSubscription(_ prefersSubscription: Bool) async {
        var settings = snapshot.settings
        settings.mistralVibePreferSubscriptionAuth = prefersSubscription
        await run { [settings] in try await $0.updateSettings(settings) }
    }

    func dismissStatus() { status = nil }

    private func run(
        _ step: (LocalCLIAgentsSettingsController) async throws -> LocalCLIAgentsSettingsSnapshot
    ) async {
        isWorking = true
        defer { isWorking = false }
        do {
            snapshot = try await step(controller)
            status = nil
        } catch {
            report(error)
        }
    }

    private func report(_ error: any Error) {
        status = .init(
            message: (error as? LocalizedError)?.errorDescription ?? String(describing: error), tone: .danger
        )
    }
}
#endif
