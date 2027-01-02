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

/// The event-side Google Drive sheet (#14): opt-in on first use,
/// then Google's own page for choosing; the picked file becomes a link
/// attachment on the event draft. Calendar attachments are links by
/// design — providers store a URL, never the bytes.
struct GoogleDriveEventAttachSheet: View {
    @Environment(\.dismiss) private var dismiss

    private let accountID: BrevAccount.ID
    private let feature: GoogleDriveFeature
    /// Receives the link attachment built from the pick.
    private let onAttach: (PIMEventAttachment) -> Void
    @State private var model: GoogleDriveAttachModel

    /// - Parameter accountID: The Gmail API account the calendar source is
    ///   linked to.
    init(
        accountID: BrevAccount.ID,
        feature: GoogleDriveFeature,
        onAttach: @escaping (PIMEventAttachment) -> Void
    ) {
        self.accountID = accountID
        self.feature = feature
        self.onAttach = onAttach
        _model = State(initialValue: GoogleDriveAttachModel(accountID: accountID, feature: feature))
    }

    var body: some View {
        GoogleDriveSheetChrome(title: String(localized: "Attach from Google Drive", bundle: .module)) {
            GoogleDriveStep(problem: model.errorMessage) { content }
        }
    }

    @ViewBuilder
    private var content: some View {
        if model.step == .optIn {
            GoogleDriveOptInPrompt { model.enable() }
        } else {
            GoogleDrivePickerView(
                feature: feature,
                accountID: accountID,
                mode: .files,
                onPicked: attach,
                onCancel: { dismiss() },
                onError: { model.pickerFailed($0) }
            )
        }
    }

    /// The picked file becomes a link attachment: the Drive web link,
    /// its name, and MIME type. Google returns no webViewLink for
    /// some picks — fall back to the Drive file URL form.
    private func attach(_ pick: GoogleDrivePick) {
        onAttach(Self.attachment(for: pick))
        dismiss()
    }

    /// Maps a picker result to the link attachment the event stores —
    /// Drive web link, name, MIME type. Picks without a webViewLink
    /// fall back to the canonical Drive file URL.
    static func attachment(for pick: GoogleDrivePick) -> PIMEventAttachment {
        PIMEventAttachment(
            url: pick.url
                ?? "https://drive.google.com/file/d/\(pick.id)/view",
            title: pick.name,
            mimeType: pick.mimeType
        )
    }
}
