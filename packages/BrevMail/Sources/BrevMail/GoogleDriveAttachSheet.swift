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

/// What the compose flow does with a picked Drive file (#14).
public enum GoogleDriveAttachResult: Sendable, Equatable {
    /// Download or export the file and add it as a real attachment.
    case attachFile(GoogleDrivePick, export: GoogleDriveExportFormat?)
    /// Insert the file's Drive link into the message body.
    case attachLink(GoogleDrivePick)
}

/// The compose-side Google Drive sheet (#14): opt-in on first use,
/// the Google-hosted picker, then an explicit attach-as-file or
/// attach-as-link choice (with an export-format choice for Google
/// Workspace documents).
struct GoogleDriveAttachSheet: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    private let account: BrevAccount
    private let feature: GoogleDriveFeature
    /// Receives the user's choice; the caller performs the download,
    /// export, or link insert.
    private let onAttach: (GoogleDriveAttachResult) -> Void
    @State private var model: GoogleDriveAttachModel

    init(
        account: BrevAccount,
        feature: GoogleDriveFeature,
        onAttach: @escaping (GoogleDriveAttachResult) -> Void
    ) {
        self.account = account
        self.feature = feature
        self.onAttach = onAttach
        _model = State(initialValue: GoogleDriveAttachModel(accountID: account.id, feature: feature))
    }

    var body: some View {
        GoogleDriveSheetChrome(title: String(localized: "Google Drive", bundle: .module)) {
            VStack(spacing: 0) {
                content
                if let errorMessage = model.errorMessage {
                    Text(errorMessage)
                        .brevFont(.caption)
                        .foregroundStyle(theme.danger.color)
                        .padding(BrevSpacing.sm)
                }
            }
        }
        .task { await model.start() }
    }

    @ViewBuilder
    private var content: some View {
        switch model.step {
        case .optIn:
            GoogleDriveOptInPrompt(
                account: account,
                feature: feature,
                operationOwned: true
            ) {
                Task { await model.enable() }
            }
        case .picking:
            if let accessToken = model.accessToken {
                GoogleDrivePickerView(
                    configuration: .init(
                        accessToken: accessToken,
                        developerKey: feature.pickerDeveloperKey,
                        appID: feature.pickerAppID,
                        mode: .files
                    ),
                    onPicked: { model.picked($0) },
                    onCancel: { dismiss() },
                    onError: { model.pickerFailed($0) }
                )
            }
        case .chosen(let pick):
            chosenStep(pick)
        }
    }

    /// The explicit per-file choice the issue requires: download as a
    /// real attachment (with an export format for workspace files) or
    /// insert the Drive link.
    private func chosenStep(_ pick: GoogleDrivePick) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.md) {
            Label(pick.name, systemImage: "doc")
                .brevFont(.body)
                .foregroundStyle(theme.textPrimary.color)
                .lineLimit(2)
            if pick.isFolder {
                Text(
                    "Folders cannot be attached. Pick a file instead.",
                    bundle: .module
                )
                .brevFont(.caption)
                .foregroundStyle(theme.warning.color)
            }
            ForEach(Array(GoogleDriveAttachModel.choices(for: pick).enumerated()), id: \.offset) { _, choice in
                Button {
                    onAttach(choice)
                    dismiss()
                } label: {
                    choiceLabel(choice)
                }
            }
            Spacer()
            Button {
                model.pickAgain()
            } label: {
                Text("Pick a different file", bundle: .module)
            }
        }
        .padding(BrevSpacing.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func choiceLabel(_ choice: GoogleDriveAttachResult) -> some View {
        switch choice {
        case .attachFile(_, let export?):
            Label(export.label, systemImage: "arrow.down.doc")
        case .attachFile(_, nil):
            Label(String(localized: "Download and attach", bundle: .module), systemImage: "arrow.down.doc")
        case .attachLink:
            Label(String(localized: "Insert Link", bundle: .module), systemImage: "link")
        }
    }
}
