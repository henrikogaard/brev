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

/// Asked before the first Drive action (#14).
///
/// Nothing goes to Google Drive until the user agrees. Agreeing opens Google's
/// own page, which asks for `drive.file` and shows the files to choose from.
struct GoogleDriveOptInPrompt: View {
    let onEnable: () -> Void

    var body: some View {
        BrevEmptyState(
            title: String(localized: "Use your Google Drive files", bundle: .module),
            message: String(
                localized: "Google asks for your permission every time. You choose on Google's page, and Brev never sees the rest of your Drive.",
                bundle: .module
            ),
            systemImage: "externaldrive.badge.plus",
            actionTitle: String(localized: "Open Google Drive", bundle: .module).askingFirst,
            onAction: onEnable
        )
    }
}

/// Says how to choose a folder by touch, before Google's page covers the sheet.
struct GoogleDriveFolderHint: View {
    let onContinue: () -> Void

    var body: some View {
        BrevEmptyState(
            title: String(localized: "Choose a folder", bundle: .module),
            message: String(
                localized: "On Google's page, touch and hold a folder, then tap the blue button. If you have no folders, make one in Google Drive first.",
                bundle: .module
            ),
            systemImage: "folder",
            actionTitle: String(localized: "Open Google Drive", bundle: .module).askingFirst,
            onAction: onContinue
        )
    }
}

/// One step of a Drive sheet, with why the last one failed above it.
struct GoogleDriveStep<Content: View>: View {
    let problem: String?
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            if let problem {
                BrevInlineStatus(message: problem, tone: .danger, lineLimit: nil)
                    .brevInlineStatusPlacement(.form)
                    .padding(.horizontal, BrevSpacing.xl)
                    .padding(.top, BrevSpacing.lg)
            }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// What can be done with a chosen file, one full-width row each.
struct GoogleDriveChoiceList: View {
    struct Choice: Identifiable {
        let title: String
        var detail: String?
        let systemImage: String
        let action: () -> Void

        var id: String { title }
    }

    @Environment(\.brevTheme) private var theme
    let choices: [Choice]

    var body: some View {
        VStack(spacing: 0) {
            ForEach(choices) { choice in
                if choice.id != choices.first?.id { BrevDivider() }
                Button(action: choice.action) { label(choice) }
                    .buttonStyle(.plain)
            }
        }
        .brevQuietSurface(cornerRadius: BrevRadius.md)
    }

    private func label(_ choice: Choice) -> some View {
        HStack(spacing: BrevSpacing.md) {
            Image(systemName: choice.systemImage)
                .foregroundStyle(theme.semanticAccent.color)
                .frame(width: 24)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                Text(verbatim: choice.title)
                    .brevFont(.body)
                    .foregroundStyle(theme.textPrimary.color)
                if let detail = choice.detail {
                    Text(verbatim: detail)
                        .brevFont(.footnote)
                        .foregroundStyle(theme.textSecondary.color)
                }
            }
            Spacer(minLength: 0)
        }
        .multilineTextAlignment(.leading)
        .padding(.horizontal, BrevSpacing.md)
        .padding(.vertical, BrevSpacing.sm)
        .frame(minHeight: BrevHitTarget.minimum)
        .contentShape(Rectangle())
    }
}

/// Shared chrome for the Drive sheets (attach, save, event attach). iOS gets a
/// `NavigationStack` with an inline title and a Cancel button; macOS uses the
/// shared dialog frame with its own minimum size. The 560 x 420 minimum must never apply
/// on iPhone, where it lays the sheet out wider than the screen.
struct GoogleDriveSheetChrome<Content: View>: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    /// Already localized.
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        #if os(iOS)
        NavigationStack {
            content()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(theme.bgPrimary.color)
                .navigationTitle(Text(verbatim: title))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button {
                            dismiss()
                        } label: {
                            Text("Cancel", bundle: .module)
                        }
                        .brevBarButton()
                    }
                }
        }
        #else
        BrevDialog(title, scrolls: false, onClose: { dismiss() }) {
            VStack(spacing: 0) { content() }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 560, minHeight: 420)
        #endif
    }
}

/// One export option for a Google Workspace document.
public struct GoogleDriveExportFormat: Sendable, Hashable, Identifiable {
    public let label: String
    public let mimeType: String
    /// Filename extension appended when the picked name lacks one.
    public let fileExtension: String

    public var id: String { mimeType }

    public init(label: String, mimeType: String, fileExtension: String) {
        self.label = label
        self.mimeType = mimeType
        self.fileExtension = fileExtension
    }
}

/// Export options per Google Workspace MIME type (#14). Files that
/// are not workspace documents download directly; types without a
/// listed export fall back to link-only attaching.
public enum GoogleDriveExportFormats {
    public static func options(for mimeType: String) -> [GoogleDriveExportFormat] {
        switch mimeType {
        case "application/vnd.google-apps.document":
            [
                GoogleDriveExportFormat(
                    label: "PDF", mimeType: "application/pdf",
                    fileExtension: ".pdf"
                ),
                GoogleDriveExportFormat(
                    label: "Word (.docx)",
                    mimeType:
                    "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
                    fileExtension: ".docx"
                ),
            ]
        case "application/vnd.google-apps.spreadsheet":
            [
                GoogleDriveExportFormat(
                    label: "PDF", mimeType: "application/pdf",
                    fileExtension: ".pdf"
                ),
                GoogleDriveExportFormat(
                    label: "Excel (.xlsx)",
                    mimeType:
                    "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
                    fileExtension: ".xlsx"
                ),
                GoogleDriveExportFormat(
                    label: "CSV", mimeType: "text/csv",
                    fileExtension: ".csv"
                ),
            ]
        case "application/vnd.google-apps.presentation":
            [
                GoogleDriveExportFormat(
                    label: "PDF", mimeType: "application/pdf",
                    fileExtension: ".pdf"
                ),
                GoogleDriveExportFormat(
                    label: "PowerPoint (.pptx)",
                    mimeType:
                    "application/vnd.openxmlformats-officedocument.presentationml.presentation",
                    fileExtension: ".pptx"
                ),
            ]
        default:
            []
        }
    }

    /// The filename for an exported attachment — the Drive name plus
    /// the format's extension when it is missing.
    public static func exportedFilename(
        for name: String,
        format: GoogleDriveExportFormat
    ) -> String {
        name.lowercased().hasSuffix(format.fileExtension)
            ? name
            : name + format.fileExtension
    }
}
