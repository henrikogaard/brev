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

import BrevBackend
import Foundation
import Observation

/// The mailbox a settings page is about, and the account it belongs to.
struct SettingsMailboxScope {
    var account: BrevAccount?
    var backend: (any MailBackend)?
    var sourceID: MailSourceID?
    var folders: [Folder] = []

    /// Changes when there is something else to load.
    var id: MailStorageReloadKey {
        MailStorageReloadKey(accountID: account?.id, backend: backend, sourceID: sourceID)
    }
}

/// The folders of one mailbox. The mail window usually has them already; they
/// are only fetched when it does not.
@MainActor
@Observable
final class SettingsFolderList {
    private(set) var scope = SettingsMailboxScope()
    private(set) var isLoading = false
    /// Why the folders could not be fetched.
    private(set) var problem: String?

    var folders: [Folder] { scope.folders }

    /// Shows another mailbox.
    func open(_ next: SettingsMailboxScope) async {
        scope = next
        problem = nil
        if scope.sourceID == nil { await findMailbox() }
        if scope.folders.isEmpty { await load() }
    }

    /// Follows the folder list of the mail window.
    func update(folders: [Folder]) {
        guard !folders.isEmpty else { return }
        scope.folders = folders
    }

    func load() async {
        guard let backend = scope.backend, let sourceID = scope.sourceID else { return }
        isLoading = true
        problem = nil
        defer { isLoading = false }
        do {
            let folders = try await backend.folders(in: sourceID)
            guard scope.sourceID == sourceID else { return }
            scope.folders = folders
        } catch {
            guard scope.sourceID == sourceID, !Task.isCancelled else { return }
            problem = String(
                localized: "Couldn't load the folders: \(error.localizedDescription)", bundle: .module
            )
        }
    }

    /// The account's own mailbox, when the mail window has not said which one is open.
    private func findMailbox() async {
        guard let backend = scope.backend, let mailbox = try? await backend.currentMailbox() else { return }
        guard scope.sourceID == nil, scope.backend === backend else { return }
        scope.sourceID = backend.sourceID(for: mailbox)
    }
}
