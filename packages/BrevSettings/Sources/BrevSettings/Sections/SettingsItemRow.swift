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

import BrevDesign
import BrevThemes
import SwiftUI

/// One of the things the user has made, in a list of them: a rule, a template,
/// a signature. A press on it opens it. Everything else is in one menu at the
/// trailing end, so ten rows are not ten sets of arrows, Edit buttons and bins.
///
/// In a ``SettingsList`` that can be ordered, the menu gets Move Up and Move
/// Down by itself.
struct SettingsItemRow<Leading: View, Trailing: View, MenuItems: View>: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.settingsRowMoves) private var moves
    @State private var isConfirming = false
    #if os(macOS)
    @State private var isHovered = false
    #endif

    private let title: String
    private let detail: String
    private let needsAttention: Bool
    private let editTitle: String
    private let editSymbol: String
    private let onEdit: (() -> Void)?
    private let deleteTitle: String
    private let deleteQuestion: String?
    private let onDelete: (() -> Void)?
    private let leading: Leading
    private let trailing: Trailing
    private let menuItems: MenuItems

    /// Creates a row.
    /// - Parameters:
    ///   - title: The item's name.
    ///   - detail: What it does, on up to two lines under the name, or three on iPhone and iPad.
    ///   - needsAttention: The detail says why the item does not work.
    ///   - editTitle: "Edit…", or the word that fits an item that only opens.
    ///   - editSymbol: Goes with `editTitle`.
    ///   - onEdit: Opens the item. A press on the row and "Edit…" do this.
    ///   - deleteTitle: "Delete", or the word that fits better.
    ///   - deleteQuestion: Asked first, for something that takes work to make again.
    ///   - onDelete: Deletes the item.
    ///   - leading: The symbol column; nothing when every row would get the same symbol.
    ///   - trailing: The control before the menu, such as the item's switch.
    ///   - menuItems: Items of the menu after "Edit…".
    init(
        title: String,
        detail: String = "",
        needsAttention: Bool = false,
        editTitle: String = String(localized: "edit.action", defaultValue: "Edit…", bundle: .module),
        editSymbol: String = "pencil",
        onEdit: (() -> Void)? = nil,
        deleteTitle: String = String(localized: "Delete", bundle: .module),
        deleteQuestion: String? = nil,
        onDelete: (() -> Void)? = nil,
        @ViewBuilder leading: () -> Leading,
        @ViewBuilder trailing: () -> Trailing,
        @ViewBuilder menuItems: () -> MenuItems
    ) {
        self.title = title
        self.detail = detail
        self.needsAttention = needsAttention
        self.editTitle = editTitle
        self.editSymbol = editSymbol
        self.onEdit = onEdit
        self.deleteTitle = deleteTitle
        self.deleteQuestion = deleteQuestion
        self.onDelete = onDelete
        self.leading = leading()
        self.trailing = trailing()
        self.menuItems = menuItems()
    }

    var body: some View {
        content
        #if os(macOS)
        .settingsRowFill(theme.textPrimary.color.opacity(isHovered ? 0.05 : 0))
        .onHover { isHovered = $0 && onEdit != nil }
        #else
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if onDelete != nil {
                // Without the destructive role, which would take the row away
                // before the question is answered.
                Button(deleteTitle, systemImage: "trash", action: startDeleting)
                    .tint(theme.danger.color)
            }
        }
        #endif
        .settingsConfirmation(deleteQuestion, confirm: deleteTitle, isPresented: $isConfirming) { onDelete?() }
    }

    /// With very large text a switch and a menu would leave the name a few
    /// letters per line, so they go below it.
    @ViewBuilder
    private var content: some View {
        if typeSize.isAccessibilitySize, Trailing.self != EmptyView.self {
            VStack(alignment: .leading, spacing: 0) {
                opener
                HStack(spacing: BrevSpacing.sm) {
                    Spacer(minLength: 0)
                    trailing
                    actions
                }
            }
        } else {
            HStack(alignment: .center, spacing: BrevSpacing.sm) {
                opener
                trailing
                actions
            }
        }
    }

    @ViewBuilder
    private var opener: some View {
        if let onEdit {
            Button(action: onEdit) { label }
                .buttonStyle(.plain)
        } else {
            label
        }
    }

    private var label: some View {
        HStack(spacing: SettingsLayout.symbolSpacing) {
            leading
            VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                Text(verbatim: title)
                    .brevFont(.body, desktopSize: SettingsLayout.rowTitleSize)
                    .foregroundStyle(theme.textPrimary.color)
                    .lineLimit(lineLimit)
                if !detail.isEmpty {
                    Text(verbatim: detail)
                        .brevFont(.callout)
                        .foregroundStyle((needsAttention ? theme.warning : theme.textSecondary).color)
                        .lineLimit(detailLineLimit)
                }
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var lineLimit: Int? { typeSize.isAccessibilitySize ? nil : 2 }

    /// The rows of an iPhone are narrow, and what matters is often last, such
    /// as where a rule moves mail.
    private var detailLineLimit: Int? {
        #if os(iOS)
        typeSize.isAccessibilitySize ? nil : 3
        #else
        lineLimit
        #endif
    }

    /// The menu, or the bin alone when deleting is all that can be done.
    @ViewBuilder
    private var actions: some View {
        if onEdit != nil || moves != nil || MenuItems.self != EmptyView.self {
            BrevOverflowMenu(label: String(localized: "Actions for \(title)", bundle: .module)) {
                if let onEdit {
                    Button(editTitle, systemImage: editSymbol, action: onEdit)
                }
                menuItems
                if let moves {
                    Section {
                        Button(String(localized: "Move Up", bundle: .module), systemImage: "arrow.up") { moves.up?() }
                            .disabled(moves.up == nil)
                        Button(String(localized: "Move Down", bundle: .module), systemImage: "arrow.down") { moves.down?() }
                            .disabled(moves.down == nil)
                    }
                }
                if onDelete != nil {
                    Section {
                        Button(deleteMenuTitle, systemImage: "trash", role: .destructive, action: startDeleting)
                    }
                }
            }
        } else if onDelete != nil {
            SettingsIconButton(
                systemName: "trash",
                label: String(localized: "deleteItem.label", defaultValue: "\(deleteTitle) \(title)", bundle: .module),
                isDestructive: true,
                action: startDeleting
            )
        }
    }

    private var deleteMenuTitle: String {
        deleteQuestion == nil ? deleteTitle : deleteTitle.askingFirst
    }

    private func startDeleting() {
        if deleteQuestion == nil { onDelete?() } else { isConfirming = true }
    }
}

extension SettingsItemRow where Leading == EmptyView, MenuItems == EmptyView {
    /// A row with a control, such as a switch, before the menu.
    init(
        title: String,
        detail: String = "",
        onEdit: (() -> Void)? = nil,
        deleteTitle: String = String(localized: "Delete", bundle: .module),
        deleteQuestion: String? = nil,
        onDelete: (() -> Void)? = nil,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.init(
            title: title, detail: detail, onEdit: onEdit, deleteTitle: deleteTitle, deleteQuestion: deleteQuestion,
            onDelete: onDelete, leading: { EmptyView() }, trailing: trailing, menuItems: { EmptyView() }
        )
    }
}

extension SettingsItemRow where Leading == EmptyView, Trailing == EmptyView, MenuItems == EmptyView {
    /// A row with a name and a menu.
    init(
        title: String,
        detail: String = "",
        onEdit: (() -> Void)? = nil,
        deleteTitle: String = String(localized: "Delete", bundle: .module),
        deleteQuestion: String? = nil,
        onDelete: (() -> Void)? = nil
    ) {
        self.init(
            title: title, detail: detail, onEdit: onEdit, deleteTitle: deleteTitle, deleteQuestion: deleteQuestion,
            onDelete: onDelete, leading: { EmptyView() }, trailing: { EmptyView() }, menuItems: { EmptyView() }
        )
    }
}

// MARK: - Order

/// The moves of a row in a list the user orders. A missing one is dimmed in the
/// menu: the first row cannot go up.
struct SettingsRowMoves {
    var up: (() -> Void)?
    var down: (() -> Void)?

    /// The moves of the row at `index`, or nothing when there is nowhere to go.
    init?(index: Int, count: Int, onMove: @escaping (IndexSet, Int) -> Void) {
        guard count > 1 else { return nil }
        // Destinations as `onMove` counts them, before the row is taken out.
        up = index == 0 ? nil : { onMove(IndexSet(integer: index), index - 1) }
        down = index == count - 1 ? nil : { onMove(IndexSet(integer: index), index + 2) }
    }
}

private struct SettingsRowMovesKey: EnvironmentKey {
    static let defaultValue: SettingsRowMoves? = nil
}

extension EnvironmentValues {
    /// Set by a ``SettingsList`` that can be ordered, for its rows' menus.
    var settingsRowMoves: SettingsRowMoves? {
        get { self[SettingsRowMovesKey.self] }
        set { self[SettingsRowMovesKey.self] = newValue }
    }
}
