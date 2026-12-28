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
import BrevSettings
import BrevThemes
import OSLog
import QuickLook
import SwiftUI
import UniformTypeIdentifiers
#if canImport(AppKit)
import AppKit
#endif
#if canImport(UIKit)
import UIKit
#endif

/// Reading pane for the currently selected message.
///
/// Loads the message header from the in-memory list when available
/// and the body asynchronously from the backend. Prefers HTML when the
/// rich renderer is enabled (Settings → Reading); otherwise falls back
/// to plain text or an attributed HTML import. Theme tokens and mailbox
/// font prefs drive typography via `MessageBodyStyle`.
/// Concrete quick-reply footer passed into `MessageDetailView` and
/// `ThreadConversationView` so SwiftUI's `.safeAreaInset` never wraps
/// `ReaderQuickReplyBar` in `AnyView`.
struct ReaderQuickReplyFooter: View {
    let targetID: MessageHeader.ID
    let bar: ReaderQuickReplyBar

    var body: some View {
        // Preserve bar identity across selection steps so SwiftUI updates the
        // prompt and draft binding in place instead of tearing down the glass
        // container, text field, and buttons on every arrow-key step (#269).
        bar
    }
}

/// Non-observed per-reader memo box so SwiftUI `body` passes reuse security
/// analysis, remote-content inspection, tracker counts, sign-in code lookup,
/// and menu settings without re-scanning full HTML or hitting `UserDefaults` /
/// `JSONDecoder` on every render.
@MainActor
private final class MessageDetailRenderMemo {
    struct SecurityKey: Equatable {
        let headerID: MessageHeader.ID
        let from: Correspondent
        let replyTo: [Correspondent]
        let bodyRevision: Int
        let htmlUTF8Count: Int?
    }

    struct RemoteContentKey: Equatable {
        let bodyRevision: Int
        let htmlUTF8Count: Int
        let senderEmail: String
        let useRichRenderer: Bool
        let allowRemoteContentDefault: Bool
        let allowRemoteContentForTrustedSenders: Bool
        let trustedSenders: TrustedSenderEvaluator
        let authenticationResults: String?
        let loadOnce: Bool
        let policy: RemoteContentPolicy
    }

    struct SignInCodeKey: Equatable {
        let bodyRevision: Int
        let plainTextUTF8Count: Int?
        let headerID: MessageHeader.ID
        let sourceID: MailSourceID?
        let accountID: BrevAccount.ID
        let settingsRevision: Int
    }

    struct OfflineRetentionKey: Equatable {
        let workflowID: SourceMessageID
        let revision: Int
    }

    var security: (key: SecurityKey, value: MessageSecurityAnalysis)?
    var remoteContent: (key: RemoteContentKey, value: MessageRemoteContentRenderState)?
    var signInCodeSettings: (revision: Int, value: SignInCodeSettings)?
    var signInCodeMatch: (key: SignInCodeKey, value: SignInCodeSurfaceMatch?)?
    var workflowState: (data: Data, value: LocalMessageWorkflowState)?
    var followUpIndex: (revision: Int, value: FollowUpReminderIndex)?
    var offlineRetention: (key: OfflineRetentionKey, value: Bool)?
}

