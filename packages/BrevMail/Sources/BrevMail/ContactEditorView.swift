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

import BrevCalendar
import BrevDesign
import BrevThemes
import PhotosUI
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// The contact editor sheet: create and edit for Google and CardDAV
/// contacts (ADR-0072 #9).
///
/// The view owns a ContactDraft it edits in place; saving goes through
/// ContactsEditingModel so capability checks, provider dispatch, and
/// conflict mapping stay out of the view. Google sources edit group
/// membership as toggles over discovered contact groups; CardDAV
/// sources edit CATEGORIES as free text. Photos upload from the
/// Photos picker — bytes land in draft.photoData and the write path
/// routes them per provider.
public struct ContactEditorView: View {
    @Environment(\.brevTheme) private var theme
    @Environment(\.dismiss) private var dismiss

    /// The editing model that owns writable targets and mutations.
    let editing: ContactsEditingModel
    /// Called after a successful save so the browser reloads.
    let onSaved: () async -> Void

    @State private var draft: ContactDraft
    @State private var pickedPhotoItem: PhotosPickerItem?
    /// The source the edited/created contact belongs to — drives the
    /// provider-specific group section.
    private let source: PIMSource?

    /// Opens the editor for a new contact on a source.
    public init(
        editing: ContactsEditingModel,
        source: PIMSource?,
        onSaved: @escaping () async -> Void = {}
    ) {
        self.editing = editing
        self.source = source
        self.onSaved = onSaved
        _draft = State(initialValue: ContactDraft())
    }

    /// Opens the editor for an existing cached contact.
    public init(
        editing: ContactsEditingModel,
        contact: PIMContact,
        source: PIMSource?,
        onSaved: @escaping () async -> Void = {}
    ) {
        self.editing = editing
        self.source = source
        self.onSaved = onSaved
        _draft = State(initialValue: ContactDraft(contact: contact))
    }

    /// Opens the editor on a caller-built draft — for example an
    /// Add to Contacts pre-fill seeded from a message participant
    /// (#10). The draft must be a create draft (no provider identity);
    /// editing an existing contact still goes through the contact
    /// initializer.
    public init(
        editing: ContactsEditingModel,
        draft: ContactDraft,
        source: PIMSource?,
        onSaved: @escaping () async -> Void = {}
    ) {
        self.editing = editing
        self.source = source
        self.onSaved = onSaved
        _draft = State(initialValue: draft)
    }

    public var body: some View {
        platformBody
            .onAppear {
                if !draft.isEditing, draft.targetID == nil {
                    draft.targetID = editing.defaultTarget?.id
                }
            }
            .onChange(of: pickedPhotoItem) { _, item in
                if let item { Task { await applyPickedPhoto(item) } }
            }
    }

    private var editorTitle: String {
        draft.isEditing
            ? String(localized: "Edit Contact", bundle: .module)
            : String(localized: "New Contact", bundle: .module)
    }

