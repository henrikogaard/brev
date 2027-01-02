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

/// Isolates live editor cursor/selection updates from `ComposeView.body` so
/// caret movement (`selectedRange.length == 0`) never invalidates the parent
/// compose view hierarchy, and selection highlights only invalidate AI menu
/// scopes that explicitly observe `selection`.
@MainActor
@Observable
final class ComposeBodyCursorBox {
    private(set) var selection: ComposeBodyTextSelection?
    private(set) var hasInsertionPoint = false

    @ObservationIgnored
    private var insertionPointStorage: ComposeBodyInsertionPoint?

    var insertionPoint: ComposeBodyInsertionPoint? {
        get {
            _ = hasInsertionPoint
            return insertionPointStorage
        }
        set {
            insertionPointStorage = newValue
            let nextHas = newValue != nil
            if hasInsertionPoint != nextHas {
                hasInsertionPoint = nextHas
            }
        }
    }

    func setSelection(_ next: ComposeBodyTextSelection?) {
        guard selection != next else { return }
        selection = next
    }
}

/// Fast O(1) check whether two Swift `String` values share identical contiguous UTF-8 storage.
func composeStringsShareStorage(_ lhs: String, _ rhs: String) -> Bool {
    guard lhs.utf8.count == rhs.utf8.count else { return false }
    if lhs.isEmpty { return true }
    let matched: Bool? = lhs.utf8.withContiguousStorageIfAvailable { lhsBuf in
        rhs.utf8.withContiguousStorageIfAvailable { rhsBuf in
            lhsBuf.baseAddress == rhsBuf.baseAddress && lhsBuf.count == rhsBuf.count
        } ?? false
    }
    return matched ?? false
}

/// Storage changes matter even for canonically equivalent text. The native editor uses UTF-16 ranges.
struct ComposeEditorBody: Equatable {
    var text: String
    var html: String?

    static func == (lhs: Self, rhs: Self) -> Bool {
        guard lhs.text.utf16.elementsEqual(rhs.text.utf16) else { return false }
        switch (lhs.html, rhs.html) {
        case (nil, nil): return true
        case (.some(let left), .some(let right)): return left.utf16.elementsEqual(right.utf16)
        default: return false
        }
    }
}

/// Bounds rich-editor HTML publication so selection and typing updates can
/// coalesce without delaying the editor's visible text or selection state.
enum ComposeHTMLPublicationPolicy {
    /// A short window keeps the published draft body fresh while avoiding a
    /// full attributed-string walk for every SwiftUI update.
    static let debounceNanoseconds: UInt64 = 50_000_000

    /// A long draft takes longer to turn into HTML, and doing that between every two keys makes
    /// typing stutter. Wait for a pause that keeps it to about 4% of the time, at most 0.75 s.
    static func delay(afterSerializing cost: Duration, minimum: UInt64 = debounceNanoseconds) -> UInt64 {
        let parts = cost.components
        let nanoseconds = Double(parts.seconds) * 1e9 + Double(parts.attoseconds) / 1e9
        return max(minimum, UInt64(min(750_000_000, max(0, nanoseconds * 25))))
    }
}

/// Deterministic state machine for a debounced publication stream.
///
/// The editor owns the wall-clock task; this value type owns generation and
/// pending-value semantics so coalescing and flush behavior stay testable
/// without sleeping in tests.
struct ComposeDebouncedPublicationState<Value> {
    private(set) var generation: UInt64 = 0
    private var pendingValue: Value?

    /// Replaces the pending value and returns its generation token.
    mutating func schedule(_ value: Value) -> UInt64 {
        generation &+= 1
        pendingValue = value
        return generation
    }

    /// Takes a value only when the generation is still current.
    mutating func takePending(for generation: UInt64) -> Value? {
        guard self.generation == generation else { return nil }
        defer { pendingValue = nil }
        return pendingValue
    }

    /// Takes the newest value immediately and invalidates delayed work.
    mutating func flush() -> Value? {
        let value = pendingValue
        pendingValue = nil
        generation &+= 1
        return value
    }

