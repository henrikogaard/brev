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

import SwiftUI

extension View {
    /// Shows a form for `item`: as a sheet on the Mac and iPad, and as a page pushed on the Settings stack on
    /// iPhone, where a sheet inside the Settings sheet makes SwiftUI close all of Settings (iOS 27).
    ///
    /// Attach it to a page, outside its `Form`: a navigation stack does not find a destination inside a lazy
    /// container, and a sheet on a group closes Settings (see `SettingsGroup`).
    /// - Parameter form: Gets the item and whether the form is pushed. A pushed form has no navigation stack of its
    ///   own; `SettingsEditorFrame` puts Cancel where the back button would be.
    func settingsForm<Item: Identifiable & Hashable, Form: View>(
        item: Binding<Item?>,
        @ViewBuilder form: @escaping (_ item: Item, _ isPushed: Bool) -> Form
    ) -> some View {
        modifier(SettingsFormPresentation(item: item, form: form))
    }

    /// Shows a form that needs no item, such as the one that adds something new.
    func settingsForm<Form: View>(
        isPresented: Binding<Bool>,
        @ViewBuilder form: @escaping (_ isPushed: Bool) -> Form
    ) -> some View {
        settingsForm(item: Binding(
            get: { isPresented.wrappedValue ? SettingsFormOpening() : nil },
            set: { isPresented.wrappedValue = $0 != nil }
        )) { _, isPushed in form(isPushed) }
    }
}

/// Stands in for the item of a form without one.
private struct SettingsFormOpening: Identifiable, Hashable {
    var id: Self { self }
}

private struct SettingsFormPresentation<Item: Identifiable & Hashable, Form: View>: ViewModifier {
    @Binding var item: Item?
    let form: (Item, Bool) -> Form
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif

    func body(content: Content) -> some View {
        #if os(iOS)
        content
            .navigationDestination(item: binding(pushed: true)) { form($0, true) }
            .sheet(item: binding(pushed: false)) { form($0, false) }
        #else
        content.sheet(item: $item) { form($0, false) }
        #endif
    }

    #if os(iOS)
    private func binding(pushed: Bool) -> Binding<Item?> {
        Binding(get: { (horizontalSizeClass == .compact) == pushed ? item : nil }, set: { item = $0 })
    }
    #endif
}
