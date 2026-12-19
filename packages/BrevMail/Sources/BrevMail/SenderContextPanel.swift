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

import BrevAvatars
import BrevBackend
import BrevCalendar
import BrevDesign
import BrevThemes
import SwiftUI

enum SenderContextPanelState: Equatable, Sendable {
    case idle
    /// Waiting briefly for a fast local lookup before showing skeleton bars (#269).
    case pending(MessageHeader)
    case loading(MessageHeader)
    case empty(MessageHeader)
    case loaded(MessageHeader, SenderContextSnapshot)
    case failed(MessageHeader, String)

    var header: MessageHeader? {
        switch self {
        case .idle:
            nil
        case .pending(let header),
             .loading(let header),
             .empty(let header),
             .loaded(let header, _),
             .failed(let header, _):
            header
        }
    }

    var snapshot: SenderContextSnapshot? {
        if case .loaded(_, let snapshot) = self {
            return snapshot
        }
        return nil
    }
}

struct SenderContextPanel: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.locale) private var locale

    let state: SenderContextPanelState
    let sourceID: MailSourceID?
    let composeActions: MailComposePresentationActions
    let onOpenMessage: (SenderContextRecentItem) -> Void
    let onShowAllFromSender: (String) -> Void
    /// Shared contact-cache actions for the sender (#10); nil hides
    /// the contact section.
    var contactActions: MailSenderContactActions?

    var onOpenCalendar: (() -> Void)?
    var onOpenContacts: (() -> Void)?

    @State private var showsSenderDetails = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: BrevSpacing.md) {
                // Keep the sender card outside the state switch so loading ->
                // loaded transitions update it in place instead of tearing down
                // the avatar, hover buttons, and popover on every step (#269).
                if let header = state.header {
                    senderCard(for: header, snapshot: state.snapshot)
                }
                switch state {
                case .idle:
                    idleState
                case .pending:
                    EmptyView()
                case .loading:
                    loadingState
                case .empty:
                    emptyState
                case .loaded(let header, let snapshot):
                    let recent = SenderContextRecentPolicy.visible(snapshot.recent, openMessageID: header.id)
                    if !recent.isEmpty {
                        recentSection(recent, sender: header.from.email)
                    }
                case .failed(_, let message):
                    errorState(message)
                }
            }
            .padding(BrevSpacing.md)
        }
        .scrollContentBackground(.hidden)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onChange(of: state.header?.from.email) { _, _ in
            if showsSenderDetails { showsSenderDetails = false }
        }
    }

    private var idleState: some View {
        ContentUnavailableView {
            Label(MailContextColumnVisibility.idleTitle, systemImage: "mail.stack")
                .foregroundStyle(theme.textPrimary.color)
        } description: {
            Text("Select a message to see sender details.", bundle: .module)
                .foregroundStyle(theme.textSecondary.color)
        }
        .frame(maxWidth: .infinity, minHeight: 220)
    }

    private var loadingState: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            Text("Loading local sender history…", bundle: .module)
                .brevFont(.caption)
                .foregroundStyle(theme.textSecondary.color)

            // Use `bgTertiary` + subtle border so placeholders remain visible
            // against the inspector's `bgSecondary` sidebar surface.
            ForEach(0 ..< 3, id: \.self) { _ in
                RoundedRectangle(cornerRadius: 8)
                    .fill(theme.bgTertiary.color)
                    .overlay {
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(theme.border.color.opacity(0.45), lineWidth: 0.5)
                    }
                    .frame(height: 32)
            }
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xs) {
            Text("No local history yet", bundle: .module)
                .brevFont(.headline)
                .foregroundStyle(theme.textPrimary.color)
            Text("This sender has no cached messages beyond the current selection.", bundle: .module)
                .brevFont(.caption)
                .foregroundStyle(theme.textSecondary.color)
        }
    }

    private func errorState(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xs) {
            Text("Couldn’t load sender history", bundle: .module)
                .brevFont(.headline)
                .foregroundStyle(theme.textPrimary.color)
            Text(message)
                .brevFont(.caption)
                .foregroundStyle(theme.textSecondary.color)
        }
    }

    private func senderCard(for header: MessageHeader, snapshot: SenderContextSnapshot?) -> some View {
        let name = snapshot?.identity.displayName ?? header.from.displayName
        let contact = snapshot?.identity.contactDisplayName
        let email = snapshot?.identity.email ?? header.from.email
        return HStack(alignment: .top, spacing: BrevSpacing.md) {
            BrevAvatarView(email: email, displayName: contact ?? name, size: 58)
            VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                Text(contact ?? name)
                    .brevFont(.headline, desktopSize: 18)
                    .foregroundStyle(theme.textPrimary.color)
                    .lineLimit(2)
                    .textSelection(.enabled)
                if let contact, contact != name {
                    Text(name)
                        .brevFont(.callout, desktopSize: 13)
                        .foregroundStyle(theme.textSecondary.color)
                        .lineLimit(1)
                }
                Text(email)
                    .brevFont(.body, desktopSize: 14)
                    .foregroundStyle(theme.textSecondary.color)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .help(email)

                HStack(spacing: 6) {
                    SenderInspectorActionButton(
                        title: String(localized: "Reply", bundle: .module),
                        systemImage: "envelope"
                    ) {
                        composeActions.reply(header, sourceID: sourceID)
                    }
                    .disabled(!composeActions.isAvailable)
                    if let onOpenCalendar {
                        SenderInspectorActionButton(
                            title: String(localized: "Calendar", bundle: .module),
                            systemImage: "calendar",
                            action: onOpenCalendar
                        )
                    }
                    SenderContactActionButton(
                        header: header,
                        contactActions: contactActions,
                        onOpenContacts: onOpenContacts
                    )
                    SenderInspectorActionButton(
                        title: String(localized: "Sender details", bundle: .module),
                        systemImage: "ellipsis"
                    ) {
                        showsSenderDetails.toggle()
                    }
                    .popover(isPresented: $showsSenderDetails) {
                        senderDetails(header, snapshot: snapshot)
                    }
                }
                .padding(.top, BrevSpacing.sm)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, BrevSpacing.md)
    }

    private func senderDetails(_ header: MessageHeader, snapshot: SenderContextSnapshot?) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            Text(header.from.email)
                .brevFont(.headline)
                .textSelection(.enabled)
            if let snapshot {
                ForEach(relationshipLines(for: snapshot), id: \.self) { line in
                    Text(verbatim: line).foregroundStyle(theme.textSecondary.color)
                }
            }
            Button {
                showsSenderDetails = false
                onShowAllFromSender(header.from.email)
            } label: {
                Label(String(localized: "Show all from sender", bundle: .module), systemImage: "magnifyingglass")
            }
        }
        .foregroundStyle(theme.textPrimary.color)
        .padding(BrevSpacing.lg)
        .frame(maxWidth: 320, alignment: .leading)
        .background(BrevWindowSurfaceBackground(role: .content))
    }

    /// Recent mail from this sender.
    private func recentSection(_ recent: [SenderContextRecentItem], sender: String) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
            MailContextDivider()
                .padding(.bottom, BrevSpacing.md)
            HStack {
                MailContextSectionHeader(title: String(localized: "Recent mail", bundle: .module))
                BrevIconButton(
                    systemName: "magnifyingglass",
                    verbatimLabel: String(localized: "Show all from sender", bundle: .module),
                    macHitSize: 26
                ) { onShowAllFromSender(sender) }
            }
            .padding(.bottom, BrevSpacing.xs)

            ForEach(recent) { item in
                SenderContextRecentRow(
                    item: item,
                    formattedDate: formattedDate(item.date),
                    onOpenMessage: onOpenMessage
                )
                if item.id != recent.last?.id {
                    MailContextDivider()
                }
            }
        }
    }

    /// "First seen 29 Nov 2026" and "Last seen 3 Dec 2026", each when known.
    private func relationshipLines(for snapshot: SenderContextSnapshot) -> [String] {
        var lines: [String] = []
        if let firstSeen = snapshot.firstSeen {
            lines.append(String(localized: "First seen \(formattedDate(firstSeen))", bundle: .module))
        }
        if let lastSeen = snapshot.lastSeen {
            lines.append(String(localized: "Last seen \(formattedDate(lastSeen))", bundle: .module))
        }
        return lines
    }

    private func formattedDate(_ date: Date) -> String {
        Self.mediumDateFormatter(locale: locale).string(from: date)
    }

    // `DateFormatter` is expensive to construct and this runs once per
    // relationship row on every panel render, so configured instances are
    // cached — the same pattern as `MessageListDatePresentation`.
    private static let formatterLock = NSLock()
    private nonisolated(unsafe) static var dateFormatterCache: [String: DateFormatter] = [:]

    private static func mediumDateFormatter(locale: Locale) -> DateFormatter {
        let key = "\(locale.identifier)|\(TimeZone.autoupdatingCurrent.identifier)"
        formatterLock.lock()
        defer { formatterLock.unlock() }
        if let cached = dateFormatterCache[key] { return cached }
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        dateFormatterCache[key] = formatter
        return formatter
    }
}

