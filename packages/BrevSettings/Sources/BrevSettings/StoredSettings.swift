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
import Foundation
import SwiftUI

/// Settings that are kept in `UserDefaults` as one value.
protocol PersistedSettings {
    static func load(from defaults: UserDefaults) -> Self
    func save(to defaults: UserDefaults)
}

extension MailboxViewSettings: PersistedSettings {}
extension InboxClassificationSettings: PersistedSettings {}
extension FolderPreferences: PersistedSettings {}
extension ComposeSettings: PersistedSettings {}
extension RecipientSuggestionSettings: PersistedSettings {}
extension NotificationSettings: PersistedSettings {}
extension SignInCodeSettings: PersistedSettings {}
extension AvatarPrivacySettings: PersistedSettings {}
extension AgentAccessSettings: PersistedSettings {}
extension SpotlightIndexingSettings: PersistedSettings {}
extension FetchScheduleSettings: PersistedSettings {}
extension PreferenceSyncSettings: PersistedSettings {}
extension UpdateSettings: PersistedSettings {}
extension VIPSenderSettings: PersistedSettings {}
extension FollowUpSettings: PersistedSettings {}
extension BlockedSendersSettings: PersistedSettings {}
extension RemoteContentPolicy: PersistedSettings {}
extension LocalRulesSettings: PersistedSettings {}
extension WindowAppearancePreferences: PersistedSettings {}
extension BrowserSettings: PersistedSettings {
    static func load(from defaults: UserDefaults) -> BrowserSettings { load(from: defaults, scope: nil) }
    func save(to defaults: UserDefaults) { save(to: defaults, scope: nil) }
}

/// Stored settings on a page. `$settings.quotePlacement` is the binding of one choice.
///
/// Several pages show parts of the same settings, and on iPhone a page stays
/// open below the one it leads to. A choice is therefore saved on top of what is
/// stored at that moment, so an open page never puts old values back.
@propertyWrapper
struct StoredSettings<Value: PersistedSettings>: DynamicProperty {
    @State private var value: Value
    private let defaults: UserDefaults

    init(_ store: SettingsPersistenceStore) {
        defaults = store.defaults
        _value = State(initialValue: Value.load(from: store.defaults))
    }

    var wrappedValue: Value { value }

    var projectedValue: Choices { Choices(settings: self) }

    /// The bindings of a group of stored settings, and changes that are more than one choice.
    @dynamicMemberLookup
    struct Choices {
        fileprivate let settings: StoredSettings

        subscript<Choice>(dynamicMember keyPath: WritableKeyPath<Value, Choice>) -> Binding<Choice> {
            let settings = settings
            return Binding(
                get: { settings.value[keyPath: keyPath] },
                set: { choice in settings.projectedValue.update { $0[keyPath: keyPath] = choice } }
            )
        }

        /// Changes what is stored now and saves it.
        func update(_ change: (inout Value) -> Void) {
            var stored = Value.load(from: settings.defaults)
            change(&stored)
            stored.save(to: settings.defaults)
            settings.value = stored
        }

        /// Shows what another page, window or device has stored since.
        func reload() {
            settings.value = Value.load(from: settings.defaults)
        }
    }
}

extension Binding {
    /// Runs `action` with each new choice, after it is stored.
    func onSet(_ action: @escaping (Value) -> Void) -> Binding<Value> {
        Binding(
            get: { wrappedValue },
            set: { choice in
                wrappedValue = choice
                action(choice)
            }
        )
    }
}
