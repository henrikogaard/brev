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
import BrevThemes
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// Copies mail from files into a folder that only exists on this Mac (ADR-0077).
@MainActor
@Observable
final class MailImportModel {
    enum State: Equatable {
        case idle
        case running(Int)
        case done(count: Int, folderName: String, unreadable: Int)
        /// The user stopped it. What was copied by then stays.
        case stopped(count: Int, folderName: String)
        case failed(String)
    }

    private(set) var state = State.idle
    private(set) var folders: [Folder] = []
    /// Where the mail goes. Without one it gets a new folder, named after the file.
    var folderID: Folder.ID?

    private let localBackend: LocalMailBackend?
    private let onFoldersChanged: () -> Void
    private var task: Task<Void, Never>?

    /// Creates a model.
    /// - Parameters:
    ///   - localBackend: The folders on this Mac.
    ///   - onFoldersChanged: Tells the mail window about new folders and mail.
    init(localBackend: LocalMailBackend?, onFoldersChanged: @escaping () -> Void = {}) {
        self.localBackend = localBackend
        self.onFoldersChanged = onFoldersChanged
    }

    /// Whether there is anywhere to put the mail.
    var isAvailable: Bool { localBackend != nil }

    var isRunning: Bool {
        if case .running = state { true } else { false }
    }

    func loadFolders() async {
        folders = await (try? localBackend?.folders()) ?? []
    }

    /// Starts an import. Only one runs at a time.
    @discardableResult
    func start(_ request: MailImportRequest) -> Task<Void, Never>? {
        guard let localBackend, !isRunning else { return nil }
        state = .running(0)
        let work = Task { await copy(request, to: localBackend) }
        task = work
        return work
    }

    func stop() { task?.cancel() }

    func dismiss() {
        if !isRunning { state = .idle }
    }

    private func copy(_ request: MailImportRequest, to backend: LocalMailBackend) async {
        await loadFolders()
        do {
            let chosen = folders.first { $0.id == folderID }
            let folder: Folder = if let chosen {
                chosen
            } else {
                try await backend.createFolder(name: request.folderName(avoiding: folders.map(\.name)), parentID: nil)
            }
            do {
                let summary = try await request.importMessages(into: folder, using: backend) { [weak self] count in
                    await self?.report(count)
                }
                guard summary.messageCount > 0 else {
                    // Nothing came in, so the folder made for it goes away again.
                    if chosen == nil { try? await backend.deleteFolder(id: folder.id) }
                    state = .failed(String(
                        localized: "No messages were found in \(request.url.lastPathComponent).",
                        bundle: .module
                    ))
                    return
                }
                state = .done(
                    count: summary.messageCount, folderName: folder.name, unreadable: summary.parseErrors.count
                )
            } catch is CancellationError {
                state = .stopped(count: copiedCount, folderName: folder.name)
            }
        } catch {
            state = .failed(error.localizedDescription)
        }
        await loadFolders()
        onFoldersChanged()
    }

    private var copiedCount: Int {
        if case .running(let count) = state { count } else { 0 }
    }

    private func report(_ count: Int) {
        if isRunning { state = .running(count) }
    }
}

/// The settings group that brings mail in from files.
struct MailImportGroup: View {
    @Bindable var model: MailImportModel

    static let title = String(localized: "Import mail", bundle: .module)

    var body: some View {
        SettingsGroup(
            title: Self.title,
            subtitle: String(
                localized: "Copies mail from an MBOX file, an EML file or a Maildir folder to a folder that is only on this Mac.",
                bundle: .module
            ),
            symbolName: "tray.and.arrow.down"
        ) {
            SettingsRowStack {
                SettingsPickerRow(
                    symbolName: "folder",
                    title: String(localized: "Save in", bundle: .module),
                    subtitle: "",
                    selection: $model.folderID
                ) {
                    Text("A new folder", bundle: .module).tag(Folder.ID?.none)
                    if !model.folders.isEmpty {
                        Divider()
                        ForEach(model.folders) { Text(verbatim: $0.name).tag(Optional($0.id)) }
                    }
                }
                .disabled(model.isRunning)
                status
                SettingsButtonRow {
                    if model.isRunning {
                        SettingsButton(String(localized: "Stop", bundle: .module)) { model.stop() }
                    } else {
                        SettingsButton(String(localized: "Choose File or Folder…", bundle: .module)) { choose() }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var status: some View {
        switch model.state {
        case .idle:
            EmptyView()
        case .running(let count):
            BrevInlineStatus(
                message: count == 0
                    ? String(localized: "Reading the mail…", bundle: .module)
                    : String(localized: "\(count) messages copied…", bundle: .module)
            )
            .settingsStatusPlacement()
        case .done(let count, let folderName, let unreadable):
            let message = String(localized: "\(count) messages are now in “\(folderName)”.", bundle: .module)
            let missing = unreadable == 0 ? "" : " " + String(localized: "\(unreadable) couldn’t be read.", bundle: .module)
            result(message + missing, tone: unreadable == 0 ? .success : .warning)
        case .stopped(let count, let folderName):
            result(
                String(localized: "Stopped. \(count) messages are in “\(folderName)”.", bundle: .module), tone: .info
            )
        case .failed(let message):
            result(message, tone: .danger)
        }
    }

    private func result(_ message: String, tone: BrevInlineStatusTone) -> some View {
        BrevInlineStatus(message: message, tone: tone, onDismiss: { model.dismiss() }, lineLimit: nil)
            .settingsStatusPlacement()
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.message = String(localized: "Choose an MBOX file, an EML file or a Maildir folder.", bundle: .module)
        panel.prompt = String(localized: "Import", bundle: .module)
        // `.folder` has to be in the list, or the panel does not let a folder be chosen.
        panel.allowedContentTypes = [.data, .folder]
        panel.canChooseDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.start(MailImportRequest(picked: url))
    }
}
#endif
