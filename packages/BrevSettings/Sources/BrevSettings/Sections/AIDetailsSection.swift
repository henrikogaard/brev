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
import BrevDesign
import BrevThemes
import SwiftUI

/// What few people need: an AI app Brev doesn't know, and models that are downloaded to this Mac.
struct AIDetailsSection: View {
    let model: AIAssistantsModel
    @State private var command: String
    @State private var arguments: String

    private let downloads: LocalModelDownloadManager
    private let modelStates: [String: LocalModelDownloadState]?

    /// - Parameter modelStates: Shown instead of what is on the disk, for pictures.
    init(
        model: AIAssistantsModel,
        downloads: LocalModelDownloadManager = .shared,
        modelStates: [String: LocalModelDownloadState]? = nil
    ) {
        self.model = model
        self.downloads = downloads
        self.modelStates = modelStates
        let stored = LocalAssistantSettings.load(from: model.settingsStore.defaults)
        _command = State(initialValue: stored.customCommand)
        _arguments = State(initialValue: stored.customArguments)
    }

    var body: some View {
        SectionScaffold(title: SettingsSubpage.aiDetails.title) {
            SettingsGroupStack {
                if model.localAssistant != nil { ownCommand }
                DownloadedModelsGroup(model: model, downloads: downloads, states: modelStates)
            }
        }
        .onAppear { model.load() }
    }

    // MARK: - Own command

    static let ownCommandTitle = String(localized: "Your own command", bundle: .module)

    private static let ownCommandID = AIAssistantsModel.Entry.ID.assistant(
        .client(LocalAssistantSettings.customClientID)
    )