/// Circular inspector shortcut button with local hover state so pointer moves
/// do not invalidate `SenderContextPanel` (#269).
private struct SenderInspectorActionButton: View {
    @Environment(\.brevTheme) private var theme
    let title: String
    let systemImage: String
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .brevFont(.body, desktopSize: 15)
                .foregroundStyle(theme.textPrimary.color)
                .frame(width: 31, height: 31)
                .background(theme.textPrimary.color.opacity(isHovered ? 0.17 : 0.08), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .help(title)
        .onHover { isHovered = $0 }
    }
}

/// Recent-mail row with local hover state so hovering or updating one row stays
/// out of `SenderContextPanel`'s body (#269).
private struct SenderContextRecentRow: View {
    @Environment(\.brevTheme) private var theme
    let item: SenderContextRecentItem
    let formattedDate: String
    let onOpenMessage: (SenderContextRecentItem) -> Void

    @State private var isHovered = false

    var body: some View {
        Button {
            onOpenMessage(item)
        } label: {
            HStack(spacing: BrevSpacing.sm) {
                VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                    Text(item.subject)
                        .brevFont(.body, desktopSize: 14)
                        .fontWeight(item.isUnread ? .semibold : .regular)
                        .foregroundStyle(theme.semanticAccent.color)
                        .multilineTextAlignment(.leading)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: BrevSpacing.xs) {
                        if item.isUnread {
                            Circle()
                                .fill(MailAccentHierarchyPolicy.semanticAccentToken(in: theme).color)
                                .frame(width: 6, height: 6)
                                .accessibilityHidden(true)
                        }
                        if item.header?.hasAttachments == true {
                            Image(systemName: "paperclip")
                                .accessibilityLabel(String(localized: "Has attachments", bundle: .module))
                        }
                        Text(formattedDate).layoutPriority(1)
                        if let folderName = item.folderName {
                            Text(verbatim: "•")
                            Text(folderName)
                        }
                    }
                    .brevFont(.callout, desktopSize: 13)
                    .foregroundStyle(theme.textSecondary.color)
                    .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .layoutPriority(1)

                Image(systemName: "chevron.right")
                    .brevFont(.caption)
                    .foregroundStyle(theme.textTertiary.color)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, BrevSpacing.md)
            .padding(.horizontal, BrevSpacing.sm)
            .background(
                RoundedRectangle(cornerRadius: BrevRadius.md, style: .continuous)
                    .fill(
                        theme.textPrimary.color
                            .opacity(isHovered ? MailContextSeparator.rowHoverOpacity : 0)
                    )
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        // Insets the row's highlight without moving its text off the
        // leading edge the rest of the column shares.
        .padding(.horizontal, -BrevSpacing.sm)
        .onHover { isHovered = $0 }
        .accessibilityValue(item.isUnread ? String(localized: "Unread", bundle: .module) : "")
        .accessibilityHint(String(localized: "Opens this message.", bundle: .module))
    }
}

/// Observes `MailSenderContactActions` in its own leaf view so contact-cache
/// resolution on selection steps never re-runs `SenderContextPanel` (#269).
private struct SenderContactActionButton: View {
    @Environment(\.openURL) private var openURL

