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
import QuickLook
import SwiftUI

#if os(iOS)
/// Aligns the iOS thread-card trailing metadata cluster (timestamp, collapse
/// chevron, and optional HTML-mode overflow button) onto one vertical center
/// line regardless of Dynamic Type size or whether the card is expanded.
private extension VerticalAlignment {
    private enum ThreadCardHeaderMetadataAlignment: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat {
            context[VerticalAlignment.center]
        }
    }

    static let threadCardHeaderMetadata = VerticalAlignment(ThreadCardHeaderMetadataAlignment.self)
}

enum ThreadCardHeaderControlKey: Hashable, Sendable {
    case toggleButton
    case timestamp
    case chevron
    case overflowButton
}

struct ThreadCardHeaderControlFramesKey: PreferenceKey {
    static let coordinateSpaceName = "BrevThreadCardHeaderChrome"
    static let defaultValue: [ThreadCardHeaderControlKey: CGRect] = [:]

    static func reduce(
        value: inout [ThreadCardHeaderControlKey: CGRect],
        nextValue: () -> [ThreadCardHeaderControlKey: CGRect]
    ) {
        value.merge(nextValue()) { _, new in new }
    }
}

private extension View {
    func trackThreadCardHeaderControl(_ key: ThreadCardHeaderControlKey) -> some View {
        background(
            GeometryReader { proxy in
                Color.clear.preference(
                    key: ThreadCardHeaderControlFramesKey.self,
                    value: [key: proxy.frame(in: .named(ThreadCardHeaderControlFramesKey.coordinateSpaceName))]
                )
            }
        )
    }
}
#endif

/// Mounts `MessageAttachmentController` lazily only on expanded cards that actually
/// list non-inline attachments, avoiding `O(N)` idle `ObservableObject` allocations
/// across collapsed cards in 50+ message mega-threads.
private struct ThreadCardAttachmentsHost: View {
    let attachments: [Attachment]
    let context: MessageAttachmentController.Context

    @StateObject private var attachmentController = MessageAttachmentController()

    var body: some View {
        MessageAttachmentsSection(
            attachments: attachments,
            controller: attachmentController,
            context: context,
            driveAvailable: false
        )
        .quickLookPreview($attachmentController.quickLookURL)
    }
}

