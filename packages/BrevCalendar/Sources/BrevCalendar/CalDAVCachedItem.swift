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

/// Events and tasks share CalDAV's href, ETag and iCalendar UID identity rules.
protocol CalDAVCachedItem {
    var providerItemKey: String { get }
    var providerVersion: String? { get }
    var uid: String? { get }
}

extension PIMEvent: CalDAVCachedItem {}
extension PIMTask: CalDAVCachedItem {}

extension CalDAVCachedItem {
    /// Check the entire resource before selecting an individual occurrence.
    /// A reused URL must never supply the replacement item's ETag to a stale editor.
    func matchingDAVRecord(
        in records: [Self],
        conflict: any Error,
        component: (Self) -> Bool = { _ in true }
    ) throws -> Self? {
        let sameURL = records.filter { $0.providerItemKey == providerItemKey }
        guard sameURL.allSatisfy({ $0.uid == uid }) else { throw conflict }
        guard let uid, !uid.isEmpty else {
            guard sameURL.allSatisfy({ $0.providerVersion == providerVersion }) else { throw conflict }
            return sameURL.first(where: component)
        }
        if !sameURL.isEmpty { return sameURL.first(where: component) }
        let matches = records.filter { $0.uid == uid }
        guard let renamed = matches.first else { return nil }
        guard matches.allSatisfy({ $0.providerItemKey == renamed.providerItemKey }),
              records.allSatisfy({ $0.providerItemKey != renamed.providerItemKey || $0.uid == uid })
        else { throw conflict }
        return matches.first(where: component)
    }

    /// A queued delete at the old URL could return 404 while the item still exists.
    /// Follow a rename automatically only when the queued precondition still holds.
    func canReplayRename(to cached: Self, conflict: any Error) throws -> Bool {
        guard providerItemKey != cached.providerItemKey else { return false }
        guard let providerVersion, !providerVersion.isEmpty, providerVersion == cached.providerVersion else { throw conflict }
        return true
    }
}
