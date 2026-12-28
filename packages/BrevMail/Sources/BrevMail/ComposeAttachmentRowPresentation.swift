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

import BrevDesign
import BrevThemes
import Foundation
#if os(macOS)
import Quartz
#else
import QuickLook
#endif
import SwiftUI

struct ComposeAttachmentRowPresentation: Equatable {
    let filename: String
    let formattedSize: String
    let statusText: String?
    let retryButtonTitle: String?
    let removeAccessibilityLabel: String

    static func presentation(for attachment: PendingAttachment) -> ComposeAttachmentRowPresentation {
        ComposeAttachmentRowPresentation(
            filename: attachment.filename,
            formattedSize: attachment.formattedSize,
            statusText: statusText(for: attachment),
            retryButtonTitle: ComposeAttachmentUploadState.retryActionTitle(for: attachment),
            removeAccessibilityLabel: String(localized: "Remove \(attachment.filename)", bundle: .module)
        )
    }

    private static func statusText(for attachment: PendingAttachment) -> String? {
        if let statusText = ComposeAttachmentUploadState.statusText(for: attachment) {
            return statusText
        }
        if attachment.uploadedAttachmentID != nil {
            return String(localized: "Ready to send", bundle: .module)
        }
        return nil
    }
}

extension PendingAttachment {
    /// Preview the bytes that will be sent, even after the source changes or a draft is reopened.
    func stagePreview() async throws -> URL {
        try await Task.detached(priority: .userInitiated) {
            AttachmentShareStaging.pruneStaleStaging()
            return try AttachmentShareStaging.stageForShare(data: data, filename: filename, mimeType: mimeType)
        }.value
    }
}

/// A file opens its draft copy in Quick Look. Removing and retrying are separate actions.
struct ComposeAttachmentRows: View {
    @Environment(\.brevTheme) private var theme
    let attachments: [PendingAttachment]
    let retry: (PendingAttachment) -> Void
    let remove: (PendingAttachment) -> Void
    let onFailure: (String) -> Void
    /// The original message's files that a forward does not have yet.
    var forwarded: [ComposeForwardedFiles.File] = []
    var retryForwarded: (ComposeForwardedFiles.File) -> Void = { _ in }
    var removeForwarded: (ComposeForwardedFiles.File) -> Void = { _ in }
    @State private var selectedID: UUID?
    @State private var previewURL: URL?

    private var previewHeight: CGFloat {
        #if os(iOS)
        44
        #else
        28
        #endif
    }

    var body: some View {
        // A max-height frame around the whole group consumes that height even for one file.
        Group {
            if attachments.count + forwarded.count <= 3 {
                rows.fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView { rows }
                    .frame(height: previewHeight * 3 + BrevSpacing.xs * 2)
            }
        }
        .padding(.vertical, BrevSpacing.xs)
        #if os(macOS)
            // The shared Quick Look panel follows the key window. A sheet keeps its
            // own item when another draft, the reader or a file picker has focus.
            .sheet(isPresented: Binding(
                get: { previewURL != nil },
                set: { if !$0 { previewURL = nil } }
            )) {
                if let url = previewURL {
                    VStack(spacing: 0) {
                        HStack(spacing: BrevSpacing.md) {
                            Text(verbatim: url.lastPathComponent)
                                .brevFont(.headline)
                                .foregroundStyle(theme.textPrimary.color)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            ShareLink(item: url) {
                                Image(systemName: "square.and.arrow.up")
                            }
                            .accessibilityLabel(String(localized: "Share", bundle: .module))
                            Button(String(localized: "Done", bundle: .module)) { previewURL = nil }
                                .keyboardShortcut(.cancelAction)
                        }
                        .padding(BrevSpacing.md)
                        BrevDivider()
                        DraftFilePreview(url: url)
                    }
                    .frame(width: 560, height: 438)
                    .brevSheetAppearance(theme)
                }
            }
        #else
            .quickLookPreview($previewURL)
        #endif
            .onChange(of: previewURL) { old, new in
                if let old, old != new { AttachmentShareStaging.cleanupStagedFile(at: old) }
                if new == nil { selectedID = nil }
            }
            .onDisappear {
                if let previewURL { AttachmentShareStaging.cleanupStagedFile(at: previewURL) }
                previewURL = nil
                selectedID = nil
            }
            .task(id: selectedAttachment?.id) {
                guard let attachment = selectedAttachment else {
                    previewURL = nil
                    return
                }
                do {
                    let url = try await attachment.stagePreview()
                    guard !Task.isCancelled, selectedID == attachment.id else {
                        AttachmentShareStaging.cleanupStagedFile(at: url)
                        return
                    }
                    previewURL = url
                } catch {
                    guard !Task.isCancelled, selectedID == attachment.id else { return }
                    selectedID = nil
                    onFailure(String(localized: "Couldn’t preview \(attachment.filename).", bundle: .module))
                }
            }
    }

