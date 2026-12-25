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

/// A binding made of closures, for a view that also reads the environment.
///
/// SwiftUI counts `Binding(get:set:)` and `.constant` as changed whenever anything in
/// the environment changes. The view then redraws, and in the iPhone list and reader
/// that asks for a new layout, which changes the environment again without end.
/// SwiftUI doesn't look inside this wrapper. The view follows the value through its
/// parent, which reads it when it makes the binding.
/// Do not use it for `$state`: a parent that never reads the state brings no new value.
@propertyWrapper
struct StableBinding<Value> {
    let projectedValue: Binding<Value>

    init(_ binding: Binding<Value>) {
        projectedValue = binding
    }

    var wrappedValue: Value {
        get { projectedValue.wrappedValue }
        nonmutating set { projectedValue.wrappedValue = newValue }
    }
}
