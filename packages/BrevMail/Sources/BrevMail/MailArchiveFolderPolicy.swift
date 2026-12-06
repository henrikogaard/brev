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
import Foundation

/// Resolves the provider-validated archive destination for a mailbox without
/// backend type checks (Rule 3: capability-driven UI).
enum MailArchiveFolderPolicy {
    /// Returns the folder used by Archive actions, preferring a dedicated
    /// `.archive` folder and falling back to `.allMail` for label-based
    /// providers (`capabilities.contains(.labels)`) or Gmail IMAP `[Gmail]/All Mail`.
    /// Ordinary IMAP folders merely named "All" are intentionally rejected.
    static func resolve(
        in folders: [Folder],
        supportsAllMailArchive: Bool
    ) -> Folder? {
        if let archive = folders.first(where: { $0.role == .archive }) {
            return archive
        }
        if supportsAllMailArchive,
           let allMail = folders.first(where: { $0.role == .allMail }) {
            return allMail
        }
        return folders.first { folder in
            guard folder.role == .allMail else { return false }
            let lower = folder.id.lowercased()
            return lower.hasPrefix("[gmail]/") || lower.hasPrefix("[google mail]/")
        }
    }

    /// Convenience overload reading `.labels` directly from a backend's capabilities.
    static func resolve(
        in folders: [Folder],
        capabilities: BackendCapabilities
    ) -> Folder? {
        resolve(in: folders, supportsAllMailArchive: capabilities.contains(.labels))
    }
}
