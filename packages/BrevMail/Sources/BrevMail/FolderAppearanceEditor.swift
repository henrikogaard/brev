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

extension FolderAppearance {
    func tint(in theme: BrevTheme) -> Color? {
        color.map { theme.categoryColor($0).color }
    }
}

/// Edits only this folder's overrides. Subfolders read the result through their parent IDs.
struct FolderAppearanceEditor: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    #endif
    @State private var draft: FolderAppearance

    let title: String
    let role: FolderRole
    let symbol: String
    let inherited: FolderAppearance
    let save: (FolderAppearance) -> Void

    init(
        title: String, role: FolderRole, symbol: String,
        inherited: FolderAppearance, initial: FolderAppearance,
        save: @escaping (FolderAppearance) -> Void
    ) {
        self.title = title
        self.role = role
        self.symbol = symbol
        self.inherited = inherited
        _draft = State(initialValue: initial)
        self.save = save
    }

    private var preview: FolderAppearance { draft.inheriting(inherited) }

    var body: some View {
        #if os(macOS)
        VStack(alignment: .leading, spacing: BrevSpacing.lg) {
            Text("Customize Folder", bundle: .module).brevFont(.title)
            controls
            HStack {
                Spacer()
                Button(String(localized: "Cancel", bundle: .module)) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(String(localized: "Save", bundle: .module), action: commit)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(BrevSpacing.xl)
        .frame(width: 414)
        .foregroundStyle(theme.textPrimary.color)
        .background(theme.bgPrimary.color)
        .tint(theme.semanticAccent.color)
        #else
        NavigationStack {
            ScrollView {
                controls.padding(BrevSpacing.lg)
            }
            .background(theme.bgPrimary.color)
            .foregroundStyle(theme.textPrimary.color)
            .navigationTitle(dynamicTypeSize.isAccessibilitySize
                ? Text("Folder", bundle: .module)
                : Text("Customize Folder", bundle: .module))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "Cancel", bundle: .module)) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Save", bundle: .module), action: commit)
                }
            }
        }
        .tint(theme.semanticAccent.color)
        .presentationDetents([.height(620), .large])
        #endif
    }

    private func commit() {
        save(draft)
        dismiss()
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: BrevSpacing.lg) {
            HStack(spacing: BrevSpacing.md) {
                Image(systemName: preview.icon?.rawValue ?? symbol)
                    .brevFont(.title, desktopSize: 23)
                    .foregroundStyle(preview.tint(in: theme) ?? FolderSidebarIconTint.folderColor(
                        for: role, isSelected: false, in: theme
                    ))
                    .frame(minWidth: 32)
                Text(verbatim: title)
                    .brevFont(.headline, desktopSize: 15)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(BrevSpacing.md)
            .background(theme.bgSecondary.color, in: RoundedRectangle(cornerRadius: BrevRadius.lg))

            VStack(spacing: BrevSpacing.xs) {
                settingHeader(
                    String(localized: "Icon", bundle: .module),
                    inherited: inherited.icon != nil,
                    automatic: draft.icon == nil
                ) { draft.icon = nil }
                LazyVGrid(columns: columns, spacing: BrevSpacing.xs) {
                    ForEach(FolderAppearance.Icon.allCases, id: \.self) { icon in
                        option(label: icon.label, selected: draft.icon == icon, action: { draft.icon = icon }) {
                            Image(systemName: icon.rawValue)
                                .brevFont(.body, desktopSize: 16)
                                .dynamicTypeSize(...DynamicTypeSize.large)
                        }
                    }
                }
            }

            VStack(spacing: BrevSpacing.xs) {
                settingHeader(
                    String(localized: "Color", bundle: .module),
                    inherited: inherited.color != nil,
                    automatic: draft.color == nil
                ) { draft.color = nil }
                LazyVGrid(columns: columns, spacing: BrevSpacing.xs) {
                    ForEach(BrevCategoryColor.allCases, id: \.self) { color in
                        option(label: color.folderColorName, selected: draft.color == color, action: { draft.color = color }) {
                            Circle()
                                .fill(theme.categoryColor(color).color)
                                .frame(width: 22, height: 22)
                        }
                    }
                }
            }

            Text("Subfolders inherit each choice until you change it there. Only on this device.", bundle: .module)
                .brevFont(.footnote, desktopSize: 12)
                .foregroundStyle(theme.textSecondary.color)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var columns: [GridItem] {
        #if os(macOS)
        Array(repeating: GridItem(.flexible(), spacing: BrevSpacing.xs), count: 8)
        #else
        Array(repeating: GridItem(.flexible(), spacing: BrevSpacing.xs), count: horizontalSizeClass == .regular ? 8 : 4)
        #endif
    }

    private func settingHeader(_ label: String, inherited: Bool, automatic: Bool, reset: @escaping () -> Void) -> some View {
        HStack {
            Text(label).brevFont(.headline)
            Spacer()
            let action = inherited
                ? String(localized: "Use parent", bundle: .module)
                : String(localized: "Use default", bundle: .module)
            Button(action: reset) {
                HStack(spacing: BrevSpacing.xs) {
                    if automatic { Image(systemName: "checkmark") }
                    Text(action)
                }
                .brevFont(.subheadline)
                .foregroundStyle(automatic ? theme.textSecondary.color : theme.semanticAccent.color)
                #if os(iOS)
                    .frame(minHeight: 44)
                #endif
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(verbatim: "\(label), \(action)"))
            .accessibilityAddTraits(automatic ? .isSelected : [])
        }
    }

    private func option(
        label: String, selected: Bool, action: @escaping () -> Void, @ViewBuilder content: () -> some View
    ) -> some View {
        Button(action: action) {
            content()
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(theme.textPrimary.color.opacity(selected ? 0.09 : 0.035),
                            in: RoundedRectangle(cornerRadius: BrevRadius.md))
                .overlay {
                    if selected {
                        RoundedRectangle(cornerRadius: BrevRadius.md)
                            .strokeBorder(theme.semanticAccent.color, lineWidth: 2)
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .help(label)
    }
}

private extension FolderAppearance.Icon {
    var label: String {
        switch self {
        case .folder: String(localized: "Folder", bundle: .module)
        case .tray: String(localized: "Tray", bundle: .module)
        case .archivebox: String(localized: "Archive", bundle: .module)
        case .tag: String(localized: "Tag", bundle: .module)
        case .star: String(localized: "Star", bundle: .module)
        case .heart: String(localized: "Heart", bundle: .module)
        case .house: String(localized: "Home", bundle: .module)
        case .briefcase: String(localized: "Briefcase", bundle: .module)
        case .person: String(localized: "People", bundle: .module)
        case .document: String(localized: "Document", bundle: .module)
        case .bank: String(localized: "Bank", bundle: .module)
        case .cart: String(localized: "Shopping cart", bundle: .module)
        case .airplane: String(localized: "Airplane", bundle: .module)
        case .car: String(localized: "Car", bundle: .module)
        case .calendar: String(localized: "Calendar", bundle: .module)
        case .flag: String(localized: "Flag", bundle: .module)
        }
    }
}

private extension BrevCategoryColor {
    var folderColorName: String {
        switch self {
        case .blue: String(localized: "Blue", bundle: .module)
        case .teal: String(localized: "Teal", bundle: .module)
        case .green: String(localized: "Green", bundle: .module)
        case .yellow: String(localized: "Yellow", bundle: .module)
        case .orange: String(localized: "Orange", bundle: .module)
        case .red: String(localized: "Red", bundle: .module)
        case .pink: String(localized: "Pink", bundle: .module)
        case .purple: String(localized: "Purple", bundle: .module)
        }
    }
}
