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
import BrevDesign
import Foundation
import Observation
import SwiftUI

/// Steps, choices and errors of the Drive attach sheets (#3), kept apart
/// from the views so they can be tested without the hosted picker.
@Observable
@MainActor
final class GoogleDriveAttachModel {
    enum Step: Equatable {
        /// Asking whether Drive is on for the account.
        case starting
        case optIn
        case picking
        case chosen(GoogleDrivePick)
    }

    private(set) var step: Step = .starting
    /// The token the Google-hosted picker page needs.
    private(set) var accessToken: String?
    /// The last failure. The sheets show it on every step.
    private(set) var errorMessage: String?

    private let accountID: BrevAccount.ID
    private let feature: GoogleDriveFeature

    init(accountID: BrevAccount.ID, feature: GoogleDriveFeature) {
        self.accountID = accountID
        self.feature = feature
    }

    /// Opens the picker when the grant covers `drive.file` and this build
    /// can show it. Stays on the opt-in step otherwise.
    func start() async {
        errorMessage = nil
        step = .starting
        // Unless the picker opens, turning Drive on is the way forward.
        defer { if step == .starting { step = .optIn } }
        guard await feature.isEnabled(accountID: accountID) else { return }
        guard await feature.canPresentPicker(accountID: accountID),
              let provider = feature.accessToken
        else {
            errorMessage = String(
                localized: "This version of Brev can't show your Google Drive files.",
                bundle: .module
            )
            return
        }
        do {
            accessToken = try await provider(accountID)
            step = .picking
        } catch {
            errorMessage = (error as? LocalizedError)?.errorDescription
                ?? String(localized: "Couldn't connect to Google Drive.", bundle: .module).explained(by: error)
        }
    }

    /// Runs the opt-in the user asked for, then opens the picker.
    func enable() async {
        errorMessage = nil
        do {
            try await feature.enable(accountID: accountID)
        } catch {
            errorMessage = feature.lastError
            step = .optIn
            return
        }
        await start()
    }

    func picked(_ picks: [GoogleDrivePick]) {
        guard let pick = picks.first else { return }
        errorMessage = nil
        step = .chosen(pick)
    }

    func pickerFailed(_ message: String) {
        errorMessage = message
    }

    func pickAgain() {
        errorMessage = nil
        step = .picking
    }

    /// What the user can do with a pick, in display order. Drive has bytes
    /// to download only for ordinary files, and exports only some Google
    /// formats, so everything else can only be linked.
    static func choices(for pick: GoogleDrivePick) -> [GoogleDriveAttachResult] {
        var choices: [GoogleDriveAttachResult] = []
        if !pick.isFolder {
            let exports = GoogleDriveExportFormats.options(for: pick.mimeType)
            if !exports.isEmpty {
                choices = exports.map { .attachFile(pick, export: $0) }
            } else if !pick.mimeType.hasPrefix("application/vnd.google-apps.") {
                choices = [.attachFile(pick, export: nil)]
            }
        }
        if pick.url != nil {
            choices.append(.attachLink(pick))
        }
        return choices
    }

    /// Carries out the user's choice in the message: the file's link in the body, or the file as an attachment.
    /// - Parameters:
    ///   - countsOtherFiles: Whether the message's other files count towards the size limit here.
    ///   - files: The Drive access, or `nil` when Drive is off.
    static func add(
        _ result: GoogleDriveAttachResult,
        toBody body: Binding<String>,
        attachments: Binding<[PendingAttachment]>,
        errorMessage: Binding<String?>,
        countsOtherFiles: Bool,
        files: (any DriveFileServing)?,
        accountID: BrevAccount.ID
    ) async {
        switch result {
        case .attachLink(let pick):
            body.wrappedValue = Self.body(body.wrappedValue, addingLinkTo: pick)
        case .attachFile(let pick, let export):
            guard let files else { return }
            do {
                let file = try await attachment(for: pick, export: export, files: files, accountID: accountID)
                // The sheet was closed while the file was on its way.
                guard !Task.isCancelled else { return }
                guard file.data.count <= ComposeAttachmentImport.maxAttachmentByteCount
                    - (countsOtherFiles ? attachments.wrappedValue.reduce(0) { $0 + $1.data.count } : 0) else {
                    errorMessage.wrappedValue = ComposeAttachmentImport.attachmentBudgetExceededMessage(
                        filename: file.filename
                    )
                    return
                }
                attachments.wrappedValue.append(file)
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                errorMessage.wrappedValue = String(localized: "Couldn't attach “\(pick.name)”.", bundle: .module)
                    .explained(by: error)
            }
        }
    }

    /// Downloads or exports a picked file for the composer.
    static func attachment(
        for pick: GoogleDrivePick,
        export: GoogleDriveExportFormat?,
        files: any DriveFileServing,
        accountID: BrevAccount.ID
    ) async throws -> PendingAttachment {
        guard let export else {
            return try await PendingAttachment(
                filename: pick.name,
                mimeType: pick.mimeType,
                data: files.download(fileID: pick.id, accountID: accountID)
            )
        }
        return try await PendingAttachment(
            filename: GoogleDriveExportFormats.exportedFilename(for: pick.name, format: export),
            mimeType: export.mimeType,
            data: files.export(fileID: pick.id, mimeType: export.mimeType, accountID: accountID)
        )
    }

    /// The message body with the picked file's link on its own line.
    static func body(_ body: String, addingLinkTo pick: GoogleDrivePick) -> String {
        guard let url = pick.url else { return body }
        let separator = body.isEmpty || body.hasSuffix("\n") ? "" : "\n"
        return body + separator + pick.name + " — " + url + "\n"
    }
}
