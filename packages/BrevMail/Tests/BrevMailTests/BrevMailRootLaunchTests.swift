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

#if canImport(UIKit)
import BrevBackend
@testable import BrevMail
import BrevThemes
import Darwin
import SwiftUI
import UIKit
import XCTest

/// Exercises the mailbox launch path with the stack budget from the device crash.
final class BrevMailRootLaunchTests: XCTestCase {
    @MainActor
    func testMailboxFitsPhoneMainThreadStack() throws {
        // Simulator normally has an 8 MiB main-thread stack. Build 6 overflowed
        // the physical phone's 1 MiB stack before its first mailbox frame.
        // A temporary guard page makes that failure reproducible in Release
        // simulator tests without changing application code or thread affinity.
        let restoreStack = try installPhoneStackGuard()
        defer { restoreStack() }

        let root = BrevMailRootView(backend: MockBackend(), onChangeTheme: { _ in })
            .brevTheme(.brevMonoLight)
        let host = UIHostingController(rootView: root)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }
        host.view.setNeedsLayout()
        host.view.layoutIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertGreaterThan(host.view.bounds.width, 0)
        XCTAssertFalse(host.view.subviews.isEmpty)
    }

    @MainActor
    func testRemovedHingeObserverCannotOverwriteTheNewSection() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 951, height: 669))
        let observer = HingeDivisionRegionObserver.HingeDivisionObserverView()
        observer.frame = window.bounds
        var observations: [HingeDivisionObservation] = []
        observer.onChange = { observations.append($0) }
        window.addSubview(observer)
        observer.removeFromSuperview()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertTrue(observations.isEmpty)

        window.addSubview(observer)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(observations.last?.containerSize, window.bounds.size)
    }

    @MainActor
    func testUnfoldAndRefoldFitPhoneMainThreadStack() throws {
        let restoreStack = try installPhoneStackGuard()
        defer { restoreStack() }
        let root = BrevMailRootView(backend: MockBackend(), onChangeTheme: { _ in })
            .brevTheme(.brevMonoLight)
        let host = UIHostingController(rootView: root)
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 466, height: 678))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true; window.rootViewController = nil }

        func settle() {
            window.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        }
        host.traitOverrides.horizontalSizeClass = .compact
        settle()
        let observation = try XCTUnwrap(hingeObserver(in: host.view, reader: false)?.onChange)
        for (width, height) in [(951.0, 669.0), (669.0, 951.0)] {
            host.traitOverrides.horizontalSizeClass = .regular
            window.frame.size = CGSize(width: width, height: height)
            settle()
            // Exercise the same root callback on CI phones without a physical hinge.
            let hinge = width > height
                ? CGRect(x: 455.5, y: 0, width: 40, height: height)
                : CGRect(x: 0, y: 455.5, width: width, height: 40)
            // A simulator without a hinge publishes its own empty observation
            // as the window settles. Keep supplying the simulated region until
            // the actual reader reaches the other half of the display.
            let size = CGSize(width: width, height: height)
            let deadline = Date().addingTimeInterval(5)
            var readerIsAcrossHinge = false
            repeat {
                observation(.init(containerSize: size, divisionRect: hinge))
                settle()
                if let reader = hingeObserver(in: host.view, reader: true) {
                    let frame = reader.convert(reader.bounds, to: window)
                    readerIsAcrossHinge = !frame.isEmpty && (width > height
                        ? frame.minX >= hinge.midX - 1
                        : frame.minY >= hinge.midY - 1)
                }
            } while !readerIsAcrossHinge && Date() < deadline
            XCTAssertTrue(readerIsAcrossHinge, "Reader missing across the hinge at \(size)")
        }
        host.traitOverrides.horizontalSizeClass = .compact
        window.frame.size = CGSize(width: 466, height: 678)
        observation(.empty)
        settle()
        XCTAssertNotNil(hingeObserver(in: host.view, reader: false))
    }

    @MainActor
    private func hingeObserver(in view: UIView, reader: Bool) -> HingeDivisionRegionObserver.HingeDivisionObserverView? {
        if let observer = view as? HingeDivisionRegionObserver.HingeDivisionObserverView,
           observer.syncsSplitViewTiling == reader { return observer }
        for child in view.subviews {
            if let observer = hingeObserver(in: child, reader: reader) { return observer }
        }
        return nil
    }

    @MainActor
    private func installPhoneStackGuard() throws -> () -> Void {
        XCTAssertTrue(Thread.isMainThread)
        #if targetEnvironment(simulator)
        let stackTop = UInt(bitPattern: pthread_get_stackaddr_np(pthread_self()))
        let stackSize = pthread_get_stacksize_np(pthread_self())
        let budget: UInt = 1024 * 1024
        let pageSize = Int(getpagesize())
        guard stackSize > budget else { return {} }
        let guardAddress = (stackTop - budget) & ~UInt(pageSize - 1)
        var marker = UInt8(0)
        let currentAddress = withUnsafePointer(to: &marker) { UInt(bitPattern: $0) }
        guard currentAddress > guardAddress + UInt(pageSize) + 128 * 1024 else {
            throw XCTSkip("Test harness already occupies most of the phone stack budget")
        }
        let page = try XCTUnwrap(UnsafeMutableRawPointer(bitPattern: guardAddress))
        guard mprotect(page, pageSize, PROT_NONE) == 0 else {
            XCTFail("Could not install phone-sized stack guard: \(errno)")
            return {}
        }
        return { XCTAssertEqual(mprotect(page, pageSize, PROT_READ | PROT_WRITE), 0) }
        #else
        // Physical devices already enforce the budget; never change their stack.
        return {}
        #endif
    }
}
#endif
