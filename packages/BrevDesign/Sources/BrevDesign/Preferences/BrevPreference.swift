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

import Foundation
import Observation
import os
import SwiftUI

/// A saved setting that updates a view only when that setting changes.
///
/// Use it like `@AppStorage`. SwiftUI can't follow a single setting whose key has a dot in it, so a view with
/// such an `@AppStorage` is updated at every write to any setting. Brev's keys have dots and most views read
/// at least the text size, so one unrelated write updated the whole window.
///
/// The value comes from the store given here, else from ``SwiftUICore/View/brevPreferenceStore(_:)``, else from
/// `UserDefaults.standard`.
@MainActor
@propertyWrapper
public struct BrevPreference<Value: Hashable & Sendable>: DynamicProperty {
    @Environment(\.brevPreferenceStore) private var environmentStore
    private let store: UserDefaults?
    private let key: String
    private let fallback: Value
    private let coding: BrevPreferenceCoding<Value>

    private init(key: String, fallback: Value, store: UserDefaults?, coding: BrevPreferenceCoding<Value>) {
        self.key = key
        self.fallback = fallback
        self.store = store
        self.coding = coding
    }

    private var entry: BrevPreferenceEntry<Value> {
        BrevPreferenceCenter.shared.entry(for: key, in: store ?? environmentStore, coding: coding)
    }

    public var wrappedValue: Value {
        get { entry.value ?? fallback }
        nonmutating set { entry[fallback: fallback] = newValue }
    }

    public var projectedValue: Binding<Value> {
        Bindable(entry)[dynamicMember: \.[fallback: fallback]]
    }
}

// MARK: - Supported values

/// How a value is read from and written to `UserDefaults`.
struct BrevPreferenceCoding<Value> {
    /// Returns `nil` when nothing usable is saved, so the caller's default applies.
    let read: @MainActor (UserDefaults, String) -> Value?
    /// Returns `nil` to remove the saved value.
    let encode: @MainActor (Value) -> Any?
}

extension BrevPreferenceCoding {
    /// `UserDefaults` converts a value given as a launch argument, which is always text.
    static func scalar(_ read: @escaping @MainActor (UserDefaults, String) -> Value) -> Self {
        Self(
            read: { defaults, key in defaults.object(forKey: key) == nil ? nil : read(defaults, key) },
            encode: { $0 }
        )
    }

    static func object(_ read: @escaping @MainActor (UserDefaults, String) -> Value?) -> Self {
        Self(read: read, encode: { $0 })
    }

    static func rawValue<Raw>(
        _ read: @escaping @MainActor (UserDefaults, String) -> Raw?
    ) -> Self where Value: RawRepresentable, Value.RawValue == Raw {
        Self(read: { defaults, key in read(defaults, key).flatMap(Value.init(rawValue:)) }, encode: { $0.rawValue })
    }

    static func optional<Wrapped>(_ read: @escaping @MainActor (UserDefaults, String) -> Wrapped?) -> Self
        where Value == Wrapped? {
        Self(read: { defaults, key in read(defaults, key).map(Value.some) }, encode: { $0 })
    }
}

public extension BrevPreference {
    init(wrappedValue: Value, _ key: String, store: UserDefaults? = nil) where Value == Bool {
        self.init(key: key, fallback: wrappedValue, store: store, coding: .scalar { $0.bool(forKey: $1) })
    }

    init(wrappedValue: Value, _ key: String, store: UserDefaults? = nil) where Value == Int {
        self.init(key: key, fallback: wrappedValue, store: store, coding: .scalar { $0.integer(forKey: $1) })
    }

    init(wrappedValue: Value, _ key: String, store: UserDefaults? = nil) where Value == Double {
        self.init(key: key, fallback: wrappedValue, store: store, coding: .scalar { $0.double(forKey: $1) })
    }

    init(wrappedValue: Value, _ key: String, store: UserDefaults? = nil) where Value == String {
        self.init(key: key, fallback: wrappedValue, store: store, coding: .object { $0.string(forKey: $1) })
    }

    init(wrappedValue: Value, _ key: String, store: UserDefaults? = nil) where Value == Data {
        self.init(key: key, fallback: wrappedValue, store: store, coding: .object { $0.data(forKey: $1) })
    }

    init(wrappedValue: Value, _ key: String, store: UserDefaults? = nil)
        where Value: RawRepresentable, Value.RawValue == String {
        self.init(key: key, fallback: wrappedValue, store: store, coding: .rawValue { $0.string(forKey: $1) })
    }

