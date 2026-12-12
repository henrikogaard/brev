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

struct MessageListVisibleDateSection: Identifiable, Equatable {
    let title: String
    var isCollapsed: Bool
    let headers: [MessageHeader]

    var totalCount: Int { headers.count }
    var visibleHeaders: [MessageHeader] { isCollapsed ? [] : headers }

    var id: String { title }
}

enum MessageListSectionVisibility {
    static func togglingAll(_ ids: [String], collapsed: Set<String>) -> Set<String> {
        ids.allSatisfy(collapsed.contains) ? [] : Set(ids)
    }

    static func sections(
        from sections: [MessageListDateSection],
        collapsedIDs: Set<MessageListDateSection.ID>
    ) -> [MessageListVisibleDateSection] {
        sections.map { section in
            let isCollapsed = collapsedIDs.contains(section.id)
            return MessageListVisibleDateSection(
                title: section.title,
                isCollapsed: isCollapsed,
                headers: section.headers
            )
        }
    }
}
