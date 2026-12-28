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
import ImageIO
#if os(macOS)
import Quartz
#else
import QuickLook
#endif
import SwiftUI

struct ComposeAttachmentRowPresentation: Equatable {
    let filename: String
    let formattedSize: String
    /// What went wrong, if something did.
    let statusText: String?
    let retryButtonTitle: String?
    let removeAccessibilityLabel: String

    static func presentation(for attachment: PendingAttachment) -> ComposeAttachmentRowPresentation {
        ComposeAttachmentRowPresentation(
            filename: attachment.filename,
            formattedSize: attachment.formattedSize,
            statusText: ComposeAttachmentUploadState.statusText(for: attachment),
            retryButtonTitle: ComposeAttachmentUploadState.retryActionTitle(for: attachment),
            removeAccessibilityLabel: String(localized: "Remove \(attachment.filename)", bundle: .module)
        )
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

    /// Whether this is a picture, also when the text can't show its format as it is.
    var isImage: Bool { mimeType.lowercased().hasPrefix("image/") }

    /// A small version of an image, at most `pixels` on its long side.
    func thumbnail(pixels: Int) async -> CGImage? {
        guard isImage else { return nil }
        let data = data
        return await Task.detached(priority: .utility) {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
            return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: pixels,
            ] as CFDictionary)
        }.value
    }
}

/// The image itself, or a symbol for another kind of file.
private struct ComposeAttachmentTile: View {
    let attachment: PendingAttachment
    let side: CGFloat
    @State private var picture: CGImage?

    var body: some View {
        Group {
            if let picture {
                Image(decorative: picture, scale: 1)
                    .resizable()
                    .scaledToFill()
                    .frame(width: side, height: side)
                    .clipShape(RoundedRectangle(cornerRadius: BrevRadius.sm, style: .continuous))
            } else {
                AttachmentTypeTile(filename: attachment.filename, side: side)
            }
        }
        // Sharp on every screen, and filled when the image is not square.
        .task(id: attachment.id) { picture = await attachment.thumbnail(pixels: Int(side * 6)) }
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
    /// Puts the attached images in the text; nil when it can't show them.
    var moveImagesIntoText: (([PendingAttachment]) -> Void)?
    @State private var selectedID: UUID?
    @State private var previewURL: URL?

    #if os(iOS)
    private static let rowHeight: CGFloat = 44
    private static let tileSide: CGFloat = 32
    private static let horizontalInset = BrevSpacing.lg
    #else
    private static let rowHeight: CGFloat = 28
    private static let tileSide: CGFloat = 22
    private static let horizontalInset = BrevSpacing.xl
    #endif

    var body: some View {
        // A max-height frame around the whole group consumes that height even for one file.
        VStack(alignment: .leading, spacing: 0) {
            if attachments.count + forwarded.count <= 3 {
                rows.fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView { rows }
                    .frame(height: Self.rowHeight * 3 + BrevSpacing.xs * 2)
            }
            moveIntoTextButton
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
                    onFailure(String(localized: "Couldn't preview \(attachment.filename).", bundle: .module))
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
                                ComposeAttachmentTile(attachment: att, side: Self.tileSide)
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
                            }
                            .frame(minHeight: Self.rowHeight)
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
                            .foregroundStyle(theme.danger.color)
                            .padding(.leading, Self.tileSide + BrevSpacing.sm)
                    }
                }
            }
            ForEach(forwarded) { forwardedRow($0) }
        }
        .padding(.horizontal, Self.horizontalInset)
    }

    /// All images at once: a message rarely has some in the text and some not.
    @ViewBuilder
    private var moveIntoTextButton: some View {
        let images = attachments.filter(\.isImage)
        if let moveImagesIntoText, !images.isEmpty {
            Button {
                moveImagesIntoText(images)
            } label: {
                Label(
                    String(localized: "Put \(images.count) Images in the Text", bundle: .module),
                    systemImage: "text.below.photo"
                )
                .brevFont(.callout)
                .foregroundStyle(theme.semanticAccent.color)
                .frame(minHeight: Self.rowHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.horizontal, Self.horizontalInset)
        }
    }

    private func forwardedRow(_ file: ComposeForwardedFiles.File) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
            HStack(spacing: BrevSpacing.sm) {
                if file.errorMessage == nil {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: Self.tileSide)
                        .accessibilityLabel(String(localized: "Loading attachments…", bundle: .module))
                } else {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(theme.danger.color)
                        .frame(width: Self.tileSide)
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
            .frame(minHeight: Self.rowHeight)
            if let errorMessage = file.errorMessage {
                Text(errorMessage)
                    .brevFont(.caption)
                    .foregroundStyle(theme.danger.color)
                    .padding(.leading, Self.tileSide + BrevSpacing.sm)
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
