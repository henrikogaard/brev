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

@testable import BrevMail
import Foundation
import Testing

@Suite("Compose HTML publication")
struct ComposeHTMLPublicationTests {
    @Test("a long draft waits for a pause; a short one keeps the usual delay")
    func delayFollowsCost() {
        #expect(ComposeHTMLPublicationPolicy.delay(afterSerializing: .milliseconds(1)) == 50_000_000)
        #expect(ComposeHTMLPublicationPolicy.delay(afterSerializing: .milliseconds(12)) == 300_000_000)
        #expect(ComposeHTMLPublicationPolicy.delay(afterSerializing: .seconds(2)) == 750_000_000)
    }

    @Test("rapid editor updates coalesce to the newest pending snapshot")
    func rapidUpdatesCoalesceToNewestPendingSnapshot() {
        var state = ComposeDebouncedPublicationState<String>()

        let first = state.schedule("first")
        let latest = state.schedule("latest")

        #expect(state.takePending(for: first) == nil)
        #expect(state.takePending(for: latest) == "latest")
    }

    @Test("flush publishes the pending snapshot and invalidates delayed work")
    func flushPublishesPendingSnapshotAndInvalidatesDelayedWork() {
        var state = ComposeDebouncedPublicationState<String>()
        let generation = state.schedule("before send")

        #expect(state.flush() == "before send")
        #expect(state.takePending(for: generation) == nil)
        #expect(state.flush() == nil)
    }

    @Test("controller flush publishes before a delayed task can run")
    @MainActor
    func controllerFlushPublishesBeforeDelayedTaskCanRun() {
        var published: [String] = []
        let controller = ComposeHTMLPublicationController<String>(
            delayNanoseconds: .max,
            serialize: { "html:\($0)" },
            publish: { published.append($0) }
        )

        controller.schedule("latest")
        controller.flush()

        #expect(published == ["html:latest"])
    }

    @Test("producer thunk is only invoked when the debounce fires")
    @MainActor
    func producerThunkDefersSnapshotMaterialization() {
        var produced = 0
        var published: [String] = []
        let controller = ComposeHTMLPublicationController<String>(
            delayNanoseconds: .max,
            serialize: { "html:\($0)" },
            publish: { published.append($0) }
        )

        // Scheduling must not materialize the snapshot — that would pay a
        // full attributed-string copy per keystroke.
        controller.schedule(produce: {
            produced += 1
            return "latest"
        })
        #expect(produced == 0)

        controller.flush()
        #expect(produced == 1)
        #expect(published == ["html:latest"])
    }

    @Test("unchanged serializations are not republished")
    @MainActor
    func unchangedSerializationsAreNotRepublished() {
        var published: [String] = []
        let controller = ComposeHTMLPublicationController<String>(
            delayNanoseconds: .max,
            serialize: { "html:\($0)" },
            publish: { published.append($0) }
        )

        controller.schedule("body")
        controller.flush()
        controller.schedule("body")
        controller.flush()

        #expect(published == ["html:body"])
    }

    @Test("Publication preserves a literal change between equivalent Unicode spellings")
    @MainActor
    func unicodePublication() {
        var published: [String] = []
        let controller = ComposeHTMLPublicationController<String>(
            delayNanoseconds: .max, serialize: { $0 }, publish: { published.append($0) }
        )
        for text in ["Cafe\u{301}", "Caf\u{E9}", "Caf\u{E9}"] {
            controller.schedule(text)
            controller.flush()
        }
        #expect(published.map { Array($0.utf16) } == [Array("Cafe\u{301}".utf16), Array("Caf\u{E9}".utf16)])
    }

    @Test("cancel clears the last-published marker so re-entry republishes")
    @MainActor
    func cancelClearsLastPublishedMarker() {
        var published: [String] = []
        let controller = ComposeHTMLPublicationController<String>(
            delayNanoseconds: .max,
            serialize: { "html:\($0)" },
            publish: { published.append($0) }
        )

        controller.schedule("body")
        controller.flush()
        // Leaving rich mode clears the binding through the cancel path; the
        // same content must publish again when rich mode re-engages.
        controller.cancel()
        controller.schedule("body")
        controller.flush()

        #expect(published == ["html:body", "html:body"])
    }

    @Test("HTML for text that Brev has just replaced is dropped, and the replacement is published")
    @MainActor
    func staleTextIsNotPublished() async throws {
        var showsNewText = false
        var checks = 0
        var published: [String] = []
        let controller = ComposeHTMLPublicationController<String>(
            delayNanoseconds: 0,
            isCurrent: {
                checks += 1
                return showsNewText
            },
            serialize: { $0 },
            publish: { published.append($0) }
        )
        controller.schedule("snippet")
        // Publishing would follow the check at once, before this test runs again.
        for _ in 0 ..< 400 where checks == 0 {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(checks == 1)
        #expect(published.isEmpty)

        showsNewText = true
        controller.schedule("full quote")
        for _ in 0 ..< 200 where published.isEmpty {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(published == ["full quote"])
    }

    @Test("saving at once doesn't publish HTML for text that Brev has just replaced")
    @MainActor
    func staleTextIsNotFlushed() {
        var published: [String] = []
        let controller = ComposeHTMLPublicationController<String>(
            isCurrent: { false }, serialize: { $0 }, publish: { published.append($0) }
        )
        controller.schedule("snippet")
        controller.flush()
        #expect(published.isEmpty)
    }

    @Test("publication debounce stays below one interactive frame budget")
    func publicationDebounceStaysBounded() {
        #expect(ComposeHTMLPublicationPolicy.debounceNanoseconds <= 100_000_000)
        #expect(ComposeHTMLPublicationPolicy.debounceNanoseconds > 0)
    }
}
