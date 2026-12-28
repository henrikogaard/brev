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

/// Chooses the shortcuts above the mailboxes and their order. Every change is
/// saved at once.
struct MailboxFavoritesEditor: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.brevTheme) private var theme
    @Binding var data: Data
    let candidates: [MailboxFavorite]

    private static let note = String(
        localized: "Shown above your mailboxes. Drag to change the order.", bundle: .module
    )

    private var preferences: MailboxFavorites { MailboxFavorites(data: data) }
    private var ordered: [MailboxFavorite] { preferences.ordered(candidates) }

    var body: some View {
        #if os(macOS)
        desktopEditor
        #else
        NavigationStack {
            List {
                Section {
                    ForEach(ordered) { favorite in
                        Button {
                            var updated = preferences
                            updated.setVisible(!preferences.isVisible(favorite), id: favorite.id)
                            data = updated.data
                        } label: {
                            HStack(spacing: BrevSpacing.md) {
                                Image(systemName: preferences.isVisible(favorite) ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(preferences.isVisible(favorite) ? theme.accent.color : theme.textTertiary
                                        .color)
                                    .frame(width: 22)
                                    .dynamicTypeSize(...DynamicTypeSize.large)
                                    .accessibilityHidden(true)
                                Image(systemName: favorite.displaySymbol).frame(width: 22)
                                    .dynamicTypeSize(...DynamicTypeSize.large)
                                    .foregroundStyle(favorite.appearance.tint(in: theme) ?? FolderSidebarIconTint.folderColor(
                                        for: favorite.role, isSelected: preferences.isVisible(favorite), in: theme
                                    ))
                                VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                                    Text(verbatim: favorite.title).foregroundStyle(theme.textPrimary.color)
                                    if let detail = favorite.editorDetail {
                                        Text(verbatim: detail).brevFont(.caption)
                                            .foregroundStyle(theme.textSecondary.color)
                                    }
                                }
                                Spacer(minLength: 0)
                            }
                            .brevFont(.body)
                            .padding(.vertical, BrevSpacing.xs)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(preferences.isVisible(favorite) ? .isSelected : [])
                        .tint(theme.accent.color)
                        .listRowBackground(theme.bgPrimary.color)
                        .listRowInsets(EdgeInsets(top: 0, leading: BrevSpacing.lg, bottom: 0, trailing: BrevSpacing.md))
                        .accessibilityAction(named: String(localized: "Move Up", bundle: .module)) {
                            move(favorite, by: -1)
                        }
                        .accessibilityAction(named: String(localized: "Move Down", bundle: .module)) {
                            move(favorite, by: 1)
                        }
                    }
                    .onMove { offsets, destination in
                        var ids = ordered.map(\.id)
                        ids.move(fromOffsets: offsets, toOffset: destination)
                        var updated = preferences
                        updated.reorder(ids)
                        data = updated.data
                    }
                } footer: {
                    Text(verbatim: Self.note)
                }
            }
            .environment(\.editMode, .constant(.active))
            .scrollContentBackground(.hidden)
            .background(theme.bgSecondary.color)
            .navigationTitle(String(localized: "Favorites", bundle: .module))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Done", bundle: .module)) { dismiss() }
                }
            }
        }
        .tint(theme.accent.color)
        #endif
    }

    #if os(macOS)
    private var desktopEditor: some View {
        BrevDialog(String(localized: "Favorites", bundle: .module), systemImage: "star") {
            VStack(alignment: .leading, spacing: BrevSpacing.md) {
                Text(verbatim: Self.note)
                    .brevFont(.body)
                    .foregroundStyle(theme.textSecondary.color)
                    .fixedSize(horizontal: false, vertical: true)
                VStack(spacing: 0) {
                    ForEach(ordered) { favorite in
                        if favorite.id != ordered.first?.id { BrevDivider() }
                        FavoriteRow(
                            favorite: favorite,
                            isShown: isShown(favorite),
                            onMoveUp: favorite.id == ordered.first?.id ? nil : { move(favorite, by: -1) },
                            onMoveDown: favorite.id == ordered.last?.id ? nil : { move(favorite, by: 1) },
                            onDrop: { dropped in
                                guard let moved = ordered.first(where: { FavoriteRow.dragID($0) == dropped }) else { return }
                                move(moved, to: favorite)
                            }
                        )
                    }
                }
                .brevQuietSurface()
            }
        } footer: {
            BrevDialogActions(
                cancelTitle: nil,
                confirmTitle: String(localized: "Done", bundle: .module),
                onCancel: { dismiss() },
                onConfirm: { dismiss() }
            )
        }
        .brevDialogSize(width: 420, maxHeight: 600)
    }
    #endif

    /// Whether a shortcut is in the sidebar.
    private func isShown(_ favorite: MailboxFavorite) -> Binding<Bool> {
        Binding(get: { preferences.isVisible(favorite) }, set: { isVisible in
            var updated = preferences
            updated.setVisible(isVisible, id: favorite.id)
            data = updated.data
        })
    }

    private func move(_ favorite: MailboxFavorite, by offset: Int) {
        guard let index = ordered.firstIndex(where: { $0.id == favorite.id }),
              ordered.indices.contains(index + offset) else { return }
        move(favorite, to: ordered[index + offset])
    }

    private func move(_ favorite: MailboxFavorite, to target: MailboxFavorite) {
        var updated = preferences
        updated.move(favorite.id, to: target.id, among: ordered.map(\.id))
        data = updated.data
    }
}

