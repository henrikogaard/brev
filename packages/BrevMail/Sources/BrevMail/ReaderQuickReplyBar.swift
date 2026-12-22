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
import SwiftUI

enum ReaderQuickReplyLayoutPolicy {
    /// Continuous corner radius for the expanding quick-reply glass capsule.
    static let inputCornerRadius: CGFloat = 20

    /// Diameter of the circular send button: 44 pt on iOS, 34 pt on macOS.
    static func sendButtonSize(isTouchPlatform: Bool) -> CGFloat {
        isTouchPlatform ? 44 : 34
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
            LinearGradient(
                colors: [
                    Color.clear,
                    theme.bgPrimary.color.opacity(0.85)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            #endif
        }
        .padding(.top, -BrevSpacing.md)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Lives above the split view so switching displays keeps the current reply.
/// A different account or message must never inherit the previous recipient’s text.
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
        /// The draft to write: a draft a failed send already saved, or a new one.
        let draftID: String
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
    /// Written while the bar renders, so not observed.
    @ObservationIgnored private var targets: [String: (reply: MailRootReplyTarget, accountID: String?)] = [:]
    /// `text` is what that draft holds; `nil` when its last save failed.
    @ObservationIgnored private var savedDrafts: [String: (id: String, remoteID: String?, text: String?)] = [:]
    /// The latest draft save per reply, so the next save or send waits for it.
    @ObservationIgnored private var draftSaves: [String: Task<Void, Never>] = [:]

    private struct Conversation: Hashable {
        let owner: MailSourceID?
        let threadID: String
    }

    private var threadDrafts: [Conversation: MailRootReplyTarget] = [:]

    /// A newly discovered member must not move an in-progress conversation reply.
    func pinnedHeader(for anchor: MessageHeader, owner: MailSourceID?) -> MessageHeader? {
        threadDrafts[Conversation(owner: owner, threadID: anchor.threadID)]?.header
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
        if let accountID {
            targets[key] = (reply, accountID)
        } else if targets[key] == nil {
            targets[key] = (reply, nil)
        }
        let conversation = Conversation(owner: reply.routing.quotedMessageSourceID, threadID: reply.header.threadID)
        return Binding(
            get: { self.drafts[key] ?? "" },
            set: { value in
                self.drafts[key] = value.isEmpty ? nil : value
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

    /// Hands over the draft saved for `key` once no save of it is running: its
    /// text moved to the full composer, which keeps a draft of its own.
    func releaseSavedDraft(for key: String) async -> (id: String, remoteID: String?)? {
        await waitForDraftSave(of: key)
        return savedDrafts.removeValue(forKey: key).map { ($0.id, $0.remoteID) }
    }

    /// Records the draft a send saved before it failed, so a later teardown
    /// updates that draft instead of adding a second one.
    /// - Parameter remoteID: The saved draft's server copy, so the update
    ///   replaces it on IMAP and Gmail instead of leaving it behind.
    func recordSavedDraft(id: String, remoteID: String?, text: String, for key: String) {
        savedDrafts[key] = (id, remoteID, text)
    }

    /// Forgets the draft recorded for `key`, after its send succeeded.
    func forgetSavedDraft(for key: String) {
        savedDrafts[key] = nil
    }

    /// The draft identity a send of `key` saves under. A resend after a failed
    /// send reuses the draft that send saved, so the save replaces it and the
    /// successful send removes it instead of leaving it in Drafts.
    /// - Parameter newDraftID: Makes the ID for a reply not saved before.
    func draftIdentityForSend(
        of key: String,
        newDraftID: () -> String = { UUID().uuidString }
    ) -> (id: String, remoteID: String?) {
        guard let saved = savedDrafts[key] else { return (newDraftID(), nil) }
        return (saved.id, saved.remoteID)
    }

    /// Hands out every typed reply not yet in Drafts, once, and stops any
    /// later send. A reply whose send is under way is left to that send.
    /// - Parameter newDraftID: Makes the ID for a reply not saved before.
    func takeRepliesForTeardown(newDraftID: () -> String = { UUID().uuidString }) -> [UnsavedReply] {
        isTornDown = true
        return takeUnsavedReplies(newDraftID: newDraftID)
    }

    /// Saves every typed reply not yet in Drafts. A reply whose save fails
    /// counts as unsaved again, so the next call writes it under the same draft
    /// ID. Saves of the same reply run one after another.
    /// - Parameters:
    ///   - isTeardown: The window is closing or Brev is quitting, so no reply
    ///     may send after this.
    ///   - tracker: Tracks the saves, so quitting waits for them (bounded).
    ///   - newDraftID: Makes the ID for a reply not saved before.
    ///   - save: Writes the reply and returns the saved draft.
    func saveUnsavedReplies(
        isTeardown: Bool,
        tracker: ComposeDismissalSaveTracker,
        newDraftID: () -> String = { UUID().uuidString },
        save: @escaping @MainActor (UnsavedReply) async throws -> Draft
    ) {
        let replies = isTeardown
            ? takeRepliesForTeardown(newDraftID: newDraftID)
            : takeUnsavedReplies(newDraftID: newDraftID)
        for reply in replies {
            let key = reply.target.draftID
            let earlierSave = draftSaves[key]
            draftSaves[key] = tracker.track { [self] in
                await earlierSave?.value
                var reply = reply
                reply.remoteID = savedDrafts[key]?.remoteID ?? reply.remoteID
                do {
                    let saved = try await save(reply)
                    recordSavedDraft(id: saved.id, remoteID: saved.remoteID, text: reply.text, for: key)
                } catch {
                    // Unsaved again. The ID stays, because the account may have
                    // kept a local copy under it before the server refused.
                    savedDrafts[key]?.text = nil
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
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  savedDrafts[key]?.text != text else { continue }
            let saved = savedDrafts[key]
            let draftID = saved?.id ?? newDraftID()
            savedDrafts[key] = (draftID, saved?.remoteID, text)
            replies.append(UnsavedReply(
                target: target.reply,
                accountID: target.accountID,
                text: text,
                draftID: draftID,
                remoteID: saved?.remoteID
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
    let onSend: (String) async -> Bool
    let onExpand: (String) -> Void
    let isDisabled: Bool

    @Environment(\.brevTheme) private var theme
    /// Scales the send glyph with Dynamic Type; 44 pt targets hold it on iOS.
    #if os(iOS)
    @ScaledMetric(relativeTo: .body) private var sendGlyphSize: CGFloat = 17
    @Environment(\.unfoldedMailEditor) private var unfoldedEditor
    @Environment(\.isStackedMailReader) private var isStackedMailReader
    @Environment(\.isBehindWorkspaceDrawer) private var hiddenByDrawer
    @FocusState private var isReplyFocused: Bool
    @Environment(\.scenePhase) private var scenePhase
    #else
    @ScaledMetric(relativeTo: .body) private var sendGlyphSize: CGFloat = 14
    #endif
    @Binding private var draftWasSaved: Bool
    @Binding private var draftText: String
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
        onSend: @escaping (String) async -> Bool,
        onExpand: @escaping (String) -> Void,
        isDisabled: Bool,
        draftWasSaved: Binding<Bool> = .constant(false),
        draft: Binding<String> = .constant("")
    ) {
        self.targetID = targetID
        self.recipientName = recipientName
        self.onSend = onSend
        self.onExpand = onExpand
        self.isDisabled = isDisabled
        _draftWasSaved = draftWasSaved
        _draftText = draft
    }

    private static var isTouchPlatform: Bool {
        #if os(iOS)
        true
        #else
        false
        #endif
    }

    /// Circular Send button diameter: 44 pt minimum target on iOS, 34 pt on macOS.
    private static let sendButtonSize: CGFloat = ReaderQuickReplyLayoutPolicy.sendButtonSize(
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
        8
        #endif
    }()

    private static let expandInsetPadding: CGFloat = {
        #if os(iOS)
        0
        #else
        3
        #endif
    }()

    private var canSend: Bool {
        ReaderQuickReplyLayoutPolicy.canSend(
            draftText: draftText,
            isDisabled: isDisabled,
            isSending: isSending
        )
    }

    @ViewBuilder
    private var quickReplyField: some View {
        let placeholder = String(localized: "Reply to \(recipientName)…", bundle: .module)
        // The system placeholder colour fails contrast on the glass field
        // surface on both macOS and iOS; use the theme's secondary text.
        TextField(
            placeholder,
            text: $draftText,
            prompt: Text(placeholder).foregroundStyle(theme.textSecondary.color),
            axis: .vertical
        )
        #if os(iOS)
        .focused($isReplyFocused)
        .onChange(of: hiddenByDrawer) { _, hidden in
            if hidden { isReplyFocused = false }
        }
        .onChange(of: isReplyFocused) { _, focused in
            if focused {
                unfoldedEditor?.wrappedValue = .reply
            } else if unfoldedEditor?.wrappedValue == .reply {
                unfoldedEditor?.wrappedValue = nil
            }
        }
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
                Text(draftWasSaved
                    ? String(localized: "Couldn't send. Your reply was saved as a draft.", bundle: .module)
                    : String(localized: "Couldn't send reply.", bundle: .module))
                    .brevFont(.caption)
                    .foregroundStyle(theme.danger.color)
            }
            .padding(.horizontal, BrevSpacing.md)
            .padding(.vertical, BrevSpacing.xs)
            .brevGlassCapsule()
        } else if status == .stoppedInBackground {
            Text(ComposeDraftRecoveryNotice.sendStoppedInBackground.message)
                .brevFont(.caption)
                .foregroundStyle(theme.textPrimary.color)
                .padding(.horizontal, BrevSpacing.md)
                .padding(.vertical, BrevSpacing.xs)
                .brevGlassCapsule()
        }
    }

    var body: some View {
        VStack(alignment: .center, spacing: BrevSpacing.xs) {
            statusPill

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
                        .lineLimit(1 ... (isStackedMailReader && isReplyFocused ? 2 : 5))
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
                        if unfoldedEditor != nil, isReplyFocused {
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
                        Button {
                            onExpand(draftText)
                        } label: {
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
                    .brevGlassSurface(
                        cornerRadius: Self.isTouchPlatform ? ReaderQuickReplyLayoutPolicy.inputCornerRadius : BrevRadius.lg,
                        interactive: true
                    )

                    Button(action: beginSend) {
                        Image(systemName: "paperplane.fill")
                            .font(.system(size: sendGlyphSize, weight: .semibold))
                            .foregroundStyle(canSend ? theme.onAccent.color : theme.textTertiary.color)
                            .frame(width: Self.sendButtonSize, height: Self.sendButtonSize)
                            .contentShape(Circle())
                    }
                    .buttonBorderShape(.circle)
                    .brevGlassButtonStyle(prominent: canSend, tint: theme.accent.color)
                    .accessibilityLabel(String(localized: "Send reply", bundle: .module))
                    .disabled(!canSend)
                    #if os(macOS)
                        .keyboardShortcut(.return, modifiers: .command)
                    #endif
                }
            }
            .padding(.horizontal, BrevSpacing.md)
            .padding(.vertical, BrevSpacing.sm)
        }
        #if os(iOS)
        // Countdown, "Sent" and failure are otherwise silent for VoiceOver.
        .onChange(of: status) { _, newStatus in
            switch newStatus {
            case .sent:
                announce(String(localized: "Sent", bundle: .module))
            case .failed:
                announce(draftWasSaved
                    ? String(localized: "Couldn't send. Your reply was saved as a draft.", bundle: .module)
                    : String(localized: "Couldn't send reply.", bundle: .module))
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
        draftWasSaved = false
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
            draftWasSaved = false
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