    #if os(iOS)
    private var platformBody: some View {
        NavigationStack {
            Form {
                // Save failures surface at the top of the form so a
                // conflict on a long contact is visible without
                // scrolling to the notes section.
                if let lastError = editing.lastError {
                    Section {
                        BrevInlineStatus(message: lastError, tone: .danger, lineLimit: nil)
                    }
                    .brevSheetRow()
                }
                Section {
                    photoSection
                        .frame(maxWidth: .infinity)
                }
                .listRowBackground(Color.clear)
                Section {
                    nameRow(String(localized: "First name", bundle: .module), $draft.givenName, .givenName)
                    nameRow(String(localized: "Last name", bundle: .module), $draft.familyName, .familyName)
                    nameRow(String(localized: "Nickname", bundle: .module), $draft.nickname, .nickname)
                    nameRow(String(localized: "Company", bundle: .module), $draft.organization, .organizationName)
                    nameRow(String(localized: "Job title", bundle: .module), $draft.jobTitle, .jobTitle)
                }
                .brevSheetRow()
                if editing.targets(for: draft).count > 1 {
                    Section { targetSection }
                        .brevSheetRow()
                }
                valueSection(
                    title: String(localized: "Email", bundle: .module),
                    placeholder: String(localized: "name@example.com", bundle: .module),
                    addTitle: String(localized: "Add email", bundle: .module),
                    kinds: ContactKind.email,
                    keyboard: .emailAddress,
                    fields: $draft.emails
                )
                valueSection(
                    title: String(localized: "Phone", bundle: .module),
                    placeholder: String(localized: "+47 000 00 000", bundle: .module),
                    addTitle: String(localized: "Add phone", bundle: .module),
                    kinds: ContactKind.phone,
                    keyboard: .phonePad,
                    fields: $draft.phones
                )
                valueSection(
                    title: String(localized: "Websites", bundle: .module),
                    placeholder: String(localized: "https://example.com", bundle: .module),
                    addTitle: String(localized: "Add website", bundle: .module),
                    kinds: ContactKind.website,
                    keyboard: .URL,
                    fields: $draft.urls
                )
                datesSection
                addressesSection
                groupsSection
                Section {
                    BrevFormTextField(String(localized: "Notes", bundle: .module), text: $draft.note, axis: .vertical)
                        .lineLimit(4...)
                }
                .brevSheetRow()
            }
            .brevFont(.body)
            .scrollContentBackground(.hidden)
            .background(theme.bgPrimary.color)
            .navigationTitle(editorTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { toolbarContent }
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(verbatim: title)
            .brevGroupCaption()
    }

    private func nameRow(_ title: String, _ text: Binding<String>, _ content: UITextContentType) -> some View {
        BrevFormTextField(title, text: text)
            .textContentType(content)
    }

    private func addRow(_ title: String, action: @escaping () -> Void) -> some View {
        Button {
            withAnimation { action() }
        } label: {
            Label(title, systemImage: "plus.circle.fill")
                .foregroundStyle(theme.accent.color)
        }
    }

    /// Email addresses, phone numbers and websites: a kind, a value and a remove
    /// button per entry.
    private func valueSection(
        title: String,
        placeholder: String,
        addTitle: String,
        kinds: [String],
        keyboard: UIKeyboardType,
        fields: Binding<[PIMContactField]>
    ) -> some View {
        Section {
            ForEach(Array(fields.wrappedValue.enumerated()), id: \.offset) { index, _ in
                BrevRemovableRow(removeLabel: removeLabel(title)) {
                    fields.wrappedValue.remove(at: index)
                } content: {
                    HStack(spacing: BrevSpacing.sm) {
                        ContactKindMenu(kinds: kinds, kind: labelBinding(for: fields, at: index))
                        BrevFormTextField(placeholder, text: valueBinding(for: fields, at: index), name: title)
                            .keyboardType(keyboard)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                }
            }
            addRow(addTitle) { fields.wrappedValue.append(PIMContactField(label: nil, value: "")) }
        } header: {
            sectionHeader(title)
        }
        .brevSheetRow()
    }
    #endif

    /// Names what a remove button removes.
    private func removeLabel(_ title: String) -> String {
        String(localized: "Remove \(title)", bundle: .module)
    }

    // MARK: - Sections

    /// The photo row: current photo preview plus pick/remove actions.
    /// Preview shows only bytes Brev holds — a provider-hosted photoURL
    /// is never fetched (ADR-0006), so it renders as the placeholder.
    private var photoSection: some View {
        #if os(iOS)
        let layout = AnyLayout(VStackLayout(spacing: BrevSpacing.sm)), size: CGFloat = 96
        #else
        let layout = AnyLayout(HStackLayout(spacing: BrevSpacing.md)), size: CGFloat = 56
        #endif
        return layout {
            photoPreview
                .frame(width: size, height: size)
                .clipShape(Circle())
                .accessibilityHidden(true)
            VStack(alignment: photoActionsAlignment, spacing: BrevSpacing.xxs) {
                PhotosPicker(selection: $pickedPhotoItem, matching: .images) {
                    Text(
                        verbatim: hasPhoto
                            ? String(localized: "Change Photo…", bundle: .module)
                            : String(localized: "Choose Photo…", bundle: .module)
                    )
                }
                #if os(macOS)
                .buttonStyle(BrevCompactButtonStyle())
                #else
                .brevFont(.body)
                // With the usual style the whole row would open the photos, also beside Remove Photo.
                .buttonStyle(.borderless)
                #endif
                if hasPhoto {
                    Button(String(localized: "Remove Photo", bundle: .module), role: .destructive) {
                        draft.photoRemoved = true
                        draft.photoData = nil
                        draft.photoURL = nil
                    }
                    .brevFont(.callout)
                    .buttonStyle(.plain)
                    .foregroundStyle(theme.danger.color)
                }
            }
        }
    }

    private var photoActionsAlignment: HorizontalAlignment {
        #if os(iOS)
        .center
        #else
        .leading
        #endif
    }

    @ViewBuilder
    private var photoPreview: some View {
        if !draft.photoRemoved,
           let data = draft.photoData,
           let image = platformImage(data) {
            image.resizable().scaledToFill()
        } else {
            Image(systemName: "person.crop.circle.fill")
                .resizable()
                .scaledToFit()
                .foregroundStyle(theme.textSecondary.color)
        }
    }

    private var hasPhoto: Bool {
        !draft.photoRemoved
            && (draft.photoData != nil || draft.photoURL != nil)
    }

    /// Stores the picked image: JPEG when the bytes decode (so a HEIC
    /// pick uploads in a format both providers accept), else the raw
    /// data — the writers emit whatever arrives.
    @MainActor
    private func applyPickedPhoto(_ item: PhotosPickerItem) async {
        defer { pickedPhotoItem = nil }
        guard let data = try? await item.loadTransferable(
            type: Data.self
        ) else { return }
        draft.photoData = Self.jpegData(for: data) ?? data
        draft.photoRemoved = false
    }

    private func platformImage(_ data: Data) -> Image? {
        #if os(macOS)
        NSImage(data: data).map { Image(nsImage: $0) }
        #else
        UIImage(data: data).map { Image(uiImage: $0) }
        #endif
    }

    /// Re-encodes to JPEG so picked HEIC/WEBP bytes reach providers in
    /// a supported format; nil when the data is not a decodable image.
    private static func jpegData(for data: Data) -> Data? {
        #if os(macOS)
        guard let image = NSImage(data: data),
              let tiff = image.tiffRepresentation,
              let bitmap = NSBitmapImageRep(data: tiff)
        else { return nil }
        return bitmap.representation(
            using: .jpeg,
            properties: [.compressionFactor: 0.85]
        )
        #else
        return UIImage(data: data)?.jpegData(compressionQuality: 0.85)
        #endif
    }

    #if os(iOS)
    private var datesSection: some View {
        let title = String(localized: "Dates", bundle: .module)
        return Section {
            ForEach(Array(draft.dates.enumerated()), id: \.offset) { index, _ in
                BrevRemovableRow(removeLabel: removeLabel(String(localized: "Date", bundle: .module))) {
                    draft.dates.remove(at: index)
                } content: {
                    VStack(alignment: .leading, spacing: BrevSpacing.sm) {
                        HStack(spacing: BrevSpacing.sm) {
                            ContactKindMenu(kinds: ContactKind.date, kind: dateLabelBinding(at: index))
                            Spacer(minLength: 0)
                            DatePicker(
                                String(localized: "Date", bundle: .module),
                                selection: dateBinding(at: index),
                                displayedComponents: .date
                            )
                            // PIMContactDate.date and withDate both use the current calendar.
                            .environment(\.timeZone, Calendar.current.timeZone)
                            .labelsHidden()
                        }
                        Toggle(String(localized: "Include the year", bundle: .module), isOn: yearBinding(at: index))
                    }
                }
            }
            addRow(String(localized: "Add date", bundle: .module), action: addDate)
        } header: {
            sectionHeader(title)
        }
        .brevSheetRow()
    }

    #endif

    private func addDate() {
        draft.dates.append(
            PIMContactDate(
                label: "birthday",
                year: nil,
                month: Calendar.current.component(.month, from: Date()),
                day: Calendar.current.component(.day, from: Date())
            )
        )
    }

    private func dateLabelBinding(at index: Int) -> Binding<String> {
        Binding(
            get: { draft.dates[safe: index]?.label ?? "" },
            set: { newValue in
                guard index < draft.dates.count else { return }
                draft.dates[index].label =
                    newValue.isEmpty ? nil : newValue
            }
        )
    }

    private func dateBinding(at index: Int) -> Binding<Date> {
        Binding(
            get: { draft.dates[safe: index]?.date ?? Date() },
            set: { newValue in
                guard index < draft.dates.count else { return }
                draft.dates[index] =
                    draft.dates[index].withDate(newValue)
            }
        )
    }

    private func yearBinding(at index: Int) -> Binding<Bool> {
        Binding(
            get: { draft.dates[safe: index]?.year != nil },
            set: { hasYear in
                guard index < draft.dates.count else { return }
                draft.dates[index].year = hasYear
                    ? Calendar.current.component(.year, from: Date())
                    : nil
            }
        )
    }

    /// The address-book picker — explicit target selection for new
    /// contacts and moves between CardDAV books. Google has a single
    /// account-wide target, so the picker hides there; group
    /// membership is edited below instead.
    @ViewBuilder
    private var targetSection: some View {
        let targets = editing.targets(for: draft)
        if targets.count > 1 {
            Picker(
                String(localized: "Address book", bundle: .module),
                selection: Binding(
                    get: { draft.targetID },
                    set: { editing.selectTarget($0, for: &draft) }
                )
            ) {
                ForEach(targets) { target in
                    Text(target.title)
                        .tag(Optional(target.id))
                }
            }
        }
    }

    /// Bindings into an indexed element — the enumerated offset is the
    /// row identity, matching the detail view's convention.
    private func labelBinding(
        for fields: Binding<[PIMContactField]>,
        at index: Int
    ) -> Binding<String> {
        Binding(
            get: { fields.wrappedValue[safe: index]?.label ?? "" },
            set: { newValue in
                guard index < fields.wrappedValue.count else { return }
                fields.wrappedValue[index].label =
                    newValue.isEmpty ? nil : newValue
            }
        )
    }

    private func valueBinding(
        for fields: Binding<[PIMContactField]>,
        at index: Int
    ) -> Binding<String> {
        Binding(
            get: { fields.wrappedValue[safe: index]?.value ?? "" },
            set: { newValue in
                guard index < fields.wrappedValue.count else { return }
                fields.wrappedValue[index].value = newValue
            }
        )
    }

    #if os(iOS)
    private var addressesSection: some View {
        Section {
            ForEach(Array(draft.addresses.enumerated()), id: \.offset) { index, _ in
                BrevRemovableRow(removeLabel: removeLabel(String(localized: "Address", bundle: .module))) {
                    draft.addresses.remove(at: index)
                } content: {
                    ContactKindMenu(kinds: ContactKind.address, kind: addressLabelBinding(at: index))
                }
                BrevFormTextField(String(localized: "Street", bundle: .module), text: addressBinding(at: index, \.street))
                BrevFormTextField(
                    String(localized: "Postal code", bundle: .module), text: addressBinding(at: index, \.postalCode)
                )
                BrevFormTextField(String(localized: "City", bundle: .module), text: addressBinding(at: index, \.city))
                BrevFormTextField(String(localized: "Region", bundle: .module), text: addressBinding(at: index, \.region))
                BrevFormTextField(String(localized: "Country", bundle: .module), text: addressBinding(at: index, \.country))
            }
            addRow(String(localized: "Add address", bundle: .module)) { draft.addresses.append(PIMContactAddress()) }
        } header: {
            sectionHeader(String(localized: "Addresses", bundle: .module))
        }
        .brevSheetRow()
    }

    #endif

    private func addressLabelBinding(at index: Int) -> Binding<String> {
        Binding(
            get: { draft.addresses[safe: index]?.label ?? "" },
            set: { newValue in
                guard index < draft.addresses.count else { return }
                draft.addresses[index].label =
                    newValue.isEmpty ? nil : newValue
            }
        )
    }

    private func addressBinding(
        at index: Int,
        _ keyPath: WritableKeyPath<PIMContactAddress, String?>
    ) -> Binding<String> {
        Binding(
            get: { draft.addresses[safe: index]?[keyPath: keyPath] ?? "" },
            set: { newValue in
                guard index < draft.addresses.count else { return }
                draft.addresses[index][keyPath: keyPath] =
                    newValue.isEmpty ? nil : newValue
            }
        )
    }

    /// The source whose groups the contact can join.
    private var groupSource: PIMSource? {
        draft.targetID == nil ? source : editing.target(for: draft.targetID)?.source
    }

    #if os(iOS)
    /// Group membership editing — Google contact groups as toggles,
    /// CardDAV categories as comma-separated text. Hidden when the
    /// source exposes no editable groups.
    @ViewBuilder
    private var groupsSection: some View {
        if let groupSource, groupSource.provider == .google {
            let groups = editing.editableGroups(for: groupSource.id)
            if !groups.isEmpty {
                Section {
                    ForEach(groups) { group in
                        Toggle(group.displayName, isOn: groupBinding(group.providerKey))
                    }
                } header: {
                    sectionHeader(String(localized: "Groups", bundle: .module))
                }
                .brevSheetRow()
            }
        } else if groupSource?.provider == .cardDAV {
            Section {
                BrevFormTextField(String(localized: "Groups", bundle: .module), text: categoriesBinding)
            } footer: {
                Text("Separate groups with commas.", bundle: .module)
                    .brevGroupCaption()
            }
            .brevSheetRow()
        }
    }

    #endif

    private func groupBinding(_ key: String) -> Binding<Bool> {
        Binding(
            get: { draft.groupKeys.contains(key) },
            set: { isOn in
                if isOn, !draft.groupKeys.contains(key) {
                    draft.groupKeys.append(key)
                } else if !isOn {
                    draft.groupKeys.removeAll { $0 == key }
                }
            }
        )
    }

    /// CardDAV groupKeys are CATEGORIES strings — edited as one
    /// comma-separated field.
    private var categoriesBinding: Binding<String> {
        Binding(
            get: { draft.groupKeys.joined(separator: ", ") },
            set: { newValue in
                draft.groupKeys = newValue
                    .split(separator: ",")
                    .map {
                        $0.trimmingCharacters(
                            in: .whitespacesAndNewlines
                        )
                    }
                    .filter { !$0.isEmpty }
            }
        )
    }

    #if os(iOS)

    // MARK: - Toolbar + actions

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button(String(localized: "Cancel", bundle: .module)) {
                dismiss()
            }
            .disabled(editing.isSaving)
            .brevBarButton()
        }
        ToolbarItem(placement: .confirmationAction) {
            Button(
                draft.isEditing
                    ? String(localized: "Save", bundle: .module)
                    : String(localized: "Add", bundle: .module)
            ) {
                Task { await commitSave() }
            }
            .disabled(!draft.isValid || editing.isSaving)
        }
    }

    #endif

    private func commitSave() async {
        do {
            _ = try await editing.save(draft)
            await onSaved()
            dismiss()
        } catch {
            // The model already surfaced the error text inline.
        }
    }
}

#if os(macOS)

// MARK: - macOS

private extension ContactEditorView {
    var platformBody: some View {
        BrevDialog(editorTitle, systemImage: "person.crop.circle") {
            VStack(alignment: .leading, spacing: BrevSpacing.lg) {
                // Save failures surface at the top of the form so a conflict on
                // a long contact is visible without scrolling to the notes.
                if let lastError = editing.lastError {
                    BrevInlineStatus(message: lastError, tone: .danger, lineLimit: nil)
                }
                photoSection
                nameFields
                if editing.targets(for: draft).count > 1 {
                    BrevFormField(String(localized: "Address book", bundle: .module)) {
                        targetSection.labelsHidden()
                    }
                }
                valueFields(
                    title: String(localized: "Email", bundle: .module),
                    placeholder: String(localized: "name@example.com", bundle: .module),
                    addTitle: String(localized: "Add email", bundle: .module),
                    kinds: ContactKind.email,
                    fields: $draft.emails
                )
                valueFields(
                    title: String(localized: "Phone", bundle: .module),
                    placeholder: String(localized: "+47 000 00 000", bundle: .module),
                    addTitle: String(localized: "Add phone", bundle: .module),
                    kinds: ContactKind.phone,
                    fields: $draft.phones
                )
                valueFields(
                    title: String(localized: "Websites", bundle: .module),
                    placeholder: String(localized: "https://example.com", bundle: .module),
                    addTitle: String(localized: "Add website", bundle: .module),
                    kinds: ContactKind.website,
                    fields: $draft.urls
                )
                dateFields
                addressFields
                groupFields
                BrevFormField(String(localized: "Notes", bundle: .module)) {
                    TextEditor(text: $draft.note)
                        .brevTextArea(String(localized: "Notes", bundle: .module))
                }
            }
        } footer: {
            BrevDialogActions(
                cancelTitle: String(localized: "Cancel", bundle: .module),
                confirmTitle: draft.isEditing
                    ? String(localized: "Save", bundle: .module)
                    : String(localized: "Add Contact", bundle: .module),
                canConfirm: draft.isValid && !editing.isSaving,
                canCancel: !editing.isSaving,
                onCancel: { dismiss() },
                onConfirm: { Task { await commitSave() } }
            )
        }
        .brevDialogSize(width: 500, maxHeight: 680)
    }