/// One expandable card in a `ThreadConversationView` conversation stack.
///
/// Body is loaded lazily on first expansion and cached for the view's lifetime.
/// Tapping the collapsed header toggles expansion by calling `onToggle`.
struct ThreadMessageCard: View {
    @AppStorage(MailboxViewPreferenceKey.listDensity) private var interfaceDensityRaw = MailboxListDensity.platformDefault
        .rawValue
    @Environment(\.brevTheme) private var theme
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.trustedSenderEvaluator) private var trustedSenderEvaluator
    @Environment(ReaderTranslationSelection.self) private var translation: ReaderTranslationSelection?

    let header: MessageHeader
    let isExpanded: Bool
    let isSelected: Bool
    let backend: any MailBackend
    let sourceID: MailSourceID?
    let showsAvatar: Bool
    let showsPerCardDisplayMenu: Bool
    let isWorkBlocked: Bool
    let dateTextOverride: String?
    /// Your own note on this message, and what opens it for editing.
    let note: LocalMessageNote?
    let onEditNote: (() -> Void)?
    /// Whether the reader still shows the conversation of this card.
    let isInReader: @MainActor () -> Bool
    let onBodyLoaded: ((MessageHeader.ID, RenderedBody) -> Void)?
    let onToggle: () -> Void

    @State private var renderedBody: RenderedBody?
    @State private var renderedBodyRevision = 0
    @State private var renderedHTML: AttributedString?
    @State private var nativeHTMLImportGeneration = 0
    @State private var nativeHTMLImportRefreshPending = false
    @State private var bodyLoadID: UUID?
    @State private var reloadAttempt = 0
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var parsedInvite: ICSParser.ParsedEvent?
    @State private var calendarInviteEvent: CalendarEvent?
    @State private var inviteLoadErrorMessage: String?
    @State private var loadedInviteMessageID: MessageHeader.ID?
    @State private var calendarResponse: CalendarInviteLocalResponse?
    @State private var inviteResponseConfirmation: MailRootStatus?
    @State private var inviteResponseErrorMessage: String?
    @State private var failedInviteResponse: AttendeeState?
    @State private var activeInviteResponseRequest: CalendarInviteResponseRequest?
    @State private var isRespondingToInvite = false
    /// brev://event link to the synced copy of the parsed invite (#10);
    /// nil while unresolved or when no calendar source cached it.
    @State private var inviteEventDeepLink: URL?
    /// The message the deep-link lookup ran for — stale results for a
    /// recycled cell are dropped.
    @State private var inviteDeepLinkMessageID: MessageHeader.ID?
    @State private var showRemoteContent = false
    @State private var remoteContentPolicy = RemoteContentPolicy.load()
    @State private var htmlRenderingModeOverride: HTMLBodyRenderingMode?
    @State private var htmlRenderingModeOverrideMessageID: MessageHeader.ID?
    @State private var inlineCIDResolvedMessageID: MessageHeader.ID?
    @State private var pendingSuspiciousLink: MessageSecurityLinkWarning?
    @State private var htmlWebViewStore: HTMLBodyWebViewStore?
    @State private var isWebViewDemoted = false
    @ScaledMetric(relativeTo: .body) private var scaledBodyMetric: CGFloat = 100
    /// Shared per-conversation pool: bounds how many WebKit renderers a fully
    /// expanded thread keeps warm and how many body/CID fetches run at once.
    private let renderPool: ThreadConversationRenderPool
    private let webViewStoreRecycler: ThreadWebViewStoreRecycler?

    @AppStorage(MailboxViewPreferenceKey.useRichRenderer) private var useRichRenderer = true
    @AppStorage(MailboxViewPreferenceKey.allowRemoteContent) private var allowRemoteContentDefault = false
    @AppStorage(MailboxViewPreferenceKey.allowRemoteContentForTrustedSenders)
    private var allowRemoteContentForTrustedSenders = false
    @AppStorage(MessageTrackingPixelPreference.storageKey)
    private var stripTrackingPixels = MessageTrackingPixelPreference.enabledByDefault
    @SectionFontFamily(.reader) private var mailboxFontFamily
    @AppStorage(MailboxViewPreferenceKey.textSize) private var textSizeRaw = MailboxTextSize.medium.rawValue

    private let bodyRenderer = BodyRenderer()
    private static let bodyLoadTimeoutNanoseconds: UInt64 = 15_000_000_000
    /// Shared-calendar RSVP reconciliation (#10); nil leaves the
    /// mail-only confirmation unchanged.
    private let inviteReconciler: CalendarInviteReconciler?

    private var denseChromeDynamicTypeRange: PartialRangeThrough<DynamicTypeSize> {
        MailDenseChromeDynamicType.compactRange
    }

    init(
        header: MessageHeader,
        isExpanded: Bool,
        isSelected: Bool = false,
        backend: any MailBackend,
        sourceID: MailSourceID?,
        showsAvatar: Bool = true,
        showsPerCardDisplayMenu: Bool = true,
        isWorkBlocked: Bool = false,
        dateTextOverride: String? = nil,
        initialRenderedBody: RenderedBody? = nil,
        renderPool: ThreadConversationRenderPool? = nil,
        webViewStoreRecycler: ThreadWebViewStoreRecycler? = nil,
        inviteReconciler: CalendarInviteReconciler? = nil,
        note: LocalMessageNote? = nil,
        onEditNote: (() -> Void)? = nil,
        isInReader: @escaping @MainActor () -> Bool = { true },
        onBodyLoaded: ((MessageHeader.ID, RenderedBody) -> Void)? = nil,
        onToggle: @escaping () -> Void
    ) {
        self.header = header
        self.isExpanded = isExpanded
        self.isSelected = isSelected
        self.backend = backend
        self.sourceID = sourceID
        self.showsAvatar = showsAvatar
        self.showsPerCardDisplayMenu = showsPerCardDisplayMenu
        self.isWorkBlocked = isWorkBlocked
        self.dateTextOverride = dateTextOverride
        self.note = note
        self.onEditNote = onEditNote
        self.isInReader = isInReader
        self.onBodyLoaded = onBodyLoaded
        self.onToggle = onToggle
        self.inviteReconciler = inviteReconciler
        let renderPool = renderPool ?? ThreadConversationRenderPool()
        self.renderPool = renderPool
        self.webViewStoreRecycler = webViewStoreRecycler
        _renderedBody = State(initialValue: initialRenderedBody ?? renderPool.cachedRenderedBody(for: header.id))
        // Never check out from `webViewStoreRecycler` inside `init` because
        // SwiftUI reconstructs view structs on parent redraws while keeping
        // existing `@State`. Checkout runs exclusively in `.onAppear` and
        // the expansion task when `htmlWebViewStore == nil`.
        _htmlWebViewStore = State(initialValue: nil)
    }

    private var interfaceDensity: MailboxListDensity {
        MailboxListDensity(rawValue: interfaceDensityRaw) ?? .comfortable
    }

    #if os(macOS)
    private var headerLayoutAlignment: VerticalAlignment { .firstTextBaseline }
    private var headerLayoutSpacing: CGFloat { BrevSpacing.sm }
    /// Lines the message up with the sender's name above it.
    private var bodyLeadingInset: CGFloat {
        showsAvatar ? Self.desktopAvatarSize + 2 * BrevSpacing.md : BrevSpacing.md
    }
    #else
    private var headerLayoutAlignment: VerticalAlignment { .threadCardHeaderMetadata }
    private var headerLayoutSpacing: CGFloat { 0 }

    private var showsOverflowMenu: Bool {
        showsPerCardDisplayMenu && isExpanded && renderedBody?.html?.isEmpty == false
    }
    #endif

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: headerLayoutAlignment, spacing: headerLayoutSpacing) {
                Button(action: onToggle) {
                    cardHeader
                    #if os(macOS)
                    .dynamicTypeSize(denseChromeDynamicTypeRange)
                    #endif
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                #if os(iOS)
                    .trackThreadCardHeaderControl(.toggleButton)
                #endif
                    .modifier(ThreadCardHeaderAffordance(isExpanded: isExpanded))
                    .accessibilityLabel(headerAccessibilityLabel)
                    .accessibilityValue(isExpanded ? String(localized: "Expanded message", bundle: .module) : String(
                        localized: "Collapsed message",
                        bundle: .module
                    ))
                if showsPerCardDisplayMenu, isExpanded, renderedBody?.html?.isEmpty == false {
                    Menu {
                        Button(htmlRenderingMode.toggleAccessibilityLabel) { toggleHTMLRenderingMode() }
                    } label: {
                        Image(systemName: "ellipsis")
                        #if os(iOS)
                            .brevFont(.footnote)
                            .foregroundStyle(theme.textTertiary.color)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                        #else
                            .foregroundStyle(theme.textSecondary.color)
                            .frame(width: 24, height: 28)
                        #endif
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .help(String(localized: "Message display", bundle: .module))
                    .accessibilityLabel(String(localized: "Message display", bundle: .module))
                    #if os(iOS)
                        .alignmentGuide(.threadCardHeaderMetadata) { $0[VerticalAlignment.center] }
                        .trackThreadCardHeaderControl(.overflowButton)
                    #else
                        .padding(.trailing, BrevSpacing.md)
                    #endif
                }
            }
            #if os(iOS)
            .coordinateSpace(name: ThreadCardHeaderControlFramesKey.coordinateSpaceName)
            #endif

            if isExpanded {
                cardBody
                #if os(iOS)
                // The avatar belongs to the header. Keep the whole column for the message.
                .padding(.horizontal, BrevSpacing.xs)
                #else
                .padding(.leading, bodyLeadingInset)
                .padding(.trailing, BrevSpacing.lg)
                #endif
                .padding(.bottom, interfaceDensity.desktopSpacing(BrevSpacing.lg))
                .padding(.top, BrevSpacing.xxs)
            }
        }
        .overlay(alignment: .top) {
            Rectangle().fill(theme.textPrimary.color.opacity(0.10)).frame(height: 0.5)
        }
        .padding(.horizontal, BrevSpacing.md)
        .padding(.vertical, interfaceDensity.desktopSpacing(BrevSpacing.xs))
        .task(id: isExpanded ? reloadAttempt : nil) {
            guard isExpanded else {
                releaseOwnedWebViewStore()
                return
            }
            if renderedBody == nil, let cached = renderPool.cachedRenderedBody(for: header.id) {
                renderedBody = cached
            }
            acquireWebViewStoreIfNeeded()
            syncRemoteContentPolicyFromDefaults()
            if renderedBody == nil {
                await loadBody()
            } else {
                await updateDerivedBodyState()
            }
        }
        .onDisappear {
            releaseOwnedWebViewStore()
        }
        .onAppear {
            if isExpanded {
                if renderedBody == nil, let cached = renderPool.cachedRenderedBody(for: header.id) {
                    renderedBody = cached
                }
                acquireWebViewStoreIfNeeded()
            }
            syncRemoteContentPolicyFromDefaults()
        }
        .onReceive(NotificationCenter.default.publisher(for: RemoteContentPolicy.didChangeNotification)
            .receive(on: DispatchQueue.main)) { _ in
                syncRemoteContentPolicyFromDefaults()
        }
        .onChange(of: stripTrackingPixels) { _, _ in
            refreshNativeHTMLImportIfNeeded()
        }
        .onChange(of: useRichRenderer) { _, _ in
            refreshNativeHTMLImportIfNeeded()
        }
        .onChange(of: allowRemoteContentDefault) { _, _ in
            refreshNativeHTMLImportIfNeeded()
        }
        .onChange(of: allowRemoteContentForTrustedSenders) { _, _ in
            refreshNativeHTMLImportIfNeeded()
        }
        .onChange(of: trustedSenderEvaluator) { _, _ in
            refreshNativeHTMLImportIfNeeded()
        }
        .alert(
            pendingSuspiciousLink?.confirmationTitle ?? String(localized: "Open suspicious link?", bundle: .module),
            isPresented: Binding(
                get: { pendingSuspiciousLink != nil },
                set: { if !$0 { pendingSuspiciousLink = nil } }
            ),
            presenting: pendingSuspiciousLink
        ) { warning in
            Button(warning.openButtonTitle) {
                pendingSuspiciousLink = nil
                openURL(warning.url)
            }
            Button(String(localized: "Cancel", bundle: .module), role: .cancel) { pendingSuspiciousLink = nil }
        } message: { warning in
            Text(warning.confirmationMessage)
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// Routes a tapped link through the same phishing/deceptive-link check the
    /// single-message reader uses: a flagged link prompts for confirmation
    /// instead of opening directly.
    private func handleLink(_ url: URL, bodyHTML: String) {
        guard MessageLinkSchemePolicy.isDirectlyOpenable(url) else { return }
        let analysis: MessageSecurityAnalysis
        if let renderedBody {
            analysis = MessageSecurityWarningPolicy.analyze(
                header: header,
                precomputedLinkWarnings: renderedBody.htmlAnalysis.linkWarnings,
                replyTo: header.replyTo
            )
        } else {
            analysis = MessageSecurityWarningPolicy.analyze(
                header: header,
                bodyHTML: bodyHTML,
                replyTo: header.replyTo
            )
        }
        if let warning = analysis.warning(for: url) {
            pendingSuspiciousLink = warning
        } else {
            openURL(url)
        }
    }

    /// One VoiceOver phrase for the header button: sender, full date, and the
    /// snippet while the card is collapsed.
    private var headerAccessibilityLabel: String {
        let sender = header.from.displayName
        let date = dateTextOverride
            ?? header.date.formatted(date: .abbreviated, time: .shortened)
        let summary = MessageReaderHeaderPresentation.accessibilityLabel(senderName: sender, fullDate: date)
        guard !isExpanded, !header.snippet.isEmpty else { return summary }
        return "\(summary). \(header.snippet)"
    }

    // MARK: - Subviews

    @ViewBuilder
    private var cardHeader: some View {
        #if os(iOS)
        phoneCardHeader
        #else
        desktopCardHeader
        #endif
    }

    #if os(iOS)
    private var phoneCardHeader: some View {
        HStack(alignment: .top, spacing: BrevSpacing.sm) {
            if showsAvatar, !dynamicTypeSize.isAccessibilitySize {
                BrevAvatarView(email: header.from.email, displayName: header.from.name, size: 32)
            }
            VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                // Apple Mail style: the name and trailing metadata cluster
                // (short date + collapse chevron) share one centered baseline;
                // the date drops beneath at accessibility sizes.
                HStack(alignment: .center, spacing: BrevSpacing.xs) {
                    Text(header.from.displayName)
                        .font(mailboxFontFamily.font(
                            size: (mailboxTextSize.listTitlePointSize + 3) * scaledBodyMetric / 100,
                            weight: .semibold
                        ))
                        .foregroundStyle(theme.textPrimary.color)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                    Spacer(minLength: BrevSpacing.xs)
                    HStack(alignment: .center, spacing: BrevSpacing.xs) {
                        if !dynamicTypeSize.isAccessibilitySize {
                            phoneDateText
                                .trackThreadCardHeaderControl(.timestamp)
                        }
                        phoneChevronIndicator
                    }
                    .alignmentGuide(.threadCardHeaderMetadata) { $0[VerticalAlignment.center] }
                }
                if dynamicTypeSize.isAccessibilitySize {
                    phoneDateText
                        .trackThreadCardHeaderControl(.timestamp)
                }
                if isExpanded {
                    // The single-message reader's phone header shows "to …",
                    // never the raw address, which wrapped over two lines here.
                    recipientSummary
                } else {
                    Text(header.snippet)
                        .font(.subheadline)
                        .foregroundStyle(theme.textSecondary.color)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minHeight: 44, alignment: .topLeading)
        // The avatar, the message under it and the subject above share one left edge.
        .padding(.leading, BrevSpacing.xs)
        .padding(.trailing, showsOverflowMenu ? BrevSpacing.xxs : BrevSpacing.xs)
        .padding(.vertical, BrevSpacing.xs)
    }

    private var phoneChevronIndicator: some View {
        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
            .font(.caption.weight(.semibold))
            .foregroundStyle(theme.textTertiary.color)
            .trackThreadCardHeaderControl(.chevron)
            .accessibilityHidden(true)
    }

    /// Short date for the phone card header; an explicit override (previews,
    /// tests) wins so deterministic text stays deterministic.
    private var phoneDateText: some View {
        Text(dateTextOverride ?? MessageReaderHeaderPresentation.shortDate(for: header.date))
            .font(.caption)
            .foregroundStyle(theme.textTertiary.color)
            .lineLimit(1)
            .fixedSize()
    }
    #endif

    /// One size for open and closed messages, so names and text share one edge.
    private static let desktopAvatarSize: CGFloat = 32

    private var desktopCardHeader: some View {
        HStack(alignment: .top, spacing: BrevSpacing.md) {
            if showsAvatar {
                BrevAvatarView(
                    email: header.from.email,
                    displayName: header.from.name,
                    size: Self.desktopAvatarSize
                )
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline) {
                    // Expanded cards share the reader's sender pattern —
                    // display name with the address inline — while collapsed
                    // rows keep the compact name-only line.
                    Group {
                        if isExpanded {
                            // A narrow card drops the address before it cuts the name.
                            ViewThatFits(in: .horizontal) {
                                HStack(alignment: .firstTextBaseline) {
                                    expandedSenderName.layoutPriority(1)
                                    let narrowest = MessageReaderHeaderPresentation.minimumAddressWidth
                                    Text(verbatim: "<\(header.from.email)>")
                                        .truncationMode(.middle)
                                        .help(header.from.email)
                                        .font(mailboxFontFamily.font(size: mailboxTextSize.listDetailPointSize))
                                        .foregroundStyle(theme.textTertiary.color)
                                        .lineLimit(1)
                                        .frame(minWidth: narrowest, idealWidth: narrowest, alignment: .leading)
                                }
                                expandedSenderName.help(header.from.email)
                            }
                        } else {
                            Text(header.from.name ?? header.from.email)
                                .brevFont(.subheadline, desktopSize: 15)
                                .fontWeight(.semibold)
                                .foregroundStyle(theme.textPrimary.color)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    Text(dateTextOverride
                        ?? MessageListDatePresentation.label(for: header.date, showsAbsoluteArrivalTime: true))
                        .brevFont(.callout, desktopSize: 13)
                        .foregroundStyle(theme.textTertiary.color)
                        .lineLimit(1)
                        .fixedSize()
                    #if os(macOS)
                    // Mouse users have no other cue that the header is a control.
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(theme.textSecondary.color)
                    #endif
                }

                if !isExpanded {
                    Text(header.snippet)
                        .brevFont(.callout, desktopSize: 13)
                        .foregroundStyle(theme.textSecondary.color)
                        .lineLimit(1)
                } else {
                    recipientSummary
                }
            }

            #if os(iOS)
            Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                .font(.caption2)
                .foregroundStyle(theme.textTertiary.color)
            #endif
        }
        .padding(.horizontal, BrevSpacing.md)
        .padding(.vertical, interfaceDensity.desktopSpacing(BrevSpacing.sm))
    }

    private var expandedSenderName: some View {
        Text(header.from.displayName)
            .font(mailboxFontFamily.font(size: mailboxTextSize.bodyPointSize + 2, weight: .semibold))
            .foregroundStyle(theme.textPrimary.color)
            .lineLimit(1)
    }

    @ViewBuilder
    private var recipientSummary: some View {
        let toText = MessageDetailPresentation.collapsedRecipientLine(header.to)
        if !toText.isEmpty {
            Text(toText)
            #if os(iOS)
                .font(.subheadline)
            #else
                .font(mailboxFontFamily.font(size: mailboxTextSize.listDetailPointSize))
                .lineLimit(1)
            #endif
                .foregroundStyle(theme.textSecondary.color)
        }
    }

    @ViewBuilder
    private var cardBody: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.md) {
            securitySummary
            SenderWarningBanner(header: header, authenticationResults: renderedBody?.authenticationResults)
            if let note, let onEditNote { MessageNoteCard(note: note, onEdit: onEditNote) }
            inviteContent
            if #available(macOS 15, iOS 18, *), let translation, let renderedBody,
               translation.target == .init(header, sourceID: sourceID, accountID: backend.account.id) {
                ReaderTranslation(subject: header.subject, plainText: renderedBody.plainText, html: renderedBody.html) {
                    translation.target = nil
                }
                .id(renderedBodyRevision)
            } else {
                bodyContent
            }
            attachmentsContent
        }
    }

    @ViewBuilder
    private var attachmentsContent: some View {
        let attachments = ThreadMessageAttachmentListPolicy.listed(
            renderedBody?.attachments ?? [],
            referencedContentIDs: renderedBody?.referencedInlineContentIDs ?? []
        )
        if !attachments.isEmpty {
            ThreadCardAttachmentsHost(
                attachments: attachments,
                context: attachmentContext
            )
        }
    }

    /// What the shared attachment actions need from this card. A card shows one message, so a reply applies to it
    /// until the reader shows another conversation.
    var attachmentContext: MessageAttachmentController.Context {
        let backend = backend
        let sourceID = sourceID
        let messageID = header.id
        let isInReader = isInReader
        return MessageAttachmentController.Context(
            messageID: messageID,
            sourceID: sourceID,
            isWorkBlocked: isWorkBlocked,
            download: { attachment in
                if let sourceID {
                    return try await backend.downloadAttachment(attachment, sourceID: sourceID)
                }
                return try await backend.downloadAttachment(attachment)
            },
            currentSelection: { (sourceID, isInReader() ? messageID : nil) }
        )
    }

    @ViewBuilder
    private var securitySummary: some View {
        if let renderedBody,
           !renderedBody.securityState.summary.isEmpty {
            HStack(spacing: BrevSpacing.xs) {
                Image(systemName: renderedBody.securityState.hasWarning ? "exclamationmark.shield" : "checkmark.shield")
                    .foregroundStyle(
                        renderedBody.securityState.hasWarning
                            ? theme.warning.color
                            : theme.success.color
                    )
                Text(renderedBody.securityState.summary)
                    .brevFont(.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
            .padding(.horizontal, BrevSpacing.sm)
            .padding(.vertical, BrevSpacing.xxs)
            .brevQuietSurface(cornerRadius: BrevRadius.sm)
        }
    }

    @ViewBuilder
    private var bodyContent: some View {
        switch ThreadMessageBodyPresentation.resolve(bodyPresentationContext) {
        case .loading:
            #if os(iOS)
            BrevSkeletonText(lineCount: MessageBodyPlaceholderMetrics.lineCount)
                .padding(.vertical, BrevSpacing.sm)
            #else
            HStack(spacing: BrevSpacing.sm) {
                ProgressView()
                    .controlSize(.small)
                    .tint(theme.accent.color)
                Text("Loading message…", bundle: .module)
                    .brevFont(.footnote)
                    .foregroundStyle(theme.textSecondary.color)
            }
            .dynamicTypeSize(denseChromeDynamicTypeRange)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, BrevSpacing.md)
            #endif

        case .error(let errorMessage):
            MessageDetailStatusView(status: MessageDetailPresentation.bodyLoadErrorStatus(errorMessage)) {
                reloadAttempt &+= 1
            }

        case .plainText(let text):
            PlainReaderBody(text: text, revision: renderedBodyRevision, style: messageBodyStyle)

        case .attributedHTML(let html):
            VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                // Keep the count visible if tracker removal leaves nothing to import.
                MessageTrackerNote(
                    trackerCount: renderedBody?.htmlAnalysis.trackerCount ?? 0,
                    strippingEnabled: stripTrackingPixels
                )
                if let renderedHTML {
                    NativeReaderBody(value: renderedHTML, style: messageBodyStyle)
                        .font(messageBodyFont)
                        .foregroundStyle(theme.textPrimary.color)
                        .textSelection(.enabled)
                        .tint(theme.accent.color)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    ReaderText(ThreadMessageBodyPresentation.htmlFallback(html, plainText: renderedBody?.plainText))
                        .font(messageBodyFont)
                        .foregroundStyle(theme.textSecondary.color)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

        case .remoteBlocked(let text, let isPlainText):
            VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                remoteContentBlockedBanner
                if isPlainText {
                    // The consent banner already separates this compact fallback from the header.
                    PlainReaderBody(text: text, revision: renderedBodyRevision, style: messageBodyStyle, compactSpacing: true)
                } else {
                    ReaderText(text.isEmpty ? String(localized: "(No body)", bundle: .module) : text)
                        .font(messageBodyFont)
                        .foregroundStyle(theme.textSecondary.color)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }

        case .richHTML(let html, let allowRemoteContent, let showsRemoteContentBanner):
            VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                if showsRemoteContentBanner {
                    remoteContentBlockedBanner
                } else if allowRemoteContent {
                    MessageTrackerNote(
                        trackerCount: renderedBody?.htmlAnalysis.trackerCount ?? 0,
                        strippingEnabled: stripTrackingPixels
                    )
                }
                if let htmlWebViewStore {
                    HTMLBodyWebView(
                        store: htmlWebViewStore,
                        html: html,
                        contentIdentity: HTMLBodyContentIdentity(
                            messageID: header.id,
                            revision: renderedBodyRevision,
                            utf8Count: html.utf8.count
                        ),
                        allowRemoteContent: allowRemoteContent,
                        stripTrackingPixels: stripTrackingPixels,
                        fontFamily: mailboxFontFamily,
                        textSize: mailboxTextSize,
                        renderingMode: htmlRenderingMode,
                        onOpenURL: { handleLink($0, bodyHTML: html) },
                        fallbackText: renderedBody?.plainText,
                        initialMeasuredHeight: renderPool.measuredHeight(for: header.id),
                        onMeasuredHeightChange: { height in
                            renderPool.recordMeasuredHeight(height, for: header.id)
                        }
                    )
                } else if isWebViewDemoted {
                    let previewText = ThreadMessageBodyPresentation.htmlFallback(
                        html,
                        plainText: renderedBody?.plainText
                    )
                    PlainReaderBody(
                        text: previewText.isEmpty ? String(localized: "(No body)", bundle: .module) : previewText,
                        revision: renderedBodyRevision,
                        style: messageBodyStyle
                    )
                    .frame(
                        maxWidth: .infinity,
                        minHeight: renderPool.measuredHeight(for: header.id),
                        alignment: .topLeading
                    )
                    .contentShape(Rectangle())
                    .onTapGesture {
                        acquireWebViewStoreIfNeeded()
                    }
                }
            }

        case .htmlFallback(let text):
            ReaderText(text.isEmpty ? String(localized: "(No body)", bundle: .module) : text)
                .font(messageBodyFont)
                .foregroundStyle(theme.textSecondary.color)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)

        case .empty:
            Text("(No body)", bundle: .module)
                .font(messageBodyFont)
                .foregroundStyle(theme.textTertiary.color)
                .frame(maxWidth: .infinity, alignment: .leading)

        case .waiting:
            Color.clear.frame(height: 1)
        }
    }

    private func acquireWebViewStoreIfNeeded() {
        isWebViewDemoted = false
        if htmlWebViewStore == nil {
            htmlWebViewStore = webViewStoreRecycler?.checkout()
                ?? renderPool.checkoutWebViewStore(for: header.id)
        }
        let messageID = header.id
        renderPool.registerActiveWebView(for: messageID) {
            isWebViewDemoted = true
            relinquishWebViewStoreOnly()
        }
    }

    private func relinquishWebViewStoreOnly() {
        guard let store = htmlWebViewStore else { return }
        htmlWebViewStore = nil
        if let webViewStoreRecycler {
            DispatchQueue.main.async {
                webViewStoreRecycler.returnDetachedStore(store)
            }
        } else {
            renderPool.releaseWebViewStore(for: header.id)
            store.releaseWebView()
        }
    }

    /// Relinquishes this card's exclusive `HTMLBodyWebViewStore` reference
    /// before returning it to the recycler so no two cards can ever share a store.
    private func releaseOwnedWebViewStore() {
        isWebViewDemoted = false
        renderPool.unregisterActiveWebView(for: header.id)
        relinquishWebViewStoreOnly()
    }

    private var remoteContentBlockedBanner: some View {
        HStack(spacing: BrevSpacing.xs) {
            Image(systemName: "eye.slash")
            Text("Remote content blocked", bundle: .module)
                .brevFont(.caption)
            Spacer(minLength: BrevSpacing.sm)
            BrevButton(MessageRemoteContentPrivacyPresentation.downloadImagesActionTitle, style: .secondary) {
                showRemoteContent = true
                refreshNativeHTMLImportIfNeeded()
            }
        }
        .foregroundStyle(theme.textSecondary.color)
        .padding(.horizontal, BrevSpacing.sm)
        .padding(.vertical, BrevSpacing.xs)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(theme.bgTertiary.color)
        )
    }

    @ViewBuilder
    private var inviteContent: some View {
        if let presentation = ThreadCalendarInvitePresentation.resolve(
            header: header,
            renderedBody: renderedBody,
            capabilities: backend.capabilities,
            localResponse: calendarResponse
        ) {
            if let calendarInviteEvent {
                ThreadCalendarInviteCard(
                    event: calendarInviteEvent,
                    eventLink: inviteEventDeepLink,
                    presentation: presentation,
                    confirmation: inviteResponseConfirmation,
                    errorMessage: inviteResponseErrorMessage,
                    failedResponse: failedInviteResponse,
                    isResponding: isRespondingToInvite,
                    isBlocked: isWorkBlocked
                ) { response in
                    Task { await respondToInvite(response) }
                } onRetry: { response in
                    Task { await respondToInvite(response) }
                } onDismissConfirmation: {
                    inviteResponseConfirmation = nil
                }
            } else if let inviteLoadErrorMessage {
                BrevInlineStatus(
                    message: inviteLoadErrorMessage,
                    tone: .warning
                ) {
                    self.inviteLoadErrorMessage = nil
                }
            }
        }
    }

    private var mailboxTextSize: MailboxTextSize {
        MailboxTextSize(rawValue: textSizeRaw) ?? .medium
    }

    private var messageBodyStyle: MessageBodyStyle {
        MessageBodyStyle.resolve(
            theme: theme,
            fontFamily: mailboxFontFamily,
            textSize: mailboxTextSize,
            renderingMode: .original,
            bodyInsetPoints: 0,
            bodyScale: messageBodyScale
        )
    }

    private var messageBodyFont: Font { messageBodyStyle.swiftUIBodyFont }

    private var messageBodyScale: CGFloat {
        #if os(iOS)
        scaledBodyMetric / 100
        #else
        1
        #endif
    }

    private var usesRichHTMLBodyRenderer: Bool {
        // iOS now uses the same sandboxed WKWebView + WKContentRuleList path as
        // macOS, so remote content and trackers are actually blocked (#8/#9).
        // The previous iOS-only NSAttributedString importer fetched remote
        // subresources that the pre-render detector could not fully strip, so it
        // could not honor the remote-content promise in PRIVACY.md. This mirrors
        // MessageDetailView.usesRichHTMLBodyRenderer so the thread card cannot
        // drift back onto the attributed-import path.
        useRichRenderer
    }

    private var htmlRenderingMode: HTMLBodyRenderingMode {
        if htmlRenderingModeOverrideMessageID == header.id,
           let htmlRenderingModeOverride {
            return htmlRenderingModeOverride
        }
        return HTMLBodyRenderingMode.default(for: theme)
    }

    private func toggleHTMLRenderingMode() {
        htmlRenderingModeOverrideMessageID = header.id
        htmlRenderingModeOverride = htmlRenderingMode.toggled
    }

    // MARK: - Body loading

    private func loadBody() async {
        let messageID = header.id
        let requestID = UUID()
        bodyLoadID = requestID
        nativeHTMLImportGeneration &+= 1
        let loadGeneration = nativeHTMLImportGeneration
        nativeHTMLImportRefreshPending = false
        isLoading = true
        errorMessage = nil
        defer { if bodyLoadID == requestID { isLoading = false } }
        do {
            let raw = try await bodyWithReaderTimeout(for: messageID)
            try Task.checkCancellation()
            let rendered = await bodyRenderer.render(raw)
            try Task.checkCancellation()
            guard nativeHTMLImportGeneration == loadGeneration, header.id == messageID else { return }
            // Show the processed body before a slow inline image or invite download.
            // The same enrichment path also handles preloaded and re-expanded cards.
            renderedBody = rendered
            renderedBodyRevision &+= 1
            renderPool.cacheRenderedBody(rendered, for: messageID)
            onBodyLoaded?(messageID, rendered)
            await updateDerivedBodyState()
            while nativeHTMLImportRefreshPending, !Task.isCancelled, bodyLoadID == requestID {
                nativeHTMLImportRefreshPending = false
                await updateDerivedBodyState()
            }
        } catch is CancellationError {
            // Task cancelled — normal during scroll off-screen.
        } catch {
            if !Task.isCancelled, bodyLoadID == requestID { errorMessage = error.localizedDescription }
        }
    }

    private func bodyWithReaderTimeout(for messageID: String) async throws -> MessageBody {
        // Expansion fetches share the conversation's permit budget so
        // "Expand All" cannot fan out into N parallel backend reads.
        // A single main-queue-backed timeout wraps both the permit wait and
        // the backend read without spawning nested detached timeout tasks (#51).
        let interval = MailUIPerformanceDiagnostics.beginInterval("Message Body Backend Fetch")
        defer { MailUIPerformanceDiagnostics.endInterval(interval) }
        do {
            let body = try await MessageBodyLoadTimeoutRace.race(
                timeoutNanoseconds: Self.bodyLoadTimeoutNanoseconds,
                timeoutError: { ThreadMessageBodyLoadTimeoutError() }
            ) {
                try await renderPool.withBodyLoadPermit {
                    if let sourceID {
                        return try await backend.body(for: messageID, sourceID: sourceID)
                    }
                    return try await backend.body(for: messageID)
                }
            }
            MailUIPerformanceDiagnostics.logBodyFetchFinished(
                durationMilliseconds: MailUIPerformanceDiagnostics.durationMilliseconds(since: interval.startedAt)
            )
            return body
        } catch {
            MailUIPerformanceDiagnostics.logBodyFetchFailed(
                error: error,
                durationMilliseconds: MailUIPerformanceDiagnostics.durationMilliseconds(since: interval.startedAt)
            )
            throw error
        }
    }

    private func updateDerivedBodyState() async {
        let request = nextNativeHTMLImportRequest()
        if inlineCIDResolvedMessageID != header.id,
           let currentBody = renderedBody, !currentBody.referencedInlineContentIDs.isEmpty {
            let resolved = await resolvingInlineCIDImages(in: currentBody)
            guard canApplyNativeHTMLImport(request), renderedBody?.html == currentBody.html else { return }
            if resolved.html != currentBody.html {
                renderedBody = resolved
                renderedBodyRevision &+= 1
                renderPool.cacheRenderedBody(resolved, for: header.id)
            }
            inlineCIDResolvedMessageID = header.id
        }
        guard canApplyNativeHTMLImport(request) else { return }
        switch ThreadMessageBodyPresentation.resolve(
            bodyPresentationContext
        ) {
        case .attributedHTML(let html):
            // This path runs with remote content allowed (or none present).
            let importHTML = await MessageHTMLImportPolicy.prepareForReaderImport(
                html,
                stripTrackingPixels: request.stripTrackingPixels
            )
            let importedHTML = await MessageHTMLImporter.importAttributedHTML(
                importHTML
            )
            guard canApplyNativeHTMLImport(request) else { return }
            renderedHTML = importedHTML
        default:
            renderedHTML = nil
        }
        await loadInviteIfNeeded()
    }

    private func nextNativeHTMLImportRequest() -> MessageHTMLImportRequest {
        nativeHTMLImportGeneration &+= 1
        return MessageHTMLImportRequest(
            generation: nativeHTMLImportGeneration,
            messageKey: String(describing: header.id),
            stripTrackingPixels: stripTrackingPixels
        )
    }

    private func canApplyNativeHTMLImport(_ request: MessageHTMLImportRequest) -> Bool {
        !Task.isCancelled && request.matchesCurrent(
            generation: nativeHTMLImportGeneration,
            messageKey: String(describing: header.id),
            stripTrackingPixels: stripTrackingPixels
        )
    }

    private func resolvingInlineCIDImages(in rendered: RenderedBody) async -> RenderedBody {
        let resolvedHTML = await MessageInlineCIDRenderPolicy.rewriteCIDImageSources(
            in: rendered.html,
            attachments: rendered.attachments,
            download: { attachment in
                try await downloadAttachment(attachment)
            }
        )
        guard resolvedHTML != rendered.html else { return rendered }
        return await bodyRenderer.replacingHTML(in: rendered, with: resolvedHTML)
    }

    private func syncRemoteContentPolicyFromDefaults() {
        let updated = RemoteContentPolicy.load()
        guard updated != remoteContentPolicy else { return }
        remoteContentPolicy = updated
        // Clear any earlier per-card override when policy changes externally
        // (for example, revoking an allowance in Settings) so revocation takes
        // effect immediately on already-mounted cards.
        showRemoteContent = false
        refreshNativeHTMLImportIfNeeded()
    }

    private func refreshNativeHTMLImportIfNeeded() {
        guard !usesRichHTMLBodyRenderer, isExpanded, renderedBody != nil else { return }
        if isLoading {
            nativeHTMLImportRefreshPending = true
        } else {
            Task { await updateDerivedBodyState() }
        }
    }

    private var bodyPresentationContext: ThreadMessageBodyPresentation.Context {
        ThreadMessageBodyPresentation.Context(
            isLoading: isLoading,
            errorMessage: errorMessage,
            renderedBody: renderedBody,
            useRichRenderer: usesRichHTMLBodyRenderer,
            allowRemoteContent: allowRemoteContentDefault,
            allowRemoteContentForTrustedSenders: allowRemoteContentForTrustedSenders,
            senderEmail: header.from.email,
            remoteContentPolicy: remoteContentPolicy,
            trustedSenders: trustedSenderEvaluator,
            senderAuthenticationFailed: MessageHeaderAnalyzer.hasSenderAuthenticationFailure(
                in: renderedBody?.authenticationResults
            ),
            showRemoteContent: showRemoteContent
        )
    }

    private func loadInviteIfNeeded() async {
        guard loadedInviteMessageID != header.id else { return }
        loadedInviteMessageID = header.id
        guard let attachment = renderedBody?.attachments.first(where: {
            ThreadCalendarInvitePresentation.isCalendarInviteAttachment($0)
        }) else { return }

        do {
            let data = try await downloadAttachment(attachment)
            guard let raw = String(data: data, encoding: .utf8)
                ?? String(data: data, encoding: .isoLatin1),
                let parsed = ICSParser.parseFirstEvent(from: raw)
            else {
                inviteLoadErrorMessage = MessageDetailPresentation
                    .inviteParseErrorStatus(filename: attachment.name).notice
                parsedInvite = nil
                calendarInviteEvent = nil
                return
            }
            guard let displayEvent = CalendarInviteDisplayEvent.makeCalendarEvent(from: parsed) else {
                inviteLoadErrorMessage = MessageDetailPresentation
                    .inviteParseErrorStatus(filename: attachment.name).notice
                parsedInvite = nil
                calendarInviteEvent = nil
                return
            }
            parsedInvite = parsed
            calendarInviteEvent = displayEvent
            inviteLoadErrorMessage = nil
            await resolveInviteDeepLink(parsed, messageID: header.id)
        } catch is CancellationError {
            // Task cancelled — normal during scroll off-screen.
        } catch {
            inviteLoadErrorMessage = String(localized: "Couldn't load calendar invite", bundle: .module)
            parsedInvite = nil
            calendarInviteEvent = nil
        }
    }

    /// Looks up the synced event behind the invite and builds its
    /// brev://event link (#10). Cache-only; a miss just hides the
    /// "Open in Calendar" action.
    private func resolveInviteDeepLink(
        _ invite: ICSParser.ParsedEvent,
        messageID: MessageHeader.ID
    ) async {
        inviteDeepLinkMessageID = messageID
        inviteEventDeepLink = nil
        guard let reconciler = inviteReconciler,
              let uid = invite.uid,
              let event = await reconciler.cachedEvent(forUID: uid),
              inviteDeepLinkMessageID == messageID else {
            return
        }
        inviteEventDeepLink = PIMDeepLinkPolicy.url(forEventID: event.id)
    }

    private func respondToInvite(_ response: AttendeeState) async {
        guard CalendarInviteResponseStartPolicy.canStartResponse(
            activeRequest: activeInviteResponseRequest,
            isBlocked: isWorkBlocked
        ) else { return }
        guard CalendarInviteReplyRouting.supportsActions(capabilities: backend.capabilities) else { return }

        let request = CalendarInviteResponseRequest(
            messageID: header.id,
            sourceID: sourceID,
            response: response
        )
        activeInviteResponseRequest = request
        isRespondingToInvite = true
        inviteResponseConfirmation = nil
        inviteResponseErrorMessage = nil
        failedInviteResponse = nil
        do {
            let sendResult = try await sendInviteResponse(messageID: header.id, response: response)
            guard canApplyInviteResponse(request) else { return }
            calendarResponse = CalendarInviteLocalResponse(messageID: header.id, response: response)
            if let reconciler = inviteReconciler, let parsedInvite {
                let reconciliation = await reconciler.reconcile(
                    invite: parsedInvite,
                    response: response,
                    accountEmail: backend.account.emailAddress,
                    recipientEmails: (header.to + header.cc).map(\.email)
                )
                inviteResponseConfirmation = CalendarInviteResponsePresentation
                    .confirmationStatus(
                        for: response,
                        sendResult: sendResult,
                        reconciliation: reconciliation
                    )
            } else {
                inviteResponseConfirmation = CalendarInviteResponsePresentation.confirmationStatus(
                    for: response,
                    sendResult: sendResult
                )
            }
            finishInviteResponse(request)
        } catch is CancellationError {
            guard canApplyInviteResponse(request) else { return }
            finishInviteResponse(request)
        } catch {
            guard canApplyInviteResponse(request) else { return }
            failedInviteResponse = response
            inviteResponseErrorMessage = MessageDetailPresentation
                .inviteResponseErrorStatus(for: error)
                .notice
            finishInviteResponse(request)
        }
    }

    private func canApplyInviteResponse(_ request: CalendarInviteResponseRequest) -> Bool {
        CalendarInviteResponsePolicy.canApplyResponse(
            request: request,
            activeRequest: activeInviteResponseRequest,
            currentSourceID: sourceID,
            currentMessageID: header.id
        )
    }

    private func finishInviteResponse(_ request: CalendarInviteResponseRequest) {
        guard activeInviteResponseRequest == request else { return }
        activeInviteResponseRequest = nil
        isRespondingToInvite = false
    }

    private func downloadAttachment(_ attachment: Attachment) async throws -> Data {
        // CID images and invite attachments go through the same permit pool
        // as the body fetch so mass expansion stays inside the fetch budget.
        try await renderPool.withBodyLoadPermit {
            if let sourceID {
                return try await backend.downloadAttachment(attachment, sourceID: sourceID)
            }
            return try await backend.downloadAttachment(attachment)
        }
    }

    private func replyToCalendarInvite(
        messageID: String,
        response: AttendeeState
    ) async throws {
        if let sourceID {
            try await backend.replyToCalendarInvite(
                messageID: messageID,
                response: response,
                sourceID: sourceID
            )
        } else {
            try await backend.replyToCalendarInvite(messageID: messageID, response: response)
        }
    }

    private func sendInviteResponse(messageID: String, response: AttendeeState) async throws -> SendResult? {
        switch CalendarInviteReplyRouting.route(for: backend.capabilities) {
        case .serverSide:
            try await replyToCalendarInvite(messageID: messageID, response: response)
            return nil
        case .clientSideIMIP:
            guard let parsedInvite else {
                throw MailBackendError.backendSpecific(
                    message: String(localized: "Calendar invite is not loaded.", bundle: .module)
                )
            }
            let payload = try CalendarInviteClientReplyComposer.compose(
                event: parsedInvite,
                response: response,
                account: backend.account,
                messageID: messageID
            )
            let attachmentID: String
            if let sourceID {
                attachmentID = try await backend.uploadAttachment(
                    draftID: payload.draft.id,
                    data: payload.attachmentData,
                    filename: payload.filename,
                    mimeType: payload.mimeType,
                    sourceID: sourceID
                )
            } else {
                attachmentID = try await backend.uploadAttachment(
                    draftID: payload.draft.id,
                    data: payload.attachmentData,
                    filename: payload.filename,
                    mimeType: payload.mimeType
                )
            }
            var draft = payload.draft
            draft.attachmentIDs = [attachmentID]
            draft.identityID = await backend.fallbackIdentityID()
            if let sourceID {
                return try await backend.send(draft: draft, sourceID: sourceID)
            } else {
                return try await backend.send(draft: draft)
            }
        case .unsupported:
            throw MailBackendError.notSupported(backend.capabilities)
        }
    }
}

