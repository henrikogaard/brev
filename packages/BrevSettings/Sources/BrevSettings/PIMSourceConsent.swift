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

/// What the user agrees to when a calendar, contacts or tasks service is connected.
enum PIMSourceSetupCopy {
    static let syncConsent = String(
        localized: "Brev saves a copy on this device and syncs now and in the background.",
        bundle: .module
    )

    static let editingConsent = String(
        localized: "Editing lets you create, change and delete items where the server allows it.",
        bundle: .module
    )
}
