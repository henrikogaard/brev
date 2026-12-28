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
import Foundation

/// The limits a client runs under, enforced by macOS.
///
/// A client can use the network, its own folders and one empty work folder. It cannot start other programs,
/// read the rest of the home folder or other disks, or change its own settings.
struct AgentContainment: Equatable, Sendable {
    let home: String
    /// Programs the client may start.
    var programs: [String]
    /// Installation folders. Programs inside them may be started too.
    var programFolders: [String] = []
    /// Folders the client may read and write. A trailing `*` matches every name that starts the same way.
    var writable: [String]
    /// Folders it may only read.
    var readable: [String] = []
    /// Files and folders it may never change, also inside `writable`.
    var locked: [String] = []
    /// Files or folders of local sockets it may connect to, besides the one macOS uses to look up names. Any other
    /// socket could lead to a program without limits, such as Docker, an SSH agent or the client's own daemon.
    /// These are real paths and not looked up again, so a link among them leads nowhere.
    var sockets: [String] = []
    var hasNetwork = true

    /// The limits in the language of macOS's sandbox. Later rules win over earlier ones.
    var profile: String {
        let starts = filters(programs, as: "literal") + filters(programFolders, as: "subpath")
        let reads = filters(writable + readable + programFolders, as: "subpath") + filters(programs, as: "literal")
        var rules = [
            "(version 1)",
            "(allow default)",
            "(deny process-exec*)",
            "(allow process-exec* \(starts))",
            "(deny file-write*)",
            """
            (allow file-write* \(filters(writable, as: "subpath")) \
            (literal "/dev/null") (literal "/dev/tty") (literal "/dev/dtracehelper"))
            """,
            """
            (deny file-read-data (subpath \(Self.quoted(home))) (subpath "/Users") (subpath "/Volumes") \
            (regex #"^/private/var/folders/[^/]+/[^/]+/T/"))
            """,
            "(allow file-read-data \(reads))",
            "(deny signal)",
            "(allow signal (target same-sandbox))",
            "(deny appleevent-send)",
            "(deny lsopen)",
            "(deny job-creation)",
            "(deny mach-lookup (global-name \"com.apple.pasteboard.1\"))",
        ]
        if !locked.isEmpty {
            rules.insert("(deny file-write* \(filters(locked, as: "subpath")))", at: 6)
            rules.insert("(deny file-write-unlink \(filters(foldersAboveLocked, as: "literal")))", at: 7)
        }
        if hasNetwork {
            let names = ["/var/run/mDNSResponder", "/private/var/run/mDNSResponder"]
            let sockets = (names + sockets).map { "(subpath \(Self.quoted($0)))" }
            rules.append("(deny network-outbound (remote unix-socket))")
            rules.append("(allow network-outbound \(sockets.joined(separator: " ")))")
        } else {
            rules.append("(deny network*)")
        }
        return rules.joined(separator: "\n")
    }

    /// The folders that hold locked paths. Moving one away would make room for a copy with other settings.
    private var foldersAboveLocked: [String] {
        locked.flatMap { path -> [String] in
            guard path.hasPrefix(home + "/") else { return [] }
            let parts = path.dropFirst(home.count + 1).split(separator: "/")
            return (1 ..< max(parts.count, 1)).map { home + "/" + parts.prefix($0).joined(separator: "/") }
        }
    }

    /// Sandbox filters for `paths`, covering both the path and what its links lead to.
    private func filters(_ paths: [String], as kind: String) -> String {
        var seen: Set<String> = []
        return paths.flatMap { path -> [String] in
            if path.hasSuffix("*") {
                let start = NSRegularExpression.escapedPattern(for: String(path.dropLast()))
                return ["(regex #\"^\(start.replacingOccurrences(of: "\\/", with: "/"))\")"]
            }
            let real = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
            return [path, real, Self.realPath(path)].map { "(\(kind) \(Self.quoted($0)))" }
        }
        .filter { seen.insert($0).inserted }
        .joined(separator: " ")
    }

    /// The path the kernel sees. `URL` keeps `/tmp` and `/var` short, the sandbox does not.
    static func realPath(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else {
            // Nothing there yet. The folder it will be in may still have another real path.
            let folder = (path as NSString).deletingLastPathComponent
            guard folder.count > 1, folder != path else { return path }
            return realPath(folder) + "/" + (path as NSString).lastPathComponent
        }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    private static func quoted(_ path: String) -> String {
        "\"" + path.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}
#endif
