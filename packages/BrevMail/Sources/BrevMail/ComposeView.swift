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

import BrevAI
import BrevBackend
import BrevDesign
import BrevPlugins
import BrevSettings
import BrevThemes
import Foundation
import SwiftUI
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#elseif os(iOS)
import PhotosUI
import UIKit
#endif

#if os(iOS)
enum ComposeChromeControlKey: Hashable, Sendable {
    case cancel
    case send
    case scrollArea
    case attach
    case format
    case moreActions
}

struct ComposeChromeControlFramesKey: PreferenceKey {
    static let coordinateSpaceName = "compose.chrome"
    static let defaultValue: [ComposeChromeControlKey: CGRect] = [:]

    static func reduce(
        value: inout [ComposeChromeControlKey: CGRect],
        nextValue: () -> [ComposeChromeControlKey: CGRect]
    ) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

private extension View {
    func trackComposeChromeControl(_ key: ComposeChromeControlKey) -> some View {
        background(
            GeometryReader { proxy in
                Color.clear.preference(
                    key: ComposeChromeControlFramesKey.self,
                    value: [key: proxy.frame(in: .named(ComposeChromeControlFramesKey.coordinateSpaceName))]
                )
            }
        )
    }
}
#endif

/// Everything an autosave writes. A change to any of it schedules an autosave,
/// and closing compares it with the opening state (`ComposeCloseBaseline`).
struct ComposeAutoSaveFingerprint: Equatable {
    let senderID: String
    let identityID: String?
    let to: [String]
    let cc: [String]
    let bcc: [String]
    // A canonically equivalent subject can still be a literal edit.
    let subjectUTF16: [UInt16]
    var body: ComposeEditorBody
    let bodyFormat: ComposeBodyFormat
    var attachmentIDs: [UUID]
    let inlineImageCIDs: [String]
    let requestReadReceipt: Bool
    let remindIfNoReply: Bool
    let scheduledFor: Date?
    let securityMode: OutboundMessageSecurityMode
}

private struct ComposeAttachmentRetryRequiredError: LocalizedError {
    var errorDescription: String? {
        String(localized: "Retry or remove failed attachments before saving or sending.", bundle: .module)
    }
}

/// The account no longer has a file of this message, and staging it again did not help.
private struct ComposeMissingFileError: LocalizedError {
    var errorDescription: String? {
        String(
            localized: "An image or attachment in this message is no longer on this device. Remove it, add it again and try once more.",
            bundle: .module
        )
    }
}

enum ComposeRichTextCommand: CaseIterable {
    case bold
    case italic
    case underline
    case strikethrough
    case heading1
    case heading2
    case heading3
    case inlineCode
    case codeBlock
    case insertTable
    case insertLink
    case bulletedList
    case numberedList
    case insertImage
    case clearFormatting
    case undo
    case redo

    /// The iOS format bar: every text-level command the UIKit editor supports,
    /// plus inline image insertion via the Photos picker (handled outside this
    /// target — see `handleSelectedInlineImage`). Undo/redo come from the text
    /// view's own affordances.
    static var iosEssentials: [ComposeRichTextCommand] {
        [
            .bold, .italic, .underline, .strikethrough,
            .heading1, .heading2, .heading3,
            .inlineCode, .codeBlock, .insertTable,
            .bulletedList, .numberedList, .insertLink, .clearFormatting, .insertImage
        ]
    }

    var label: String {
        switch self {
        case .bold: return String(localized: "Bold", bundle: .module)
        case .italic: return String(localized: "Italic", bundle: .module)
        case .underline: return String(localized: "Underline", bundle: .module)
        case .strikethrough: return String(localized: "Strikethrough", bundle: .module)
        case .heading1: return String(localized: "Heading 1", bundle: .module)
        case .heading2: return String(localized: "Heading 2", bundle: .module)
        case .heading3: return String(localized: "Heading 3", bundle: .module)
        case .inlineCode: return String(localized: "Inline Code", bundle: .module)
        case .codeBlock: return String(localized: "Code Block", bundle: .module)
        case .insertTable: return String(localized: "Insert Table", bundle: .module)
        case .insertLink: return String(localized: "Insert Link", bundle: .module)
        case .bulletedList: return String(localized: "Bulleted List", bundle: .module)
        case .numberedList: return String(localized: "Numbered List", bundle: .module)
        case .insertImage: return String(localized: "Insert Image", bundle: .module)
        case .clearFormatting: return String(localized: "Clear Formatting", bundle: .module)
        case .undo: return String(localized: "Undo", bundle: .module)
        case .redo: return String(localized: "Redo", bundle: .module)
        }
    }

    var systemImage: String {
        switch self {
        case .bold: return "bold"
        case .italic: return "italic"
        case .underline: return "underline"
        case .strikethrough: return "strikethrough"
        case .heading1: return "textformat.size.larger"
        case .heading2: return "textformat.size"
        case .heading3: return "textformat.size.smaller"
        case .inlineCode: return "chevron.left.forwardslash.chevron.right"
        case .codeBlock: return "curlybraces"
        case .insertTable: return "tablecells"
        case .insertLink: return "link"
        case .bulletedList: return "list.bullet"
        case .numberedList: return "list.number"
        case .insertImage: return "photo"
        case .clearFormatting: return "eraser"
        case .undo: return "arrow.uturn.backward"
        case .redo: return "arrow.uturn.forward"
        }
    }

    #if os(macOS)
    /// The responder-chain action the macOS Format menu sends for this command.
    var actionSelector: Selector {
        switch self {
        // AppKit's text view has no bold/italic action without a Font menu.
        case .bold: #selector(ComposeBodyEditorRichActions.brevToggleBold(_:))
        case .italic: #selector(ComposeBodyEditorRichActions.brevToggleItalic(_:))
        case .underline: #selector(NSTextView.underline(_:))
        case .strikethrough: #selector(ComposeBodyEditorRichActions.brevToggleStrikethrough(_:))
        case .heading1: #selector(ComposeBodyEditorRichActions.brevToggleHeading1(_:))
        case .heading2: #selector(ComposeBodyEditorRichActions.brevToggleHeading2(_:))
        case .heading3: #selector(ComposeBodyEditorRichActions.brevToggleHeading3(_:))
        case .inlineCode: #selector(ComposeBodyEditorRichActions.brevToggleInlineCode(_:))
        case .codeBlock: #selector(ComposeBodyEditorRichActions.brevToggleCodeBlock(_:))
        case .insertTable: #selector(ComposeBodyEditorRichActions.brevInsertTable(_:))
        // Handled by the Coordinator in ComposeBodyEditor via ComposeBodyEditorRichActions.
        case .insertLink: #selector(ComposeBodyEditorRichActions.brevInsertLink(_:))
        case .bulletedList: #selector(ComposeBodyEditorRichActions.brevToggleBulletedList(_:))
        case .numberedList: #selector(ComposeBodyEditorRichActions.brevToggleNumberedList(_:))
        case .insertImage: #selector(ComposeBodyEditorRichActions.brevInsertImage(_:))
        case .clearFormatting: #selector(ComposeBodyEditorRichActions.brevClearFormatting(_:))
        case .undo: Selector(("undo:"))
        case .redo: Selector(("redo:"))
        }
    }
    #endif

    @MainActor
    func perform(iosTarget: ComposeIOSRichTextTarget? = nil) {
        #if os(macOS)
        NSApp.sendAction(actionSelector, to: nil, from: nil)
        #else
        switch self {
        case .bold:
            iosTarget?.toggleBold()
        case .italic:
            iosTarget?.toggleItalic()
        case .underline:
            iosTarget?.toggleUnderline()
        case .strikethrough:
            iosTarget?.toggleStrikethrough()
        case .heading1:
            iosTarget?.toggleHeading(1)
        case .heading2:
            iosTarget?.toggleHeading(2)
        case .heading3:
            iosTarget?.toggleHeading(3)
        case .inlineCode:
            iosTarget?.toggleInlineCode()
        case .codeBlock:
            iosTarget?.toggleCodeBlock()
        case .insertTable:
            iosTarget?.insertTable()
        case .bulletedList:
            iosTarget?.toggleBulletedList()
        case .numberedList:
            iosTarget?.toggleNumberedList()
        case .clearFormatting:
            iosTarget?.clearFormatting()
        case .insertLink:
            iosTarget?.requestLinkSheet()
        // Unreachable: image insertion is intercepted by ComposeView's format
        // menu before it reaches this target and presents the Photos picker
        // instead (see `handleSelectedInlineImage`). Undo and redo use the
        // text view's own shake/keyboard affordances rather than the format bar.
        case .insertImage, .undo, .redo:
            break
        }
        #endif
    }
}

/// Compose sheet: To / Cc / Bcc / subject / body, send via the active
/// `MailBackend`. Recipients use chip fields with autocomplete; Cc/Bcc
/// stay progressive-disclosed until revealed or populated.
public struct ComposeView: View {
    @StateObject private var htmlPreviewWebViewStore = HTMLBodyWebViewStore()
    @Environment(\.brevTheme) private var theme
    @Environment(\.composeContactLookup) private var composeContactLookup
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.dismiss) private var dismiss
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    // Both follow Dynamic Type: a long label like "Subject" keeps to one line,
    // and rows with and without recipient chips stay equally tall.
    @ScaledMetric(relativeTo: .subheadline) private var scaledFieldLabelWidth = ComposeLayout.fieldLabelWidth
    @ScaledMetric(relativeTo: .body) private var scaledHeaderRowMinHeight = ComposeLayout.headerRowMinHeight
    #endif

    private let sourceID: MailSourceID?
    /// Backend and source that own `replyingTo` / `forwardingFrom`. Kept
    /// separate from `selectedComposeBackend` so cross-account recipient
    /// matching (or switching From:) never fetches the original message ID
    /// from the wrong account.
    private let quotedMessageBackend: any MailBackend
    private let quotedMessageSourceID: MailSourceID?
    private let senderOptions: [ComposeSenderOption]
    private let senderSections: [MailSourceSection]
    private let fallbackSenderOption: ComposeSenderOption
    private let backendForSenderSource: @MainActor (MailSourceID?) -> any MailBackend
    private let replyingTo: MessageHeader?
    private let replyMode: ComposeReplyMode
    private let forwardingFrom: MessageHeader?
    private let prefill: ComposePrefill?
    private let recoveredDraft: ComposeDraftRecoverySnapshot?
    private let recoveryDefaults: UserDefaults
    private let openDrafts: ComposeOpenDrafts
    private let existingDraftIsServerSourced: Bool
    /// The already-saved draft this compose session re-opened, when present.
    /// Threading metadata and scheduled send are carried forward on save;
    /// restored attachment rows own their staging IDs and explicit removals.
    @State private var restoredDraft: Draft?
    @State private var draftRestorationError: String?
    @State private var isDraftRestorationPending: Bool
    @State private var draftRestorationTask: Task<Void, Never>?
    @State private var isDraftRestorationCancelled = false
    @State private var restoredBody: ComposeRestoredBody?
    private let aiBackend: (any AIBackend)?
    private let memoryStore: AgentMemoryStore?
    private let backendSupportsAIWriter: Bool
    private let defaultSenderOptionID: String
    private let signatureContext: ComposeSignatureContext?
    private let composeSecurityDefaults: ComposeSecurityDefaultState
    private let hasTrustedSigningIdentity: Bool
    private let hasTrustedEncryptionIdentity: Bool
    private let isWorkBlocked: Bool
    /// The opt-in Google Drive attachment feature; nil hides the
    /// Drive menu entry (#14).
    private let driveFeature: GoogleDriveFeature?
    private let onClose: (() -> Void)?
    private let onDiscard: (() -> Void)?
    /// A window or sheet of its own, or docked under the reader (#302).
    private let hostStyle: ComposeHostStyle
    private let onScopedCompletion: (ComposeCompletion, MailSourceID?) async -> Void

    private func onCompletion(_ completion: ComposeCompletion) async {
        await onScopedCompletion(completion, selectedComposeSourceID)
    }

    private let onAcceptedSend: ((Draft, SendResult, MailSourceID?, any MailBackend) async -> Void)?
    var inspection: ((ComposeView) -> Void)?

    @State private var to: [String] = []
    @State private var cc: [String] = []
    @State private var bcc: [String] = []
    @State private var toInputText = ""
    @State private var ccInputText = ""
    @State private var bccInputText = ""
    @State private var recipientSuggestions: RecipientSuggestionBatch?
    @State private var indexedRecipientSource: MailSourceID?
    @State private var showCc = false
    @State private var showBcc = false
    @State private var showFrom = false
    @State private var subject = ""
    @State private var editorBody = ComposeEditorBody(text: "", html: nil)
    @State private var bodyEditRevision: UInt64 = 0
    @State private var autoSaveCoalesceTask: Task<Void, Never>?
    @State private var hasUnreconciledBodyEdit = false
    private var bodyText: String {
        get { editorBody.text }
        nonmutating set {
            editorBody.text = newValue
            bodyEditRevision &+= 1
            hasUnreconciledBodyEdit = true
        }
    }

    private var bodyHTML: String? {
        get { editorBody.html }
        nonmutating set {
            editorBody.html = newValue
            bodyEditRevision &+= 1
        }
    }

    @State private var cursorBox = ComposeBodyCursorBox()
    private var bodySelection: ComposeBodyTextSelection? {
        get { cursorBox.selection }
        nonmutating set { cursorBox.setSelection(newValue) }
    }

    private var bodyInsertionPoint: ComposeBodyInsertionPoint? {
        get { cursorBox.insertionPoint }
        nonmutating set { cursorBox.insertionPoint = newValue }
    }

    @State private var isSending = false
    @State private var isSavingDraft = false
    @State private(set) var errorMessage: String?
    @State private var draftID = UUID().uuidString
    @State private var savedDraftRemoteID: String?
    @State private var hasCompletedExplicitOperation = false
    @State private var autoSaveDraftTask: Task<Void, Never>?
    @State private var nextComposeOperationRequestID = 0
    @State private var activeComposeOperationRequest: ComposeOperationRequest?
    @State private var pendingAttachments: [PendingAttachment] = []
    /// The original message's files that a forward does not have yet.
    @State private var forwardedFiles: ComposeForwardedFiles
    @State private var didImportPrefillAttachments = false
    @State private var isPickingFile = false
    @State private var insertFileInline = false
    /// Presents the Google Drive attach sheet (opt-in, picker, choice).
    @State private var isPresentingDriveAttach = false
    /// True while a file drag hovers the compose window; drives the drop highlight.
    @State private var isDropTargeted = false
    @State private var isAIWorking = false
    @State private var activeAIShortcutRequest: ComposeAIShortcutRequest?
    @State private var nextAIPreviewID = 0
    @State private var aiPreview: ComposeAIPreviewState?
    @State private var showAIConsent = false
    @State private var showAIPromptDraft = false
    @State private var aiPromptDraftText = ""
    /// The docked reply's "Describe your reply" text (#302).
    @State private var inlineReplyDescription = ""
    @State private var selectedSignatureID: String?
    @State private var insertedSignatureBody: String?
    /// Signed compose body seeded at open for reply/forward. Used to upgrade
    /// the quote from a decoded `MessageBody` without clobbering user edits.
    @State private var provisionalSignedBody: String?
    /// Read-only quoted-original region of the body for reply/forward sessions.
    @State private var quoteProtection: ComposeQuoteProtection?
    /// The text Brev quoted in a new reply or forward. Anything else in the body is the user's.
    @State private var quotedOriginal: String?
    @State private var isQuotedBodyUpgradePending: Bool
    @State private var pendingSendGuardWarning: ComposeSendGuardWarning?
    @State private var signMessage: Bool
    @State private var encryptMessage: Bool
    @State private var hasExplicitSecuritySelection = false
    @State private var requestReadReceipt = false
    @State private var remindIfNoReply: Bool
    @State private var aliases: [ServerAlias] = []
    @State private var selectedAliasID: String?
    /// What `MailBackend.fallbackIdentityID()` answered. Brev chose it, so it is not one of the user's edits.
    @State private var fallbackAliasID: String?
    @State private var currentSignatureContext: ComposeSignatureContext?
    @State private var scheduledSendDate: Date?
    @State private var isScheduleSheetPresented = false
    @State private var selectedSenderID: String

    /// Keyboard focus for the header fields; the body is a UIKit text view and
    /// is driven through `bodyFocusRequest` instead.
    @FocusState private var focusedField: ComposeFocusField?
    @State private var bodyFocusRequest: ComposeBodyFocusRequest?
    @State private var didApplyInitialFocus = false
    /// Records the most recent programmatic focus target for unit tests where
    /// `@FocusState` has no active `UIWindowScene`.
    @State private(set) var lastRequestedFocusField: ComposeFocusField?
    /// What the session opened with, so Cancel can tell an edited draft from
    /// an untouched one. Captured on first appearance.
    @State private var dismissalBaseline: ComposeDismissalContent?
    /// What the session opened with beyond the visible content (sender,
    /// formatting, attachments, options), for the Mac close.
    @State private var closeBaseline: ComposeCloseBaseline?
    #if os(iOS)
    @Environment(\.scenePhase) private var scenePhase
    @State private var isSheetPresentationSettled = false
    @State private var showsCancelOptions = false
    @State private var showsDiscardConfirmation = false
    @State private var isAttachPhotoPickerPresented = false
    @State private var selectedAttachmentPhotos: [PhotosPickerItem] = []
    @State private var isCameraPresented = false
    @State private var isDocumentScannerPresented = false
    @ScaledMetric(relativeTo: .body) private var toolbarIconPointSize: CGFloat = 17
    @ScaledMetric(relativeTo: .body) private var toolbarButtonScale: CGFloat = 1
    #endif

    // Draft autosave is driven by the inactivity task below. Keeping one
    // driver avoids a second 30-second timer racing the same save path.
    @State private var draftRecoveryNotice: ComposeDraftRecoveryNotice?
    /// True while this window holds a recovered new message; false once a
    /// refused recovery has been replaced by a blank message.
    @State private var isRecoverySession: Bool

    // #150 Compose templates
    @State private var showTemplatePicker = false
    @State private var templateSettings = MessageTemplateSettings.load()

    // #155 Undo-send
    @State private var pendingUndoSendTask: Task<Void, Never>?
    @State private var pendingUndoSendCountdown = 0
    @State private var pendingUndoSendProgress = 0.0
    @State private var pendingUndoSendStartedAt: TimeInterval?
    @State private var pendingUndoSendDuration: TimeInterval = 0
    /// An Undo Send delay of 0 is starting the send without a countdown.
    @State private var isStartingImmediateSend = false

    /// Reference-backed inline-attachment and autosave session state so `close()`
    /// dismissal saves can serialize behind an in-flight autosave, reuse its
    /// remote draft ID, and read staged inline IDs even after SwiftUI detaches
    /// `@State` in `.onDisappear`.
    private final class InlineAttachmentSessionState: ComposeDraftHolder {
        var isDismissalSaveInFlight = false
        // The tracked save owns recovery cleanup even if it finishes before onDisappear.
        var dismissalOwnsRecovery = false
        /// The editor went away; a save still running then does its cleanup.
        var isEditorGone = false
        /// Saves, sends and deletes of the draft that still run.
        var runningWrites = 0
        #if os(macOS)
        weak var window: NSWindow?
        #endif
        var staged: [String: ComposeStagedInlineAttachment] = [:]
        /// The new ID of each file that was staged again because the account no longer had it.
        var restagedIDs: [String: String] = [:]
        /// The original message, loaded once for the quote and the files of a forward.
        var quotedOriginalTask: Task<MessageBody?, Never>?
        /// The files of a compose that closed, for its closing saves: files of the original message that arrive
        /// later are added, and a file that is in the draft already is not uploaded again.
        var closingFiles: [PendingAttachment] = []
        var activeAutoSaveTask: Task<Void, Never>?
        var latestSavedRemoteID: String?
        /// A save or send handed the draft to the account. A failed one counts too: the account can keep its text.
        var attemptedPersistence = false
        /// What the account holds now, for the decision whether anything is left to save.
        var accountCopy = ComposeAccountCopy.asOpened
        /// What this compose opened, last saved or tried to write since. The account can keep a failed
        /// write too. Any other stored version comes from another mail app.
        var knownVersions: [Draft] = []

        /// This compose wrote its draft, tried to, or is writing it.
        var hasWrittenDraft: Bool {
            attemptedPersistence || activeAutoSaveTask != nil
        }

        /// The ID the account now has for the file first staged as `id`.
        func currentAttachmentID(_ id: String) -> String {
            var id = id
            while let newer = restagedIDs[id] {
                id = newer
            }
            return id
        }

        func markClosingFileUploaded(id: PendingAttachment.ID, remoteID: String) {
            guard let index = closingFiles.firstIndex(where: { $0.id == id }) else { return }
            closingFiles[index] = ComposeAttachmentUploadState.markUploaded(closingFiles[index], remoteID: remoteID)
        }

        /// Only on the Mac. An iPhone shows one composer, and iPadOS arranges its own windows.
        @MainActor
        func bringForward() {
            #if os(macOS)
            guard let window, window.isVisible || window.isMiniaturized else { return }
            window.deminiaturize(nil)
            window.makeKeyAndOrderFront(nil)
            #endif
        }
    }

    /// Synchronously captured editor/draft state at `close()` time so a dismissal
    /// save that waits for an in-flight autosave still persists the final edits
    /// even after SwiftUI tears down the mounted editor.
    private struct DismissalSaveSnapshot {
        let draft: Draft
        let cidSourceHTML: String
        let activeCIDs: Set<String>
    }

    // #251 Rich-compose: inline images + link sheet
    /// Owned here so the same registry lives for the whole compose session.
    /// Passed down into `ComposeBodyEditor` so the Coordinator can stage images.
    @State private var inlineImageRegistry = ComposeInlineImageRegistry()
    @State private var inlineAttachmentSession = InlineAttachmentSessionState()
    /// Bridges the mounted platform editor so save/send can publish the latest
    /// coalesced HTML snapshot before building a draft.
    @State private var htmlPublicationFlushBox = ComposeHTMLPublicationFlushBox()
    @State private var linkSheetInput: ComposeLinkSheetInput?
    /// Bridges the iOS formatting toolbar to the active UITextView coordinator.
    @State private var iosRichTextTargetBox = ComposeIOSRichTextTargetBox()
    @State private var macRichTextTargetBox = ComposeMacRichTextTargetBox()
    #if os(iOS)
    @State private var isInlineImagePickerPresented = false
    @State private var selectedInlineImageItem: PhotosPickerItem?
    #endif
    #if os(macOS)
    @State private var showsHTMLPreview = false
    @State private var showsFormattingBar = false
    #endif

    @AppStorage(ComposeBodyAppearance.storageKey) private var bodyAppearanceRaw = ComposeBodyAppearance.system.rawValue
    @AppStorage("compose.messageFormat") private var composeMessageFormatRaw = "automatic"
    @AppStorage(ComposeTextCheckingPolicy.storageKey) private var textCheckingEnabled = ComposeTextCheckingPolicy.defaultIsEnabled
    // Compose follows the reader's font (ADR-0086).
    @SectionFontFamily(.reader) private var composeFontFamily
    @AppStorage(MailboxViewPreferenceKey.listDensity) private var interfaceDensityRaw = MailboxListDensity.platformDefault
        .rawValue
    @AppStorage(MailboxViewPreferenceKey.textSize) private var mailboxTextSizeRaw = MailboxTextSize.medium.rawValue
    @AppStorage(MessageTrackingPixelPreference.storageKey)
    private var stripTrackingPixels = MessageTrackingPixelPreference.enabledByDefault
    @AppStorage(AIWriterSettings.Key.isEnabled) private var aiEnabled = false
    @AppStorage(AIWriterSettings.Key.consentGiven) private var aiConsentGiven = false

    public init(
        backend: any MailBackend,
        sourceID: MailSourceID? = nil,
        from: BrevAccount,
        replyingTo: MessageHeader? = nil,
        replyMode: ComposeReplyMode = .sender,
        forwardingFrom: MessageHeader? = nil,
        prefill: ComposePrefill? = nil,
        recoveredDraft: ComposeDraftRecoverySnapshot? = nil,
        existingDraft: Draft? = nil,
        existingDraftAttachments: [MIMEMessageAttachment] = [],
        existingDraftIsServerSourced: Bool = false,
        aiBackend: (any AIBackend)? = nil,
        memoryStore: AgentMemoryStore? = nil,
        backendSupportsAIWriter: Bool? = nil,
        signatureContext: ComposeSignatureContext? = nil,
        composeSecurityDefaults: ComposeSecurityDefaultState = .disabled,
        hasTrustedSigningIdentity: Bool = false,
        hasTrustedEncryptionIdentity: Bool = false,
        isWorkBlocked: Bool = false,
        driveFeature: GoogleDriveFeature? = nil,
        onClose: (() -> Void)? = nil,
        onAcceptedSend: ((Draft, SendResult, MailSourceID?, any MailBackend) async -> Void)? = nil,
        onCompletion: @escaping (ComposeCompletion) async -> Void = { _ in }
    ) {
        self.init(
            backend: backend,
            sourceID: sourceID,
            from: Correspondent(name: from.displayName, email: from.emailAddress),
            replyingTo: replyingTo,
            replyMode: replyMode,
            forwardingFrom: forwardingFrom,
            prefill: prefill,
            recoveredDraft: recoveredDraft,
            existingDraft: existingDraft,
            existingDraftAttachments: existingDraftAttachments,
            existingDraftIsServerSourced: existingDraftIsServerSourced,
            aiBackend: aiBackend,
            memoryStore: memoryStore,
            backendSupportsAIWriter: backendSupportsAIWriter,
            signatureContext: signatureContext,
            composeSecurityDefaults: composeSecurityDefaults,
            hasTrustedSigningIdentity: hasTrustedSigningIdentity,
            hasTrustedEncryptionIdentity: hasTrustedEncryptionIdentity,
            isWorkBlocked: isWorkBlocked,
            driveFeature: driveFeature,
            onClose: onClose,
            onAcceptedSend: onAcceptedSend,
            onCompletion: onCompletion
        )
    }

    public init(
        backend: any MailBackend,
        sourceID: MailSourceID? = nil,
        from: Correspondent,
        replyingTo: MessageHeader? = nil,
        replyMode: ComposeReplyMode = .sender,
        forwardingFrom: MessageHeader? = nil,
        prefill: ComposePrefill? = nil,
        recoveredDraft: ComposeDraftRecoverySnapshot? = nil,
        existingDraft: Draft? = nil,
        existingDraftAttachments: [MIMEMessageAttachment] = [],
        existingDraftIsServerSourced: Bool = false,
        aiBackend: (any AIBackend)? = nil,
        memoryStore: AgentMemoryStore? = nil,
        backendSupportsAIWriter: Bool? = nil,
        signatureContext: ComposeSignatureContext? = nil,
        composeSecurityDefaults: ComposeSecurityDefaultState = .disabled,
        hasTrustedSigningIdentity: Bool = false,
        hasTrustedEncryptionIdentity: Bool = false,
        isWorkBlocked: Bool = false,
        driveFeature: GoogleDriveFeature? = nil,
        onClose: (() -> Void)? = nil,
        onAcceptedSend: ((Draft, SendResult, MailSourceID?, any MailBackend) async -> Void)? = nil,
        onCompletion: @escaping (ComposeCompletion) async -> Void = { _ in }
    ) {
        self.init(
            backend: backend,
            sourceID: sourceID,
            from: from,
            senderOptions: [],
            initialSenderOption: nil,
            backendForSenderSource: nil,
            replyingTo: replyingTo,
            replyMode: replyMode,
            forwardingFrom: forwardingFrom,
            prefill: prefill,
            recoveredDraft: recoveredDraft,
            existingDraft: existingDraft,
            existingDraftAttachments: existingDraftAttachments,
            existingDraftIsServerSourced: existingDraftIsServerSourced,
            aiBackend: aiBackend,
            memoryStore: memoryStore,
            backendSupportsAIWriter: backendSupportsAIWriter,
            signatureContext: signatureContext,
            composeSecurityDefaults: composeSecurityDefaults,
            hasTrustedSigningIdentity: hasTrustedSigningIdentity,
            hasTrustedEncryptionIdentity: hasTrustedEncryptionIdentity,
            isWorkBlocked: isWorkBlocked,
            driveFeature: driveFeature,
            onClose: onClose,
            onAcceptedSend: onAcceptedSend,
            onCompletion: { completion, _ in await onCompletion(completion) }
        )
    }

