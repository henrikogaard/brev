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
import SwiftUI

/// The dialog on the Mac, or the sheet on iPhone and iPad, around the fields of
/// one thing being edited, with Cancel and Save.
struct SettingsEditorDialog<Fields: View>: View {
    let title: String
    let systemImage: String
    /// The least height of the Mac dialog.
    let height: CGFloat
    let idealHeight: CGFloat
    var isSaving = false
    /// Whether the fields are a page on the Settings stack on iPhone, which has a back button instead of Cancel.
    var isPushed = false
    let canSave: Bool
    let onCancel: () -> Void
    let onSave: () -> Void
    @ViewBuilder let fields: Fields

    private var saveTitle: String {
        isSaving ? String(localized: "Saving…", bundle: .module) : String(localized: "Save", bundle: .module)
    }

    #if os(macOS)
    var body: some View {
        BrevDialog(title, systemImage: systemImage) {
            fields
        } footer: {
            BrevDialogActions(
                cancelTitle: String(localized: "Cancel", bundle: .module),
                confirmTitle: saveTitle,
                canConfirm: canSave,
                onCancel: onCancel,
                onConfirm: onSave
            )
        }
        .frame(minWidth: 520, idealWidth: 560, minHeight: height, idealHeight: idealHeight)
    }
    #else
    var body: some View {
        if isPushed {
            page
        } else {
            NavigationStack { page }
        }
    }

    private var page: some View {
        fields
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !isPushed {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(String(localized: "Cancel", bundle: .module), action: onCancel)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(saveTitle, action: onSave).disabled(!canSave)
                }
            }
    }
    #endif
}
