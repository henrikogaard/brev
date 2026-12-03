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
    case loading(MessageHeader)
    case empty(MessageHeader)
    case loaded(MessageHeader, SenderContextSnapshot)
    case failed(MessageHeader, String)

    var header: MessageHeader? {
        switch self {
        case .idle:
            nil
        case .loading(let header),
             .empty(let header),
             .loaded(let header, _),
             .failed(let header, _):
            header
        }
    }
}

struct SenderContextPanel: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.locale) private var locale
    @Environment(\.openURL) private var openURL

    let state: SenderContextPanelState
    let sourceID: MailSourceID?
    let composeActions: MailComposePresentationActions
    let onOpenMessage: (SenderContextRecentItem) -> Void
    let onShowAllFromSender: (String) -> Void
    /// Shared contact-cache actions for the sender (#10); nil hides
    /// the contact section.
    var contactActions: MailSenderContactActions?
    /// Whether the Mailbox Chat pane is active below this panel.
    var showsMailboxChat = true

    @State private var hoveredRecentItemID: SenderContextRecentItem.ID?
    @State private var hoveredActionID: String?
    @State private var contactSheet: ContactSheet?

    /// The sheet the contact actions present.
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
        ScrollView {
            VStack(alignment: .leading, spacing: BrevSpacing.md) {
                switch state {
                case .idle:
                    idleState
                case .loading(let header):
                    identitySection(
                        displayName: header.from.displayName,
                        contactDisplayName: nil,
                        email: header.from.email
                    )
                    loadingState
                    actionsSection(for: header)
                case .empty(let header):
                    identitySection(
                        displayName: header.from.displayName,
                        contactDisplayName: nil,
                        email: header.from.email
                    )
                    emptyState
                    actionsSection(for: header)
                case .loaded(let header, let snapshot):
                    identitySection(
                        displayName: snapshot.identity.displayName,
                        contactDisplayName: snapshot.identity.contactDisplayName,
                        email: snapshot.identity.email
                    )
                    relationshipSection(snapshot)
                    recentSection(snapshot.recent)
                    actionsSection(for: header)
                case .failed(let header, let message):
                    identitySection(
                        displayName: header.from.displayName,
                        contactDisplayName: nil,
                        email: header.from.email
                    )
                    errorState(message)
                    actionsSection(for: header)
                }
            }
            .padding(BrevSpacing.md)
        }
        .scrollContentBackground(.hidden)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .sheet(item: $contactSheet) { sheet in
            contactSheetContent(sheet)
        }
        .task(id: state.header?.id) {
            guard let header = state.header else { return }
            await contactActions?.resolve(email: header.from.email)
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
                        if let header = state.header {
                            Task {
                                await actions.resolve(email: header.from.email)
                            }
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
                        if let header = state.header {
                            Task {
                                await contactActions?.resolve(
                                    email: header.from.email
                                )
                            }
                        }
                    }
                )
            }
        }
    }

    private var idleState: some View {
        ContentUnavailableView {
            Label(MailContextColumnVisibility.idleTitle, systemImage: "mail.stack")
                .foregroundStyle(theme.textPrimary.color)
        } description: {
            if showsMailboxChat {
                Text("Select a message to see sender details. Mailbox chat below works without one.", bundle: .module)
                    .foregroundStyle(theme.textSecondary.color)
            } else {
                Text("Select a message to see sender details.", bundle: .module)
                    .foregroundStyle(theme.textSecondary.color)
            }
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

    private func identitySection(
        displayName: String,
        contactDisplayName: String?,
        email: String
    ) -> some View {
        HStack(alignment: .center, spacing: BrevSpacing.md) {
            BrevAvatarView(
                email: email,
                displayName: contactDisplayName ?? displayName,
                size: 40
            )

            VStack(alignment: .leading, spacing: 2) {
                Text(contactDisplayName ?? displayName)
                    .brevFont(.headline)
                    .foregroundStyle(theme.textPrimary.color)
                    .lineLimit(1)

                if let contactDisplayName,
                   contactDisplayName != displayName {
                    Text(displayName)
                        .brevFont(.caption)
                        .foregroundStyle(theme.textSecondary.color)
                        .lineLimit(1)
                }

                Text(email)
                    .brevFont(.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .lineLimit(1)
                    .textSelection(.enabled)
            }

            Spacer(minLength: 0)
        }
    }

    /// What Brev knows about this sender, as aligned label/value rows.
    ///
    /// These were three grey sentences ("5 cached messages", "First seen …"),
    /// which scanned as a paragraph of status text rather than as facts. Get
    /// Info and Xcode's inspectors both put the label in secondary text on a
    /// shared leading edge and the value in primary text beside it, so the
    /// values line up and the eye can run down them.
    private func relationshipSection(_ snapshot: SenderContextSnapshot) -> some View {
        let rows = relationshipRows(for: snapshot)
        return Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: BrevSpacing.md, verticalSpacing: BrevSpacing.xs) {
            ForEach(rows, id: \.label) { row in
                GridRow {
                    Text(row.label)
                        .foregroundStyle(theme.textSecondary.color)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    Text(row.value)
                        .foregroundStyle(theme.textPrimary.color)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .brevFont(.caption)
                .accessibilityElement(children: .combine)
            }
        }
    }

    /// Recent mail from this sender.
    ///
    /// No rule between rows. A hairline per row turned a three-item list into
    /// four horizontal lines in a column barely wider than the text; macOS lists
    /// in an inspector separate rows with spacing and a hover highlight, and
    /// keep rules for boundaries between panels. The highlight is what tells you
    /// the row is a target, so it replaces both the rule and the permanent open
    /// glyph — that glyph, repeated once per row, only restated what clicking
    /// the row already does.
    private func recentSection(_ recent: [SenderContextRecentItem]) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
            MailContextSectionHeader(title: String(localized: "Recent mail", bundle: .module))
                .padding(.bottom, BrevSpacing.xxs)

            ForEach(recent) { item in
                let isHovered = hoveredRecentItemID == item.id
                Button {
                    onOpenMessage(item)
                } label: {
                    HStack(alignment: .top, spacing: BrevSpacing.sm) {
                        VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                            Text(item.subject)
                                .brevFont(.subheadline)
                                .foregroundStyle(theme.textPrimary.color)
                                .multilineTextAlignment(.leading)
                                .lineLimit(2)
                                .fixedSize(horizontal: false, vertical: true)
                            HStack(spacing: BrevSpacing.xs) {
                                Text(formattedDate(item.date))
                                if let folderName = item.folderName {
                                    Text(verbatim: "•")
                                    Text(folderName)
                                }
                            }
                            .brevFont(.caption)
                            .foregroundStyle(theme.textSecondary.color)
                            .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .layoutPriority(1)

                        Image(systemName: "arrow.up.right.square")
                            .brevFont(.caption)
                            .foregroundStyle(theme.textTertiary.color)
                            .opacity(isHovered ? 1 : 0)
                    }
                    .padding(.vertical, BrevSpacing.xs)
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
                .onHover { isHovering in
                    hoveredRecentItemID = isHovering ? item.id : nil
                }
                .accessibilityHint(String(localized: "Opens this message.", bundle: .module))
            }
        }
    }

    private func actionsSection(for header: MessageHeader) -> some View {
        // Reply, Reply All, and Forward already live in the reader toolbar
        // directly above; repeating them here as prominent bordered pills
        // cluttered the inspector. Keep only sender-scoped rows styled calmly
        // to match `recentSection`.
        VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
            inspectorActionRow(
                id: "show-all",
                title: String(localized: "Show all from sender", bundle: .module),
                systemImage: "magnifyingglass"
            ) {
                onShowAllFromSender(header.from.email)
            }

            contactActionRow(for: header)
        }
    }

    private func inspectorActionRow(
        id: String,
        title: String,
        systemImage: String,
        action: @escaping () -> Void
    ) -> some View {
        let isHovered = hoveredActionID == id
        return Button(action: action) {
            HStack(spacing: BrevSpacing.sm) {
                Image(systemName: systemImage)
                    .brevFont(.caption)
                    .foregroundStyle(theme.textSecondary.color)
                    .frame(width: 16, alignment: .center)
                Text(title)
                    .brevFont(.caption)
                    .foregroundStyle(theme.textPrimary.color)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.vertical, BrevSpacing.xs)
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
        .padding(.horizontal, -BrevSpacing.sm)
        .onHover { isHovering in
            hoveredActionID = isHovering ? id : nil
        }
    }

    /// Open Contact / Add to Contacts for the sender (#10). Hidden
    /// while resolving or when the session has no contacts sources.
    @ViewBuilder
    private func contactActionRow(for header: MessageHeader) -> some View {
        if let actions = contactActions, actions.isAvailable {
            switch actions.state {
            case .existing(let contact):
                inspectorActionRow(
                    id: "open-contact",
                    title: String(localized: "Open Contact", bundle: .module),
                    systemImage: "person.crop.circle"
                ) {
                    contactSheet = .detail(contact)
                }
            case .missing where actions.canAdd:
                inspectorActionRow(
                    id: "add-contact",
                    title: String(localized: "Add to Contacts", bundle: .module),
                    systemImage: "person.crop.circle.badge.plus"
                ) {
                    contactSheet = .create(
                        actions.draftForNewContact(
                            email: header.from.email,
                            displayName: header.from.name
                        )
                    )
                }
            case .resolving, .missing, .unavailable:
                EmptyView()
            }
        }
    }

    private func relationshipRows(for snapshot: SenderContextSnapshot) -> [RelationshipRow] {
        var rows: [RelationshipRow] = []

        if let messageCount = snapshot.messageCount {
            rows.append(
                RelationshipRow(
                    label: String(localized: "Cached", bundle: .module),
                    value: String(localized: "\(messageCount) messages", bundle: .module)
                )
            )
        }
        if let firstSeen = snapshot.firstSeen {
            rows.append(
                RelationshipRow(
                    label: String(localized: "First seen", bundle: .module),
                    value: formattedDate(firstSeen)
                )
            )
        }
        if let lastSeen = snapshot.lastSeen {
            rows.append(
                RelationshipRow(
                    label: String(localized: "Last seen", bundle: .module),
                    value: formattedDate(lastSeen)
                )
            )
        }

        return rows
    }

    /// One labelled fact about the sender.
    private struct RelationshipRow {
        let label: String
        let value: String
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
