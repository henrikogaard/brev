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
import BrevSettings

/// Derives local-only recent-recipient observations from message headers already in memory.
enum RecentRecipientObservationBuilder {
    static func observations(
        from headers: [MessageHeader],
        accountID: String,
        excludingEmails: [String]
    ) -> [RecentRecipientObservation] {
        let excluded = Set(excludingEmails.map(normalizedEmail))
        return headers.flatMap { header in
            ([header.from] + header.replyTo + header.to + header.cc + header.bcc)
                .filter { !excluded.contains(normalizedEmail($0.email)) }
                .map { correspondent in
                    RecentRecipientObservation(
                        accountID: accountID,
                        displayName: correspondent.name,
                        email: correspondent.email,
                        date: header.date
                    )
                }
        }
    }

    private static func normalizedEmail(_ email: String) -> String {
        email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

extension RecentRecipientRecorder {
    /// Fill in the selected mailbox's history without opening folders or loading bodies.
    func recordCachedHistory(backend: any MailBackend, source: MailSourceID, sections: [MailSourceSection]) async {
        let account = backend.account
        guard account.id == source.accountID,
              let cache = backend.extensionService(BoundedCachedHeaderProviding.self) else { return }
        // Detached windows resolve sender mailboxes without loading their folders.
        var folders = sections.first { $0.id == source && $0.account.id == account.id }?.folders ?? []
        if folders.isEmpty {
            folders = await (try? backend.cachedFolders(in: source)) ?? []
        }
        let excluded = [account.emailAddress] + sections.filter { $0.account.id == account.id }.map(\.mailbox.email)
        var headers: [MessageHeader] = []
        for role in [FolderRole.inbox, .sent] {
            guard !Task.isCancelled else { return }
            guard let folder = folders.first(where: { $0.role == role }) else { continue }
            let cached = try? await cache.cachedMessageHeaders(in: folder, sourceID: source, limit: 250)
            headers += cached ?? []
        }
        guard !Task.isCancelled else { return }
        await record(headers: headers, accountID: account.id, excludingEmails: excluded)
    }

    /// Extract correspondents on the recorder's executor, away from the mailbox transition.
    func record(headers: [MessageHeader], accountID: String, excludingEmails: [String]) async {
        await record(RecentRecipientObservationBuilder.observations(
            from: headers, accountID: accountID, excludingEmails: excludingEmails
        ))
    }
}
