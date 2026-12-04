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
    /// Extract correspondents on the recorder's executor, away from the mailbox transition.
    func record(headers: [MessageHeader], accountID: String, excludingEmails: [String]) {
        record(RecentRecipientObservationBuilder.observations(
            from: headers, accountID: accountID, excludingEmails: excludingEmails
        ))
    }
}