    let header: MessageHeader
    let contactActions: MailSenderContactActions?
    let onOpenContacts: (() -> Void)?

    @State private var contactSheet: ContactSheet?

    private enum ContactSheet: Identifiable {
        case detail(PIMContact)
        case create(ContactDraft)

        var id: String {
            switch self {
            case .detail(let contact): return "detail-" + contact.id
            case .create: return "create"
            }
        }
    }

    var body: some View {
        buttonContent
            .sheet(item: $contactSheet) { sheet in
                contactSheetContent(sheet)
            }
            .task(id: header.from.email) {
                await contactActions?.resolve(email: header.from.email)
            }
    }

    /// Prefer the resolved contact and its editing capabilities. Otherwise
    /// offer the Contacts window, including its connection setup.
    @ViewBuilder
    private var buttonContent: some View {
        let email = header.from.email.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolved = contactActions?.resolvedEmail == email ? contactActions : nil
        if let actions = resolved, actions.isAvailable,
           case .existing(let contact) = actions.state {
            SenderInspectorActionButton(
                title: String(localized: "Open Contact", bundle: .module),
                systemImage: "person"
            ) {
                contactSheet = .detail(contact)
            }
        } else if let actions = resolved, actions.isAvailable, actions.canAdd,
                  case .missing = actions.state {
            SenderInspectorActionButton(
                title: String(localized: "Add to Contacts", bundle: .module),
                systemImage: "person.badge.plus"
            ) {
                contactSheet = .create(
                    actions.draftForNewContact(email: header.from.email, displayName: header.from.name)
                )
            }
        } else if let onOpenContacts {
            SenderInspectorActionButton(
                title: String(localized: "Contacts", bundle: .module),
                systemImage: "person",
                action: onOpenContacts
            )
        }
    }