/// Pointer affordance for a thread card header on macOS: a subtle hover
/// background and an expand/collapse tooltip. A no-op on iOS, where there is
/// no pointer and the header keeps its plain look.
private struct ThreadCardHeaderAffordance: ViewModifier {
    let isExpanded: Bool
    #if os(macOS)
    @Environment(\.brevTheme) private var theme
    @State private var isHovered = false
    #endif

    func body(content: Content) -> some View {
        #if os(macOS)
        content
            .background(isHovered ? theme.bgSecondary.color : Color.clear)
            .onHover { isHovered = $0 }
            .help(isExpanded
                ? String(localized: "Collapse message", bundle: .module)
                : String(localized: "Expand message", bundle: .module))
        #else
        content
        #endif
    }
}

private struct ThreadMessageBodyLoadTimeoutError: LocalizedError {
    var errorDescription: String? {
        String(localized: "Message content is taking too long to load. Check the connection and try again.", bundle: .module)
    }
}

private struct ThreadCalendarInviteCard: View {
    var calendarClock = CalendarDisplayClock()
    @Environment(\.brevTheme) private var theme
    @Environment(\.openURL) private var openURL

    let event: CalendarEvent
    /// brev://event link to the synced copy of this invite (#10); nil
    /// hides the Open in Calendar action.
    let eventLink: URL?
    let presentation: ThreadCalendarInvitePresentation
    let confirmation: MailRootStatus?
    let errorMessage: String?
    let failedResponse: AttendeeState?
    let isResponding: Bool
    let isBlocked: Bool
    let onRespond: (AttendeeState) -> Void
    let onRetry: (AttendeeState) -> Void
    let onDismissConfirmation: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            HStack(spacing: BrevSpacing.xs) {
                Image(systemName: "calendar")
                    .foregroundStyle(theme.accent.color)
                Text("Calendar invite", bundle: .module)
                    .brevFont(.caption)
                    .foregroundStyle(theme.textTertiary.color)
                    .textCase(.uppercase)
                Spacer()
                if let responseLabel = presentation.responseLabel {
                    Text(responseLabel)
                        .brevFont(.caption)
                        .foregroundStyle(theme.success.color)
                }
            }

