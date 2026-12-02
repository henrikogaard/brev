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
#endif
import Foundation

public extension Notification.Name {
    /// Posted on `@MainActor` when macOS is about to sleep so active mail
    /// workspaces pause sleep-sensitive live streams cleanly.
    static let brevSystemWillSleep = Notification.Name("eu.brevmail.system.willSleep")

    /// Posted on `@MainActor` after macOS wake settles so active mail
    /// workspaces reconnect live streams and reconcile visible mail.
    static let brevSystemDidWake = Notification.Name("eu.brevmail.system.didWake")
}

#if os(macOS)
/// Coordinates macOS system sleep and wake transitions so sleep-sensitive live
/// streams and periodic timers pause cleanly before sleep and reconnect once
/// after wake without dark-wake or power-nap storms.
@MainActor
public final class MacSleepWakeCoordinator {
    /// Default settle delay after `didWakeNotification` to coalesce dark-wake bursts.
    public nonisolated static let defaultWakeDebounce: Duration = .milliseconds(1500)

    /// Whether the coordinator currently considers the host asleep.
    public private(set) var isSystemAsleep = false

    /// Whether sleep/wake observers are currently registered.
    public private(set) var isStarted = false

    private let notificationCenter: NotificationCenter
    private let willSleepNotificationName: Notification.Name
    private let didWakeNotificationName: Notification.Name
    private let wakeDebounceDuration: Duration
    private let onWillSleep: @MainActor () -> Void
    private let onDidWake: @MainActor () async -> Void

    private var willSleepObserver: ObserverToken?
    private var didWakeObserver: ObserverToken?
    private let pendingWakeTask = TaskBox()
    private let activeWakeTask = TaskBox()
    private var wakeGeneration = 0

    /// Creates a sleep/wake coordinator bound to `notificationCenter`.
    /// - Parameters:
    ///   - notificationCenter: Workspace notification center to observe. Defaults to `NSWorkspace.shared.notificationCenter`.
    ///   - willSleepNotificationName: Sleep notification name. Defaults to `NSWorkspace.willSleepNotification`.
    ///   - didWakeNotificationName: Wake notification name. Defaults to `NSWorkspace.didWakeNotification`.
    ///   - wakeDebounceDuration: Settle delay used to coalesce rapid duplicate wake notifications.
    ///   - onWillSleep: Invoked once when entering sleep to pause live streams and timers cleanly.
    ///   - onDidWake: Invoked after wake settles to reconnect streams, refresh deltas, and replay queued mutations.
    public init(
        notificationCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
        willSleepNotificationName: Notification.Name = NSWorkspace.willSleepNotification,
        didWakeNotificationName: Notification.Name = NSWorkspace.didWakeNotification,
        wakeDebounceDuration: Duration = defaultWakeDebounce,
        onWillSleep: @escaping @MainActor () -> Void,
        onDidWake: @escaping @MainActor () async -> Void
    ) {
        self.notificationCenter = notificationCenter
        self.willSleepNotificationName = willSleepNotificationName
        self.didWakeNotificationName = didWakeNotificationName
        self.wakeDebounceDuration = wakeDebounceDuration
        self.onWillSleep = onWillSleep
        self.onDidWake = onDidWake
    }

    /// Registers sleep and wake notification observers. Calling `start()` when already started is a no-op.
    public func start() {
        guard !isStarted else { return }
        isStarted = true
        willSleepObserver = ObserverToken(
            center: notificationCenter,
            token: notificationCenter.addObserver(
                forName: willSleepNotificationName,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handleWillSleep()
                }
            }
        )
        didWakeObserver = ObserverToken(
            center: notificationCenter,
            token: notificationCenter.addObserver(
                forName: didWakeNotificationName,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handleDidWake()
                }
            }
        )
    }

    /// Unregisters observers and cancels any pending or active wake tasks.
    public func stop() {
        isStarted = false
        willSleepObserver = nil
        didWakeObserver = nil
        wakeGeneration &+= 1
        pendingWakeTask.cancel()
        activeWakeTask.cancel()
    }

    private func handleWillSleep() {
        guard isStarted else { return }
        wakeGeneration &+= 1
        pendingWakeTask.cancel()
        activeWakeTask.cancel()
        guard !isSystemAsleep else { return }
        isSystemAsleep = true
        onWillSleep()
    }

    private func handleDidWake() {
        guard isStarted else { return }
        // Coalesce duplicate wake bursts that arrive while a wake reconnect pass is already running.
        guard !activeWakeTask.isActive else { return }
        wakeGeneration &+= 1
        let generation = wakeGeneration
        let delay = wakeDebounceDuration
        pendingWakeTask.replace(with: Task { @MainActor [weak self] in
            if delay > .zero {
                try? await Task.sleep(for: delay)
            }
            guard !Task.isCancelled, let self, isStarted, wakeGeneration == generation else {
                return
            }
            pendingWakeTask.clearWithoutCancelling()
            isSystemAsleep = false
            activeWakeTask.replace(with: Task { @MainActor [weak self] in
                guard !Task.isCancelled, let self, isStarted, wakeGeneration == generation else {
                    return
                }
                await onDidWake()
                if wakeGeneration == generation {
                    activeWakeTask.clearWithoutCancelling()
                }
            })
        })
    }

    private final class ObserverToken: @unchecked Sendable {
        private let center: NotificationCenter
        private let token: NSObjectProtocol

        init(center: NotificationCenter, token: NSObjectProtocol) {
            self.center = center
            self.token = token
        }

        deinit {
            center.removeObserver(token)
        }
    }

    private final class TaskBox: @unchecked Sendable {
        private let lock = NSLock()
        private var task: Task<Void, Never>?

        var isActive: Bool {
            lock.withLock { task != nil }
        }

        func replace(with newTask: Task<Void, Never>) {
            let previous = lock.withLock { () -> Task<Void, Never>? in
                let old = task
                task = newTask
                return old
            }
            previous?.cancel()
        }

        func cancel() {
            let previous = lock.withLock { () -> Task<Void, Never>? in
                let old = task
                task = nil
                return old
            }
            previous?.cancel()
        }

        func clearWithoutCancelling() {
            lock.withLock {
                task = nil
            }
        }

        deinit {
            task?.cancel()
        }
    }
}
#endif