    var nameFields: some View {
        Grid(alignment: .topLeading, horizontalSpacing: BrevSpacing.md, verticalSpacing: BrevSpacing.lg) {
            GridRow {
                textField(String(localized: "First name", bundle: .module), text: $draft.givenName)
                textField(String(localized: "Last name", bundle: .module), text: $draft.familyName)
            }
            GridRow {
                textField(
                    String(localized: "Organization", bundle: .module),
                    prompt: String(localized: "Company", bundle: .module),
                    text: $draft.organization
                )
                textField(
                    String(localized: "Job title", bundle: .module),
                    prompt: String(localized: "Role", bundle: .module),
                    text: $draft.jobTitle
                )
            }
            GridRow {
                textField(
                    String(localized: "Nickname", bundle: .module),
                    prompt: String(localized: "Optional", bundle: .module),
                    text: $draft.nickname
                )
                Color.clear.frame(height: 1)
            }
        }
    }

    func textField(_ title: String, prompt: String? = nil, text: Binding<String>) -> some View {
        BrevFormField(title) {
            BrevTextField(title, text: text, prompt: prompt ?? "")
                .labelsHidden()
        }
    }

    /// Email addresses, phone numbers and links: a kind, a value and a remove
    /// button per entry.
    func valueFields(
        title: String,
        placeholder: String,
        addTitle: String,
        kinds: [String],
        fields: Binding<[PIMContactField]>
    ) -> some View {
        BrevFormField(title) {
            VStack(alignment: .leading, spacing: BrevSpacing.sm) {
                ForEach(Array(fields.wrappedValue.enumerated()), id: \.offset) { index, _ in
                    BrevRemovableRow(removeLabel: removeLabel(title)) {
                        fields.wrappedValue.remove(at: index)
                    } content: {
                        HStack(spacing: BrevSpacing.sm) {
                            kindField(kinds, labelBinding(for: fields, at: index))
                            BrevTextField(placeholder, text: valueBinding(for: fields, at: index))
                                .disableAutocorrection(true)
                                .accessibilityLabel(Text(verbatim: title))
                        }
                    }
                }
                BrevAddRowButton(addTitle) {
                    fields.wrappedValue.append(PIMContactField(label: nil, value: ""))
                }
            }
        }
    }

