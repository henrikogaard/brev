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

import ImageIO
import Observation
import SwiftUI
import UniformTypeIdentifiers

/// Observable state behind the share sheet, owned by `ShareViewController`.
@MainActor
@Observable
final class ShareSheetModel {
    /// What was shared and whether it can be opened.
    var content = ShareSheetContent.loading
    /// Set after Brev could not be opened, so the primary action reads "Try Again".
    var handoffFailed = false
}

/// Native share sheet content: what goes into the new message, with Cancel and
/// "Open Brev" in the navigation bar, like the system Mail and Messages share
/// sheets. The extension links no Brev packages, so colors are system semantic
/// colors and the tint is the system tint.
struct ShareSheetView: View {
    let model: ShareSheetModel
    let onCancel: () -> Void
    let onOpen: () -> Void

    var body: some View {
        NavigationStack {
            page
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(.systemGroupedBackground))
                .navigationTitle(Text("New Message in Brev", bundle: .main))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(action: onCancel) { Text("Cancel", bundle: .main) }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(action: onOpen) {
                            if model.handoffFailed {
                                Text("Try Again", bundle: .main).bold()
                            } else {
                                Text("Open Brev", bundle: .main).bold()
                            }
                        }
                        .disabled(!model.content.canOpen)
                    }
                }
        }
    }

    @ViewBuilder
    private var page: some View {
        let content = model.content
        if content.isLoading {
            ProgressView { Text("Getting what you shared…", bundle: .main) }
        } else if !content.canOpen, let message = content.message {
            ContentUnavailableView(message, systemImage: "square.and.arrow.up")
        } else {
            list(content)
        }
    }

    private func list(_ content: ShareSheetContent) -> some View {
        List {
            if model.handoffFailed {
                notice(
                    String(localized: "Brev didn’t open. Try again."),
                    systemImage: "exclamationmark.triangle.fill",
                    tint: .orange
                )
            }
            if let message = content.message {
                notice(message, systemImage: "info.circle", tint: .secondary)
            }
            if content.text != nil || !content.urls.isEmpty {
                Section {
                    if let text = content.text {
                        Text(verbatim: text).lineLimit(6)
                    }
                    ForEach(content.urls, id: \.self) { ShareLinkRow(address: $0) }
                } header: {
                    Text("In the message", bundle: .main).textCase(nil)
                }
            }
            if !content.attachments.isEmpty {
                Section {
                    ForEach(content.attachments) { ShareFileRow(file: $0) }
                } header: {
                    Text("Attachments", bundle: .main).textCase(nil)
                }
            }
            Section {} footer: {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(content.notes, id: \.self) { Text(verbatim: $0) }
                    Text("In Brev you choose who gets it and add your own words.", bundle: .main)
                }
            }
        }
        .listStyle(.insetGrouped)
    }

    private func notice(_ text: String, systemImage: String, tint: Color) -> some View {
        Section {
            Label {
                Text(verbatim: text)
            } icon: {
                Image(systemName: systemImage)
                    .foregroundStyle(tint)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// A shared web page: the site first, then the whole address.
private struct ShareLinkRow: View {
    let address: String

    var body: some View {
        HStack(spacing: 12) {
            ShareTile { Image(systemName: "link").foregroundStyle(.secondary) }
            VStack(alignment: .leading, spacing: 2) {
                if let host = URL(string: address)?.host() {
                    Text(verbatim: host).lineLimit(1)
                }
                Text(verbatim: address)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// A file for the message: a small picture of an image, or a symbol for its kind.
private struct ShareFileRow: View {
    let file: ShareSheetContent.Attachment
    @State private var thumbnail: UIImage?

    var body: some View {
        HStack(spacing: 12) {
            ShareTile {
                if let thumbnail {
                    Image(uiImage: thumbnail).resizable().scaledToFill()
                } else {
                    Image(systemName: symbol).foregroundStyle(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: file.name)
                    .lineLimit(2)
                    .truncationMode(.middle)
                if let byteCount = file.byteCount {
                    Text(verbatim: Int64(byteCount).formatted(.byteCount(style: .file)))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .task(id: file.id) { thumbnail = await Self.thumbnail(of: file.url) }
    }

    private var symbol: String {
        guard let type = UTType(filenameExtension: file.url.pathExtension) else { return "doc" }
        if type.conforms(to: .image) { return "photo" }
        if type.conforms(to: .movie) { return "film" }
        if type.conforms(to: .audio) { return "waveform" }
        if type.conforms(to: .pdf) { return "doc.richtext" }
        return "doc"
    }

    /// Reads a small version straight from the file, so a large photo never fills
    /// the little memory an extension has.
    private nonisolated static func thumbnail(of url: URL) async -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 132
              ] as CFDictionary)
        else { return nil }
        return UIImage(cgImage: image)
    }
}

/// The square at the start of a row, the same for a picture and a symbol.
private struct ShareTile<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        content
            .frame(width: 40, height: 40)
            .background(Color(.secondarySystemFill))
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .accessibilityHidden(true)
    }
}
