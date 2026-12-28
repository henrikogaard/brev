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

    private let feature: GoogleDriveFeature
    /// Carries out the user's choice: the download, the export or the link.
    /// The sheet stays until it is done, so the message can't be sent without it.
    private let onAttach: (GoogleDriveAttachResult) async -> Void
    /// The choice that is being carried out.
    @State private var attaching: Task<Void, Never>?
    @State private var model: GoogleDriveAttachModel

    init(
        account: BrevAccount,
        feature: GoogleDriveFeature,
        onAttach: @escaping (GoogleDriveAttachResult) async -> Void
    ) {
        self.feature = feature
        self.onAttach = onAttach
        _model = State(initialValue: GoogleDriveAttachModel(accountID: account.id, feature: feature))
    }

    var body: some View {
        GoogleDriveSheetChrome(title: String(localized: "Attach from Google Drive", bundle: .module)) {
            GoogleDriveStep(problem: model.errorMessage) { content }
        }
        .task { await model.start() }
        .onDisappear { attaching?.cancel() }
    }

    @ViewBuilder
    private var content: some View {
        switch model.step {
        case .starting:
            BrevLoadingState(String(localized: "Opening Google Drive…", bundle: .module))
        case .optIn:
            GoogleDriveOptInPrompt(isEnabling: feature.isEnabling) {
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
            if attaching == nil {
                GoogleDriveChosenFile(pick: pick, onChoose: attach) { model.pickAgain() }
            } else {
                BrevLoadingState(String(localized: "Getting “\(pick.name)”…", bundle: .module))
            }
        }
    }

    private func attach(_ choice: GoogleDriveAttachResult) {
        attaching = Task {
            await onAttach(choice)
            guard !Task.isCancelled else { return }
            dismiss()
        }
    }
}

private extension GoogleDrivePick {
    /// Folders and Google's own documents have no filename extension to go by.
    var symbolName: String? {
        switch mimeType {
        case "application/vnd.google-apps.document": "doc.text"
        case "application/vnd.google-apps.spreadsheet": "tablecells"
        case "application/vnd.google-apps.presentation": "rectangle.on.rectangle"
        default: isFolder ? "folder" : nil
        }
    }
}

/// The explicit choice for one file: a copy of it, in a format when Google has
/// to convert it, or a link to it in Drive.
struct GoogleDriveChosenFile: View {
    @Environment(\.brevTheme) private var theme
    let pick: GoogleDrivePick
    let onChoose: (GoogleDriveAttachResult) -> Void
    let onPickAgain: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: BrevSpacing.lg) {
                HStack(spacing: BrevSpacing.md) {
                    AttachmentTypeTile(filename: pick.name, symbolName: pick.symbolName)
                    Text(verbatim: pick.name)
                        .brevFont(.headline)
                        .foregroundStyle(theme.textPrimary.color)
                        .lineLimit(2)
                        .truncationMode(.middle)
                    Spacer(minLength: BrevSpacing.sm)
                    BrevButton(
                        verbatim: String(localized: "Choose Another", bundle: .module).askingFirst,
                        style: .secondary,
                        size: .compact,
                        action: onPickAgain
                    )
                    .fixedSize()
                }
                if pick.isFolder {
                    BrevInlineStatus(
                        message: String(localized: "A folder can't be attached, but you can add a link to it.", bundle: .module),
                        lineLimit: nil
                    )
                    .brevInlineStatusPlacement(.form)
                }
                GoogleDriveChoiceList(choices: GoogleDriveAttachModel.choices(for: pick).map(row))
            }
            .padding(BrevSpacing.lg)
        }
    }

    private func row(_ choice: GoogleDriveAttachResult) -> GoogleDriveChoiceList.Choice {
        switch choice {
        case .attachFile(_, let export?):
            .init(
                title: String(localized: "Attach as \(export.label)", bundle: .module),
                systemImage: "paperclip"
            ) { onChoose(choice) }
        case .attachFile(_, nil):
            .init(
                title: String(localized: "Attach a Copy", bundle: .module),
                detail: String(localized: "The file is sent with the message.", bundle: .module),
                systemImage: "paperclip"
            ) { onChoose(choice) }
        case .attachLink:
            .init(
                title: String(localized: "Insert Link", bundle: .module),
                detail: String(localized: "Only people with access in Google Drive can open it.", bundle: .module),
                systemImage: "link"
            ) { onChoose(choice) }
        }
    }
}
