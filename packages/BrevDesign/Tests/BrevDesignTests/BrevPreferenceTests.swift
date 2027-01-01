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

@testable import BrevDesign
import Foundation
import SwiftUI
import Testing
#if os(macOS)
import AppKit
#endif

@MainActor
@Suite("Saved settings in views")
struct BrevPreferenceTests {
    private enum Choice: String { case first, second }

    private func store() throws -> UserDefaults {
        let name = "BrevPreferenceTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test("Reads the default until a value is saved, then follows the store")
    func followsStore() throws {
        let defaults = try store()
        let flag = BrevPreference(wrappedValue: true, "test.flag", store: defaults)
        let count = BrevPreference(wrappedValue: 3, "test.count", store: defaults)
        let choice = BrevPreference(wrappedValue: Choice.first, "test.choice", store: defaults)
        let text = BrevPreference<String?>("test.text", store: defaults)
        #expect(flag.wrappedValue)
        #expect(count.wrappedValue == 3)
        #expect(choice.wrappedValue == .first)
        #expect(text.wrappedValue == nil)

        defaults.set(false, forKey: "test.flag")
        defaults.set(0, forKey: "test.count")
        defaults.set("second", forKey: "test.choice")
        defaults.set("saved", forKey: "test.text")
        #expect(!flag.wrappedValue)
        #expect(count.wrappedValue == 0)
        #expect(choice.wrappedValue == .second)
        #expect(text.wrappedValue == "saved")

        defaults.set("unknown", forKey: "test.choice")
        defaults.removeObject(forKey: "test.flag")
        #expect(choice.wrappedValue == .first)
        #expect(flag.wrappedValue)
    }

    @Test("Saves through the property and its binding, and removes an empty optional")
    func saves() throws {
        let defaults = try store()
        let choice = BrevPreference(wrappedValue: Choice.first, "test.choice", store: defaults)
        let text = BrevPreference<String?>("test.text", store: defaults)
        choice.projectedValue.wrappedValue = .second
        text.wrappedValue = "saved"
        #expect(defaults.string(forKey: "test.choice") == "second")
        #expect(choice.wrappedValue == .second)
        #expect(defaults.string(forKey: "test.text") == "saved")
        text.wrappedValue = nil
        #expect(defaults.object(forKey: "test.text") == nil)
    }

    @Test("Follows a write from another thread")
    func followsBackgroundWrite() async throws {
        let defaults = try store()
        let flag = BrevPreference(wrappedValue: false, "test.flag", store: defaults)
        #expect(!flag.wrappedValue)
        nonisolated(unsafe) let shared = defaults
        await Task.detached { shared.set(true, forKey: "test.flag") }.value
        for _ in 0 ..< 100 where !flag.wrappedValue {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(flag.wrappedValue)
    }

    /// Holds the main thread, so that no refresh runs before every write is done.
    private func writeInBackground(to defaults: UserDefaults) {
        nonisolated(unsafe) let shared = defaults
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            for value in 3 ... 50 {
                shared.set(value, forKey: "test.count")
            }
            done.signal()
        }
        done.wait()
    }

    @Test("A write reads only the settings of its own store, and many writes in a row are read once")
    func readsOnlyTheWrittenStore() async throws {
        final class Reads { var count = 0 }
        let (written, other) = try (store(), store())
        let (writtenReads, otherReads) = (Reads(), Reads())
        func track(_ defaults: UserDefaults, _ reads: Reads) -> BrevPreferenceEntry<Int> {
            BrevPreferenceCenter.shared.entry(for: "test.count", in: defaults, coding: .scalar {
                reads.count += 1
                return $0.integer(forKey: $1)
            })
        }
        written.set(1, forKey: "test.count")
        other.set(1, forKey: "test.count")
        let entry = track(written, writtenReads)
        _ = track(other, otherReads)
        (writtenReads.count, otherReads.count) = (0, 0)

        written.set(2, forKey: "test.count")
        #expect(entry.value == 2)
        #expect(writtenReads.count == 1)

        writeInBackground(to: written)
        for _ in 0 ..< 100 where entry.value != 50 {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(entry.value == 50)
        #expect(writtenReads.count == 2)
        #expect(otherReads.count == 0)
    }

    #if os(macOS)
    private final class Counter { var updates = 0 }

    private struct Probe: View {
        @BrevPreference("test.dotted.key") private var value = "a"
        let counter: Counter

        var body: some View {
            counter.updates += 1
            return Text(value)
        }
    }

    @Test("A view is updated for its own setting and not for any other")
    func updatesOnlyForOwnSetting() throws {
        let defaults = try store()
        let counter = Counter()
        let host = NSHostingView(rootView: VStack {
            ForEach(0 ..< 20, id: \.self) { _ in Probe(counter: counter) }
        }.brevPreferenceStore(defaults))
        host.frame = NSRect(x: 0, y: 0, width: 300, height: 800)
        func settle() {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            host.layoutSubtreeIfNeeded()
        }
        settle()
        #expect(counter.updates >= 20)

        defaults.set("a", forKey: "test.dotted.key")
        settle()

        counter.updates = 0
        defaults.set(1, forKey: "test.other.key")
        defaults.set("a", forKey: "test.dotted.key")
        defaults.removeObject(forKey: "test.missing.key")
        settle()
        #expect(counter.updates == 0)

        defaults.set("b", forKey: "test.dotted.key")
        settle()
        #expect(counter.updates == 20)
    }
    #endif
}
