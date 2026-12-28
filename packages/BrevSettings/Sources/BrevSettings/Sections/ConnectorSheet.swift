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

#if os(macOS)
import BrevAgentKit
import BrevDesign
import BrevThemes
import SwiftUI

/// Asks before Brev downloads the connector an app needs, and says where it comes from and how big it is.
struct ConnectorSheet: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    let clientID: String
    let bytes: Int64
    let model: AIAssistantsModel
    @State private var installation: Task<Void, Never>?
    @State private var problem: String?

    private var client: AgentClient? { AgentClientCatalog.client(id: clientID) }
    private var name: String { client?.name ?? clientID }

    var body: some View {
        BrevDialog(
            String(localized: "Set up \(name)", bundle: .module), systemImage: "arrow.down.circle", scrolls: false
        ) {
            VStack(alignment: .leading, spacing: BrevSpacing.md) {
                Text(verbatim: explanation)
                    .foregroundStyle(theme.textPrimary.color)
                Text("\(name) uses the sign-in you already have.", bundle: .module)
                    .foregroundStyle(theme.textSecondary.color)
                if let problem {
                    BrevInlineStatus(message: problem, tone: .danger, lineLimit: nil)
                }
                if installation != nil { progress }
            }
            .brevFont(.body, desktopSize: SettingsLayout.rowTitleSize)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(BrevSpacing.lg)
        } footer: {
            BrevDialogActions(
                cancelTitle: String(localized: "Cancel", bundle: .module),
                confirmTitle: problem == nil
                    ? String(localized: "Download and use", bundle: .module)
                    : String(localized: "Try again", bundle: .module),
                canConfirm: installation == nil,
                onCancel: { dismiss() },
                onConfirm: install
            )
        }
        .frame(width: 420)
        .fixedSize(horizontal: false, vertical: true)
        .interactiveDismissDisabled(installation != nil)
        // Closing the window stops the download too.
        .onDisappear { installation?.cancel() }
    }

    private var explanation: String {
        let host = client?.connectorHost ?? ""
        let size = Self.megabytes(bytes)
        return String(
            localized: "\(name) is installed. Brev needs a connector to talk to it. It is downloaded from \(host) (\(size)) and stays on this Mac.",
            bundle: .module
        )
    }

    @ViewBuilder
    private var progress: some View {
        if let done = model.downloadedBytes, done < bytes {
            VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                ProgressView(value: Double(done), total: Double(bytes)).tint(theme.accent.color)
                Text("\(Self.megabytes(done)) of \(Self.megabytes(bytes))", bundle: .module)
                    .brevFont(.callout)
                    .foregroundStyle(theme.textSecondary.color)
                    .monospacedDigit()
            }
        } else {
            SettingsProgressRow(String(localized: "Starting \(name)…", bundle: .module))
        }
    }

    private func install() {
        problem = nil
        installation = Task {
            do {
                try await model.installConnector(for: clientID)
                // The page shows why an app with a connector doesn't start.
                dismiss()
            } catch {
                if !Task.isCancelled { problem = error.localizedDescription }
            }
            installation = nil
        }
    }

    private static func megabytes(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
#endif
