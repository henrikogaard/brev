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
import Observation

/// Isolated observable holder for `SettingsMailboxContext` so workspace selection
/// changes only invalidate an open `SettingsView` rather than the root app scene.
@MainActor
@Observable
public final class SettingsMailboxContextStore {
    public private(set) var context = SettingsMailboxContext()

    public init() {}

    /// Updates `context` only when the value actually changed.
    public func update(_ next: SettingsMailboxContext) {
        guard next != context else { return }
        context = next
    }
}

/// Mailbox identity and cached folders shared by Mail and Settings.
public struct SettingsMailbox: Equatable, Sendable, Identifiable {
    public let account: BrevAccount
    public let mailbox: Mailbox
    public let folders: [Folder]
    public var id: MailSourceID { MailSourceID(accountID: account.id, mailboxID: mailbox.id) }

    /// Creates an explicit mailbox choice without loading a provider again.
    public init(account: BrevAccount, mailbox: Mailbox, folders: [Folder]) {
        self.account = account
        self.mailbox = mailbox
        self.folders = folders
    }

    /// For a page that needs a mailbox before the mail window has loaded any.
    static let notLoadedText = String(localized: "Brev hasn't loaded your mailboxes yet.", bundle: .module)

    /// Display names stay short in a menu; the address is only used when two
    /// mailboxes would otherwise read the same.
    static func pickerTitle(_ item: SettingsMailbox, among mailboxes: [SettingsMailbox]) -> String {
        let name = item.mailbox.displayName
        let isAmbiguous = name.isEmpty || mailboxes.filter { $0.mailbox.displayName == name }.count > 1
        return isAmbiguous ? item.mailbox.email : name
    }
}

/// The mail workspace's current selection and available mailbox choices.
public struct SettingsMailboxContext: Equatable, Sendable {
    public let selectedSourceID: MailSourceID?
    public let mailboxes: [SettingsMailbox]
    /// Every mailbox in the order its identity colour is handed out: the
    /// sidebar's own first, then the hidden and turned off ones.
    public let colorOrder: [MailSourceID]

    /// Creates a context from the visible mail workspace. `sidebarSourceIDs`
    /// are the mailboxes the mail sidebar shows, in its order.
    public init(
        selectedSourceID: MailSourceID? = nil,
        mailboxes: [SettingsMailbox] = [],
        sidebarSourceIDs: [MailSourceID] = []
    ) {
        self.selectedSourceID = selectedSourceID
        self.mailboxes = mailboxes
        let shown = Set(sidebarSourceIDs)
        colorOrder = sidebarSourceIDs + mailboxes.map(\.id).filter { !shown.contains($0) }
    }

    /// Follows a new Mail selection while retaining deliberate Settings choices during refresh.
    public func selection(replacing previous: Self, current: MailSourceID?) -> MailSourceID? {
        if selectedSourceID != previous.selectedSourceID { return selectedSourceID }
        return current ?? selectedSourceID
    }
}
