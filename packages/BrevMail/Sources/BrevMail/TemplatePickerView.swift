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
import BrevSettings
import BrevThemes
import SwiftUI

/// The templates you can insert while you write, and the way to keep the open
/// message as a new one.
struct TemplatePickerView: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    let templateSettings: MessageTemplateSettings
    let accountID: String?
    /// Whether the message holds anything a template could keep.
    let canSaveMessage: Bool
    let onInsert: (MessageTemplate) -> Void
    let onSaveAsTemplate: (String) -> Void

    @State private var searchText = ""
    @State private var isNaming = false
    @State private var newName = ""

    var body: some View {
        platformBody
            .alert(String(localized: "Save as Template", bundle: .module), isPresented: $isNaming) {
                TextField(String(localized: "Template name", bundle: .module), text: $newName)
                Button(String(localized: "Cancel", bundle: .module), role: .cancel) {}
                Button(String(localized: "Save", bundle: .module)) { onSaveAsTemplate(trimmedNewName) }
                    .disabled(trimmedNewName.isEmpty)
            } message: {
                Text("Saves what you have written, without your signature.", bundle: .module)
            }
    }

    private static let saveTitle = String(localized: "Save Current Message as Template…", bundle: .module)

    private var trimmedNewName: String {
        newName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hasTemplates: Bool {
        !templateSettings.templates(for: accountID).isEmpty
    }

    private var templates: [MessageTemplate] {
        TemplatePickerPresentation.visibleTemplates(
            settings: templateSettings,
            accountID: accountID,
            searchText: searchText
        )
    }

    private func askForName() {
        newName = ""
        isNaming = true
    }

    private func insert(_ template: MessageTemplate) {
        onInsert(template)
        dismiss()
    }

    @ViewBuilder
    private var emptyState: some View {
        if hasTemplates {
            BrevEmptyState(
                title: String(localized: "No templates match your search", bundle: .module),
                systemImage: "magnifyingglass"
            )
        } else {
            BrevEmptyState(
                title: String(localized: "No templates yet", bundle: .module),
                message: String(
                    localized: "A template is a text you can insert again and again. Write it once and save it here.",
                    bundle: .module
                ),
                systemImage: "doc.text"
            )
        }
    }

    /// The name, then how the message starts.
    private func label(for template: MessageTemplate) -> some View {
        HStack(spacing: BrevSpacing.md) {
            VStack(alignment: .leading, spacing: BrevSpacing.xxs) {
                Text(verbatim: template.name)
                    .brevFont(.body)
                    .foregroundStyle(theme.textPrimary.color)
                    .lineLimit(1)
                Text(verbatim: TemplatePickerPresentation.preview(of: template))
                    .brevFont(.footnote)
                    .foregroundStyle(theme.textSecondary.color)
                    .lineLimit(2)
            }
            Spacer(minLength: BrevSpacing.sm)
            if template.isPinned {
                Image(systemName: "pin.fill")
                    .brevFont(.footnote)
                    .foregroundStyle(theme.textSecondary.color)
                    .accessibilityLabel(String(localized: "Pinned", bundle: .module))
            }
        }
        .contentShape(Rectangle())
    }

    #if os(iOS)
    /// iOS: a list with the system search field, and the way to add a template
    /// as the last row.
    private var platformBody: some View {
        NavigationStack {
            List {
                if templates.isEmpty {
                    emptyState.listRowBackground(Color.clear)
                } else {
                    Section {
                        ForEach(templates) { template in
                            Button { insert(template) } label: { label(for: template) }
                                .buttonStyle(.plain)
                                .brevSheetRow()
                        }
                    }
                }
                if canSaveMessage {
                    Section {
                        Button(action: askForName) {
                            Label(Self.saveTitle, systemImage: "plus")
                                .foregroundStyle(theme.accent.color)
                        }
                        .brevSheetRow()
                    }
                }
            }
            .listStyle(.insetGrouped)
            .modifier(TemplateSearch(text: $searchText, isOffered: hasTemplates))
            .navigationTitle(Text("Templates", bundle: .module))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "Done", bundle: .module)) { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }
    #else
    private var platformBody: some View {
        BrevDialog(
            String(localized: "Templates", bundle: .module),
            systemImage: "doc.text",
            scrolls: false,
            onClose: { dismiss() }
        ) {
            VStack(spacing: 0) {
                if hasTemplates {
                    BrevSearchField(text: $searchText, prompt: String(localized: "Search templates", bundle: .module))
                        .padding(.horizontal, BrevSpacing.lg)
                        .padding(.vertical, BrevSpacing.md)
                }
                if templates.isEmpty { emptyState } else { list }
                if canSaveMessage {
                    BrevDivider()
                    BrevAddRowButton(Self.saveTitle, action: askForName)
                        .padding(.horizontal, BrevSpacing.lg)
                        .padding(.vertical, BrevSpacing.md)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .frame(width: 440, height: 420)
    }

    private var list: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(templates) { template in
                    Button { insert(template) } label: {
                        label(for: template)
                            .padding(.horizontal, BrevSpacing.sm)
                            .padding(.vertical, BrevSpacing.sm)
                    }
                    .buttonStyle(TodayRowButtonStyle())
                    .clipShape(RoundedRectangle(cornerRadius: BrevRadius.md, style: .continuous))
                }
            }
            .padding(.horizontal, BrevSpacing.sm)
            .padding(.bottom, BrevSpacing.sm)
        }
    }
    #endif
}

#if os(iOS)
/// The search field, left out while there is nothing to search in.
private struct TemplateSearch: ViewModifier {
    @Binding var text: String
    let isOffered: Bool

    func body(content: Content) -> some View {
        if isOffered {
            content.searchable(
                text: $text,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: Text("Search templates", bundle: .module)
            )
        } else {
            content
        }
    }
}
#endif
