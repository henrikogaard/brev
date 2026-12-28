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

import BrevAI
import BrevDesign
import BrevThemes
import SwiftUI

/// Texts about downloaded models that more than one place shows.
enum LocalModelCopy {
    /// A downloaded model is only data. Something has to run it.
    static let helperMissing = String(
        localized: "Needs llama-cli, which isn’t installed on this Mac.", bundle: .module
    )

    /// Size, memory and where the model comes from, in one line.
    static func facts(for model: LocalModelDescriptor) -> String {
        let needs = String(
            localized: "\(model.formattedByteCount), needs \(model.minimumMemoryGiB) GB of memory", bundle: .module
        )
        let origin = String(localized: "\(model.licenseSPDX) license, from \(model.sourceHost)", bundle: .module)
        return needs + " · " + origin
    }

    static func size(_ byteCount: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, byteCount), countStyle: .file)
    }
}

/// The models a user can download to write without a connection (#304). Nothing
/// is downloaded until a button is pressed, and every file is checked before use.
struct LocalModelsPage: View {
    @Environment(\.brevTheme) private var theme

    let model: AIProviderPanelModel
    #if os(macOS)
    let onClose: () -> Void
    #endif
    @State private var states: [String: LocalModelDownloadState]
    @State private var problem: String?
    private let observesDownloads: Bool

    #if os(macOS)
    /// - Parameter initialStates: Fixed states for pictures and previews.
    init(
        model: AIProviderPanelModel,
        initialStates: [String: LocalModelDownloadState]? = nil,
        onClose: @escaping () -> Void
    ) {
        self.model = model
        self.onClose = onClose
        observesDownloads = initialStates == nil
        _states = State(initialValue: initialStates ?? [:])
    }
    #else
    init(model: AIProviderPanelModel, initialStates: [String: LocalModelDownloadState]? = nil) {
        self.model = model
        observesDownloads = initialStates == nil
        _states = State(initialValue: initialStates ?? [:])
    }
    #endif

    private var title: String { String(localized: "Downloaded models", bundle: .module) }

    /// Where Brev can't run them, only what is already there can be removed.
    private var models: [LocalModelDescriptor] {
        LocalModelCatalog.curatedModels.filter { model.isLocalModelPlatformSupported || state(of: $0).isInstalled }
    }

    private func state(of descriptor: LocalModelDescriptor) -> LocalModelDownloadState {
        states[descriptor.id] ?? .notDownloaded
    }

    #if os(macOS)
    var body: some View {
        BrevDialog(
            title,
            subtitle: String(localized: "Write without a connection. Text stays on this Mac.", bundle: .module),
            systemImage: "arrow.down.circle",
            onClose: onClose
        ) {
            VStack(alignment: .leading, spacing: BrevSpacing.md) {
                if !model.isModelHelperInstalled {
                    BrevInlineStatus(message: LocalModelCopy.helperMissing, tone: .warning, lineLimit: nil)
                }
                if let problem {
                    BrevInlineStatus(
                        message: problem, tone: .danger, onDismiss: { self.problem = nil }, lineLimit: nil
                    )
                }
                ForEach(models) { descriptor in
                    if descriptor.id != models.first?.id { BrevDivider() }
                    row(for: descriptor)
                }
            }
        }
        .brevDialogSize(width: 480)
        .task { await observeDownloads() }
    }
    #else
    var body: some View {
        Form {
            Section {
                ForEach(models) { row(for: $0) }
            } footer: {
                Text("These models don’t run on iPhone or iPad. Delete them to free up space.", bundle: .module)
                    .brevFont(.footnote)
                    .foregroundStyle(theme.textSecondary.color)
            }
            .listRowBackground(theme.bgPrimary.color)
        }
        .settingsFormChrome()
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .task { await observeDownloads() }
    }
    #endif

    private func row(for descriptor: LocalModelDescriptor) -> some View {
        let state = state(of: descriptor)
        return VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            HStack(alignment: .top, spacing: BrevSpacing.md) {
                VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                    Text(verbatim: descriptor.displayName)
                        .brevFont(.body, desktopSize: 14)
                        .fontWeight(.medium)
                        .foregroundStyle(theme.textPrimary.color)
                    Text(verbatim: descriptor.summary)
                        .settingsListDetail()
                        .foregroundStyle(theme.textSecondary.color)
                    Text(verbatim: LocalModelCopy.facts(for: descriptor))
                        .brevFont(.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                actions(for: descriptor, state: state)
            }
            progress(state)
        }
    }

