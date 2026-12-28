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
import CryptoKit
import Foundation

/// Why a connector could not be installed.
public enum AgentConnectorError: Error, Equatable, Sendable {
    /// The client needs no connector, or there is none for this kind of Mac.
    case unavailable
    /// The download failed. Holds the system's own explanation.
    case download(String)
    /// The file is not the one Brev expects, so it was thrown away.
    case unexpectedFile
    /// The archive could not be unpacked.
    case unpack
}

/// Downloads, checks and removes connectors. Runs in Brev's helper, only when the user asks for it.
struct AgentConnectorInstaller: Sendable {
    let places: AgentPlaces
    var session: @Sendable (URLSessionDelegate) -> URLSession = { delegate in
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpAdditionalHeaders = ["User-Agent": "Brev"]
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        return URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    /// Installs the connector for `client`, replacing an older version.
    ///
    /// - Parameter progress: Receives the number of bytes downloaded so far.
    func install(for client: AgentClient, progress: @escaping @Sendable (Int64) -> Void) async throws {
        guard let connector = client.connector, let download = connector.download else {
            throw AgentConnectorError.unavailable
        }
        let files = FileManager.default
        let root = "\(places.connectors)/\(client.id)"
        let work = "\(root)/.\(UUID().uuidString)"
        try files.createDirectory(
            atPath: work, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        defer { try? files.removeItem(atPath: work) }

        let archive = URL(fileURLWithPath: work + "/archive")
        try await fetch(download, to: archive, progress: progress)
        guard try Self.matches(archive, download) else { throw AgentConnectorError.unexpectedFile }
        try Task.checkCancellation()

        let unpacked = work + "/unpacked"
        try files.createDirectory(atPath: unpacked, withIntermediateDirectories: false)
        try Self.unpack(archive, start: connector.start, into: unpacked)
        try Task.checkCancellation()

        let target = "\(root)/\(connector.version)"
        try? files.removeItem(atPath: target)
        try files.moveItem(atPath: unpacked, toPath: target)
        for old in (try? files.contentsOfDirectory(atPath: root)) ?? []
            where old != connector.version && !old.hasPrefix(".") {
            try? files.removeItem(atPath: "\(root)/\(old)")
        }
    }

    /// Removes every version of the connector for `client`.
    func remove(for client: AgentClient) throws {
        let folder = "\(places.connectors)/\(client.id)"
        guard FileManager.default.fileExists(atPath: folder) else { return }
        try FileManager.default.removeItem(atPath: folder)
    }

    private func fetch(
        _ download: AgentConnector.Download, to file: URL, progress: @escaping @Sendable (Int64) -> Void
    ) async throws {
        let transfer = Transfer(limit: download.bytes, target: file, progress: progress)
        let session = session(transfer)
        defer { session.finishTasksAndInvalidate() }
        do {
            try await transfer.run(session.downloadTask(with: download.url))
        } catch let error as AgentConnectorError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw AgentConnectorError.download(error.localizedDescription)
        }
    }

    /// Whether `file` has the size and checksum Brev knows.
    static func matches(_ file: URL, _ download: AgentConnector.Download) throws -> Bool {
        let size = try FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber
        guard size?.int64Value == download.bytes else { return false }
        switch download.checksum {
        case .sha256(let expected):
            return try digest(of: file, SHA256()).map { String(format: "%02x", $0) }.joined() == expected
        case .sha512(let expected):
            return try Data(digest(of: file, SHA512())).base64EncodedString() == expected
        }
    }

    private static func digest<Hash: HashFunction>(of file: URL, _ start: Hash) throws -> Hash.Digest {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = start
        while let part = try handle.read(upToCount: 1 << 20), !part.isEmpty {
            hash.update(data: part)
        }
        return hash.finalize()
    }

    /// Unpacks with macOS's own tools. A single program is taken out alone.
    private static func unpack(_ archive: URL, start: AgentConnector.Start, into folder: String) throws {
        let process = Process()
        let wanted: String
        switch start {
        case .program(let name):
            process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
            process.arguments = ["-q", "-j", archive.path, name, "-d", folder]
            wanted = "\(folder)/\(name)"
        case .script(let path, _):
            process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
            process.arguments = ["-xzf", archive.path, "-C", folder]
            wanted = "\(folder)/\(path)"
        }
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0, FileManager.default.fileExists(atPath: wanted) else {
            throw AgentConnectorError.unpack
        }
        if case .program = start { chmod(wanted, 0o755) }
    }
}

/// One download that reports progress and never saves more than it should.
private final class Transfer: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let limit: Int64
    private let target: URL
    private let progress: @Sendable (Int64) -> Void
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?
    private var failure: Error?

    init(limit: Int64, target: URL, progress: @escaping @Sendable (Int64) -> Void) {
        self.limit = limit
        self.target = target
        self.progress = progress
    }

    func run(_ task: URLSessionDownloadTask) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.withLock { self.continuation = continuation }
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    func urlSession(
        _: URLSession, downloadTask task: URLSessionDownloadTask, didWriteData _: Int64,
        totalBytesWritten total: Int64, totalBytesExpectedToWrite _: Int64
    ) {
        guard total <= limit else {
            lock.withLock { failure = AgentConnectorError.unexpectedFile }
            return task.cancel()
        }
        progress(total)
    }

    func urlSession(_: URLSession, downloadTask task: URLSessionDownloadTask, didFinishDownloadingTo file: URL) {
        do {
            if let response = task.response as? HTTPURLResponse, response.statusCode != 200 {
                throw AgentConnectorError.download(HTTPURLResponse.localizedString(forStatusCode: response.statusCode))
            }
            try FileManager.default.moveItem(at: file, to: target)
        } catch {
            lock.withLock { failure = error }
        }
    }

    func urlSession(_: URLSession, task _: URLSessionTask, didCompleteWithError error: Error?) {
        let (waiting, problem) = lock.withLock { () -> (CheckedContinuation<Void, Error>?, Error?) in
            defer { continuation = nil }
            return (continuation, failure ?? error)
        }
        if let problem {
            let isCancelled = failure == nil && (problem as? URLError)?.code == .cancelled
            waiting?.resume(throwing: isCancelled ? CancellationError() : problem)
        } else {
            waiting?.resume()
        }
    }
}
#endif
