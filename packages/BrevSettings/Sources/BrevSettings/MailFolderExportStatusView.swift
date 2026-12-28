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
import SwiftUI
#if os(macOS)
import AppKit
#endif

/// Says how an export of a folder is going, and how it went.
public struct MailFolderExportStatusView: View {
    private let state: MailFolderExportState
    private let sourceTitle: String
    private let onCancel: () -> Void
    private let onDismiss: () -> Void

    /// Shows the captured source, progress, and task controls.
    public init(state: MailFolderExportState, sourceTitle: String,
                onCancel: @escaping () -> Void, onDismiss: @escaping () -> Void) {
        self.state = state
        self.sourceTitle = sourceTitle
        self.onCancel = onCancel
        self.onDismiss = onDismiss
    }

    public var body: some View {
        if state != .idle {
            BrevNotice(title, detail: detail, systemImage: symbolName, tone: tone, isBusy: isRunning) { buttons }
        }
    }

    @ViewBuilder
    private var buttons: some View {
        switch state {
        case .exporting:
            BrevButton("Cancel", style: .secondary, size: .compact, bundle: .module, action: onCancel)
                .accessibilityLabel(String(localized: "Cancel folder export", bundle: .module))
        case .idle, .cancelling:
            EmptyView()
        case .completed, .cancelled, .failed:
            #if os(macOS)
            if case .completed(let url, _) = state {
                BrevButton("Show in Finder", style: .secondary, size: .compact, bundle: .module) {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
            }
            #endif
            BrevIconButton(
                systemName: "xmark",
                accessibilityLabel: "Dismiss export status",
                bundle: .module,
                help: "Dismiss",
                iconSize: 11,
                macHitSize: 24,
                action: onDismiss
            )
        }
    }

    private var isRunning: Bool {
        switch state {
        case .exporting, .cancelling: true
        default: false
        }
    }

    private var tone: BrevInlineStatusTone {
        switch state {
        case .completed: .success
        case .failed: .danger
        default: .info
        }
    }

    private var symbolName: String? {
        state == .cancelled ? "tray.and.arrow.up" : nil
    }

    private var title: String {
        switch state {
        case .idle: ""
        case .exporting(let count): String(localized: "Exporting… \(count) messages", bundle: .module)
        case .cancelling: String(localized: "Canceling export…", bundle: .module)
        case .completed(_, let count): String(localized: "Exported \(count) messages", bundle: .module)
        case .cancelled: String(localized: "Export canceled", bundle: .module)
        case .failed: String(localized: "Couldn't export “\(sourceTitle)”", bundle: .module)
        }
    }

    /// Which folder it is about, or why it didn't work.
    private var detail: String {
        if case .failed(let reason) = state { reason } else { sourceTitle }
    }
}