    /// Whether a delayed serializer result may still be published.
    func isCurrent(_ generation: UInt64) -> Bool {
        self.generation == generation
    }
}

/// Main-actor bridge that coalesces rich HTML serialization and supports a
/// synchronous flush before a draft is saved or sent.
final class ComposeHTMLPublicationController<Value> {
    /// The pending payload is a producer, not a snapshot: building the value
    /// (a full attributed-string copy for the rich editor) is only paid when
    /// the debounce actually fires, not on every keystroke or SwiftUI update.
    private var state = ComposeDebouncedPublicationState<() -> Value>()
    private var publicationTask: Task<Void, Never>?
    private var lastPublished: String?
    private let isCurrent: () -> Bool
    private let serialize: (Value) -> String
    private let publish: (String) -> Void
    private let minimumDelay: UInt64
    private(set) var delayNanoseconds: UInt64

    /// Creates a debounced publication controller.
    /// - Parameter isCurrent: Whether the editor shows the text SwiftUI holds. Right after Brev replaces the
    ///   body itself it still shows the old one. Its HTML would then pass for the HTML of the new text, so it is
    ///   dropped: the replacement schedules its own publication.
    init(
        delayNanoseconds: UInt64 = ComposeHTMLPublicationPolicy.debounceNanoseconds,
        isCurrent: @escaping () -> Bool = { true },
        serialize: @escaping (Value) -> String,
        publish: @escaping (String) -> Void
    ) {
        minimumDelay = delayNanoseconds
        self.delayNanoseconds = delayNanoseconds
        self.isCurrent = isCurrent
        self.serialize = serialize
        self.publish = publish
    }

    /// Schedules the newest editor snapshot for publication. The producer is
    /// invoked only if this generation survives the debounce window.
    func schedule(produce value: @escaping () -> Value) {
        let generation = state.schedule(value)
        publicationTask?.cancel()
        publicationTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: self?.delayNanoseconds ?? 0)
            } catch {
                return
            }
            guard let self,
                  !Task.isCancelled,
                  let pending = state.takePending(for: generation),
                  isCurrent() else {
                return
            }
            let serialized = timedSerialize(pending())
            guard !Task.isCancelled, state.isCurrent(generation) else { return }
            publishIfChanged(serialized)
        }
    }

    /// Schedules an already-materialized snapshot for publication.
    func schedule(_ value: Value) {
        schedule(produce: { value })
    }

    /// Publishes the newest pending snapshot synchronously for save/send.
    func flush() {
        publicationTask?.cancel()
        publicationTask = nil
        guard let pending = state.flush(), isCurrent() else { return }
        publishIfChanged(timedSerialize(pending()))
    }

    private func timedSerialize(_ value: Value) -> String {
        let clock = ContinuousClock()
        let start = clock.now
        let html = serialize(value)
        delayNanoseconds = ComposeHTMLPublicationPolicy.delay(afterSerializing: clock.now - start, minimum: minimumDelay)
        return html
    }

    /// Cancels delayed work and drops any unpublished snapshot.
    func cancel() {
        publicationTask?.cancel()
        publicationTask = nil
        _ = state.flush()
        // The caller clears the published value itself (e.g. leaving rich
        // mode), so the next publication must not be skipped as unchanged.
        lastPublished = nil
    }

    /// Skips redundant binding writes when serialization produced the exact
    /// HTML that is already published.
    private func publishIfChanged(_ serialized: String) {
        guard lastPublished?.utf16.elementsEqual(serialized.utf16) != true else { return }
        lastPublished = serialized
        publish(serialized)
    }

    deinit {
        publicationTask?.cancel()
    }
}

/// Shared reference used by ComposeView to flush the active platform editor.
final class ComposeHTMLPublicationFlushBox {
    var flush: (() -> Void)?

    /// Flushes the active editor when one is mounted.
    func performFlush() {
        flush?()
    }
}
