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
import Darwin
import Foundation

/// Runs clients under their limits and carries lines between them and the app.
final class AgentProcessHost: @unchecked Sendable {
    /// The longest line a client may send, in bytes. Also the most a program may write in all when it writes text.
    static let longestLine = 32 << 20

    private struct Running {
        let process: Process
        let input: AgentInput
        let ending: Ending
    }

    private let lock = NSLock()
    private var running: [String: Running] = [:]

    /// Whether any client runs.
    var isEmpty: Bool {
        lock.withLock { running.isEmpty }
    }

    private static let scratchPrefix = "brev-agent-"
    private static var temporaryFolder: String { AgentContainment.realPath(NSTemporaryDirectory()) }

    /// Makes the empty folder a client works in.
    static func makeScratch() throws -> String {
        let folder = temporaryFolder + "/\(scratchPrefix)\(getpid())-" + UUID().uuidString
        for name in ["tmp", "state"] {
            try FileManager.default.createDirectory(
                atPath: folder + "/" + name, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
            )
        }
        return folder
    }

    /// Removes work folders of a helper that was ended before it could tidy up.
    static func removeLeftovers() {
        let folder = temporaryFolder
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
            where name.hasPrefix(scratchPrefix) {
            let owner = name.dropFirst(scratchPrefix.count).prefix { $0 != "-" }
            guard let owner = Int32(owner), kill(owner, 0) != 0, errno == ESRCH else { continue }
            try? FileManager.default.removeItem(atPath: folder + "/" + name)
        }
    }

    /// Starts a planned client.
    ///
    /// - Parameters:
    ///   - onOutput: Receives each line from the client, in order, or all of its text at once.
    ///   - onEnd: Called once when the client has ended, with its last words if it failed. They may be empty.
    func start(
        _ plan: AgentLaunchPlan, id: String, scratch: String,
        onOutput: @escaping @Sendable (Data) -> Void, onEnd: @escaping @Sendable (String?) -> Void
    ) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = ["-p", plan.containment.profile, plan.program] + plan.arguments
        process.environment = plan.environment
        process.currentDirectoryURL = URL(fileURLWithPath: scratch, isDirectory: true)
        let (input, output, problems) = (Pipe(), Pipe(), Pipe())
        process.standardInput = input
        process.standardOutput = output
        process.standardError = problems
        // Without this, writing to a client that has ended would end the helper as well.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        do {
            try process.run()
        } catch {
            throw AgentLaunchError.failed(error.localizedDescription)
        }
        let ending = Ending()
        let session = Running(
            process: process,
            input: AgentInput(input.fileHandleForWriting) { [weak self] in self?.stop(id: id, only: process) },
            ending: ending
        )
        lock.withLock { running[id] = session }
        // Something the client started may live on and hold its output open.
        process.terminationHandler = { [weak self] in self?.stop(id: id, only: $0) }

        let hasReadProblems = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            while case let part = problems.fileHandleForReading.availableData, !part.isEmpty {
                ending.add(part)
            }
            hasReadProblems.signal()
        }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            switch plan.output {
            case .lines: Self.readLines(output.fileHandleForReading, onOutput)
            case .text: onOutput((try? output.fileHandleForReading.read(upToCount: Self.longestLine)) ?? Data())
            }
            self?.stop(id: id, only: process)
            process.waitUntilExit()
            try? FileManager.default.removeItem(atPath: scratch)
            // The last words may still be on their way.
            _ = hasReadProblems.wait(timeout: .now() + 1)
            onEnd(ending.problem(with: process))
        }
    }

    /// Sends one line to a client.
    func send(_ line: Data, to id: String) {
        lock.withLock { running[id] }?.input.send(line)
    }

    /// Stops a client together with everything it started. Its work folder is removed when it has ended.
    func stop(id: String, only process: Process? = nil) {
        let session = lock.withLock { () -> Running? in
            if let process, running[id]?.process !== process { return nil }
            return running.removeValue(forKey: id)
        }
        guard let session else { return }
        session.input.close()
        let group = session.process.processIdentifier
        killpg(group, SIGTERM)
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 1) {
            if session.process.isRunning { session.ending.isForced = true }
            killpg(group, SIGKILL)
        }
    }

    /// Stops every client.
    func stopAll() {
        for id in lock.withLock({ Array(running.keys) }) {
            stop(id: id)
        }
    }

    private static func readLines(_ handle: FileHandle, _ onLine: (Data) -> Void) {
        var pending = Data()
        while case let part = handle.availableData, !part.isEmpty {
            pending.append(part)
            while let end = pending.firstIndex(of: 0x0A) {
                let line = pending[pending.startIndex ..< end]
                if !line.isEmpty { onLine(Data(line)) }
                pending = Data(pending[pending.index(after: end)...])
            }
            if pending.count > longestLine { return }
        }
    }
}

/// Writes to a client without blocking, and gives up on one that does not read.
private final class AgentInput: @unchecked Sendable {
    private static let mostWaiting = 32 << 20

    private let handle: FileHandle
    private let queue = DispatchQueue(label: "eu.brevmail.agent-input", qos: .userInitiated)
    private let lock = NSLock()
    private var waiting = 0
    private var isClosed = false
    private let onFailure: @Sendable () -> Void

    init(_ handle: FileHandle, onFailure: @escaping @Sendable () -> Void) {
        self.handle = handle
        self.onFailure = onFailure
    }

    func send(_ line: Data) {
        let isAccepted = lock.withLock {
            guard !isClosed, waiting + line.count <= Self.mostWaiting else { return false }
            waiting += line.count
            return true
        }
        guard isAccepted else { return onFailure() }
        queue.async { [self] in
            defer { lock.withLock { waiting -= line.count } }
            guard !lock.withLock({ isClosed }) else { return }
            do {
                try handle.write(contentsOf: line.last == 0x0A ? line : line + [0x0A])
            } catch {
                onFailure()
            }
        }
    }

    func close() {
        guard lock.withLock({ defer { isClosed = true }; return !isClosed }) else { return }
        queue.async { [handle] in try? handle.close() }
    }
}

/// How a client ended: the end of what it wrote to its error output, and whether Brev had to force it.
private final class Ending: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    private var wasForced = false

    var isForced: Bool {
        get { lock.withLock { wasForced } }
        set { lock.withLock { wasForced = newValue } }
    }

    func add(_ part: Data) {
        lock.withLock { data = (data + part).suffix(4096) }
    }

    /// The last words of a client that failed, or `nil` when it ended as it should.
    func problem(with process: Process) -> String? {
        let status = process.terminationStatus
        let hasFailed = switch process.terminationReason {
        case .exit: status != 0
        // Brev ends a client with the first signal, and with the second if it won't go. Any other end is a crash.
        case .uncaughtSignal: status != SIGTERM && !(status == SIGKILL && isForced)
        @unknown default: true
        }
        return hasFailed ? lastLine : nil
    }

    /// The last line, short enough to show.
    private var lastLine: String {
        let all = lock.withLock { String(decoding: data, as: UTF8.self) }
        let lines = all.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        // A Node stack trace ends with the runtime version. Keep the fixed error code
        // without passing the stack, command line or machine paths back to the app.
        if lines.contains("Error: spawn EPERM") { return "spawn EPERM" }
        return String((lines.last { !$0.isEmpty } ?? "").suffix(300))
    }
}
#endif
