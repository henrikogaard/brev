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
import BrevDesign
import BrevThemes
import SwiftUI

enum ReaderQuickReplyLayoutPolicy {
    /// Continuous corner radius for the expanding quick-reply glass capsule. On macOS one line of text has round
    /// ends, like the button beside it.
    static func inputCornerRadius(isTouchPlatform: Bool) -> CGFloat {
        isTouchPlatform ? 20 : 18
    }

    /// Diameter of the circular send button on iOS, and the height of a large push button on macOS.
    static func sendButtonSize(isTouchPlatform: Bool) -> CGFloat {
        isTouchPlatform ? 44 : 36
    }

    /// Touch/click target size for inline composer-expand buttons.
    static func auxiliaryButtonSize(isTouchPlatform: Bool) -> CGFloat {
        isTouchPlatform ? 44 : 28
    }

    /// Touch/click target size for the Undo Send countdown button: 44 pt on iOS, 32 pt on macOS.
    static func undoButtonSize(isTouchPlatform: Bool) -> CGFloat {
        isTouchPlatform ? 44 : 32
    }

    /// Returns `true` when the quick-reply draft is non-empty and sending is allowed.
    static func canSend(draftText: String, isDisabled: Bool, isSending: Bool) -> Bool {
        !isDisabled
            && !isSending
            && !draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// Subtle non-hit-testing bottom scroll fade rendered behind the floating glass
/// quick-reply dock so scrolled reader copy glides smoothly beneath it.
struct ReaderQuickReplyBottomFade: View {
    @Environment(\.brevTheme) private var theme
    #if os(macOS)
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    private static let fadeHeight = BrevSpacing.md
    #else
    private static let fadeHeight = BrevSpacing.xl
    #endif

    var body: some View {
        Group {
            #if os(macOS)
            if reduceTransparency {
                theme.bgPrimary.color
            } else {
                // Blur-only backdrop stays luminance-neutral over translucent
                // panes and bright backdrops instead of painting a dark scrim.
                MailWindowScrollEdgeBlur(fade: .top)
            }
            #else
            // The iPhone reader folds the dock away. Its empty footer must not
            // leave a lone band of fade across the message.
            GeometryReader { proxy in
                // The text is gone where the dock starts, so none of it shows between the glass controls.
                LinearGradient(
                    stops: [
                        .init(color: Color.clear, location: 0),
                        .init(
                            color: theme.bgPrimary.color.opacity(0.95),
                            location: min(1, Self.fadeHeight / max(1, proxy.size.height))
                        )
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .opacity(proxy.size.height > Self.fadeHeight + 1 ? 1 : 0)
            }
            #endif
        }
        .padding(.top, -Self.fadeHeight)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Lives above the split view so switching displays keeps the current reply.
/// A different account or message must never inherit the previous recipient's text.
@MainActor
@Observable
final class ReaderReplyDraft {
    /// Typed quick-reply text to save as a draft, for example because the main
    /// window is closing or Brev is quitting.
    struct UnsavedReply {
        let target: MailRootReplyTarget
        /// The account the bar would have sent from, when the bar knew it.
        let accountID: String?
        let text: String
        /// The draft to write: the one this reply saved before, or a new one.
        var draftID: String
        /// The server copy of that saved draft, which the save must replace.
        var remoteID: String?
    }

    /// The reply whose send is under way, if any.
    private(set) var deliveringDraftID: String?
    /// Set once the window's replies were handed out for saving; no reply may
    /// send after that, so an undo-send countdown ends in Drafts, not Sent.
    @ObservationIgnored private(set) var isTornDown = false

    /// Whether a quick reply is being sent.
    var isDelivering: Bool {
        deliveringDraftID != nil
    }

    private var drafts: [String: String] = [:]
    /// Keep the sending address that was visible when typing began, even if
    /// a subsequent account refresh adds or removes an alias.
    @ObservationIgnored private var targets: [String: (reply: MailRootReplyTarget, accountID: String?)] = [:]
    @ObservationIgnored private var savedDrafts: [String: QuickReplySavedDraft] = [:]
    /// Saved drafts whose text moved to the full composer, by the
    /// `composePresentationID` of that composer.
    @ObservationIgnored private var movedDrafts: [Int: MovedDraft] = [:]
    /// The latest draft save per reply, so the next save or send waits for it.
    @ObservationIgnored private var draftSaves: [String: Task<Void, Never>] = [:]

    private struct MovedDraft {
        let draft: QuickReplySavedDraft
        let target: MailRootReplyTarget
        let accountID: String?
        /// The text the composer got.
        let text: String
        /// A save of the draft that was still running when its text moved.
        let save: Task<Void, Never>?
    }

    private struct Conversation: Hashable {
        let owner: MailSourceID?
        let threadID: String
    }

    private var threadDrafts: [Conversation: MailRootReplyTarget] = [:]

    /// A newly discovered member must not move an in-progress conversation reply.
    func pinnedHeader(for anchor: MessageHeader, owner: MailSourceID?) -> MessageHeader? {
        threadDrafts[Conversation(owner: owner, threadID: anchor.threadID)]?.header
    }

    func resolvingSender(for reply: MailRootReplyTarget, with senders: QuickReplySenders) -> MailRootReplyTarget {
        if let pinned = targets[reply.draftID] { return pinned.reply }
        var resolved = reply
        resolved.senderAlias = ComposeSenderIdentity.replyAlias(
            for: reply.header, mailboxEmail: reply.senderEmail, senders: senders
        )
        return resolved
    }

    /// The text typed for `reply`.
    /// - Parameter accountID: The account the bar sends from, kept so the text
    ///   can be saved there if the window closes before it is sent.
    func binding(
        to reply: MailRootReplyTarget,
        isConversation: Bool,
        accountID: String? = nil
    ) -> Binding<String> {
        let key = reply.draftID
        let conversation = Conversation(owner: reply.routing.quotedMessageSourceID, threadID: reply.header.threadID)
        return Binding(
            get: { self.drafts[key] ?? "" },
            set: { value in
                if value.isEmpty {
                    self.targets[key] = nil
                } else if self.targets[key] == nil {
                    self.targets[key] = (reply, accountID)
                }
                self.drafts[key] = value.isEmpty ? nil : value
                // Text typed after this is a new reply. The cleared one stays in Drafts.
                if Self.isBlank(value) { self.savedDrafts[key] = nil }
                if !value.isEmpty, isConversation {
                    self.threadDrafts[conversation] = reply
                } else if value.isEmpty, self.threadDrafts[conversation]?.draftID == key {
                    self.threadDrafts[conversation] = nil
                }
            }
        )
    }

    /// Marks `key`'s send as under way. Returns `false` when another send is
    /// running or the window was torn down, so the caller must not send.
    func beginDelivery(of key: String) -> Bool {
        guard !isTornDown, deliveringDraftID == nil else { return false }
        deliveringDraftID = key
        return true
    }

    /// Ends the send `beginDelivery(of:)` started.
    func endDelivery() {
        deliveringDraftID = nil
    }

    /// Call when `key`'s reply opens in the full composer. That composer saves
    /// a draft of its own, and the reply's saved draft stays in Drafts until
    /// then, see `discardMovedDraft`. Without text nothing replaces the saved
    /// draft, so the reply just lets go of it.
    /// - Parameters:
    ///   - text: The text the composer got.
    ///   - presentationID: The composer's `composePresentationID`.
    func moveSavedDraft(for key: String, text: String, toComposer presentationID: Int) {
        guard let draft = savedDrafts.removeValue(forKey: key), let target = targets[key], !Self.isBlank(text) else { return }
        movedDrafts[presentationID] = MovedDraft(
            draft: draft, target: target.reply, accountID: target.accountID, text: text, save: draftSaves[key]
        )
    }

    /// Deletes the saved draft whose text moved to a composer, now that the
    /// composer saved its own copy, sent it or deleted it. The draft stays when
    /// it was edited elsewhere, waits to be sent, is open in another composer or
    /// holds more text than the composer got. If deleting it fails, the
    /// composer's next save tries again.
    /// - Parameters:
    ///   - presentationID: The composer's `composePresentationID`.
    ///   - tracker: Tracks the deletion, so leaving Brev waits for it (bounded).
    ///   - store: Where a reply's draft is kept.
    func discardMovedDraft(
        ofComposer presentationID: Int,
        tracker: ComposeDismissalSaveTracker,
        store: @escaping @MainActor (MailRootReplyTarget, String?) throws -> QuickReplyDraftStore
    ) {
        guard let moved = movedDrafts.removeValue(forKey: presentationID) else { return }
        tracker.track { [self] in
            await moved.save?.value
            do {
                let store = try store(moved.target, moved.accountID)
                guard let copy = try await moved.draft.unchangedCopy(in: store),
                      Self.trimmed(copy.text).count <= Self.trimmed(moved.text).count else { return }
                try await store.discard(copy.draft)
            } catch {
                movedDrafts[presentationID] = moved
            }
        }
    }

    private static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isBlank(_ text: String) -> Bool {
        trimmed(text).isEmpty
    }

    /// Forgets the draft recorded for `key`, after its send succeeded.
    func forgetSavedDraft(for key: String) {
        savedDrafts[key] = nil
    }

    /// The draft identity a send of `key` saves under. A reply already in
    /// Drafts reuses that draft, so the save replaces it and the successful send
    /// removes it. A draft edited elsewhere is left alone and gets no new text.
    /// - Parameters:
    ///   - store: Where the reply's draft is kept.
    ///   - newDraftID: Makes the ID for a reply that needs a new draft.
    func draftIdentityForSend(
        of key: String,
        in store: QuickReplyDraftStore,
        newDraftID: @MainActor () -> String = { UUID().uuidString }
    ) async -> (id: String, remoteID: String?) {
        let saved = savedDrafts[key] ?? QuickReplySavedDraft(id: newDraftID())
        savedDrafts[key] = saved
        return await saved.identityForSave(in: store, newDraftID: newDraftID)
    }

    /// Saves the draft a send of `key` starts from, so a send that fails leaves
    /// one draft that the next save or send updates.
    /// - Parameters:
    ///   - draft: The draft, under the identity from `draftIdentityForSend`.
    ///   - text: The reply text in `draft`.
    ///   - store: Where the reply's draft is kept.
    ///   - newDraftID: Makes the ID for a draft the server no longer has.
    ///   - renamed: The same reply under another draft ID, without a server copy.
    /// - Returns: The draft to send. Its ID differs from `draft` when the server no longer had that one.
    func saveForSend(
        _ draft: Draft, text: String, for key: String, in store: QuickReplyDraftStore,
        newDraftID: @MainActor () -> String = { UUID().uuidString },
        renamed: @MainActor (String) throws -> Draft
    ) async throws -> Draft {
        let saved = savedDrafts[key] ?? QuickReplySavedDraft(id: draft.id)
        savedDrafts[key] = saved
        return try await saved.save(draft, text: text, in: store, newDraftID: newDraftID, renamed: renamed)
    }

    /// Hands out every typed reply not yet in Drafts, once, and stops any
    /// later send. A reply whose send is under way is left to that send.
    /// - Parameter newDraftID: Makes the ID for a reply not saved before.
    func takeRepliesForTeardown(newDraftID: () -> String = { UUID().uuidString }) -> [UnsavedReply] {
        isTornDown = true
        return takeUnsavedReplies(newDraftID: newDraftID)
    }

    /// Saves every typed reply not yet in Drafts. A reply whose save fails
    /// counts as unsaved again, so the next call writes it once more. Saves of
    /// the same reply run one after another and share one draft, unless the user
    /// edited that draft elsewhere: the reply then gets a new one.
    /// - Parameters:
    ///   - isTeardown: The window is closing or Brev is quitting, so no reply
    ///     may send after this.
    ///   - tracker: Tracks the saves, so quitting waits for them (bounded).
    ///   - newDraftID: Makes the ID for a reply that needs a new draft.
    ///   - store: Where a reply's draft is kept.
    ///   - makeDraft: Makes the draft to write for a reply.
    func saveUnsavedReplies(
        isTeardown: Bool,
        tracker: ComposeDismissalSaveTracker,
        newDraftID: @escaping @MainActor () -> String = { UUID().uuidString },
        store: @escaping @MainActor (MailRootReplyTarget, String?) throws -> QuickReplyDraftStore,
        makeDraft: @escaping @MainActor (UnsavedReply) throws -> Draft
    ) {
        let replies = isTeardown
            ? takeRepliesForTeardown(newDraftID: newDraftID)
            : takeUnsavedReplies(newDraftID: newDraftID)
        for reply in replies {
            let key = reply.target.draftID
            guard let saved = savedDrafts[key] else { continue }
            let earlierSave = draftSaves[key]
            draftSaves[key] = tracker.track {
                await earlierSave?.value
                var reply = reply
                do {
                    let store = try store(reply.target, reply.accountID)
                    (reply.draftID, reply.remoteID) = await saved.identityForSave(in: store, newDraftID: newDraftID)
                    _ = try await saved.save(makeDraft(reply), text: reply.text, in: store, newDraftID: newDraftID) { id in
                        (reply.draftID, reply.remoteID) = (id, nil)
                        return try makeDraft(reply)
                    }
                } catch {
                    saved.text = nil
                }
            }
        }
    }

    /// Waits for `key`'s draft save, so a send reuses the server copy it made.
    func waitForDraftSave(of key: String) async {
        await draftSaves[key]?.value
    }

    private func takeUnsavedReplies(newDraftID: () -> String) -> [UnsavedReply] {
        var replies: [UnsavedReply] = []
        for (key, text) in drafts.sorted(by: { $0.key < $1.key }) {
            guard key != deliveringDraftID,
                  let target = targets[key],
                  !Self.isBlank(text),
                  savedDrafts[key]?.text != text else { continue }
            let saved = savedDrafts[key] ?? QuickReplySavedDraft(id: newDraftID())
            saved.text = text
            savedDrafts[key] = saved
            replies.append(UnsavedReply(
                target: target.reply, accountID: target.accountID, text: text, draftID: saved.id
            ))
        }
        return replies
    }
}

/// Tracks the active quick-reply delivery generation without triggering SwiftUI
/// view invalidations when stepping between messages (#269).
@MainActor
final class ReaderQuickReplyDeliveryTracker {
    private(set) var generation = 0

    /// Advances the active generation so any earlier in-flight delivery ignores
    /// UI state updates after a target switch or cancellation.
    @discardableResult
    func advance() -> Int {
        generation &+= 1
        return generation
    }

    /// Returns `true` while `generation` still owns the bar's transient status.
    func matches(_ generation: Int) -> Bool {
        self.generation == generation
    }
}

struct ReaderQuickReplyBar: View {
    private enum Status: Equatable {
        case sent
        case failed
        /// Leaving Brev stopped the undo-send countdown.
        case stoppedInBackground
    }

    let targetID: MessageHeader.ID?
    let recipientName: String
    let fromAddress: String?
    let accountCategory: BrevCategoryColor?
    let onSend: (String) async -> Bool
    let onExpand: (String) -> Void
    let isDisabled: Bool
    /// Set by the pushed iPhone reader, which shows the field on request; nil always shows it.
    let disclosure: ReaderQuickReplyDisclosure?

    @Environment(\.brevTheme) private var theme
    #if os(iOS)
    /// Scales the send glyph with Dynamic Type; the 44 pt target holds it.
    @ScaledMetric(relativeTo: .body) private var sendGlyphSize: CGFloat = 17
    @Environment(\.unfoldedMailEditor) private var unfoldedEditor
    @Environment(\.isStackedMailReader) private var isStackedMailReader
    @Environment(\.isBehindWorkspaceDrawer) private var hiddenByDrawer
    @FocusState private var isReplyFocused: Bool
    /// The field was asked for, or lost the keyboard, while the bar was disabled.
    @State private var waitsForFocus = false
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #endif
    /// What the last failed send said; nil shows the general text. A plain binding: the
    /// mail root keeps it as state it never reads, so nothing else brings a new value here.
    @Binding private var failureMessage: String?
    @StableBinding private var draftText: String
    @State private var isSending = false
    @Environment(\.brevWorkspace) private var workspace
    @State private var remainingSeconds: Int?
    @State private var pendingSendText: String?
    @State private var sendTask: Task<Void, Never>?
    @State private var status: Status?
    @State private var deliveryTracker = ReaderQuickReplyDeliveryTracker()

    init(
        targetID: MessageHeader.ID? = nil,
        recipientName: String,
        fromAddress: String? = nil,
        accountCategory: BrevCategoryColor? = nil,
        onSend: @escaping (String) async -> Bool,
        onExpand: @escaping (String) -> Void,
        isDisabled: Bool,
        disclosure: ReaderQuickReplyDisclosure? = nil,
        failureMessage: Binding<String?> = .constant(nil),
        draft: Binding<String> = .constant("")
    ) {
        self.targetID = targetID
        self.recipientName = recipientName
        self.fromAddress = fromAddress
        self.accountCategory = accountCategory
        self.onSend = onSend
        self.onExpand = onExpand
        self.isDisabled = isDisabled
        self.disclosure = disclosure
        _failureMessage = failureMessage
        _draftText = StableBinding(draft)
    }

    private var failureText: String {
        failureMessage ?? String(localized: "Couldn't send reply.", bundle: .module)
    }

    private static var isTouchPlatform: Bool {
        #if os(iOS)
        true
        #else
        false
        #endif
    }

    /// The height of the field and of Send beside it.
    private static let sendButtonSize: CGFloat = ReaderQuickReplyLayoutPolicy.sendButtonSize(
        isTouchPlatform: isTouchPlatform
    )

    private static let inputCornerRadius = ReaderQuickReplyLayoutPolicy.inputCornerRadius(
        isTouchPlatform: isTouchPlatform
    )

    /// Inline Open in Composer button target: 44 pt on iOS, compact on macOS.
    private static let auxiliaryButtonSize: CGFloat = ReaderQuickReplyLayoutPolicy.auxiliaryButtonSize(
        isTouchPlatform: isTouchPlatform
    )

    /// Undo Send countdown button target: 44 pt on iOS, 32 pt on macOS.
    private static let undoButtonSize: CGFloat = ReaderQuickReplyLayoutPolicy.undoButtonSize(
        isTouchPlatform: isTouchPlatform
    )

    private static let expandGlyphSize: CGFloat = {
        #if os(iOS)
        15
        #else
        12
        #endif
    }()

    private static let fieldVerticalPadding: CGFloat = {
        #if os(iOS)
        11
        #else
        9
        #endif
    }()

    private static let expandInsetPadding: CGFloat = {
        #if os(iOS)
        0
        #else
        4
        #endif
    }()

    #if os(iOS)
    /// Half an unfolded Duo or an iPhone on its side leaves little room above the keyboard.
    private var hasShortReader: Bool {
        isStackedMailReader || (disclosure != nil && verticalSizeClass == .compact)
    }
    #endif

    private var canSend: Bool {
        ReaderQuickReplyLayoutPolicy.canSend(
            draftText: draftText,
            isDisabled: isDisabled,
            isSending: isSending
        )
    }

    /// Whether the sender, the field and Send are on screen, see `ReaderQuickReplyDisclosure`.
    private var showsField: Bool {
        ReaderQuickReplyDisclosurePolicy.showsField(
            isOnDemand: disclosure != nil,
            isOpen: disclosure?.isOpen == true,
            hasDraft: !draftText.isEmpty,
            isSending: isSending,
            needsAttention: status == .failed || status == .stoppedInBackground
        )
    }

    /// Hands the reply to the full composer, which then owns the text and the keyboard.
    private func expand() {
        #if os(iOS)
        if disclosure != nil { isReplyFocused = false }
        #endif
        onExpand(draftText)
        disclosure?.close()
    }

    @ViewBuilder
    private var quickReplyField: some View {
        let placeholder = String(localized: "Reply to \(recipientName)…", bundle: .module)
        // The system placeholder colour fails contrast on the glass field
        // surface on both macOS and iOS; use the theme's secondary text.
        #if os(macOS)
        // A growing field wraps its own prompt, so a long name in a narrow
        // reader made the empty bar two lines tall. This prompt is cut instead.
        TextField(placeholder, text: $draftText, prompt: Text(verbatim: ""), axis: .vertical)
            .accessibilityLabel(placeholder)
            .overlay(alignment: .leading) {
                if draftText.isEmpty {
                    Text(placeholder)
                        .foregroundStyle(theme.textSecondary.color)
                        .lineLimit(1)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
        #else
        TextField(
            placeholder,
            text: $draftText,
            prompt: Text(placeholder).foregroundStyle(theme.textSecondary.color),
            axis: .vertical
        )
        .accessibilityLabel(placeholder)
        .focused($isReplyFocused)
        .onChange(of: hiddenByDrawer) { _, hidden in
            if hidden { isReplyFocused = false }
        }
        .onChange(of: isReplyFocused) { _, focused in
            if focused {
                unfoldedEditor?.wrappedValue = .reply
            } else {
                if unfoldedEditor?.wrappedValue == .reply { unfoldedEditor?.wrappedValue = nil }
                if isDisabled, disclosure?.isOpen == true {
                    // A refresh took the keyboard, so the user did not leave the field.
                    waitsForFocus = true
                } else if ReaderQuickReplyDisclosurePolicy.closesWhenFocusLeaves(
                    hasDraft: !draftText.isEmpty, isSending: isSending
                ) {
                    disclosure?.close()
                }
            }
        }
        .onAppear(perform: focusRequestedField)
        .onDisappear {
            if unfoldedEditor?.wrappedValue == .reply { unfoldedEditor?.wrappedValue = nil }
        }
        #endif
    }

    @ViewBuilder
    private var statusPill: some View {
        if let remainingSeconds {
            HStack(spacing: BrevSpacing.sm) {
                Text(String(localized: "Sending in \(remainingSeconds)s…", bundle: .module))
                    .brevFont(.caption)
                    .foregroundStyle(theme.textPrimary.color)
                Button(action: cancelSend) {
                    Text(String(localized: "Undo", bundle: .module))
                        .brevFont(.caption)
                        .fontWeight(.semibold)
                        .foregroundStyle(theme.accent.color)
                        .frame(minWidth: Self.undoButtonSize, minHeight: Self.undoButtonSize)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, BrevSpacing.md)
            .padding(.vertical, BrevSpacing.xxs)
            .brevGlassCapsule(interactive: true)
        } else if isSending {
            HStack(spacing: BrevSpacing.xs) {
                ProgressView()
                    .controlSize(.small)
                Text("Sending", bundle: .module)
                    .brevFont(.caption)
                    .foregroundStyle(theme.textSecondary.color)
            }
            .padding(.horizontal, BrevSpacing.md)
            .padding(.vertical, BrevSpacing.xs)
            .brevGlassCapsule()
        } else if status == .sent {
            HStack(spacing: BrevSpacing.xs) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(theme.success.color)
                    .accessibilityHidden(true)
                Text("Sent", bundle: .module)
                    .brevFont(.caption)
                    .foregroundStyle(theme.textPrimary.color)
            }
            .padding(.horizontal, BrevSpacing.md)
            .padding(.vertical, BrevSpacing.xs)
            .brevGlassCapsule()
        } else if status == .failed {
            HStack(spacing: BrevSpacing.xs) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(theme.danger.color)
                    .accessibilityHidden(true)
                Text(failureText)
                    .brevFont(.caption)
                    .foregroundStyle(theme.danger.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, BrevSpacing.md)
            .padding(.vertical, BrevSpacing.xs)
            // The account's explanation can take several lines.
            .brevGlassSurface(cornerRadius: Self.inputCornerRadius)
            .padding(.horizontal, BrevSpacing.md)
        } else if status == .stoppedInBackground {
            Text(ComposeDraftRecoveryNotice.sendStoppedInBackground.message)
                .brevFont(.caption)
                .foregroundStyle(theme.textPrimary.color)
                .padding(.horizontal, BrevSpacing.md)
                .padding(.vertical, BrevSpacing.xs)
                .brevGlassCapsule()
        }
    }

    private func senderButton(_ address: String) -> some View {
        Button(action: expand) {
            HStack(spacing: BrevSpacing.xs) {
                if let accountCategory {
                    Circle()
                        .fill(theme.categoryColor(accountCategory).color)
                        .frame(width: 8, height: 8)
                        .accessibilityHidden(true)
                }
                Text(String(localized: "From: \(address)", bundle: .module))
                    .brevFont(.caption)
                    .foregroundStyle(theme.textPrimary.color)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Image(systemName: "chevron.forward")
                    .font(.caption2)
                    .foregroundStyle(theme.textSecondary.color)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, BrevSpacing.md)
            .padding(.vertical, BrevSpacing.xs)
            .brevGlassCapsule(interactive: true)
            .frame(minHeight: Self.auxiliaryButtonSize)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(String(localized: "Expand reply to review the sender", bundle: .module))
        .accessibilityHint(String(localized: "Expand reply to review the sender", bundle: .module))
        .disabled(isDisabled || isSending)
        .padding(.horizontal, BrevSpacing.md)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The field with its Expand button, and Send beside it.
    private var replyDock: some View {
        BrevGlassContainer(spacing: BrevSpacing.sm) {
            HStack(alignment: .bottom, spacing: BrevSpacing.sm) {
                HStack(alignment: .bottom, spacing: BrevSpacing.xs) {
                    #if os(macOS)
                    Image(systemName: "arrowshape.turn.up.left")
                        .foregroundStyle(theme.textSecondary.color)
                        .frame(height: Self.sendButtonSize)
                        .padding(.leading, BrevSpacing.md)
                        .accessibilityHidden(true)
                    #endif
                    quickReplyField
                    #if os(macOS)
                    .brevFont(.body, desktopSize: 15)
                    .lineLimit(1 ... 5)
                    #else
                    .lineLimit(1 ... (hasShortReader && isReplyFocused ? 2 : 5))
                    #endif
                    .textFieldStyle(.plain)
                    .foregroundStyle(theme.textPrimary.color)
                    #if os(iOS)
                        // Return sends, as the keyboard's label says; longer replies
                        // use the expanded composer.
                        .submitLabel(.send)
                        .onSubmit(beginSend)
                    #endif
                        .padding(.leading, BrevSpacing.md)
                        .padding(.vertical, Self.fieldVerticalPadding)
                        .disabled(isDisabled || isSending)
                    #if os(macOS)
                        .focusEffectDisabled()
                    #endif

                    #if os(iOS)
                    if unfoldedEditor != nil || disclosure != nil, isReplyFocused {
                        Button { isReplyFocused = false } label: {
                            Image(systemName: "keyboard.chevron.compact.down")
                                .foregroundStyle(theme.textSecondary.color)
                                .frame(width: Self.auxiliaryButtonSize, height: Self.auxiliaryButtonSize)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(String(localized: "Done", bundle: .module))
                    }
                    #endif
                    Button(action: expand) {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: Self.expandGlyphSize, weight: .medium))
                            .foregroundStyle(theme.textSecondary.color)
                            .frame(width: Self.auxiliaryButtonSize, height: Self.auxiliaryButtonSize)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(String(localized: "Expand reply", bundle: .module))
                    .accessibilityLabel(String(localized: "Expand reply", bundle: .module))
                    .disabled(isDisabled || isSending)
                    .padding(.trailing, Self.expandInsetPadding)
                    .padding(.bottom, Self.expandInsetPadding)
                }
                .frame(minHeight: Self.sendButtonSize)
                .brevGlassSurface(cornerRadius: Self.inputCornerRadius, interactive: true)

                #if os(macOS)
                BrevButton("Send", systemImage: "paperplane.fill", bundle: .module, action: beginSend)
                    .accessibilityLabel(String(localized: "Send reply", bundle: .module))
                    .help(String(localized: "Send reply", bundle: .module))
                    .disabled(!canSend)
                    .keyboardShortcut(.return, modifiers: .command)
                    // As tall as the field.
                    .controlSize(.large)
                #else
                Button(action: beginSend) {
                    Image(systemName: "paperplane.fill")
                        .font(.system(size: sendGlyphSize, weight: .semibold))
                        .foregroundStyle(canSend ? theme.onAccent.color : theme.textTertiary.color)
                        // As tall as the field. The glass button styles add a margin around this.
                        .frame(width: Self.sendButtonSize, height: Self.sendButtonSize)
                        .background { if canSend { Circle().fill(theme.accent.color) } }
                        .brevGlassCapsule(interactive: true)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "Send reply", bundle: .module))
                .disabled(!canSend)
                #endif
            }
        }
        .padding(.horizontal, BrevSpacing.md)
        .padding(.top, fromAddress == nil ? BrevSpacing.sm : 0)
        .padding(.bottom, BrevSpacing.sm)
    }

    var body: some View {
        VStack(alignment: .center, spacing: BrevSpacing.xs) {
            statusPill
                .padding(.bottom, showsField ? 0 : BrevSpacing.sm)
            if showsField {
                if let fromAddress {
                    senderButton(fromAddress)
                }
                replyDock
            }
        }
        #if os(iOS)
        .animation(reduceMotion || disclosure == nil ? nil : .snappy(duration: 0.2), value: showsField)
        // Reply was tapped again while the field was already open.
        .onChange(of: disclosure?.focusRequest) { _, _ in focusRequestedField() }
        .onChange(of: isDisabled) { _, disabled in
            guard !disabled, waitsForFocus else { return }
            waitsForFocus = false
            focusRequestedField()
        }
        // Countdown, "Sent" and failure are otherwise silent for VoiceOver.
        .onChange(of: status) { _, newStatus in
            switch newStatus {
            case .sent:
                disclosure?.close()
                announce(String(localized: "Sent", bundle: .module))
            case .failed:
                announce(failureText)
            case .stoppedInBackground:
                announce(ComposeDraftRecoveryNotice.sendStoppedInBackground.message)
            case nil:
                break
            }
        }
        // iOS may end Brev in the background, so a countdown never sends there.
        // The reply stays in the field, and the mail root saves it as a draft.
        .onChange(of: scenePhase) { _, phase in
            guard phase == .background, remainingSeconds != nil else { return }
            cancelSend()
            status = .stoppedInBackground
        }
        .onChange(of: remainingSeconds != nil) { _, isCountingDown in
            if isCountingDown { announce(String(localized: "Sending", bundle: .module)) }
        }
        #endif
        .onChange(of: targetID) { _, _ in
            resetTransientStateForTargetChange()
        }
        .onChange(of: isSending) { _, sending in
            workspace?.route.isEditing = sending
        }
        .onDisappear {
            if isSending { workspace?.route.isEditing = false }
            if remainingSeconds != nil {
                sendTask?.cancel()
            }
        }
    }

    /// Resets transient send/status chrome when stepping to another message
    /// without destroying and reconstructing the bar's view subtree (#269).
    private func resetTransientStateForTargetChange() {
        deliveryTracker.advance()
        if remainingSeconds != nil {
            sendTask?.cancel()
            remainingSeconds = nil
        }
        if sendTask != nil { sendTask = nil }
        if isSending {
            workspace?.route.isEditing = false
            isSending = false
        }
        if pendingSendText != nil { pendingSendText = nil }
        if status != nil { status = nil }
    }

    #if os(iOS)
    /// Gives the requested field the keyboard. A disabled field can't take it,
    /// for example while an earlier reply is still being sent, so it waits.
    private func focusRequestedField() {
        guard disclosure?.isOpen == true else { return }
        if isDisabled {
            waitsForFocus = true
        } else {
            isReplyFocused = true
        }
    }

    private func announce(_ text: String) {
        AccessibilityNotification.Announcement(text).post()
    }
    #endif

    private func beginSend() {
        let text = draftText
        guard !isDisabled,
              !isSending,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let send = onSend
        let draft = $draftText
        let generation = deliveryTracker.advance()
        status = nil
        failureMessage = nil
        pendingSendText = text
        isSending = true

        let delaySeconds = ComposeUndoSendPolicy.delaySeconds()
        guard delaySeconds > 0 else {
            sendTask = Task { await deliver(text, draft: draft, generation: generation, using: send) }
            return
        }

        sendTask = Task {
            for remaining in ComposeUndoSendPolicy.countdownValues(for: delaySeconds) {
                guard !Task.isCancelled, deliveryTracker.matches(generation) else { return }
                remainingSeconds = remaining
                do {
                    try await Task.sleep(nanoseconds: 1_000_000_000)
                } catch {
                    return
                }
            }
            guard !Task.isCancelled, deliveryTracker.matches(generation) else { return }
            remainingSeconds = nil
            await deliver(text, draft: draft, generation: generation, using: send)
        }
    }

    private func cancelSend() {
        deliveryTracker.advance()
        sendTask?.cancel()
        sendTask = nil
        remainingSeconds = nil
        isSending = false
        if let pendingSendText {
            draftText = pendingSendText
        }
        pendingSendText = nil
        status = nil
    }

    private func deliver(
        _ text: String,
        draft: Binding<String>,
        generation: Int,
        using send: @escaping (String) async -> Bool
    ) async {
        let sent = await send(text)
        if sent, draft.wrappedValue == text {
            draft.wrappedValue = ""
        }
        guard deliveryTracker.matches(generation) else { return }
        sendTask = nil
        remainingSeconds = nil
        isSending = false
        pendingSendText = nil
        if sent {
            failureMessage = nil
            status = .sent
            Task {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                if deliveryTracker.matches(generation), status == .sent {
                    status = nil
                }
            }
        } else {
            status = .failed
        }
    }
}