#if os(macOS)
/// One shortcut: a switch for whether it is in the sidebar, and a menu that moves it.
private struct FavoriteRow: View {
    @Environment(\.brevTheme) private var theme
    @State private var isTargeted = false
    let favorite: MailboxFavorite
    @Binding var isShown: Bool
    let onMoveUp: (() -> Void)?
    let onMoveDown: (() -> Void)?
    /// Runs with the ``dragID(_:)`` of the row that was dropped on this one.
    let onDrop: (String) -> Void

    static func dragID(_ favorite: MailboxFavorite) -> String { "favorite." + String(describing: favorite.id) }

    var body: some View {
        HStack(spacing: BrevSpacing.sm) {
            Toggle(isOn: $isShown) {
                HStack(spacing: BrevSpacing.sm) {
                    Image(systemName: favorite.displaySymbol)
                        .foregroundStyle(favorite.appearance.tint(in: theme) ?? FolderSidebarIconTint.folderColor(
                            for: favorite.role, isSelected: false, in: theme
                        ))
                        .frame(width: BrevChoiceRow.iconWidth)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                        Text(verbatim: favorite.title)
                            .brevFont(.body)
                            .foregroundStyle(theme.textPrimary.color)
                        if let detail = favorite.editorDetail {
                            Text(verbatim: detail)
                                .brevFont(.footnote)
                                .foregroundStyle(theme.textSecondary.color)
                        }
                    }
                    .lineLimit(1)
                }
                // Pushes the switch to the trailing edge.
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .toggleStyle(.switch)
            .controlSize(.small)
            .tint(theme.accent.color)
            BrevOverflowMenu(label: String(localized: "Actions for \(favorite.title)", bundle: .module)) {
                Button(String(localized: "Move Up", bundle: .module), systemImage: "arrow.up") { onMoveUp?() }
                    .disabled(onMoveUp == nil)
                Button(String(localized: "Move Down", bundle: .module), systemImage: "arrow.down") { onMoveDown?() }
                    .disabled(onMoveDown == nil)
            }
        }
        .padding(.horizontal, BrevSpacing.sm)
        .padding(.vertical, BrevSpacing.sm)
        .background(theme.selection.color.opacity(isTargeted ? 1 : 0))
        .brevReorderableRow(id: Self.dragID(favorite), isTargeted: $isTargeted, onDrop: onDrop)
    }
}
#endif
