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

import Foundation

/// Whether the folder pickers can offer anything, and why not when they can't.
enum ImportExportFolderLoadStatus: Equatable {
    case ready
    case loading
    case failed(String)
    case unavailable(String)
}

enum ImportExportFolderLoadPresentation {
    /// Folders present always win: a retry that succeeds must not keep showing
    /// the error that preceded it.
    static func status(
        hasBackend: Bool,
        isLoading: Bool,
        folderCount: Int,
        errorMessage: String?
    ) -> ImportExportFolderLoadStatus {
        if folderCount > 0 { return .ready }
        guard hasBackend else {
            return .unavailable(String(
                localized: "Sign in to an account to import into or export from a folder.",
                bundle: .module
            ))
        }
        if isLoading { return .loading }
        if let errorMessage { return .failed(String(localized: "Couldn't load folders: \(errorMessage)", bundle: .module)) }
        return .unavailable(String(localized: "No folders found for this account.", bundle: .module))
    }
}