            if !event.title.isEmpty {
                Text(event.title)
                    .brevFont(.headline)
                    .foregroundStyle(theme.textPrimary.color)
            }

            inviteDetailRow(
                symbolName: "clock",
                text: formatEventRange(
                    start: event.start,
                    end: event.end,
                    isAllDay: event.isAllDay
                )
            )

            if let location = event.location, !location.isEmpty {
                inviteDetailRow(symbolName: "mappin.and.ellipse", text: location)
            }

            if let organizer = event.organizer {
                inviteDetailRow(
                    symbolName: "person",
                    text: String(
                        localized: "Organizer: \(organizer.name ?? organizer.email)",
                        bundle: .module
                    )
                )
            }

            if let eventLink {
                Button {
                    openURL(eventLink)
                } label: {
                    Label(
                        String(
                            localized: "Open in Calendar",
                            bundle: .module
                        ),
                        systemImage: "calendar"
                    )
                    .brevFont(.subheadline)
                    .foregroundStyle(theme.accent.color)
                }
                .buttonStyle(.plain)
                .accessibilityHint(
                    String(
                        localized: "Shows the synced event in Brev Calendar",
                        bundle: .module
                    )
                )
            }

            if let unsupportedMessage = presentation.unsupportedMessage {
                BrevInlineStatus(message: unsupportedMessage, tone: .info)
            }

