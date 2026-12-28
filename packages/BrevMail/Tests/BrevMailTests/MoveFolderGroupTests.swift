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
@testable import BrevMail
import Testing

@Suite("Folders to move mail to")
struct MoveFolderGroupTests {
    private let folders = [
        Folder(id: "archive", name: "Archive", role: .archive),
        Folder(id: "projects", name: "Projects", role: .custom),
        Folder(id: "house", name: "House", role: .custom, parentID: "projects"),
        Folder(id: "bills", name: "Bills", role: .custom, parentID: "house"),
    ]

    @Test("folders used lately come first, in a group of their own")
    func recentFoldersComeFirst() {
        let groups = MoveFolderGroup.groups(folders, recentFolderIDs: ["bills", "archive"])
        #expect(groups.map(\.title) == ["Recent", "Folders"])
        #expect(groups.map { $0.folders.map(\.id) } == [["archive", "bills"], ["projects", "house"]])
    }

    @Test("one group needs no heading")
    func oneGroupNeedsNoHeading() {
        #expect(MoveFolderGroup.groups(folders, recentFolderIDs: []) == [MoveFolderGroup(title: nil, folders: folders)])
        #expect(MoveFolderGroup.groups(folders, recentFolderIDs: folders.map(\.id)).map(\.title) == [nil])
        #expect(MoveFolderGroup.groups([], recentFolderIDs: ["archive"]).isEmpty)
    }

    @Test("a subfolder says which folders it is in")
    func subfoldersSayWhereTheyAre() {
        func location(_ id: Folder.ID, in folders: [Folder]) -> String? {
            folders.first { $0.id == id }.flatMap { MoveFolderGroup.location(of: $0, in: folders, name: \.name) }
        }
        #expect(location("bills", in: folders) == "Projects › House")
        #expect(location("archive", in: folders) == nil)
        // Folders that name each other as parent end the search instead of looping.
        let circle = [
            Folder(id: "a", name: "A", role: .custom, parentID: "b"), Folder(id: "b", name: "B", role: .custom, parentID: "a"),
        ]
        #expect(location("a", in: circle) == "B")
    }
}
