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

extension FolderRole {
    /// The symbol of a folder without a symbol of its own, wherever the folder is named.
    var symbolName: String {
        switch self {
        case .inbox: "tray"
        case .sent: "paperplane"
        case .drafts: "doc.text"
        case .trash: "trash"
        case .spam: "exclamationmark.octagon"
        case .archive: "archivebox"
        case .snoozed: "clock"
        case .scheduled: "calendar.badge.clock"
        case .starred: "flag"
        case .allMail: "tray.full"
        case .custom: "folder"
        }
    }
}