public struct MessageDetailView: View {
    private var calendarClock = CalendarDisplayClock()
    private static let bodyLoadTimeoutNanoseconds: UInt64 = 15_000_000_000
    private static let bodyLoadLogger = Logger(
        subsystem: "eu.brevmail.brev",
        category: "MessageBodyLoad"
    )

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.readerCommandAction) private var readerCommandAction
    @Environment(\.brevTheme) private var theme
    @Environment(\.openURL) private var openURL
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.relatedConversationController) private var relatedConversation
    @Environment(\.localMessageWorkflowReaderState) private var injectedWorkflowState
    @Environment(\.openReaderSender) private var openReaderSender
    @Environment(\.readerAskAIAction) private var askAIAction
    @Environment(\.messageReaderReferenceDate) private var referenceDate
    @Environment(\.trustedSenderEvaluator) private var trustedSenderEvaluator
    @Environment(\.mailPaneReaderHingeInsets) private var readerHingeInsets
    private let backend: any MailBackend
    private let sourceID: MailSourceID?
    private let header: MessageHeader?
    private let navigation: MailNavigationState?
    private let allFolders: [Folder]
    private let isMutationWorkBlocked: Bool
    private var areActionsBlocked: Bool { isWorkBlocked || isMutationWorkBlocked }
    private let isWorkBlocked: Bool
    /// Whether Copy/Move to Local Folder may be offered (ADR-0077): the host
    /// scene has a local backend. Reader surfaces resolve actual filing
    /// through the owning command handler, which re-checks against the real local backend.
    private let canFileLocally: Bool
    /// When present, the view is shown in a standalone window and renders an
    /// in-content action bar; destructive actions invoke this to close the window.
    private let closeWindow: (() -> Void)?
    private var composeFromPlaceholder: (() -> Void)?
    /// Shared-calendar RSVP reconciliation (#10); nil keeps the
    /// mail-only confirmation.
    private let inviteReconciler: CalendarInviteReconciler?
    /// Shared contact-cache actions for message participants (#10);
    /// nil leaves the recipient chips read-only.
    private let contactActions: MailSenderContactActions?
    /// The opt-in Google Drive feature (#14); nil hides the
    /// Save-to-Drive attachment action.
    private let driveFeature: GoogleDriveFeature?
    private let readerFooter: AnyView?
    private let quickReplyFooter: ReaderQuickReplyFooter?
    private let preloadedBody: MessageBody?
    private let readReceiptNotificationStore = MessageReadReceiptNotificationStore.shared
    private let bodyRenderer = BodyRenderer()

    @Environment(\.readerWebViewStoreRecycler) private var sharedWebViewStoreRecycler
    @Environment(\.htmlBodyRenderTarget) private var htmlBodyRenderTarget
    @StateObject private var fallbackHtmlWebViewStore = HTMLBodyWebViewStore()
    @State private var recycledHtmlWebViewStore: HTMLBodyWebViewStore?
    private var activeHtmlWebViewStore: HTMLBodyWebViewStore {
        recycledHtmlWebViewStore ?? fallbackHtmlWebViewStore
    }

    @ScaledMetric(relativeTo: .body) private var scaledBodyMetric: CGFloat = 100

    // Refresh menu labels after an in-place retention toggle.
    @State private var offlineRetentionRevision = 0
    @State private var followUpSettingsRevision = 0
    @State private var signInCodeSettingsRevision = 0
    @State private var bodyHTMLAnalysis = ReaderHTMLAnalysis(nil)
    @State private var reloadAttempt = 0
    @State private var detachedTranslation = ReaderTranslationSelection()
    private var translation: ReaderTranslationSelection { navigation?.translation ?? detachedTranslation }
    @State private var messageBodyRevision = 0
    @State private var renderMemo = MessageDetailRenderMemo()
    @State private var messageBody: MessageBody?
    @State private var messageBodySourceID: MailSourceID?
    /// Normalized `cid:` identifiers referenced by the pre-rewrite HTML so
    /// inline CID attachments remain filtered out after `cid:` rewrites to `data:`.
    @State private var inlineCIDReferencedContentIDs: Set<String> = []
    @State private var messageSecurityState: MessageSecurityState = .none
    @State private var renderedHTML: AttributedString?
    @State private var nativeHTMLImportGeneration = 0
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var bodyLoadFallbackNotice: String?
    @State private var needsReloadAfterWorkUnblocks = false
    @State private var activeLoadRequest: MessageDetailLoadRequest?
    @State private var latestBodyLoadRequest: MessageDetailLoadRequest?
    @State private var activeOpenReadRequest: MessageOpenReadRequest?
    @State private var activeInviteResponseRequest: CalendarInviteResponseRequest?
    @State private var postVisibleEnrichmentTask: Task<Void, Never>?
    @State private var readStatus: MessageDetailStatus?
    /// Attachment actions and their state (download, save, preview, the
    /// save-to-Drive staging, the inline error and save toast).
    @StateObject private var attachmentController = MessageAttachmentController()
    @State private var isRecipientsExpanded = false
    @State private var parsedInvite: ICSParser.ParsedEvent?
    @State private var calendarInviteEvent: CalendarEvent?
    @State private var inviteLoadStatus: MessageDetailStatus?
    @State private var showRemoteContent = false
    @State private var remoteContentPolicy = RemoteContentPolicy.load()
    @State private var calendarResponse: CalendarInviteLocalResponse?
    @State private var inviteResponseConfirmation: MailRootStatus?
    @State private var inviteResponseStatus: MessageDetailStatus?
    @State private var failedInviteResponse: AttendeeState?
    @State private var isRespondingToInvite = false
    @State private var pendingListUnsubscribeAction: MessageListUnsubscribeActionPresentation?
    @State private var isShowingListUnsubscribeConfirmation = false
    @State private var receiptResponses = MessageReadReceiptResponses()
    @State private var pendingSuspiciousLink: MessageSecurityLinkWarning?
    @State private var htmlRenderingModeOverride: HTMLBodyRenderingMode?
    @State private var htmlRenderingModeOverrideMessageID: MessageHeader.ID?
    @State private var messageOpenInterval: MailUIPerformanceDiagnostics.Interval?
    @State private var messageOpenMessageID: MessageHeader.ID?
    /// The participant contact sheet: the shared card for a cached
    /// contact, or the shared editor for a new one (#10).
    @State private var participantContactSheet: ParticipantContactSheet?
    #if os(iOS)
    /// iOS share-sheet target for exported files — PDF export and .eml
    /// Save As both land here (#79).
    @State private var exportShareURL: URL?
    #endif

    /// Identifiable sheet payload for participant contact actions.
    private enum ParticipantContactSheet: Identifiable {
        case detail(PIMContact)
        case create(ContactDraft)

        var id: String {
            switch self {
            case .detail(let contact): "detail-\(contact.id)"
            case .create(let draft):
                "create-\(draft.emails.first?.value ?? "new")"
            }
        }
    }

    @AppStorage(MailboxViewPreferenceKey.useRichRenderer) private var useRichRenderer = true
    @AppStorage(MailboxViewPreferenceKey.allowRemoteContent) private var allowRemoteContentDefault = false
    @AppStorage(MailboxViewPreferenceKey.allowRemoteContentForTrustedSenders)
    private var allowRemoteContentForTrustedSenders = false
    @AppStorage(MessageTrackingPixelPreference.storageKey)
    private var stripTrackingPixels = MessageTrackingPixelPreference.enabledByDefault
    @AppStorage(MailboxViewPreferenceKey.showSenderAvatars) private var showSenderAvatars = true
    @SectionFontFamily(.reader) private var mailboxFontFamily
    @AppStorage(MailboxViewPreferenceKey.textSize) private var textSizeRaw = MailboxTextSize.medium.rawValue
    @AppStorage(MailboxViewPreferenceKey.listDensity) private var listDensityRaw = MailboxListDensity.platformDefault.rawValue
    /// Persisted local workflow state (snooze/done/notes) — drives the
    /// consolidated reader menu's toggle titles. Decoded on demand; the menu
    /// is built rarely, so no cache is needed.
    @AppStorage(LocalMessageWorkflowStateStorage.storageKey) private var localWorkflowStateData = Data()

    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.isSideBySideMailReader) private var isSideBySideMailReader
    @Environment(\.readerBarActions) private var readerBarActions
    #endif

    /// Creates a source-owned message reader with capability-driven actions.
    /// - Parameters:
    ///   - sourceID: Account/mailbox identity used for actions and local workflow state.
    ///   - navigation: Owning mailbox navigation, or nil for a standalone reader.
    ///   - isWorkBlocked: Whether the owner currently blocks general message work.
    ///   - isMutationWorkBlocked: Whether the owner currently blocks mutations.
    ///   - canFileLocally: Whether local-folder filing is available in the owning workspace.
    ///   - closeWindow: Closes a window that holds only this message; the reader then brings its own actions.
    public init(
        backend: any MailBackend,
        sourceID: MailSourceID? = nil,
        header: MessageHeader?,
        navigation: MailNavigationState? = nil,
        allFolders: [Folder] = [],
        isWorkBlocked: Bool = false,
        isMutationWorkBlocked: Bool = false,
        canFileLocally: Bool = false,
        closeWindow: (() -> Void)? = nil,
        inviteReconciler: CalendarInviteReconciler? = nil,
        contactActions: MailSenderContactActions? = nil,
        driveFeature: GoogleDriveFeature? = nil,
        readerFooter: AnyView? = nil,
        preloadedBody: MessageBody? = nil
    ) {
        self.backend = backend
        self.sourceID = sourceID
        self.header = header
        self.navigation = navigation
        self.allFolders = allFolders
        self.isWorkBlocked = isWorkBlocked
        self.isMutationWorkBlocked = isMutationWorkBlocked
        self.canFileLocally = canFileLocally
        self.closeWindow = closeWindow
        self.inviteReconciler = inviteReconciler
        self.contactActions = contactActions
        self.driveFeature = driveFeature
        self.readerFooter = readerFooter
        quickReplyFooter = nil
        self.preloadedBody = preloadedBody
        if let preloadedBody, preloadedBody.html == nil, let header, preloadedBody.messageID == header.id {
            _messageBody = State(initialValue: preloadedBody)
            _messageBodySourceID = State(initialValue: readerWorkflowSourceID)
            _inlineCIDReferencedContentIDs = State(
                initialValue: MessageInlineCIDRenderPolicy.referencedContentIDs(in: preloadedBody.html)
            )
        }
    }

    init(
        backend: any MailBackend,
        sourceID: MailSourceID? = nil,
        header: MessageHeader?,
        navigation: MailNavigationState? = nil,
        allFolders: [Folder] = [],
        isWorkBlocked: Bool = false,
        isMutationWorkBlocked: Bool = false,
        canFileLocally: Bool = false,
        closeWindow: (() -> Void)? = nil,
        inviteReconciler: CalendarInviteReconciler? = nil,
        contactActions: MailSenderContactActions? = nil,
        driveFeature: GoogleDriveFeature? = nil,
        quickReplyFooter: ReaderQuickReplyFooter?,
        composeFromPlaceholder: (() -> Void)? = nil,
        preloadedBody: MessageBody? = nil
    ) {
        self.backend = backend
        self.sourceID = sourceID
        self.header = header
        self.navigation = navigation
        self.allFolders = allFolders
        self.isWorkBlocked = isWorkBlocked
        self.isMutationWorkBlocked = isMutationWorkBlocked
        self.canFileLocally = canFileLocally
        self.closeWindow = closeWindow
        self.inviteReconciler = inviteReconciler
        self.contactActions = contactActions
        self.driveFeature = driveFeature
        readerFooter = nil
        self.quickReplyFooter = quickReplyFooter
        self.composeFromPlaceholder = composeFromPlaceholder
        self.preloadedBody = preloadedBody
        if let preloadedBody, preloadedBody.html == nil, let header, preloadedBody.messageID == header.id {
            _messageBody = State(initialValue: preloadedBody)
            _messageBodySourceID = State(initialValue: readerWorkflowSourceID)
            _inlineCIDReferencedContentIDs = State(
                initialValue: MessageInlineCIDRenderPolicy.referencedContentIDs(in: preloadedBody.html)
            )
        }
    }

    public var body: some View {
        // On iPhone the newly visible reader can be built during a size-class
        // change. Resolve the sheets and the observed reader in separate frames.
        MailRenderStage { readerObservedContent }
            .focusedSceneValue(\.mailPrintExportActions, printExportActions)
            .sheet(item: $attachmentController.pendingDriveSave, onDismiss: {
                attachmentController.pendingDriveSave?.payload.clear()
                attachmentController.pendingDriveSave = nil
            }) { pending in
                if let driveFeature {
                    GoogleDriveSaveSheet(
                        accountID: backend.account.id,
                        feature: driveFeature,
                        payload: pending.payload,
                        onSaved: { _ in
                            attachmentController.saveToast = String(
                                localized: "Saved to Google Drive",
                                bundle: .module
                            )
                        },
                        onCancel: {
                            attachmentController.pendingDriveSave = nil
                        },
                        isValid: pending.isValid
                    )
                }
            }
            .confirmationDialog(
                pendingListUnsubscribeAction?.confirmationTitle
                    ?? String(localized: "Confirm unsubscribe", bundle: .module),
                isPresented: $isShowingListUnsubscribeConfirmation,
                titleVisibility: .visible
            ) {
                if let action = pendingListUnsubscribeAction {
                    Button(action.confirmButtonTitle) {
                        confirmListUnsubscribeAction()
                    }
                }
                Button(String(localized: "Cancel", bundle: .module), role: .cancel) {
                    clearPendingListUnsubscribeAction()
                }
            } message: {
                if let action = pendingListUnsubscribeAction {
                    Text(action.confirmationMessage)
                }
            }
            .alert(
                pendingSuspiciousLink?.confirmationTitle ?? String(localized: "Open suspicious link?", bundle: .module),
                isPresented: suspiciousLinkAlertBinding,
                presenting: pendingSuspiciousLink
            ) { warning in
                Button(warning.openButtonTitle) {
                    openConfirmedSuspiciousLink(warning)
                }
                Button(String(localized: "Cancel", bundle: .module), role: .cancel) {
                    clearPendingSuspiciousLink()
                }
            } message: { warning in
                Text(warning.confirmationMessage)
            }
            .quickLookPreview($attachmentController.quickLookURL)
            .brevViewMessageHandoff(header: header, backend: backend)
            .sheet(item: $participantContactSheet) { sheet in
                participantContactSheetContent(sheet)
            }
        #if os(iOS)
            .sheet(isPresented: Binding(
                get: { exportShareURL != nil },
                set: { if !$0 { exportShareURL = nil } }
            )) {
                if let url = exportShareURL {
                    MailShareSheet(activityItems: [url])
                }
            }
        #endif
    }

    @ViewBuilder
    private var readerStageBody: some View {
        if let header {
            #if os(macOS)
            if closeWindow != nil {
                VStack(spacing: 0) {
                    windowActionBar(for: header)
                    messageContent(for: header)
                    detachedReplyButton(for: header)
                }
            } else {
                messageContent(for: header)
            }
            #else
            messageContent(for: header)
            #endif
        } else {
            placeholder
        }
    }

    private var readerLifecycleContent: some View {
        readerStageBody
            .task(id: reloadKey) { [reloadKey] in
                guard !Task.isCancelled, reloadKey == self.reloadKey else { return }
                await reload()
            }
            .onAppear {
                syncRemoteContentPolicyFromDefaults()
                followUpSettingsRevision &+= 1
                offlineRetentionRevision &+= 1
                syncSignInCodeSettingsFromDefaults()
                checkoutAndPrewarmWebViewStoreIfIdle()
            }
            .onDisappear {
                releaseRecycledWebViewStoreOnDisappear()
            }
        #if os(macOS)
            .modifier(ReaderSingleKeyShortcutModifier { key in
                key.performInReader(navigation: navigation, header: header, sourceID: sourceID) { action, target in
                    guard readerCommandAction != nil, readerMenuPresentation(for: target).action(action)?.isEnabled == true,
                          !isReaderActionBlocked(action) else { return false }
                    performReaderMenuAction(action, for: target)
                    return true
                }
            })
        #endif
    }

    private var readerNotificationObservedContent: some View {
        readerLifecycleContent
            .onReceive(NotificationCenter.default.publisher(for: .brevFollowUpDidChange)
                .receive(on: DispatchQueue.main)) { _ in
                    followUpSettingsRevision &+= 1
            }
            .onReceive(NotificationCenter.default.publisher(for: MessageOfflineRetentionOverrideStore.didChangeNotification)
                .receive(on: DispatchQueue.main)) { _ in
                    offlineRetentionRevision &+= 1
            }
            .onReceive(NotificationCenter.default.publisher(for: .brevSignInCodeSettingsDidChange)
                .receive(on: DispatchQueue.main)) { _ in
                    syncSignInCodeSettingsFromDefaults()
            }
            .onReceive(NotificationCenter.default.publisher(for: RemoteContentPolicy.didChangeNotification)
                .receive(on: DispatchQueue.main)) { _ in
                    syncRemoteContentPolicyFromDefaults()
            }
    }

    private var readerPreferenceObservedContent: some View {
        readerNotificationObservedContent
            .onChange(of: stripTrackingPixels) { _, _ in
                refreshRenderedHTMLForCurrentTrackingPreference()
            }
            .onChange(of: useRichRenderer) { _, _ in
                refreshRenderedHTMLForCurrentTrackingPreference()
            }
            .onChange(of: allowRemoteContentDefault) { _, _ in
                refreshRenderedHTMLForCurrentTrackingPreference()
            }
            .onChange(of: allowRemoteContentForTrustedSenders) { _, _ in
                refreshRenderedHTMLForCurrentTrackingPreference()
            }
    }

    private var readerObservedContent: some View {
        readerPreferenceObservedContent
            .onChange(of: trustedSenderEvaluator) { _, _ in
                refreshRenderedHTMLForCurrentTrackingPreference()
            }
            .onChange(of: MessageReloadReadiness.canResume(
                isBlocked: isWorkBlocked, hasPendingReload: needsReloadAfterWorkUnblocks
            )) { _, ready in
                guard ready else { return }
                needsReloadAfterWorkUnblocks = false
                reloadAttempt &+= 1
            }
            .onChange(of: header?.id) { _, _ in
                resetHTMLRenderingModeOverride()
            }
    }

    private func checkoutAndPrewarmWebViewStoreIfIdle() {
        if recycledHtmlWebViewStore == nil, let recycler = sharedWebViewStoreRecycler {
            recycledHtmlWebViewStore = recycler.checkout()
        }
        // Prewarm only when sitting idle as the split-view placeholder; when
        // `header != nil`, `HTMLBodyWebView` is about to load the real message
        // document directly and must not compete with extra cold WebKit launches.
        if header == nil, usesRichHTMLBodyRenderer, htmlBodyRenderTarget == .webView {
            activeHtmlWebViewStore.prewarm()
        }
    }

    private func releaseRecycledWebViewStoreOnDisappear() {
        guard let store = recycledHtmlWebViewStore else { return }
        recycledHtmlWebViewStore = nil
        if let recycler = sharedWebViewStoreRecycler {
            DispatchQueue.main.async {
                recycler.returnDetachedStore(store)
            }
        } else {
            store.releaseWebView()
        }
    }

    private func syncSignInCodeSettingsFromDefaults() {
        let updated = SignInCodeSettings.load(from: .standard)
        guard renderMemo.signInCodeSettings?.value != updated else { return }
        signInCodeSettingsRevision &+= 1
        renderMemo.signInCodeSettings = (signInCodeSettingsRevision, updated)
    }

    private var printExportActions: MailPrintExportActions? {
        guard header != nil else { return nil }
        return MailPrintExportActions(
            isAvailable: !isLoading && errorMessage == nil,
            print: { printCurrentMessage() },
            exportPDF: { exportCurrentMessagePDF() }
        )
    }

    private var suspiciousLinkAlertBinding: Binding<Bool> {
        Binding {
            pendingSuspiciousLink != nil
        } set: { isPresented in
            if !isPresented {
                pendingSuspiciousLink = nil
            }
        }
    }

    @ViewBuilder
    private var placeholder: some View {
        ViewThatFits(in: .vertical) {
            placeholderContent.fixedSize(horizontal: false, vertical: true)
            ScrollView { placeholderContent }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var placeholderContent: some View {
        VStack(spacing: BrevSpacing.lg) {
            WorkspacePlaceholderIcon(symbol: "envelope.open")
            VStack(spacing: BrevSpacing.xs) {
                Text("No message selected", bundle: .module)
                    .brevFont(.headline, desktopSize: 20)
                    .foregroundStyle(theme.textPrimary.color)
                    .accessibilityAddTraits(.isHeader)
                Text("Choose a conversation from the list to read it here.", bundle: .module)
                    .brevFont(.callout, desktopSize: 14)
                    .foregroundStyle(theme.textSecondary.color)
            }
            if let composeFromPlaceholder {
                Button(action: composeFromPlaceholder) {
                    Label {
                        Text("New Message", bundle: .module)
                    } icon: {
                        Image(systemName: "square.and.pencil")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .tint(theme.semanticAccent.color)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 320)
        .padding(BrevSpacing.xl)
    }

    private var mailboxTextSize: MailboxTextSize {
        MailboxTextSize(rawValue: textSizeRaw) ?? .medium
    }

    private var mailboxListDensity: MailboxListDensity {
        MailboxListDensity(rawValue: listDensityRaw) ?? .comfortable
    }

    private var readerLayout: MessageReaderLayout {
        #if os(macOS)
        MessageReaderLayoutPolicy.layout(platform: .macOS, density: mailboxListDensity)
        #else
        return MessageReaderLayoutPolicy.layout(
            platform: isSideBySideMailReader ? .iPhone : MailPanePlatformPolicy
                .iOSPlatform(horizontalSizeClass: horizontalSizeClass),
            density: mailboxListDensity
        )
        #endif
    }

    private func folder(for header: MessageHeader) -> Folder? {
        allFolders.first { $0.id == header.folderID }
    }

    private func htmlRenderingMode(for header: MessageHeader?) -> HTMLBodyRenderingMode {
        guard let header else {
            cancelMessageOpenTiming()
            return HTMLBodyRenderingMode.default(for: theme)
        }
        if htmlRenderingModeOverrideMessageID == header.id,
           let htmlRenderingModeOverride {
            return htmlRenderingModeOverride
        }
        return HTMLBodyRenderingMode.default(for: theme)
    }

    private func toggleHTMLRenderingMode(for header: MessageHeader) {
        let currentMode = htmlRenderingMode(for: header)
        htmlRenderingModeOverrideMessageID = header.id
        htmlRenderingModeOverride = currentMode.toggled
    }

    private func resetHTMLRenderingModeOverride() {
        htmlRenderingModeOverride = nil
        htmlRenderingModeOverrideMessageID = nil
    }

    @MainActor
    private func printCurrentMessage() {
        guard let header else { return }
        #if os(macOS)
        MessagePrintExportRenderer.presentPrintPanel(header: header, body: messageBody)
        #elseif os(iOS)
        MailPrintController.presentPrint(
            messages: [(header, messageBody)],
            jobName: header.subject
        )
        #endif
    }

    @MainActor
    private func exportCurrentMessagePDF() {
        #if os(macOS)
        guard let header else { return }
        let panel = NSSavePanel()
        panel.title = String(localized: "Export Message as PDF", bundle: .module)
        panel.nameFieldStringValue = pdfFilename(for: header)
        panel.allowedContentTypes = [.pdf]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try MessagePrintExportRenderer.exportPDF(header: header, body: messageBody, to: url)
            attachmentController.saveToast = String(localized: "PDF saved", bundle: .module)
        } catch {
            attachmentController.error = MessageDetailInlineStatus(
                message: String(
                    localized: "Couldn't create the PDF. \(error.localizedDescription)",
                    bundle: .module
                ),
                tone: .danger,
                isDismissible: true,
                lineLimit: nil
            )
        }
        #elseif os(iOS)
        guard let header else { return }
        do {
            let url = try MailPrintController.exportPDF(
                messages: [(header, messageBody)],
                fileName: pdfBaseName(for: header)
            )
            exportShareURL = url
        } catch {
            attachmentController.error = MessageDetailInlineStatus(
                message: String(
                    localized: "Couldn't create the PDF. \(error.localizedDescription)",
                    bundle: .module
                ),
                tone: .danger,
                isDismissible: true,
                lineLimit: nil
            )
        }
        #endif
    }

    /// iOS Save As: fetch the raw message bytes, write them to a temp .eml,
    /// and hand the file to the share sheet (#79).
    #if os(iOS)
    private func exportCurrentMessageEML(_ header: MessageHeader) {
        Task {
            do {
                let rawMessageData: Data
                if let sourceID {
                    rawMessageData = try await backend.rawMessageData(
                        for: header.id,
                        sourceID: sourceID
                    )
                } else {
                    rawMessageData = try await backend.rawMessageData(for: header.id)
                }
                exportShareURL = try MessageEMLExport.writeToTemporaryFile(
                    header: header,
                    rawMessageData: rawMessageData
                )
            } catch {
                attachmentController.error = MessageDetailInlineStatus(
                    message: String(localized: "Couldn't export the message. \(error.localizedDescription)", bundle: .module),
                    tone: .danger,
                    isDismissible: true,
                    lineLimit: nil
                )
            }
        }
    }
    #endif

    private func pdfFilename(for header: MessageHeader) -> String {
        pdfBaseName(for: header) + ".pdf"
    }

    private func pdfBaseName(for header: MessageHeader) -> String {
        let fallback = header.subject.isEmpty ? "message" : header.subject
        let invalid = CharacterSet(charactersIn: ":/\\?%*|\"<>")
        return fallback.components(separatedBy: invalid).joined(separator: "_")
    }

    var reloadKey: String {
        let key = "\(sourceKey):\(header?.id ?? "none"):\(reloadAttempt)"
        // Saving can replace a draft's body without changing its ID or snippet.
        // Only the live Drafts reader needs to observe folder refreshes.
        guard preloadedBody == nil, let navigation, let header, folder(for: header)?.role == .drafts else { return key }
        return "\(key):draft:\(navigation.reloadRequestID)"
    }

    private var sourceKey: String {
        guard let sourceID else { return "account:\(backend.account.id)" }
        return "mailbox:\(sourceID.accountID):\(sourceID.mailboxID)"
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
        // could not honor the remote-content promise in PRIVACY.md.
        useRichRenderer
    }

    private var readerHeaderSpacing: CGFloat {
        #if os(macOS)
        mailboxListDensity.desktopSpacing(BrevSpacing.lg)
        #else
        mailboxListDensity.metadataSpacing
        #endif
    }

    #if os(macOS)
    /// How much of the sender's address the header shows.
    private enum SenderAddress { case whole, shortened, hidden }

    /// The sender, the recipients and the date above a single message.
    private func desktopSenderRow(_ header: MessageHeader, address: SenderAddress, date: String) -> some View {
        HStack(spacing: BrevSpacing.sm) {
            if showSenderAvatars {
                BrevAvatarView(
                    email: header.from.email,
                    displayName: header.from.name,
                    size: mailboxListDensity.avatarSize + BrevSpacing.lg
                )
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: BrevSpacing.xs) {
                    Group {
                        if let openReaderSender {
                            Button(header.from.displayName, action: openReaderSender.perform)
                                .buttonStyle(.plain)
                                .help(Text("Show Sender Details", bundle: .module))
                        } else {
                            Text(header.from.displayName)
                        }
                    }
                    .font(mailboxFontFamily.font(size: mailboxTextSize.bodyPointSize + 2, weight: .semibold))
                    .foregroundStyle(theme.textPrimary.color)
                    .lineLimit(1)
                    .layoutPriority(1)
                    if address != .hidden {
                        let narrowest = MessageReaderHeaderPresentation.minimumAddressWidth
                        Text(verbatim: "<\(header.from.email)>")
                            .truncationMode(.middle)
                            .help(header.from.email)
                            .font(mailboxFontFamily.font(size: mailboxTextSize.listDetailPointSize))
                            .foregroundStyle(contrast == .increased ? theme.textPrimary.color : theme.textTertiary
                                .color)
                            .lineLimit(1)
                            .frame(minWidth: narrowest, idealWidth: address == .shortened ? narrowest : nil, alignment: .leading)
                    }
                }
                if !header.to.isEmpty || !header.cc.isEmpty {
                    Button {
                        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.15)) {
                            isRecipientsExpanded.toggle()
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(recipientLine(header.to))
                                .lineLimit(1)
                            Image(systemName: isRecipientsExpanded
                                ? "chevron.up" : "chevron.down")
                                .font(.system(size: 9))
                        }
                        .font(mailboxFontFamily.font(size: mailboxTextSize.listDetailPointSize))
                        .foregroundStyle(contrast == .increased ? theme.textPrimary.color : theme.textTertiary
                            .color)
                    }
                    .buttonStyle(.plain)
                    // A long recipient line never decides which date fits.
                    .frame(minWidth: 0, idealWidth: 0, maxWidth: .infinity, alignment: .leading)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: BrevSpacing.sm) {
                Text(date)
                    .font(mailboxFontFamily.font(size: mailboxTextSize.listDetailPointSize))
                    .foregroundStyle(contrast == .increased ? theme.textPrimary.color : theme.textTertiary.color)
                    .lineLimit(1)
                    .fixedSize()
                    .help(dateLabel)
                    .accessibilityLabel(dateLabel)
                if showsHTMLRenderingToggle(for: header) {
                    let mode = htmlRenderingMode(for: header)
                    Button {
                        toggleHTMLRenderingMode(for: header)
                    } label: {
                        Image(systemName: mode == .dark ? "sun.max" : "moon.stars")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(contrast == .increased ? theme.textPrimary.color : theme.textTertiary
                                .color)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(mode.toggleAccessibilityLabel)
                    .accessibilityLabel(mode.toggleAccessibilityLabel)
                }
            }
        }
    }
    #endif

    // Keep the full message's generic view type out of both branches of the
    // reader, including a first unfold with no selected message.
    private func messageContent(for header: MessageHeader) -> some View {
        MailRenderStage { content(for: header) }
    }

    @ViewBuilder
    private func content(for header: MessageHeader) -> some View {
        let securityAnalysis = messageSecurityAnalysis(for: header)
        ScrollView {
            readerCanvas {
                VStack(alignment: .leading, spacing: BrevSpacing.md) {
                    VStack(alignment: .leading, spacing: readerHeaderSpacing) {
                        #if os(iOS)
                        phoneHeader(for: header)
                        #else
                        Text(header.subject)
                            .font(mailboxFontFamily.font(
                                size: mailboxTextSize.bodyPointSize + 11,
                                weight: .semibold
                            ))
                            .foregroundStyle(theme.textPrimary.color)
                        // With little room the date gets shorter first, then the
                        // address. The sender's name is the last to give way.
                        let shortDate = MessageReaderHeaderPresentation.shortDate(
                            for: header.date, now: referenceDate ?? Date()
                        )
                        ViewThatFits(in: .horizontal) {
                            desktopSenderRow(header, address: .whole, date: dateLabel)
                            desktopSenderRow(header, address: .shortened, date: shortDate)
                            desktopSenderRow(header, address: .hidden, date: shortDate)
                                .help(header.from.email)
                        }
                        if isRecipientsExpanded {
                            recipientDetail(header: header)
                        }
                        #endif
                        labelChipRow(header: header)
                        #if os(iOS)
                        RelatedConversationFootnote()
                        #endif
                    }
                    #if os(macOS)
                    .dynamicTypeSize(MailDenseChromeDynamicType.compactRange)
                    #endif
                    #if os(iOS)
                    // The phone header ends in a hairline above the body.
                    BrevDivider()
                    #endif

                    // No rule between the header and what follows it. The reader's
                    // content column is capped at `maximumContentWidth` while the
                    // window action bar's rule is full-bleed, so the two could
                    // never share an edge — in a detached window they read as two
                    // hairlines that almost line up. Spacing and the subject's own
                    // weight already separate the header.

                    if !messageSecurityState.summary.isEmpty {
                        securityStatusRow
                        BrevDivider()
                    }

                    if securityAnalysis.hasWarnings {
                        messageSecurityWarningSection(securityAnalysis)
                        BrevDivider()
                    }

                    if let readStatus {
                        MessageDetailStatusView(
                            status: readStatus
                        ) {
                            applyOpenReadPolicy(to: header)
                        }
                        BrevDivider()
                    }

                    readReceiptSections(for: header)

                    if let listUnsubscribe = MessageListUnsubscribePresentation.resolve(
                        options: messageBody?.listUnsubscribe
                    ) {
                        listUnsubscribeSection(listUnsubscribe)
                        BrevDivider()
                    }

                    if let event = calendarInviteEvent {
                        inviteSection(event, header: header)
                        BrevDivider()
                    } else if let inviteLoadStatus {
                        MessageDetailStatusView(
                            status: inviteLoadStatus
                        ) {
                            Task { await retryInviteLoad(for: header) }
                        }
                        BrevDivider()
                    }

                    SenderWarningBanner(header: header, authenticationResults: messageBody?.authenticationResults)

                    if let note = note(on: header) {
                        MessageNoteCard(note: note) { performReaderMenuAction(.addNote, for: header) }
                    }

                    if let signInCodeMatch = memoizedSignInCodeMatch(for: header) {
                        SignInCodeReaderCard(match: signInCodeMatch)
                        BrevDivider()
                    }

                    bodyLoadFallbackNoticeBanner

                    displayedBody(for: header)
                        .frame(minHeight: isLoading ? MessageBodyPlaceholderMetrics.loadingHeight : nil, alignment: .topLeading)
                        .transaction { transaction in
                            if reduceMotion { transaction.disablesAnimations = true }
                        }

                    let listedAttachments = MessageAttachmentListPolicy.listed(
                        messageBody?.attachments ?? [],
                        referencedContentIDs: inlineCIDReferencedContentIDs
                    )
                    if !listedAttachments.isEmpty {
                        BrevDivider()
                        MessageAttachmentsSection(
                            attachments: listedAttachments,
                            controller: attachmentController,
                            context: attachmentContext(messageID: header.id),
                            driveAvailable: driveFeature?.isEligible(account: backend.account) == true
                        )
                    }
                }
            }
            .padding(.leading, readerHingeInsets.leading)
            .padding(.trailing, readerHingeInsets.trailing)
        }
        .brevIOSSoftScrollEdge()
        #if os(macOS)
            .scrollClipDisabled()
        #endif
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let quickReplyFooter {
                    quickReplyFooter
                        // The bar already supplies one standard horizontal inset.
                        .padding(.horizontal, readerLayout.contentPadding - BrevSpacing.md)
                        .frame(maxWidth: readerLayout.maximumContentWidth)
                        .padding(.horizontal, readerLayout.outerHorizontalPadding)
                        .frame(maxWidth: .infinity)
                        .padding(.leading, readerHingeInsets.leading)
                        .padding(.trailing, readerHingeInsets.trailing)
                        .background {
                            ReaderQuickReplyBottomFade()
                        }
                } else if let readerFooter {
                    readerFooter
                        .padding(.leading, readerHingeInsets.leading)
                        .padding(.trailing, readerHingeInsets.trailing)
                        .background {
                            ReaderQuickReplyBottomFade()
                        }
                }
            }
            .toolbar {
                #if os(iOS)
                // The single unified reader overflow menu on iOS (both compact
                // and regular widths, #385) — the shared capability-gated
                // inventory (`MessageCommandPresentation.readerOverflowMenu`) plus
                // related mail and the Original toggle, in the order
                // `CompactReaderChromePolicy.overflowSections` defines.
                // `BrevMailRootView.toolbarDetail` delegates the iOS overflow
                // menu here so iPad and unfolded iPhone Duo never stack two
                // "More message actions" buttons.
                if closeWindow != nil {
                    detachedToolbar(for: header)
                }
                if CompactReaderChromePolicy.showsReaderOverflowMenu(platform: .iOS) {
                    ToolbarItem(placement: .primaryAction) {
                        Menu {
                            ForEach(
                                CompactReaderChromePolicy.overflowSections(
                                    hasRelatedMail: relatedConversation != nil,
                                    showsRenderingToggle: showsHTMLRenderingToggle(for: header)
                                ),
                                id: \.self
                            ) { section in
                                switch section {
                                case .relatedMail:
                                    if let relatedConversation {
                                        RelatedConversationReaderMenuSection(controller: relatedConversation)
                                    }
                                case .renderingToggle:
                                    htmlRenderingModeMenuButton(for: header)
                                    Divider()
                                case .messageActions:
                                    readerOverflowMenu(for: header)
                                }
                            }
                        } label: {
                            Label(
                                String(localized: "More message actions", bundle: .module),
                                systemImage: "ellipsis.circle"
                            )
                        }
                        .accessibilityLabel(String(localized: "More message actions", bundle: .module))
                    }
                }
                #endif
                // macOS: Create Task and Move live in the root's reader cluster
                // (`BrevMailRootView.toolbarDetail`), not here — this view's
                // items append after the root's, which put them to the right of
                // the AI Sidebar toggle and outside the cluster's width-based
                // condensation. The context menu below still carries both.
            }
            .contextMenu {
                // Reader-body context menu: deferred inside a leaf view so the
                // consolidated reader inventory is only built when the menu opens (#269).
                DeferredReaderContextMenu {
                    readerMenuButtons(for: header)
                }
            }
            .modifier(MessageDetailLinkOpenURLModifier(
                analysis: securityAnalysis,
                onSuspiciousLink: { pendingSuspiciousLink = $0 }
            ))
    }

    @ViewBuilder
    private func readerCanvas<Content: View>(
        @ViewBuilder content: () -> Content
    ) -> some View {
        let layout = readerLayout
        if layout.usesCardSurface {
            content()
                .padding(layout.contentPadding)
                .frame(maxWidth: layout.maximumContentWidth, alignment: .leading)
                .background(
                    BrevWindowSurfaceBackground(role: .messageContent)
                        .clipShape(RoundedRectangle(cornerRadius: BrevRadius.lg, style: .continuous))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: BrevRadius.lg, style: .continuous)
                        .stroke(theme.border.color, lineWidth: 0.5)
                )
                .padding(.horizontal, layout.outerHorizontalPadding)
                .padding(.vertical, layout.outerVerticalPadding)
                .frame(maxWidth: .infinity, alignment: .top)
        } else {
            content()
                .padding(layout.contentPadding)
                .frame(maxWidth: layout.maximumContentWidth, alignment: .leading)
                .padding(.horizontal, layout.outerHorizontalPadding)
                .padding(.vertical, layout.outerVerticalPadding)
                // #306 slice 4: centre the capped column, like the card surface.
                .frame(maxWidth: .infinity, alignment: .top)
        }
    }

    // MARK: - Consolidated reader menu

    /// Capability-gated reader inventory shared by the iOS overflow menu and
    /// the reader-body context menu. Unsupported actions are omitted, not
    /// disabled — same honesty rule as the row context menu.
    func readerMenuPresentation(for header: MessageHeader) -> MessageContextMenuPresentation {
        let workflowID = SourceMessageID(
            sourceID: readerWorkflowSourceID,
            messageID: header.id
        )
        let state = injectedWorkflowState ?? memoizedLocalWorkflowState()
        let lookup = LocalMessageWorkflowLookup(state: state)
        let candidates = (relatedConversation?.mergedThreadHeaders(loaded: [header]) ?? [header]).map {
            LocalMessageWorkflowCandidate(sourceID: readerWorkflowSourceID, header: $0)
        }
        let projection = LocalMessageWorkflowConversationProjection(candidates: candidates, state: state)
        let moveCandidates = MessageCommandPresentation.moveFolderCandidates(
            from: allFolders,
            currentFolderID: header.folderID
        )
        // Detached windows provide a handoff to a visible command owner;
        // embedded readers use their own root's presentation state.
        let canPresentSheets = closeWindow != nil || navigation?.presentedSheet == nil
        return MessageCommandPresentation.readerMenu(
            for: header,
            isSnoozed: projection.isSnoozed(workflowID, header: header),
            isDone: lookup.isDone(workflowID),
            isKeptOffline: memoizedIsKeptOffline(workflowID),
            hasNote: lookup.note(for: workflowID) != nil,
            canOpenInNewWindow: canOpenReaderInNewWindow,
            canArchive: MailArchiveFolderPolicy.resolve(
                in: allFolders,
                capabilities: backend.capabilities
            ).map { $0.id != header.folderID } ?? false,
            canMove: !moveCandidates.isEmpty,
            canCopyToFolder: !moveCandidates.isEmpty,
            canFileLocally: canFileLocally
                && backend.account.id != LocalMailBackend.accountID,
            junkActionTitle: MessageCommandPresentation.junkActionTitle(
                currentFolder: folder(for: header),
                capabilities: backend.capabilities,
                folders: allFolders
            ),
            canBlockSender: backend.capabilities.contains(.blockSender),
            canDelete: true,
            canCreateTask: canPresentSheets,
            canCreateRule: canPresentSheets,
            canCreateMeeting: canPresentSheets,
            canAddNote: canPresentSheets,
            canFollowUp: canPresentSheets,
            hasFollowUp: memoizedFollowUpReminderIndex()
                .reminder(for: header.id, sourceID: sourceID) != nil,
            // A docked reply holds the one composer (#302).
            canReply: canPresentSheets && !areActionsBlocked && navigation?.inlineReply == nil,
            canPrint: !isLoading && errorMessage == nil,
            canExportPDF: !isLoading && errorMessage == nil,
            canShowProperties: true,
            extendedCapabilities: backend.extendedCapabilities,
            canExportEML: true
        )
    }

    private func note(on header: MessageHeader) -> LocalMessageNote? {
        (injectedWorkflowState ?? memoizedLocalWorkflowState())
            .note(for: SourceMessageID(sourceID: readerWorkflowSourceID, messageID: header.id))
    }

    private func memoizedLocalWorkflowState() -> LocalMessageWorkflowState {
        if let cached = renderMemo.workflowState, cached.data == localWorkflowStateData {
            return cached.value
        }
        let decoded = LocalMessageWorkflowStateStorage.decode(localWorkflowStateData) ?? .defaults
        renderMemo.workflowState = (localWorkflowStateData, decoded)
        return decoded
    }

    private func memoizedFollowUpReminderIndex() -> FollowUpReminderIndex {
        if let cached = renderMemo.followUpIndex, cached.revision == followUpSettingsRevision {
            return cached.value
        }
        let index = FollowUpReminderIndex(settings: FollowUpSettings.load())
        renderMemo.followUpIndex = (followUpSettingsRevision, index)
        return index
    }

    private func memoizedIsKeptOffline(_ workflowID: SourceMessageID) -> Bool {
        let key = MessageDetailRenderMemo.OfflineRetentionKey(
            workflowID: workflowID,
            revision: offlineRetentionRevision
        )
        if let cached = renderMemo.offlineRetention, cached.key == key {
            return cached.value
        }
        let kept = MessageOfflineRetentionOverrideStore().isKeptOffline(workflowID)
        renderMemo.offlineRetention = (key, kept)
        return kept
    }

    private func memoizedSignInCodeMatch(for header: MessageHeader) -> SignInCodeSurfaceMatch? {
        let key = MessageDetailRenderMemo.SignInCodeKey(
            bodyRevision: messageBodyRevision,
            plainTextUTF8Count: messageBody?.plainText?.utf8.count,
            headerID: header.id,
            sourceID: sourceID,
            accountID: backend.account.id,
            settingsRevision: signInCodeSettingsRevision
        )
        if let cached = renderMemo.signInCodeMatch, cached.key == key {
            return cached.value
        }
        let settings: SignInCodeSettings
        if let cachedSettings = renderMemo.signInCodeSettings,
           cachedSettings.revision == signInCodeSettingsRevision {
            settings = cachedSettings.value
        } else {
            let loaded = SignInCodeSettings.load(from: .standard)
            renderMemo.signInCodeSettings = (signInCodeSettingsRevision, loaded)
            settings = loaded
        }
        let match = SignInCodeSurfacePolicy.bodyCode(
            plainText: messageBody?.plainText,
            header: header,
            sourceID: sourceID,
            accountID: backend.account.id,
            settings: settings
        )
        renderMemo.signInCodeMatch = (key, match)
        return match
    }

    /// "Open in New Window" from the reader: honest per platform and surface —
    /// never inside an already-detached window, iPad-only on iOS (a detached
    /// scene exists there), otherwise the main macOS window can spawn one.
    private var canOpenReaderInNewWindow: Bool {
        guard closeWindow == nil else { return false }
        #if os(iOS)
        return MailDetachWindowPolicy.shouldDetach(
            idiom: UIDevice.current.userInterfaceIdiom,
            horizontalSizeClass: horizontalSizeClass
        )
        #else
        return navigation != nil
        #endif
    }

    /// Local workflow state is keyed by the owning source; when the reader was
    /// opened without an explicit source id it falls back to the backend's own
    /// account scope, matching the list rows' `workflowSourceID`.
    private var readerWorkflowSourceID: MailSourceID {
        sourceID ?? MailSourceID(
            accountID: backend.account.id,
            mailboxID: backend.account.id
        )
    }

    @ViewBuilder
    private func readerMenuButtons(for header: MessageHeader) -> some View {
        CopyMessageLinkButton(header: header, accountID: backend.account.id, sourceID: sourceID)
        TranslateMessageButton(
            selection: translation, target: .init(header, sourceID: sourceID, accountID: backend.account.id)
        )
        let menu = readerMenuPresentation(for: header)
        ForEach(menu.sections.indices, id: \.self) { sectionIndex in
            if sectionIndex > 0 {
                Divider()
            }
            ForEach(menu.sections[sectionIndex].actions, id: \.action) { action in
                readerMenuButton(action, for: header)
            }
        }
    }

    #if os(iOS)
    private func readerOverflowMenu(for header: MessageHeader) -> some View {
        ReaderOverflowMenu(menu: MessageCommandPresentation.readerOverflowMenu(
            readerMenuPresentation(for: header), barActions: readerBarActions
        )) { action in
            readerMenuButton(action, for: header)
        } assist: {
            if let askAIAction {
                ReaderAskAIMenuButton(action: askAIAction)
            }
            TranslateMessageButton(
                selection: translation, target: .init(header, sourceID: sourceID, accountID: backend.account.id)
            )
        } extras: {
            CopyMessageLinkButton(header: header, accountID: backend.account.id, sourceID: sourceID)
        }
    }
    #endif

    @ViewBuilder
    private func readerMenuButton(
        _ presentation: MessageContextMenuActionPresentation,
        for header: MessageHeader
    ) -> some View {
        if presentation.role == .destructive {
            Button(role: .destructive) {
                performReaderMenuAction(presentation.action, for: header)
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(!presentation.isEnabled || areActionsBlocked)
        } else {
            Button {
                performReaderMenuAction(presentation.action, for: header)
            } label: {
                Label(presentation.title, systemImage: presentation.symbolName)
            }
            .disabled(!presentation.isEnabled || isReaderActionBlocked(presentation.action))
        }
    }

    /// Mutation-style commands respect the work/mutation blockers; purely
    /// local or presentation actions (sheets, print, window open) do not —
    /// matching how the row menu gates each action.
    private func isReaderActionBlocked(_ action: MessageContextMenuAction) -> Bool {
        switch action {
        case .toggleRead, .toggleFlag, .toggleSnooze, .toggleDone, .archive,
             .move, .copyToFolder, .copyToLocalFolder, .moveToLocalFolder,
             .setJunk, .blockSender, .delete, .downloadOffline, .reply, .replyAll, .forward:
            return areActionsBlocked
        case .openInNewWindow, .select, .pinToTop,
             .print, .exportPDF, .saveAs, .createMeeting, .createTask,
             .createRule, .addNote, .followUp, .properties, .showHeaders,
             .viewSource:
            return false
        }
    }

    /// Print/PDF run locally; other commands go to the owner injected by the
    /// enclosing root or detached window, never to unrelated scenes.
    private func performReaderMenuAction(
        _ action: MessageContextMenuAction,
        for header: MessageHeader
    ) {
        switch action {
        case .downloadOffline:
            _ = ReaderOfflineRetention.handle(
                .init(command: .downloadOffline, header: header, sourceID: readerWorkflowSourceID), backend: backend
            )
            offlineRetentionRevision += 1
        case .print:
            printCurrentMessage()
        case .exportPDF:
            exportCurrentMessagePDF()
        case .saveAs:
            // #79: iOS exports the .eml locally through the share sheet;
            // macOS keeps routing to the root save panel.
            #if os(iOS)
            exportCurrentMessageEML(header)
            #else
            if let command = DetachedMessageCommand(menuAction: action) {
                readerCommandAction?(.init(command: command, header: header, sourceID: sourceID))
            }
            #endif
        default:
            if let command = DetachedMessageCommand(menuAction: action) {
                readerCommandAction?(.init(command: command, header: header, sourceID: sourceID))
            }
        }
    }

    #if os(iOS)
    /// The buttons that the main window shows over its reader. The menu beside them has the rest.
    @ToolbarContentBuilder
    private func detachedToolbar(for header: MessageHeader) -> some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Menu {
                windowActionButton(
                    String(localized: "Reply All", bundle: .module),
                    systemImage: "arrowshape.turn.up.left.2", command: .replyAll, header: header
                )
                windowActionButton(
                    String(localized: "Forward", bundle: .module),
                    systemImage: "arrowshape.turn.up.right", command: .forward, header: header
                )
            } label: {
                Label(String(localized: "Reply", bundle: .module), systemImage: "arrowshape.turn.up.left")
                    .labelStyle(.iconOnly)
            } primaryAction: {
                readerCommandAction?(.init(command: .reply, header: header, sourceID: sourceID))
            }
            .disabled(areActionsBlocked)
        }
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            ToolbarSpacer(.fixed, placement: .primaryAction)
        }
        #endif
        ToolbarItemGroup(placement: .primaryAction) {
            windowActionButton(
                String(localized: "Archive", bundle: .module),
                systemImage: "archivebox", command: .archive, header: header
            )
            windowActionButton(
                String(localized: "Delete", bundle: .module),
                systemImage: "trash", command: .delete, header: header
            )
        }
    }

    private func windowActionButton(
        _ title: String, systemImage: String, command: DetachedMessageCommand, header: MessageHeader
    ) -> some View {
        Button {
            readerCommandAction?(.init(command: command, header: header, sourceID: sourceID))
        } label: {
            Label(title, systemImage: systemImage)
        }
        .disabled(areActionsBlocked)
    }
    #else
    /// The actions of a message in its own window, which has no toolbar.
    private func windowActionBar(for header: MessageHeader) -> some View {
        HStack(spacing: BrevSpacing.xs) {
            windowActionButton(
                String(localized: "Reply", bundle: .module),
                systemImage: "arrowshape.turn.up.left",
                command: .reply,
                header: header
            )
            windowActionButton(
                String(localized: "Reply All", bundle: .module),
                systemImage: "arrowshape.turn.up.left.2",
                command: .replyAll,
                header: header
            )
            windowActionButton(
                String(localized: "Forward", bundle: .module),
                systemImage: "arrowshape.turn.up.right",
                command: .forward,
                header: header
            )

            Rectangle()
                .fill(BrevSeparator.color(for: theme))
                .frame(width: 1, height: 18)
                .padding(.horizontal, BrevSpacing.xs)
                .accessibilityHidden(true)

            windowActionButton(
                String(localized: "Archive", bundle: .module),
                systemImage: "archivebox",
                command: .archive,
                header: header
            )
            windowActionButton(
                String(localized: "Delete", bundle: .module),
                systemImage: "trash",
                command: .delete,
                header: header
            )
            if !allFolders.isEmpty {
                windowActionButton(
                    String(localized: "Move", bundle: .module),
                    systemImage: "folder",
                    command: .move,
                    header: header
                )
            }
            if let junkTitle = MessageCommandPresentation.junkActionTitle(
                currentFolder: folder(for: header),
                capabilities: backend.capabilities,
                folders: allFolders
            ) {
                windowActionButton(
                    junkTitle,
                    systemImage: "exclamationmark.octagon",
                    command: .setJunk,
                    header: header
                )
            }

            Spacer(minLength: BrevSpacing.sm)

            windowActionButton(
                MessageCommandPresentation.flagToggleTitle(for: header),
                systemImage: MessageCommandPresentation.flagToggleSymbolName(for: header),
                command: .toggleFlag,
                header: header
            )
            // Overflow: the full consolidated reader inventory (snooze, done,
            // sheets, save-as, offline retention, …) — same menu the body
            // context menu and iOS toolbar render.
            Menu {
                readerMenuButtons(for: header)
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.system(size: 14))
                    .foregroundStyle(theme.textSecondary.color)
                    .frame(width: 30, height: 24)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .tint(theme.textSecondary.color)
            .accessibilityLabel(String(localized: "More message actions", bundle: .module))
            .help(String(localized: "More message actions", bundle: .module))
        }
        .padding(.horizontal, BrevSpacing.md)
        .padding(.vertical, mailboxListDensity.chromeVerticalPadding)
        .overlay(alignment: .bottom) { BrevDivider() }
    }

    /// Use the detached command owner so a reply cannot accidentally follow the main window selection.
    @ViewBuilder
    private func detachedReplyButton(for header: MessageHeader) -> some View {
        if backend.capabilities.contains(.smtpOAuth),
           let recipient = ComposeReplyResolver.recipients(
               for: header, mode: .sender, accountEmail: backend.account.emailAddress
           ).first {
            let name = (header.replyTo + [header.from]).first {
                $0.email.caseInsensitiveCompare(recipient) == .orderedSame
            }?.displayName ?? recipient
            Button {
                readerCommandAction?(.init(command: .reply, header: header, sourceID: sourceID))
            } label: {
                HStack(spacing: BrevSpacing.md) {
                    Image(systemName: "arrowshape.turn.up.left")
                    Text(String(localized: "Reply to \(name)…", bundle: .module))
                        .lineLimit(1)
                    Spacer()
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                }
                .brevFont(.body)
                .foregroundStyle(theme.textSecondary.color)
                .padding(.horizontal, BrevSpacing.md)
                .frame(minHeight: ReaderQuickReplyLayoutPolicy.sendButtonSize(isTouchPlatform: false))
                .contentShape(Rectangle())
                .brevGlassSurface(cornerRadius: BrevRadius.lg, interactive: true)
            }
            .buttonStyle(.plain)
            .disabled(areActionsBlocked || readerCommandAction == nil)
            .padding(.horizontal, BrevSpacing.md)
            .padding(.vertical, BrevSpacing.sm)
        }
    }

    private func windowActionButton(
        _ title: String,
        systemImage: String,
        command: DetachedMessageCommand,
        header: MessageHeader
    ) -> some View {
        Button {
            readerCommandAction?(.init(command: command, header: header, sourceID: sourceID))
        } label: {
            Image(systemName: systemImage)
                .font(.system(size: 14))
                .foregroundStyle(theme.textSecondary.color)
                .frame(width: 30, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
        .disabled(areActionsBlocked)
    }
    #endif

    private func messageSecurityAnalysis(for header: MessageHeader) -> MessageSecurityAnalysis {
        let key = MessageDetailRenderMemo.SecurityKey(
            headerID: header.id,
            from: header.from,
            replyTo: header.replyTo,
            bodyRevision: messageBodyRevision,
            htmlUTF8Count: messageBody?.html?.utf8.count
        )
        if let cached = renderMemo.security, cached.key == key {
            return cached.value
        }
        let analysis = MessageSecurityWarningPolicy.analyze(
            header: header,
            precomputedLinkWarnings: bodyHTMLAnalysis.linkWarnings,
            replyTo: header.replyTo
        ).withoutDisplayNameWarning
        renderMemo.security = (key, analysis)
        return analysis
    }

    private var securityStatusRow: some View {
        HStack(spacing: BrevSpacing.xs) {
            Image(systemName: messageSecurityState.hasWarning ? "exclamationmark.shield" : "checkmark.shield")
                .foregroundStyle(
                    messageSecurityState.hasWarning
                        ? theme.warning.color
                        : theme.success.color
                )
            Text(messageSecurityState.summary)
                .brevFont(.caption)
                .foregroundStyle(theme.textSecondary.color)
            Spacer(minLength: BrevSpacing.sm)
        }
        .padding(.horizontal, BrevSpacing.sm)
        .padding(.vertical, BrevSpacing.xs)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(theme.bgSecondary.color)
        )
    }

    @ViewBuilder
    private func messageSecurityWarningSection(_ analysis: MessageSecurityAnalysis) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            ForEach(analysis.warnings, id: \.kind) { warning in
                HStack(alignment: .firstTextBaseline, spacing: BrevSpacing.sm) {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(theme.warning.color)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                        Text(warning.title).brevFont(.headline)
                        Text(warning.message)
                            .brevFont(.footnote)
                            .foregroundStyle(theme.textSecondary.color)
                            .textSelection(.enabled)
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func recipientLine(_ recipients: [Correspondent]) -> String {
        MessageDetailPresentation.collapsedRecipientLine(recipients)
    }

    #if os(iOS)
    /// The subject, then avatar, one-line sender with a short date and the
    /// collapsible "to" line. A conversation opens in the same order.
    @ViewBuilder
    private func phoneHeader(for header: MessageHeader) -> some View {
        let scale = scaledBodyMetric / 100
        let isLargeText = dynamicTypeSize.isAccessibilitySize
        let shortDate = MessageReaderHeaderPresentation.shortDate(for: header.date, now: referenceDate ?? Date())
        let hasRecipients = !header.to.isEmpty || !header.cc.isEmpty
        let recipientSummary = recipientLine(header.to.isEmpty ? header.cc : header.to)
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            Text(header.subject)
                .brevFont(.title)
                .foregroundStyle(theme.textPrimary.color)
                .accessibilityAddTraits(.isHeader)
            // The name and "to" rows each keep a 44 pt frame for hit targets,
            // but sit flush against each other (name bottom-aligned, "to"
            // top-aligned) so they read as one tight two-line block with the
            // avatar centred on it; the spare frame height overlaps into the
            // surrounding whitespace via the negative padding below.
            HStack(alignment: isLargeText ? .top : .center, spacing: BrevSpacing.sm) {
                if showSenderAvatars {
                    BrevAvatarView(
                        email: header.from.email,
                        displayName: header.from.name,
                        size: (mailboxListDensity.avatarSize + BrevSpacing.xs) * min(scale, 1.6)
                    )
                    .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: isLargeText ? 2 : 0) {
                    phoneSenderRow(
                        header: header,
                        shortDate: shortDate,
                        scale: scale,
                        isLargeText: isLargeText
                    )
                    if isLargeText {
                        // At accessibility sizes the date drops beneath the
                        // name instead of squeezing it into a sliver.
                        Text(shortDate)
                            .font(mailboxFontFamily.font(size: (mailboxTextSize.captionPointSize + 1) * scale))
                            .foregroundStyle(theme.textTertiary.color)
                            .accessibilityHidden(true)
                    }
                    if hasRecipients {
                        Button {
                            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.15)) {
                                isRecipientsExpanded.toggle()
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text(recipientSummary)
                                    .lineLimit(isLargeText ? 2 : 1)
                                Image(systemName: isRecipientsExpanded ? "chevron.up" : "chevron.down")
                                    .font(.system(size: 9 * scale))
                            }
                            .font(mailboxFontFamily.font(size: (mailboxTextSize.captionPointSize + 1) * scale))
                            .foregroundStyle(theme.textSecondary.color)
                            // Keep the tap target at the 44 pt minimum however
                            // small the caption renders.
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: isLargeText ? .leading : .topLeading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(recipientSummary)
                        .accessibilityValue(isRecipientsExpanded
                            ? String(localized: "Expanded", bundle: .module)
                            : String(localized: "Collapsed", bundle: .module))
                        .accessibilityHint(String(
                            localized: "Shows or hides the sender address, recipients and full date",
                            bundle: .module
                        ))
                    }
                }
                .padding(.vertical, isLargeText || !hasRecipients ? 0 : -Self.phoneHeaderRowOverlap)
            }
            if isRecipientsExpanded {
                recipientDetail(header: header)
            }
        }
    }
    #endif

    #if os(iOS)
    /// How far each 44 pt header row's frame may overlap the whitespace above
    /// and below the block, so the visible lines stay tight.
    private static let phoneHeaderRowOverlap: CGFloat = 12

    /// Name and short date on one line (the date drops below at accessibility
    /// sizes). A 44 pt row; when the shared contacts infrastructure exists the
    /// row opens the sender's contact card, as iOS Mail does.
    @ViewBuilder
    private func phoneSenderRow(
        header: MessageHeader,
        shortDate: String,
        scale: CGFloat,
        isLargeText: Bool
    ) -> some View {
        let row = HStack(alignment: .firstTextBaseline, spacing: BrevSpacing.xs) {
            Text(header.from.displayName)
                .font(mailboxFontFamily.font(
                    size: (mailboxTextSize.listTitlePointSize + 2) * scale,
                    weight: .semibold
                ))
                .foregroundStyle(theme.textPrimary.color)
                .lineLimit(isLargeText ? nil : 1)
                .truncationMode(.tail)
            if !isLargeText {
                Spacer(minLength: BrevSpacing.xs)
                Text(shortDate)
                    .font(mailboxFontFamily.font(size: (mailboxTextSize.captionPointSize + 1) * scale))
                    .foregroundStyle(theme.textTertiary.color)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
        .frame(
            maxWidth: .infinity,
            minHeight: 44,
            alignment: isLargeText || (header.to.isEmpty && header.cc.isEmpty) ? .leading : .bottomLeading
        )
        .contentShape(Rectangle())
        // One VoiceOver stop for sender and date, reading the full
        // date rather than the abbreviated visual one.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(MessageReaderHeaderPresentation.accessibilityLabel(
            senderName: header.from.displayName,
            fullDate: dateLabel
        ))
        if let contactActions, contactActions.isAvailable {
            Button {
                Task { await openParticipantContact(header.from) }
            } label: {
                row
            }
            .buttonStyle(.plain)
            .accessibilityHint(String(localized: "Opens the contact card", bundle: .module))
        } else {
            row
        }
    }
    #endif

    @ViewBuilder
    private func recipientDetail(header: MessageHeader) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.xs) {
            #if os(iOS)
            // The collapsed phone header hides the raw address and shows a
            // short date; the expanded details carry both in full.
            recipientRow(label: "From", recipients: [header.from])
            #endif
            if !header.to.isEmpty {
                recipientRow(label: "To", recipients: header.to)
            }
            if !header.cc.isEmpty {
                recipientRow(label: "Cc", recipients: header.cc)
            }
            if !header.bcc.isEmpty {
                recipientRow(label: "Bcc", recipients: header.bcc)
            }
            #if os(iOS)
            detailRow(label: "Date") {
                Text(dateLabel)
                    .brevFont(.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
            #endif
        }
        .padding(.top, BrevSpacing.xs)
        .padding(.leading, showSenderAvatars ? 44 : 0) // align under the avatar's right edge
    }

    @ViewBuilder
    private func recipientRow(label: LocalizedStringKey, recipients: [Correspondent]) -> some View {
        detailRow(label: label) {
            FlowLayout(spacing: BrevSpacing.xs) {
                ForEach(recipients, id: \.email) { recipient in
                    recipientChip(recipient)
                }
            }
        }
    }

    @ViewBuilder
    private func detailRow<Content: View>(
        label: LocalizedStringKey,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(alignment: .top, spacing: BrevSpacing.sm) {
            Text(label, bundle: .module)
                .brevFont(.caption)
                .foregroundStyle(theme.textTertiary.color)
            #if os(iOS)
                .frame(width: 44, alignment: .leading)
            #else
                .frame(width: 24, alignment: .leading)
            #endif
            content()
        }
    }

    /// Provider label chips (Gmail labels). Only user labels are shown; the
    /// list is empty for folder-only backends, so nothing renders there.
    @ViewBuilder
    private func labelChipRow(header: MessageHeader) -> some View {
        let labels = MessageLabelPresentation.displayLabels(from: header.labels)
        if !labels.isEmpty {
            HStack(alignment: .top, spacing: BrevSpacing.sm) {
                Image(systemName: "tag")
                    .brevFont(.caption)
                    .foregroundStyle(theme.textTertiary.color)
                    .frame(width: 24, alignment: .leading)
                    .accessibilityHidden(true)
                FlowLayout(spacing: BrevSpacing.xs) {
                    ForEach(labels, id: \.self) { label in
                        Text(label)
                            .brevFont(.caption)
                            .foregroundStyle(theme.textSecondary.color)
                            .padding(.horizontal, BrevSpacing.sm)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(theme.bgSecondary.color))
                            .overlay(Capsule().stroke(theme.border.color, lineWidth: 0.5))
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(String(localized: "Labels: \(labels.joined(separator: ", "))", bundle: .module))
        }
    }

    @ViewBuilder
    private func recipientChip(_ recipient: Correspondent) -> some View {
        let chip = HStack(spacing: 4) {
            Text(recipient.displayName)
                .brevFont(.caption)
                .foregroundStyle(theme.textPrimary.color)
            if !(recipient.name?.isEmpty ?? true) {
                Text(recipient.email)
                    .brevFont(.caption)
                    .foregroundStyle(theme.textTertiary.color)
            }
        }
        .padding(.horizontal, BrevSpacing.xs)
        .padding(.vertical, 2)
        .background(
            RoundedRectangle(cornerRadius: 4)
                .fill(theme.bgSecondary.color)
        )
        // Chips become buttons only when the shared contacts
        // infrastructure exists; without it they stay static (#10).
        if let contactActions, contactActions.isAvailable {
            Button {
                Task { await openParticipantContact(recipient) }
            } label: {
                chip
            }
            .buttonStyle(.plain)
            .accessibilityHint(
                String(
                    localized: "Opens the contact card",
                    bundle: .module
                )
            )
        } else {
            chip
        }
    }

    /// Resolves the tapped participant against the shared contact
    /// cache and presents the matching card or a pre-filled editor
    /// (#10). A miss with nothing writable is a no-op — the chip
    /// simply does nothing rather than opening an empty sheet.
    private func openParticipantContact(_ recipient: Correspondent) async {
        guard let contactActions else { return }
        switch await contactActions.lookup(email: recipient.email) {
        case .existing(let contact):
            participantContactSheet = .detail(contact)
        case .missing where contactActions.canAdd:
            participantContactSheet = .create(
                contactActions.draftForNewContact(
                    email: recipient.email,
                    displayName: recipient.name
                )
            )
        case .resolving, .missing, .unavailable:
            break
        }
    }

    /// The contact card or editor the participant chip presents (#10).
    /// Same shared surfaces the sender panel uses, so provenance,
    /// capability gating, and conflict handling match.
    @ViewBuilder
    private func participantContactSheetContent(
        _ sheet: ParticipantContactSheet
    ) -> some View {
        switch sheet {
        case .detail(let contact):
            if let contactActions {
                SenderContactDetailSheet(
                    contact: contact,
                    actions: contactActions,
                    onClose: { participantContactSheet = nil },
                    onChanged: { participantContactSheet = nil },
                    onOpenInContacts: {
                        guard let url = PIMDeepLinkPolicy.url(
                            forContactID: contact.id
                        ) else { return }
                        participantContactSheet = nil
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
                    onSaved: { participantContactSheet = nil }
                )
            }
        }
    }

    @ViewBuilder
    private func readReceiptSections(for header: MessageHeader) -> some View {
        let body = activeMessageBody(for: header)
        let id = SourceMessageID(sourceID: readerWorkflowSourceID, messageID: header.id)
        let response = receiptResponses[id]
        if let message = response.message {
            BrevInlineStatus(message: message, tone: response == .failed ? .danger : .success, lineLimit: nil)
            BrevDivider()
        }
        if response.canRespond || response == .sending, let request = body?.readReceiptRequest {
            readReceiptSection(request: request, header: header, id: id)
            BrevDivider()
        }
        if let notification = body?.readReceiptNotification {
            readReceiptNotificationSection(notification)
            BrevDivider()
        } else {
            let notifications = sentReadReceiptNotifications(for: header)
            if !notifications.isEmpty {
                sentReadReceiptNotificationSection(notifications)
                BrevDivider()
            }
        }
    }

    @ViewBuilder
    private func readReceiptSection(request: ReadReceiptRequest, header: MessageHeader, id: SourceMessageID) -> some View {
        let isSendingReadReceipt = receiptResponses[id] == .sending
        let prompt = MessageDetailPresentation.readReceiptPrompt(for: request)
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            HStack(spacing: BrevSpacing.xs) {
                Image(systemName: "envelope.badge")
                    .foregroundStyle(theme.accent.color)
                Text(prompt.title)
                    .brevFont(.headline)
                    .foregroundStyle(theme.textPrimary.color)
                Spacer()
            }
            Text(prompt.subtitle)
                .brevFont(.caption)
                .foregroundStyle(theme.textSecondary.color)
            HStack(spacing: BrevSpacing.sm) {
                BrevButton(
                    isSendingReadReceipt ? String(localized: "Sending", bundle: .module) : prompt.sendTitle,
                    style: .primary
                ) {
                    guard receiptResponses.beginSending(for: id) else { return }
                    Task { await sendReadReceipt(request, for: header, id: id) }
                }
                .disabled(isSendingReadReceipt || areActionsBlocked)

                BrevButton(prompt.declineTitle, style: .secondary) {
                    receiptResponses.decline(for: id)
                }
                .disabled(isSendingReadReceipt)
            }
        }
        .padding(BrevSpacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(theme.bgSecondary.color)
        )
    }

    @ViewBuilder
    private func readReceiptNotificationSection(_ notification: ReadReceiptNotification) -> some View {
        let presentation = MessageDetailPresentation.readReceiptNotification(notification)
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            HStack(spacing: BrevSpacing.xs) {
                Image(systemName: presentation.icon)
                    .foregroundStyle(theme.success.color)
                Text(presentation.title)
                    .brevFont(.headline)
                    .foregroundStyle(theme.textPrimary.color)
                Spacer()
            }
            Text(presentation.subtitle)
                .brevFont(.caption)
                .foregroundStyle(theme.textSecondary.color)
        }
        .padding(BrevSpacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(theme.bgSecondary.color)
        )
    }

    @ViewBuilder
    private func sentReadReceiptNotificationSection(
        _ records: [MessageReadReceiptNotificationRecord]
    ) -> some View {
        let presentation = MessageDetailPresentation.sentReadReceiptNotification(records)
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            HStack(spacing: BrevSpacing.xs) {
                Image(systemName: presentation.icon)
                    .foregroundStyle(theme.success.color)
                Text(presentation.title)
                    .brevFont(.headline)
                    .foregroundStyle(theme.textPrimary.color)
                Spacer()
            }
            Text(presentation.subtitle)
                .brevFont(.caption)
                .foregroundStyle(theme.textSecondary.color)
        }
        .padding(BrevSpacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(theme.bgSecondary.color)
        )
    }

    private func sentReadReceiptNotifications(
        for header: MessageHeader
    ) -> [MessageReadReceiptNotificationRecord] {
        guard let originalMessageID = header.rfcMessageID else { return [] }
        return readReceiptNotificationStore.notifications(
            forOriginalMessageID: originalMessageID,
            accountID: backend.account.id
        )
    }

    private func sendReadReceipt(_ request: ReadReceiptRequest, for header: MessageHeader, id: SourceMessageID) async {
        do {
            var draft = MessageReadReceiptDraftBuilder.draft(
                for: request,
                header: header,
                accountEmail: backend.account.emailAddress
            )
            draft.identityID = await backend.fallbackIdentityID()
            if let sourceID {
                _ = try await backend.send(draft: draft, sourceID: sourceID)
            } else {
                _ = try await backend.send(draft: draft)
            }
            receiptResponses.finishSending(for: id, succeeded: true)
        } catch {
            receiptResponses.finishSending(for: id, succeeded: false)
        }
    }

    @ViewBuilder
    private func listUnsubscribeSection(_ presentation: MessageListUnsubscribePresentation) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            HStack(spacing: BrevSpacing.xs) {
                Image(systemName: "envelope.badge.shield.half.filled")
                    .foregroundStyle(theme.accent.color)
                Text(presentation.title)
                    .brevFont(.headline)
                    .foregroundStyle(theme.textPrimary.color)
                Spacer()
            }
            Text(presentation.subtitle)
                .brevFont(.caption)
                .foregroundStyle(theme.textSecondary.color)
            if let warning = presentation.warning {
                BrevInlineStatus(message: warning, tone: .info)
            }
            HStack(spacing: BrevSpacing.sm) {
                ForEach(Array(presentation.actions.enumerated()), id: \.offset) { _, action in
                    BrevButton(action.title, style: .secondary) {
                        presentListUnsubscribeConfirmation(action)
                    }
                }
            }
        }
        .padding(BrevSpacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(theme.bgSecondary.color)
        )
    }

    private func presentListUnsubscribeConfirmation(_ action: MessageListUnsubscribeActionPresentation) {
        pendingListUnsubscribeAction = action
        isShowingListUnsubscribeConfirmation = true
    }

    private func confirmListUnsubscribeAction() {
        guard let action = pendingListUnsubscribeAction else { return }
        clearPendingListUnsubscribeAction()
        openListUnsubscribeMethod(action.method)
    }

    private func clearPendingListUnsubscribeAction() {
        pendingListUnsubscribeAction = nil
        isShowingListUnsubscribeConfirmation = false
    }

    private func openListUnsubscribeMethod(_ method: ListUnsubscribeMethod) {
        switch method {
        case .https(let url, _), .mailto(let url):
            openExternalURL(url)
        }
    }

    @ViewBuilder
    private func inviteSection(_ event: CalendarEvent, header: MessageHeader) -> some View {
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            inviteBanner(event, header: header)

            if let inviteResponseConfirmation {
                BrevInlineStatus(
                    message: inviteResponseConfirmation.message,
                    tone: Self.inlineStatusTone(for: inviteResponseConfirmation.tone)
                ) {
                    self.inviteResponseConfirmation = nil
                }
            }
        }
    }

    @ViewBuilder
    private func inviteBanner(_ event: CalendarEvent, header: MessageHeader) -> some View {
        let responsePresentation = CalendarInviteResponsePresentation.resolve(
            header: header,
            localResponse: calendarResponse
        )
        VStack(alignment: .leading, spacing: BrevSpacing.sm) {
            HStack(spacing: BrevSpacing.xs) {
                Image(systemName: "calendar")
                    .foregroundStyle(theme.accent.color)
                Text("Calendar invite", bundle: .module)
                    .brevFont(.caption)
                    .foregroundStyle(theme.textTertiary.color)
                    .textCase(.uppercase)
                Spacer()
                if let responseLabel = responsePresentation?.label {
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
            HStack(spacing: BrevSpacing.xxs) {
                Image(systemName: "clock")
                    .font(.system(size: 11))
                Text(formatEventRange(start: event.start, end: event.end, isAllDay: event.isAllDay))
            }
            .brevFont(.footnote)
            .foregroundStyle(theme.textSecondary.color)
            if let location = event.location, !location.isEmpty {
                HStack(spacing: BrevSpacing.xxs) {
                    Image(systemName: "mappin.and.ellipse")
                        .font(.system(size: 11))
                    Text(location)
                }
                .brevFont(.caption)
                .foregroundStyle(theme.textSecondary.color)
            }
            if let organizer = event.organizer {
                Text("Organizer: \(organizer.name ?? organizer.email)", bundle: .module)
                    .brevFont(.caption)
                    .foregroundStyle(theme.textTertiary.color)
            }

            if let inviteResponseStatus {
                BrevDivider()
                MessageDetailStatusView(
                    status: inviteResponseStatus
                ) {
                    guard let failedInviteResponse else { return }
                    Task { await respondToInvite(failedInviteResponse) }
                }
            }

            if CalendarInviteReplyRouting.supportsActions(capabilities: backend.capabilities),
               responsePresentation?.showsActions == true {
                BrevDivider()
                HStack(spacing: BrevSpacing.sm) {
                    BrevButton("Accept", style: .primary, bundle: .module) {
                        Task { await respondToInvite(.accepted) }
                    }
                    .disabled(isInviteResponseActionBlocked)
                    BrevButton("Maybe", style: .secondary, bundle: .module) {
                        Task { await respondToInvite(.tentative) }
                    }
                    .disabled(isInviteResponseActionBlocked)
                    BrevButton("Decline", style: .tertiary, bundle: .module) {
                        Task { await respondToInvite(.declined) }
                    }
                    .disabled(isInviteResponseActionBlocked)
                    if isRespondingToInvite {
                        ProgressView()
                            .controlSize(.small)
                    }
                }
            }
        }
        .padding(BrevSpacing.sm)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8)
                .fill(theme.bgSecondary.color)
        )
    }

    private func respondToInvite(_ response: AttendeeState) async {
        guard canStartInviteResponse(),
              let header else { return }
        let request = CalendarInviteResponseRequest(
            messageID: header.id,
            sourceID: sourceID,
            response: response
        )
        activeInviteResponseRequest = request
        isRespondingToInvite = true
        inviteResponseConfirmation = nil
        inviteResponseStatus = nil
        failedInviteResponse = nil
        attachmentController.error = nil
        do {
            let sendResult = try await sendInviteResponse(messageID: header.id, response: response)
            guard canApplyInviteResponse(request) else { return }
            calendarResponse = CalendarInviteLocalResponse(messageID: header.id, response: response)
            if let inviteReconciler, let parsedInvite {
                let reconciliation = await inviteReconciler.reconcile(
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
            inviteResponseConfirmation = nil
            inviteResponseStatus = MessageDetailPresentation.inviteResponseErrorStatus(for: error)
            finishInviteResponse(request)
        }
    }

    private func canStartInviteResponse() -> Bool {
        CalendarInviteResponseStartPolicy.canStartResponse(
            activeRequest: activeInviteResponseRequest,
            isBlocked: areActionsBlocked
        )
    }

    private var isInviteResponseActionBlocked: Bool {
        isRespondingToInvite || areActionsBlocked
    }

    private var dateLabel: String {
        guard let header,
              MessageListDatePresentation.isKnown(header.date)
        else {
            return MessageListDatePresentation.unknownDateLabel
        }
        return header.date.formatted(date: .abbreviated, time: .shortened)
    }

    private func canApplyInviteResponse(_ request: CalendarInviteResponseRequest) -> Bool {
        CalendarInviteResponsePolicy.canApplyResponse(
            request: request,
            activeRequest: activeInviteResponseRequest,
            currentSourceID: navigation?.selectedSourceID ?? sourceID,
            currentMessageID: navigation?.selectedMessageID ?? header?.id
        )
    }

    private func finishInviteResponse(_ request: CalendarInviteResponseRequest) {
        guard activeInviteResponseRequest == request else { return }
        activeInviteResponseRequest = nil
        isRespondingToInvite = false
    }

    private func formatEventRange(start: Date, end: Date?, isAllDay: Bool) -> String {
        CalendarEventRangeFormatter.string(
            start: start, end: end, isAllDay: isAllDay, separator: "–", calendar: calendarClock.displayCalendar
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

    /// Warns that only the cached snippet is on screen after the full body
    /// load failed. Without this the reader is indistinguishable from a
    /// genuinely short message; the underlying error goes to `bodyLoadLogger`.
    @ViewBuilder
    private var bodyLoadFallbackNoticeBanner: some View {
        if bodyLoadFallbackNotice != nil {
            HStack(alignment: .firstTextBaseline, spacing: BrevSpacing.sm) {
                Label(String(localized: "Showing a preview only", bundle: .module), systemImage: "doc.text")
                    .foregroundStyle(theme.textSecondary.color)
                Button(String(localized: "Try Again", bundle: .module)) { reloadAttempt &+= 1 }
                    .buttonStyle(.borderless)
            }
            .brevFont(.footnote)
            .accessibilityElement(children: .contain)
        }
    }

    /// Only expose `messageBody` when it belongs to the currently displayed
    /// `header`, so fast selection steps do not feed the previous message's
    /// HTML into `HTMLBodyWebView` under the next message's identity before
    /// `reload()` runs.
    private func activeMessageBody(for header: MessageHeader) -> MessageBody? {
        guard let messageBody, messageBody.messageID == header.id,
              messageBodySourceID == readerWorkflowSourceID else { return nil }
        return messageBody
    }

    private func bodyPresentation(for header: MessageHeader) -> MessageDetailBodyPresentation {
        let activeBody = activeMessageBody(for: header)
        let html = activeBody?.html
        let remoteContentState = html.map {
            messageRemoteContentState(for: $0, header: header)
        }
        return MessageDetailBodyPresentation.resolve(
            MessageDetailBodyPresentation.Context(
                isLoading: isLoading,
                errorMessage: errorMessage,
                html: html,
                plainText: activeBody?.plainText,
                renderedHTML: activeBody != nil ? renderedHTML : nil,
                useRichRenderer: usesRichHTMLBodyRenderer,
                isRemoteContentBlocked: remoteContentState?.isBlocked == true
            )
        )
    }

    /// The original/dark rendering switch only applies to the rich HTML body,
    /// the one place the old inline toggle appeared.
    private func showsHTMLRenderingToggle(for header: MessageHeader) -> Bool {
        if case .richHTML = bodyPresentation(for: header) { return true }
        return false
    }

    #if os(iOS)
    /// Overflow-menu entry for the rendering-mode switch: same action and
    /// labels as the thread card's "Message display" menu.
    @ViewBuilder
    private func htmlRenderingModeMenuButton(for header: MessageHeader) -> some View {
        let mode = htmlRenderingMode(for: header)
        Button {
            toggleHTMLRenderingMode(for: header)
        } label: {
            Label(
                mode.toggleAccessibilityLabel,
                systemImage: mode == .dark ? "sun.max" : "moon.stars"
            )
        }
    }
    #endif

    @ViewBuilder
    private func displayedBody(for header: MessageHeader) -> some View {
        let target = ReaderTranslationSelection.Target(header, sourceID: sourceID, accountID: backend.account.id)
        if #available(macOS 15, iOS 18, *), translation.target == target, let body = activeMessageBody(for: header) {
            ReaderTranslation(subject: header.subject, plainText: body.plainText, html: body.html) {
                translation.target = nil
            }
            .id(messageBodyRevision)
        } else {
            bodyContent(for: header)
        }
    }

    @ViewBuilder
    private func bodyContent(for header: MessageHeader) -> some View {
        let activeBody = activeMessageBody(for: header)
        let html = activeBody?.html
        let remoteContentState = html.map {
            messageRemoteContentState(for: $0, header: header)
        }
        let presentation = bodyPresentation(for: header)

        Group {
            switch presentation {
            case .error(let errorMessage):
                MessageBodyErrorView(message: errorMessage) { reloadAttempt &+= 1 }
            case .loading:
                BrevSkeletonText(lineCount: MessageBodyPlaceholderMetrics.lineCount)
                    .padding(.vertical, BrevSpacing.sm)
            case .richHTML(let html):
                richHTMLBody(html, header: header)
            case .remoteBlocked(let html, let plainText):
                VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                    remoteContentControls(
                        senderEmail: header.from.email,
                        state: remoteContentState ?? messageRemoteContentState(for: html, header: header)
                    )
                    if let plainText {
                        quotedPlainBody(plainText)
                    } else {
                        ReaderText(htmlFallback(html))
                            .font(messageBodyFont)
                            .foregroundStyle(theme.textSecondary.color)
                            .textSelection(.enabled)
                    }
                }
            case .attributedHTML:
                VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                    // Native mode imports only allowed or remote-free HTML, so
                    // the note counts candidates eligible for rendering. Keep
                    // it visible if tracker removal leaves nothing to import.
                    if html != nil {
                        MessageTrackerNote(trackerCount: bodyHTMLAnalysis.trackerCount, strippingEnabled: stripTrackingPixels)
                    }
                    if let renderedHTML {
                        NativeReaderBody(value: renderedHTML, style: messageBodyStyle)
                            .font(messageBodyFont)
                            .foregroundStyle(theme.textPrimary.color)
                            .textSelection(.enabled)
                            .tint(theme.accent.color)
                    } else if let html {
                        ReaderText(htmlFallback(html))
                            .font(messageBodyFont)
                            .foregroundStyle(theme.textSecondary.color)
                            .textSelection(.enabled)
                    }
                }
            case .plainText(let text):
                quotedPlainBody(text)
            case .htmlFallback(let html):
                ReaderText(htmlFallback(html))
                    .font(messageBodyFont)
                    .foregroundStyle(theme.textSecondary.color)
                    .textSelection(.enabled)
            case .empty:
                // `.empty` with no body object means the load hasn't
                // produced one yet — open lands here for a beat before
                // `loadMessage` flips `isLoading`. Render the skeleton in
                // that window so the body area never flashes a blank or a
                // premature "no content" label.
                if activeBody == nil {
                    BrevSkeletonText(lineCount: MessageBodyPlaceholderMetrics.lineCount)
                        .padding(.vertical, BrevSpacing.sm)
                } else {
                    Text("No body content.", bundle: .module)
                        .font(messageBodyFont)
                        .foregroundStyle(theme.textTertiary.color)
                }
            }
        }
    }

    /// Plain-text body with `>` quote runs rendered as a blockquote-style
    /// bar + secondary text, matching how rich HTML styles the same content
    /// instead of showing literal angle brackets.
    @ViewBuilder
    private func quotedPlainBody(_ text: String) -> some View {
        PlainReaderBody(
            text: text,
            revision: messageBodyRevision,
            style: messageBodyStyle,
            messageID: header?.id
        )
    }

    @ViewBuilder
    private func richHTMLBody(_ html: String, header: MessageHeader) -> some View {
        let senderEmail = header.from.email
        let remoteContentState = messageRemoteContentState(for: html, header: header)
        VStack(alignment: .leading, spacing: BrevSpacing.xs) {
            if remoteContentState.isBlocked {
                remoteContentControls(
                    senderEmail: senderEmail,
                    state: remoteContentState
                )
            } else if remoteContentState.allowsRemoteContent {
                MessageTrackerNote(trackerCount: bodyHTMLAnalysis.trackerCount, strippingEnabled: stripTrackingPixels)
            }
            HTMLBodyWebView(
                store: activeHtmlWebViewStore,
                html: html,
                contentIdentity: HTMLBodyContentIdentity(
                    messageID: header.id,
                    revision: messageBodyRevision,
                    utf8Count: html.utf8.count
                ),
                // Mail can hide a remote image from the detector, so the blocker stays on without consent.
                allowRemoteContent: remoteContentState.hasConsent,
                stripTrackingPixels: stripTrackingPixels,
                fontFamily: mailboxFontFamily,
                textSize: mailboxTextSize,
                renderingMode: htmlRenderingMode(for: header),
                onOpenURL: {
                    handleMessageLink($0, analysis: messageSecurityAnalysis(for: header))
                },
                onDidFinishRendering: {
                    finishMessageOpenTiming(messageID: header.id, renderer: .webView)
                },
                fallbackText: activeMessageBody(for: header)?.plainText
            )
        }
    }

    private func messageRemoteContentState(
        for html: String,
        header: MessageHeader
    ) -> MessageRemoteContentRenderState {
        let key = MessageDetailRenderMemo.RemoteContentKey(
            bodyRevision: messageBodyRevision,
            htmlUTF8Count: html.utf8.count,
            senderEmail: header.from.email,
            useRichRenderer: usesRichHTMLBodyRenderer,
            allowRemoteContentDefault: allowRemoteContentDefault,
            allowRemoteContentForTrustedSenders: allowRemoteContentForTrustedSenders,
            trustedSenders: trustedSenderEvaluator,
            authenticationResults: messageBody?.authenticationResults,
            loadOnce: showRemoteContent,
            policy: remoteContentPolicy
        )
        if let cached = renderMemo.remoteContent, cached.key == key {
            return cached.value
        }
        let state = MessageRemoteContentRenderPolicy.state(
            html: html, report: bodyHTMLAnalysis.assets,
            senderEmail: header.from.email,
            useRichRenderer: usesRichHTMLBodyRenderer,
            allowRemoteContentDefault: allowRemoteContentDefault,
            allowRemoteContentForTrustedSenders: allowRemoteContentForTrustedSenders,
            trustedSenders: trustedSenderEvaluator,
            senderAuthenticationFailed: MessageHeaderAnalyzer.hasSenderAuthenticationFailure(
                in: messageBody?.authenticationResults
            ),
            loadOnce: showRemoteContent,
            policy: remoteContentPolicy
        )
        renderMemo.remoteContent = (key, state)
        return state
    }

    private func allowsRemoteContent(
        html: String?,
        senderEmail: String,
        authenticationResults: String? = nil
    ) -> Bool {
        let authResults = authenticationResults ?? messageBody?.authenticationResults
        guard let html else { return usesRichHTMLBodyRenderer && allowRemoteContentDefault }
        return MessageRemoteContentRenderPolicy.state(
            html: html, report: bodyHTMLAnalysis.assets,
            senderEmail: senderEmail,
            useRichRenderer: usesRichHTMLBodyRenderer,
            allowRemoteContentDefault: allowRemoteContentDefault,
            allowRemoteContentForTrustedSenders: allowRemoteContentForTrustedSenders,
            trustedSenders: trustedSenderEvaluator,
            senderAuthenticationFailed: MessageHeaderAnalyzer.hasSenderAuthenticationFailure(
                in: authResults
            ),
            loadOnce: showRemoteContent,
            policy: remoteContentPolicy
        ).allowsRemoteContent
    }

    private func syncRemoteContentPolicyFromDefaults() {
        let updated = RemoteContentPolicy.load()
        guard updated != remoteContentPolicy else { return }
        remoteContentPolicy = updated
        // An external policy update (such as revoking an allowance in Settings)
        // clears any earlier per-message override so revocation takes effect immediately.
        showRemoteContent = false
        refreshRenderedHTMLForCurrentTrackingPreference()
    }

    private func handleMessageLink(_ url: URL, analysis: MessageSecurityAnalysis) {
        guard MessageLinkSchemePolicy.isDirectlyOpenable(url) else { return }
        guard let warning = analysis.warning(for: url) else {
            openExternalURL(url)
            return
        }
        pendingSuspiciousLink = warning
    }

    private func openExternalURL(_ url: URL) {
        #if os(macOS)
        NSWorkspace.shared.open(url)
        #else
        UIApplication.shared.open(url)
        #endif
    }

    private func openConfirmedSuspiciousLink(_ warning: MessageSecurityLinkWarning) {
        clearPendingSuspiciousLink()
        guard MessageLinkSchemePolicy.isDirectlyOpenable(warning.url) else { return }
        openExternalURL(warning.url)
    }

    private func clearPendingSuspiciousLink() {
        pendingSuspiciousLink = nil
    }

    @ViewBuilder
    private func remoteContentControls(
        senderEmail: String,
        state: MessageRemoteContentRenderState
    ) -> some View {
        let presentation = MessageRemoteContentPrivacyPresentation.resolve(state)
        ViewThatFits(in: .horizontal) {
            HStack(spacing: BrevSpacing.sm) {
                remoteContentLabel(presentation: presentation)
                Spacer(minLength: BrevSpacing.sm)
                remoteContentActionButtons(
                    primaryActionTitle: presentation.primaryActionTitle,
                    senderEmail: senderEmail,
                    senderDomain: state.senderDomain
                )
            }
            VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                remoteContentLabel(presentation: presentation)
                HStack(spacing: BrevSpacing.xs) {
                    remoteContentActionButtons(
                        primaryActionTitle: presentation.primaryActionTitle,
                        senderEmail: senderEmail,
                        senderDomain: state.senderDomain
                    )
                }
            }
        }
        .padding(.horizontal, BrevSpacing.md)
        .padding(.vertical, BrevSpacing.sm)
        .background(
            RoundedRectangle(cornerRadius: BrevRadius.md, style: .continuous)
                .fill(theme.bgSecondary.color.opacity(0.6))
        )
        .overlay(
            RoundedRectangle(cornerRadius: BrevRadius.md, style: .continuous)
                .strokeBorder(theme.border.color.opacity(0.6), lineWidth: 0.5)
        )
        .help(presentation.explanation)
    }

    private func remoteContentLabel(
        presentation: MessageRemoteContentPrivacyCopy
    ) -> some View {
        HStack(alignment: .center, spacing: BrevSpacing.xs) {
            Image(systemName: "eye.slash")
                .font(.system(size: 12))
                .foregroundStyle(theme.textTertiary.color)
            Text(presentation.title)
                .brevFont(.caption)
                .foregroundStyle(theme.textSecondary.color)
                .lineLimit(1)
        }
    }

    @ViewBuilder
    private func remoteContentActionButtons(
        primaryActionTitle: String,
        senderEmail: String,
        senderDomain: String?
    ) -> some View {
        Button(primaryActionTitle) {
            loadRemoteContentOnce()
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .tint(theme.textPrimary.color)

        Menu {
            Button(String(localized: "Always allow sender", bundle: .module)) {
                allowRemoteContentSender(senderEmail)
            }
            if let senderDomain {
                Button(String(localized: "Always allow \(senderDomain)", bundle: .module)) {
                    allowRemoteContentDomain(senderDomain)
                }
            }
        } label: {
            Text("Always allow", bundle: .module)
        }
        #if os(macOS)
        .menuStyle(.borderlessButton)
        #endif
        .controlSize(.small)
        .fixedSize()
    }

    private func loadRemoteContentOnce() {
        showRemoteContent = true
        refreshRenderedHTMLForCurrentRemoteContentDecision()
    }

    private func allowRemoteContentSender(_ senderEmail: String) {
        var policy = remoteContentPolicy
        policy.allow(senderEmail: senderEmail)
        persistRemoteContentPolicy(policy)
    }

    private func allowRemoteContentDomain(_ domain: String) {
        var policy = remoteContentPolicy
        policy.allow(domain: domain)
        persistRemoteContentPolicy(policy)
    }

    private func persistRemoteContentPolicy(_ policy: RemoteContentPolicy) {
        remoteContentPolicy = policy
        policy.save()
        showRemoteContent = true
        refreshRenderedHTMLForCurrentRemoteContentDecision()
    }

    private func refreshRenderedHTMLForCurrentRemoteContentDecision() {
        refreshRenderedHTML(allowRemoteContent: true)
    }

    private func refreshRenderedHTMLForCurrentTrackingPreference() {
        guard let header else { return }
        refreshRenderedHTML(
            allowRemoteContent: allowsRemoteContent(
                html: messageBody?.html,
                senderEmail: header.from.email
            )
        )
    }

    private func nextNativeHTMLImportRequest() -> MessageHTMLImportRequest {
        nativeHTMLImportGeneration &+= 1
        return MessageHTMLImportRequest(
            generation: nativeHTMLImportGeneration,
            messageKey: reloadKey,
            stripTrackingPixels: stripTrackingPixels
        )
    }

    private func canApplyNativeHTMLImport(_ request: MessageHTMLImportRequest) -> Bool {
        request.matchesCurrent(
            generation: nativeHTMLImportGeneration,
            messageKey: reloadKey,
            stripTrackingPixels: stripTrackingPixels
        )
    }

    private func refreshRenderedHTML(allowRemoteContent: Bool) {
        guard !usesRichHTMLBodyRenderer else { return }
        let request = nextNativeHTMLImportRequest()
        let html = messageBody?.html
        let usesRichRenderer = usesRichHTMLBodyRenderer
        Task {
            let importedHTML = await Self.renderHTML(
                html,
                useRichRenderer: usesRichRenderer,
                allowRemoteContent: allowRemoteContent,
                stripTrackingPixels: request.stripTrackingPixels
            )
            guard canApplyNativeHTMLImport(request),
                  usesRichHTMLBodyRenderer == usesRichRenderer,
                  messageBody?.html == html else { return }
            renderedHTML = importedHTML
        }
    }

    private func htmlFallback(_ html: String) -> String {
        // Trivial tag strip; used only when NSAttributedString HTML
        // import fails (malformed payload, unexpected encoding, etc.).
        let stripped = html.replacingOccurrences(
            of: "<[^>]+>",
            with: "",
            options: .regularExpression
        )
        return stripped
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @MainActor
    private func reload() async {
        guard !Task.isCancelled else { return }
        guard let header else {
            nativeHTMLImportGeneration &+= 1
            postVisibleEnrichmentTask?.cancel()
            postVisibleEnrichmentTask = nil
            activeLoadRequest = nil
            latestBodyLoadRequest = nil
            activeOpenReadRequest = nil
            attachmentController.cancelActiveDownload()
            activeInviteResponseRequest = nil
            needsReloadAfterWorkUnblocks = false
            resetState(for: .messageUnavailable)
            return
        }
        // Each SwiftUI task owns a new visit, even when it returns to the same message.
        guard !isWorkBlocked else {
            rememberReloadAfterWorkUnblocks()
            return
        }
        let request = MessageDetailLoadRequest(messageID: header.id, sourceID: sourceID, attempt: reloadAttempt)
        latestBodyLoadRequest = request
        nativeHTMLImportGeneration &+= 1
        needsReloadAfterWorkUnblocks = false
        postVisibleEnrichmentTask?.cancel()
        postVisibleEnrichmentTask = nil
        activeLoadRequest = request
        activeOpenReadRequest = nil
        attachmentController.cancelActiveDownload()
        activeInviteResponseRequest = nil
        beginMessageOpenTiming(messageID: header.id)
        let matchingPreload = preloadedBody?.messageID == header.id ? preloadedBody : nil
        // A preloaded HTML document still needs its own privacy analysis before display.
        if matchingPreload == nil || matchingPreload?.html != nil || activeMessageBody(for: header) == nil {
            let previewBody = MessageDetailPresentation.previewFallbackPlainText(header.snippet).map {
                MessageBody(messageID: header.id, plainText: $0)
            }
            resetState(for: .messageLoadStarted, replacementBody: previewBody)
            isLoading = true
        }
        do {
            let loaded: MessageBody = if let matchingPreload {
                matchingPreload
            } else {
                try await bodyWithReaderTimeout(for: header.id)
            }
            try Task.checkCancellation()
            guard canApplyOrFinishLoad(request) else { return }
            recordReadReceiptNotificationIfNeeded(loaded, header: header)
            let rendered = await bodyRenderer.render(loaded)
            try Task.checkCancellation()
            guard canApplyOrFinishLoad(request) else { return }
            inlineCIDReferencedContentIDs = rendered.referencedInlineContentIDs
            setMessageBody(MessageDetailPresentation.displayBody(
                loaded: loaded,
                rendered: rendered,
                fallbackSnippet: header.snippet
            ), analysis: rendered.htmlAnalysis)
            messageSecurityState = rendered.securityState
            isLoading = false
            if !usesRichHTMLBodyRenderer {
                let importRequest = nextNativeHTMLImportRequest()
                let importedHTML = await Self.renderHTML(
                    rendered.html,
                    useRichRenderer: false,
                    allowRemoteContent: allowsRemoteContent(
                        html: rendered.html,
                        senderEmail: header.from.email
                    ),
                    stripTrackingPixels: importRequest.stripTrackingPixels
                )
                guard canApplyOrFinishLoad(request) else { return }
                if canApplyNativeHTMLImport(importRequest) {
                    renderedHTML = importedHTML
                }
            }
            if MessageOpenRenderCompletionPolicy.stage(
                hasHTML: rendered.html != nil,
                usesRichRenderer: usesRichHTMLBodyRenderer
            ) == .bodyState {
                await Task.yield()
                try Task.checkCancellation()
                guard canApplyOrFinishLoad(request) else { return }
                finishMessageOpenTiming(messageID: header.id, renderer: .bodyState)
            }
            applyOpenReadPolicy(to: header)
            finishLoad(request)
            schedulePostVisibleEnrichment(
                loaded: loaded,
                rendered: rendered,
                header: header,
                request: request
            )
        } catch is CancellationError {
            guard canApplyOrFinishLoad(request) else { return }
            cancelMessageOpenTiming(messageID: header.id)
            finishLoad(request)
        } catch {
            guard canApplyOrFinishLoad(request) else { return }
            failMessageOpenTiming(messageID: header.id, error: error)
            switch MessageDetailPresentation.bodyLoadFailureOutcome(
                error: error,
                hasDisplayedFallbackBody: messageBody != nil
            ) {
            case .surfaceError(let message):
                resetState(for: .bodyLoadFailed)
                errorMessage = message
            case .surfaceFallbackNotice(let reason):
                errorMessage = nil
                bodyLoadFallbackNotice = reason
                Self.bodyLoadLogger.error(
                    "Body load failed; keeping snippet fallback: \(reason, privacy: .private)"
                )
            }
            finishLoad(request)
        }
    }

    private func canApplyLoadResponse(_ request: MessageDetailLoadRequest) -> Bool {
        MessageDetailLoadResponsePolicy.canApplyLoadResponse(
            request: request,
            activeRequest: activeLoadRequest,
            currentSourceID: navigation?.selectedSourceID ?? sourceID,
            currentMessageID: navigation?.selectedMessageID ?? header?.id,
            currentAttempt: reloadAttempt
        )
    }

    private func canApplyOrFinishLoad(_ request: MessageDetailLoadRequest) -> Bool {
        guard canApplyLoadResponse(request) else {
            finishLoad(request)
            return false
        }
        return true
    }

    private func canApplyPostVisibleResponse(_ request: MessageDetailLoadRequest) -> Bool {
        MessageDetailLoadResponsePolicy.canApplyLoadResponse(
            request: request,
            activeRequest: latestBodyLoadRequest,
            currentSourceID: navigation?.selectedSourceID ?? sourceID,
            currentMessageID: navigation?.selectedMessageID ?? header?.id,
            currentAttempt: reloadAttempt
        )
    }

    private func schedulePostVisibleEnrichment(
        loaded: MessageBody,
        rendered: RenderedBody,
        header: MessageHeader,
        request: MessageDetailLoadRequest
    ) {
        postVisibleEnrichmentTask = Task { @MainActor in
            await Task.yield()
            guard !Task.isCancelled else { return }
            let resolvedHTML = await MessageInlineCIDRenderPolicy.rewriteCIDImageSources(
                in: rendered.html,
                attachments: rendered.attachments
            ) { attachment in
                try await downloadAttachment(attachment)
            }
            guard !Task.isCancelled, canApplyPostVisibleResponse(request) else { return }
            if resolvedHTML != rendered.html {
                let enriched = await bodyRenderer.replacingHTML(in: rendered, with: resolvedHTML)
                guard !Task.isCancelled, canApplyPostVisibleResponse(request) else { return }
                setMessageBody(MessageDetailPresentation.displayBody(
                    loaded: loaded,
                    rendered: enriched,
                    fallbackSnippet: header.snippet
                ), analysis: enriched.htmlAnalysis)
                if !usesRichHTMLBodyRenderer {
                    let importRequest = nextNativeHTMLImportRequest()
                    let importedHTML = await Self.renderHTML(
                        resolvedHTML,
                        useRichRenderer: false,
                        allowRemoteContent: allowsRemoteContent(
                            html: resolvedHTML,
                            senderEmail: header.from.email
                        ),
                        stripTrackingPixels: importRequest.stripTrackingPixels
                    )
                    guard !Task.isCancelled, canApplyPostVisibleResponse(request) else { return }
                    if canApplyNativeHTMLImport(importRequest) {
                        renderedHTML = importedHTML
                    }
                }
            }
            guard !Task.isCancelled, canApplyPostVisibleResponse(request) else { return }
            await loadInviteIfPresent(
                in: rendered.attachments,
                request: request,
                allowsPostVisibleUpdates: true
            )
        }
    }

    private func canStartLoad(_ request: MessageDetailLoadRequest) -> Bool {
        MessageDetailLoadStartPolicy.canStartLoad(
            request: request,
            activeRequest: activeLoadRequest,
            isBlocked: isWorkBlocked
        )
    }

    private func finishLoad(_ request: MessageDetailLoadRequest) {
        guard activeLoadRequest == request else { return }
        activeLoadRequest = nil
        isLoading = false
    }

    private func beginMessageOpenTiming(messageID: MessageHeader.ID) {
        cancelMessageOpenTiming()
        messageOpenInterval = MailUIPerformanceDiagnostics.beginInterval("Message Open")
        messageOpenMessageID = messageID
    }

    private func finishMessageOpenTiming(
        messageID: MessageHeader.ID,
        renderer: MailUIPerformanceDiagnostics.BodyVisibilityRenderer
    ) {
        guard messageOpenMessageID == messageID, let interval = messageOpenInterval else { return }
        messageOpenInterval = nil
        messageOpenMessageID = nil
        MailUIPerformanceDiagnostics.logBodyVisible(interval: interval, renderer: renderer)
    }

    private func failMessageOpenTiming(messageID: MessageHeader.ID, error: any Error) {
        guard messageOpenMessageID == messageID, let interval = messageOpenInterval else { return }
        messageOpenInterval = nil
        messageOpenMessageID = nil
        MailUIPerformanceDiagnostics.logBodyOpenFailed(interval: interval, error: error)
    }

    private func cancelMessageOpenTiming(messageID: MessageHeader.ID? = nil) {
        guard messageID == nil || messageOpenMessageID == messageID else { return }
        if let interval = messageOpenInterval {
            MailUIPerformanceDiagnostics.endInterval(interval)
        }
        messageOpenInterval = nil
        messageOpenMessageID = nil
    }

    private func setMessageBody(_ body: MessageBody?, analysis: ReaderHTMLAnalysis? = nil) {
        bodyHTMLAnalysis = analysis ?? ReaderHTMLAnalysis(body?.html)
        messageBody = body
        messageBodySourceID = body == nil ? nil : readerWorkflowSourceID
        messageBodyRevision &+= 1
    }

    private func resetState(
        for reason: MessageDetailStateResetReason,
        replacementBody: MessageBody? = nil
    ) {
        for field in MessageDetailStateResetPolicy.clearedFields(for: reason) {
            switch field {
            case .messageBody:
                setMessageBody(replacementBody)
                if !inlineCIDReferencedContentIDs.isEmpty { inlineCIDReferencedContentIDs = [] }
                if messageSecurityState != .none { messageSecurityState = .none }
            case .renderedHTML:
                if renderedHTML != nil { renderedHTML = nil }
            case .bodyLoadError:
                if errorMessage != nil { errorMessage = nil }
            case .bodyLoadFallbackNotice:
                if bodyLoadFallbackNotice != nil { bodyLoadFallbackNotice = nil }
            case .loading:
                if isLoading { isLoading = false }
            case .readStatus:
                if readStatus != nil { readStatus = nil }
            case .downloadingAttachment:
                if attachmentController.downloadingAttachmentID != nil {
                    attachmentController.downloadingAttachmentID = nil
                }
            case .attachmentError:
                if attachmentController.error != nil {
                    attachmentController.error = nil
                }
            case .recipientsExpansion:
                if isRecipientsExpanded { isRecipientsExpanded = false }
            case .parsedInvite:
                if parsedInvite != nil { parsedInvite = nil }
                if calendarInviteEvent != nil { calendarInviteEvent = nil }
            case .inviteLoadStatus:
                if inviteLoadStatus != nil { inviteLoadStatus = nil }
            case .remoteContentOverride:
                if showRemoteContent { showRemoteContent = false }
            case .calendarResponse:
                if calendarResponse != nil { calendarResponse = nil }
            case .inviteResponseConfirmation:
                if inviteResponseConfirmation != nil { inviteResponseConfirmation = nil }
            case .inviteResponseStatus:
                if inviteResponseStatus != nil { inviteResponseStatus = nil }
            case .failedInviteResponse:
                if failedInviteResponse != nil { failedInviteResponse = nil }
            case .inviteResponseProgress:
                if isRespondingToInvite { isRespondingToInvite = false }
            case .listUnsubscribeConfirmation:
                if pendingListUnsubscribeAction != nil || isShowingListUnsubscribeConfirmation {
                    clearPendingListUnsubscribeAction()
                }
            case .quickLookPreview:
                if attachmentController.quickLookURL != nil {
                    attachmentController.quickLookURL = nil
                }
            }
        }
    }

    private func applyOpenReadPolicy(to header: MessageHeader) {
        switch MessageOpenReadPolicy.operation(for: header) {
        case .none:
            activeOpenReadRequest = nil
            readStatus = nil
        case .markRead(let messageID, let folderID):
            let request = MessageOpenReadRequest(
                messageID: messageID,
                sourceID: sourceID,
                folderID: folderID
            )
            guard canStartOpenRead(request) else { return }
            let rollback = MessageOpenReadRollback(header: header)
            activeOpenReadRequest = request
            readStatus = nil
            navigation?.updateHeader(id: messageID) { $0.isRead = true }
            navigation?.recordLocalReadChange(
                folderID: folderID,
                sourceID: sourceID,
                messageIDs: [messageID],
                isRead: true,
                unreadDelta: -1
            )
            Task { @MainActor [backend, sourceID, navigation, rollback, request] in
                do {
                    if let sourceID {
                        try await backend.setRead(true, for: [messageID], sourceID: sourceID)
                    } else {
                        try await backend.setRead(true, for: [messageID])
                    }
                    guard canApplyOpenReadResponse(request) else { return }
                    readStatus = nil
                    finishOpenRead(request)
                } catch is CancellationError {
                    guard canApplyOpenReadResponse(request) else { return }
                    finishOpenRead(request)
                } catch {
                    guard canApplyOpenReadResponse(request) else { return }
                    rollback.restore(navigation: navigation)
                    navigation?.recordLocalReadChange(
                        folderID: folderID,
                        sourceID: sourceID,
                        messageIDs: [messageID],
                        isRead: false,
                        unreadDelta: 1
                    )
                    readStatus = MessageDetailPresentation.markReadErrorStatus(for: error)
                    finishOpenRead(request)
                }
            }
        }
    }

    private func canStartOpenRead(_ request: MessageOpenReadRequest) -> Bool {
        MessageOpenReadStartPolicy.canStartOpenRead(
            request: request,
            activeRequest: activeOpenReadRequest,
            isBlocked: isWorkBlocked
        )
    }

    private func canApplyOpenReadResponse(_ request: MessageOpenReadRequest) -> Bool {
        MessageOpenReadResponsePolicy.canApplyResponse(
            request: request,
            activeRequest: activeOpenReadRequest,
            currentSourceID: navigation?.selectedSourceID ?? sourceID,
            currentMessageID: navigation?.selectedMessageID ?? header?.id
        )
    }

    private func finishOpenRead(_ request: MessageOpenReadRequest) {
        guard activeOpenReadRequest == request else { return }
        activeOpenReadRequest = nil
    }

    private func retryInviteLoad(for header: MessageHeader) async {
        let request = MessageDetailLoadRequest(messageID: header.id, sourceID: sourceID, attempt: reloadAttempt)
        guard canStartLoad(request) else {
            rememberReloadAfterWorkUnblocks()
            return
        }
        needsReloadAfterWorkUnblocks = false
        activeLoadRequest = request
        await loadInviteIfPresent(in: messageBody?.attachments ?? [], request: request)
        finishLoad(request)
    }

    private func rememberReloadAfterWorkUnblocks() {
        if isWorkBlocked {
            needsReloadAfterWorkUnblocks = true
        }
    }

    private func loadInviteIfPresent(
        in attachments: [Attachment],
        request: MessageDetailLoadRequest,
        allowsPostVisibleUpdates: Bool = false
    ) async {
        func canApplyInviteResponse() -> Bool {
            allowsPostVisibleUpdates
                ? canApplyPostVisibleResponse(request)
                : canApplyLoadResponse(request)
        }
        guard let invite = attachments.first(where: {
            $0.mimeType.lowercased().hasPrefix("text/calendar") && $0.resource != nil
        }) else { return }
        do {
            let data = try await downloadAttachment(invite)
            guard canApplyInviteResponse() else { return }
            guard let raw = String(data: data, encoding: .utf8)
                ?? String(data: data, encoding: .isoLatin1),
                let parsed = ICSParser.parseFirstEvent(from: raw)
            else {
                await MainActor.run {
                    guard canApplyInviteResponse() else { return }
                    parsedInvite = nil
                    calendarInviteEvent = nil
                    inviteLoadStatus = MessageDetailPresentation.inviteParseErrorStatus(
                        filename: invite.name
                    )
                }
                return
            }
            await MainActor.run {
                guard canApplyInviteResponse() else { return }
                guard let displayEvent = CalendarInviteDisplayEvent.makeCalendarEvent(from: parsed) else {
                    parsedInvite = nil
                    calendarInviteEvent = nil
                    inviteLoadStatus = MessageDetailPresentation.inviteParseErrorStatus(
                        filename: invite.name
                    )
                    return
                }
                parsedInvite = parsed
                calendarInviteEvent = displayEvent
                inviteLoadStatus = nil
            }
        } catch is CancellationError {
            guard canApplyInviteResponse() else { return }
        } catch {
            await MainActor.run {
                guard canApplyInviteResponse() else { return }
                parsedInvite = nil
                calendarInviteEvent = nil
                inviteLoadStatus = MessageDetailPresentation.inviteLoadErrorStatus(for: error)
            }
        }
    }

    private func recordReadReceiptNotificationIfNeeded(
        _ body: MessageBody,
        header: MessageHeader
    ) {
        guard let notification = body.readReceiptNotification else { return }
        readReceiptNotificationStore.record(
            notification,
            receiptMessageID: body.messageID,
            receivedAt: header.date,
            accountID: backend.account.id
        )
    }

    private func body(for messageID: String) async throws -> MessageBody {
        if let sourceID {
            return try await backend.body(for: messageID, sourceID: sourceID)
        }
        return try await backend.body(for: messageID)
    }

    private func bodyWithReaderTimeout(for messageID: String) async throws -> MessageBody {
        try await MessageBodyLoadTimeoutRace.load(
            messageID: messageID,
            sourceID: sourceID,
            backend: backend,
            timeoutNanoseconds: Self.bodyLoadTimeoutNanoseconds,
            timeoutError: { MessageDetailBodyLoadTimeoutError() }
        )
    }

    /// What the shared attachment actions need from this reader.
    private func attachmentContext(messageID: MessageHeader.ID) -> MessageAttachmentController.Context {
        let backend = backend
        let sourceID = sourceID
        let navigation = navigation
        let header = header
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
            currentSelection: {
                (navigation?.selectedSourceID ?? sourceID, navigation?.selectedMessageID ?? header?.id)
            }
        )
    }

    private func downloadAttachment(_ attachment: Attachment) async throws -> Data {
        if let sourceID {
            return try await backend.downloadAttachment(attachment, sourceID: sourceID)
        }
        return try await backend.downloadAttachment(attachment)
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

    /// Imports an HTML payload through `NSAttributedString` and
    /// returns it as a SwiftUI `AttributedString` with inline
    /// foreground colors stripped (the theme owns text color).
    ///
    /// Returns `nil` when there is no HTML, when the importer fails
    /// (rare but possible with malformed payloads), or when the
    /// payload is implausibly large (>1 MiB) — at that point the
    /// importer cost dwarfs any reading benefit.
    private nonisolated static func renderHTML(
        _ html: String?,
        useRichRenderer: Bool,
        allowRemoteContent: Bool,
        stripTrackingPixels: Bool
    ) async -> AttributedString? {
        guard MessageHTMLRenderPolicy.shouldImportAttributedHTML(
            html,
            useRichRenderer: useRichRenderer,
            allowRemoteContent: allowRemoteContent
        ) else { return nil }
        // With remote content allowed and pixel removal enabled, trackers go before import (#299).
        let importHTML = html.map {
            MessageHTMLImportPolicy.prepareForRemoteContentImport(
                $0,
                allowRemoteContent: allowRemoteContent,
                stripTrackingPixels: stripTrackingPixels
            )
        }
        return await MessageHTMLImporter.importAttributedHTML(importHTML)
    }
}

private struct DeferredReaderContextMenu<MenuContent: View>: View {
    @ViewBuilder let buildMenu: () -> MenuContent

    var body: some View {
        buildMenu()
    }
}

private struct MessageDetailLinkOpenURLModifier: ViewModifier {
    @Environment(\.openURL) private var openURL

    let analysis: MessageSecurityAnalysis
    let onSuspiciousLink: (MessageSecurityLinkWarning) -> Void

    func body(content: Content) -> some View {
        content.environment(\.openURL, OpenURLAction { url in
            guard MessageLinkSchemePolicy.isDirectlyOpenable(url) else { return .handled }
            if let warning = analysis.warning(for: url) {
                onSuspiciousLink(warning)
            } else {
                openURL(url)
            }
            return .handled
        })
    }
}

private struct MessageDetailBodyLoadTimeoutError: LocalizedError {
    var errorDescription: String? {
        String(localized: "Message content is taking too long to load. Check the connection and try again.", bundle: .module)
    }
}

/// Takes the message's place when it can't be loaded.
struct MessageBodyErrorView: View {
    let message: String
    let onRetry: () -> Void

    var body: some View {
        let status = MessageDetailPresentation.bodyLoadErrorStatus(message)
        BrevEmptyState(
            title: status.title,
            message: status.subtitle,
            systemImage: status.icon,
            actionTitle: status.actionTitle,
            onAction: onRetry
        )
        .frame(minHeight: 260)
    }
}

/// A problem with one part of the message, between the parts that work.
struct MessageDetailStatusView: View {
    let status: MessageDetailStatus
    let onAction: () -> Void

    var body: some View {
        BrevInlineStatus(
            message: status.notice,
            tone: .danger,
            actionTitle: status.actionTitle,
            onAction: onAction,
            lineLimit: nil
        )
        .brevInlineStatusPlacement(.form)
    }
}

extension MessageDetailInlineStatus.Tone {
    var inlineStatusTone: BrevInlineStatusTone {
        switch self {
        case .danger:
            return .danger
        }
    }
}
