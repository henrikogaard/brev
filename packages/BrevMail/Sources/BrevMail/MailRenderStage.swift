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

/// Defers each mailbox construction stage until SwiftUI evaluates its body.
/// Computed `some View` properties alone still construct one deeply nested
/// value on the caller's stack. Release builds exceeded the iPhone's 1 MiB
/// stack at launch; a fixed-size boundary lets each stage unwind first.
///
/// The erasure also keeps each stage's type short. Without it, macOS
/// resolved the whole window's nested generic type at launch, which cost
/// about 0.3 s of Swift metadata lookup (#269). Each stage's content type is
/// fixed, so SwiftUI still updates the erased subtree in place. Use it only
/// at such stable boundaries, never around individual list rows: the List
/// then resolves every row to find its traits (about 4 s more at 10k rows).
struct MailRenderStage: View {
    private let content: () -> AnyView

    init(@ViewBuilder content: @escaping () -> some View) {
        self.content = { AnyView(content()) }
    }

    var body: some View { content() }
}

/// Runs an action when a navigation value changes, reading the value in its own
/// body. A view that calls `onChange(of: navigation.value)` reads the value in
/// its own body, so each change re-runs that body and every stage below it. For
/// a value such as the last local read change, that re-ran the whole message
/// list once per message marked read (#269).
struct NavigationValueObserver<Value: Equatable>: ViewModifier {
    let navigation: MailNavigationState
    let value: KeyPath<MailNavigationState, Value>
    let action: (Value) -> Void

    func body(content: Content) -> some View {
        content.onChange(of: navigation[keyPath: value]) { _, newValue in action(newValue) }
    }
}

extension View {
    /// Runs `action` with the new value when `value` of `navigation` changes,
    /// without making the caller's body depend on it (see `NavigationValueObserver`).
    func onNavigationChange<Value: Equatable>(
        of value: KeyPath<MailNavigationState, Value>,
        in navigation: MailNavigationState,
        perform action: @escaping (Value) -> Void
    ) -> some View {
        modifier(NavigationValueObserver(navigation: navigation, value: value, action: action))
    }
}