    init(
        backend: any MailBackend,
        sourceID: MailSourceID? = nil,
        quotedMessageBackend: (any MailBackend)? = nil,
        quotedMessageSourceID: MailSourceID? = nil,
        from: Correspondent,
        senderOptions: [ComposeSenderOption],
        senderSections: [MailSourceSection] = [],
        initialSenderOption: ComposeSenderOption? = nil,
        backendForSenderSource: (@MainActor (MailSourceID?) -> any MailBackend)? = nil,
        replyingTo: MessageHeader? = nil,
        replyMode: ComposeReplyMode = .sender,
        forwardingFrom: MessageHeader? = nil,
        prefill: ComposePrefill? = nil,
        recoveredDraft: ComposeDraftRecoverySnapshot? = nil,
        /// An already-saved draft being re-opened for editing (activating a
        /// message inside the Drafts folder). Retains threading and scheduled
        /// send state; attachment payloads must be resolved before presentation.
        existingDraft: Draft? = nil,
        /// Complete, source-owned local payloads in the draft's staging-ID order.
        existingDraftAttachments: [MIMEMessageAttachment] = [],
        existingDraftIsServerSourced: Bool = false,
        aiBackend: (any AIBackend)? = nil,
        memoryStore: AgentMemoryStore? = nil,
        backendSupportsAIWriter: Bool? = nil,
        signatureContext: ComposeSignatureContext? = nil,
        composeSecurityDefaults: ComposeSecurityDefaultState = .disabled,
        hasTrustedSigningIdentity: Bool = false,
        hasTrustedEncryptionIdentity: Bool = false,
        isWorkBlocked: Bool = false,
        driveFeature: GoogleDriveFeature? = nil,
        /// Where new-message recovery records live; tests pass an isolated suite.
        recoveryDefaults: UserDefaults = .standard,
        /// The drafts open in any window; tests pass a list of their own.
        openDrafts: ComposeOpenDrafts? = nil,
        hostStyle: ComposeHostStyle = .window,
        /// An AI Writer preview to show at once; snapshot tests use it.
        initialAIPreview: ComposeAIPreviewState? = nil,
        onClose: (() -> Void)? = nil,
        onDiscard: (() -> Void)? = nil,
        onAcceptedSend: ((Draft, SendResult, MailSourceID?, any MailBackend) async -> Void)? = nil,
        onCompletion: @escaping (ComposeCompletion, MailSourceID?) async -> Void = { _, _ in }
    ) {
        self.recoveryDefaults = recoveryDefaults
        self.openDrafts = openDrafts ?? .shared
        self.hostStyle = hostStyle
        _aiPreview = State(initialValue: initialAIPreview)
        let fallbackSenderOption = Self.fallbackSenderOption(
            backend: backend,
            sourceID: sourceID,
            from: from
        )
        let resolvedSenderOptions = senderOptions.isEmpty ? [fallbackSenderOption] : senderOptions
        let selectedSenderOption = initialSenderOption.flatMap { initial in
            resolvedSenderOptions.first { $0.id == initial.id }
        } ?? resolvedSenderOptions.first(where: { $0.sourceID == sourceID }) ?? resolvedSenderOptions.first
            ?? fallbackSenderOption

        self.sourceID = sourceID
        self.quotedMessageBackend = quotedMessageBackend ?? backend
        self.quotedMessageSourceID = quotedMessageBackend != nil
            ? quotedMessageSourceID
            : (quotedMessageSourceID ?? sourceID)
        self.senderOptions = resolvedSenderOptions
        self.senderSections = senderSections
        self.fallbackSenderOption = fallbackSenderOption
        defaultSenderOptionID = selectedSenderOption.id
        self.backendForSenderSource = backendForSenderSource ?? { _ in backend }
        self.replyingTo = replyingTo
        self.replyMode = replyMode
        self.forwardingFrom = forwardingFrom
        self.prefill = prefill
        // A mail link or share request belongs to its own message. Never seed
        // it with another draft's recipients or import its files into recovery.
        let recoveredDraft = prefill?.isEmpty == false ? nil : recoveredDraft
        self.recoveredDraft = recoveredDraft
        // Preserve the sender shown by the bar immediately, including opaque
        // provider IDs, without touching an existing or recovered draft.
        if replyingTo != nil, existingDraft == nil, recoveredDraft == nil, let alias = prefill?.quickReplyAlias {
            _aliases = State(initialValue: [alias])
            _selectedAliasID = State(initialValue: alias.id)
        }
        self.existingDraftIsServerSourced = existingDraftIsServerSourced
        self.memoryStore = memoryStore
        _restoredDraft = State(initialValue: existingDraft)
        let draftRestorationError = existingDraft.flatMap {
            ComposeDraftRestoration.validationError(draft: $0, attachments: existingDraftAttachments)
        }
        _draftRestorationError = State(initialValue: draftRestorationError)
        _isDraftRestorationPending = State(initialValue: existingDraft != nil || recoveredDraft != nil)
        _pendingAttachments = State(initialValue: draftRestorationError == nil && existingDraft != nil
            ? ComposeDraftRestoration.pendingAttachments(from: existingDraftAttachments) : [])
        // A saved or recovered forward has its own files, without those the user removed.
        _forwardedFiles = State(initialValue: ComposeForwardedFiles(
            of: existingDraft == nil && recoveredDraft == nil ? forwardingFrom : nil
        ))
        _errorMessage = State(initialValue: draftRestorationError)
        self.aiBackend = aiBackend
        self.backendSupportsAIWriter = backendSupportsAIWriter ?? backend.capabilities.contains(.aiWriter)
        self.signatureContext = signatureContext
        self.composeSecurityDefaults = composeSecurityDefaults
        self.hasTrustedSigningIdentity = hasTrustedSigningIdentity
        self.hasTrustedEncryptionIdentity = hasTrustedEncryptionIdentity
        self.isWorkBlocked = isWorkBlocked
        self.driveFeature = driveFeature
        self.onClose = onClose
        self.onDiscard = onDiscard
        onScopedCompletion = onCompletion
        self.onAcceptedSend = onAcceptedSend
        let initialBodyText: String
        if let replyingTo {
            _to = State(initialValue: prefill?.quickReplyRecipients ?? ComposeReplyResolver.recipients(
                for: replyingTo,
                mode: replyMode,
                accountEmail: from.email
            ))
            _subject = State(initialValue: ComposeReplyFormatter.subject(for: replyingTo.subject))
            let placement = ComposeReplyQuotePlacement.load()
            let replyBody = ComposeReplyFormatter.body(for: replyingTo, placement: placement)
            initialBodyText = ComposeReplyPrefillPolicy.bodyText(
                prefillBodyText: prefill?.bodyText,
                replyBody: replyBody,
                placement: placement
            )
            _quotedOriginal = State(initialValue: replyBody.trimmingCharacters(in: .whitespacesAndNewlines))
            _quoteProtection = State(initialValue: ComposeQuoteProtection(
                marker: ComposeReplyFormatter.quoteMarker(for: replyingTo),
                edge: placement == .belowReply ? .bottom : .top
            ))
        } else if let forwardingFrom {
            _subject = State(initialValue: ComposeForwardFormatter.subject(for: forwardingFrom.subject))
            initialBodyText = ComposeForwardFormatter.body(for: forwardingFrom)
            _quotedOriginal = State(initialValue: initialBodyText.trimmingCharacters(in: .whitespacesAndNewlines))
            _quoteProtection = State(initialValue: ComposeQuoteProtection(
                marker: ComposeForwardFormatter.quoteMarker,
                edge: .bottom
            ))
        } else if let existingDraft {
            _to = State(initialValue: existingDraft.to.map(\.email))
            _cc = State(initialValue: existingDraft.cc.map(\.email))
            _bcc = State(initialValue: existingDraft.bcc.map(\.email))
            _subject = State(initialValue: existingDraft.subject)
            _draftID = State(initialValue: existingDraft.id)
            _savedDraftRemoteID = State(initialValue: existingDraft.remoteID)
            _scheduledSendDate = State(initialValue: existingDraft.scheduledFor)
            initialBodyText = ComposeHTMLBodyPolicy.editorText(fromStoredHTML: existingDraft.htmlBody)
        } else if let recoveredDraft {
            _to = State(initialValue: recoveredDraft.to)
            _cc = State(initialValue: recoveredDraft.cc)
            _bcc = State(initialValue: recoveredDraft.bcc)
            _subject = State(initialValue: recoveredDraft.subject)
            _draftID = State(initialValue: recoveredDraft.draftID)
            _savedDraftRemoteID = State(initialValue: recoveredDraft.remoteID)
            initialBodyText = recoveredDraft.bodyText
        } else if let prefill {
            _to = State(initialValue: prefill.to)
            _cc = State(initialValue: prefill.cc)
            _bcc = State(initialValue: prefill.bcc)
            _subject = State(initialValue: prefill.subject)
            initialBodyText = prefill.bodyText
        } else {
            initialBodyText = ""
        }
        let initialSignature = recoveredDraft == nil && existingDraft == nil
            ? signatureContext?.selectedSignature : nil
        let signedInitialBody = ComposeSignatureBodyPolicy.body(
            afterSelecting: initialSignature?.body,
            in: initialBodyText,
            replacing: nil
        )
        _editorBody = State(initialValue: ComposeEditorBody(text: signedInitialBody, html: nil))
        _selectedSignatureID = State(initialValue: initialSignature?.id)
        _insertedSignatureBody = State(initialValue: ComposeSignatureBodyPolicy.managedSignatureBody(
            from: initialSignature?.body
        ))
        // Only reply/forward start with a provisional snippet-backed quote that
        // may later be replaced by a CTE-decoded MessageBody.
        if recoveredDraft == nil, existingDraft == nil,
           replyingTo != nil || forwardingFrom != nil {
            _provisionalSignedBody = State(initialValue: signedInitialBody)
        } else {
            _provisionalSignedBody = State(initialValue: nil)
        }
        _isQuotedBodyUpgradePending = State(
            initialValue: ComposeQuotedBodyUpgradePolicy.initiallyPending(
                hasRecoveredDraft: recoveredDraft != nil,
                isReplyOrForward: replyingTo != nil || forwardingFrom != nil
            )
        )
        let initialSecurityDefaults = composeSecurityDefaults.gated(by: backend.extendedCapabilities)
        _signMessage = State(initialValue: initialSecurityDefaults.shouldSignByDefault)
        _encryptMessage = State(initialValue: initialSecurityDefaults.shouldEncryptByDefault)
        _draftRecoveryNotice = State(initialValue: nil)
        _isRecoverySession = State(initialValue: recoveredDraft != nil)
        _currentSignatureContext = State(initialValue: signatureContext)
        _selectedSenderID = State(initialValue: selectedSenderOption.id)
        _remindIfNoReply = State(initialValue: existingDraft?.followUpRequest != nil)
    }

    private static func fallbackSenderOption(
        backend: any MailBackend,
        sourceID: MailSourceID?,
        from: Correspondent
    ) -> ComposeSenderOption {
        ComposeSenderOption(
            sourceID: sourceID,
            accountID: backend.account.id,
            displayName: from.name,
            email: from.email,
            subtitle: backend.account.backendDisplayName
        )
    }

    public var body: some View {
        _ = inspection?(self)
        let content = composeSurfaceContainer
            .brevDesktopSizing()
            .overlay { dropHighlight }
            .onDrop(of: ComposeAttachmentDrop.acceptedContentTypes, isTargeted: $isDropTargeted) { providers in
                handleDrop(providers)
            }
            .frame(minWidth: frameMetrics.minWidth, minHeight: frameMetrics.minHeight)
            // On compact iOS, sheet presentations size to the content's
            // *ideal* width. TextField/UITextView adaptors report their
            // intrinsic text width as ideal, which at accessibility text
            // sizes exceeds the viewport and pushes Close/Send/More off
            // screen (#49). Capping the ideal width keeps the sheet
            // inside the phone; finite proposals (the actual sheet frame)
            // are unaffected.
            .frame(idealWidth: composeLayoutPlatform == .compactIOS
                || composeLayoutPlatform == .compactIOSAccessibility
                ? ComposeLayout.compactSheetIdealWidth : nil)
            .accessibilityAddTraits(hostStyle == .inline ? [] : .isModal)
            // The docked reply lives in the main window: it must not restyle
            // that window, retitle it or take over its toolbar.
            .modifier(ComposeWindowTranslucency(isEnabled: hostStyle == .window))
        #if os(macOS)
            // Tab reaches the banner's button only when keyboard navigation is on in System Settings.
            .onExitCommand(perform: shownErrorMessage == nil ? nil : dismissError)
            .background(ComposeWindowReader { [inlineAttachmentSession] in inlineAttachmentSession.window = $0 })
            .background {
                if hostStyle == .window {
                    ZStack {
                        ComposeWindowTitleBridge(title: windowTitle)
                        ComposeNativeToolbarContentBridge(
                            items: [
                                MacComposeToolbarItemIdentifier.send: AnyView(sendButton),
                                MacComposeToolbarItemIdentifier.scheduleSend: AnyView(macToolbarScheduleSendButton),
                                MacComposeToolbarItemIdentifier.format: AnyView(macWindowFormatToggleButton),
                                MacComposeToolbarItemIdentifier.attachment: AnyView(macAttachmentTools),
                                MacComposeToolbarItemIdentifier.more: AnyView(composeSecondaryActionsMenu)
                            ],
                            theme: theme,
                            sendAction: isSendButtonDisabled ? nil : performSendButtonAction,
                            windowCloseAction: { handleMacCloseRequest($0) }
                        )
                    }
                    .frame(width: 0, height: 0)
                } else {
                    // The docked reply has no window of its own: closing the
                    // main window or quitting saves it the same way.
                    MacDockedComposeTeardownBridge { handleMacCloseRequest(.teardown) }
                        .frame(width: 0, height: 0)
                }
            }
        #endif
            .sheet(isPresented: $isPresentingDriveAttach) {
                if let driveFeature {
                    GoogleDriveAttachSheet(
                        account: selectedComposeBackend.account,
                        feature: driveFeature
                    ) { result in
                        Task { await attachDriveResult(result) }
                    }
                    .brevSheetAppearance(theme)
                }
            }
            .task {
                await restoreDraftIfNeeded()
                guard !restorationBlocksWork else { return }
                await loadAliases()
                await reloadServerSignaturesIfPossible()
                defer { isQuotedBodyUpgradePending = false }
                await upgradeQuotedOriginalBodyIfNeeded()
            }
            .task {
                loadForwardedFiles()
                await importPrefillAttachmentsIfNeeded()
            }
            .task(id: activeComposeSourceID) {
                await RecentRecipientRecorder.shared.recordCachedHistory(
                    backend: selectedComposeBackend, source: activeComposeSourceID, sections: senderSections
                )
                guard !Task.isCancelled else { return }
                indexedRecipientSource = activeComposeSourceID
            }
            .task(id: recipientSearch) {
                // SwiftUI can coalesce fast edits into one update. Read the live
                // field after debouncing so the final keystroke is included.
                if recipientSearch != nil {
                    try? await Task.sleep(for: .milliseconds(150))
                }
                await updateRecipientSuggestions(recipientSearch)
            }
            .sheet(isPresented: $isScheduleSheetPresented) {
                ScheduleSendSheet(
                    initiallyScheduledDate: scheduledSendDate,
                    onConfirm: { chosenDate in
                        scheduledSendDate = chosenDate
                    }
                )
                .brevSheetAppearance(theme)
            }
            .sheet(item: $linkSheetInput) { input in
                ComposeLinkSheet(
                    input: input,
                    onConfirm: { url, displayText in
                        applyLink(url: url, displayText: displayText)
                    },
                    onRemove: {
                        removeLink()
                    }
                )
                .brevSheetAppearance(theme)
            }
            .onAppear {
                inlineAttachmentSession.isEditorGone = false
                // A draft that another window has is refused when it is restored.
                if draftRestorationError == nil { try? claimDraft() }
                captureDismissalBaselineIfNeeded()
            }
        #if os(macOS)
            .task { await applyInitialFocusIfNeeded() }
        #endif
            .onDisappear {
                inlineAttachmentSession.isEditorGone = true
                if let request = inlineImageRegistry.pendingImport { inlineImageRegistry.finishImport(request) }
                // A dismissed editor ends recovery only after restoration succeeded.
                // If `close()` started a dismissal save, keep inline-image state
                // and operation validity intact until that task finishes.
                if !isDismissalSaveInFlight {
                    if !inlineAttachmentSession.dismissalOwnsRecovery {
                        forgetNewMessageRecovery(draftID: draftID, remoteID: savedDraftRemoteID)
                    }
                    endComposeSession()
                }
                cancelDraftRestoration()
                cancelAutoSaveDraftTask()
                pendingUndoSendTask?.cancel()
            }
            .onChange(of: autoSaveTriggerToken) {
                scheduleCoalescedAutoSaveObservation()
            }
            .modifier(ComposeFileImporter(
                isPickingFile: $isPickingFile,
                insertImage: insertFileInline,
                handleFilePick: handleFilePick
            ))
            .brevComposeHandoff(
                revision: handoffRevisionToken,
                backend: selectedComposeBackend
            ) {
                composeHandoffPayload
            }
            .modifier(ComposeAIConsentAlert(
                showAIConsent: $showAIConsent,
                aiEnabled: $aiEnabled,
                aiConsentGiven: $aiConsentGiven
            ))
            .modifier(ComposeAIPromptDraftAlert(
                isPresented: $showAIPromptDraft,
                prompt: $aiPromptDraftText,
                providerLabel: aiBackend?.transparencyLabel ?? ""
            ) { prompt in
                guard let aiBackend else { return }
                Task { await runAIPromptDraft(prompt, backend: aiBackend) }
            })
            .alert(item: $pendingSendGuardWarning) { warning in
                warning.alert { startSend(bypassingSendGuard: true) }
            }
        #if os(iOS)
        return content
            .onChange(of: scenePhase) { _, phase in
                if phase == .background { handleEnteredBackground() }
            }
            .onChange(of: restorationBlocksWork) { _, isBlocked in
                if !isBlocked { applyIOSInitialFocusIfReady() }
            }
            .photosPicker(
                isPresented: $isInlineImagePickerPresented,
                selection: $selectedInlineImageItem,
                matching: .images,
                preferredItemEncoding: .compatible
            )
            .onChange(of: selectedInlineImageItem) {
                if let item = selectedInlineImageItem { handleSelectedInlineImage(.photo(item)) }
            }
            // iOS Mail semantics: a draft with unsaved work cannot be swiped
            // away. The swipe is refused and routed to the same Delete/Save
            // choice as Cancel.
            .interactiveDismissDisabled(ComposeDismissalPolicy.blocksInteractiveDismissal(for: dismissalState))
            .background(
                ComposeDismissAttemptObserver(
                    shouldDismiss: {
                        !ComposeDismissalPolicy.blocksInteractiveDismissal(for: flushedDismissalState())
                    },
                    onAttempt: {
                        handleCancelRequest(
                            ComposeDismissalPolicy.decision(forAttemptedSwipeWith: flushedDismissalState())
                        )
                    },
                    onPresentationDidSettle: {
                        isSheetPresentationSettled = true
                        applyIOSInitialFocusIfReady()
                    }
                )
            )
            .fullScreenCover(isPresented: $isCameraPresented) {
                ComposeCameraPicker { data in
                    Task { await attachImages([ComposeAttachmentDrop.DroppedImage(data: data, type: .jpeg)]) }
                }
                .ignoresSafeArea()
            }
            .fullScreenCover(isPresented: $isDocumentScannerPresented) {
                ComposeDocumentScanner { pdfData in
                    Task { await attachScannedDocument(pdfData) }
                }
                .ignoresSafeArea()
            }
        #else
        return content
        #endif
    }

    private var composeHandoffPayload: HandoffComposePayload {
        HandoffComposePayload(
            accountID: selectedComposeBackend.account.id,
            to: handoffRecipients(chips: to, pendingInput: toInputText),
            cc: handoffRecipients(chips: cc, pendingInput: ccInputText),
            bcc: handoffRecipients(chips: bcc, pendingInput: bccInputText),
            subject: subject,
            body: bodyText,
            replyToMessageID: replyingTo?.rfcMessageID ?? restoredDraft?.inReplyToMessageID,
            threadID: replyingTo?.threadID ?? restoredDraft?.threadID
        )
    }

