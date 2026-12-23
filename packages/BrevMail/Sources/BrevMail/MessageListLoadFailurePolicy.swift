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

/// What a folder still shows when the server refuses to list it, for example after an expired sign-in.
enum MessageListLoadFailurePolicy {
    /// The drafts that this device can list and open without the server. Some may exist nowhere else, so the error
    /// must not take their place. Other folders have nothing that only this device holds.
    static func savedDrafts(
        in folder: Folder,
        sourceID: MailSourceID,
        backend: any MailBackend
    ) async -> [MessageHeader] {
        guard folder.role == .drafts else { return [] }
        return await (try? backend.cachedMessageHeaders(in: folder, sourceID: sourceID)) ?? []
    }

    /// The rows to show beside the error: what was loaded and any draft that only this device has, or without
    /// loaded rows every saved draft.
    static func rows(loaded: [MessageHeader], savedDrafts: [MessageHeader]) -> [MessageHeader] {
        guard !loaded.isEmpty else { return savedDrafts }
        let loadedIDs = Set(loaded.map(\.id))
        return savedDrafts.filter { $0.isOnlyOnThisDevice && !loadedIDs.contains($0.id) } + loaded
    }
}