    private var ownCommand: some View {
        SettingsGroup(
            title: Self.ownCommandTitle,
            subtitle: String(
                localized: "For an AI app that isn't in the list and speaks ACP, the Agent Client Protocol. Brev starts it with the same limits as the others.",
                bundle: .module
            )
        ) {
            field(String(localized: "Command", bundle: .module), text: $command, prompt: "my-agent")
            field(String(localized: "Arguments", bundle: .module), text: $arguments, prompt: "acp")
            HStack(spacing: BrevSpacing.sm) {
                ownCommandStatus
                Spacer(minLength: 0)
                SettingsButton(String(localized: "Use", bundle: .module)) {
                    Task { await model.useOwnCommand(command, arguments: arguments) }
                }
                .disabled(model.busyID != nil || command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }

    @ViewBuilder
    private var ownCommandStatus: some View {
        if model.busyID == Self.ownCommandID {
            SettingsProgressRow(String(localized: "Starting…", bundle: .module))
        } else if let problem = model.problem, problem.id == Self.ownCommandID {
            BrevInlineStatus(message: problem.message, tone: .warning, lineLimit: nil)
                .settingsStatusPlacement()
        } else if model.current == .client(LocalAssistantSettings.customClientID) {
            SettingsEmptyRow(String(localized: "In use", bundle: .module))
        }
    }

    private func field(_ title: String, text: Binding<String>, prompt: String) -> some View {
        HStack(spacing: BrevSpacing.md) {
            SettingsRowLabel(title: title)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityHidden(true)
            BrevTextField(title, text: text, prompt: prompt)
                .autocorrectionDisabled()
                .font(.system(size: SettingsLayout.rowTitleSize, design: .monospaced))
                .frame(width: 320)
        }
    }
}

/// Models Brev can download, check and run with llama.cpp on this Mac.
private struct DownloadedModelsGroup: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.openURL) private var openURL
    let model: AIAssistantsModel
    let downloads: LocalModelDownloadManager
    private let isLive: Bool
    @State private var states: [String: LocalModelDownloadState]
    @State private var problem: String?

    init(model: AIAssistantsModel, downloads: LocalModelDownloadManager, states: [String: LocalModelDownloadState]?) {
        self.model = model
        self.downloads = downloads
        isLive = states == nil
        _states = State(initialValue: states ?? [:])
    }

    var body: some View {
        SettingsGroup(
            title: String(localized: "Downloaded models", bundle: .module),
            subtitle: String(
                localized: "Brev downloads a model only when you ask, checks that the file is the right one and keeps it out of backups. The model runs without network access.",
                bundle: .module
            )
        ) {
            if !model.canRunDownloadedModels {
                BrevInlineStatus(
                    message: String(
                        localized: "Downloaded models run in llama.cpp, which isn't installed on this Mac.", bundle: .module
                    ),
                    tone: .warning,
                    actionTitle: String(localized: "Get llama.cpp", bundle: .module),
                    onAction: {
                        if let website = URL(string: "https://github.com/ggml-org/llama.cpp") { openURL(website) }
                    },
                    lineLimit: nil
                )
                .settingsStatusPlacement()
            }
            if let problem {
                BrevInlineStatus(message: problem, tone: .danger, lineLimit: nil)
                    .settingsStatusPlacement()
            }
            ForEach(LocalModelCatalog.curatedModels) { row(for: $0) }
        }
        .task {
            guard isLive else { return }
            for await current in await downloads.stateUpdates() {
                states = current
            }
        }
    }

    private func row(for descriptor: LocalModelDescriptor) -> some View {
        let state = states[descriptor.id] ?? .notDownloaded
        return HStack(spacing: BrevSpacing.sm) {
            VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                SettingsRowLabel(title: descriptor.displayName, subtitle: detail(of: descriptor, state: state))
                if case .downloading(let progress, _, _) = state {
                    ProgressView(value: progress).tint(theme.accent.color)
                }
                if case .failed(let message) = state {
                    Text(verbatim: message)
                        .brevFont(.callout)
                        .foregroundStyle(theme.warning.color)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            actions(for: descriptor, state: state)
        }
    }

    private func detail(of descriptor: LocalModelDescriptor, state: LocalModelDownloadState) -> String {
        if case .downloading(_, let done, let total) = state {
            return String(localized: "\(Self.size(done)) of \(Self.size(total))", bundle: .module)
        }
        if case .verifying = state { return String(localized: "Checking the file…", bundle: .module) }
        let facts = [
            Self.size(descriptor.expectedByteCount),
            String(localized: "\(descriptor.minimumMemoryGiB) GB RAM", bundle: .module),
            descriptor.licenseSPDX,
            descriptor.sourceHost,
        ].joined(separator: " · ")
        return "\(descriptor.summary)\n\(facts)"
    }

    @ViewBuilder
    private func actions(for descriptor: LocalModelDescriptor, state: LocalModelDownloadState) -> some View {
        let isInUse = model.downloadedModelID == descriptor.id
            && model.current == .provider(LocalDownloadedModelAIBackend.providerID)
        let policy = LocalModelRowActionPolicy(
            state: state, isPlatformSupported: model.canRunDownloadedModels, isActive: isInUse
        )
        switch state {
        case .notDownloaded, .failed:
            SettingsButton(
                state == .notDownloaded
                    ? String(localized: "Download", bundle: .module)
                    : String(localized: "Try Again", bundle: .module)
            ) { download(descriptor) }
                .disabled(!policy.canDownload)
        case .downloading:
            SettingsButton(String(localized: "Cancel", bundle: .module)) {
                Task { await downloads.cancelDownload(modelID: descriptor.id) }
            }
        case .verifying:
            ProgressView().controlSize(.small)
        case .installed:
            if isInUse {
                Text("In use", bundle: .module)
                    .brevFont(.body, desktopSize: SettingsLayout.rowTitleSize)
                    .foregroundStyle(theme.success.color)
            } else {
                SettingsButton(String(localized: "Use", bundle: .module)) { use(descriptor) }
                    .disabled(!policy.canUseModel)
            }
            SettingsDeleteButton(
                label: String(localized: "Delete model \(descriptor.displayName)", bundle: .module),
                confirmationTitle: String(localized: "Delete \(descriptor.displayName) from this Mac?", bundle: .module)
            ) { delete(descriptor) }
        }
    }

    private func download(_ descriptor: LocalModelDescriptor) {
        run {
            do {
                _ = try await downloads.download(modelID: descriptor.id)
            } catch LocalModelDownloadError.cancelled {
                return
            }
        }
    }

    private func use(_ descriptor: LocalModelDescriptor) {
        run { try await model.useDownloadedModel(descriptor.id) }
    }

    private func delete(_ descriptor: LocalModelDescriptor) {
        run {
            try await downloads.deleteModel(modelID: descriptor.id)
            // A provider without its model could only fail.
            if model.downloadedModelID == descriptor.id {
                try await model.removeProvider(LocalDownloadedModelAIBackend.providerID)
            }
        }
    }

    private func run(_ action: @escaping () async throws -> Void) {
        problem = nil
        Task {
            do { try await action() } catch { problem = error.localizedDescription }
        }
    }

    private static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
    }
}

/// What can be done with a downloadable model.
struct LocalModelRowActionPolicy: Equatable {
    let state: LocalModelDownloadState
    let isPlatformSupported: Bool
    let isActive: Bool

    var canDownload: Bool {
        guard isPlatformSupported else { return false }
        switch state {
        case .notDownloaded, .failed: return true
        case .downloading, .verifying, .installed: return false
        }
    }

    var canUseModel: Bool { isPlatformSupported && state.isInstalled && !isActive }

    /// Stays possible when nothing can run the model, so the space it takes can be freed.
    var canDelete: Bool { state.isInstalled }
}
#endif