    private func handoffRecipients(chips: [String], pendingInput: String) -> [String] {
        let trimmed = pendingInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return chips }
        return chips + [trimmed]
    }

    private var frameMetrics: ComposeFrameMetrics {
        // Docked under the reader (#302), the dock decides the size.
        if hostStyle == .inline { return ComposeFrameMetrics(minWidth: nil, minHeight: nil) }
        return ComposeLayoutPolicy.frameMetrics(for: composeLayoutPlatform)
    }

    private var isCompactVerticalLayout: Bool {
        #if os(iOS)
        verticalSizeClass == .compact
        #else
        false
        #endif
    }

    private var usesScrollableFieldLayout: Bool {
        ComposeLayoutPolicy.usesScrollableFieldLayout(
            platform: composeLayoutPlatform,
            isCompactVertical: isCompactVerticalLayout
        )
    }

    private var toolbarMetrics: ComposeToolbarMetrics {
        ComposeLayoutPolicy.toolbarMetrics(
            for: composeLayoutPlatform,
            isCompactVertical: isCompactVerticalLayout
        )
    }

    private var composeLayoutPlatform: ComposeLayoutPlatform {
        #if os(iOS)
        ComposeLayoutPolicy.platform(
            horizontalSizeClassIsCompact: horizontalSizeClass == .compact,
            isAccessibilitySize: dynamicTypeSize.isAccessibilitySize,
            deviceClass: UIDevice.current.userInterfaceIdiom == .phone ? .phone : .pad,
            verticalSizeClassIsCompact: isCompactVerticalLayout
        )
        #else
        ComposeLayoutPolicy.platform(
            horizontalSizeClassIsCompact: false,
            isAccessibilitySize: false,
            deviceClass: .mac
        )
        #endif
    }

    private var denseChromeDynamicTypeRange: PartialRangeThrough<DynamicTypeSize> {
        ...DynamicTypeSize.xxxLarge
    }

    private var toolbarActionLayout: ComposeToolbarActionLayout {
        ComposePresentation.toolbarActionLayout(for: composeLayoutPlatform)
    }

    // MARK: - Sections

    /// Detached windows/sheets paint the full utility surface; the macOS docked
    /// inline reply floats as a crisp inset card with continuous 16 pt corners.
    @ViewBuilder
    private var composeSurfaceContainer: some View {
        #if os(macOS)
        if hostStyle == .inline {
            let cardShape = RoundedRectangle(cornerRadius: ComposeLayout.inlineCardCornerRadius, style: .continuous)
            composeContent
                .background(BrevWindowSurfaceBackground(role: .utility))
                .clipShape(cardShape)
                .overlay {
                    cardShape
                        .strokeBorder(theme.border.color, lineWidth: 1)
                }
                .shadow(
                    color: theme.textPrimary.color.opacity(theme.mode == .dark ? 0.30 : 0.08),
                    radius: 10,
                    x: 0,
                    y: 3
                )
                .padding(.horizontal, BrevSpacing.md)
                .padding(.vertical, BrevSpacing.sm)
        } else {
            composeContent
                .background(BrevWindowSurfaceBackground(role: .utility).ignoresSafeArea())
        }
        #else
        composeContent
            .background(BrevWindowSurfaceBackground(role: .utility).ignoresSafeArea())
        #endif
    }

    @ViewBuilder
    private var composeContent: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            if hostStyle == .inline {
                inlineActionBar
            }
            if showsInlineFieldsAndStarters {
                fieldPanel
                    .disabled(isBusy)
                if showsInlineReplyStarters {
                    inlineReplyStarters
                }
            }
            composeEditorContent
            if hostStyle == .inline {
                inlineBottomBar
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        #else
        // Keep one structural view tree across portrait, landscape, and
        // accessibility layouts so rotation never destroys/recreates the live
        // PlatformComposeBodyEditor (UITextView) or drops rich formatting (#366).
        VStack(spacing: 0) {
            toolbar
                .padding(.top, toolbarMetrics.topInset)
                .overlay(alignment: .bottom) {
                    if isCompactVerticalLayout {
                        BrevDivider()
                    }
                }
                .disabled(isBusy)
            GeometryReader { scrollArea in
                let scrolls = usesScrollableFieldLayout || recipientSuggestions != nil
                ScrollView {
                    VStack(spacing: 0) {
                        if isAccessibilityFieldLayout {
                            accessibilityTitle
                        }
                        fieldPanel
                            .fixedSize(horizontal: false, vertical: recipientSuggestions != nil)
                            .disabled(isBusy)
                        composeEditorContent
                    }
                    .frame(
                        maxWidth: .infinity,
                        minHeight: scrolls ? nil : scrollArea.size.height,
                        // Suggestions participate in the same scroll view as the fields.
                        // Never compress their hit targets under Subject or the editor.
                        maxHeight: scrolls ? nil : scrollArea.size.height,
                        alignment: .topLeading
                    )
                    // A vertical ScrollView measures its content at ideal
                    // width; intrinsic text widths (recipient/subject
                    // fields, the body editor) exceed the phone viewport
                    // at accessibility sizes and turn into horizontal
                    // scrolling/clipping (#49). Capping the ideal width
                    // keeps the column inside the sheet while finite
                    // proposals still stretch it to the real width.
                    .frame(idealWidth: isAccessibilityFieldLayout ? ComposeLayout.compactSheetIdealWidth : nil)
                }
                // Avoid `.scrollDisabled(!usesScrollableFieldLayout)`, which
                // propagates through the environment and disables nested
                // preview ScrollViews (`aiPreviewBody`,
                // `ComposePreservedQuoteSection`) in portrait (#366). Pinning
                // content height to `scrollArea.size.height` in portrait plus
                // `.scrollBounceBehavior(.basedOnSize)` keeps the outer scroll
                // view stationary while nested previews stay scrollable.
                .scrollBounceBehavior(.basedOnSize)
                .clipped()
                .scrollDismissesKeyboard(.interactively)
                .modifier(ComposeSoftTopScrollEdgeModifier())
            }
            .trackComposeChromeControl(.scrollArea)
            mobileUtilityToolbar
                .disabled(isBusy)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .coordinateSpace(name: ComposeChromeControlFramesKey.coordinateSpaceName)
        #endif
    }

    private var composeEditorContent: some View {
        VStack(spacing: 0) {
            draftRecoveryBanner
            undoSendBanner
            VStack(spacing: 0) {
                VStack(spacing: 0) {
                    attachmentsList
                    bodyField
                        .frame(
                            minHeight: ComposeLayoutPolicy.scrollableBodyMinHeight(
                                platform: composeLayoutPlatform,
                                isCompactVertical: isCompactVerticalLayout
                            )
                        )
                }
                .disabled(isBusy)
                aiPreviewPanel
                    // In the fixed-height dock the preview wins the space
                    // over the body editor (#302).
                    .layoutPriority(hostStyle == .inline ? 1 : 0)
            }
            scheduledSendBanner
            securityUnsupportedBackendBanner
            errorBanner
        }
    }

    /// Subtle accent outline shown while files are dragged over the window.
    @ViewBuilder
    private var dropHighlight: some View {
        if isDropTargeted {
            RoundedRectangle(cornerRadius: BrevRadius.lg, style: .continuous)
                .fill(theme.accent.color.opacity(0.06))
                .overlay(
                    RoundedRectangle(cornerRadius: BrevRadius.lg, style: .continuous)
                        .strokeBorder(theme.accent.color, lineWidth: 2)
                )
                .padding(BrevSpacing.sm)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder
    private var scheduledSendBanner: some View {
        if let scheduledSendDate {
            BrevDivider()
            BrevInlineStatus(
                message: String(
                    localized: "Scheduled to send at \(ScheduleSendDateResolver.formattedScheduleDate(scheduledSendDate)).",
                    bundle: .module
                ),
                tone: .info,
                actionTitle: String(localized: "Clear", bundle: .module),
                onAction: clearScheduledSendDate,
                lineLimit: 2
            )
        }
    }

    private var activeUnsupportedBackendSecurityWarning: String? {
        ComposeSecurityPresentation.unsupportedBackendWarning(
            isSigningEnabled: signMessage,
            isEncryptionEnabled: encryptMessage,
            supportsOutboundSMIME: selectedComposeBackend.extendedCapabilities.contains(.outboundSMIME)
        )
    }

    @ViewBuilder
    private var securityUnsupportedBackendBanner: some View {
        ComposeSecurityWarningBanner(
            isSigningEnabled: signMessage,
            isEncryptionEnabled: encryptMessage,
            supportsOutboundSMIME: selectedComposeBackend.extendedCapabilities.contains(.outboundSMIME)
        )
    }

    private var shownErrorMessage: String? {
        guard let message = currentErrorMessage, message != activeUnsupportedBackendSecurityWarning,
              ComposePresentation.showsErrorBanner(errorMessage: message, restorationError: draftRestorationError)
        else { return nil }
        return message
    }

    private func dismissError() {
        errorMessage = nil
        forwardedFiles.dismissRefusal()
    }

    @ViewBuilder
    private var errorBanner: some View {
        if let errorMessage = shownErrorMessage {
            let status = ComposePresentation.errorStatus(errorMessage)
            BrevDivider()
            BrevInlineStatus(
                message: status.message,
                tone: status.tone.inlineStatusTone,
                onDismiss: status.isDismissible ? dismissError : nil,
                lineLimit: status.lineLimit
            )
        }
    }

    @ViewBuilder
    private var draftRecoveryBanner: some View {
        if let draftRecoveryNotice {
            BrevDivider()
            BrevInlineStatus(
                message: draftRecoveryNotice.message,
                tone: .info,
                onDismiss: { self.draftRecoveryNotice = nil }
            )
        }
    }

    @ViewBuilder
    private var undoSendBanner: some View {
        if pendingUndoSendTask != nil {
            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: reduceMotion)) { _ in
                let now = ProcessInfo.processInfo.systemUptime
                let timelineProgress = pendingUndoSendStartedAt.map {
                    ComposeUndoSendProgress.fraction(
                        startedAt: $0,
                        now: now,
                        duration: pendingUndoSendDuration
                    )
                } ?? pendingUndoSendProgress
                let progress = reduceMotion ? pendingUndoSendProgress : timelineProgress

                ComposeUndoSendToastView(
                    remainingSeconds: pendingUndoSendCountdown,
                    progress: progress,
                    onUndo: cancelUndoSend
                )
            }
        }
    }

    #if os(macOS)
    /// The docked reply's own header row, standing in for the window toolbar
    /// the sheet uses: Close, the title and the subject it answers, then
    /// More. Send and the other actions sit in `inlineBottomBar`.
    private var inlineActionBar: some View {
        HStack(spacing: BrevSpacing.sm) {
            cancelButton
            Text(composeTitle)
                .brevFont(.headline)
                .foregroundStyle(theme.textPrimary.color)
                .lineLimit(1)
                .accessibilityAddTraits(.isHeader)
            // The reply stays docked while other mail is read, so it names
            // the conversation it answers.
            if let subject = replyingTo?.subject, !subject.isEmpty {
                Text(verbatim: subject)
                    .brevFont(.footnote)
                    .foregroundStyle(theme.textSecondary.color)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            Spacer(minLength: BrevSpacing.sm)
            composeSecondaryActionsMenu
        }
        .padding(.horizontal, BrevSpacing.md)
        .padding(.vertical, BrevSpacing.xs)
        .overlay(alignment: .bottom) {
            Rectangle().fill(theme.border.color).frame(height: 0.5)
        }
    }

    /// Send, Later and Write, then formatting and attachments (#302).
    private var inlineBottomBar: some View {
        let items = InlineReplyBottomBar.items(
            canScheduleSend: selectedComposeBackend.extensionService(ScheduledSendManaging.self) != nil,
            offersAIWriter: aiAvailability.providerUnavailableReason == nil
        )
        let usesGlass = ComposeLiquidGlass.isEnabled(reduceTransparency: reduceTransparency)
        let leadingItems = items.filter { $0 == .send || $0 == .later || $0 == .write }
        let trailingItems = items.filter { $0 == .attach || $0 == .format }

        let tools = HStack(spacing: BrevSpacing.sm) {
            ForEach(leadingItems, id: \.self) { item in
                switch item {
                case .send:
                    inlineSendButton
                case .later:
                    inlineLaterButton(usesGlass: usesGlass)
                case .write:
                    inlineWriteMenu(usesGlass: usesGlass)
                case .attach, .format:
                    EmptyView()
                }
            }
            Spacer(minLength: BrevSpacing.sm)
            if !trailingItems.isEmpty {
                inlineTrailingToolsGroup(items: trailingItems, usesGlass: usesGlass)
            }
        }
        return ComposeLiquidGlass.Container(spacing: BrevSpacing.sm) {
            ViewThatFits(in: .horizontal) {
                tools
                tools.labelStyle(.iconOnly)
            }
        }
        .padding(.horizontal, BrevSpacing.md)
        .padding(.vertical, usesGlass ? BrevSpacing.sm : BrevSpacing.xs)
        .overlay(alignment: .top) {
            if !usesGlass {
                Rectangle().fill(theme.border.color).frame(height: 0.5)
            }
        }
    }

    @ViewBuilder
    private func inlineLaterButton(usesGlass: Bool) -> some View {
        let isScheduled = scheduledSendDate != nil
        let isEnabled = !isInteractionBlocked
        let helpText = scheduledSendDate == nil
            ? ComposeToolbarAction.scheduleSend.accessibilityLabel
            : String(localized: "Edit scheduled send", bundle: .module)
        if usesGlass {
            let selectedTintOpacity = 0.18
            let pillFill = isScheduled
                ? theme.accent.color.opacity(selectedTintOpacity)
                : theme.bgSecondary.color.opacity(isEnabled ? 0.32 : 0.20)
            let pillStroke = isScheduled
                ? theme.accent.color.opacity(0.60)
                : theme.border.color.opacity(isEnabled ? 0.40 : 0.25)
            let foregroundColor: Color = if !isEnabled {
                theme.textTertiary.color
            } else if isScheduled {
                theme.accentTextOnTint(opacity: selectedTintOpacity).color
            } else {
                theme.textPrimary.color
            }
            Button {
                isScheduleSheetPresented = true
            } label: {
                Label(String(localized: "Later", bundle: .module), systemImage: "clock")
                    .brevFont(.footnote)
                    .foregroundStyle(foregroundColor)
                    .padding(.horizontal, BrevSpacing.sm)
                    .padding(.vertical, BrevSpacing.xs)
                    .background(Capsule().fill(pillFill))
                    .clipShape(Capsule())
                    .overlay(Capsule().strokeBorder(pillStroke, lineWidth: isScheduled ? 1 : 0.75))
                    .composeGlassCapsule(interactive: isEnabled, clear: isScheduled)
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .disabled(isInteractionBlocked)
            .help(helpText)
        } else {
            Button {
                isScheduleSheetPresented = true
            } label: {
                Label(String(localized: "Later", bundle: .module), systemImage: "clock")
                    .brevFont(.footnote)
                    .brevChip(selected: isScheduled)
            }
            .buttonStyle(.plain)
            .disabled(isInteractionBlocked)
            .help(helpText)
        }
    }

    @ViewBuilder
    private func inlineWriteMenu(usesGlass: Bool) -> some View {
        if usesGlass {
            let isEnabled = !aiWriterMenuDisabled
            Menu {
                aiWriterMenuContent
            } label: {
                Label(String(localized: "Write", bundle: .module), systemImage: "sparkles")
                    .brevFont(.footnote)
                    .foregroundStyle(isEnabled ? theme.textPrimary.color : theme.textTertiary.color)
                    .padding(.horizontal, BrevSpacing.sm)
                    .padding(.vertical, BrevSpacing.xs)
                    .background(Capsule().fill(theme.bgSecondary.color.opacity(isEnabled ? 0.32 : 0.20)))
                    .clipShape(Capsule())
                    .overlay(Capsule().strokeBorder(theme.border.color.opacity(isEnabled ? 0.40 : 0.25), lineWidth: 0.75))
                    .composeGlassCapsule(interactive: isEnabled)
                    .contentShape(Capsule())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(aiWriterMenuDisabled)
            .help(ComposeToolbarAction.aiWriter.accessibilityLabel)
        } else {
            Menu {
                aiWriterMenuContent
            } label: {
                Label(String(localized: "Write", bundle: .module), systemImage: "sparkles")
                    .brevFont(.footnote)
                    .brevChip(selected: false)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .disabled(aiWriterMenuDisabled)
            .help(ComposeToolbarAction.aiWriter.accessibilityLabel)
        }
    }

    private var macAttachmentTools: some View {
        HStack(spacing: BrevSpacing.xxs) {
            if composeBodyFormat == .richTextHTML {
                toolbarButton(
                    label: String(localized: "Insert Image Inline", bundle: .module),
                    systemImage: "photo",
                    isDisabled: isInteractionBlocked
                ) {
                    macRichTextTargetBox.target?.brevInsertImage(nil)
                }
            }
            toolbarButton(
                label: ComposeToolbarAction.attach.accessibilityLabel,
                systemImage: "paperclip",
                isDisabled: isInteractionBlocked
            ) {
                isPickingFile = true
            }
            .help(String(localized: "Attach as File", bundle: .module))
        }
    }

    @ViewBuilder
    private func inlineTrailingToolsGroup(items: [InlineReplyBottomBar.Item], usesGlass: Bool) -> some View {
        let cluster = HStack(spacing: BrevSpacing.xxs) {
            ForEach(items, id: \.self) { item in
                switch item {
                case .attach:
                    macAttachmentTools
                case .format:
                    formatMenu
                case .send, .later, .write:
                    EmptyView()
                }
            }
        }
        if usesGlass {
            cluster
                .padding(.horizontal, BrevSpacing.xxs)
                .background(Capsule().fill(theme.bgSecondary.color.opacity(0.32)))
                .overlay(Capsule().strokeBorder(theme.border.color.opacity(0.4), lineWidth: 0.75))
                .composeGlassCapsule(interactive: true)
        } else {
            cluster
        }
    }

    /// A labelled Send for the docked reply; the same action, shortcut and
    /// Undo Send as the window's round Send button.
    @ViewBuilder
    private var inlineSendButton: some View {
        let isDisabled = isSendButtonDisabled
        let title = pendingUndoSendTask != nil
            ? String(localized: "Cancel Send", bundle: .module)
            : sendButtonLabel
        if ComposeLiquidGlass.isEnabled(reduceTransparency: reduceTransparency) {
            Button(action: performSendButtonAction) {
                Label(title, systemImage: "paperplane.fill")
                    .brevFont(.footnote)
                    .foregroundStyle(isDisabled ? theme.textTertiary.color : theme.bgPrimary.color)
            }
            .composeGlassButton(
                prominent: !isDisabled,
                tint: isDisabled ? nil : theme.accent.color
            )
            .disabled(isDisabled)
            .keyboardShortcut(.return, modifiers: .command)
            .help(title)
        } else {
            Button(action: performSendButtonAction) {
                Label(title, systemImage: "paperplane.fill")
                    .brevFont(.footnote)
                    .foregroundStyle(isDisabled ? theme.textTertiary.color : theme.bgPrimary.color)
                    .padding(.horizontal, BrevSpacing.md)
                    .padding(.vertical, BrevSpacing.xs)
                    .background(Capsule().fill(isDisabled ? theme.bgSecondary.color : theme.accent.color))
            }
            .buttonStyle(.plain)
            .disabled(isDisabled)
            .keyboardShortcut(.return, modifiers: .command)
            .help(title)
        }
    }

    private var showsInlineFieldsAndStarters: Bool {
        InlineReplyPreviewLayout.showsFieldsAndStarters(
            isInline: hostStyle == .inline,
            isPreviewing: aiPreview != nil
        )
    }

    private var showsInlineReplyStarters: Bool {
        InlineReplyStarter.isVisible(
            isInline: hostStyle == .inline,
            hasReplyContext: replyingTo != nil,
            availability: aiAvailability
        )
    }

    /// Quick reply starters and a "Describe your reply" field (#302). Each
    /// runs AI Writer only on click and lands in the usual AI preview, where
    /// the user chooses to use the draft or not.
    private var inlineReplyStarters: some View {
        HStack(spacing: BrevSpacing.sm) {
            Image(systemName: "sparkles")
                .foregroundStyle(theme.accent.color)
                .accessibilityHidden(true)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: BrevSpacing.xs) {
                    ForEach(InlineReplyStarter.presets, id: \.key) { starter in
                        Button {
                            startInlineReply(starter)
                        } label: {
                            Text(starter.title)
                                .brevFont(.footnote)
                                .lineLimit(1)
                                .brevChip(selected: false)
                        }
                        .buttonStyle(.plain)
                        .disabled(disabledReason(for: .replyStarter(starter)) != nil)
                    }
                }
            }
            TextField(
                String(localized: "Describe your reply, like “yes, but next week”", bundle: .module),
                text: $inlineReplyDescription
            )
            .textFieldStyle(.plain)
            .brevFont(.footnote)
            .padding(.horizontal, BrevSpacing.sm)
            .padding(.vertical, BrevSpacing.xxs)
            .background(Capsule().fill(theme.bgSecondary.color))
            .frame(minWidth: 180, maxWidth: 280)
            .onSubmit { startInlineReply(.described(inlineReplyDescription)) }
            .disabled(disabledReason(for: .replyStarter(.described(inlineReplyDescription))) != nil)
        }
        .help(aiBackend?.transparencyLabel ?? "")
        .padding(.horizontal, BrevSpacing.md)
        .padding(.vertical, BrevSpacing.xs)
        .overlay(alignment: .bottom) {
            Rectangle().fill(theme.border.color).frame(height: 0.5)
        }
    }

    private func startInlineReply(_ starter: InlineReplyStarter) {
        guard let aiBackend else { return }
        // An empty description would silently become a plain "Reply".
        if case .described = starter, starter.guidance == nil { return }
        Task { await runAIAction(.replyStarter(starter), backend: aiBackend) }
    }
    #endif

    @ViewBuilder
    private var toolbar: some View {
        switch composeLayoutPlatform {
        case .macOS:
            EmptyView()
        case .compactIOS, .compactIOSAccessibility, .regularIOS:
            mobileToolbar
        }
    }

    private var mobileToolbar: some View {
        ComposeLiquidGlass.Container(spacing: BrevSpacing.sm) {
            HStack(spacing: BrevSpacing.sm) {
                cancelButton
                    .fixedSize(horizontal: true, vertical: false)
                #if os(iOS)
                    .trackComposeChromeControl(.cancel)
                #endif
                Spacer(minLength: 0)
                if !isAccessibilityFieldLayout {
                    Text(composeTitle)
                        .brevFont(.headline)
                        .foregroundStyle(theme.textPrimary.color)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .accessibilityAddTraits(.isHeader)
                        .allowsHitTesting(false)
                }
                Spacer(minLength: 0)
                ComposeLiquidGlass.Container(spacing: BrevSpacing.xs) {
                    HStack(spacing: BrevSpacing.xs) {
                        scheduleSendButton.fixedSize(horizontal: true, vertical: false)
                        sendButton
                        #if os(iOS)
                        .trackComposeChromeControl(.send)
                        #endif
                    }
                }
            }
        }
        .padding(.leading, BrevSpacing.sm)
        .padding(.trailing, BrevSpacing.sm)
        .frame(maxWidth: .infinity, minHeight: toolbarMetrics.height, maxHeight: toolbarMetrics.height)
        .dynamicTypeSize(denseChromeDynamicTypeRange)
    }

    /// iOS Mail's Cancel dismiss control (circular Liquid Glass `xmark` on iOS 26+,
    /// text "Cancel" fallback on earlier OS / Reduce Transparency). On a dirty draft
    /// it asks Delete Draft / Save Draft; a clean draft just closes.
    var cancelButton: some View {
        #if os(iOS)
        let usesGlass = ComposeLiquidGlass.isEnabled(reduceTransparency: reduceTransparency)
        let circleDiameter = ComposeLayoutPolicy.sendButtonVisualDiameter(for: composeLayoutPlatform)
        return Button {
            handleCancelRequest(ComposeDismissalPolicy.decision(for: flushedDismissalState()))
        } label: {
            if usesGlass {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(theme.textPrimary.color)
                    .frame(width: circleDiameter, height: circleDiameter)
                    .background(Circle().fill(theme.bgSecondary.color.opacity(0.48)))
                    .clipShape(Circle())
                    .overlay(Circle().strokeBorder(theme.border.color.opacity(0.45), lineWidth: 0.75))
                    .composeGlassCircle(interactive: true)
                    .frame(minWidth: toolbarMetrics.hitTargetSize, minHeight: toolbarMetrics.hitTargetSize)
                    .contentShape(Rectangle())
            } else {
                Text("Cancel", bundle: .module)
                    .brevFont(.body)
                    .foregroundStyle(theme.accent.color)
                    .lineLimit(1)
                    .padding(.horizontal, BrevSpacing.xs)
                    .frame(minHeight: toolbarMetrics.hitTargetSize)
                    .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "Cancel", bundle: .module))
        .disabled(isBusy || pendingUndoSendTask != nil)
        .keyboardShortcut(.cancelAction)
        .composeLargeContentViewer(String(localized: "Cancel", bundle: .module), systemImage: "xmark")
        .confirmationDialog(
            Text("Draft options", bundle: .module),
            isPresented: $showsCancelOptions,
            titleVisibility: .hidden
        ) {
            Button(role: .destructive) {
                Task { await discardDraft() }
            } label: {
                Text("Delete Draft", bundle: .module)
            }
            Button {
                Task { await saveDraft() }
            } label: {
                Text("Save Draft", bundle: .module)
            }
            .disabled(isSaveDraftBlocked)
            Button(role: .cancel) {} label: {
                Text("Cancel", bundle: .module)
            }
        }
        #else
        toolbarButton(
            label: ComposeToolbarAction.close.accessibilityLabel,
            systemImage: "xmark",
            isDisabled: isBusy || pendingUndoSendTask != nil,
            action: { handleMacCloseRequest() }
        )
        // Docked in the main window, Esc belongs to the list and search; the
        // reply closes only from its own button (#302).
        .keyboardShortcut(hostStyle == .inline ? nil : KeyboardShortcut.cancelAction)
        #endif
    }

    private var dismissalState: ComposeDismissalState {
        ComposeDismissalState(
            isDirty: isDirtyForDismissal,
            hasEdits: isEdited,
            isBusy: isBusy,
            isUndoSendPending: pendingUndoSendTask != nil || isStartingImmediateSend,
            hasCompletedExplicitOperation: hasCompletedExplicitOperation
        )
    }

    /// The account can hold something else than what is on screen. The Mac
    /// close, Cancel, leaving Brev and the autosave all ask this.
    private var isDirtyForDismissal: Bool {
        guard !restorationBlocksWork, dismissalBaseline != nil else { return false }
        // An autosave that still stages files has not read the text it will write.
        if inlineAttachmentSession.activeAutoSaveTask != nil { return true }
        // While a body keystroke is coalescing inside the 250 ms debounce window,
        // avoid running full-body SHA-256 on every keystroke for interactiveDismissDisabled.
        if cachedBodyDirtyFlag && hasUnreconciledBodyEdit { return true }
        return inlineAttachmentSession.accountCopy.differs(
            from: ComposeAccountCopy.Version(
                screen: autoSaveFingerprint,
                attachmentIDs: Set(currentAttachmentIDs)
            ),
            isEdited: isEdited,
            hasUnsentFiles: pendingAttachments.contains { $0.uploadedAttachmentID == nil }
                || !forwardedFiles.missing.isEmpty || inlineImageRegistry.pendingImport != nil
        )
    }

    @State private var cachedBodyDirtyFlag = false

    /// The screen differs from what this compose opened with.
    private var isEdited: Bool {
        guard !restorationBlocksWork, let dismissalBaseline else { return false }
        if cachedBodyDirtyFlag && hasUnreconciledBodyEdit {
            return true
        }
        return computeExactIsDirtyForDismissal(baseline: dismissalBaseline)
    }

    private func computeExactIsDirtyForDismissal(baseline: ComposeDismissalContent) -> Bool {
        if ComposeDismissalPolicy.isDirty(current: currentDismissalContent, baseline: baseline) { return true }
        #if os(iOS)
        guard canSave || hasPersistedDraft else { return false }
        #endif
        return closeBaseline?.hasChanges(comparedWith: autoSaveFingerprint) ?? false
    }

    /// Flush before deciding to close. Formatting may still be waiting for the editor's next HTML publication.
    func flushedDismissalState() -> ComposeDismissalState {
        let hadPendingCoalesce = autoSaveCoalesceTask != nil
        autoSaveCoalesceTask?.cancel()
        autoSaveCoalesceTask = nil
        htmlPublicationFlushBox.performFlush()
        let fingerprint = autoSaveFingerprint
        closeBaseline?.observe(fingerprint)
        hasUnreconciledBodyEdit = false
        if let dismissalBaseline {
            cachedBodyDirtyFlag = computeExactIsDirtyForDismissal(baseline: dismissalBaseline)
        }
        if hadPendingCoalesce {
            scheduleAutoSaveAfterInactivity()
        }
        return dismissalState
    }

    #if os(iOS)
    private func handleCancelRequest(_ decision: ComposeDismissalDecision) {
        switch decision {
        case .closeNow:
            // Nothing to keep: skip the close-time autosave so an untouched
            // reply does not leave a stray draft behind.
            hasCompletedExplicitOperation = true
            close()
        case .askDeleteOrSave:
            showsCancelOptions = true
        case .ignore:
            break
        }
    }

    /// iOS can end Brev at any time in the background. Edits are saved as a
    /// draft now, and an undo-send countdown stops: the message stays here as a
    /// draft instead of being cut off mid-send.
    private func handleEnteredBackground() {
        switch ComposeDismissalPolicy.backgroundDecision(
            for: flushedDismissalState(),
            isSendingOrSaving: isSending || isSavingDraft || isStartingImmediateSend
        ) {
        case .doNothing:
            return
        case .finishRunningOperation:
            break
        case .cancelCountdownThenSave:
            cancelUndoSend()
            draftRecoveryNotice = .sendStoppedInBackground
            ComposeDismissalSaveTracker.shared.track { await saveForBackground() }
        case .save:
            ComposeDismissalSaveTracker.shared.track { await saveForBackground() }
        }
        ComposeBackgroundTime.finishPendingSaves()
    }
    #endif

    /// Saves what the message has now, because iOS may end Brev before the files of a forward arrive. Each
    /// file is added when it does. Only iOS calls this; tests also run it on the Mac.
    func saveForBackground() async {
        cancelAutoSaveDraftTask()
        // A file or the full quote that arrives during a save stops that save, so the next one follows at once.
        var arrivals: [String] { pendingAttachments.map(\.id.uuidString) + [quotedOriginal ?? ""] }
        var saved: [String]?
        repeat {
            // An autosave already writing finishes first: this save then reuses its
            // remote ID, or finds nothing left to add.
            await inlineAttachmentSession.activeAutoSaveTask?.value
            while arrivals != saved {
                guard !isDismissalSaveInFlight, !hasCompletedExplicitOperation, !isStoredAsShown else { return }
                saved = arrivals
                await autoSaveDraft(requireApplicableResponse: true, dismissalSnapshot: nil, isLastChance: true)
            }
        } while await forwardedFiles.finishNextFile()
    }

    #if os(macOS)
    /// The toolbar's Close and the window's close button, Command-W and
    /// File > Close (before the window closes) land here. Edits are saved as a
    /// draft first, and the compose closes itself once Drafts holds it; an
    /// untouched compose closes without leaving a draft.
    /// Quitting Brev and closing the main window land here with `.teardown`,
    /// which closes at once and saves behind the close.
    /// - Returns: Whether the compose closed. `false` while its save runs.
    @discardableResult
    func handleMacCloseRequest(_ reason: ComposeMacCloseReason = .window) -> Bool {
        switch ComposeDismissalPolicy.macCloseDecision(
            for: flushedDismissalState(),
            isSendingOrSaving: isSending || isSavingDraft || isStartingImmediateSend,
            isUnsavedRecovery: isUnsavedRecovery,
            reason: reason
        ) {
        case .ignore:
            return false
        case .closeWithoutSaving:
            // Skip the close-time autosave, as iOS Cancel does on a clean draft.
            hasCompletedExplicitOperation = true
            close()
        case .saveThenClose:
            // Nothing a draft could hold, or a draft that never loaded.
            guard !restorationBlocksWork, hasContentToSave || hasPersistedDraft else {
                close()
                return true
            }
            // An image still being read is not in the message yet.
            guard inlineImageRegistry.pendingImport == nil else { return false }
            Task { @MainActor in await saveDraft(isClosing: true) }
            return false
        case .saveAndClose:
            close(savingWhileBusy: true)
        case .cancelCountdownThenSaveAndClose:
            cancelUndoSend()
            hasCompletedExplicitOperation = isStoredAsShown
            close(savingWhileBusy: true)
        }
        return true
    }
    #endif

    /// A recovered message is saved on close even when untouched, so it keeps
    /// a draft after its crash-recovery record is forgotten. One save is enough.
    private var isUnsavedRecovery: Bool {
        isRecoverySession && inlineAttachmentSession.accountCopy == .asOpened
    }

    /// The account has the draft this compose opened, and the compose has not let go of it.
    private var holdsOpenedDraft: Bool {
        restoredDraft?.id == draftID
    }

    /// The account already has the draft as the screen shows it. A reopened
    /// draft that nobody changed here is then never written on its own: the
    /// account may hold a newer version from another mail app.
    private var isStoredAsShown: Bool {
        !isDirtyForDismissal && !isUnsavedRecovery
            && (holdsOpenedDraft || inlineAttachmentSession.accountCopy != .asOpened)
    }

    private var currentDismissalContent: ComposeDismissalContent {
        ComposeDismissalContent(
            to: to + [toInputText],
            cc: cc + [ccInputText],
            bcc: bcc + [bccInputText],
            subject: subject,
            userBody: ComposeDismissalContent.userBody(
                from: bodyText,
                quoteProtection: quoteProtection,
                quotedOriginal: quotedOriginal,
                managedSignatureBody: insertedSignatureBody
            ),
            attachmentCount: pendingAttachments.count
        )
    }

    /// Records the opening state once. Sessions that exist nowhere on the
    /// server yet (recovered drafts; `mailto:` prefills on iOS) are compared
    /// against a blank compose so Cancel always offers to save them. On Mac an
    /// untouched prefill closes without a draft. A reply's prefill is text the
    /// user typed in the quick reply field, so it counts as an edit.
    private func captureDismissalBaselineIfNeeded() {
        guard dismissalBaseline == nil else { return }
        #if os(macOS)
        let isMac = true
        #else
        let isMac = false
        #endif
        let isUnsavedSession = ComposeDismissalPolicy.comparesAgainstBlank(
            isRecoveredDraft: recoveredDraft != nil,
            isPrefilledNewMessage: prefill != nil && restoredDraft == nil && replyingTo == nil && forwardingFrom == nil,
            isMac: isMac
        )
        dismissalBaseline = ComposeDismissalPolicy.openingBaseline(
            for: currentDismissalContent,
            comparesAgainstBlank: isUnsavedSession,
            carriesQuickReplyText: replyingTo != nil && restoredDraft == nil && prefill?.bodyText.isEmpty == false
        )
        closeBaseline = ComposeCloseBaseline(autoSaveFingerprint)
        hasUnreconciledBodyEdit = false
        if let dismissalBaseline {
            cachedBodyDirtyFlag = computeExactIsDirtyForDismissal(baseline: dismissalBaseline)
        }
    }

    #if os(iOS)
    private var mobileUtilityToolbar: some View {
        let usesGlass = ComposeLiquidGlass.isEnabled(reduceTransparency: reduceTransparency)
        return ComposeLiquidGlass.Container(spacing: BrevSpacing.sm) {
            HStack(spacing: BrevSpacing.sm) {
                mobileUtilityControlsPill(usesGlass: usesGlass)
                Spacer(minLength: 0)
                if aiAvailability.providerUnavailableReason == nil {
                    mobileAIWritePill(usesGlass: usesGlass)
                }
            }
        }
        .padding(.horizontal, usesGlass ? BrevSpacing.md : BrevSpacing.sm)
        .padding(.vertical, usesGlass && !isCompactVerticalLayout ? BrevSpacing.xs : 0)
        .frame(maxWidth: .infinity, minHeight: toolbarMetrics.utilityHeight)
        .overlay(alignment: .top) {
            if !usesGlass {
                BrevDivider()
            }
        }
        .dynamicTypeSize(denseChromeDynamicTypeRange)
    }

    @ViewBuilder
    private func mobileUtilityControlsPill(usesGlass: Bool) -> some View {
        let controls = HStack(spacing: BrevSpacing.xxs) {
            attachMenu
                .trackComposeChromeControl(.attach)
            formatMenu
                .trackComposeChromeControl(.format)
            composeActionsMenu
                .trackComposeChromeControl(.moreActions)
        }
        if usesGlass {
            controls
                .padding(.horizontal, BrevSpacing.xs)
                .background(Capsule().fill(theme.bgSecondary.color.opacity(0.45)))
                .clipShape(Capsule())
                .overlay(Capsule().strokeBorder(theme.border.color.opacity(0.45), lineWidth: 0.75))
                .composeGlassCapsule(interactive: true)
        } else {
            controls
        }
    }

    @ViewBuilder
    private func mobileAIWritePill(usesGlass: Bool) -> some View {
        let menu = Menu {
            aiWriterMenuContent
        } label: {
            Label(String(localized: "Write", bundle: .module), systemImage: "sparkles")
                .brevFont(.footnote)
                .foregroundStyle(aiWriterMenuDisabled ? theme.textTertiary.color : theme.textPrimary.color)
                .padding(.horizontal, BrevSpacing.md)
                .frame(minHeight: toolbarMetrics.hitTargetSize)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .disabled(aiWriterMenuDisabled)
        .brevDisabledFade(aiWriterMenuDisabled)
        .accessibilityLabel(ComposeToolbarAction.aiWriter.accessibilityLabel)

        if usesGlass {
            menu
                .background(Capsule().fill(theme.bgSecondary.color.opacity(0.45)))
                .clipShape(Capsule())
                .overlay(Capsule().strokeBorder(theme.border.color.opacity(0.45), lineWidth: 0.75))
                .composeGlassCapsule(interactive: !aiWriterMenuDisabled)
        } else {
            menu
                .composeGlassCapsule(
                    interactive: !aiWriterMenuDisabled,
                    fallbackFill: theme.bgSecondary.color,
                    fallbackStroke: theme.border.color
                )
        }
    }

    /// The paperclip: a menu of attachment sources, like iOS Mail. Sources the
    /// device cannot provide (no camera, no document scanner) are left out.
    private var attachMenu: some View {
        Menu {
            if composeBodyFormat == .richTextHTML {
                Button {
                    isInlineImagePickerPresented = true
                } label: {
                    Label(String(localized: "Insert Photo Inline", bundle: .module), systemImage: "photo")
                }
                Button {
                    insertFileInline = true
                    isPickingFile = true
                } label: {
                    Label(String(localized: "Insert Image from Files", bundle: .module), systemImage: "photo.badge.plus")
                }
                Divider()
            }
            ForEach(
                ComposeAttachMenuPolicy.items(
                    isCameraAvailable: ComposeIOSAttachmentSource.isCameraAvailable,
                    isDocumentScanAvailable: ComposeIOSAttachmentSource.isDocumentScanAvailable
                )
            ) { item in
                Button {
                    switch item {
                    case .photoLibrary: isAttachPhotoPickerPresented = true
                    case .camera: isCameraPresented = true
                    case .files:
                        insertFileInline = false
                        isPickingFile = true
                    case .scanDocuments: isDocumentScannerPresented = true
                    }
                } label: {
                    Label(item.title, systemImage: item.systemImage)
                }
                .disabled(isInteractionBlocked)
            }
        } label: {
            toolbarControlIcon("paperclip")
        }
        .menuStyle(.borderlessButton)
        .disabled(isInteractionBlocked)
        .brevDisabledFade(isInteractionBlocked)
        .accessibilityLabel(ComposeToolbarAction.attach.accessibilityLabel)
        .photosPicker(
            isPresented: $isAttachPhotoPickerPresented,
            selection: $selectedAttachmentPhotos,
            maxSelectionCount: ComposeAttachMenuPolicy.maxPhotoSelection,
            matching: .images,
            preferredItemEncoding: .compatible
        )
        .onChange(of: selectedAttachmentPhotos) {
            let items = selectedAttachmentPhotos
            guard !items.isEmpty else { return }
            Task { await importSelectedPhotos(items) }
        }
    }

    /// Loads the picked Photos items and attaches them as image files.
    @MainActor
    private func importSelectedPhotos(_ items: [PhotosPickerItem]) async {
        defer { selectedAttachmentPhotos = [] }
        var images: [ComposeAttachmentDrop.DroppedImage] = []
        for item in items {
            guard let data = try? await item.loadTransferable(type: Data.self) else { continue }
            let type = item.supportedContentTypes.first {
                $0.conforms(to: .image) && $0.preferredFilenameExtension != nil
            } ?? .jpeg
            images.append(ComposeAttachmentDrop.DroppedImage(data: data, type: type))
        }
        await attachImages(images)
    }

    /// Attaches a scan from the document camera as a single PDF.
    @MainActor
    private func attachScannedDocument(_ pdfData: Data) async {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("brev-compose-scan-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let url = directory.appendingPathComponent(ComposeAttachMenuPolicy.scanFilename())
            try pdfData.write(to: url)
            await importAttachments(from: [url])
        } catch {
            errorMessage = ComposeAttachmentImport.filePickerErrorMessage(for: error)
        }
    }
    #endif

    private var composeTitle: String {
        ComposePresentation.title(
            isReplying: replyingTo != nil,
            isForwarding: forwardingFrom != nil
        )
    }

    private var composeActionsMenu: some View {
        let layout = toolbarActionLayout
        let menu = Menu {
            compactComposeActionsMenuContent
        } label: {
            toolbarControlIcon("ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .accessibilityLabel(layout.moreActionsAccessibilityLabel)
        .accessibilityValue(layout.moreActionsAccessibilityValue)
        .accessibilityHint(String(localized: "Contains secondary compose actions.", bundle: .module))
        .help(layout.moreActionsAccessibilityLabel)
        .dynamicTypeSize(denseChromeDynamicTypeRange)
        .sheet(isPresented: $showTemplatePicker) {
            templatePickerSheet
        }
        #if os(iOS)
        return menu
            .confirmationDialog(
                Text("Delete this draft?", bundle: .module),
                isPresented: $showsDiscardConfirmation,
                titleVisibility: .visible
            ) {
                Button(role: .destructive) {
                    Task { await discardDraft() }
                } label: {
                    Text("Delete Draft", bundle: .module)
                }
                Button(role: .cancel) {} label: {
                    Text("Cancel", bundle: .module)
                }
            }
        #else
        return menu
        #endif
    }

    private var noReplyFollowUpToggle: some View {
        Toggle(
            String(localized: "Remind me if no reply in 3 days", bundle: .module),
            isOn: $remindIfNoReply
        )
        .disabled(isBusy)
        .accessibilityIdentifier("brev-compose-no-reply-follow-up")
    }

    /// One overflow menu for the desktop compose actions that do not need
    /// permanent toolbar space.
    private var composeSecondaryActionsMenu: some View {
        let layout = toolbarActionLayout
        return Menu {
            Button {
                showTemplatePicker = true
            } label: {
                Label(ComposeToolbarAction.templates.accessibilityLabel, systemImage: "doc.on.doc")
            }
            .disabled(isBusy)

            if let activeSignatureContext, !activeSignatureContext.options.isEmpty {
                Menu(ComposeToolbarAction.signature.accessibilityLabel) {
                    signatureMenuContent
                }
            }

            receiptOptionsMenuContent

            noReplyFollowUpToggle

            if ComposeSecuritySenderSwitchPolicy.isSecurityMenuVisible(
                defaults: composeSecurityDefaults,
                backendSupportsOutboundSMIME: selectedComposeBackend.extendedCapabilities.contains(.outboundSMIME),
                currentMode: selectedSecurityMode
            ) {
                Menu(ComposeToolbarAction.security.accessibilityLabel) {
                    securityMenuContent
                }
            }

            Menu(ComposeToolbarAction.aiWriter.accessibilityLabel) {
                aiWriterMenuContent
            }
            .disabled(aiWriterMenuDisabled)

            if let driveFeature,
               driveFeature.isEligible(account: selectedComposeBackend.account) {
                Button {
                    isPresentingDriveAttach = true
                } label: {
                    Label(
                        String(
                            localized: "Attach from Google Drive",
                            bundle: .module
                        ),
                        systemImage: "externaldrive"
                    )
                }
                .disabled(isInteractionBlocked)
            }

            pluginToolbarButtons

            Divider()

            Menu(ComposeToolbarAction.editorAppearance.accessibilityLabel) {
                editorAppearanceMenuContent
            }

            #if os(macOS)
            Button {
                toggleHTMLPreview()
            } label: {
                Label(
                    showsHTMLPreview
                        ? String(localized: "Edit", bundle: .module)
                        : ComposeToolbarAction.preview.accessibilityLabel,
                    systemImage: showsHTMLPreview ? "square.and.pencil" : "eye"
                )
            }
            .disabled(isInteractionBlocked)
            #endif

            Divider()

            Button {
                Task { await saveDraft() }
            } label: {
                Label(
                    isSavingDraft
                        ? String(localized: "Saving Draft", bundle: .module)
                        : ComposeToolbarAction.saveDraft.accessibilityLabel,
                    systemImage: isSavingDraft ? "tray.and.arrow.down.fill" : "tray.and.arrow.down"
                )
            }
            .disabled(isSaveDraftBlocked || !canSave)

            Button {
                isScheduleSheetPresented = true
            } label: {
                Label(
                    scheduledSendDate == nil
                        ? ComposeToolbarAction.scheduleSend.accessibilityLabel
                        : String(localized: "Edit scheduled send", bundle: .module),
                    systemImage: "calendar.badge.clock"
                )
            }
            .disabled(isInteractionBlocked || selectedComposeBackend.extensionService(ScheduledSendManaging.self) == nil)

            Divider()

            Button(role: .destructive) {
                Task { await discardDraft() }
            } label: {
                Label(ComposeToolbarAction.discardDraft.accessibilityLabel, systemImage: "trash")
            }
            .disabled(isDiscardDisabled)
        } label: {
            toolbarControlIcon("ellipsis.circle")
        }
        #if os(macOS)
        .menuStyle(.button)
        .buttonStyle(.plain)
        .frame(width: toolbarMetrics.hitTargetSize, height: toolbarMetrics.hitTargetSize)
        #else
        .menuStyle(.borderlessButton)
        #endif
        .accessibilityLabel(layout.moreActionsAccessibilityLabel)
        .accessibilityValue(layout.moreActionsAccessibilityValue)
        .accessibilityHint(String(localized: "Contains secondary compose actions.", bundle: .module))
        .help(layout.moreActionsAccessibilityLabel)
        .dynamicTypeSize(denseChromeDynamicTypeRange)
        .sheet(isPresented: $showTemplatePicker) {
            templatePickerSheet
        }
    }

    @ViewBuilder
    var compactComposeActionsMenuContent: some View {
        Group {
            Button {
                showTemplatePicker = true
            } label: {
                Label(ComposeToolbarAction.templates.accessibilityLabel, systemImage: "doc.on.doc")
            }
            .disabled(isBusy)

            if let activeSignatureContext, !activeSignatureContext.options.isEmpty {
                Menu(ComposeToolbarAction.signature.accessibilityLabel) {
                    signatureMenuContent
                }
            }

            receiptOptionsMenuContent
            noReplyFollowUpToggle

            if composeBodyFormat == .richTextHTML {
                Divider()
                Menu(String(localized: "Format", bundle: .module)) {
                    #if os(iOS)
                    iosRichTextFormattingMenuContent
                    #else
                    richTextFormattingMenuContent
                    #endif
                }
            }

            if ComposeSecuritySenderSwitchPolicy.isSecurityMenuVisible(
                defaults: composeSecurityDefaults,
                backendSupportsOutboundSMIME: selectedComposeBackend.extendedCapabilities.contains(.outboundSMIME),
                currentMode: selectedSecurityMode
            ) {
                Menu(ComposeToolbarAction.security.accessibilityLabel) {
                    securityMenuContent
                }
            }

            Menu(ComposeToolbarAction.aiWriter.accessibilityLabel) {
                aiWriterMenuContent
            }
            .disabled(aiWriterMenuDisabled)

            pluginToolbarButtons

            Divider()

            Button {
                Task { await saveDraft() }
            } label: {
                Label(
                    isSavingDraft
                        ? String(localized: "Saving Draft", bundle: .module)
                        : ComposeToolbarAction.saveDraft.accessibilityLabel,
                    systemImage: isSavingDraft ? "tray.and.arrow.down.fill" : "tray.and.arrow.down"
                )
            }
            .disabled(isSaveDraftBlocked || !canSave)

            Button {
                isScheduleSheetPresented = true
            } label: {
                Label(
                    scheduledSendDate == nil
                        ? ComposeToolbarAction.scheduleSend.accessibilityLabel
                        : String(localized: "Edit scheduled send", bundle: .module),
                    systemImage: "calendar.badge.clock"
                )
            }
            .disabled(isInteractionBlocked || selectedComposeBackend.extensionService(ScheduledSendManaging.self) == nil)

            Divider()

            Button(role: .destructive) {
                #if os(iOS)
                // Destructive and unrecoverable: confirm first.
                showsDiscardConfirmation = true
                #else
                Task { await discardDraft() }
                #endif
            } label: {
                Label(ComposeToolbarAction.discardDraft.accessibilityLabel, systemImage: "trash")
            }
            .disabled(isDiscardDisabled)
        }
        .dynamicTypeSize(MailDenseChromeDynamicType.compactRange)
    }

    private func toolbarButton(
        label: String,
        systemImage: String,
        isDisabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            toolbarControlIcon(systemImage)
        }
        .brevPlainButtonStyle()
        .disabled(isDisabled)
        .accessibilityLabel(label)
        .accessibilityRepresentation {
            Button(label, action: action)
        }
        .help(label)
    }

    private func toolbarControlIcon(_ systemImage: String) -> some View {
        #if os(iOS)
        // iOS: a minimum, so the hit target grows with Dynamic Type.
        toolbarIcon(systemImage)
            .frame(
                minWidth: toolbarMetrics.hitTargetSize,
                minHeight: toolbarMetrics.hitTargetSize
            )
            .contentShape(Rectangle())
        #else
        toolbarIcon(systemImage)
            .frame(
                width: toolbarMetrics.hitTargetSize,
                height: toolbarMetrics.hitTargetSize
            )
            .contentShape(Rectangle())
        #endif
    }

    private func toolbarIcon(_ systemImage: String) -> some View {
        #if os(iOS)
        Image(systemName: systemImage)
            .font(.system(size: toolbarIconSize, weight: .medium))
            .foregroundStyle(theme.textPrimary.color)
            .frame(
                minWidth: toolbarMetrics.buttonSize * toolbarIconScale,
                minHeight: toolbarMetrics.buttonSize * toolbarIconScale
            )
            .contentShape(RoundedRectangle(cornerRadius: BrevRadius.sm, style: .continuous))
        #else
        Image(systemName: systemImage)
            .font(.system(size: 16, weight: .regular))
            .symbolRenderingMode(.hierarchical)
            .foregroundStyle(theme.textSecondary.color)
            .frame(
                width: toolbarMetrics.buttonSize,
                height: toolbarMetrics.buttonSize
            )
            .contentShape(RoundedRectangle(cornerRadius: BrevRadius.sm, style: .continuous))
        #endif
    }

    #if os(iOS)
    /// Chrome icon glyph size; scales with Dynamic Type.
    private var toolbarIconSize: CGFloat { toolbarIconPointSize }
    private var toolbarIconScale: CGFloat { toolbarButtonScale }
    #endif

    @ViewBuilder
    private var editorAppearanceMenuContent: some View {
        ForEach(ComposeBodyAppearance.allCases, id: \.self) { appearance in
            Button {
                bodyAppearanceRaw = appearance.rawValue
            } label: {
                if bodyAppearanceSelection == appearance {
                    Label(appearance.label, systemImage: "checkmark")
                } else {
                    Label(appearance.label, systemImage: appearance.symbolName)
                }
            }
            .disabled(isInteractionBlocked)
        }
    }

    var scheduleSendButton: some View {
        ComposeLaterButtonView(
            isScheduled: scheduledSendDate != nil,
            isEnabled: canPresentScheduleSend,
            hitTargetSize: toolbarMetrics.hitTargetSize,
            compactDiameter: composeLayoutPlatform == .regularIOS
                ? nil : ComposeLayoutPolicy.sendButtonVisualDiameter(for: composeLayoutPlatform),
            action: presentScheduleSendSheet
        )
    }

    #if os(macOS)
    private var macToolbarScheduleSendButton: some View {
        ComposeLaterButtonView(
            isScheduled: scheduledSendDate != nil,
            isEnabled: canPresentScheduleSend,
            hitTargetSize: toolbarMetrics.hitTargetSize,
            usesToolbarStyle: true,
            action: presentScheduleSendSheet
        )
    }
    #endif

    private func presentScheduleSendSheet() {
        guard canPresentScheduleSend else { return }
        isScheduleSheetPresented = true
    }

    private var isSendButtonDisabled: Bool {
        isInteractionBlocked || (!canSend && pendingUndoSendTask == nil)
    }

    func performSendButtonAction() {
        guard !isSendButtonDisabled else { return }
        if pendingUndoSendTask != nil {
            cancelUndoSend()
        } else {
            startSend(bypassingSendGuard: false)
        }
    }

    /// Runs the security and send-warning checks before the Undo Send
    /// countdown, so a warning never follows the countdown (`ComposeSendStart`).
    private func startSend(bypassingSendGuard: Bool) {
        guard !refusesWithoutForwardedFiles() else { return }
        if let securityWarning = sendSecurityWarning() {
            errorMessage = securityWarning
            return
        }
        ComposeSendStart.start(
            bypassingSendGuard: bypassingSendGuard,
            snapshot: { currentSendGuardSnapshot() },
            preferences: ComposeSendGuardPreferences.load(),
            warn: { pendingSendGuardWarning = $0 },
            beginCountdown: { beginUndoSend(action: $0) },
            send: { skipsSendGuard in
                // Tracked so quitting Brev mid-send waits for it (bounded). Run
                // in place so `isSending` is set in the same main-actor turn the
                // countdown ends; a close in between would save a draft of it.
                await ComposeDismissalSaveTracker.shared.perform {
                    await send(bypassingSendGuard: skipsSendGuard)
                }
            }
        )
    }

    var sendButton: some View {
        let isDisabled = isSendButtonDisabled
        let usesGlass = ComposeLiquidGlass.isEnabled(reduceTransparency: reduceTransparency)
        return Button(action: performSendButtonAction) {
            #if os(macOS)
            if usesGlass {
                Image(systemName: "paperplane.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(isDisabled ? theme.textTertiary.color : theme.bgPrimary.color)
                    .frame(width: toolbarMetrics.hitTargetSize, height: toolbarMetrics.hitTargetSize)
                    .contentShape(Circle())
                    .accessibilityHidden(true)
            } else {
                Image(systemName: "paperplane.fill")
                    .foregroundStyle(isDisabled ? theme.textTertiary.color : theme.bgPrimary.color)
                    .frame(width: toolbarMetrics.hitTargetSize, height: toolbarMetrics.hitTargetSize)
                    .background(Circle().fill(isDisabled ? theme.bgSecondary.color : theme.accent.color))
                    .accessibilityHidden(true)
            }
            #else
            let circleDiameter = ComposeLayoutPolicy.sendButtonVisualDiameter(for: composeLayoutPlatform)
            if usesGlass {
                Image(systemName: "paperplane.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(isDisabled ? theme.textTertiary.color : theme.bgPrimary.color)
                    .frame(width: circleDiameter, height: circleDiameter)
                    .background(
                        Circle().fill(
                            isDisabled
                                ? theme.bgSecondary.color.opacity(0.48)
                                : theme.accent.color
                        )
                    )
                    .clipShape(Circle())
                    .overlay(
                        Circle().strokeBorder(
                            theme.border.color.opacity(isDisabled ? 0.45 : 0.15),
                            lineWidth: 0.75
                        )
                    )
                    .composeGlassCircle(interactive: !isDisabled, clear: !isDisabled)
                    .frame(minWidth: toolbarMetrics.hitTargetSize, minHeight: toolbarMetrics.hitTargetSize)
                    .contentShape(Rectangle())
            } else {
                Image(systemName: "paperplane.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(isDisabled ? theme.textTertiary.color : theme.bgPrimary.color)
                    .frame(width: circleDiameter, height: circleDiameter)
                    .background(Circle().fill(isDisabled ? theme.bgSecondary.color : theme.accent.color))
                    .frame(minWidth: toolbarMetrics.hitTargetSize, minHeight: toolbarMetrics.hitTargetSize)
                    .contentShape(Rectangle())
            }
            #endif
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        #if !os(macOS)
            .keyboardShortcut(.return, modifiers: .command)
        #endif
            .accessibilityLabel(
                pendingUndoSendTask != nil
                    ? String(localized: "Cancel Send", bundle: .module)
                    : sendButtonLabel
            )
            .accessibilityRepresentation {
                Button(
                    pendingUndoSendTask != nil
                        ? String(localized: "Cancel Send", bundle: .module)
                        : sendButtonLabel,
                    action: performSendButtonAction
                )
            }
            .help(
                pendingUndoSendTask != nil
                    ? String(localized: "Cancel Send", bundle: .module)
                    : sendButtonLabel
            )
            .composeLargeContentViewer(
                pendingUndoSendTask != nil
                    ? String(localized: "Cancel Send", bundle: .module)
                    : sendButtonLabel,
                systemImage: "paperplane.fill"
            )
    }

    private var sendButtonLabel: String {
        if isSending { return String(localized: "Sending", bundle: .module) }
        if scheduledSendDate != nil { return String(localized: "Schedule send", bundle: .module) }
        return String(localized: "Send", bundle: .module)
    }

    private var windowTitle: String {
        ComposePresentation.windowTitle(subject: subject)
    }

    // Header fields sit directly on the window surface — flat rows with
    // hairline dividers, matching the message list rather than floating in
    // a glass card inside an already-translucent window.
    private var fieldPanel: some View {
        switch ComposePresentation.chrome.fieldPanelTreatment {
        case .flatHairline:
            flatHairlineFieldPanel
        }
    }

    private var flatHairlineFieldPanel: some View {
        // A hidden From row would still add its divider, doubling the line
        // under the collapsed From summary.
        let rows = ComposePresentation.chrome.fieldRows.filter { $0 != .sender || isFromFieldVisible }
        let horizontalInset = contentHorizontalInset
        return VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.element) { index, row in
                composeFieldRow(row)
                    .padding(.horizontal, horizontalInset)
                if index < rows.count - 1 {
                    BrevDivider()
                        .padding(.leading, horizontalInset)
                }
            }
            BrevDivider()
                .padding(.leading, horizontalInset)
        }
    }

    #if os(iOS)
    /// The bar has no room for the title beside its buttons at the largest text
    /// sizes, so it wraps on its own line above the fields and scrolls with them.
    private var accessibilityTitle: some View {
        Text(composeTitle)
            .brevFont(.headline)
            .foregroundStyle(theme.textPrimary.color)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, contentHorizontalInset)
            .padding(.vertical, BrevSpacing.xs)
            .accessibilityAddTraits(.isHeader)
    }
    #endif

    private var isAccessibilityFieldLayout: Bool {
        composeLayoutPlatform == .compactIOSAccessibility
    }

    /// Header labels and body text start on this one left edge. The stacked
    /// accessibility layout uses the toolbar's narrower margin, so very large
    /// text keeps its width on a narrow phone.
    private var contentHorizontalInset: CGFloat {
        isAccessibilityFieldLayout ? BrevSpacing.sm : ComposeLayout.contentHorizontalInset
    }

    private var fieldLabelWidth: CGFloat {
        #if os(macOS)
        ComposeLayout.fieldLabelWidth(
            for: [
                String(localized: "To", bundle: .module),
                String(localized: "Cc", bundle: .module),
                String(localized: "Bcc", bundle: .module),
                String(localized: "From", bundle: .module),
                String(localized: "Subject", bundle: .module),
            ],
            textSize: MailboxTextSize(rawValue: mailboxTextSizeRaw) ?? .medium
        )
        #else
        scaledFieldLabelWidth
        #endif
    }

    private var fieldVerticalPadding: CGFloat {
        #if os(macOS)
        return (MailboxListDensity(rawValue: interfaceDensityRaw) ?? .comfortable).desktopSpacing(BrevSpacing.sm)
        #else
        return BrevSpacing.md
        #endif
    }

    @ViewBuilder
    private func composeFieldRow(_ row: ComposeFieldRow) -> some View {
        switch row {
        case .recipients:
            recipientFields
        case .subject:
            subjectField
        case .sender:
            if isFromFieldVisible {
                fromField
            }
        }
    }

    @ViewBuilder
    private var recipientFields: some View {
        // Rows get their spacing only from the divider padding, like the From
        // and Subject rows, so every header row has the same height.
        VStack(alignment: .leading, spacing: 0) {
            if isAccessibilityFieldLayout {
                RecipientChipField(
                    label: String(localized: "To", bundle: .module),
                    labelWidth: fieldLabelWidth,
                    recipients: $to,
                    inputText: $toInputText,
                    suggestions: suggestions(for: .to),
                    focusedField: $focusedField,
                    field: .to,
                    onSubmit: { advanceFocus(from: .to) }
                ) {
                    EmptyView()
                }
            } else {
                headerRowHeight(RecipientChipField(
                    label: String(localized: "To", bundle: .module),
                    labelWidth: fieldLabelWidth,
                    recipients: $to,
                    inputText: $toInputText,
                    suggestions: suggestions(for: .to),
                    focusedField: $focusedField,
                    field: .to,
                    onSubmit: { advanceFocus(from: .to) }
                ) {
                    EmptyView()
                })
            }
            recipientRowDivider
            if isOptionalFieldsCollapsed {
                foldedSenderRow
            } else if isCcFieldVisible {
                headerRowHeight(RecipientChipField(
                    label: String(localized: "Cc", bundle: .module),
                    labelWidth: fieldLabelWidth,
                    recipients: $cc,
                    inputText: $ccInputText,
                    suggestions: suggestions(for: .cc),
                    focusedField: $focusedField,
                    field: .cc,
                    onSubmit: { advanceFocus(from: .cc) }
                ))
            }
            if !isOptionalFieldsCollapsed && isCcFieldVisible && isBccFieldVisible {
                // Cc and Bcc are full rows like To, each ending in a hairline.
                recipientRowDivider
            }
            if !isOptionalFieldsCollapsed && isBccFieldVisible {
                headerRowHeight(RecipientChipField(
                    label: String(localized: "Bcc", bundle: .module),
                    labelWidth: fieldLabelWidth,
                    recipients: $bcc,
                    inputText: $bccInputText,
                    suggestions: suggestions(for: .bcc),
                    focusedField: $focusedField,
                    field: .bcc,
                    onSubmit: { advanceFocus(from: .bcc) }
                ))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, fieldVerticalPadding)
    }

    private var headerRowMinHeight: CGFloat {
        #if os(iOS)
        scaledHeaderRowMinHeight
        #else
        ComposeLayout.headerRowMinHeight
        #endif
    }

    /// Recipient fields keep the shared header row height.
    private func headerRowHeight(_ field: some View) -> some View {
        field.frame(minHeight: headerRowMinHeight, alignment: .leading)
    }

    private var recipientRowDivider: some View {
        BrevDivider()
            .padding(.vertical, fieldVerticalPadding)
            // Match the panel's row dividers, which run to the window edge.
            .padding(.trailing, -contentHorizontalInset)
    }

    private var isCcFieldVisible: Bool {
        showCc || !cc.isEmpty
    }

    private var isBccFieldVisible: Bool {
        showBcc || !bcc.isEmpty
    }

    private var isFromFieldVisible: Bool {
        showFrom
            || selectedSenderOption.id != defaultSenderOptionID
            || isCcFieldVisible
            || isBccFieldVisible
    }

    /// The folded "From … Cc/Bcc" row of a new message. The signature picker
    /// sits in it too, so choosing a signature does not need Cc/Bcc opened
    /// first. Each control is its own button so neither swallows the other.
    @ViewBuilder
    private var foldedSenderRow: some View {
        #if os(macOS)
        // The From label shares the To/Subject column; the long
        // "Cc/Bcc, From:" label used to widen that whole column.
        HStack(alignment: .center, spacing: BrevSpacing.sm) {
            Button(action: expandOptionalFields) {
                HStack(alignment: .firstTextBaseline, spacing: BrevSpacing.sm) {
                    ComposeFieldLabel(String(localized: "From", bundle: .module))
                        .frame(width: fieldLabelWidth, alignment: .leading)
                    Text(currentFromEmail)
                        .brevFont(.body, desktopSize: 14)
                        .foregroundStyle(theme.textSecondary.color)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(String(localized: "Cc/Bcc, From: \(currentFromEmail)", bundle: .module))
            if showsSignaturePickerInFoldedRow {
                fromRowSignaturePicker
                    .fixedSize()
            }
            Button(action: expandOptionalFields) {
                Text(String(localized: "Cc/Bcc", bundle: .module))
                    .brevFont(.subheadline, desktopSize: 14)
                    .foregroundStyle(theme.semanticAccent.color)
            }
            .buttonStyle(.plain)
        }
        .frame(minHeight: headerRowMinHeight, alignment: .leading)
        #else
        let layout = isAccessibilityFieldLayout
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: BrevSpacing.xs))
            : AnyLayout(HStackLayout(spacing: BrevSpacing.sm))
        layout {
            Button(action: expandOptionalFields) {
                Group {
                    if isAccessibilityFieldLayout {
                        VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                            Text("Cc/Bcc", bundle: .module)
                                .brevFont(.subheadline)
                                .foregroundStyle(theme.semanticAccent.color)
                            Text(verbatim: currentFromEmail)
                                .brevFont(.caption)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    } else {
                        Text(String(localized: "Cc/Bcc, From: \(currentFromEmail)", bundle: .module))
                            .brevFont(.subheadline)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .foregroundStyle(theme.textSecondary.color)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, minHeight: headerRowMinHeight, alignment: .leading)
                // Include the row's existing divider spacing in the tap target.
                .padding(.vertical, fieldVerticalPadding)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.vertical, -fieldVerticalPadding)
            .accessibilityLabel(String(localized: "Cc/Bcc, From: \(currentFromEmail)", bundle: .module))
            if showsSignaturePickerInFoldedRow {
                fromRowSignaturePicker
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        // Rows stack at accessibility sizes, so only their content sets the height.
        .frame(minHeight: isAccessibilityFieldLayout ? nil : headerRowMinHeight, alignment: .leading)
        #endif
    }

    private func expandOptionalFields() {
        showCc = true
        showBcc = true
        showFrom = true
    }

    /// True when the folded sender row also shows the signature picker.
    var showsSignaturePickerInFoldedRow: Bool {
        isOptionalFieldsCollapsed && activeSignatureContext?.options.isEmpty == false
    }

    var isOptionalFieldsCollapsed: Bool {
        !isCcFieldVisible && !isBccFieldVisible && !isFromFieldVisible
    }

    private var recipientSearch: ComposeRecipientSearch? {
        ComposeRecipientSearch(focus: focusedField, to: toInputText, cc: ccInputText, bcc: bccInputText,
                               source: activeComposeSourceID, historyLoaded: indexedRecipientSource == activeComposeSourceID)
    }

    private func suggestions(for field: ComposeFocusField) -> [RecipientAutocompleteSuggestion] {
        guard let search = recipientSearch, search.field == field else { return [] }
        return recipientSuggestions?.visible(input: search.query.text, sourceID: search.query.sourceID) ?? []
    }

    private func updateRecipientSuggestions(_ search: ComposeRecipientSearch?) async {
        guard !Task.isCancelled else { return }
        guard let search else {
            recipientSuggestions = nil
            return
        }
        let lookupQuery = search.query
        let recentRecipientLookup = RecentRecipientLookup.shared
        let provider = ComposeRecipientAutocomplete.contactLookup(backend: selectedComposeBackend, session: composeContactLookup)
        let ownAddresses = Set(([selectedComposeBackend.account.emailAddress, selectedSenderOption.email] +
                aliases.map(\.email)).map { $0.lowercased() })
        let usesAppleContacts = RecipientSuggestionSettings.load().useAppleContacts
        let recentRecipients = await recentRecipientLookup.recipients(
            matching: lookupQuery.text,
            accountID: lookupQuery.sourceID.accountID
        )
        guard !Task.isCancelled else { return }

        @MainActor func publish(_ candidates: [RecipientAutocompleteCandidate], isFinal: Bool) {
            guard !Task.isCancelled, recipientSearch == search,
                  let rows = ComposeRecipientAutocomplete.updatedSuggestions(
                      for: lookupQuery, input: search.query.text, sourceID: activeComposeSourceID,
                      candidates: candidates, recipients: to + cc + bcc, isFinal: isFinal
                  ) else { return }
            recipientSuggestions = rows.isEmpty ? nil : RecipientSuggestionBatch(request: lookupQuery, rows: rows)
        }
        var candidates = recentRecipients.filter { !ownAddresses.contains($0.email.lowercased()) }.map { recipient in
            RecipientAutocompleteCandidate(
                result: ContactLookupResult(
                    id: "recent-recipient-\(recipient.id)",
                    displayName: recipient.displayName,
                    email: recipient.email,
                    sourceID: lookupQuery.sourceID
                ),
                source: .recentRecipients,
                previouslySentTo: recipient.lastSentAt != nil
            )
        }
        publish(candidates, isFinal: !usesAppleContacts && provider == nil)
        if usesAppleContacts {
            let appleContacts = await SystemContactsRecipientLookup.shared.contacts(matching: lookupQuery)
            guard !Task.isCancelled else { return }
            let contacts = appleContacts.map {
                RecipientAutocompleteCandidate(result: $0, source: .appleContacts)
            }
            candidates.insert(contentsOf: contacts, at: 0)
            publish(candidates, isFinal: provider == nil)
        }
        if let provider {
            let providerCandidates = await ComposeRecipientAutocomplete.providerCandidates {
                try await provider.contacts(matching: lookupQuery)
            }
            guard !Task.isCancelled else { return }
            candidates += providerCandidates
            publish(candidates, isFinal: true)
        }
    }

    private var activeComposeSourceID: MailSourceID {
        selectedComposeSourceID ?? MailSourceID(
            accountID: selectedComposeBackend.account.id,
            mailboxID: selectedComposeBackend.account.id
        )
    }

    private var selectedSenderOption: ComposeSenderOption {
        senderOptions.first { $0.id == selectedSenderID }
            ?? senderOptions.first { $0.sourceID == sourceID }
            ?? senderOptions.first
            ?? fallbackSenderOption
    }

    private var selectedComposeSourceID: MailSourceID? {
        selectedSenderOption.sourceID ?? sourceID
    }

    private var selectedComposeBackend: any MailBackend {
        backendForSenderSource(selectedComposeSourceID)
    }

    private var hasMultipleSenderOptions: Bool {
        senderOptions.count > 1
    }

    /// A chosen alias also counts when the account no longer has any, so the user can go back to the main address.
    private var hasAliasOptions: Bool {
        selectedAliasID != nil || selectedComposeBackend.capabilities.contains(.aliases) && !aliases.isEmpty
    }

    private var shouldShowFromPicker: Bool {
        hasMultipleSenderOptions || hasAliasOptions
    }

    private var fromField: some View {
        fromPickerField
            .padding(.vertical, fieldVerticalPadding)
    }

    @ViewBuilder
    private var fromPickerField: some View {
        fieldRow(label: String(localized: "From", bundle: .module)) {
            HStack(alignment: .center, spacing: BrevSpacing.sm) {
                fromSenderControl
                Spacer(minLength: BrevSpacing.sm)
                fromRowSignaturePicker
            }
        }
    }

    @ViewBuilder
    private var fromSenderControl: some View {
        if shouldShowFromPicker {
            // The visible row is a plain label so the address starts on the
            // same x as To/Subject field text — a borderless Menu paints its
            // own ~5 pt label inset, which visibly drifted the From row.
            // An invisible Menu overlay supplies the interaction.
            fromPickerLabel
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .accessibilityHidden(true)
                .overlay {
                    Menu {
                        fromPickerMenuContent
                    } label: {
                        Color.clear
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .accessibilityLabel(String(localized: "From", bundle: .module))
                    .accessibilityValue(currentFromEmail)
                }
                .help(
                    hasMultipleSenderOptions
                        ? String(localized: "Choose sender", bundle: .module)
                        : String(localized: "Send from a different alias", bundle: .module)
                )
        } else {
            Text(currentFromEmail)
                .brevFont(.body, desktopSize: 14)
                .foregroundStyle(theme.textTertiary.color)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Signature picker at the trailing edge of the From row, mirroring Apple
    /// Mail's "Signatur:" control. Shown only when the account exposes signature
    /// options.
    @ViewBuilder
    private var fromRowSignaturePicker: some View {
        if let activeSignatureContext, !activeSignatureContext.options.isEmpty {
            Menu {
                signatureMenuContent
            } label: {
                HStack(spacing: BrevSpacing.xxs) {
                    Text("signature.label", bundle: .module)
                        .foregroundStyle(theme.textTertiary.color)
                    Text(verbatim: selectedSignature?.title ?? String(localized: "None", bundle: .module))
                        .foregroundStyle(theme.textSecondary.color)
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down")
                        .foregroundStyle(theme.textTertiary.color)
                }
                .brevFont(.footnote)
                .frame(minHeight: ComposeLayout.fieldAccessorySize)
            }
            .menuStyle(.borderlessButton)
            .lineLimit(1)
            .help(signatureMenuHelpText)
            .accessibilityLabel(String(localized: "Signature", bundle: .module))
            .accessibilityValue(selectedSignature?.title ?? String(localized: "None", bundle: .module))
        }
    }

    private var fromPickerLabel: some View {
        HStack(spacing: BrevSpacing.xs) {
            Text(currentFromEmail)
                .brevFont(.body, desktopSize: 14)
                .foregroundStyle(theme.textPrimary.color)
                .lineLimit(1)
            Image(systemName: "chevron.up.chevron.down")
                .font(.caption2)
                .foregroundStyle(theme.textTertiary.color)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var fromPickerMenuContent: some View {
        if hasMultipleSenderOptions {
            ForEach(senderOptions) { option in
                Button {
                    selectSender(option)
                } label: {
                    senderMenuLabel(
                        title: option.title,
                        subtitle: option.subtitle,
                        isSelected: selectedSenderOption.id == option.id
                    )
                }
                .disabled(!ComposeDraftRestoration.allowsSender(
                    option,
                    current: selectedSenderOption,
                    isRestored: locksSenderToOriginalSource
                ))
            }
        }

        if hasAliasOptions {
            if hasMultipleSenderOptions {
                Divider()
            }

            if fallbackAliasID == nil {
                Button {
                    selectAlias(nil)
                } label: {
                    senderMenuLabel(
                        title: selectedSenderOption.email,
                        subtitle: selectedSenderOption.title,
                        isSelected: selectedAliasID == nil
                    )
                }

                Divider()
            }

            ForEach(aliases) { alias in
                Button {
                    selectAlias(alias.id)
                } label: {
                    senderMenuLabel(
                        title: alias.displayName?.isEmpty == false ? alias.displayName ?? alias.email : alias.email,
                        subtitle: alias.displayName?.isEmpty == false ? alias.email : nil,
                        isSelected: senderAliasID == alias.id
                    )
                }
            }
        }
    }

    private func senderMenuLabel(
        title: String,
        subtitle: String?,
        isSelected: Bool
    ) -> some View {
        Label {
            if let subtitle, !subtitle.isEmpty, subtitle != title {
                VStack(alignment: .leading, spacing: 0) {
                    Text(title)
                    Text(subtitle)
                        .brevFont(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text(title)
            }
        } icon: {
            if isSelected {
                Image(systemName: "checkmark")
                    .accessibilityHidden(true)
            }
        }
    }

    @ViewBuilder
    private var subjectField: some View {
        fieldRow(label: String(localized: "Subject", bundle: .module)) {
            TextField("", text: $subject)
                .textFieldStyle(.plain)
                .brevFont(.body, desktopSize: 14)
                .foregroundStyle(theme.textPrimary.color)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel(String(localized: "Subject", bundle: .module))
                .focused($focusedField, equals: .subject)
                .submitLabel(.next)
                .onSubmit { advanceFocus(from: .subject) }
        }
        .padding(.vertical, fieldVerticalPadding)
    }

    @ViewBuilder
    private func fieldRow<Content: View>(
        label: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        if isAccessibilityFieldLayout {
            VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                fieldLabel(label)
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            HStack(alignment: .firstTextBaseline, spacing: BrevSpacing.sm) {
                fieldLabel(label)
                    .frame(width: fieldLabelWidth, alignment: .leading)
                content()
            }
            .frame(minHeight: headerRowMinHeight)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func fieldLabel(_ label: String) -> some View {
        ComposeFieldLabel(label)
    }

    @ViewBuilder
    private var attachmentsList: some View {
        if !pendingAttachments.isEmpty || !forwardedFiles.rows.isEmpty {
            ComposeAttachmentRows(
                attachments: pendingAttachments,
                retry: retryAttachmentUpload,
                remove: removeAttachment,
                onFailure: { errorMessage = $0 },
                forwarded: forwardedFiles.rows,
                retryForwarded: retryForwardedFile,
                removeForwarded: removeForwardedFile
            )
            BrevDivider()
        }
    }

    @ViewBuilder
    private var bodyField: some View {
        if restorationBlocksWork {
            VStack(spacing: BrevSpacing.md) {
                if isDraftRestorationPending, draftRestorationError == nil {
                    ProgressView(String(localized: "Restoring draft…", bundle: .module))
                } else {
                    Text(draftRestorationError ?? ComposeDraftBodyRestoration.unsupportedMessage)
                        .foregroundStyle(theme.textSecondary.color)
                }
                Button(String(localized: "Close", bundle: .module)) { close() }
            }
            .padding(BrevSpacing.lg)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            #if os(macOS)
            ZStack {
                VStack(spacing: 0) {
                    composeBodyEditor
                    preservedQuotedSection
                }
                .opacity(showsHTMLPreview ? 0 : 1)
                .disabled(showsHTMLPreview)
                .allowsHitTesting(!showsHTMLPreview)
                .accessibilityHidden(showsHTMLPreview)
                if showsHTMLPreview {
                    composeHTMLPreview
                        .padding(BrevSpacing.lg)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .environment(\.colorScheme, bodyAppearance.colorScheme)
                }
            }
            .overlay(alignment: .bottom) {
                if showsMacFloatingFormattingBar {
                    macFloatingFormattingBar
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                }
            }
            .background(contrastingBodyBackground)
            #else
            VStack(spacing: 0) {
                composeBodyEditor
                preservedQuotedSection
            }
            .background(contrastingBodyBackground)
            #endif
        }
    }

    @ViewBuilder
    private var preservedQuotedSection: some View {
        if let restoredBody, let preservedQuotedHTML = restoredBody.preservedQuotedHTML {
            ComposePreservedQuoteSection(
                preservedQuotedHTML: preservedQuotedHTML,
                inheritedDirection: restoredBody.inheritedDirection,
                leadingContextText: bodyText,
                inlineImages: inlineImageRegistry.staged,
                stripTrackingPixels: stripTrackingPixels,
                fontFamily: composeFontFamily,
                textSize: MailboxTextSize(rawValue: mailboxTextSizeRaw) ?? .medium,
                renderingMode: ComposeHTMLPreviewSource.renderingMode(for: bodyAppearance)
            )
            .environment(\.colorScheme, bodyAppearance.colorScheme)
        }
    }

    #if os(macOS)
    func toggleHTMLPreview() {
        htmlPublicationFlushBox.performFlush()
        showsHTMLPreview.toggle()
    }
    #endif

    /// The body is transparent so it shares the window surface, except when an
    /// explicit Light or Dark editor would put its text on a window of the other mode.
    @ViewBuilder
    private var contrastingBodyBackground: some View {
        if bodyAppearanceSelection.paintsOwnBackground(themeMode: theme.mode) {
            bodyAppearance.editorTheme.bgPrimary.color
        }
    }

    private var composeBodyEditor: some View {
        ComposeBodyEditor(
            text: Binding(
                get: { editorBody.text },
                set: { newValue in
                    editorBody.text = newValue
                    bodyEditRevision &+= 1
                    hasUnreconciledBodyEdit = true
                    if !cachedBodyDirtyFlag, let dismissalBaseline {
                        cachedBodyDirtyFlag = computeExactIsDirtyForDismissal(baseline: dismissalBaseline)
                    }
                }
            ),
            richHTML: Binding(
                get: { editorBody.html },
                set: { newValue in
                    editorBody.html = newValue
                    bodyEditRevision &+= 1
                }
            ),
            selection: Binding(
                get: { cursorBox.selection },
                set: { cursorBox.setSelection($0) }
            ),
            insertionPoint: Binding(
                get: { cursorBox.insertionPoint },
                set: { cursorBox.insertionPoint = $0 }
            ),
            bodyFormat: composeBodyFormat,
            appearance: bodyAppearance,
            htmlPublicationFlushBox: htmlPublicationFlushBox,
            textCheckingConfiguration: ComposeTextCheckingPolicy.configuration(isEnabled: textCheckingEnabled),
            fontFamily: composeFontFamily,
            textSize: MailboxTextSize(rawValue: mailboxTextSizeRaw) ?? .medium,
            inlineImageRegistry: inlineImageRegistry,
            onInlineImageRejected: { message in
                errorMessage = message
            },
            onRequestLinkSheet: { input in
                linkSheetInput = input
            },
            iosRichTextTargetBox: iosRichTextTargetBox,
            onDropFileURLs: { urls in
                Task { await importAttachments(from: urls) }
            },
            onFileDragTargetChanged: { isTargeted in
                isDropTargeted = isTargeted
            },
            quoteProtection: quoteProtection,
            focusRequest: bodyFocusRequest,
            macRichTextTargetBox: macRichTextTargetBox,
            restoredAttributedText: restoredBody?.attributedText,
            bottomContentInset: composeBodyBottomContentInset
        )
        #if os(iOS)
        .overlay(alignment: .topLeading) {
            if editorBody.text.isEmpty {
                bodyPlaceholder
            }
        }
        #endif
        .padding(.horizontal, contentHorizontalInset)
        .padding(.vertical, BrevSpacing.lg)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .environment(\.colorScheme, bodyAppearance.colorScheme)
        .overlay(alignment: .topTrailing) {
            if inlineImageRegistry.pendingImport != nil {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel(Text("Loading image", bundle: .module))
                    .padding(BrevSpacing.md)
            }
        }
        .contextMenu {
            selectedTextAIContextMenu
        }
    }

    #if os(iOS)
    /// Shows where the text goes while the body is empty, in the editor's own
    /// font. The text view already says "Message body" to VoiceOver.
    private var bodyPlaceholder: some View {
        Text("Write your message", bundle: .module)
            .font(Font(ComposeEditorTypography.uiFont(
                family: composeFontFamily,
                textSize: MailboxTextSize(rawValue: mailboxTextSizeRaw) ?? .medium,
                compatibleWith: UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicTypeSize))
            )))
            .foregroundStyle(bodyAppearance.editorTheme.textSecondary.color)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
    #endif

    #if os(macOS)
    private var composeHTMLPreview: some View {
        let fontFamily = composeFontFamily
        let textSize = MailboxTextSize(rawValue: mailboxTextSizeRaw) ?? .medium
        let html = ComposeHTMLPreviewSource.html(
            richHTML: bodyHTML,
            plainBody: bodyText,
            preservedQuotedHTML: restoredBody?.preservedQuotedHTML,
            quoteSeparatorHTML: restoredBody?.quoteSeparatorHTML ?? "",
            outerWrapperOpenHTML: restoredBody?.outerWrapperOpenHTML ?? "",
            outerWrapperCloseHTML: restoredBody?.outerWrapperCloseHTML ?? "",
            inlineImages: inlineImageRegistry.staged
        )
        return ScrollView {
            HTMLBodyWebView(
                store: htmlPreviewWebViewStore,
                html: html,
                allowRemoteContent: false,
                stripTrackingPixels: stripTrackingPixels,
                fontFamily: fontFamily,
                textSize: textSize,
                renderingMode: ComposeHTMLPreviewSource.renderingMode(for: bodyAppearance),
                onOpenURL: { _ in }
            )
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .accessibilityLabel(String(localized: "HTML preview", bundle: .module))
    }

    #endif

    /// Seeds an initial AI preview state for internal layout tests (#366).
    func initialAIPreview(_ preview: ComposeAIPreviewState) -> ComposeView {
        var copy = self
        copy._aiPreview = State(initialValue: preview)
        return copy
    }

    private var composeBodyBottomContentInset: CGFloat {
        #if os(macOS)
        ComposeLiquidGlass.macFloatingFormattingBarBottomInset(isVisible: showsMacFloatingFormattingBar)
        #else
        0
        #endif
    }

    #if os(macOS)
    /// Seeds whether the macOS floating formatting bar starts visible for layout and snapshot tests.
    func initialFormattingBarVisible(_ isVisible: Bool) -> ComposeView {
        var copy = self
        copy._showsFormattingBar = State(initialValue: isVisible)
        return copy
    }

    private var showsMacFloatingFormattingBar: Bool {
        hostStyle == .window
            && composeBodyFormat == .richTextHTML
            && showsFormattingBar
            && !showsHTMLPreview
    }

    /// Toolbar `Aa` toggle for the detached macOS compose window; shows or hides
    /// the bottom-floating Liquid Glass formatting pill bar without moving focus
    /// out of the editor.
    @ViewBuilder
    private var macWindowFormatToggleButton: some View {
        if composeBodyFormat == .richTextHTML {
            let isDisabled = ComposeLiquidGlass.isMacFormatToggleDisabled(
                isInteractionBlocked: isInteractionBlocked,
                showsHTMLPreview: showsHTMLPreview
            )
            let isSelected = showsFormattingBar && !showsHTMLPreview
            Button {
                if reduceMotion {
                    showsFormattingBar.toggle()
                } else {
                    withAnimation(.snappy(duration: 0.22)) {
                        showsFormattingBar.toggle()
                    }
                }
            } label: {
                Label(ComposeToolbarAction.format.accessibilityLabel, systemImage: "textformat")
                    .labelStyle(.titleAndIcon)
                    .brevFont(.subheadline, desktopSize: 13)
                    .lineLimit(1)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(isSelected ? theme.semanticAccent.color : theme.textPrimary.color)
                    .frame(maxWidth: .infinity, minHeight: toolbarMetrics.buttonSize)
                    .background(
                        Capsule().fill(
                            isSelected ? theme.semanticAccent.color.opacity(0.16) : Color.clear
                        )
                    )
                    .frame(height: toolbarMetrics.hitTargetSize)
                    .contentShape(Rectangle())
            }
            .brevPlainButtonStyle()
            .disabled(isDisabled)
            .accessibilityLabel(ComposeToolbarAction.format.accessibilityLabel)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
            .help(ComposeToolbarAction.format.accessibilityLabel)
        }
    }

    /// Bottom-floating Liquid Glass rich-text formatting pill bar hovering above
    /// the detached macOS compose canvas alongside an AI `Write` cluster.
    private var macFloatingFormattingBar: some View {
        let usesGlass = ComposeLiquidGlass.isEnabled(reduceTransparency: reduceTransparency)
        return ComposeLiquidGlass.Container(spacing: BrevSpacing.sm) {
            HStack(spacing: BrevSpacing.sm) {
                HStack(spacing: BrevSpacing.xxs) {
                    ForEach(
                        [ComposeRichTextCommand.bold, .italic, .underline, .strikethrough],
                        id: \.self
                    ) { command in
                        macFormattingBarButton(command)
                    }

                    macFormattingBarSeparator

                    Menu {
                        formatMenuSection([.heading1, .heading2, .heading3])
                    } label: {
                        Image(systemName: "textformat.size")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(theme.textPrimary.color)
                            .frame(width: 28, height: 28)
                            .contentShape(Circle())
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .disabled(isInteractionBlocked)
                    .accessibilityLabel(String(localized: "Heading", bundle: .module))
                    .help(String(localized: "Heading", bundle: .module))

                    ForEach(
                        [ComposeRichTextCommand.bulletedList, .numberedList, .insertLink],
                        id: \.self
                    ) { command in
                        macFormattingBarButton(command)
                    }

                    macFormattingBarSeparator

                    Menu {
                        formatMenuSection([.inlineCode, .codeBlock, .insertTable, .insertImage])
                        Divider()
                        formatMenuSection([.clearFormatting])
                        Divider()
                        formatMenuSection([.undo, .redo])
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(theme.textSecondary.color)
                            .frame(width: 28, height: 28)
                            .contentShape(Circle())
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .disabled(isInteractionBlocked)
                    .accessibilityLabel(ComposeToolbarAction.format.accessibilityLabel)
                    .help(ComposeToolbarAction.format.accessibilityLabel)
                }
                .padding(.horizontal, BrevSpacing.sm)
                .padding(.vertical, BrevSpacing.xxs)
                .background(Capsule().fill(theme.bgSecondary.color.opacity(usesGlass ? 0.36 : 1)))
                .overlay(Capsule().strokeBorder(theme.border.color.opacity(usesGlass ? 0.45 : 1), lineWidth: 0.75))
                .composeGlassCapsule(interactive: true)
                .shadow(
                    color: theme.textPrimary.color.opacity(theme.mode == .dark ? 0.28 : 0.08),
                    radius: 8,
                    x: 0,
                    y: 3
                )

                if aiAvailability.providerUnavailableReason == nil {
                    Menu {
                        aiWriterMenuContent
                    } label: {
                        Label(String(localized: "Write", bundle: .module), systemImage: "sparkles")
                            .brevFont(.footnote)
                            .foregroundStyle(aiWriterMenuDisabled ? theme.textTertiary.color : theme.textPrimary.color)
                            .padding(.horizontal, BrevSpacing.sm)
                            .frame(height: 36)
                            .contentShape(Capsule())
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .disabled(aiWriterMenuDisabled)
                    .help(ComposeToolbarAction.aiWriter.accessibilityLabel)
                    .background(Capsule().fill(theme.bgSecondary.color.opacity(usesGlass ? 0.36 : 1)))
                    .overlay(Capsule().strokeBorder(theme.border.color.opacity(usesGlass ? 0.45 : 1), lineWidth: 0.75))
                    .composeGlassCapsule(interactive: !aiWriterMenuDisabled)
                    .shadow(
                        color: theme.textPrimary.color.opacity(theme.mode == .dark ? 0.28 : 0.08),
                        radius: 8,
                        x: 0,
                        y: 3
                    )
                }

                Button {
                    if reduceMotion {
                        showsFormattingBar = false
                    } else {
                        withAnimation(.snappy(duration: 0.22)) {
                            showsFormattingBar = false
                        }
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(theme.textSecondary.color)
                        .frame(width: 32, height: 32)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .background(Circle().fill(theme.bgSecondary.color.opacity(usesGlass ? 0.36 : 1)))
                .overlay(Circle().strokeBorder(theme.border.color.opacity(usesGlass ? 0.45 : 1), lineWidth: 0.75))
                .composeGlassCircle(interactive: true)
                .accessibilityLabel(ComposeToolbarAction.close.accessibilityLabel)
                .help(ComposeToolbarAction.close.accessibilityLabel)
            }
        }
        .padding(.horizontal, BrevSpacing.md)
        .padding(.bottom, BrevSpacing.md)
    }

    private var macFormattingBarSeparator: some View {
        Rectangle()
            .fill(theme.border.color.opacity(0.6))
            .frame(width: 1, height: 16)
            .padding(.horizontal, BrevSpacing.xxs)
            .accessibilityHidden(true)
    }

    private func macFormattingBarButton(_ command: ComposeRichTextCommand) -> some View {
        Button {
            performMacRichTextCommand(command)
        } label: {
            Image(systemName: command.systemImage)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(theme.textPrimary.color)
                .frame(width: 28, height: 28)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(isInteractionBlocked)
        .accessibilityLabel(command.label)
        .help(command.label)
    }

    /// Dispatches a rich-text command through the responder chain first so
    /// NSTextView keeps first-responder focus, falling back to the mounted
    /// editor target when focus temporarily moved to a menu or header field.
    private func performMacRichTextCommand(_ command: ComposeRichTextCommand) {
        if NSApp.sendAction(command.actionSelector, to: nil, from: nil) {
            return
        }
        guard let target = macRichTextTargetBox.target else { return }
        switch command {
        case .bold: target.brevToggleBold(nil)
        case .italic: target.brevToggleItalic(nil)
        case .strikethrough: target.brevToggleStrikethrough(nil)
        case .heading1: target.brevToggleHeading1(nil)
        case .heading2: target.brevToggleHeading2(nil)
        case .heading3: target.brevToggleHeading3(nil)
        case .inlineCode: target.brevToggleInlineCode(nil)
        case .codeBlock: target.brevToggleCodeBlock(nil)
        case .insertTable: target.brevInsertTable(nil)
        case .insertLink: target.brevInsertLink(nil)
        case .bulletedList: target.brevToggleBulletedList(nil)
        case .numberedList: target.brevToggleNumberedList(nil)
        case .insertImage: target.brevInsertImage(nil)
        case .clearFormatting: target.brevClearFormatting(nil)
        case .underline, .undo, .redo:
            break
        }
    }
    #endif

    @ViewBuilder
    private var aiPreviewPanel: some View {
        if let aiPreview {
            BrevDivider()
            VStack(alignment: .leading, spacing: BrevSpacing.sm) {
                HStack(spacing: BrevSpacing.sm) {
                    Image(systemName: aiPreview.action.symbolName)
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(theme.accent.color)
                    Text(aiPreview.title)
                        .brevFont(.headline)
                        .foregroundStyle(theme.textPrimary.color)
                    Spacer()
                    Text(aiPreview.providerLabel)
                        .brevFont(.caption)
                        .foregroundStyle(theme.textSecondary.color)
                }
                aiPreviewBody(aiPreview)
                aiPreviewActions(aiPreview)
            }
            .padding(.horizontal, BrevSpacing.lg)
            .padding(.vertical, BrevSpacing.md)
            .background(
                BrevWindowSurfaceBackground(role: .utility)
                    .opacity(0.92)
            )
        }
    }

    @ViewBuilder
    private func aiPreviewBody(_ preview: ComposeAIPreviewState) -> some View {
        switch preview.phase {
        case .loading:
            HStack(spacing: BrevSpacing.sm) {
                ProgressView()
                    .controlSize(.small)
                Text("Generating preview", bundle: .module)
                    .brevFont(.subheadline)
                    .foregroundStyle(theme.textSecondary.color)
            }
        case .success(let generatedText):
            VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                Text("Original", bundle: .module)
                    .brevFont(.caption)
                    .foregroundStyle(theme.textTertiary.color)
                Text(preview.originalText)
                    .brevFont(.footnote)
                    .foregroundStyle(theme.textSecondary.color)
                    .lineLimit(3)
                Text("Preview", bundle: .module)
                    .brevFont(.caption)
                    .foregroundStyle(theme.textTertiary.color)
                    .padding(.top, BrevSpacing.xs)
                ScrollView {
                    Text(generatedText)
                        .brevFont(.body)
                        .foregroundStyle(theme.textPrimary.color)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .frame(
                    minHeight: InlineReplyPreviewLayout.previewTextMinHeight(isInline: hostStyle == .inline),
                    maxHeight: ComposeLayout.aiPreviewMaxHeight
                )
            }
        case .failure(let message):
            BrevInlineStatus(
                message: message,
                tone: .danger,
                lineLimit: 3
            )
        }
    }

    private func aiPreviewActions(_ preview: ComposeAIPreviewState) -> some View {
        ObservationScope {
            HStack(spacing: BrevSpacing.sm) {
                if preview.generatedText != nil {
                    Button(preview.replaceActionTitle) {
                        applyAIPreview(.replaceTarget)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!canApplyAIPreview(preview, action: .replaceTarget))

                    if preview.applyTarget == .body, bodyInsertionPoint != nil {
                        Button(String(localized: "Insert at Cursor", bundle: .module)) {
                            applyAIPreview(.insertAtCursor)
                        }
                        .buttonStyle(.bordered)
                        .disabled(!canApplyAIPreview(preview, action: .insertAtCursor))
                    }

                    Button(String(localized: "Copy", bundle: .module)) {
                        if let text = preview.copyText {
                            copyToPasteboard(text)
                        }
                    }
                    .buttonStyle(.bordered)
                }

                Spacer()

                Button(String(localized: "Try Again", bundle: .module)) {
                    retryAIPreview(preview)
                }
                .buttonStyle(.bordered)
                .disabled(!preview.canRetry(
                    currentBodyText: bodyText,
                    currentSelection: bodySelection,
                    currentSubject: subject
                ) || isAIWorking)

                Button(String(localized: "Cancel", bundle: .module)) {
                    cancelAIPreview()
                }
                .buttonStyle(.bordered)
            }
        }
    }

    private var bodyAppearance: ComposeBodyAppearance {
        bodyAppearanceSelection.resolved(for: theme.mode)
    }

    private var bodyAppearanceSelection: ComposeBodyAppearance {
        ComposeBodyAppearance.resolve(bodyAppearanceRaw)
    }

    private var composeBodyFormat: ComposeBodyFormat {
        if let restoredBody { return restoredBody.editorFormat }
        switch composeMessageFormatRaw {
        case "plainText":
            return .plainText
        case "automatic", "richText":
            return .richTextHTML
        default:
            return .richTextHTML
        }
    }

    private var selectedSignature: ComposeSignatureOption? {
        activeSignatureContext?.options.first { $0.id == selectedSignatureID }
    }

    private var signatureMenuHelpText: String {
        if let selectedSignature {
            return String(localized: "Signature: \(selectedSignature.title)", bundle: .module)
        }
        return String(localized: "No signature", bundle: .module)
    }

    @ViewBuilder
    private var receiptOptionsMenuContent: some View {
        Toggle(isOn: $requestReadReceipt) {
            Label(String(localized: "Request read receipt", bundle: .module), systemImage: "envelope.badge")
        }
    }

    @ViewBuilder
    private var formatMenu: some View {
        if composeBodyFormat == .richTextHTML {
            #if os(macOS)
            Menu {
                richTextFormattingMenuContent
            } label: {
                toolbarControlIcon("textformat")
            }
            .menuStyle(.button)
            .brevPlainButtonStyle()
            .frame(width: toolbarMetrics.hitTargetSize, height: toolbarMetrics.hitTargetSize)
            .disabled(isInteractionBlocked)
            .accessibilityLabel(String(localized: "Format", bundle: .module))
            .help(String(localized: "Format", bundle: .module))
            #else
            Menu {
                iosRichTextFormattingMenuContent
            } label: {
                toolbarControlIcon("textformat")
            }
            .disabled(isInteractionBlocked)
            .brevDisabledFade(isInteractionBlocked)
            .accessibilityLabel(String(localized: "Format", bundle: .module))
            #endif
        }
    }

    #if os(iOS)
    @ViewBuilder
    private var iosRichTextFormattingMenuContent: some View {
        ForEach(ComposeRichTextCommand.iosEssentials, id: \.self) { command in
            Button {
                if command == .insertImage {
                    isInlineImagePickerPresented = true
                } else {
                    command.perform(iosTarget: iosRichTextTargetBox.target)
                }
            } label: {
                Label(command.label, systemImage: command.systemImage)
            }
            .disabled(isInteractionBlocked)
        }
    }
    #endif

    @ViewBuilder
    private var richTextFormattingMenuContent: some View {
        if composeBodyFormat == .richTextHTML {
            formatMenuSection([.bold, .italic, .underline, .strikethrough, .inlineCode])
            Divider()
            Menu {
                formatMenuSection([.heading1, .heading2, .heading3])
            } label: {
                Label(String(localized: "Heading", bundle: .module), systemImage: "textformat.size")
            }
            .disabled(isInteractionBlocked)
            Divider()
            #if os(macOS)
            formatMenuSection([
                .insertLink, .bulletedList, .numberedList, .codeBlock, .insertTable, .insertImage
            ])
            Divider()
            formatMenuSection([.clearFormatting])
            Divider()
            formatMenuSection([.undo, .redo])
            #else
            formatMenuSection([.insertLink, .bulletedList, .numberedList, .codeBlock, .insertTable])
            Divider()
            formatMenuSection([.clearFormatting])
            #endif
        }
    }

    @ViewBuilder
    private func formatMenuSection(_ commands: [ComposeRichTextCommand]) -> some View {
        ForEach(commands, id: \.self) { command in
            Button {
                // macOS ignores the target (responder chain); iOS needs it,
                // otherwise the compact overflow's Format submenu is a no-op.
                command.perform(iosTarget: iosRichTextTargetBox.target)
            } label: {
                Label(command.label, systemImage: command.systemImage)
            }
            .disabled(isInteractionBlocked)
        }
    }

    func applySignatureSelection(_ option: ComposeSignatureOption?) {
        bodyText = ComposeSignatureBodyPolicy.body(
            afterSelecting: option?.body,
            in: bodyText,
            replacing: insertedSignatureBody
        )
        selectedSignatureID = option?.id
        insertedSignatureBody = ComposeSignatureBodyPolicy.managedSignatureBody(from: option?.body)
    }

    /// The menu items shared by the iOS in-content toolbar and the macOS
    /// native toolbar. Only the label/placement differs per platform.
    @ViewBuilder
    private var signatureMenuContent: some View {
        if let activeSignatureContext, !activeSignatureContext.options.isEmpty {
            Button {
                applySignatureSelection(nil)
            } label: {
                if selectedSignatureID == nil {
                    Label(String(localized: "No signature", bundle: .module), systemImage: "checkmark")
                } else {
                    Text("No signature", bundle: .module)
                }
            }

            Divider()

            ForEach(activeSignatureContext.options) { option in
                Button {
                    applySignatureSelection(option)
                } label: {
                    if selectedSignatureID == option.id {
                        Label(option.title, systemImage: "checkmark")
                    } else {
                        Text(option.title)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var securityMenuContent: some View {
        let supportsOutboundSMIME = selectedComposeBackend.extendedCapabilities.contains(.outboundSMIME)
        Toggle(
            isOn: Binding(
                get: { signMessage },
                set: { newValue in
                    hasExplicitSecuritySelection = true
                    signMessage = newValue
                }
            )
        ) {
            Label(String(localized: "Sign message", bundle: .module), systemImage: "signature")
        }
        .disabled(!hasTrustedSigningIdentity || (!supportsOutboundSMIME && !signMessage))

        Toggle(
            isOn: Binding(
                get: { encryptMessage },
                set: { newValue in
                    hasExplicitSecuritySelection = true
                    encryptMessage = newValue
                }
            )
        ) {
            Label(String(localized: "Encrypt message", bundle: .module), systemImage: "lock")
        }
        .disabled(!hasTrustedEncryptionIdentity || (!supportsOutboundSMIME && !encryptMessage))

        if !supportsOutboundSMIME {
            Divider()
            Text(
                "This account doesn't support S/MIME signing or encryption. Switch to a supported account or turn off message security before sending.",
                bundle: .module
            )
        } else if !hasTrustedSigningIdentity || !hasTrustedEncryptionIdentity {
            Divider()
            if !hasTrustedSigningIdentity {
                Text("No trusted signing identities available.", bundle: .module)
            }
            if !hasTrustedEncryptionIdentity {
                Text("No trusted encryption identities available.", bundle: .module)
            }
        }
    }

    private var activeSignatureContext: ComposeSignatureContext? {
        currentSignatureContext ?? signatureContext
    }

    // MARK: - Templates

    private var templatePickerSheet: some View {
        TemplatePickerView(
            templateSettings: $templateSettings,
            accountID: selectedComposeBackend.account.id,
            currentSubject: subject,
            currentBody: bodyText,
            onInsert: { template in
                let newBody = ComposeTemplateBodyPolicy.body(
                    applying: template,
                    to: bodyText,
                    selection: bodySelection,
                    insertionPoint: bodyInsertionPoint,
                    currentSignatureBody: currentSignatureContext?.options.first { $0.id == selectedSignatureID }?.body,
                    previousSignatureBody: insertedSignatureBody
                )
                bodyText = newBody
                subject = ComposeTemplateBodyPolicy.subject(applying: template, to: subject)
                var settings = templateSettings
                settings.recordUsage(id: template.id)
                settings.save(to: .standard)
                templateSettings = settings
            },
            onSaveAsTemplate: { name in
                var settings = templateSettings
                let template = MessageTemplate(
                    name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                    body: bodyText,
                    subject: subject.isEmpty ? nil : subject
                )
                settings.add(template)
                settings.save(to: .standard)
                templateSettings = settings
            }
        )
        .brevSheetAppearance(theme)
    }

    // MARK: - Undo-send

    private func beginUndoSend(action: @escaping @MainActor () async -> Void) {
        if draftRecoveryNotice == .sendStoppedInBackground { draftRecoveryNotice = nil }
        let delaySeconds = ComposeUndoSendPolicy.delaySeconds()
        guard delaySeconds > 0 else {
            // Until `send()` sets `isSending`, this keeps a close from
            // slipping in and abandoning the send.
            isStartingImmediateSend = true
            Task { @MainActor in
                defer { isStartingImmediateSend = false }
                try? await ComposeUndoSendCountdown.run(
                    delaySeconds: delaySeconds,
                    onProgress: { _, _ in },
                    onCountdownComplete: {},
                    send: action
                )
            }
            return
        }
        pendingUndoSendCountdown = delaySeconds
        pendingUndoSendProgress = 0
        pendingUndoSendStartedAt = ProcessInfo.processInfo.systemUptime
        pendingUndoSendDuration = TimeInterval(delaySeconds)
        pendingUndoSendTask = Task { @MainActor in
            do {
                try await ComposeUndoSendCountdown.run(
                    delaySeconds: delaySeconds,
                    onProgress: { remaining, progress in
                        pendingUndoSendCountdown = remaining
                        pendingUndoSendProgress = progress
                    },
                    onCountdownComplete: {
                        pendingUndoSendTask = nil
                        pendingUndoSendCountdown = 0
                        pendingUndoSendProgress = 1
                        pendingUndoSendStartedAt = nil
                        pendingUndoSendDuration = 0
                    },
                    send: action
                )
            } catch is CancellationError {
                return
            } catch {
                pendingUndoSendTask = nil
                pendingUndoSendCountdown = 0
                pendingUndoSendProgress = 0
                pendingUndoSendStartedAt = nil
                pendingUndoSendDuration = 0
            }
        }
    }

    private func cancelUndoSend() {
        pendingUndoSendTask?.cancel()
        pendingUndoSendTask = nil
        pendingUndoSendCountdown = 0
        pendingUndoSendProgress = 0
        pendingUndoSendStartedAt = nil
        pendingUndoSendDuration = 0
    }

    // MARK: - AI Writer

    @ViewBuilder
    private var aiWriterMenuContent: some View {
        if let providerUnavailableReason = aiAvailability.providerUnavailableReason {
            Label(providerUnavailableReason.title, systemImage: "exclamationmark.triangle")
            Text(aiUnavailableHelpText(for: providerUnavailableReason))
        } else if !aiWriterSettings.isAvailable {
            Button(String(localized: "enableAiWriter.menu", bundle: .module)) {
                showAIConsent = true
            }
            Text(AIWriterDisclosure.defaultProvider.transparencyLabel)
        } else if let aiBackend {
            Button {
                aiPromptDraftText = ""
                showAIPromptDraft = true
            } label: {
                Label(
                    ComposeAIAction.draftFromPrompt.title,
                    systemImage: ComposeAIAction.draftFromPrompt.symbolName
                )
            }
            .disabled(disabledReasonForPromptEntry() != nil)

            Button {
                Task { await runAIAction(.draftReply, backend: aiBackend) }
            } label: {
                Label(ComposeAIAction.draftReply.title, systemImage: ComposeAIAction.draftReply.symbolName)
            }
            .disabled(disabledReason(for: .draftReply) != nil)

            Button {
                Task { await runAIAction(.suggestSubject, backend: aiBackend) }
            } label: {
                Label(ComposeAIAction.suggestSubject.title, systemImage: ComposeAIAction.suggestSubject.symbolName)
            }
            .disabled(disabledReason(for: .suggestSubject) != nil)

            Divider()

            ForEach(ComposeAIAction.wholeDraftShortcutActions) { aiAction in
                Button {
                    Task { await runAIAction(aiAction, backend: aiBackend) }
                } label: {
                    Label(aiAction.title, systemImage: aiAction.symbolName)
                }
                .disabled(disabledReason(for: aiAction) != nil)
            }
            if cursorBox.selection != nil {
                Divider()
                Menu(String(localized: "Rewrite Selection", bundle: .module)) {
                    selectedTextAIButtons(backend: aiBackend)
                }
            }
            Divider()
            Text(aiBackend.transparencyLabel)
        }
    }

    private var aiWriterMenuDisabled: Bool {
        AIWriterMenuPolicy.isMenuDisabled(
            isBusy: isInteractionBlocked,
            isAIWorking: isAIWorking
        )
    }

    @ViewBuilder
    private var pluginToolbarButtons: some View {
        let contributions = BrevPluginRegistry.shared.registeredContributions(for: .composeToolbar)
        if !contributions.isEmpty {
            ForEach(contributions) { contribution in
                if let view = BrevPluginRegistry.shared.view(for: contribution) {
                    view
                }
            }
        }
    }

    @ViewBuilder
    private var selectedTextAIContextMenu: some View {
        ObservationScope {
            if let aiBackend, aiAvailability.providerUnavailableReason == nil, aiWriterSettings.isAvailable {
                selectedTextAIButtons(backend: aiBackend)
                Divider()
                Text(aiBackend.transparencyLabel)
            }
        }
    }

    @ViewBuilder
    private func selectedTextAIButtons(backend: any AIBackend) -> some View {
        ForEach(ComposeAIAction.selectedTextActions) { aiAction in
            Button {
                Task { await runAIAction(aiAction, backend: backend) }
            } label: {
                Label(aiAction.title, systemImage: aiAction.symbolName)
            }
            .disabled(disabledReason(for: aiAction) != nil)
        }
    }

    private func runAIAction(_ aiAction: ComposeAIAction, backend: any AIBackend) async {
        switch aiAction {
        case .draftFromPrompt:
            showAIPromptDraft = true
            return
        case .draftReply, .replyStarter, .suggestSubject:
            await runAIGenerativeAction(aiAction, backend: backend)
            return
        case .shortcut:
            break
        }
        guard let shortcut = aiAction.shortcutAction else { return }
        guard let request = makeAIShortcutRequest(for: aiAction, shortcut: shortcut) else { return }
        guard canStartAIAction(aiAction) else { return }
        let preview = startAIPreview(
            action: aiAction,
            request: request,
            backend: backend,
            operation: .shortcut(shortcut)
        )
        await executeAIRequest(preview, backend: backend)
    }

    private func currentVoiceStyleConsentPolicy(for aiBackend: any AIBackend) -> ComposeVoiceStyleContext.ConsentPolicy {
        let allowVoiceMatching = AIWriterSettings.load(from: .standard).isComposeVoiceMatchingAvailable
        guard allowVoiceMatching else {
            return ComposeVoiceStyleContext.ConsentPolicy(
                allowVoiceMatching: false,
                allowSentSamples: false,
                allowMemoryFacts: false
            )
        }
        if aiBackend.capabilities.contains(.externalAgentSession) {
            let access = AgentAccessSettings.load(from: .standard)
            let accountConsented = access.isEnabled && access.isAccountEnabled(selectedComposeBackend.account.id)
            return ComposeVoiceStyleContext.ConsentPolicy(
                allowVoiceMatching: true,
                allowSentSamples: accountConsented,
                allowMemoryFacts: accountConsented && access.canReadAgentMemory
            )
        }
        return ComposeVoiceStyleContext.ConsentPolicy(
            allowVoiceMatching: true,
            allowSentSamples: true,
            allowMemoryFacts: true
        )
    }

    private func currentVoiceStyleRecipients() -> [String] {
        // Match strictly against actual draft recipients (To + Cc, including uncommitted text).
        // Never append `replyingTo?.from.email` so replacing a recipient or honoring Reply-To
        // never leaks prior Sent samples for the original sender.
        ComposeVoiceStyleContext.draftRecipientEmails(
            to: to,
            toInputText: toInputText,
            cc: cc,
            ccInputText: ccInputText
        )
    }

    private func loadLocalVoiceStyleContext(for aiBackend: any AIBackend) async -> ComposeVoiceStyleContext {
        let startingBackend = selectedComposeBackend
        return await ComposeVoiceStyleContext.loadLocalForPinnedBackend(
            startingBackend: startingBackend,
            currentAccountID: { selectedComposeBackend.account.id },
            recipientEmails: { currentVoiceStyleRecipients() },
            consentPolicy: { currentVoiceStyleConsentPolicy(for: aiBackend) },
            memoryStore: memoryStore
        )
    }

    private func runAIPromptDraft(_ prompt: String, backend: any AIBackend) async {
        guard AIWriterSettings.load(from: .standard).isAvailable,
              disabledReasonForPromptEntry() == nil
        else { return }
        let voiceStyle = await loadLocalVoiceStyleContext(for: backend)
        guard AIWriterSettings.load(from: .standard).isAvailable,
              disabledReasonForPromptEntry() == nil
        else { return }
        guard let context = ComposeAIGenerativeContext.promptDraft(
            prompt: prompt,
            voiceStyle: voiceStyle.isEmpty ? nil : voiceStyle
        ) else { return }
        let trimmedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let request = ComposeAIShortcutRequest(
            action: .improveWriting,
            bodyText: bodyText,
            target: .wholeDraft
        )
        let preview = startAIPreview(
            action: .draftFromPrompt,
            request: request,
            backend: backend,
            operation: .generateReply(messages: context.messages, instruction: context.instruction),
            originalText: trimmedPrompt,
            promptText: trimmedPrompt
        )
        await executeAIRequest(preview, backend: backend)
    }

    private func runAIGenerativeAction(
        _ action: ComposeAIAction,
        backend: any AIBackend
    ) async {
        let context: ComposeAIGenerativeContext?
        let applyTarget: ComposeAIPreviewApplyTarget
        let originalText: String?
        switch action {
        case .draftReply:
            let voiceStyle = await loadLocalVoiceStyleContext(for: backend)
            context = ComposeAIGenerativeContext.replyDraft(
                replyingTo: replyingTo,
                draftBody: bodyText,
                voiceStyle: voiceStyle.isEmpty ? nil : voiceStyle
            )
            applyTarget = .body
            originalText = context?.messages.map(\.content).joined(separator: "\n\n")
        case .replyStarter(let starter):
            let voiceStyle = await loadLocalVoiceStyleContext(for: backend)
            context = ComposeAIGenerativeContext.replyDraft(
                replyingTo: replyingTo,
                draftBody: bodyText,
                guidance: starter.guidance,
                voiceStyle: voiceStyle.isEmpty ? nil : voiceStyle
            )
            applyTarget = .body
            originalText = context?.messages.map(\.content).joined(separator: "\n\n")
        case .suggestSubject:
            context = ComposeAIGenerativeContext.subjectSuggestion(
                bodyText: bodyText,
                currentSubject: subject
            )
            applyTarget = .subject(subjectSnapshot: subject)
            originalText = bodyText
        case .draftFromPrompt, .shortcut:
            return
        }
        guard let context else { return }
        guard AIWriterSettings.load(from: .standard).isAvailable,
              canStartAIAction(action)
        else { return }
        let request = ComposeAIShortcutRequest(
            action: .improveWriting,
            bodyText: bodyText,
            target: .wholeDraft
        )
        let preview = startAIPreview(
            action: action,
            request: request,
            backend: backend,
            operation: .generateReply(messages: context.messages, instruction: context.instruction),
            applyTarget: applyTarget,
            originalText: originalText
        )
        await executeAIRequest(preview, backend: backend)
    }

    private func startAIPreview(
        action: ComposeAIAction,
        request: ComposeAIShortcutRequest,
        backend: any AIBackend,
        operation: ComposeAIPreviewOperation,
        applyTarget: ComposeAIPreviewApplyTarget = .body,
        originalText: String? = nil,
        promptText: String? = nil
    ) -> ComposeAIPreviewState {
        nextAIPreviewID += 1
        let preview = ComposeAIPreviewState(
            id: nextAIPreviewID,
            action: action,
            request: request,
            providerLabel: backend.transparencyLabel,
            phase: .loading,
            operation: operation,
            applyTarget: applyTarget,
            originalText: originalText,
            promptText: promptText
        )
        aiPreview = preview
        return preview
    }

    private func executeAIRequest(
        _ preview: ComposeAIPreviewState,
        backend: any AIBackend
    ) async {
        let request = preview.request
        activeAIShortcutRequest = request
        isAIWorking = true
        errorMessage = nil
        do {
            let response: AIResponse
            switch preview.operation {
            case .shortcut(let action):
                response = try await backend.shortcut(action, on: request.inputText)
            case .generateReply(let messages, let instruction):
                response = try await backend.generateReply(to: messages, instruction: instruction)
            }
            updateAIPreview(preview) { current in
                if canApplyAIShortcutResponse(request) {
                    return current.succeeded(with: response.text)
                }
                return current.failed(with: ComposePresentation.aiShortcutStaleResponseMessage)
            }
            finishAIShortcut(request)
        } catch is CancellationError {
            finishAIShortcut(request)
        } catch {
            updateAIPreview(preview) { current in
                if canApplyAIShortcutResponse(request) {
                    return current.failed(with: ComposePresentation.aiShortcutErrorMessage(for: error))
                }
                return current.failed(with: ComposePresentation.aiShortcutStaleResponseMessage)
            }
            finishAIShortcut(request)
        }
    }

    private func updateAIPreview(
        _ preview: ComposeAIPreviewState,
        transform: (ComposeAIPreviewState) -> ComposeAIPreviewState
    ) {
        guard aiPreview?.id == preview.id, let current = aiPreview else { return }
        aiPreview = transform(current)
    }

    private func makeAIShortcutRequest(
        for aiAction: ComposeAIAction,
        shortcut: AIShortcutAction
    ) -> ComposeAIShortcutRequest? {
        switch aiAction.scope {
        case .wholeDraft:
            return ComposeAIShortcutRequest(
                action: shortcut,
                bodyText: bodyText,
                target: .wholeDraft
            )
        case .selection:
            guard let bodySelection else { return nil }
            return ComposeAIShortcutRequest(
                action: shortcut,
                bodyText: bodyText,
                target: .selection(bodySelection)
            )
        case .prompt, .replyContext, .subject:
            return nil
        }
    }

    private func canStartAIAction(_ action: ComposeAIAction) -> Bool {
        disabledReason(for: action) == nil
    }

    private func canApplyAIShortcutResponse(_ request: ComposeAIShortcutRequest) -> Bool {
        ComposeAIShortcutResponsePolicy.canApplyResponse(
            request: request,
            activeRequest: activeAIShortcutRequest,
            currentBodyText: bodyText,
            currentSelection: bodySelection
        )
    }

    private func canApplyAIPreview(
        _ preview: ComposeAIPreviewState,
        action: ComposeAIPreviewApplyAction
    ) -> Bool {
        if case .subject = preview.applyTarget {
            return action == .replaceTarget && ComposeAIPreviewApplyPolicy.appliedSubject(
                preview,
                currentBodyText: bodyText,
                currentSubject: subject
            ) != nil
        }
        return ComposeAIPreviewApplyPolicy.appliedText(
            preview,
            action: action,
            currentBodyText: bodyText,
            currentSelection: bodySelection,
            insertionPoint: bodyInsertionPoint
        ) != nil
    }

    private func applyAIPreview(_ action: ComposeAIPreviewApplyAction) {
        guard let aiPreview else { return }
        if case .subject = aiPreview.applyTarget {
            guard action == .replaceTarget,
                  let updatedSubject = ComposeAIPreviewApplyPolicy.appliedSubject(
                      aiPreview,
                      currentBodyText: bodyText,
                      currentSubject: subject
                  ) else {
                self.aiPreview = aiPreview.failed(with: ComposePresentation.aiShortcutStaleResponseMessage)
                return
            }
            subject = updatedSubject
            self.aiPreview = nil
            return
        }
        guard let updatedText = ComposeAIPreviewApplyPolicy.appliedText(
            aiPreview,
            action: action,
            currentBodyText: bodyText,
            currentSelection: bodySelection,
            insertionPoint: bodyInsertionPoint
        ) else {
            self.aiPreview = aiPreview.failed(with: ComposePresentation.aiShortcutStaleResponseMessage)
            return
        }
        bodyText = updatedText
        bodySelection = nil
        bodyInsertionPoint = nil
        self.aiPreview = nil
    }

    private func retryAIPreview(_ preview: ComposeAIPreviewState) {
        guard let aiBackend else { return }
        let canStartRetry: () -> Bool = {
            guard AIWriterSettings.load(from: .standard).isAvailable else {
                return false
            }
            if preview.action == .draftFromPrompt {
                return disabledReasonForPromptEntry() == nil
            }
            return canStartAIAction(preview.action)
        }
        guard canStartRetry() else {
            aiPreview = nil
            return
        }
        guard preview.canRetry(
            currentBodyText: bodyText,
            currentSelection: bodySelection,
            currentSubject: subject
        ) else {
            aiPreview = preview.failed(with: ComposePresentation.aiShortcutStaleResponseMessage)
            return
        }
        nextAIPreviewID += 1
        let loadingPreview = ComposeAIPreviewState(
            id: nextAIPreviewID,
            action: preview.action,
            request: preview.request,
            providerLabel: aiBackend.transparencyLabel,
            phase: .loading,
            operation: preview.operation,
            applyTarget: preview.applyTarget,
            originalText: preview.originalTextOverride,
            promptText: preview.promptText
        )
        aiPreview = loadingPreview
        Task {
            guard let rebuilt = await ComposeAIPreviewRetryResolver.rebuildForRetry(
                preview: loadingPreview,
                providerLabel: aiBackend.transparencyLabel,
                currentBodyText: bodyText,
                currentSelection: bodySelection,
                currentSubject: subject,
                replyingTo: replyingTo,
                loadVoiceStyle: { await loadLocalVoiceStyleContext(for: aiBackend) }
            ) else {
                updateAIPreview(loadingPreview) { current in
                    current.failed(with: ComposePresentation.aiShortcutStaleResponseMessage)
                }
                return
            }
            guard aiPreview?.id == loadingPreview.id else { return }
            guard canStartRetry(),
                  rebuilt.canRetry(
                      currentBodyText: bodyText,
                      currentSelection: bodySelection,
                      currentSubject: subject
                  ) else {
                updateAIPreview(loadingPreview) { current in
                    current.failed(with: ComposePresentation.aiShortcutStaleResponseMessage)
                }
                return
            }
            aiPreview = rebuilt
            await executeAIRequest(rebuilt, backend: aiBackend)
        }
    }

    private func cancelAIPreview() {
        aiPreview = nil
    }

    private func copyToPasteboard(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        #elseif os(iOS)
        UIPasteboard.general.string = text
        #endif
    }

    private func disabledReasonForPromptEntry() -> ComposeAIActionDisabledReason? {
        ComposeAIActionAvailability.disabledReason(
            for: .draftFromPrompt,
            in: aiAvailability.context(
                bodyText: bodyText,
                selectedText: bodySelection?.selectedText,
                promptText: "Prompt",
                hasReplyContext: replyingTo != nil
            )
        )
    }

    private func disabledReason(for action: ComposeAIAction) -> ComposeAIActionDisabledReason? {
        ComposeAIActionAvailability.disabledReason(
            for: action,
            in: aiAvailability.context(
                bodyText: bodyText,
                selectedText: bodySelection?.selectedText,
                hasReplyContext: replyingTo != nil
            )
        )
    }

    private var aiWriterSettings: AIWriterSettings {
        AIWriterSettings(isEnabled: aiEnabled, consentGiven: aiConsentGiven)
    }

    private var aiAvailability: ComposeAIAvailabilityState {
        ComposeAIAvailabilityState(
            settings: aiWriterSettings,
            hasProviderBackend: aiBackend != nil,
            backendSupportsAIWriter: backendSupportsAIWriter,
            isBusy: isBusy || isWorkBlocked,
            hasActiveRequest: activeAIShortcutRequest != nil
        )
    }

    private func aiUnavailableHelpText(for reason: ComposeAIActionDisabledReason) -> String {
        switch reason {
        case .unsupportedAccount:
            return AIWriterDisclosure.unsupportedAccountMessage
        case .missingBackend:
            return String(
                localized: "AI Writer is enabled for this account type, but no AI provider is available in this compose window.",
                bundle: .module
            )
        default:
            return reason.title
        }
    }

    private func finishAIShortcut(_ request: ComposeAIShortcutRequest) {
        guard activeAIShortcutRequest == request else { return }
        activeAIShortcutRequest = nil
        isAIWorking = false
    }

    // MARK: - Link application (#251)

    /// Applies the confirmed URL and display text to the current selection.
    ///
    /// The actual attributed-string mutation lives in the Coordinator; we
    /// broadcast via the responder chain so the editor can do it with the
    /// correct NSTextView context.
    private func applyLink(url: URL, displayText: String) {
        #if os(macOS)
        // Directly, not through the responder chain: the sheet can leave another
        // field (Subject) as the window's first responder, which drops the action.
        macRichTextTargetBox.target?.brevApplyLink(ComposeBodyEditorLinkPayload(url: url, displayText: displayText))
        #else
        iosRichTextTargetBox.target?.applyLink(url: url, displayText: displayText)
        #endif
    }

    /// Clears the `.link` attribute from the current selection.
    private func removeLink() {
        #if os(macOS)
        macRichTextTargetBox.target?.brevRemoveLink(nil)
        #else
        iosRichTextTargetBox.target?.removeLink()
        #endif
    }

    #if os(iOS)
    private enum InlineImageSource {
        case photo(PhotosPickerItem)
        case file(URL)
    }

    private func handleSelectedInlineImage(_ source: InlineImageSource) {
        guard !isInteractionBlocked, composeBodyFormat == .richTextHTML,
              let target = iosRichTextTargetBox.target,
              let request = inlineImageRegistry.beginImport() else {
            selectedInlineImageItem = nil
            errorMessage = String(localized: "The selection changed. Insert the image again.", bundle: .module)
            return
        }
        let text = bodyText
        let selection = target.imageSelection
        Task { @MainActor in
            defer {
                inlineImageRegistry.finishImport(request)
                if case .photo(let item) = source, selectedInlineImageItem == item { selectedInlineImageItem = nil }
            }
            do {
                let image: ComposeImageImport
                switch source {
                case .file(let url):
                    image = try await ComposeImageImport.read(url)
                case .photo(let item):
                    guard let bytes = try await item.loadTransferable(type: Data.self) else {
                        throw ComposeImageImport.Failure.unreadable
                    }
                    image = try await ComposeImageImport.prepare(bytes, convertPhoto: true)
                    guard selectedInlineImageItem == item else { return }
                }
                guard !isBusy, !isWorkBlocked, inlineImageRegistry.pendingImport == request,
                      iosRichTextTargetBox.target === target else { return }
                guard text == bodyText, target.imageSelection == selection else {
                    errorMessage = String(localized: "The selection changed. Insert the image again.", bundle: .module)
                    return
                }
                if target.insertInlineImage(data: image.data, mimeType: image.mimeType, preview: image.preview) {
                    // The picker may have opened while a recipient field owned the keyboard.
                    focusedField = nil
                    bodyFocusRequest = ComposeBodyFocusRequest(
                        id: (bodyFocusRequest?.id ?? 0) + 1, selection: target.imageSelection
                    )
                }
            } catch is CancellationError {
                return
            } catch {
                guard inlineImageRegistry.pendingImport == request else { return }
                errorMessage = (error as? ComposeImageImport.Failure ?? .unreadable).localizedDescription
            }
        }
    }
    #endif

    // MARK: - Focus

    /// Moves the keyboard like iOS Mail: new mail opens in To, a reply in the
    /// body above the quoted attribution line. On iOS, runs once after UIKit
    /// finishes presenting the compose sheet (`ComposeDismissAttemptObserver`)
    /// so keyboard layout never races active sheet Liquid Glass rendering. On
    /// macOS, runs once when the docked inline reply opens.
    #if os(iOS)
    private func applyIOSInitialFocusIfReady() {
        guard ComposeFocusPolicy.canApplyInitialFocus(
            hasAppliedInitialFocus: didApplyInitialFocus,
            isPresentationSettled: isSheetPresentationSettled,
            isRestorationBlockingWork: restorationBlocksWork,
            hasExistingFocus: focusedField != nil || bodyFocusRequest != nil
        ) else { return }
        didApplyInitialFocus = true
        moveFocus(to: ComposeFocusPolicy.initialField(
            hasRecipients: !to.isEmpty,
            hasSubject: !subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        ))
    }
    #else
    private func applyInitialFocusIfNeeded() async {
        guard !didApplyInitialFocus, hostStyle == .inline else { return }
        didApplyInitialFocus = true
        let field = ComposeFocusPolicy.initialField(
            hasRecipients: !to.isEmpty,
            hasSubject: !subject.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        )
        await Task.yield()
        guard !Task.isCancelled else { return }
        moveFocus(to: field)
    }
    #endif

    private func advanceFocus(from field: ComposeFocusField) {
        // Return chains the fields on iOS only; macOS keeps its own Tab/Return behaviour.
        #if os(iOS)
        guard let next = ComposeFocusPolicy.field(
            after: field,
            isCcVisible: isCcFieldVisible,
            isBccVisible: isBccFieldVisible
        ) else { return }
        moveFocus(to: next)
        #endif
    }

    private func moveFocus(to field: ComposeFocusField) {
        lastRequestedFocusField = field
        if field == .body {
            focusedField = nil
            bodyFocusRequest = ComposeBodyFocusRequest(
                id: (bodyFocusRequest?.id ?? 0) + 1,
                selection: ComposeFocusPolicy.initialBodySelection(
                    in: bodyText as NSString,
                    quoteProtection: quoteProtection
                )
            )
        } else {
            focusedField = field
        }
    }

    // MARK: - Logic

    /// The alias the message goes out from, or `nil` for the account's own address.
    private var senderAliasID: String? { selectedAliasID ?? fallbackAliasID }

    /// The email address the composer is currently sending as.
    var currentFromEmail: String {
        // If a provider drops a previously known opaque ID, keep showing
        // the address that Send will require until a new sender is chosen.
        if let alias = prefill?.quickReplyAlias, alias.id == senderAliasID,
           !aliases.contains(where: { $0.id == alias.id }) {
            return alias.email
        }
        return ComposeSenderIdentity.address(
            selectedAliasID: senderAliasID, aliases: aliases, accountAddress: selectedSenderOption.email
        )
    }

    private var canSend: Bool {
        guard scheduledSendDate == nil || selectedComposeBackend.extensionService(ScheduledSendManaging.self) != nil
        else { return false }
        return ComposeDraftBuilder.canSend(
            to: resolvedToRecipients,
            cc: resolvedCcRecipients,
            bcc: resolvedBccRecipients
        ) && !ComposeQuotedBodyUpgradePolicy.blocksSending(
            isUpgradePending: isQuotedBodyUpgradePending
        )
    }

    private var fullInlineCIDSourceHTML: String {
        let editableHTML = composeBodyFormat == .richTextHTML ? (bodyHTML ?? bodyText) : bodyText
        if let preservedQuote = restoredBody?.preservedQuotedHTML {
            return editableHTML + preservedQuote
        }
        return editableHTML
    }

    private var activeInlineContentIDs: Set<String> {
        let editableHTML = composeBodyFormat == .richTextHTML ? (bodyHTML ?? bodyText) : bodyText
        return ComposeInlineImageRegistry.contentIDs(inHTML: editableHTML).union(inlineImageRegistry.protectedContentIDs)
    }

    private var activeInlineImages: [ComposeInlineImage] {
        guard !inlineImageRegistry.staged.isEmpty else { return [] }
        return inlineImageRegistry.referencedImages(keepingContentIDs: activeInlineContentIDs)
    }

    private var hasPersistedDraft: Bool {
        inlineAttachmentSession.hasWrittenDraft
            || savedDraftRemoteID != nil
            || inlineAttachmentSession.latestSavedRemoteID != nil
            || restoredDraft != nil
    }

    /// The editor is gone and no save of it is running.
    private func endComposeSession() {
        forwardedFiles.cancel()
        inlineAttachmentSession.quotedOriginalTask?.cancel()
        invalidateComposeOperation()
        cleanupInlineImageSession()
        releaseDraft()
    }

    /// Throws while another composer has this draft.
    private func claimDraft() throws {
        try openDrafts.claim(draftID, serverID: openServerID(savedDraftRemoteID), for: inlineAttachmentSession)
    }

    private func openServerID(_ remoteID: String?) -> ComposeOpenDrafts.ServerID? {
        remoteID.map { ComposeOpenDrafts.ServerID(sourceID: activeComposeSourceID, remoteID: $0) }
    }

    /// Lets the draft be opened again, unless the account still works on it.
    private func releaseDraft() {
        guard inlineAttachmentSession.runningWrites == 0 else { return }
        openDrafts.close(inlineAttachmentSession)
    }

    /// Runs a save, send or delete. When the window goes away meanwhile, the
    /// draft stays taken until it is done: nobody opens what is about to
    /// change, be sent or be deleted.
    private func holdingDraft<Value>(_ write: @MainActor () async throws -> Value) async rethrows -> Value {
        let session = inlineAttachmentSession
        session.runningWrites += 1
        defer {
            session.runningWrites -= 1
            if session.isEditorGone, !session.isDismissalSaveInFlight { releaseDraft() }
        }
        return try await write()
    }

    private func cleanupInlineImageSession() {
        inlineImageRegistry.clear()
        inlineAttachmentSession.staged = [:]
    }

    private var hasContentToSave: Bool {
        ComposeDraftBuilder.canSave(
            to: to + [toInputText], cc: cc + [ccInputText], bcc: bcc + [bccInputText],
            subject: subject,
            bodyText: bodyTextExcludingManagedSignature,
            hasAttachments: !pendingAttachments.isEmpty,
            hasPreservedQuotedHTML: restoredBody?.preservedQuotedHTML != nil,
            hasInlineImages: !activeInlineImages.isEmpty
        )
    }

    private var canSave: Bool {
        hasContentToSave && !ComposeQuotedBodyUpgradePolicy.blocksSending(
            isUpgradePending: isQuotedBodyUpgradePending
        )
    }

    /// Discard is meaningful whenever there is content to throw away or a
    /// previously saved/restored draft to delete.
    private var isDiscardDisabled: Bool {
        isInteractionBlocked
            || (!canSave && !hasPersistedDraft)
    }

    private var isBusy: Bool {
        ComposePresentation.isInteractionBusy(
            isSending: isSending,
            isSavingDraft: isSavingDraft,
            isAIWorking: isAIWorking
        )
    }

    private var isInteractionBlocked: Bool {
        isBusy || isWorkBlocked || restorationBlocksWork || inlineImageRegistry.pendingImport != nil
    }

    private var isSaveDraftBlocked: Bool {
        isInteractionBlocked || isDismissalSaveInFlight || pendingUndoSendTask != nil || isStartingImmediateSend
    }

    private var canPresentScheduleSend: Bool {
        ComposePresentation.canPresentScheduleSend(
            hasCapability: selectedComposeBackend.extensionService(ScheduledSendManaging.self) != nil,
            isInteractionBlocked: isInteractionBlocked
        )
    }

    private var restorationBlocksWork: Bool {
        isDraftRestorationPending || isDraftRestorationCancelled || draftRestorationError != nil
    }

    private var bodyTextExcludingManagedSignature: String {
        ComposeSignatureBodyPolicy.body(
            removing: insertedSignatureBody,
            from: bodyText
        )
    }

    /// The S/MIME problem that blocks sending, if any: an account that cannot
    /// sign or encrypt, or a missing trusted identity.
    private func sendSecurityWarning() -> String? {
        if let unsupportedWarning = ComposeSecurityPresentation.unsupportedBackendWarning(
            isSigningEnabled: signMessage,
            isEncryptionEnabled: encryptMessage,
            supportsOutboundSMIME: selectedComposeBackend.extendedCapabilities.contains(.outboundSMIME)
        ) {
            return unsupportedWarning
        }
        return ComposeSecurityPresentation.missingKeyWarning(
            isSigningEnabled: signMessage,
            hasTrustedSigningIdentity: hasTrustedSigningIdentity,
            isEncryptionEnabled: encryptMessage,
            hasTrustedEncryptionIdentity: hasTrustedEncryptionIdentity
        )
    }

    func send(bypassingSendGuard: Bool = false) async {
        guard canSend else { return }
        guard !ComposeQuotedBodyUpgradePolicy.blocksSending(
            isUpgradePending: isQuotedBodyUpgradePending
        ) else { return }
        guard canStartComposeOperation(kind: .send) else { return }
        guard !refusesWithoutForwardedFiles() else { return }
        if let securityWarning = sendSecurityWarning() {
            errorMessage = securityWarning
            return
        }
        if !bypassingSendGuard,
           let warning = ComposeSendGuardPolicy.warning(
               for: currentSendGuardSnapshot(),
               preferences: ComposeSendGuardPreferences.load()
           ) {
            pendingSendGuardWarning = warning
            return
        }
        cancelAutoSaveDraftTask()
        isSending = true
        if let autosave = inlineAttachmentSession.activeAutoSaveTask {
            // A draft write already running assigns the remote ID. Sending past
            // it would leave that draft behind in Drafts.
            await autosave.value
            guard isSending else { return }
        }
        let request = startComposeOperation(kind: .send)
        errorMessage = nil
        defer { finishComposeOperation(request) }

        do {
            let (sentDraft, result, sourceID, backend) = try await holdingDraft {
                let draft = try await draftForSend(request: request)
                let (backend, sourceID) = (selectedComposeBackend, selectedComposeSourceID)
                let (sentDraft, result) = try await send(draft, using: backend, sourceID: sourceID)
                return (sentDraft, result, sourceID, backend)
            }
            await onAcceptedSend?(sentDraft, result, sourceID, backend)
            guard canApplyComposeOperationResponse(request) else { return }
            RecentRecipientStore().recordDelivery(of: sentDraft, result: result, accountID: selectedComposeBackend.account.id)
            await onCompletion(.sentMessage(
                draft: sentDraft,
                result: result,
                relatedHeader: replyingTo ?? forwardingFrom
            ))
            hasCompletedExplicitOperation = true
            close()
        } catch is CancellationError {
            // The composer may be dismissed while work is in flight.
        } catch {
            guard canApplyComposeOperationResponse(request) else { return }
            errorMessage = ComposePresentation.sendErrorMessage(for: error)
            // A composer opened before the account connected doesn't know which addresses work. From shows one now.
            if selectedAliasID == nil, error as? DraftValidationError == .senderUnavailable { await loadAliases() }
        }
    }

    /// Saves the compose as a draft and closes it once the save succeeded, or
    /// once a failed upload left this exact draft on this device. Any other
    /// failed save leaves it open with the error.
    /// - Parameter isClosing: The Mac window is asked to close. The save then
    ///   also runs while the mailbox refreshes or a quoted original still loads:
    ///   refusing it would leave a window that does not close and says nothing.
    func saveDraft(isClosing: Bool = false) async {
        // Tracked so quitting or leaving Brev waits for the write (bounded).
        await ComposeDismissalSaveTracker.shared.perform {
            guard isClosing else { return await saveDraftAndClose(isClosing: false) }
            guard !isBusy, !restorationBlocksWork, !isDismissalSaveInFlight, !hasCompletedExplicitOperation else { return }
            // The main window can take this compose down while the save runs.
            // The save then still owns its result: a failed one keeps the
            // crash-recovery record.
            let session = inlineAttachmentSession
            session.dismissalOwnsRecovery = true
            session.isDismissalSaveInFlight = true
            await saveDraftAndClose(isClosing: true)
            session.isDismissalSaveInFlight = false
            if session.isEditorGone { endComposeSession() }
        }
    }

    private func saveDraftAndClose(isClosing: Bool) async {
        guard isClosing || !isSaveDraftBlocked else { return }
        if let autosave = inlineAttachmentSession.activeAutoSaveTask {
            // Reserve the command without superseding the write that assigns the
            // remote draft ID. Teardown invalidates the reservation.
            cancelAutoSaveDraftTask()
            isSavingDraft = true
            defer { isSavingDraft = false }
            await autosave.value
            guard isSavingDraft, !Task.isCancelled, isClosing || !isDismissalSaveInFlight,
                  !hasCompletedExplicitOperation else { return }
        }
        guard isClosing || !ComposeQuotedBodyUpgradePolicy.blocksSending(
            isUpgradePending: isQuotedBodyUpgradePending
        ) else { return }
        guard canStartComposeOperation(kind: .saveDraft, isLastChance: isClosing) else { return }
        let request = startComposeOperation(kind: .saveDraft)
        isSavingDraft = true
        errorMessage = nil
        defer { finishComposeOperation(request) }

        do {
            let saved = try await holdingDraft { try await persistDraft(for: request) }
            guard canApplyComposeOperationResponse(request) else { return }
            await onCompletion(.savedDraft(saved))
            hasCompletedExplicitOperation = true
            close()
        } catch is CancellationError {
            // The composer may be dismissed while work is in flight.
        } catch {
            guard canApplyComposeOperationResponse(request) else { return }
            let keptDraft = await draftKeptOnDevice()
            guard canApplyComposeOperationResponse(request) else { return }
            guard let keptDraft else {
                errorMessage = ComposePresentation.saveDraftErrorMessage(for: error)
                return
            }
            await onCompletion(.keptDraftOnDevice(keptDraft))
            hasCompletedExplicitOperation = true
            close()
        }
    }

    /// What is on screen, when its upload failed but the account keeps exactly
    /// this draft on this device and lists it in Drafts. A file that was never
    /// uploaded exists only in this editor, so the editor must stay open.
    private func draftKeptOnDevice() async -> Draft? {
        guard pendingAttachments.allSatisfy({ $0.uploadedAttachmentID != nil }), forwardedFiles.missing.isEmpty
        else { return nil }
        htmlPublicationFlushBox.performFlush()
        let draft = currentDraft()
        return await selectedComposeBackend.keepsLocalCopy(of: draft) ? draft : nil
    }

    /// Deletes the current draft (locally staged or remotely saved) and
    /// closes without auto-saving. Drafts lists refresh from the backend's
    /// own removal event, so no completion payload is emitted here.
    func discardDraft() async {
        guard !isInteractionBlocked else { return }
        cancelAutoSaveDraftTask()
        isSavingDraft = true
        defer { isSavingDraft = false }
        // Cancel the debounce, but let a write already handed to the provider
        // finish and publish its identity before deciding what to delete.
        await inlineAttachmentSession.activeAutoSaveTask?.value
        let backend = selectedComposeBackend
        let sourceID = selectedComposeSourceID
        let draft = currentDraft()
        do {
            // A failed save or send can stage local data too. An untouched new
            // message has nothing to delete.
            if hasPersistedDraft {
                let isDeleted = try await holdingDraft {
                    // A sync can bring in another mail app's version under the same ID, so
                    // the account cannot tell the two apart. Only the content can.
                    if let stored = try await storedDraft(draft.id, in: backend, sourceID: sourceID),
                       !inlineAttachmentSession.knownVersions.contains(where: { $0.hasSameContent(as: stored) }) {
                        return false
                    }
                    // Always this editor's own ID, also before its first save. The account
                    // refuses when another draft on this device holds the server draft.
                    try await backend.discard(draftID: draft.id, confirmedRemoteID: draft.remoteID, sourceID: sourceID)
                    return true
                }
                guard isDeleted else {
                    letGoOfSavedDraft()
                    errorMessage = ComposePresentation.discardKeptOtherVersionMessage
                    return
                }
            }
        } catch {
            errorMessage = ComposePresentation.discardErrorMessage(for: error)
            return
        }
        ComposeDraftRecoveryStore.clear(
            matching: draft,
            accountID: backend.account.id,
            sourceID: sourceID,
            defaults: recoveryDefaults
        )
        savedDraftRemoteID = nil
        inlineAttachmentSession.latestSavedRemoteID = nil
        hasCompletedExplicitOperation = true
        onDiscard?()
        close()
    }

    private func storedDraft(_ id: Draft.ID, in backend: any MailBackend, sourceID: MailSourceID?) async throws -> Draft? {
        guard let sourceID else { return try await backend.draft(for: id) }
        return try await backend.draft(for: id, sourceID: sourceID)
    }

    /// Leaves the saved draft as it was changed elsewhere. What this window
    /// saves or sends from now on is a draft of its own.
    private func letGoOfSavedDraft() {
        forgetNewMessageRecovery(draftID: draftID, remoteID: savedDraftRemoteID)
        startNewDraftIdentity()
        savedDraftRemoteID = nil
        inlineAttachmentSession.attemptedPersistence = false
        inlineAttachmentSession.latestSavedRemoteID = nil
        inlineAttachmentSession.accountCopy = .asOpened
        inlineAttachmentSession.knownVersions = []
        // The uploads belong to the other draft. The next save uploads the files again.
        inlineAttachmentSession.staged = [:]
        pendingAttachments = pendingAttachments.map(ComposeAttachmentUploadState.markNotUploaded)
    }

    /// From here on this window has a draft of its own, and the earlier one can be opened elsewhere.
    private func startNewDraftIdentity() {
        let id = UUID().uuidString
        draftID = id
        openDrafts.open(id, in: inlineAttachmentSession)
    }

    /// - Parameter isLastChance: The text could be lost if the save waited, so
    ///   a mailbox refresh or AI Writer does not hold it back.
    private func canStartComposeOperation(kind: ComposeOperationKind, isLastChance: Bool = false) -> Bool {
        ComposeOperationStartPolicy.canStartOperation(
            requestedKind: kind,
            isInteractionBusy: isLastChance ? isSending || isSavingDraft : isBusy,
            isBlocked: (isWorkBlocked && !isLastChance) || restorationBlocksWork
                || (kind != .autoSaveDraft && inlineImageRegistry.pendingImport != nil),
            activeRequest: activeComposeOperationRequest
        )
    }

    func restoreDraftIfNeeded() async {
        guard isDraftRestorationPending, !isDraftRestorationCancelled else { return }
        if let draftRestorationTask {
            await withTaskCancellationHandler {
                await draftRestorationTask.value
            } onCancel: {
                draftRestorationTask.cancel()
            }
            return
        }
        let snapshot = currentComposeOperationSnapshot()
        let source = selectedComposeSourceID
        let task = Task { @MainActor in
            do {
                if let draftRestorationError {
                    throw MailBackendError.backendSpecific(message: draftRestorationError)
                }
                // Before anything is read, so two windows never both show the draft.
                try claimDraft()
                let resolved: ComposeRestoredDraft
                if let recoveredDraft {
                    resolved = try await ComposeDraftRestoration.resolveRecovery(
                        snapshot: recoveredDraft,
                        backend: selectedComposeBackend,
                        sourceID: selectedComposeSourceID
                    )
                } else if let restoredDraft {
                    resolved = try await ComposeDraftRestoration.resolveExisting(
                        draft: restoredDraft,
                        isServerSourced: existingDraftIsServerSourced,
                        backend: selectedComposeBackend,
                        sourceID: selectedComposeSourceID
                    )
                } else {
                    return
                }
                let body = try await ComposeDraftBodyRestoration.prepare(
                    draft: resolved.draft,
                    attachments: resolved.attachments,
                    format: composeBodyFormat
                )
                try Task.checkCancellation()
                guard !isDraftRestorationCancelled else { return }
                guard currentComposeOperationSnapshot() == snapshot, selectedComposeSourceID == source else {
                    throw MailBackendError.backendSpecific(message: ComposeDraftRestoration.recoveryUnavailableMessage)
                }
                let draft = resolved.draft
                restoredDraft = draft
                remindIfNoReply = draft.followUpRequest != nil
                draftID = draft.id
                savedDraftRemoteID = draft.remoteID
                inlineAttachmentSession.latestSavedRemoteID = draft.remoteID
                inlineAttachmentSession.knownVersions = [draft]
                to = draft.to.map(\.email)
                cc = draft.cc.map(\.email)
                bcc = draft.bcc.map(\.email)
                subject = draft.subject
                selectedAliasID = draft.identityID
                scheduledSendDate = draft.scheduledFor
                signMessage = draft.securityMode.requiresSigning
                encryptMessage = draft.securityMode.requiresEncryption
                if draft.securityMode != .none {
                    hasExplicitSecuritySelection = true
                }
                requestReadReceipt = draft.readReceiptRequest != nil
                pendingAttachments = ComposeDraftRestoration.pendingAttachments(from: resolved.attachments)
                let restoredInline = ComposeDraftRestoration.inlineAttachments(from: resolved.attachments)
                let restoredComposeImages = restoredInline.compactMap { attachment -> ComposeInlineImage? in
                    guard let contentID = attachment.contentID else { return nil }
                    return ComposeInlineImage(
                        contentID: contentID,
                        filename: attachment.filename,
                        mimeType: attachment.mimeType,
                        data: attachment.data
                    )
                }
                inlineImageRegistry.restore(restoredComposeImages)
                var seededInline: [String: ComposeStagedInlineAttachment] = [:]
                for attachment in restoredInline {
                    guard let contentID = attachment.contentID else { continue }
                    seededInline[contentID] = ComposeStagedInlineAttachment(
                        attachmentID: attachment.id,
                        sourceID: activeComposeSourceID
                    )
                }
                inlineAttachmentSession.staged = seededInline
                quoteProtection = body.preservedQuotedHTML == nil
                    ? draft.quoteBoundary.map(ComposeQuoteProtection.init(boundary:))
                    : nil
                quotedOriginal = nil
                bodyText = body.attributedText.string
                bodyHTML = body.initialEditorHTML
                restoredBody = body
                let preservedQuoteCIDs = body.preservedQuotedHTML.map(ComposeInlineImageRegistry.contentIDs(inHTML:)) ?? []
                inlineImageRegistry.setProtectedContentIDs(preservedQuoteCIDs)
                dismissalBaseline = currentDismissalContent
                closeBaseline = ComposeCloseBaseline(autoSaveFingerprint, comparesBodyText: true)
                draftRecoveryNotice = recoveredDraft != nil ? .recovered : nil
                isDraftRestorationPending = false
            } catch {
                // Without its content this composer never writes to the draft.
                releaseDraft()
                // A lookup can report missing data after the window has already closed.
                if error is CancellationError || Task.isCancelled || isDraftRestorationCancelled {
                    isDraftRestorationCancelled = true
                    isDraftRestorationPending = false
                    draftRestorationError = ComposeDraftRestoration.recoveryUnavailableMessage
                    return
                }
                if recoveredDraft != nil, restoredDraft == nil {
                    // Give the blank message its own identity. An unproven recovery
                    // cannot authorize removing the original mailbox's hint.
                    startBlankNewMessage()
                    // A draft open in another window is not missing, so there is nothing to tell.
                    draftRecoveryNotice = error is ComposeDraftInUseError ? nil : .notReopened
                    isDraftRestorationPending = false
                    return
                }
                let message = (error as? LocalizedError)?.errorDescription
                    ?? ComposeDraftRestoration.recoveryUnavailableMessage
                draftRestorationError = message
                errorMessage = message
                isDraftRestorationPending = false
            }
        }
        draftRestorationTask = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    /// Forgets the new-message recovery record when it points at this Draft.
    /// Reply and forward windows never write one.
    private func forgetNewMessageRecovery(draftID: String, remoteID: String?) {
        guard !restorationBlocksWork, replyingTo == nil, forwardingFrom == nil else { return }
        ComposeDraftRecoveryStore.clear(
            draftID: draftID,
            remoteID: remoteID,
            accountID: selectedComposeBackend.account.id,
            sourceID: selectedComposeSourceID,
            defaults: recoveryDefaults
        )
    }

    /// Replaces a refused recovery with the state of a fresh New Message.
    private func startBlankNewMessage() {
        isRecoverySession = false
        startNewDraftIdentity()
        savedDraftRemoteID = nil
        inlineAttachmentSession.latestSavedRemoteID = nil
        inlineAttachmentSession.knownVersions = []
        to = []
        cc = []
        bcc = []
        subject = ""
        pendingAttachments = []
        cleanupInlineImageSession()
        quoteProtection = nil
        quotedOriginal = nil
        restoredBody = nil
        bodyHTML = nil
        let signature = activeSignatureContext?.selectedSignature
        bodyText = ComposeSignatureBodyPolicy.body(afterSelecting: signature?.body, in: "", replacing: nil)
        selectedSignatureID = signature?.id
        insertedSignatureBody = ComposeSignatureBodyPolicy.managedSignatureBody(from: signature?.body)
        errorMessage = nil
        draftRestorationError = nil
        dismissalBaseline = currentDismissalContent
        closeBaseline = ComposeCloseBaseline(autoSaveFingerprint)
    }

    private func cancelDraftRestoration() {
        guard isDraftRestorationPending else { return }
        isDraftRestorationCancelled = true
        draftRestorationTask?.cancel()
    }

    /// The window is closed; tests read it.
    var isEditorGone: Bool {
        inlineAttachmentSession.isEditorGone
    }

    /// The error for the banner under the message.
    var currentErrorMessage: String? {
        errorMessage ?? forwardedFiles.refusal
    }

    /// Tests address a reply or forward with it, because they have no window to type in.
    func addRecipient(_ email: String) {
        to.append(email)
    }

    /// The files this message has; tests read it.
    var currentAttachments: [PendingAttachment] {
        pendingAttachments
    }

    func removeAttachment(_ attachment: PendingAttachment) {
        pendingAttachments.removeAll { $0.id == attachment.id }
    }

    /// The files of a forward that are not in the message yet; tests read it.
    var currentForwardedFiles: ComposeForwardedFiles {
        forwardedFiles
    }

    func retryForwardedFile(_ file: ComposeForwardedFiles.File) {
        guard let transfer = forwardedFilesTransfer else { return }
        errorMessage = nil
        forwardedFiles.retry(file.id, transfer)
        // The quote needs the original message too.
        if file.attachment == nil { Task { await upgradeQuotedOriginalBodyIfNeeded() } }
    }

    func removeForwardedFile(_ file: ComposeForwardedFiles.File) {
        guard let transfer = forwardedFilesTransfer else { return }
        errorMessage = nil
        forwardedFiles.remove(file.id, transfer)
    }

    /// The note above the message; tests read it.
    var currentRecoveryNotice: ComposeDraftRecoveryNotice? {
        draftRecoveryNotice
    }

    /// An autosave waits for a pause in typing; tests read it.
    var isAutoSaveScheduled: Bool {
        autoSaveDraftTask != nil || autoSaveCoalesceTask != nil
    }

    var hasFailedAttachment: Bool {
        pendingAttachments.contains { $0.uploadErrorMessage != nil }
    }

    /// True from the moment this composer queues a dismissal save until it finishes.
    var isDismissalSaveInFlight: Bool {
        inlineAttachmentSession.isDismissalSaveInFlight
    }

    /// Closes the compose, saving unsaved work as a draft.
    /// - Parameter savingWhileBusy: Save even while AI Writer runs; quitting
    ///   cannot wait for it.
    func close(savingWhileBusy: Bool = false) {
        cancelDraftRestoration()
        cancelAutoSaveDraftTask()
        // Flush any debounced rich HTML edits synchronously while the editor is
        // still mounted so dismissal saves see the latest body and CID tags.
        htmlPublicationFlushBox.performFlush()
        // A normal close ends this Draft's crash recovery (ADR-0093). A dismissal
        // save records it again, so forget it only after that save completes.
        let closingDraftID = draftID
        if !restorationBlocksWork, ComposeAutoSavePolicy.shouldAutoSaveOnDismiss(
            canSave: hasContentToSave,
            hasPersistedDraft: hasPersistedDraft,
            isBusy: isBusy && !savingWhileBusy,
            hasCompletedExplicitOperation: hasCompletedExplicitOperation
        ) {
            let dismissalSnapshot = DismissalSaveSnapshot(
                draft: currentDraft(),
                cidSourceHTML: fullInlineCIDSourceHTML,
                activeCIDs: activeInlineContentIDs
            )
            let inFlightAutoSave = inlineAttachmentSession.activeAutoSaveTask
            inlineAttachmentSession.closingFiles = pendingAttachments
            inlineAttachmentSession.dismissalOwnsRecovery = true
            inlineAttachmentSession.isDismissalSaveInFlight = true
            // Tracked so quitting Brev waits for this save (bounded).
            ComposeDismissalSaveTracker.shared.track { @MainActor in
                defer {
                    inlineAttachmentSession.isDismissalSaveInFlight = false
                    endComposeSession()
                }
                if let inFlightAutoSave {
                    await inFlightAutoSave.value
                }
                let savedCount = inlineAttachmentSession.closingFiles.count
                await autoSaveDraftOnDismiss(snapshot: dismissalSnapshot)
                // Quitting may not wait for the files of a forward, so the rest is safe before they arrive.
                await forwardedFiles.finishLoading()
                let arrived = inlineAttachmentSession.closingFiles.dropFirst(savedCount)
                if arrived.contains(where: { $0.uploadedAttachmentID == nil }) {
                    await autoSaveDraftOnDismiss(snapshot: dismissalSnapshot)
                }
            }
        } else {
            forgetNewMessageRecovery(draftID: closingDraftID, remoteID: savedDraftRemoteID)
            // The view can stay on screen a while longer, for example while an iPhone sheet slides away.
            releaseDraft()
        }
        if let onClose {
            onClose()
        } else {
            dismiss()
        }
    }

    func autoSaveDraftOnDismiss() async {
        await autoSaveDraft(requireApplicableResponse: false, dismissalSnapshot: nil, isDismissal: true)
    }

    private func autoSaveDraftOnDismiss(snapshot: DismissalSaveSnapshot) async {
        await autoSaveDraft(requireApplicableResponse: false, dismissalSnapshot: snapshot, isDismissal: true)
    }

    func autoSaveDraftAfterInactivity() async {
        // A second debounce can expire while the provider is still assigning
        // the first draft ID. A later edit or explicit command cancels this waiter's save.
        await inlineAttachmentSession.activeAutoSaveTask?.value
        guard !Task.isCancelled, !isDismissalSaveInFlight, !hasCompletedExplicitOperation else { return }
        await autoSaveDraft(requireApplicableResponse: true, dismissalSnapshot: nil, isDismissal: false)
    }

    /// - Parameter isLastChance: iOS may end Brev after this, so files are
    ///   uploaded too, and a mailbox refresh or AI Writer does not hold it back.
    private func autoSaveDraft(
        requireApplicableResponse: Bool,
        dismissalSnapshot: DismissalSaveSnapshot?,
        isDismissal: Bool = false,
        isLastChance: Bool = false
    ) async {
        if dismissalSnapshot != nil {
            // The compose is gone after this, so a mailbox refresh must not stop it.
            guard !restorationBlocksWork else { return }
        } else {
            guard canStartComposeOperation(kind: .autoSaveDraft, isLastChance: isLastChance) else { return }
            htmlPublicationFlushBox.performFlush()
        }
        guard dismissalSnapshot != nil || hasContentToSave || hasPersistedDraft else { return }
        let request = startComposeOperation(kind: .autoSaveDraft)
        let task = Task { @MainActor in
            defer {
                finishComposeOperation(request)
                if activeComposeOperationRequest == nil {
                    inlineAttachmentSession.activeAutoSaveTask = nil
                }
            }
            do {
                let saved = try await holdingDraft {
                    try await persistDraft(
                        for: request,
                        dismissalSnapshot: dismissalSnapshot,
                        isDismissal: isDismissal,
                        uploadsAttachments: isLastChance
                    )
                }
                if requireApplicableResponse {
                    guard canApplyComposeOperationResponse(request) else { return }
                }
                savedDraftRemoteID = saved.remoteID
                inlineAttachmentSession.latestSavedRemoteID = saved.remoteID
                await onCompletion(.savedDraft(saved))
                if let dismissalSnapshot {
                    forgetNewMessageRecovery(draftID: dismissalSnapshot.draft.id, remoteID: nil)
                }
            } catch is CancellationError {
                // Composer dismissed during auto-save — acceptable.
            } catch {
                errorMessage = ComposePresentation.saveDraftErrorMessage(for: error)
            }
        }
        if dismissalSnapshot == nil {
            inlineAttachmentSession.activeAutoSaveTask = task
        }
        await task.value
    }

    private func draftForSend(request: ComposeOperationRequest) async throws -> Draft {
        htmlPublicationFlushBox.performFlush()
        // Reconcile the inline-image registry against the current HTML body and
        // stage any images that aren't yet known to the backend. This must happen
        // before building or persisting the draft so the attachment IDs are
        // available in `currentDraft()`.
        try await stageInlineImages()
        let requestedDraft = currentDraft()
        guard ComposeSendDraftPersistencePolicy.shouldPersistDraftBeforeSend(
            hasPendingAttachments: pendingAttachments.contains { restoredDraft == nil || $0.uploadedAttachmentID == nil },
            hasNoReplyFollowUp: requestedDraft.followUpRequest != nil,
            hasExistingRemoteDraft: requestedDraft.remoteID != nil
        ) else {
            return requestedDraft
        }
        var saved = try await persistDraft(for: request)
        saved.scheduledFor = requestedDraft.scheduledFor
        saved.followUpRequest = requestedDraft.followUpRequest
        return saved
    }

    /// Stages any currently referenced inline images whose Content-IDs are absent
    /// from `inlineAttachmentSession.staged` with the backend.
    ///
    /// Keeps unreferenced entries in `inlineImageRegistry` and
    /// `inlineAttachmentSession.staged` for the lifetime of the compose session so
    /// Undo after an autosave still has the image bytes and attachment ID
    /// available; outgoing drafts only include `activeInlineContentIDs`.
    private func stageInlineImages(
        cidSourceHTML: String? = nil,
        regularAttachments: [PendingAttachment]? = nil
    ) async throws {
        if restorationBlocksWork {
            throw MailBackendError
                .backendSpecific(message: draftRestorationError ?? ComposeDraftRestoration.recoveryUnavailableMessage)
        }
        let images = ComposeDraftBuilder.inlineAttachments(
            fromRegistry: inlineImageRegistry,
            draftID: draftID,
            bodyHTML: cidSourceHTML ?? fullInlineCIDSourceHTML,
            reconcileRegistry: false
        )
        var remaining = ComposeAttachmentImport.maxAttachmentByteCount
        let effectiveRegularAttachments = regularAttachments ?? pendingAttachments
        let sizes = effectiveRegularAttachments.map { ($0.filename, $0.data.count) }
            + images.map { ($0.filename, $0.data.count) }
        for (filename, count) in sizes {
            guard count <= remaining else {
                throw MailBackendError
                    .backendSpecific(message: ComposeAttachmentImport.attachmentBudgetExceededMessage(filename: filename))
            }
            remaining -= count
        }
        let stagingSourceID = activeComposeSourceID
        let backend = selectedComposeBackend
        let sourceID = selectedComposeSourceID
        for image in images {
            // Backend attachment IDs are source-local. A sender/source switch
            // must restage the same Content-ID instead of reusing another
            // account's opaque ID.
            guard ComposeAttachmentUploadState.shouldStageInlineAttachment(
                inlineAttachmentSession.staged[image.contentID],
                for: stagingSourceID
            ) else { continue }
            inlineAttachmentSession.attemptedPersistence = true
            let attID = try await stageInlineImage(image, on: backend, sourceID: sourceID)
            inlineAttachmentSession.staged[image.contentID] = ComposeStagedInlineAttachment(
                attachmentID: attID,
                sourceID: stagingSourceID
            )
        }
    }

    private func stageInlineImage(
        _ image: ComposeInlineImage,
        on backend: any MailBackend,
        sourceID: MailSourceID?
    ) async throws -> String {
        if let sourceID {
            return try await backend.stageInlineAttachment(
                draftID: draftID,
                contentID: image.contentID,
                filename: image.filename,
                mimeType: image.mimeType,
                data: image.data,
                sourceID: sourceID
            )
        }
        return try await backend.stageInlineAttachment(
            draftID: draftID,
            contentID: image.contentID,
            filename: image.filename,
            mimeType: image.mimeType,
            data: image.data
        )
    }

    /// Runs a save or send, and stages again every file the account says it no longer has.
    ///
    /// Signing in again replaces the account object, and some accounts keep staged files in memory only.
    /// An account names a missing file before it saves or sends anything, so the attempt can be repeated.
    /// - Returns: The draft with the IDs the account accepted, and the result.
    private func withStagedFiles<Output>(
        of draft: Draft,
        in files: [PendingAttachment],
        on backend: any MailBackend,
        sourceID: MailSourceID?,
        perform: @MainActor (Draft) async throws -> Output
    ) async throws -> (Draft, Output) {
        let session = inlineAttachmentSession
        var draft = draft
        var stagedNow: Set<String> = []
        while true {
            do {
                return try await (draft, perform(draft))
            } catch MailBackendError.notFound(let missingID) where draft.attachmentIDs.contains(missingID) {
                guard !stagedNow.contains(missingID),
                      let newID = try await stageAgain(missingID, in: files, on: backend, sourceID: sourceID)
                else { throw ComposeMissingFileError() }
                stagedNow.insert(newID)
                if newID != missingID { session.restagedIDs[missingID] = newID }
                draft.attachmentIDs = draft.attachmentIDs.map(session.currentAttachmentID)
            }
        }
    }

    /// Returns `nil` when this composer does not hold the file either.
    private func stageAgain(
        _ missingID: String,
        in files: [PendingAttachment],
        on backend: any MailBackend,
        sourceID: MailSourceID?
    ) async throws -> String? {
        let session = inlineAttachmentSession
        if let file = files.first(where: { $0.uploadedAttachmentID.map(session.currentAttachmentID) == missingID }) {
            return try await uploadAttachment(
                draftID: draftID, data: file.data, filename: file.filename, mimeType: file.mimeType,
                on: backend, sourceID: sourceID
            )
        }
        let contentID = session.staged.first { session.currentAttachmentID($0.value.attachmentID) == missingID }?.key
        guard let image = inlineImageRegistry.staged.first(where: { $0.contentID == contentID }) else { return nil }
        return try await stageInlineImage(image, on: backend, sourceID: sourceID)
    }

    private func persistDraft(
        for request: ComposeOperationRequest,
        dismissalSnapshot: DismissalSaveSnapshot? = nil,
        isDismissal: Bool = false,
        uploadsAttachments: Bool = false
    ) async throws -> Draft {
        let effectiveDismissal = isDismissal || dismissalSnapshot != nil
        if dismissalSnapshot == nil {
            htmlPublicationFlushBox.performFlush()
        }
        var attachmentsToPersist = dismissalSnapshot == nil ? pendingAttachments : inlineAttachmentSession.closingFiles
        let shouldUploadAttachments = uploadsAttachments || ComposeAttachmentUploadState.shouldUploadAttachments(
            for: request.kind,
            isDismissal: effectiveDismissal
        )
        let hasUnresolvedAttachment = shouldUploadAttachments
            && ComposeAttachmentUploadState.unresolvedFailureMessage(for: attachmentsToPersist) != nil
        if hasUnresolvedAttachment, request.kind == .send {
            throw ComposeAttachmentRetryRequiredError()
        }

        // Save and autosave must persist CID parts too, not only the send path.
        // The staging method is idempotent for already-known Content-IDs.
        try await stageInlineImages(
            cidSourceHTML: dismissalSnapshot?.cidSourceHTML,
            regularAttachments: attachmentsToPersist
        )
        let draft: Draft
        if var snapshotDraft = dismissalSnapshot?.draft, let activeCIDs = dismissalSnapshot?.activeCIDs {
            snapshotDraft.remoteID = inlineAttachmentSession.latestSavedRemoteID
                ?? savedDraftRemoteID
                ?? snapshotDraft.remoteID
            snapshotDraft.attachmentIDs = mergedAttachmentIDs(
                inline: ComposeAttachmentUploadState.inlineAttachmentIDs(
                    from: inlineAttachmentSession.staged,
                    for: activeComposeSourceID,
                    activeContentIDs: activeCIDs
                ),
                regular: ComposeAttachmentUploadState.uploadedAttachmentIDs(from: attachmentsToPersist),
                preserving: snapshotDraft.attachmentIDs
            )
            draft = snapshotDraft
        } else {
            draft = currentDraft()
        }
        // Read together with the draft: the user can type while the account answers.
        let screen = autoSaveFingerprint
        var saved = try await save(draft, showing: screen, files: attachmentsToPersist)
        // Record the server-assigned id before any bail-out: if the request was
        // superseded by a newer keystroke, the draft we just saved still exists
        // on the server, so the next save must reuse this id to supersede it
        // rather than orphaning it as a duplicate draft.
        savedDraftRemoteID = saved.remoteID
        inlineAttachmentSession.latestSavedRemoteID = saved.remoteID
        // The text is safe now. The file still needs the user's retry or removal.
        if hasUnresolvedAttachment {
            throw ComposeAttachmentRetryRequiredError()
        }
        if request.kind == .saveDraft {
            // The compose stays open and says why.
            if refusesWithoutForwardedFiles() { throw CancellationError() }
            // The last file can have arrived while the text was saved.
            attachmentsToPersist = pendingAttachments
        }
        if !effectiveDismissal {
            guard canApplyComposeOperationResponse(request) else { throw CancellationError() }
        }
        for att in shouldUploadAttachments ? ComposeAttachmentUploadState.attachmentsNeedingUpload(attachmentsToPersist) : [] {
            do {
                // Stage regular and inline parts against the same stable ID across provider saves.
                let attID = try await uploadAttachment(
                    draftID: saved.id,
                    data: att.data,
                    filename: att.filename,
                    mimeType: att.mimeType,
                    on: selectedComposeBackend,
                    sourceID: selectedComposeSourceID
                )
                if let index = attachmentsToPersist.firstIndex(where: { $0.id == att.id }) {
                    attachmentsToPersist[index] = ComposeAttachmentUploadState.markUploaded(
                        attachmentsToPersist[index],
                        remoteID: attID
                    )
                }
                if dismissalSnapshot != nil {
                    inlineAttachmentSession.markClosingFileUploaded(id: att.id, remoteID: attID)
                }
                if !effectiveDismissal {
                    guard canApplyComposeOperationResponse(request) else { throw CancellationError() }
                    markAttachmentUploaded(id: att.id, remoteID: attID)
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if !effectiveDismissal {
                    guard canApplyComposeOperationResponse(request) else { throw CancellationError() }
                    markAttachmentFailed(id: att.id, error: error)
                }
                throw error
            }
        }
        if shouldUploadAttachments {
            // Set (not append) the full uploaded set — currentDraft() already
            // carries forward previously-uploaded IDs, so appending would
            // duplicate them.
            let reconciledAttachmentIDs = currentAttachmentIDs
            let targetAttachmentIDs: [String]
            if let snapshot = dismissalSnapshot {
                targetAttachmentIDs = mergedAttachmentIDs(
                    inline: ComposeAttachmentUploadState.inlineAttachmentIDs(
                        from: inlineAttachmentSession.staged,
                        for: activeComposeSourceID,
                        activeContentIDs: snapshot.activeCIDs
                    ),
                    regular: ComposeAttachmentUploadState.uploadedAttachmentIDs(from: attachmentsToPersist),
                    preserving: snapshot.draft.attachmentIDs
                )
            } else if effectiveDismissal {
                targetAttachmentIDs = mergedAttachmentIDs(
                    inline: currentInlineAttachmentIDs,
                    regular: ComposeAttachmentUploadState.uploadedAttachmentIDs(from: attachmentsToPersist),
                    preserving: restoredDraft?.attachmentIDs ?? []
                )
            } else {
                targetAttachmentIDs = reconciledAttachmentIDs
            }
            if ComposeAttachmentUploadState.requiresDraftResave(
                savedAttachmentIDs: saved.attachmentIDs,
                reconciledAttachmentIDs: targetAttachmentIDs
            ) {
                saved.attachmentIDs = targetAttachmentIDs
                saved = try await save(saved, showing: screen, files: attachmentsToPersist)
                // As above, record the server id before cancellation checks so
                // a newer operation supersedes the actual latest remote draft.
                savedDraftRemoteID = saved.remoteID
                inlineAttachmentSession.latestSavedRemoteID = saved.remoteID
                if !effectiveDismissal {
                    guard canApplyComposeOperationResponse(request) else { throw CancellationError() }
                }
            }
        }
        return saved
    }

    private var currentInlineAttachmentIDs: [String] {
        ComposeAttachmentUploadState.inlineAttachmentIDs(
            from: inlineAttachmentSession.staged,
            for: activeComposeSourceID,
            activeContentIDs: activeInlineContentIDs
        )
    }

    private var currentAttachmentIDs: [String] {
        mergedAttachmentIDs(
            inline: currentInlineAttachmentIDs,
            regular: ComposeAttachmentUploadState.uploadedAttachmentIDs(from: pendingAttachments),
            preserving: restoredDraft?.attachmentIDs ?? []
        )
    }

    /// Every list keeps the ID a file was first staged with. The draft gets the ID the account has now.
    private func mergedAttachmentIDs(
        inline: [String],
        regular: [String],
        preserving originalOrder: [String]
    ) -> [String] {
        let session = inlineAttachmentSession
        return ComposeAttachmentUploadState.mergedAttachmentIDs(
            inline: inline.map(session.currentAttachmentID),
            regular: regular.map(session.currentAttachmentID),
            preserving: originalOrder.map(session.currentAttachmentID)
        )
    }

    func currentDraft() -> Draft {
        var draft = ComposeDraftBuilder.draft(
            id: draftID,
            remoteID: inlineAttachmentSession.latestSavedRemoteID ?? savedDraftRemoteID,
            identityID: senderAliasID,
            replyingTo: replyingTo,
            forwardingFrom: forwardingFrom,
            to: resolvedToRecipients,
            cc: resolvedCcRecipients,
            bcc: resolvedBccRecipients,
            subject: subject,
            bodyText: bodyText,
            bodyHTML: bodyHTML,
            bodyFormat: composeBodyFormat,
            signatureBody: nil,
            // Carry forward already-uploaded attachments so every save —
            // including autosave, which never re-uploads — preserves them
            // instead of persisting a draft with no attachments.
            attachmentIDs: currentAttachmentIDs,
            scheduledFor: scheduledSendDate,
            readReceiptNotificationTo: requestReadReceipt ? currentFromEmail : nil,
            securityMode: selectedSecurityMode
        )
        if remindIfNoReply {
            draft.followUpRequest = DraftNoReplyFollowUpRequest(
                expectedMessageID: MIMEMessageBuilder.messageIDHeaderValue(
                    draftID: draft.id,
                    fromEmail: currentFromEmail
                )
            )
        }
        draft.quoteBoundary = quoteProtection?.boundary
        if let restoredDraft {
            // Reopened drafts are neither reply nor forward sessions, but the
            // original draft may itself be a reply/forward — keep its
            // threading metadata so the sent message still threads.
            if replyingTo == nil {
                draft.threadID = restoredDraft.threadID
                draft.inReplyToMessageID = restoredDraft.inReplyToMessageID
            }
            if forwardingFrom == nil {
                draft.forwardedMessageID = restoredDraft.forwardedMessageID
            }
            if draft.to.map(\.email) == restoredDraft.to.map(\.email) { draft.to = restoredDraft.to }
            if draft.cc.map(\.email) == restoredDraft.cc.map(\.email) { draft.cc = restoredDraft.cc }
            if draft.bcc.map(\.email) == restoredDraft.bcc.map(\.email) { draft.bcc = restoredDraft.bcc }
            if requestReadReceipt, let request = restoredDraft.readReceiptRequest {
                draft.readReceiptRequest = request
            }
            draft.readReceiptResponse = restoredDraft.readReceiptResponse
        }
        if let restoredBody,
           let preservedHTML = restoredBody.htmlBodyForSave(
               currentBodyText: bodyText,
               currentBodyHTML: bodyHTML,
               editedTopHTML: draft.htmlBody
           ) {
            draft.htmlBody = preservedHTML
        }
        return draft
    }

    private var selectedSecurityMode: OutboundMessageSecurityMode {
        OutboundMessageSecurityMode(signing: signMessage, encrypting: encryptMessage)
    }

    private struct ComposeAutoSaveTriggerToken: Equatable {
        let senderID: String
        let identityID: String?
        let to: [String]
        let toInputText: String
        let cc: [String]
        let ccInputText: String
        let bcc: [String]
        let bccInputText: String
        let subject: String
        let bodyEditRevision: UInt64
        let bodyFormat: ComposeBodyFormat
        let attachmentCount: Int
        let inlineImageCount: Int
        let requestReadReceipt: Bool
        let remindIfNoReply: Bool
        let scheduledFor: Date?
        let securityMode: OutboundMessageSecurityMode
    }

    private struct ComposeHandoffRevisionToken: Equatable {
        let accountID: String
        let to: [String]
        let toInputText: String
        let cc: [String]
        let ccInputText: String
        let bcc: [String]
        let bccInputText: String
        let subject: String
        let bodyEditRevision: UInt64
    }

    private var autoSaveTriggerToken: ComposeAutoSaveTriggerToken {
        ComposeAutoSaveTriggerToken(
            senderID: selectedSenderID,
            identityID: selectedAliasID,
            to: to,
            toInputText: toInputText,
            cc: cc,
            ccInputText: ccInputText,
            bcc: bcc,
            bccInputText: bccInputText,
            subject: subject,
            bodyEditRevision: bodyEditRevision,
            bodyFormat: composeBodyFormat,
            attachmentCount: pendingAttachments.count,
            inlineImageCount: inlineImageRegistry.staged.count,
            requestReadReceipt: requestReadReceipt,
            remindIfNoReply: remindIfNoReply,
            scheduledFor: scheduledSendDate,
            securityMode: selectedSecurityMode
        )
    }

    private var handoffRevisionToken: ComposeHandoffRevisionToken {
        ComposeHandoffRevisionToken(
            accountID: selectedComposeBackend.account.id,
            to: to,
            toInputText: toInputText,
            cc: cc,
            ccInputText: ccInputText,
            bcc: bcc,
            bccInputText: bccInputText,
            subject: subject,
            bodyEditRevision: bodyEditRevision
        )
    }

    private func scheduleCoalescedAutoSaveObservation() {
        autoSaveCoalesceTask?.cancel()
        autoSaveCoalesceTask = Task { @MainActor in
            do {
                try await Task.sleep(for: .milliseconds(250))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            autoSaveCoalesceTask = nil
            let fingerprint = autoSaveFingerprint
            closeBaseline?.observe(fingerprint)
            hasUnreconciledBodyEdit = false
            if let dismissalBaseline {
                cachedBodyDirtyFlag = computeExactIsDirtyForDismissal(baseline: dismissalBaseline)
            }
            scheduleAutoSaveAfterInactivity()
        }
    }

    private var autoSaveFingerprint: ComposeAutoSaveFingerprint {
        ComposeAutoSaveFingerprint(
            senderID: selectedSenderID,
            identityID: selectedAliasID,
            to: to + [toInputText],
            cc: cc + [ccInputText],
            bcc: bcc + [bccInputText],
            subjectUTF16: Array(subject.utf16),
            body: ComposeEditorBody(text: bodyText, html: composeBodyFormat == .richTextHTML ? bodyHTML : nil),
            bodyFormat: composeBodyFormat,
            attachmentIDs: pendingAttachments.map(\.id),
            inlineImageCIDs: inlineImageRegistry.staged.map(\.contentID),
            requestReadReceipt: requestReadReceipt,
            remindIfNoReply: remindIfNoReply,
            scheduledFor: scheduledSendDate,
            securityMode: selectedSecurityMode
        )
    }

    private func scheduleAutoSaveAfterInactivity() {
        cancelAutoSaveDraftTask()
        guard ComposeAutoSavePolicy.shouldScheduleAutoSave(
            canSave: canSave,
            hasPersistedDraft: hasPersistedDraft,
            isBusy: isBusy,
            isBlocked: isWorkBlocked || restorationBlocksWork
        ) else {
            return
        }
        // Restoring a draft, the editor's first HTML and the full quote change
        // the fingerprint without any edit. A message must not gain a draft, or
        // write over a newer one, just by staying open.
        guard isDirtyForDismissal || isUnsavedRecovery else { return }
        autoSaveDraftTask = Task { @MainActor in
            do {
                try await Task.sleep(nanoseconds: ComposeAutoSavePolicy.inactivityDelayNanoseconds)
            } catch {
                return
            }
            await autoSaveDraftAfterInactivity()
        }
    }

    private func cancelAutoSaveDraftTask() {
        autoSaveCoalesceTask?.cancel()
        autoSaveCoalesceTask = nil
        autoSaveDraftTask?.cancel()
        autoSaveDraftTask = nil
    }

    private func retryAttachmentUpload(_ attachment: PendingAttachment) {
        guard let index = pendingAttachments.firstIndex(where: { $0.id == attachment.id }) else { return }
        pendingAttachments[index] = ComposeAttachmentUploadState.clearFailure(pendingAttachments[index])
        errorMessage = nil
    }

    /// Adds the original message's files to a forward. Does nothing in any other compose.
    private func loadForwardedFiles() {
        guard let transfer = forwardedFilesTransfer else { return }
        forwardedFiles.load(transfer)
    }

    private var forwardedFilesTransfer: ComposeForwardedFiles.Transfer? {
        guard let forwardingFrom else { return nil }
        return ComposeForwardedFiles.Transfer(
            original: { await quotedOriginalBody(for: forwardingFrom) },
            download: { attachment in
                if let quotedMessageSourceID {
                    return try await quotedMessageBackend.downloadAttachment(attachment, sourceID: quotedMessageSourceID)
                }
                return try await quotedMessageBackend.downloadAttachment(attachment)
            },
            attached: { pendingAttachments },
            attach: { file in
                pendingAttachments.append(file)
                if inlineAttachmentSession.isDismissalSaveInFlight { inlineAttachmentSession.closingFiles.append(file) }
                // The files are part of what the forward opened with, so an untouched one closes without a draft.
                dismissalBaseline?.attachmentCount += 1
                closeBaseline?.includeOpeningAttachments([file.id])
            }
        )
    }

    /// Sending or saving would drop the files that are not in the message yet.
    private func refusesWithoutForwardedFiles() -> Bool {
        guard forwardedFiles.refuse() else { return false }
        errorMessage = nil
        return true
    }

    private func markAttachmentUploaded(id: UUID, remoteID: String) {
        guard let index = pendingAttachments.firstIndex(where: { $0.id == id }) else { return }
        pendingAttachments[index] = ComposeAttachmentUploadState.markUploaded(
            pendingAttachments[index],
            remoteID: remoteID
        )
    }

    private func markAttachmentFailed(id: UUID, error: any Error) {
        guard let index = pendingAttachments.firstIndex(where: { $0.id == id }) else { return }
        pendingAttachments[index] = ComposeAttachmentUploadState.markFailed(
            pendingAttachments[index],
            message: error.localizedDescription
        )
    }

    /// Notes that the account can hold `draft` from here on, or still what it held before.
    private func willWrite(_ draft: Draft, showing screen: ComposeAutoSaveFingerprint) {
        inlineAttachmentSession.attemptedPersistence = true
        inlineAttachmentSession.knownVersions.append(draft)
        inlineAttachmentSession.accountCopy.willWrite(
            ComposeAccountCopy.Version(screen: screen, attachmentIDs: Set(draft.attachmentIDs)),
            matchesOpenedDraft: holdsOpenedDraft && !isEdited
        )
    }

    /// - Parameters:
    ///   - screen: What the compose showed when `draft` was made from it.
    ///   - files: The regular attachments of `draft`, with the bytes to stage again if the account lost them.
    private func save(
        _ draft: Draft,
        showing screen: ComposeAutoSaveFingerprint,
        files: [PendingAttachment]
    ) async throws -> Draft {
        let backend = selectedComposeBackend
        let sourceID = selectedComposeSourceID
        let (written, saved) = try await withStagedFiles(of: draft, in: files, on: backend, sourceID: sourceID) { draft in
            willWrite(draft, showing: screen)
            if let sourceID {
                return try await backend.save(draft: draft, sourceID: sourceID)
            }
            return try await backend.save(draft: draft)
        }
        inlineAttachmentSession.knownVersions = [written, saved]
        inlineAttachmentSession.accountCopy = .saved(
            ComposeAccountCopy.Version(screen: screen, attachmentIDs: Set(written.attachmentIDs))
        )
        openDrafts.didSave(as: openServerID(saved.remoteID), in: inlineAttachmentSession)
        // An IMAP save can replace the previous UID before a later attachment
        // upload fails. Keep only this draft's existing recovery record current.
        if let prior = ComposeDraftRecoveryStore.load(
            accountID: backend.account.id, sourceID: sourceID, defaults: recoveryDefaults
        ), prior.draftID == draft.id, prior.remoteID == draft.remoteID,
        saved.id == draft.id,
        let snapshot = ComposeDraftRecoverySnapshot.recoverableNewMessageDraft(from: saved) {
            ComposeDraftRecoveryStore.save(
                snapshot, accountID: backend.account.id, sourceID: sourceID, defaults: recoveryDefaults
            )
        }
        return saved
    }

    private func uploadAttachment(
        draftID: String,
        data: Data,
        filename: String,
        mimeType: String,
        on backend: any MailBackend,
        sourceID: MailSourceID?
    ) async throws -> String {
        if let sourceID {
            return try await backend.uploadAttachment(
                draftID: draftID,
                data: data,
                filename: filename,
                mimeType: mimeType,
                sourceID: sourceID
            )
        }
        return try await backend.uploadAttachment(
            draftID: draftID,
            data: data,
            filename: filename,
            mimeType: mimeType
        )
    }

    private func send(
        _ draft: Draft,
        using backend: any MailBackend,
        sourceID: MailSourceID?
    ) async throws -> (draft: Draft, result: SendResult) {
        let screen = autoSaveFingerprint
        do {
            return try await withStagedFiles(of: draft, in: pendingAttachments, on: backend, sourceID: sourceID) { draft in
                willWrite(draft, showing: screen)
                if let sourceID {
                    return try await backend.send(draft: draft, sourceID: sourceID)
                }
                return try await backend.send(draft: draft)
            }
        } catch {
            if inlineAttachmentSession.accountCopy != .uncertain, await !stillHolds(draft, in: backend, sourceID: sourceID) {
                inlineAttachmentSession.accountCopy = .uncertain
            }
            throw error
        }
    }

    /// Whether the account still has the version that a failed send of `draft` started from. A send stops
    /// when another app has deleted, sent or replaced it, and this window can then have the only text.
    ///
    /// Most accounts answer from this device. One that asks its server gets a second, so the error is not held back.
    private func stillHolds(_ draft: Draft, in backend: any MailBackend, sourceID: MailSourceID?) async -> Bool {
        let lookup = Task { try await storedDraft(draft.id, in: backend, sourceID: sourceID) }
        let limit = Task {
            try await Task.sleep(for: .seconds(1))
            lookup.cancel()
        }
        defer { limit.cancel() }
        guard let stored = try? await lookup.value else {
            // A draft opened from the server alone has no copy on this device before its first save or send.
            return existingDraftIsServerSourced && inlineAttachmentSession.accountCopy == .asOpened
        }
        return stored.remoteID == draft.remoteID
    }

    private func startComposeOperation(kind: ComposeOperationKind) -> ComposeOperationRequest {
        nextComposeOperationRequestID += 1
        let request = ComposeOperationRequest(
            id: nextComposeOperationRequestID,
            kind: kind,
            snapshot: currentComposeOperationSnapshot()
        )
        activeComposeOperationRequest = request
        return request
    }

    private func canApplyComposeOperationResponse(_ request: ComposeOperationRequest) -> Bool {
        ComposeOperationResponsePolicy.canApplyResponse(
            request: request,
            activeRequest: activeComposeOperationRequest,
            currentSnapshot: currentComposeOperationSnapshot()
        )
    }

    private func finishComposeOperation(_ request: ComposeOperationRequest) {
        guard activeComposeOperationRequest == request else { return }
        activeComposeOperationRequest = nil
        switch request.kind {
        case .send:
            isSending = false
        case .saveDraft:
            isSavingDraft = false
        case .autoSaveDraft:
            break
        }
    }

    private func invalidateComposeOperation() {
        activeComposeOperationRequest = nil
        isSending = false
        isSavingDraft = false
    }

    private func currentComposeOperationSnapshot() -> ComposeOperationSnapshot {
        ComposeOperationSnapshot(
            senderID: selectedSenderID,
            identityID: selectedAliasID,
            to: resolvedToRecipients,
            cc: resolvedCcRecipients,
            bcc: resolvedBccRecipients,
            subject: subject,
            bodyText: bodyText,
            attachmentIDs: pendingAttachments.map(\.id)
        )
    }

    private func currentSendGuardSnapshot() -> ComposeSendGuardSnapshot {
        ComposeSendGuardSnapshot(
            fromEmail: currentFromEmail,
            to: resolvedToRecipients,
            cc: resolvedCcRecipients,
            bcc: resolvedBccRecipients,
            subject: subject,
            bodyText: currentDismissalContent.userBody,
            hasAttachments: !pendingAttachments.isEmpty
        )
    }

    private var resolvedToRecipients: [String] {
        ComposeDraftBuilder.recipientAddresses(from: to + [toInputText])
    }

    private var resolvedCcRecipients: [String] {
        ComposeDraftBuilder.recipientAddresses(from: cc + [ccInputText])
    }

    private var resolvedBccRecipients: [String] {
        ComposeDraftBuilder.recipientAddresses(from: bcc + [bccInputText])
    }

    /// Takes the answer from the system file picker. Tests hand it a file, because they cannot tap in the picker.
    func handleFilePick(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            #if os(iOS)
            if insertFileInline, let url = urls.first {
                handleSelectedInlineImage(.file(url))
                return
            }
            #endif
            Task { await importAttachments(from: urls) }
        case .failure(let error):
            errorMessage = ComposeAttachmentImport.filePickerErrorMessage(for: error)
        }
    }

    private func importPrefillAttachmentsIfNeeded() async {
        guard !didImportPrefillAttachments else { return }
        didImportPrefillAttachments = true
        guard let prefill, !prefill.attachmentFileURLs.isEmpty else { return }
        let existingIDs = Set(pendingAttachments.map(\.id))
        await importAttachments(from: prefill.attachmentFileURLs)
        #if os(macOS)
        // The prefill's files are part of what the window opened with, so an
        // untouched prefilled window still closes without a draft.
        let importedIDs = pendingAttachments.map(\.id).filter { !existingIDs.contains($0) }
        dismissalBaseline?.attachmentCount += importedIDs.count
        closeBaseline?.includeOpeningAttachments(importedIDs)
        #endif
    }

    /// Attaches files and loose images dropped anywhere on the compose window.
    /// Returns `false` when nothing in the drop can be attached so the drop is
    /// refused rather than silently swallowed.
    private func handleDrop(_ providers: [NSItemProvider]) -> Bool {
        guard !isInteractionBlocked else { return false }
        let sources = providers.compactMap { provider -> (NSItemProvider, ComposeAttachmentDrop.Source)? in
            guard let source = ComposeAttachmentDrop.source(
                forRegisteredTypeIdentifiers: provider.registeredTypeIdentifiers
            ) else { return nil }
            return (provider, source)
        }
        guard !sources.isEmpty else { return false }
        Task {
            var urls: [URL] = []
            var images: [ComposeAttachmentDrop.DroppedImage] = []
            for (provider, source) in sources {
                switch source {
                case .fileURL:
                    if let url = await loadDroppedFileURL(from: provider) {
                        urls.append(url)
                    }
                case .imageData(let type):
                    if let data = await loadDroppedData(from: provider, type: type) {
                        images.append(ComposeAttachmentDrop.DroppedImage(data: data, type: type))
                    }
                }
            }
            if !urls.isEmpty {
                await importAttachments(from: urls)
            }
            await attachImages(images)
        }
        return true
    }

    /// Attaches loose image data (dropped, picked from Photos or taken with
    /// the camera) under generated filenames.
    private func attachImages(_ images: [ComposeAttachmentDrop.DroppedImage]) async {
        guard !images.isEmpty else { return }
        let imported = await ComposeAttachmentDrop.importDroppedImages(
            images,
            existingFilenames: Set(pendingAttachments.map(\.filename)),
            existingByteCount: pendingAttachments.reduce(0) { $0 + $1.data.count }
        )
        pendingAttachments.append(contentsOf: imported.attachments)
        if let message = imported.errorMessage {
            errorMessage = message
        }
    }

    private func loadDroppedFileURL(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier) { item, _ in
                continuation.resume(returning: ComposeAttachmentDrop.fileURL(fromLoadedItem: item))
            }
        }
    }

    private func loadDroppedData(from provider: NSItemProvider, type: UTType) async -> Data? {
        await withCheckedContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { data, _ in
                continuation.resume(returning: data)
            }
        }
    }

    func importAttachments(from urls: [URL]) async {
        let imported = await ComposeAttachmentImport.importFiles(
            from: urls,
            existingFilenames: Set(pendingAttachments.map(\.filename)),
            existingByteCount: pendingAttachments.reduce(0) { $0 + $1.data.count }
        )
        pendingAttachments.append(contentsOf: imported.attachments)
        errorMessage = imported.errorMessage
        if imported.errorMessage == nil {
            SharedComposePayload.purgeImportedHandoffDirectories(for: urls)
        }
    }

    // MARK: - Google Drive attach (#14)

    /// Performs the user's Drive choice: a real attachment via download
    /// or workspace export, or a Drive link appended to the body.
    private func attachDriveResult(_ result: GoogleDriveAttachResult) async {
        await GoogleDriveAttachModel.add(
            result, toBody: Binding(get: { bodyText }, set: { bodyText = $0 }),
            attachments: $pendingAttachments, errorMessage: $errorMessage,
            countsOtherFiles: restoredDraft != nil, files: driveFeature?.files,
            accountID: selectedComposeBackend.account.id
        )
    }

    // MARK: - Aliases and signature reload

    /// Replaces the provisional listing-snippet quote with CTE-decoded body
    /// text once the full message is available. Skips if the user already edited.
    private func upgradeQuotedOriginalBodyIfNeeded() async {
        guard let provisionalSignedBody, bodyText.utf16.elementsEqual(provisionalSignedBody.utf16) else { return }

        let header: MessageHeader
        let placement = ComposeReplyQuotePlacement.load()
        let buildQuote: (String) -> String
        if let replyingTo {
            header = replyingTo
            buildQuote = { quoteText in
                ComposeReplyFormatter.body(for: replyingTo, quoteText: quoteText, placement: placement)
            }
        } else if let forwardingFrom {
            header = forwardingFrom
            buildQuote = { quoteText in
                ComposeForwardFormatter.body(for: forwardingFrom, quoteText: quoteText)
            }
        } else {
            return
        }

        guard let messageBody = await quotedOriginalBody(for: header) else {
            return
        }

        let quoteText = ComposeQuoteTextPolicy.quoteText(
            body: messageBody,
            fallbackSnippet: header.snippet
        )
        let quote = buildQuote(quoteText)
        let upgradedBase = replyingTo == nil ? quote : ComposeReplyPrefillPolicy.bodyText(
            prefillBodyText: prefill?.bodyText,
            replyBody: quote,
            placement: placement
        )
        let upgraded = ComposeSignatureBodyPolicy.body(
            afterSelecting: selectedSignature?.body,
            in: upgradedBase,
            replacing: insertedSignatureBody
        )

        guard bodyText.utf16.elementsEqual(provisionalSignedBody.utf16) else { return }
        if !upgraded.utf16.elementsEqual(bodyText.utf16) {
            closeBaseline?.expectBodyRewrite(to: upgraded, from: autoSaveFingerprint)
        }
        bodyText = upgraded
        // A forwarded message that ends with this same signature lost it to the one above the quote.
        quotedOriginal = ComposeSignatureBodyPolicy.body(removing: insertedSignatureBody, from: quote)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        self.provisionalSignedBody = upgraded
        insertedSignatureBody = ComposeSignatureBodyPolicy.managedSignatureBody(
            from: selectedSignature?.body
        )
    }

    /// The quote and the files of a forward share one download. A failed one can be tried again.
    private func quotedOriginalBody(for header: MessageHeader) async -> MessageBody? {
        let session = inlineAttachmentSession
        if let running = session.quotedOriginalTask { return await running.value }
        let task = Task { await loadQuotedOriginalBody(for: header) }
        session.quotedOriginalTask = task
        let body = await task.value
        if body == nil { session.quotedOriginalTask = nil }
        return body
    }

    /// Loads the original message body for reply/forward quoting strictly from
    /// the backend/source that owns the original message, never from a switched
    /// sending account.
    func loadQuotedOriginalBody(for header: MessageHeader) async -> MessageBody? {
        if let quotedMessageSourceID {
            do {
                return try await quotedMessageBackend.body(
                    for: header.id,
                    sourceID: quotedMessageSourceID
                )
            } catch {
                return try? await quotedMessageBackend.body(for: header.id)
            }
        }
        return try? await quotedMessageBackend.body(for: header.id)
    }

    /// Fetches the server-side alias list once per compose session.
    /// Backends without the `.aliases` capability throw
    /// `.notSupported`; we silently treat that as "no aliases" and
    /// fall back to the default account identity.
    private func loadAliases() async {
        let backend = selectedComposeBackend
        var loaded: (aliases: [ServerAlias], fallbackID: String?) = ([], nil)
        if backend.capabilities.contains(.aliases), let fetched = try? await backend.listAliases() {
            loaded = await (fetched, backend.fallbackIdentityID())
        }
        // The user may have picked another account meanwhile.
        guard backend.account.id == selectedComposeBackend.account.id else { return }
        (aliases, fallbackAliasID) = loaded
    }

    /// Draft and attachment IDs belong to the mailbox that staged them.
    var locksSenderToOriginalSource: Bool {
        isRecoverySession || hasPersistedDraft
    }

    func selectSender(_ option: ComposeSenderOption) {
        guard !isInteractionBlocked else { return }
        guard ComposeDraftRestoration.allowsSender(
            option,
            current: selectedSenderOption,
            isRestored: locksSenderToOriginalSource
        ) else {
            errorMessage = String(localized: "A saved draft must stay in its original account and mailbox.", bundle: .module)
            return
        }
        guard option.id != selectedSenderID else { return }
        selectedSenderID = option.id
        selectedAliasID = nil
        fallbackAliasID = nil
        // Never silently downgrade active S/MIME signing/encryption to plaintext
        // when switching to a backend without `.outboundSMIME`. Only apply
        // defaults when switching from `.none` onto a supported backend.
        let updatedMode = ComposeSecuritySenderSwitchPolicy.modeAfterSenderSwitch(
            currentMode: selectedSecurityMode,
            hasExplicitUserSelection: hasExplicitSecuritySelection,
            defaults: composeSecurityDefaults,
            newBackendSupportsOutboundSMIME: selectedComposeBackend.extendedCapabilities.contains(.outboundSMIME)
        )
        signMessage = updatedMode.requiresSigning
        encryptMessage = updatedMode.requiresEncryption
        indexedRecipientSource = nil
        recipientSuggestions = nil
        currentSignatureContext = nil
        applySignatureSelection(nil)
        Task {
            await loadAliases()
            await reloadServerSignaturesIfPossible()
        }
    }

    func setNoReplyFollowUpEnabled(_ enabled: Bool) {
        guard !isInteractionBlocked else { return }
        remindIfNoReply = enabled
    }

    /// Updates the selected alias and (best-effort) reloads the
    /// server signature list, since signatures are typically bound
    /// to a specific identity. We always clear the current
    /// signature selection so a body that already had a different
    /// identity's signature doesn't bleed into the new identity.
    private func selectAlias(_ aliasID: String?) {
        guard !isInteractionBlocked else { return }
        guard aliasID != senderAliasID else { return }
        selectedAliasID = aliasID
        currentSignatureContext = nil
        applySignatureSelection(nil)
        Task { await reloadServerSignaturesIfPossible() }
    }

    private func reloadServerSignaturesIfPossible() async {
        let backend = selectedComposeBackend
        guard backend.capabilities.contains(.serverSignatures) else {
            currentSignatureContext = nil
            return
        }
        let signatures: [ServerSignature]
        do {
            signatures = try await listServerSignatures(using: backend)
        } catch {
            currentSignatureContext = nil
            return
        }
        let context = ComposeServerSignaturePolicy.contextForReload(
            serverSignatures: signatures,
            selectedAliasID: senderAliasID,
            senderEmail: currentFromEmail,
            localContext: signatureContext
        )
        currentSignatureContext = context
        if recoveredDraft == nil, restoredDraft == nil, let selected = context?.selectedSignature {
            let signedBody = ComposeSignatureBodyPolicy.body(
                afterSelecting: selected.body,
                in: bodyText,
                replacing: insertedSignatureBody
            )
            if signedBody != bodyText {
                closeBaseline?.expectBodyRewrite(to: signedBody, from: autoSaveFingerprint)
            }
            applySignatureSelection(selected)
        }
    }

    private func listServerSignatures(using backend: any MailBackend) async throws -> [ServerSignature] {
        try await backend.listServerSignatures()
    }

    // MARK: - Schedule send helpers

    func clearScheduledSendDate() {
        scheduledSendDate = nil
    }
}

extension ComposeSendGuardWarning {
    func alert(onConfirm: @escaping () -> Void) -> Alert {
        Alert(
            title: Text(title),
            message: Text(message),
            primaryButton: .default(Text("Send Anyway", bundle: .module), action: onConfirm),
            secondaryButton: .cancel()
        )
    }
}

private extension ComposeErrorStatus.Tone {
    var inlineStatusTone: BrevInlineStatusTone {
        switch self {
        case .danger:
            return .danger
        }
    }
}

/// One shared compose-header label so To/Cc/Bcc (RecipientChipField) and
/// From/Subject (fieldRow) render in the same fixed-width gutter.
struct ComposeFieldLabel: View {
    @Environment(\.brevTheme) private var theme

    let label: String

    init(_ label: String) {
        self.label = label
    }

    var body: some View {
        Text(label)
            .brevFont(.subheadline, desktopSize: ComposeLayout.fieldLabelSize)
            .foregroundStyle(theme.textSecondary.color)
    }
}

#if os(macOS)
private struct ComposeWindowTitleBridge: NSViewRepresentable {
    let title: String

    func makeNSView(context _: Context) -> ComposeWindowTitleView {
        ComposeWindowTitleView(title: title)
    }

    func updateNSView(_ view: ComposeWindowTitleView, context: Context) {
        view.title = title
        view.window?.title = title
    }
}

private struct ComposeNativeToolbarContentBridge: NSViewRepresentable {
    let items: [NSToolbarItem.Identifier: AnyView]
    let theme: BrevTheme
    let sendAction: (() -> Void)?
    let windowCloseAction: (ComposeMacCloseReason) -> Bool

    func makeNSView(context _: Context) -> ComposeNativeToolbarContentView {
        let view = ComposeNativeToolbarContentView(items: items, theme: theme, sendAction: sendAction)
        view.windowCloseAction = windowCloseAction
        return view
    }

    func updateNSView(_ view: ComposeNativeToolbarContentView, context: Context) {
        view.items = items
        view.theme = theme
        view.sendAction = sendAction
        view.windowCloseAction = windowCloseAction
        view.updateToolbar()
    }
}

/// Reports the window a compose is in.
private struct ComposeWindowReader: NSViewRepresentable {
    let onChange: (NSWindow?) -> Void

    func makeNSView(context _: Context) -> ReaderView {
        let view = ReaderView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_: ReaderView, context _: Context) {}

    final class ReaderView: NSView {
        var onChange: ((NSWindow?) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onChange?(window)
        }
    }
}

/// Places `MacDockedComposeTeardownView` behind a reply docked in the main
/// window, or behind the main window's quick-reply bar.
struct MacDockedComposeTeardownBridge: NSViewRepresentable {
    let teardownAction: () -> Bool

    func makeNSView(context _: Context) -> MacDockedComposeTeardownView {
        let view = MacDockedComposeTeardownView()
        view.teardownAction = teardownAction
        return view
    }

    func updateNSView(_ view: MacDockedComposeTeardownView, context _: Context) {
        view.teardownAction = teardownAction
    }
}

/// Runs a reply docked in the main window through its own close when that
/// window closes or Brev quits, so unsaved text is saved as a draft like a
/// compose window's. A compose window gets the same from its window delegate.
@MainActor
final class MacDockedComposeTeardownView: NSView {
    private static let liveViews = NSHashTable<MacDockedComposeTeardownView>.weakObjects()

    /// The compose's close for teardown. Returns `false` when the compose
    /// stays open (a send under way), so a later teardown asks again.
    var teardownAction: (() -> Bool)?
    private var hasTornDown = false
    private var willCloseObserver: NSObjectProtocol?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        Self.liveViews.add(self)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Runs the teardown close of every docked reply. Used when Brev quits.
    static func runAllTeardowns() {
        for view in liveViews.allObjects {
            view.runTeardown()
        }
    }

    /// Runs the teardown close once; a refusal keeps it for the next teardown.
    /// SwiftUI may hand the action back before it removes the closed reply,
    /// so a finished teardown never runs again.
    func runTeardown() {
        guard !hasTornDown, let teardownAction, teardownAction() else { return }
        hasTornDown = true
        self.teardownAction = nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let willCloseObserver {
            NotificationCenter.default.removeObserver(willCloseObserver)
            self.willCloseObserver = nil
        }
        guard let window else { return }
        willCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.runTeardown()
            }
        }
    }
}

@MainActor
final class ComposeNativeToolbarContentView: NSView {
    var items: [NSToolbarItem.Identifier: AnyView]
    var theme: BrevTheme
    var sendAction: (() -> Void)?
    /// Runs the compose's own close when the window is asked to close and
    /// returns whether the window may close.
    var windowCloseAction: ((ComposeMacCloseReason) -> Bool)?

    init(
        items: [NSToolbarItem.Identifier: AnyView],
        theme: BrevTheme = .brevMonoLight,
        sendAction: (() -> Void)?
    ) {
        self.items = items
        self.theme = theme
        self.sendAction = sendAction
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) {
        nil
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow !== window, let delegate = window?.toolbar?.delegate as? MacComposeToolbarDelegate {
            delegate.sendAction = nil
            delegate.windowCloseAction = nil
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateToolbar()
    }

    func updateToolbar() {
        guard let toolbar = window?.toolbar,
              let delegate = toolbar.delegate as? MacComposeToolbarDelegate else {
            return
        }
        delegate.updateContentViews(items, theme: theme, in: toolbar)
        delegate.sendAction = sendAction
        delegate.windowCloseAction = windowCloseAction
    }
}

private final class ComposeWindowTitleView: NSView {
    var title = ""

    init(title: String) {
        self.title = title
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.title = title
    }
}
#endif

private enum ComposeLayout {
    static let fieldLabelWidth: CGFloat = 64
    static let fieldLabelSize: CGFloat = 14
    /// Left and right inset of the header rows and the body text.
    static let contentHorizontalInset: CGFloat = BrevSpacing.xl
    #if os(iOS)
    /// One line of body text at the default Dynamic Type size, the tallest
    /// thing in a header row. Every row is at least this tall, so rows with
    /// and without chips match.
    static let headerRowMinHeight: CGFloat = 22
    #endif
    #if os(macOS)
    /// Reserve room for a chip or the signature picker on every row.
    static let headerRowMinHeight = fieldAccessorySize
    static func fieldLabelWidth(for labels: [String], textSize: MailboxTextSize) -> CGFloat {
        let adjustment: CGFloat = switch textSize {
        case .small: -1
        case .medium: 0
        case .large: 2
        }
        let font = NSFont.systemFont(
            ofSize: fieldLabelSize + adjustment,
            weight: .medium
        )
        let widestLabel = labels
            .map { ($0 as NSString).size(withAttributes: [.font: font]).width }
            .max() ?? 0
        return ceil(widestLabel)
    }
    #endif
    static let fieldAccessorySize: CGFloat = 24
    static let aiPreviewMaxHeight: CGFloat = 180
    static let inlineCardCornerRadius: CGFloat = 16
    /// Scrollable bottom clearance reserved beneath the detached macOS
    /// bottom-floating formatting pill bar (36 pt pill + 16 pt margin + 12 pt breathing room).
    static let macFloatingFormattingBarReservedInset: CGFloat = 64
    /// Ideal width reported for sheet sizing on compact iOS. Matches the
    /// narrowest supported phone viewport so large-type content can never
    /// widen the sheet past the screen (#49).
    static let compactSheetIdealWidth: CGFloat = 320
}

private struct ComposeFileImporter: ViewModifier {
    @Binding var isPickingFile: Bool
    let insertImage: Bool
    let handleFilePick: (Result<[URL], Error>) -> Void

    func body(content: Content) -> some View {
        content.fileImporter(
            isPresented: $isPickingFile,
            allowedContentTypes: insertImage ? [.png, .jpeg, .gif, .webP] : [.item],
            allowsMultipleSelection: !insertImage
        ) { result in
            handleFilePick(result)
        }
    }
}

private struct ComposeAIConsentAlert: ViewModifier {
    @Binding var showAIConsent: Bool
    @Binding var aiEnabled: Bool
    @Binding var aiConsentGiven: Bool

    func body(content: Content) -> some View {
        content.alert(String(localized: "Enable AI Writer?", bundle: .module), isPresented: $showAIConsent) {
            Button(String(localized: "Enable", bundle: .module)) {
                aiConsentGiven = true
                aiEnabled = true
            }
            Button(String(localized: "Cancel", bundle: .module), role: .cancel) {}
        } message: {
            Text(Self.message)
        }
    }

    private static let message = [
        AIWriterDisclosure.defaultProvider.consentMessage,
        "You can turn AI Writer off any time in Settings."
    ].joined(separator: " ")
}

private struct ComposeAIPromptDraftAlert: ViewModifier {
    @Binding var isPresented: Bool
    @Binding var prompt: String
    let providerLabel: String
    let submit: (String) -> Void

    func body(content: Content) -> some View {
        content.alert(String(localized: "Draft with AI", bundle: .module), isPresented: $isPresented) {
            TextField(String(localized: "Prompt", bundle: .module), text: $prompt)
            Button(String(localized: "Draft", bundle: .module)) {
                let prompt = prompt
                self.prompt = ""
                submit(prompt)
            }
            Button(String(localized: "Cancel", bundle: .module), role: .cancel) {
                prompt = ""
            }
        } message: {
            Text(providerLabel)
        }
    }
}

// MARK: - Pending attachment model

struct PendingAttachment: Identifiable, Sendable {
    let id: UUID
    let filename: String
    let mimeType: String
    let data: Data
    let uploadErrorMessage: String?
    let uploadedAttachmentID: String?

    init(
        id: UUID = UUID(),
        filename: String,
        mimeType: String,
        data: Data,
        uploadErrorMessage: String? = nil,
        uploadedAttachmentID: String? = nil
    ) {
        self.id = id
        self.filename = filename
        self.mimeType = mimeType
        self.data = data
        self.uploadErrorMessage = uploadErrorMessage
        self.uploadedAttachmentID = uploadedAttachmentID
    }

    var formattedSize: String {
        ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)
    }
}

/// Where a composer is shown (#302).
enum ComposeHostStyle: Equatable, Sendable {
    /// Its own sheet or window, with the actions in the window toolbar.
    case window
    /// Docked under the reader in the main window, with its own action row.
    case inline
}

/// Applies the utility-window translucency only when the composer owns its
/// window, so a docked reply leaves the main window's surface alone.
private struct ComposeWindowTranslucency: ViewModifier {
    let isEnabled: Bool

    func body(content: Content) -> some View {
        if isEnabled {
            content.brevWindowTranslucency(windowRole: .utility)
        } else {
            content
        }
    }
}

/// Self-contained macOS 26 & iOS 26 Liquid Glass helpers for Compose chrome
/// with clean `< 26` and `accessibilityReduceTransparency` fallbacks.
enum ComposeLiquidGlass {
    /// Returns `true` when native Liquid Glass APIs are available at compile
    /// and runtime and Reduce Transparency is off.
    static func isEnabled(reduceTransparency: Bool) -> Bool {
        guard !reduceTransparency else { return false }
        #if compiler(>=6.2)
        if #available(macOS 26.0, iOS 26.0, *) {
            return true
        }
        #endif
        return false
    }

    /// Bottom scrollable inset reserved for the macOS floating formatting bar
    /// so the last lines and caret scroll completely clear of the overlay.
    static func macFloatingFormattingBarBottomInset(isVisible: Bool) -> CGFloat {
        isVisible ? ComposeLayout.macFloatingFormattingBarReservedInset : 0
    }

    /// Whether the detached macOS Format (`Aa`) toolbar toggle should be disabled.
    static func isMacFormatToggleDisabled(
        isInteractionBlocked: Bool,
        showsHTMLPreview: Bool
    ) -> Bool {
        isInteractionBlocked || showsHTMLPreview
    }

    /// Whether the iOS 26+ compose scroll view uses `.soft` top scroll-edge
    /// chrome (`.automatic` when Reduce Transparency is on) without changing
    /// structural view identity.
    static func usesSoftTopScrollEdge(reduceTransparency: Bool) -> Bool {
        #if os(iOS) && compiler(>=6.2)
        if #available(iOS 26.0, *) {
            return !reduceTransparency
        }
        #endif
        return false
    }

    /// Groups adjacent Liquid Glass controls into a shared `GlassEffectContainer`
    /// on macOS 26 / iOS 26, falling back to a plain transparent container on
    /// earlier OS versions or when Reduce Transparency is enabled.
    struct Container<Content: View>: View {
        @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

        let spacing: CGFloat
        @ViewBuilder let content: () -> Content

        init(spacing: CGFloat = BrevSpacing.sm, @ViewBuilder content: @escaping () -> Content) {
            self.spacing = spacing
            self.content = content
        }

        @ViewBuilder
        var body: some View {
            #if compiler(>=6.2)
            if #available(macOS 26.0, iOS 26.0, *), !reduceTransparency {
                GlassEffectContainer(spacing: spacing) {
                    content()
                }
            } else {
                content()
            }
            #else
            content()
            #endif
        }
    }
}

private struct ComposeGlassButtonStyleModifier: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    let prominent: Bool
    let tint: Color?

    @ViewBuilder
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, iOS 26.0, *), !reduceTransparency {
            if prominent {
                if let tint {
                    content
                        .buttonStyle(.glassProminent)
                        .tint(tint)
                        .buttonBorderShape(.capsule)
                } else {
                    content
                        .buttonStyle(.glassProminent)
                        .buttonBorderShape(.capsule)
                }
            } else {
                if let tint {
                    content
                        .buttonStyle(.glass)
                        .tint(tint)
                        .buttonBorderShape(.capsule)
                } else {
                    content
                        .buttonStyle(.glass)
                        .buttonBorderShape(.capsule)
                }
            }
        } else {
            content.buttonStyle(.plain)
        }
        #else
        content.buttonStyle(.plain)
        #endif
    }
}

private struct ComposeGlassCapsuleModifier: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    let tint: Color?
    let interactive: Bool
    let clear: Bool
    let fallbackFill: Color?
    let fallbackStroke: Color?

    @ViewBuilder
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, iOS 26.0, *), !reduceTransparency {
            let baseGlass: Glass = {
                var glass: Glass = clear ? .clear : .regular
                if let tint {
                    glass = glass.tint(tint)
                }
                if interactive {
                    glass = glass.interactive()
                }
                return glass
            }()
            content.glassEffect(baseGlass, in: Capsule())
        } else {
            fallbackSurface(content)
        }
        #else
        fallbackSurface(content)
        #endif
    }

    @ViewBuilder
    private func fallbackSurface(_ content: Content) -> some View {
        if let fallbackFill {
            content
                .background(Capsule().fill(fallbackFill))
                .overlay {
                    if let fallbackStroke {
                        Capsule().strokeBorder(fallbackStroke, lineWidth: 1)
                    }
                }
        } else {
            content
        }
    }
}

private struct ComposeGlassCircleModifier: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    let tint: Color?
    let interactive: Bool
    let clear: Bool
    let fallbackFill: Color?

    @ViewBuilder
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26.0, iOS 26.0, *), !reduceTransparency {
            let baseGlass: Glass = {
                var glass: Glass = clear ? .clear : .regular
                if let tint {
                    glass = glass.tint(tint)
                }
                if interactive {
                    glass = glass.interactive()
                }
                return glass
            }()
            content.glassEffect(baseGlass, in: Circle())
        } else if let fallbackFill {
            content.background(Circle().fill(fallbackFill))
        } else {
            content
        }
        #else
        if let fallbackFill {
            content.background(Circle().fill(fallbackFill))
        } else {
            content
        }
        #endif
    }
}

struct ComposeSoftTopScrollEdgeModifier: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var environmentReduceTransparency
    var reduceTransparencyOverride: Bool?

    private var effectiveReduceTransparency: Bool {
        reduceTransparencyOverride ?? environmentReduceTransparency
    }

    @ViewBuilder
    func body(content: Content) -> some View {
        #if os(iOS) && compiler(>=6.2)
        if #available(iOS 26.0, *) {
            // Keep one unified structural view identity across Reduce Transparency
            // toggles so the hosted UITextView body editor is never recreated mid-draft.
            content.scrollEdgeEffectStyle(effectiveReduceTransparency ? .automatic : .soft, for: .top)
        } else {
            content
        }
        #else
        content
        #endif
    }
}

extension View {
    func composeGlassButton(prominent: Bool, tint: Color?) -> some View {
        modifier(ComposeGlassButtonStyleModifier(prominent: prominent, tint: tint))
    }

    func composeGlassCapsule(
        tint: Color? = nil,
        interactive: Bool = true,
        clear: Bool = false,
        fallbackFill: Color? = nil,
        fallbackStroke: Color? = nil
    ) -> some View {
        modifier(
            ComposeGlassCapsuleModifier(
                tint: tint,
                interactive: interactive,
                clear: clear,
                fallbackFill: fallbackFill,
                fallbackStroke: fallbackStroke
            )
        )
    }

    func composeGlassCircle(
        tint: Color? = nil,
        interactive: Bool = true,
        clear: Bool = false,
        fallbackFill: Color? = nil
    ) -> some View {
        modifier(
            ComposeGlassCircleModifier(
                tint: tint,
                interactive: interactive,
                clear: clear,
                fallbackFill: fallbackFill
            )
        )
    }
}
