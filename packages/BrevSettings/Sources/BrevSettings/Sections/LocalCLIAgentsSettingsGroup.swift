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
import BrevAI
import BrevDesign
import BrevThemes
import Foundation
import SwiftUI

/// Snapshot of bridge state and detected local CLI harnesses rendered in Settings.
public struct LocalCLIAgentsSettingsSnapshot: Equatable, Sendable {
    public let isBridgeConnected: Bool
    public let bridgePID: Int32?
    public let installCommand: String
    public let uninstallCommand: String
    public let detectedAgents: [ACPBridgeDetectedAgent]
    public let localServers: [ACPLocalServerDetection]
    public let settings: LocalACPAgentSettings

    /// Creates a snapshot for `LocalCLIAgentsSettingsGroup`.
    public init(
        isBridgeConnected: Bool,
        bridgePID: Int32? = nil,
        installCommand: String = ACPBridgeSocketConfiguration.installCommand(),
        uninstallCommand: String = ACPBridgeSocketConfiguration.uninstallCommand(),
        detectedAgents: [ACPBridgeDetectedAgent] = [],
        localServers: [ACPLocalServerDetection] = [],
        settings: LocalACPAgentSettings = .defaults
    ) {
        self.isBridgeConnected = isBridgeConnected
        self.bridgePID = bridgePID
        self.installCommand = installCommand
        self.uninstallCommand = uninstallCommand
        self.detectedAgents = detectedAgents
        self.localServers = localServers
        self.settings = settings
    }
}

/// Decoupled controller bridging macOS `ACPBridgeHost` into `BrevSettings`.
public struct LocalCLIAgentsSettingsController: Sendable {
    public let load: @Sendable () async -> LocalCLIAgentsSettingsSnapshot
    public let setBridgeListenerEnabled: @Sendable (Bool) async throws -> LocalCLIAgentsSettingsSnapshot
    public let refreshAgents: @Sendable () async throws -> LocalCLIAgentsSettingsSnapshot
    public let probeLocalServers: @Sendable () async -> LocalCLIAgentsSettingsSnapshot
    public let activateHarness: @Sendable (_ harnessID: String) async throws -> LocalCLIAgentsSettingsSnapshot
    public let authenticateHarness: @Sendable (_ harnessID: String) async throws -> String
    public let updateSettings: @Sendable (LocalACPAgentSettings) async throws -> LocalCLIAgentsSettingsSnapshot
    public let attachLocalServer: @Sendable (_ detection: ACPLocalServerDetection) async throws -> String

    /// Creates a local CLI agents controller for Settings.
    public init(
        load: @escaping @Sendable () async -> LocalCLIAgentsSettingsSnapshot,
        setBridgeListenerEnabled: @escaping @Sendable (Bool) async throws -> LocalCLIAgentsSettingsSnapshot,
        refreshAgents: @escaping @Sendable () async throws -> LocalCLIAgentsSettingsSnapshot,
        probeLocalServers: @escaping @Sendable () async -> LocalCLIAgentsSettingsSnapshot,
        activateHarness: @escaping @Sendable (String) async throws -> LocalCLIAgentsSettingsSnapshot,
        authenticateHarness: @escaping @Sendable (String) async throws -> String,
        updateSettings: @escaping @Sendable (LocalACPAgentSettings) async throws -> LocalCLIAgentsSettingsSnapshot,
        attachLocalServer: @escaping @Sendable (ACPLocalServerDetection) async throws -> String
    ) {
        self.load = load
        self.setBridgeListenerEnabled = setBridgeListenerEnabled
        self.refreshAgents = refreshAgents
        self.probeLocalServers = probeLocalServers
        self.activateHarness = activateHarness
        self.authenticateHarness = authenticateHarness
        self.updateSettings = updateSettings
        self.attachLocalServer = attachLocalServer
    }
}

/// macOS-only **Settings → Writing → AI Writer → Local CLI Agents (ACP)** panel (Slice 6).
struct LocalCLIAgentsSettingsGroup: View {
    @Environment(\.brevTheme) private var theme

    let controller: LocalCLIAgentsSettingsController

