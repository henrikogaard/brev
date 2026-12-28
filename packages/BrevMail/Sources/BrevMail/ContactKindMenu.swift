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

/// The kinds a contact's entries can have, in the words the providers use.
enum ContactKind {
    static let email = ["home", "work", "other"]
    static let phone = ["mobile", "home", "work", "fax", "pager", "other"]
    static let website = ["homepage", "work", "profile", "other"]
    static let address = ["home", "work", "other"]
    static let date = ["birthday", "anniversary", "other"]
}

/// What kind of entry a value is, such as Home or Work, in a menu. A word that
/// isn't in the menu can be typed, and one the provider sent stays as it is.
struct ContactKindMenu: View {
    @Environment(\.brevTheme) private var theme
    let kinds: [String]
    /// The provider's word; empty for none.
    @Binding var kind: String
    @State private var isNaming = false
    @State private var name = ""

    var body: some View {
        Menu {
            ForEach(kinds, id: \.self) { choice in
                Button {
                    kind = choice
                } label: {
                    if choice == kind.lowercased() {
                        Label(title(choice), systemImage: "checkmark")
                    } else {
                        Text(verbatim: title(choice))
                    }
                }
            }
            Divider()
            Button(String(localized: "Your own…", bundle: .module)) {
                name = kinds.contains(kind.lowercased()) ? "" : kind
                isNaming = true
            }
        } label: {
            HStack(spacing: BrevSpacing.xxs) {
                Text(verbatim: kind.isEmpty ? String(localized: "Label", bundle: .module) : title(kind))
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .imageScale(.small)
                    .accessibilityHidden(true)
            }
            .brevFont(.callout)
            .foregroundStyle(theme.textSecondary.color)
            .contentShape(Rectangle())
        }
        #if os(macOS)
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        #endif
        .accessibilityLabel(Text("Label", bundle: .module))
        .accessibilityValue(kind.isEmpty ? "" : title(kind))
        .alert(String(localized: "Your own label", bundle: .module), isPresented: $isNaming) {
            TextField(String(localized: "Label", bundle: .module), text: $name)
            Button(String(localized: "Cancel", bundle: .module), role: .cancel) {}
            Button(String(localized: "Save", bundle: .module)) {
                kind = name.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
    }

    private func title(_ kind: String) -> String {
        ContactPresentation.fieldLabel(kind, fallback: kind)
    }
}