    @ViewBuilder
    private func actions(for descriptor: LocalModelDescriptor, state: LocalModelDownloadState) -> some View {
        let isActive = model.activeModelID == descriptor.id
        let policy = LocalModelRowActionPolicy(
            state: state, isPlatformSupported: model.isLocalModelPlatformSupported, isActive: isActive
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
                Task { await model.downloadManager.cancelDownload(modelID: descriptor.id) }
            }
        case .verifying:
            EmptyView()
        case .installed:
            HStack(spacing: BrevSpacing.xs) {
                if isActive {
                    Text("In use", bundle: .module)
                        .settingsListDetail()
                        .foregroundStyle(theme.textSecondary.color)
                } else if policy.canUseModel {
                    SettingsButton(String(localized: "Use", bundle: .module)) {
                        Task { await model.useDownloadedModel(id: descriptor.id) }
                    }
                }
                SettingsDeleteButton(
                    label: String(
                        localized: "deleteModel.label", defaultValue: "Delete \(descriptor.displayName)", bundle: .module
                    ),
                    confirmationTitle: String(
                        localized: "Delete \(descriptor.displayName)? You can download it again later.", bundle: .module
                    )
                ) { delete(descriptor) }
                    .disabled(!policy.canDelete)
            }
        }
    }

    @ViewBuilder
    private func progress(_ state: LocalModelDownloadState) -> some View {
        switch state {
        case .notDownloaded, .installed:
            EmptyView()
        case .downloading(let progress, let bytesWritten, let totalBytes):
            VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                ProgressView(value: progress)
                    .tint(theme.accent.color)
                Text(
                    "\(LocalModelCopy.size(bytesWritten)) of \(LocalModelCopy.size(totalBytes))",
                    bundle: .module
                )
                .brevFont(.caption)
                .monospacedDigit()
                .foregroundStyle(theme.textSecondary.color)
            }
        case .verifying:
            HStack(spacing: BrevSpacing.sm) {
                ProgressView().controlSize(.small)
                Text("Checking the download…", bundle: .module)
                    .brevFont(.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
        case .failed(let message):
            Text(verbatim: message)
                .brevFont(.caption)
                .foregroundStyle(theme.danger.color)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: - Actions

    private func observeDownloads() async {
        guard observesDownloads else { return }
        for await snapshot in await model.downloadManager.stateUpdates() {
            let installed = Set(snapshot.filter(\.value.isInstalled).keys)
            states = snapshot
            if installed != model.installedModelIDs { await model.refreshInstalledModels() }
        }
    }

    private func download(_ descriptor: LocalModelDescriptor) {
        problem = nil
        run {
            _ = try await model.downloadManager.download(modelID: descriptor.id)
            await model.refreshInstalledModels()
        }
    }

    private func delete(_ descriptor: LocalModelDescriptor) {
        problem = nil
        run {
            try await model.downloadManager.deleteModel(modelID: descriptor.id)
            await model.didDeleteModel(id: descriptor.id)
        }
    }

    private func run(_ work: @escaping () async throws -> Void) {
        Task {
            do {
                try await work()
            } catch LocalModelDownloadError.cancelled {
                problem = nil
            } catch {
                problem = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
        }
    }
}

/// Platform capability and state gating for Local Models row controls (#304).
struct LocalModelRowActionPolicy: Equatable {
    let state: LocalModelDownloadState
    let isPlatformSupported: Bool
    let isActive: Bool

    var canDownload: Bool {
        guard isPlatformSupported else { return false }
        switch state {
        case .notDownloaded, .failed:
            return true
        case .downloading, .verifying, .installed:
            return false
        }
    }

    var canUseModel: Bool {
        isPlatformSupported && state.isInstalled && !isActive
    }

    /// Delete stays enabled whenever verified weights exist on disk so users can reclaim storage
    /// even on platforms without local runtime support.
    var canDelete: Bool {
        state.isInstalled
    }
}