    @State private var snapshot = LocalCLIAgentsSettingsSnapshot(isBridgeConnected: false)
    @State private var customCommand = ""
    @State private var customArguments = ""
    @State private var isCustomExpanded = false
    @State private var copiedInstallCommand = false
    @State private var isWorking = false
    @State private var statusMessage: String?
    @State private var statusTone: SettingsCalloutTone = .info

    var body: some View {
        SettingsGroup(
            title: String(localized: "Local CLI agents (ACP)", bundle: .module),
            subtitle: String(
                localized: "Connect installed CLI agents like OpenCode, Mistral Vibe, Antigravity, Claude Code, or Codex to Mailbox Chat while keeping Brev App-Sandboxed (zero network ports).",
                bundle: .module
            ),
            symbolName: "terminal"
        ) {
            SettingsRowStack(spacing: BrevSpacing.md) {
                SettingsToggleRow(
                    symbolName: "cable.connector",
                    title: String(localized: "Enable local ACP bridge listener", bundle: .module),
                    subtitle: String(
                        localized: "Binds a private 0600 Unix socket on this Mac so the optional brev-agent-bridge helper can connect.",
                        bundle: .module
                    ),
                    isOn: listenerEnabledBinding
                )

                bridgeStatusCard

                if snapshot.isBridgeConnected {
                    detectedHarnessesSection
                    customCommandSection
                }

                localServersSection

                if let statusMessage {
                    SettingsInfoCallout(
                        symbolName: statusTone == .warning ? "exclamationmark.triangle" : "checkmark.circle",
                        message: statusMessage,
                        tone: statusTone
                    )
                }
            }
            .task {
                let loaded = await controller.load()
                apply(loaded)
            }
        }
    }

    private var listenerEnabledBinding: Binding<Bool> {
        Binding(
            get: { snapshot.settings.isBridgeListenerEnabled },
            set: { newValue in
                Task { await performSetListenerEnabled(newValue) }
            }
        )
    }

    private var vibeSubscriptionBinding: Binding<Bool> {
        Binding(
            get: { snapshot.settings.mistralVibePreferSubscriptionAuth },
            set: { newValue in
                var updated = snapshot.settings
                updated.mistralVibePreferSubscriptionAuth = newValue
                Task { await performUpdateSettings(updated) }
            }
        )
    }

    private var bridgeStatusCard: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            HStack(spacing: BrevSpacing.sm) {
                Image(systemName: snapshot.isBridgeConnected ? "checkmark.circle.fill" : "bolt.slash")
                    .foregroundStyle(snapshot.isBridgeConnected ? theme.accent.color : theme.textSecondary.color)
                VStack(alignment: .leading, spacing: 2) {
                    Text(
                        snapshot.isBridgeConnected
                            ? String(localized: "Bridge connected", bundle: .module)
                            : String(localized: "Bridge not connected", bundle: .module)
                    )
                    .brevFont(.subheadline)
                    .foregroundStyle(theme.textPrimary.color)
                    Text(
                        snapshot.isBridgeConnected
                            ? String(
                                localized: "Connected over private Unix socket (same-UID verified; fs & terminal disabled).",
                                bundle: .module
                            )
                            : String(
                                localized: "Run one command in Terminal to install the user LaunchAgent (uninstall anytime).",
                                bundle: .module
                            )
                    )
                    .brevFont(.caption)
                    .foregroundStyle(theme.textSecondary.color)
                }
                Spacer(minLength: BrevSpacing.sm)
                if snapshot.isBridgeConnected {
                    SettingsButton(String(localized: "Refresh CLIs", bundle: .module), style: .secondary) {
                        Task { await performRefreshAgents() }
                    }
                    .disabled(isWorking)
                }
            }

