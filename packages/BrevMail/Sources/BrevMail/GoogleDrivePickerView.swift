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
import Foundation
import SwiftUI

/// A file or folder the user chose on Google's page (#14).
public struct GoogleDrivePick: Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let mimeType: String
    /// The Drive web link for the attach-as-link flow.
    public let url: String?
    /// True when the pick is a folder rather than a file.
    public let isFolder: Bool

    public init(
        id: String,
        name: String,
        mimeType: String,
        url: String? = nil,
        isFolder: Bool = false
    ) {
        self.id = id
        self.name = name
        self.mimeType = mimeType
        self.url = url
        self.isFolder = isFolder
    }

    init(_ file: GoogleDriveClient.File) {
        self.init(
            id: file.id, name: file.name, mimeType: file.mimeType, url: file.webViewLink, isFolder: file.isFolder
        )
    }
}

/// The step where the user chooses in Google's own browser sheet (#14, ADR-0006).
///
/// The `drive.file` scope cannot list the user's Drive, so Google shows the
/// files and tells Brev only what was chosen. The sheet opens with this view
/// and closes if the view goes away.
struct GoogleDrivePickerView: View {
    let feature: GoogleDriveFeature
    let accountID: BrevAccount.ID
    let mode: GoogleDrivePickerMode
    /// The only files to show, or empty to show the whole Drive.
    var fileIDs: [String] = []
    let onPicked: (GoogleDrivePick) -> Void
    let onCancel: () -> Void
    /// Receives a message for the user.
    let onError: (String) -> Void
    /// Whether the user has read how to choose a folder by touch.
    @State private var hintRead = false

    var body: some View {
        if mode == .folder, Self.needsFolderHint, !hintRead {
            GoogleDriveFolderHint { hintRead = true }
        } else {
            waiting
        }
    }

    /// With a pointer, one click chooses a folder on Google's page. With a
    /// finger, a tap opens the folder, and only touch and hold chooses it.
    private static var needsFolderHint: Bool {
        #if os(iOS)
        true
        #else
        false
        #endif
    }

    private var waiting: some View {
        BrevLoadingState(String(localized: "Waiting for Google…", bundle: .module))
            .task {
                do {
                    let pick = try await feature.pick(accountID: accountID, mode: mode, fileIDs: fileIDs)
                    guard !Task.isCancelled else { return }
                    onPicked(pick)
                } catch {
                    guard !Task.isCancelled, !(error is CancellationError) else { return }
                    if error as? GoogleDrivePickerError == .cancelled {
                        onCancel()
                    } else {
                        onError((error as? LocalizedError)?.errorDescription
                            ?? String(localized: "Couldn't connect to Google Drive.", bundle: .module).explained(by: error))
                    }
                }
            }
    }
}
