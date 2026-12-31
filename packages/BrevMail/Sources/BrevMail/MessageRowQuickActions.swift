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

/// A one-click triage action on a hovered macOS message row.
enum MessageRowQuickAction: Hashable, CaseIterable {
    case archive
    case delete
    case toggleFlag
    case toggleRead

    /// The context-menu wording for this action on `header`.
    func title(for header: MessageHeader) -> String {
        switch self {
        case .archive: String(localized: "Archive", bundle: .module)
        case .delete: String(localized: "Delete", bundle: .module)
        case .toggleFlag: MessageCommandPresentation.flagToggleTitle(for: header)
        case .toggleRead: MessageCommandPresentation.readToggleTitle(for: header)
        }
    }

    /// The SF Symbol the row's swipe and context-menu actions use.
    func symbolName(for header: MessageHeader) -> String {
        switch self {
        case .archive: "archivebox"
        case .delete: "trash"
        case .toggleFlag: MessageCommandPresentation.flagToggleSymbolName(for: header)
        case .toggleRead: header.isRead ? "envelope.badge" : "envelope.open"
        }
    }
}

/// The quick-triage actions a list hands one row, and the handler that runs
/// them through the list's own archive, delete, flag and read paths.
struct MessageRowQuickActions {
    let actions: [MessageRowQuickAction]
    /// False while a list mutation blocks row actions.
    let isEnabled: Bool
    let perform: (MessageRowQuickAction) -> Void
    /// Shows the bar without a pointer, for snapshots only.
    var showsWithoutHover = false

    /// The actions a row offers. Archive needs the account's archive folder,
    /// which `MailArchiveFolderPolicy` resolves from backend capabilities.
    static func available(canArchive: Bool) -> [MessageRowQuickAction] {
        canArchive ? [.archive, .delete, .toggleFlag, .toggleRead] : [.delete, .toggleFlag, .toggleRead]
    }

    /// Archive needs the archive folder, and a row already in it has nowhere to go.
    static func canArchive(folderID: Folder.ID, archiveFolderID: Folder.ID?) -> Bool {
        guard let archiveFolderID else { return false }
        return folderID != archiveFolderID
    }

    /// The bar belongs to a hovered row; selection mode has its own checkboxes.
    static func showsBar(isHovered: Bool, isInSelectionMode: Bool, hasActions: Bool) -> Bool {
        isHovered && !isInSelectionMode && hasActions
    }

    /// A click must not act while rows slide under a resting pointer.
    static func canTrigger(isEnabled: Bool, isLiveScrolling: Bool) -> Bool {
        isEnabled && !isLiveScrolling
    }
}

#if os(macOS)
/// Which quick-action bar the pointer rests on. A row's double-click opens a
/// window through a `simultaneousGesture` on the whole row, which also sees
/// clicks on the bar's buttons; the row handlers ask this before opening.
/// Not observable, so pointer motion never re-renders a row.
@MainActor
final class MessageRowQuickActionPointer {
    static let shared = MessageRowQuickActionPointer()

    private var barUnderPointer: AnyHashable?

    /// False while the pointer is on a quick-action bar.
    var allowsRowDoubleClick: Bool {
        barUnderPointer == nil
    }

    func pointerEntered(bar: AnyHashable) {
        barUnderPointer = bar
    }

    /// Also called when a bar disappears, so a removed row cannot leave
    /// double-click blocked. Only the bar under the pointer clears it.
    func pointerLeft(bar: AnyHashable) {
        if barUnderPointer == bar { barUnderPointer = nil }
    }
}

/// Compact action buttons laid over the row's trailing date and metadata, so
/// row text never moves. Only this leaf reads the hover flag; pointer motion
/// does not re-evaluate the row body.
struct MessageRowQuickActionsBar: View {
    @Environment(\.brevTheme) private var theme
    let hoverState: MessageListRowHoverState
    let quickActions: MessageRowQuickActions
    let header: MessageHeader
    let isInSelectionMode: Bool
    /// The row's current fill under the bar: hover or selection. May be
    /// translucent, so the bar paints it over the list surface.
    let backing: Color
    let foreground: Color
    var controlSide: CGFloat = 20
    /// Distance from the row's top edge.
    var topInset: CGFloat = 0

    var body: some View {
        if MessageRowQuickActions.showsBar(
            isHovered: hoverState.isHovered || quickActions.showsWithoutHover,
            isInSelectionMode: isInSelectionMode,
            hasActions: !quickActions.actions.isEmpty
        ) {
            HStack(spacing: BrevSpacing.xxs) {
                ForEach(quickActions.actions, id: \.self) { action in
                    button(for: action)
                }
            }
            .padding(BrevSpacing.xxs)
            .background {
                // Some themes tint a selected row with a see-through colour. The
                // opaque list surface underneath keeps the date from showing.
                RoundedRectangle(cornerRadius: BrevRadius.md, style: .continuous)
                    .fill(theme.bgPrimary.color)
                    .overlay {
                        RoundedRectangle(cornerRadius: BrevRadius.md, style: .continuous)
                            .fill(backing)
                    }
                    .overlay {
                        RoundedRectangle(cornerRadius: BrevRadius.md, style: .continuous)
                            .strokeBorder(theme.border.color, lineWidth: 0.5)
                    }
            }
            .disabled(!quickActions.isEnabled)
            .onHover { inside in
                if inside {
                    MessageRowQuickActionPointer.shared.pointerEntered(bar: header.id)
                } else {
                    MessageRowQuickActionPointer.shared.pointerLeft(bar: header.id)
                }
            }
            .onDisappear { MessageRowQuickActionPointer.shared.pointerLeft(bar: header.id) }
            // The row exposes the same actions as named accessibility actions,
            // which do not depend on hover; hiding the bar avoids duplicates.
            .accessibilityHidden(true)
            .padding(.top, topInset)
            .padding(.trailing, BrevSpacing.md)
        }
    }

    private func button(for action: MessageRowQuickAction) -> some View {
        let title = action.title(for: header)
        return Button {
            guard MessageRowQuickActions.canTrigger(
                isEnabled: quickActions.isEnabled,
                isLiveScrolling: MailLiveScrollMonitor.shared.isLiveScrolling
            ) else { return }
            quickActions.perform(action)
        } label: {
            Image(systemName: action.symbolName(for: header))
                .font(.system(size: controlSide * 0.6, weight: .medium))
                // Dim only the glyphs: the backing must keep covering the date.
                .foregroundStyle(foreground.opacity(quickActions.isEnabled ? 1 : 0.5))
                .frame(width: controlSide + 2, height: controlSide)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
    }
}
#endif

extension View {
    /// Exposes a row's quick-triage actions to VoiceOver and other assistive
    /// tools as named actions, independent of pointer hover. Always attached:
    /// branching on `isEnabled`, which flips around every mutation, would
    /// change every row's identity and reset its state and VoiceOver focus.
    func messageRowQuickActionAccessibility(_ quickActions: MessageRowQuickActions?, header: MessageHeader) -> some View {
        accessibilityActions {
            if let quickActions, quickActions.isEnabled {
                ForEach(quickActions.actions, id: \.self) { action in
                    Button(action.title(for: header)) { quickActions.perform(action) }
                }
            }
        }
    }
}
