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

import BrevCalendar
import SwiftUI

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

/// Make the access level explicit before starting a single Google authorization.
struct PIMGoogleConnectionButton<Content: View>: View {
    let kind: PIMSourceKind
    let connect: (Bool) -> Void
    @ViewBuilder let button: (@escaping () -> Void) -> Content
    @State private var choosingAccess = false

    var body: some View {
        button { choosingAccess = true }
            .alert(title, isPresented: $choosingAccess) {
                Button(String(localized: "Connect with editing", bundle: .module)) { connect(true) }
                    .keyboardShortcut(.defaultAction)
                Button(String(localized: "Connect read-only", bundle: .module)) { connect(false) }
                Button(String(localized: "Cancel", bundle: .module), role: .cancel) {}
            } message: {
                Text(verbatim: PIMSourceSetupCopy.editingConsent)
            }
    }

    private var title: String {
        switch kind {
        case .calendar: String(localized: "Connect Google Calendar?", bundle: .module)
        case .contacts: String(localized: "Connect Google Contacts?", bundle: .module)
        case .tasks: String(localized: "Connect Google Tasks?", bundle: .module)
        }
    }
}
