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
import BrevCalendar
import BrevDesign
import BrevThemes
import Foundation
import SwiftUI

/// Renders the model-owned, user-initiated event attachment save flow.
struct GoogleDriveEventSaveSheet: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    @State private var model: GoogleDriveEventSaveModel

    init(
        attachment: PIMEventAttachment,
        accountID: BrevAccount.ID,
        feature: GoogleDriveFeature,
        files: (any DriveFileServing)? = nil,
        payload: GoogleDriveStagedPayload? = nil,
        sourceIsValid: @escaping () -> Bool
    ) {
        _model = State(
            initialValue: GoogleDriveEventSaveModel(
                attachment: attachment,
                accountID: accountID,
                feature: feature,
                files: files,
                payload: payload,
                isValid: sourceIsValid
            )
        )
    }

    var body: some View {
        GoogleDriveSheetChrome(title: String(localized: "Save to Google Drive", bundle: .module)) {
            // The last steps show their own problems.
            GoogleDriveStep(problem: model.phase == .saving ? nil : model.errorMessage) { content }
        }
        .onDisappear { model.cancel() }
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .intent:
            BrevEmptyState(
                title: String(localized: "Save this file to your Drive", bundle: .module),
                message: String(
                    localized: "Google asks you to choose the same file once more, then the folder to save it in.",
                    bundle: .module
                ),
                systemImage: "externaldrive",
                actionTitle: String(localized: "Continue", bundle: .module),
                onAction: { model.start() }
            )
        case .optIn:
            GoogleDriveOptInPrompt(isEnabling: model.feature.isEnabling) { model.enable() }
        case .working:
            BrevLoadingState(String(localized: "Opening Google Drive…", bundle: .module))
        case .picking(let accessToken):
            let pickerToken = model.pickerOperationToken
            GoogleDrivePickerView(
                configuration: .init(
                    accessToken: accessToken,
                    developerKey: model.feature.pickerDeveloperKey,
                    appID: model.feature.pickerAppID,
                    mode: .files
                ),
                onPicked: { picks in
                    model.picked(picks, pickerToken: pickerToken)
                },
                onCancel: cancelAndDismiss,
                onError: { _ in
                    model.reportPickerFailure(pickerToken: pickerToken)
                }
            )
            .id(pickerToken)
        case .exportChoice(let formats):
            ScrollView {
                VStack(alignment: .leading, spacing: BrevSpacing.sm) {
                    Text("Save the file as", bundle: .module)
                        .brevFont(.headline)
                        .foregroundStyle(theme.textPrimary.color)
                        .accessibilityAddTraits(.isHeader)
                    GoogleDriveChoiceList(choices: formats.map { format in
                        .init(title: format.label, systemImage: "doc") { model.chooseExport(format) }
                    })
                }
                .padding(BrevSpacing.lg)
            }
        case .saving:
            GoogleDriveSaveSteps(
                accountID: model.accountID,
                feature: model.feature,
                payload: model.payload,
                onSaved: { _ in
                    model.cancel()
                    dismiss()
                },
                onCancel: {
                    model.cancel()
                    dismiss()
                },
                isValid: model.isValid
            )
        case .finished:
            BrevLoadingState(String(localized: "Opening Google Drive…", bundle: .module))
        }
    }

    private func cancelAndDismiss() {
        model.cancel()
        dismiss()
    }
}