    init(wrappedValue: Value, _ key: String, store: UserDefaults? = nil)
        where Value: RawRepresentable, Value.RawValue == Int {
        self.init(key: key, fallback: wrappedValue, store: store, coding: .rawValue { defaults, key in
            defaults.object(forKey: key) == nil ? nil : defaults.integer(forKey: key)
        })
    }

    init(_ key: String, store: UserDefaults? = nil) where Value == String? {
        self.init(key: key, fallback: nil, store: store, coding: .optional { $0.string(forKey: $1) })
    }

    init(_ key: String, store: UserDefaults? = nil) where Value == Double? {
        self.init(key: key, fallback: nil, store: store, coding: .optional { defaults, key in
            defaults.object(forKey: key) == nil ? nil : defaults.double(forKey: key)
        })
    }
}

// MARK: - Store

private struct BrevPreferenceStoreKey: EnvironmentKey {
    static var defaultValue: UserDefaults { .standard }
}

extension EnvironmentValues {
    var brevPreferenceStore: UserDefaults {
        get { self[BrevPreferenceStoreKey.self] }
        set { self[BrevPreferenceStoreKey.self] = newValue }
    }
}

public extension View {
    /// The settings store for `@BrevPreference` and `@AppStorage` in this view and the views in it.
    func brevPreferenceStore(_ store: UserDefaults) -> some View {
        environment(\.brevPreferenceStore, store).defaultAppStorage(store)
    }
}

// MARK: - Shared values

/// One saved setting. Views that read it are updated when its value changes, and only then.
@MainActor
@Observable
final class BrevPreferenceEntry<Value: Hashable & Sendable> {
    /// The saved value, or `nil` when nothing usable is saved.
    private(set) var value: Value?

    @ObservationIgnored private let key: String
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let coding: BrevPreferenceCoding<Value>

    init(key: String, defaults: UserDefaults, coding: BrevPreferenceCoding<Value>) {
        self.key = key
        self.defaults = defaults
        self.coding = coding
        value = coding.read(defaults, key)
    }

    subscript(fallback fallback: Value) -> Value {
        get { value ?? fallback }
        set {
            if let encoded = coding.encode(newValue) {
                defaults.set(encoded, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
            refresh()
        }
    }

    func refresh() {
        let latest = coding.read(defaults, key)
        // Setting an observed property updates its readers even when the value is the same.
        if latest != value { value = latest }
    }
}

/// Keeps one ``BrevPreferenceEntry`` per setting and refreshes those of a store when it reports a write.
///
/// A write through another `UserDefaults` object for the same file isn't seen. Brev uses one object per file.
@MainActor
final class BrevPreferenceCenter {
    static let shared = BrevPreferenceCenter()

    private struct EntryKey: Hashable {
        let key: String
        let type: ObjectIdentifier
    }

    private struct Store {
        /// Kept alive, so another store can't get the same identity.
        let defaults: UserDefaults
        var entries: [EntryKey: AnyObject] = [:]
        var refreshes: [@MainActor () -> Void] = []
    }

    private var stores: [ObjectIdentifier: Store] = [:]
    /// Stores written to on another thread whose refresh has not run yet.
    private nonisolated let pending = OSAllocatedUnfairLock(initialState: Set<ObjectIdentifier>())

    private init() {
        NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: nil
        ) { [weak self] notification in
            guard let self, let defaults = notification.object as? UserDefaults else { return }
            let storeID = ObjectIdentifier(defaults)
            // A write on the main thread shows at once and keeps its animation.
            if Thread.isMainThread {
                MainActor.assumeIsolated { self.refresh(storeID) }
            } else if pending.withLock({ $0.insert(storeID).inserted }) {
                // Many writes in a row need one refresh.
                DispatchQueue.main.async {
                    self.pending.withLock { _ = $0.remove(storeID) }
                    self.refresh(storeID)
                }
            }
        }
    }

    func entry<Value>(
        for key: String, in defaults: UserDefaults, coding: BrevPreferenceCoding<Value>
    ) -> BrevPreferenceEntry<Value> {
        let storeID = ObjectIdentifier(defaults)
        let entryKey = EntryKey(key: key, type: ObjectIdentifier(Value.self))
        if let entry = stores[storeID]?.entries[entryKey] as? BrevPreferenceEntry<Value> { return entry }
        let entry = BrevPreferenceEntry(key: key, defaults: defaults, coding: coding)
        stores[storeID, default: Store(defaults: defaults)].entries[entryKey] = entry
        stores[storeID]?.refreshes.append { entry.refresh() }
        return entry
    }

    private func refresh(_ storeID: ObjectIdentifier) {
        for refresh in stores[storeID]?.refreshes ?? [] {
            refresh()
        }
    }
}
