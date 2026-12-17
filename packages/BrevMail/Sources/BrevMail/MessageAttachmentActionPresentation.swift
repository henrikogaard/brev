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

enum MessageAttachmentActionKind: Equatable, Sendable, Hashable {
    case preview
    /// Present the native iOS system Share Sheet (`UIActivityViewController`).
    case share
    case save
    case open
    /// Upload the attachment into the user's Google Drive (#14).
    case saveToDrive
}

struct MessageAttachmentActionPresentation: Equatable, Sendable, Identifiable {
    let kind: MessageAttachmentActionKind
    let title: String
    let systemImage: String
    let isDisabled: Bool

    var id: MessageAttachmentActionKind { kind }

    /// Whether the current platform offers the native iOS Share Sheet action on attachment rows.
    #if os(iOS)
    static let isPlatformShareAvailable = true
    #else
    static let isPlatformShareAvailable = false
    #endif

    static func actions(
        resourceAvailable: Bool,
        isDownloading: Bool,
        isWorkBlocked: Bool,
        driveAvailable: Bool = false,
        shareAvailable: Bool = MessageAttachmentActionPresentation.isPlatformShareAvailable
    ) -> [MessageAttachmentActionPresentation] {
        let isDisabled = !resourceAvailable || isDownloading || isWorkBlocked
        var actions = [
            MessageAttachmentActionPresentation(
                kind: .preview,
                title: String(localized: "Preview", bundle: .module),
                systemImage: "eye",
                isDisabled: isDisabled
            )
        ]
        if shareAvailable {
            actions.append(
                MessageAttachmentActionPresentation(
                    kind: .share,
                    title: String(localized: "Share", bundle: .module),
                    systemImage: "square.and.arrow.up",
                    isDisabled: isDisabled
                )
            )
        }
        actions.append(contentsOf: [
            MessageAttachmentActionPresentation(
                kind: .save,
                title: String(localized: "Save", bundle: .module),
                systemImage: "arrow.down.circle",
                isDisabled: isDisabled
            ),
            MessageAttachmentActionPresentation(
                kind: .open,
                title: String(localized: "Open", bundle: .module),
                systemImage: "arrow.up.forward",
                isDisabled: isDisabled
            )
        ])
        if driveAvailable {
            actions.append(
                MessageAttachmentActionPresentation(
                    kind: .saveToDrive,
                    title: String(
                        localized: "Save to Drive",
                        bundle: .module
                    ),
                    systemImage: "externaldrive",
                    isDisabled: isDisabled
                )
            )
        }
        return actions
    }

    /// Returns the inline action that makes attachment preview immediately discoverable.
    static func primaryAction(
        in actions: [MessageAttachmentActionPresentation]
    ) -> MessageAttachmentActionPresentation? {
        actions.first { $0.kind == .preview }
    }

    /// Returns the native iOS Share Sheet action when offered on this platform.
    static func shareAction(
        in actions: [MessageAttachmentActionPresentation]
    ) -> MessageAttachmentActionPresentation? {
        actions.first { $0.kind == .share }
    }

    /// Returns file-management actions presented from the compact overflow menu.
    static func overflowActions(
        in actions: [MessageAttachmentActionPresentation]
    ) -> [MessageAttachmentActionPresentation] {
        actions.filter { $0.kind != .preview && $0.kind != .share }
    }
}
