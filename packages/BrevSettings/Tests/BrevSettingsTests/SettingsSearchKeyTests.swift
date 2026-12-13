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

#if os(macOS)
import AppKit
@testable import BrevSettings
import Testing

@Suite("Settings search keys")
struct SettingsSearchKeyTests {
    @Test("Return, Enter and the arrows are search keys")
    func plainKeys() {
        #expect(SettingsSearchKey(keyCode: 3, modifierFlags: .command) == .focus)
        #expect(SettingsSearchKey(keyCode: 36, modifierFlags: []) == .submit)
        #expect(SettingsSearchKey(keyCode: 76, modifierFlags: []) == .submit)
        #expect(SettingsSearchKey(keyCode: 125, modifierFlags: [.numericPad, .function]) == .down)
        #expect(SettingsSearchKey(keyCode: 126, modifierFlags: [.numericPad, .function]) == .up)
    }

    @Test("keys with a modifier and other keys stay with the field")
    func otherKeys() {
        #expect(SettingsSearchKey(keyCode: 125, modifierFlags: .command) == nil)
        #expect(SettingsSearchKey(keyCode: 36, modifierFlags: .shift) == nil)
        #expect(SettingsSearchKey(keyCode: 123, modifierFlags: []) == nil)
        #expect(SettingsSearchKey(keyCode: 0, modifierFlags: []) == nil)
    }
}
#endif