    var dateFields: some View {
        BrevFormField(String(localized: "Dates", bundle: .module)) {
            VStack(alignment: .leading, spacing: BrevSpacing.sm) {
                ForEach(Array(draft.dates.enumerated()), id: \.offset) { index, _ in
                    BrevRemovableRow(removeLabel: removeLabel(String(localized: "Date", bundle: .module))) {
                        draft.dates.remove(at: index)
                    } content: {
                        HStack(spacing: BrevSpacing.sm) {
                            kindField(ContactKind.date, dateLabelBinding(at: index))
                            DatePicker(
                                String(localized: "Date", bundle: .module),
                                selection: dateBinding(at: index),
                                displayedComponents: .date
                            )
                            // PIMContactDate.date and withDate both use the current calendar.
                            .environment(\.timeZone, Calendar.current.timeZone)
                            .labelsHidden()
                            Toggle(String(localized: "Include the year", bundle: .module), isOn: yearBinding(at: index))
                        }
                    }
                }
                BrevAddRowButton(String(localized: "Add date", bundle: .module), action: addDate)
            }
        }
    }

    var addressFields: some View {
        BrevFormField(String(localized: "Addresses", bundle: .module)) {
            VStack(alignment: .leading, spacing: BrevSpacing.sm) {
                ForEach(Array(draft.addresses.enumerated()), id: \.offset) { index, _ in
                    VStack(alignment: .leading, spacing: BrevSpacing.sm) {
                        BrevRemovableRow(
                            removeLabel: removeLabel(String(localized: "Address", bundle: .module))
                        ) {
                            draft.addresses.remove(at: index)
                        } content: {
                            HStack(spacing: BrevSpacing.sm) {
                                kindField(ContactKind.address, addressLabelBinding(at: index))
                                addressField(String(localized: "Street", bundle: .module), index, \.street)
                            }
                        }
                        HStack(spacing: BrevSpacing.sm) {
                            addressField(String(localized: "Postal code", bundle: .module), index, \.postalCode)
                                .frame(width: 110)
                            addressField(String(localized: "City", bundle: .module), index, \.city)
                        }
                        HStack(spacing: BrevSpacing.sm) {
                            addressField(String(localized: "Region", bundle: .module), index, \.region)
                            addressField(String(localized: "Country", bundle: .module), index, \.country)
                        }
                    }
                    if index < draft.addresses.count - 1 { BrevDivider() }
                }
                BrevAddRowButton(String(localized: "Add address", bundle: .module)) {
                    draft.addresses.append(PIMContactAddress())
                }
            }
        }
    }