            if let confirmation {
                BrevInlineStatus(
                    message: confirmation.message,
                    tone: Self.inlineStatusTone(for: confirmation.tone),
                    onDismiss: onDismissConfirmation
                )
            }

            if let errorMessage {
                BrevInlineStatus(
                    message: errorMessage,
                    tone: .danger
                )
            }

            if presentation.showsActions {
                HStack(spacing: BrevSpacing.sm) {
                    BrevButton("Accept", style: .primary, bundle: .module) {
                        onRespond(.accepted)
                    }
                    .disabled(isResponding || isBlocked)
                    BrevButton("Maybe", style: .secondary, bundle: .module) {
                        onRespond(.tentative)
                    }
                    .disabled(isResponding || isBlocked)
                    BrevButton("Decline", style: .tertiary, bundle: .module) {
                        onRespond(.declined)
                    }
                    .disabled(isResponding || isBlocked)
                    if isResponding {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
            } else if let failedResponse {
                BrevButton("Try Again", style: .secondary, bundle: .module) {
                    onRetry(failedResponse)
                }
                .disabled(isResponding || isBlocked)
            }
        }
        .padding(BrevSpacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(theme.bgSecondary.color)
        )
    }

    private func inviteDetailRow(symbolName: String, text: String) -> some View {
        HStack(spacing: BrevSpacing.xxs) {
            Image(systemName: symbolName)
                .foregroundStyle(theme.textTertiary.color)
            Text(text)
                .brevFont(.footnote)
                .foregroundStyle(theme.textSecondary.color)
        }
    }

    private func formatEventRange(start: Date, end: Date?, isAllDay: Bool) -> String {
        CalendarEventRangeFormatter.string(
            start: start, end: end, isAllDay: isAllDay, separator: "-", calendar: calendarClock.displayCalendar
        )
    }

    private static func inlineStatusTone(for tone: MailRootStatus.Tone) -> BrevInlineStatusTone {
        switch tone {
        case .info:
            return .info
        case .success:
            return .success
        case .warning:
            return .warning
        case .danger:
            return .danger
        }
    }
}
