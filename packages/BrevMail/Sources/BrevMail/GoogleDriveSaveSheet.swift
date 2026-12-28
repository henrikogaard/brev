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
import BrevThemes
import Foundation
import SwiftUI

/// Saves an attachment to a folder in Google Drive, in a sheet of its own.
struct GoogleDriveSaveSheet: View {
    private let steps: GoogleDriveSaveSteps

    init(
        accountID: BrevAccount.ID,
        feature: GoogleDriveFeature,
        payload: GoogleDriveStagedPayload,
        onSaved: @escaping (GoogleDriveClient.File) -> Void,
        onCancel: (() -> Void)? = nil,
        isValid: @escaping () -> Bool = { true }
    ) {
        steps = GoogleDriveSaveSteps(
            accountID: accountID, feature: feature, payload: payload,
            onSaved: onSaved, onCancel: onCancel, isValid: isValid
        )
    }

    var body: some View {
        GoogleDriveSheetChrome(title: String(localized: "Save to Google Drive", bundle: .module)) { steps }
    }
}

/// Choosing the folder and uploading. The sheet for an event's file goes on to
/// this without opening a second sheet.
struct GoogleDriveSaveSteps: View {
    @Environment(\.dismiss) private var dismiss

    private let feature: GoogleDriveFeature
    @State private var model: GoogleDriveSaveModel

    init(
        accountID: BrevAccount.ID,
        feature: GoogleDriveFeature,
        payload: GoogleDriveStagedPayload,
        onSaved: @escaping (GoogleDriveClient.File) -> Void,
        onCancel: (() -> Void)? = nil,
        isValid: @escaping () -> Bool = { true }
    ) {
        self.feature = feature
        _model = State(
            initialValue: GoogleDriveSaveModel(
                accountID: accountID,
                payload: payload,
                files: feature.files,
                isValid: isValid,
                feature: feature,
                onSaved: onSaved,
                onCancel: onCancel
            )
        )
    }

    var body: some View {
        GoogleDriveStep(problem: problem) { content }
            .task { model.start() }
            .onDisappear {
                model.cancel()
            }
            .onChange(of: model.phase) { _, phase in
                if phase == .finished {
                    dismiss()
                }
            }
            .modifier(GoogleDriveConflictAlert(model: model))
    }

    /// The message above a step. Where nothing else can be done, the page says it.
    private var problem: String? {
        switch model.phase {
        case .retry, .payloadUnavailable: nil
        default: model.errorMessage
        }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .optIn:
            GoogleDriveOptInPrompt(isEnabling: feature.isEnabling) { model.enable() }
        case .working:
            BrevLoadingState(String(localized: "Opening Google Drive…", bundle: .module))
        case .payloadUnavailable:
            BrevEmptyState(
                title: String(localized: "The file is no longer here", bundle: .module),
                message: model.errorMessage,
                systemImage: "doc.badge.ellipsis",
                actionTitle: String(localized: "Close", bundle: .module),
                onAction: cancelAndDismiss
            )
        case .retry:
            BrevEmptyState(
                title: String(localized: "The file wasn't saved", bundle: .module),
                message: model.errorMessage,
                systemImage: "exclamationmark.triangle",
                actionTitle: String(localized: "Try Again", bundle: .module),
                onAction: { model.start() }
            )
        case .picking(let accessToken):
            let pickerToken = model.pickerOperationToken
            GoogleDrivePickerView(
                configuration: .init(
                    accessToken: accessToken,
                    developerKey: feature.pickerDeveloperKey,
                    appID: feature.pickerAppID,
                    mode: .folder
                ),
                onPicked: { picks in
                    model.pickedFolder(
                        picks.first,
                        pickerToken: pickerToken
                    )
                },
                onCancel: cancelAndDismiss,
                onError: { _ in
                    model.reportPickerFailure(pickerToken: pickerToken)
                }
            )
            .id(pickerToken)
        case .uploading, .conflict, .finished:
            BrevLoadingState(model.payload.filename.map { String(localized: "Saving “\($0)”…", bundle: .module) }
                ?? String(localized: "Saving…", bundle: .module),
                value: model.progress)
        }
    }

    private func cancelAndDismiss() {
        model.cancel()
        dismiss()
    }
}

/// Offers a safe copy for every match and never offers to overwrite the event's source.
struct GoogleDriveConflictAlert: ViewModifier {
    let model: GoogleDriveSaveModel

    func body(content: Content) -> some View {
        let filename = model.payload.filename ?? ""
        return content.alert(
            String(localized: "“\(filename)” is already in this folder", bundle: .module),
            isPresented: Binding(
                get: { model.conflict != nil },
                set: { _ in }
            )
        ) {
            if let conflict = model.conflict,
               GoogleDriveSaveModel.canReplace(
                   conflictID: conflict.id,
                   originalFileID: model.originalFileID
               ) {
                Button(String(localized: "Replace", bundle: .module), role: .destructive) {
                    model.replaceConflict()
                }
            }
            Button(String(localized: "Keep Both", bundle: .module)) {
                model.keepBoth()
            }
            Button(String(localized: "Cancel", bundle: .module), role: .cancel) {
                model.cancelConflict()
            }
        } message: {
            Text("Keep both to save this one with a new name.", bundle: .module)
        }
    }
}