    /// The contact card or editor the contact actions present (#10).
    /// Resolution helpers stay cache-only; the sheet closes itself on
    /// dismiss and reloads the sender resolution after a save.
    @ViewBuilder
    private func contactSheetContent(_ sheet: ContactSheet) -> some View {
        switch sheet {
        case .detail(let contact):
            if let actions = contactActions {
                SenderContactDetailSheet(
                    contact: contact,
                    actions: actions,
                    onClose: { contactSheet = nil },
                    onChanged: {
                        contactSheet = nil
                        Task {
                            await actions.resolve(email: header.from.email)
                        }
                    },
                    onOpenInContacts: {
                        guard let url = PIMDeepLinkPolicy.url(
                            forContactID: contact.id
                        ) else { return }
                        contactSheet = nil
                        // The sheet must finish dismissing before the
                        // deep link presents the Contacts surface —
                        // on iOS a cover requested during the sheet's
                        // dismissal is dropped.
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(350))
                            openURL(url)
                        }
                    }
                )
            }
        case .create(let draft):
            if let editing = contactActions?.editing {
                ContactEditorView(
                    editing: editing,
                    draft: draft,
                    source: nil,
                    onSaved: {
                        contactSheet = nil
                        Task {
                            await contactActions?.resolve(
                                email: header.from.email
                            )
                        }
                    }
                )
            }
        }
    }
}