            if !snapshot.isBridgeConnected {
                Text(snapshot.installCommand)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(theme.textPrimary.color)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(BrevSpacing.sm)
                    .background(theme.bgSecondary.color)
                    .clipShape(RoundedRectangle(cornerRadius: BrevRadius.sm))

                HStack(spacing: BrevSpacing.sm) {
                    SettingsButton(
                        copiedInstallCommand
                            ? String(localized: "Copied command", bundle: .module)
                            : String(localized: "Copy install command", bundle: .module),
                        style: .secondary
                    ) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(snapshot.installCommand, forType: .string)
                        copiedInstallCommand = true
                    }

                    SettingsButton(String(localized: "Check connection", bundle: .module), style: .secondary) {
                        Task { await performRefreshAgents() }
                    }
                    .disabled(isWorking || !snapshot.settings.isBridgeListenerEnabled)
                }
            }
        }
    }

    private var detectedHarnessesSection: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xs) {
            Text("Detected CLI harnesses", bundle: .module)
                .brevFont(.subheadline)
                .foregroundStyle(theme.textPrimary.color)

            ForEach(snapshot.detectedAgents) { agent in
                let isActive = snapshot.settings.activeHarnessID == agent.id
                let descriptor = ACPHarnessCatalog.descriptor(for: agent.id)
                VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                    HStack(alignment: .center, spacing: BrevSpacing.sm) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: BrevSpacing.xs) {
                                Text(agent.displayName)
                                    .brevFont(.body)
                                    .foregroundStyle(theme.textPrimary.color)
                                Text(
                                    agent.isInstalled
                                        ? (isActive
                                            ? String(localized: "Active", bundle: .module)
                                            : String(localized: "Ready", bundle: .module))
                                        : String(localized: "Not installed", bundle: .module)
                                )
                                .brevFont(.caption)
                                .foregroundStyle(agent.isInstalled ? theme.accent.color : theme.textSecondary.color)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Capsule().fill(theme.bgTertiary.color))
                            }
                            if let summary = descriptor?.authSummary {
                                Text(summary)
                                    .brevFont(.caption)
                                    .foregroundStyle(theme.textSecondary.color)
                            }
                            if !agent.isInstalled, let hint = agent.installHint {
                                Text(hint)
                                    .font(.system(.caption2, design: .monospaced))
                                    .foregroundStyle(theme.textSecondary.color)
                            }
                        }
                        Spacer(minLength: BrevSpacing.sm)
                        if agent.isInstalled {
                            HStack(spacing: BrevSpacing.xs) {
                                SettingsButton(
                                    String(localized: "signInToCLI.action", defaultValue: "Sign in…", bundle: .module),
                                    style: .secondary
                                ) {
                                    Task { await performAuthenticate(agent.id) }
                                }
                                .disabled(isWorking)

                                SettingsButton(
                                    isActive
                                        ? String(localized: "Active in Chat", bundle: .module)
                                        : String(localized: "Use in Chat", bundle: .module),
                                    style: isActive ? .secondary : .primary
                                ) {
                                    Task { await performActivate(agent.id) }
                                }
                                .disabled(isWorking)
                            }
                        }
                    }

                    if agent.id == ACPHarnessCatalog.mistralVibeID, agent.isInstalled {
                        SettingsToggleRow(
                            symbolName: "key.slash",
                            title: String(localized: "Prefer Mistral Vibe subscription login", bundle: .module),
                            subtitle: String(
                                localized: "Unsets MISTRAL_API_KEY in Vibe's child environment so your Le Chat Pro / Team keyring login is used instead.",
                                bundle: .module
                            ),
                            isOn: vibeSubscriptionBinding
                        )
                    }
                }
                .padding(BrevSpacing.sm)
                .background(theme.bgSecondary.color)
                .clipShape(RoundedRectangle(cornerRadius: BrevRadius.sm))
            }
        }
    }

    private var customCommandSection: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xs) {
            SettingsDisclosureRow(
                symbolName: "command",
                title: String(localized: "Custom ACP command", bundle: .module),
                isExpanded: $isCustomExpanded
            )
            if isCustomExpanded {
                VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                    TextField(String(localized: "Executable name or full path", bundle: .module), text: $customCommand)
                        .textFieldStyle(.roundedBorder)
                    TextField(String(localized: "Arguments (optional, e.g. acp)", bundle: .module), text: $customArguments)
                        .textFieldStyle(.roundedBorder)
                    SettingsButton(String(localized: "Use custom command", bundle: .module), style: .secondary) {
                        var updated = snapshot.settings
                        updated.customCommand = customCommand
                        updated.customArguments = customArguments
                        Task {
                            await performUpdateSettings(updated)
                            await performActivate(ACPHarnessCatalog.customID)
                        }
                    }
                    .disabled(isWorking || customCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .settingsStackedControl()
            }
        }
    }

    private var localServersSection: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xs) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Direct local servers (no bridge needed)", bundle: .module)
                        .brevFont(.subheadline)
                        .foregroundStyle(theme.textPrimary.color)
                    Text("Attach directly to Ollama or LM Studio running on 127.0.0.1.", bundle: .module)
                        .brevFont(.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
                Spacer(minLength: BrevSpacing.sm)
                SettingsButton(String(localized: "Scan 127.0.0.1", bundle: .module), style: .secondary) {
                    Task { await performProbeLocalServers() }
                }
                .disabled(isWorking)
            }

            ForEach(snapshot.localServers) { server in
                HStack(spacing: BrevSpacing.sm) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(server.displayName)
                            .brevFont(.caption)
                            .foregroundStyle(theme.textPrimary.color)
                        Text(
                            server.isReachable
                                ? String(
                                    localized: "Running on \(server.baseURL.absoluteString) (\(server.modelCount) models)",
                                    bundle: .module
                                )
                                : String(localized: "Not running at \(server.baseURL.absoluteString)", bundle: .module)
                        )
                        .brevFont(.caption)
                        .foregroundStyle(theme.textSecondary.color)
                    }
                    Spacer(minLength: BrevSpacing.sm)
                    if server.isReachable {
                        SettingsButton(String(localized: "Attach", bundle: .module), style: .secondary) {
                            Task { await performAttachLocalServer(server) }
                        }
                        .disabled(isWorking)
                    }
                }
                .padding(BrevSpacing.xs)
                .background(theme.bgSecondary.color)
                .clipShape(RoundedRectangle(cornerRadius: BrevRadius.sm))
            }
        }
    }

    @MainActor
    private func apply(_ updated: LocalCLIAgentsSettingsSnapshot) {
        snapshot = updated
        customCommand = updated.settings.customCommand
        customArguments = updated.settings.customArguments
    }

    @MainActor
    private func performSetListenerEnabled(_ enabled: Bool) async {
        isWorking = true
        defer { isWorking = false }
        do {
            try await apply(controller.setBridgeListenerEnabled(enabled))
            statusMessage = nil
        } catch {
            statusTone = .warning
            statusMessage = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        }
    }

    @MainActor
    private func performRefreshAgents() async {
        isWorking = true
        defer { isWorking = false }
        do {
            try await apply(controller.refreshAgents())
            statusTone = .success
            statusMessage = String(localized: "Refreshed local CLI harness list.", bundle: .module)
        } catch {
            statusTone = .warning
            statusMessage = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        }
    }

    @MainActor
    private func performProbeLocalServers() async {
        isWorking = true
        defer { isWorking = false }
        await apply(controller.probeLocalServers())
    }

    @MainActor
    private func performActivate(_ harnessID: String) async {
        isWorking = true
        defer { isWorking = false }
        do {
            try await apply(controller.activateHarness(harnessID))
            statusTone = .success
            statusMessage = String(localized: "Local CLI agent is now active for Mailbox Chat.", bundle: .module)
        } catch {
            statusTone = .warning
            statusMessage = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        }
    }

    @MainActor
    private func performAuthenticate(_ harnessID: String) async {
        isWorking = true
        defer { isWorking = false }
        do {
            let msg = try await controller.authenticateHarness(harnessID)
            statusTone = .success
            statusMessage = msg
        } catch {
            statusTone = .warning
            statusMessage = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        }
    }

    @MainActor
    private func performUpdateSettings(_ updated: LocalACPAgentSettings) async {
        isWorking = true
        defer { isWorking = false }
        do {
            try await apply(controller.updateSettings(updated))
        } catch {
            statusTone = .warning
            statusMessage = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        }
    }

    @MainActor
    private func performAttachLocalServer(_ server: ACPLocalServerDetection) async {
        isWorking = true
        defer { isWorking = false }
        do {
            let msg = try await controller.attachLocalServer(server)
            statusTone = .success
            statusMessage = msg
        } catch {
            statusTone = .warning
            statusMessage = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        }
    }
}
#endif