    private var selectedAttachment: PendingAttachment? {
        attachments.first { $0.id == selectedID }
    }

    private var rows: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xs) {
            ForEach(attachments) { att in
                let presentation = ComposeAttachmentRowPresentation.presentation(for: att)
                VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                    HStack(spacing: BrevSpacing.sm) {
                        Button {
                            selectedID = att.id
                        } label: {
                            HStack(spacing: BrevSpacing.sm) {
                                Image(systemName: att.mimeType.hasPrefix("image/") ? "photo" : "doc")
                                    .foregroundStyle(theme.textSecondary.color)
                                Text(presentation.filename)
                                    .brevFont(.body)
                                    .foregroundStyle(theme.textPrimary.color)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Text(presentation.formattedSize)
                                    .brevFont(.subheadline)
                                    .foregroundStyle(theme.textSecondary.color)
                                    .fixedSize()
                                Spacer(minLength: 0)
                                Image(systemName: "eye")
                                    .foregroundStyle(theme.textSecondary.color)
                            }
                            .frame(minHeight: previewHeight)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(String(localized: "Preview \(att.filename)", bundle: .module))
                        .accessibilityLabel(String(localized: "Preview \(att.filename)", bundle: .module))
                        .accessibilityValue(presentation.formattedSize)
                        if let retryButtonTitle = presentation.retryButtonTitle {
                            Button(retryButtonTitle) {
                                retry(att)
                            }
                            .buttonStyle(.borderless)
                        }
                        removeButton(presentation.removeAccessibilityLabel) { remove(att) }
                    }

                    if let statusText = presentation.statusText {
                        Text(statusText)
                            .brevFont(.caption)
                            .foregroundStyle(att.uploadErrorMessage == nil ? theme.success.color : theme.danger.color)
                            .padding(.leading, BrevSpacing.xl)
                    }
                }
                #if os(macOS)
                .padding(.horizontal, BrevSpacing.xl)
                #else
                .padding(.horizontal, BrevSpacing.lg)
                #endif
            }
            ForEach(forwarded) { file in
                forwardedRow(file)
                #if os(macOS)
                    .padding(.horizontal, BrevSpacing.xl)
                #else
                    .padding(.horizontal, BrevSpacing.lg)
                #endif
            }
        }
    }

    private func forwardedRow(_ file: ComposeForwardedFiles.File) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
            HStack(spacing: BrevSpacing.sm) {
                if file.errorMessage == nil {
                    ProgressView()
                        .controlSize(.small)
                        .accessibilityLabel(String(localized: "Loading attachments…", bundle: .module))
                } else {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(theme.danger.color)
                        .accessibilityHidden(true)
                }
                Text(file.filename)
                    .brevFont(.body)
                    .foregroundStyle(theme.textSecondary.color)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let formattedSize = file.formattedSize {
                    Text(formattedSize)
                        .brevFont(.subheadline)
                        .foregroundStyle(theme.textSecondary.color)
                        .fixedSize()
                }
                Spacer(minLength: 0)
                if file.errorMessage != nil {
                    Button(String(localized: "Try Again", bundle: .module)) { retryForwarded(file) }
                        .buttonStyle(.borderless)
                }
                removeButton(String(localized: "Remove \(file.filename)", bundle: .module)) { removeForwarded(file) }
            }
            .frame(minHeight: previewHeight)
            if let errorMessage = file.errorMessage {
                Text(errorMessage)
                    .brevFont(.caption)
                    .foregroundStyle(theme.danger.color)
                    .padding(.leading, BrevSpacing.xl)
            }
        }
    }

    private func removeButton(_ accessibilityLabel: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(theme.textTertiary.color)
            #if os(iOS)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
            #endif
        }
        .accessibilityLabel(accessibilityLabel)
        .buttonStyle(.plain)
    }
}

#if os(macOS)
private struct DraftFilePreview: NSViewRepresentable {
    let url: URL

    func makeNSView(context: Context) -> QLPreviewView {
        QLPreviewView(frame: .zero, style: .normal)
    }

    func updateNSView(_ view: QLPreviewView, context: Context) {
        if (view.previewItem as? URL) != url { view.previewItem = url as NSURL }
    }

    static func dismantleNSView(_ view: QLPreviewView, coordinator: ()) {
        view.close()
    }
}
#endif
