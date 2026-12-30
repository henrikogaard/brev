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

/// Places on this Mac where Brev looks for clients and keeps connectors.
public struct AgentPlaces: Equatable, Sendable {
    /// The user's real home folder, also inside the app's sandbox.
    public let home: String
    /// Folders that hold command-line programs, in search order.
    let programFolders: [String]
    /// Folder where the helper keeps downloaded connectors.
    let connectors: String
    /// Folder that Brev shares with its helpers. Its mail tools answer there.
    let sharedFolder: String

    /// Creates the places for a home folder. The defaults are this Mac's.
    public init(
        home: String = AgentPlaces.userHome, programFolders: [String]? = nil, connectors: String? = nil,
        sharedFolder: String? = nil
    ) {
        self.home = home
        self.programFolders = programFolders ?? Self.usualProgramFolders(home: home)
        self.connectors = connectors ?? home + "/Library/Application Support/Brev/Connectors"
        self.sharedFolder = sharedFolder ?? home + "/Library/Group Containers/group.eu.brevmail.brev"
    }

    /// The home folder from the user database. A sandboxed app's own idea of home is its container.
    public static var userHome: String {
        guard let entry = getpwuid(getuid()), let path = entry.pointee.pw_dir else { return NSHomeDirectory() }
        return String(cString: path)
    }

    /// Returns the program called `name`, or `nil` when it is not installed.
    func program(_ name: String) -> String? {
        programFolders.lazy.map { $0 + "/" + name }.first(where: Self.isProgram)
    }

    /// Whether `program` is where people and package managers install programs. Brev itself can't write there.
    func hasInstalled(_ program: String) -> Bool {
        let folder = (program as NSString).deletingLastPathComponent
        return programFolders.contains(folder) && !Self.systemFolders.contains(folder)
    }

    /// The single mail socket the client may reach. Long home paths can put even the compact
    /// group socket over the Unix path limit. Mirror AgentAccessSocketConfiguration's fallback.
    func toolSocket(
        _ path: String, temporaryDirectory: String = NSTemporaryDirectory(),
        helperBundleID: String? = Bundle.main.bundleIdentifier
    ) -> String? {
        let folder = AgentContainment.realPath((path as NSString).deletingLastPathComponent)
        let name = (path as NSString).lastPathComponent
        let socket = folder + "/" + name
        if folder == AgentContainment.realPath(sharedFolder) { return socket }

        let prefix = "b-\(getuid())"
        let tag: String
        guard name.hasSuffix(".sock") else { return nil }
        let temporary = AgentContainment.realPath(temporaryDirectory)
        // The sandboxed host can have its own subdirectory under the XPC helper's temporary directory.
        // Match the canonical folder to the helper's own bundle identity before granting this one socket.
        let isHostTemporary = (folder as NSString).deletingLastPathComponent == temporary
            && helperBundleID == (folder as NSString).lastPathComponent + AgentHelperService.nameSuffix
        if folder == temporary || isHostTemporary, name.hasPrefix(prefix + "-") {
            tag = String(name.dropFirst(prefix.count + 1).dropLast(5))
        } else if folder == AgentContainment.realPath("/tmp") + "/" + prefix {
            tag = String(name.dropLast(5))
        } else {
            return nil
        }
        let isInstanceTag = tag.utf8.count == 6 && tag.allSatisfy { $0.isASCII && $0.isHexDigit }
        guard tag == "s" || tag == "n" || isInstanceTag else { return nil }
        let compact = tag == "s" ? "m.sock" : "m-\(tag).sock"
        guard (sharedFolder + "/" + compact).utf8.count > 100 else { return nil }
        // Never grant a temporary folder, a symlink, or a socket owned by another user.
        var info = stat()
        guard lstat(socket, &info) == 0, info.st_mode & S_IFMT == S_IFSOCK,
              info.st_uid == geteuid(), info.st_mode & 0o777 == 0o600 else { return nil }
        return socket
    }

    /// Whether `path` is a file someone may run. Works in the sandbox too, which only refuses to open the file.
    static func isProgram(_ path: String) -> Bool {
        var info = stat()
        return stat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFREG && info.st_mode & 0o111 != 0
    }

    /// Folders in the home folder that belong to the user and to no program.
    private static let personalFolders = ["Desktop", "Documents", "Downloads", "Library", "Movies", "Music", "Pictures"]