    func addressField(
        _ title: String,
        _ index: Int,
        _ keyPath: WritableKeyPath<PIMContactAddress, String?>
    ) -> some View {
        BrevTextField(title, text: addressBinding(at: index, keyPath))
    }

    /// Google groups are switches over the account's groups. CardDAV groups are
    /// words separated by commas.
    @ViewBuilder
    var groupFields: some View {
        if let groupSource, groupSource.provider == .google {
            let groups = editing.editableGroups(for: groupSource.id)
            if !groups.isEmpty {
                BrevFormField(String(localized: "Groups", bundle: .module)) {
                    VStack(alignment: .leading, spacing: BrevSpacing.xs) {
                        ForEach(groups) { group in
                            Toggle(group.displayName, isOn: groupBinding(group.providerKey))
                        }
                    }
                }
            }
        } else if groupSource?.provider == .cardDAV {
            textField(
                String(localized: "Groups", bundle: .module),
                prompt: String(localized: "Comma-separated", bundle: .module),
                text: categoriesBinding
            )
        }
    }

    /// What kind of entry this is. The width keeps the values in one line.
    func kindField(_ kinds: [String], _ kind: Binding<String>) -> some View {
        ContactKindMenu(kinds: kinds, kind: kind)
            .frame(width: 96, alignment: .leading)
    }
}
#endif

private extension Array {
    /// Safe subscript for indexed editor rows — a stale index reads
    /// nil instead of trapping.
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