    /// The names in `folder`, or none if a link leads out of `home` or into a folder such as Documents. macOS asks the
    /// user before Brev may open another disk or those. Seeing whether a program is there needs no permission.
    static func names(in folder: String, home: String) -> [String] {
        let real = AgentContainment.realPath(folder) + "/", home = AgentContainment.realPath(home) + "/"
        let isOpen = real.hasPrefix(home) && !personalFolders.contains { real.hasPrefix(home + $0 + "/") }
        guard real == folder + "/" || isOpen else { return [] }
        return (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
    }

    /// Whether `folder`, given by its real path, holds more of the user's than one program and its files.
    func isShared(_ folder: String) -> Bool {
        (["bin", ".local/bin"] + Self.personalFolders).contains {
            (AgentContainment.realPath(home + "/" + $0) + "/").hasPrefix(folder + "/")
        }
    }

    /// The installed program of a connector that Brev downloaded, or `nil`.
    func downloadedConnector(_ connector: AgentConnector, for clientID: String) -> String? {
        let folder = "\(connectors)/\(clientID)/\(connector.version)"
        let file = switch connector.start {
        case .program(let name): "\(folder)/\(name)"
        case .script(let path, _): "\(folder)/\(path)"
        }
        var info = stat()
        return stat(file, &info) == 0 && info.st_mode & S_IFMT == S_IFREG ? file : nil
    }

    private static func usualProgramFolders(home: String) -> [String] {
        let own = [
            ".local/bin", ".opencode/bin", "bin", ".npm-global/bin", ".cargo/bin", ".bun/bin", ".deno/bin",
            ".claude/local", "Library/pnpm", ".local/share/mise/installs/node/latest/bin",
        ].map { home + "/" + $0 }
        // Version managers keep one folder per version. Only the helper is allowed to list them. The programs in
        // `shims` and `.volta/bin` are the manager itself, which goes by the name it is started with.
        let versions = [
            (".nvm/versions/node", "bin"),
            (".local/share/fnm/node-versions", "installation/bin"),
            (".asdf/installs/nodejs", "bin"),
            (".volta/tools/image/node", "bin"),
            (".local/share/mise/installs", "latest/bin"),
            (".local/share/mise/installs", "latest"),
        ].flatMap { folder, bin -> [String] in
            let root = home + "/" + folder
            return names(in: root, home: home).sorted { $0.compare($1, options: .numeric) == .orderedDescending }
                .map { "\(root)/\($0)/\(bin)" }
        }
        return own + ["/opt/homebrew/bin", "/usr/local/bin", "/opt/local/bin"] + versions + systemFolders
    }

    private static let systemFolders = ["/usr/bin", "/bin"]
}

/// What it takes to use a client on this Mac.
public struct AgentClientStatus: Codable, Equatable, Identifiable, Sendable {
    /// How far a client is from being usable.
    public enum State: Codable, Equatable, Sendable {
        /// Can be used right away.
        case ready
        /// Installed, but needs a connector of this many bytes first.
        case needsConnector(bytes: Int64)
        /// Installed, but its connector runs in Node.js, which is missing.
        case needsNode
        /// Not found on this Mac.
        case missing
    }

    public let id: String
    public let name: String
    public let state: State
    /// Whether Brev downloaded a connector that can be removed again.
    public let hasDownloadedConnector: Bool

    /// Creates a status.
    public init(id: String, name: String, state: State, hasDownloadedConnector: Bool = false) {
        self.id = id
        self.name = name
        self.state = state
        self.hasDownloadedConnector = hasDownloadedConnector
    }
}

/// Finds installed clients by looking for their files. Nothing is started.
public struct AgentClientFinder: Sendable {
    let places: AgentPlaces

    /// Creates a finder for `places`.
    public init(places: AgentPlaces = AgentPlaces()) {
        self.places = places
    }

    /// The status of every known client, and of installed programs with the usual `-acp` name.
    public func find() -> [AgentClientStatus] {
        AgentClientCatalog.all.map(status(of:)) + unknownPrograms().map(status(of:))
    }

    /// Whether a command-line program with this name is installed.
    public func hasProgram(_ name: String) -> Bool {
        places.program(name) != nil
    }

    /// Whether the local model runtime llama.cpp is installed.
    public var hasLocalModelRuntime: Bool {
        AgentLocalModel.programNames.contains(where: hasProgram)
    }

    func status(of client: AgentClient) -> AgentClientStatus {
        let downloaded = client.connector.flatMap { places.downloadedConnector($0, for: client.id) } != nil
        return AgentClientStatus(
            id: client.id,
            name: client.name,
            state: state(of: client, hasDownloadedConnector: downloaded),
            hasDownloadedConnector: downloaded
        )
    }

    private func state(of client: AgentClient, hasDownloadedConnector: Bool) -> AgentClientStatus.State {
        if let program = client.commands.lazy.compactMap({ places.program($0.program) }).first {
            return needsNode(program) ? .needsNode : .ready
        }
        guard let connector = client.connector, let program = places.program(connector.clientProgram) else { return .missing }
        if needsNode(program) { return .needsNode }
        if let installed = connector.installedNames.lazy.compactMap(places.program).first {
            return needsNode(installed) ? .needsNode : .ready
        }
        if case .script(_, let interpreter) = connector.start, places.program(interpreter) == nil { return .needsNode }
        if hasDownloadedConnector { return .ready }
        return connector.downloadSize.map { .needsConnector(bytes: $0) } ?? .missing
    }

    /// npm installs a link to the script, whereas standalone connectors may run without Node.
    /// Check the resolved filename only. Discovery never opens or executes the user's program.
    private func needsNode(_ program: String) -> Bool {
        let path = AgentContainment.realPath(program)
        guard ["js", "cjs", "mjs"].contains((path as NSString).pathExtension) else { return false }
        return places.program("node") == nil
    }

    /// Programs that say they speak ACP but are not in the catalog. Only the helper may list these folders.
    private func unknownPrograms() -> [AgentClient] {
        let known = Set(AgentClientCatalog.all.flatMap {
            $0.commands.map(\.program) + ($0.connector?.installedNames ?? [])
        })
        var names: Set<String> = []
        for folder in places.programFolders {
            for name in AgentPlaces.names(in: folder, home: places.home)
                where name.hasSuffix("-acp") && name.count > 4 && !known.contains(name) {
                if AgentPlaces.isProgram(folder + "/" + name) { names.insert(name) }
            }
        }
        return names.sorted().map(AgentClientCatalog.found(program:))
    }
}
#endif
