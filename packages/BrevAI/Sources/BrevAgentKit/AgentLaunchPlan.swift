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

/// Why a client cannot be started. The texts are shown to the user by the app.
public enum AgentLaunchError: Error, Equatable, Sendable {
    /// The client or its connector is not installed.
    case notInstalled(String)
    /// The connector needs a program, normally Node.js, that is missing.
    case missingInterpreter(String)
    /// The client did not start.
    case failed(String)
}

/// How to start one client: the program, its environment and its limits.
struct AgentLaunchPlan: Equatable, Sendable {
    /// How a program's output reaches Brev.
    enum Output: Sendable {
        /// One message per line, as clients send them. Empty lines are skipped.
        case lines
        /// All of it at once when the program has ended, as a model writes it.
        case text
    }

    let program: String
    let arguments: [String]
    let environment: [String: String]
    let containment: AgentContainment
    let output: Output

    init(
        program: String, arguments: [String], environment: [String: String], containment: AgentContainment,
        output: Output = .lines
    ) {
        self.program = program
        self.arguments = arguments
        self.environment = environment
        self.containment = containment
        self.output = output
    }

    /// Plans the start of a client from the catalog.
    ///
    /// - Parameters:
    ///   - client: The client the user has chosen.
    ///   - places: Where programs and connectors are.
    ///   - scratch: The client's own empty work folder.
    ///   - mailTool: Brev's `brev-mcp`, which the client starts to reach the mail tools.
    ///   - toolSocket: The socket `brev-mcp` reaches Brev through.
    static func make(
        for client: AgentClient, places: AgentPlaces, scratch: String, mailTool: String?, toolSocket: String? = nil
    ) throws -> AgentLaunchPlan {
        var environment = client.environment
        let start: Start
        var owner = Owner()
        let commands = client.commands.compactMap { command in
            places.program(command.program).map { (path: $0, arguments: command.arguments) }
        }
        if let command = commands.first {
            start = try .find(command.path, arguments: command.arguments, places: places)
        } else if let connector = client.connector, let program = places.program(connector.clientProgram) {
            start = try connectorStart(connector, for: client, places: places)
            owner = try Owner(program, companions: connector.clientCompanions, places: places)
            environment[connector.clientVariable] = AgentContainment.realPath(program)
        } else {
            throw AgentLaunchError.notInstalled(client.name)
        }
        if let file = client.ownServers {
            let list = noOwnServers(in: places.home + "/" + file)
            environment = environment.mapValues { $0.replacingOccurrences(of: "{noOwnServers}", with: list) }
        }
        return AgentLaunchPlan(
            start: start,
            environment: environment,
            folders: client.folders,
            owner: owner,
            otherPrograms: client.helpers + [mailTool].compactMap { $0 },
            places: places,
            scratch: scratch,
            toolSocket: toolSocket
        )
    }

    /// Plans the start of a command the user has typed. It gets the same limits as a known client, or stricter ones.
    static func make(
        command: String, arguments: [String], places: AgentPlaces, scratch: String, mailTool: String?,
        toolSocket: String? = nil
    ) throws -> AgentLaunchPlan {
        let path = (command as NSString).expandingTildeInPath
        guard let program = path.contains("/") ? path : places.program(path), AgentPlaces.isProgram(program) else {
            throw AgentLaunchError.notInstalled(command)
        }
        return try AgentLaunchPlan(
            start: .find(program, arguments: arguments, places: places),
            environment: [:],
            folders: .typed(program, places: places),
            otherPrograms: [AgentClient.keychainReader] + [mailTool].compactMap { $0 },
            places: places,
            scratch: scratch,
            toolSocket: toolSocket
        )
    }

    private init(
        start: Start, environment: [String: String], folders: AgentClient.Folders, owner: Owner = Owner(),
        otherPrograms: [String], places: AgentPlaces, scratch: String, toolSocket: String?
    ) {
        program = start.program
        arguments = start.arguments.map { $0.replacingOccurrences(of: "{scratch}", with: scratch) }
        let user = NSUserName()
        self.environment = [
            "HOME": places.home, "USER": user, "LOGNAME": user, "LANG": "en_US.UTF-8",
            "PATH": places.programFolders.joined(separator: ":"), "TMPDIR": scratch + "/tmp",
        ].merging(environment.mapValues { $0.replacingOccurrences(of: "{scratch}", with: scratch) }) { $1 }
        func inHome(_ paths: [String]) -> [String] { paths.map { places.home + "/" + $0 } }
        output = .lines
        containment = AgentContainment(
            home: places.home,
            programs: [start.program] + owner.programs + otherPrograms,
            programFolders: start.programFolders + owner.programFolders,
            writable: [scratch] + inHome(folders.own),
            readable: inHome(folders.readable) + start.readable + owner.readable,
            locked: inHome(folders.settings),
            sockets: [scratch] + [toolSocket.flatMap { places.toolSocket($0) }].compactMap { $0 }
        )
    }

    /// Settings, as JSON, that switch off every tool server in a TOML settings file except Brev's own.
    private static func noOwnServers(in file: String) -> String {
        let text = (try? String(contentsOfFile: file, encoding: .utf8)) ?? ""
        var servers: [String: [String: Bool]] = [:]
        for line in text.split(whereSeparator: \.isNewline) {
            let line = line.drop(while: \.isWhitespace)
            guard line.hasPrefix("[mcp_servers.") else { continue }
            let name = line.dropFirst("[mcp_servers.".count)
            let isQuoted = name.first == "\"" || name.first == "'"
            let end: (Character) -> Bool = isQuoted ? { $0 == name.first } : { $0 == "." || $0 == "]" }
            servers[String((isQuoted ? name.dropFirst() : name).prefix { !end($0) })] = ["enabled": false]
        }
        servers[AgentClientCatalog.toolServer] = nil
        return String(decoding: (try? JSONEncoder().encode(servers)) ?? Data("{}".utf8), as: UTF8.self)
    }

    private static func connectorStart(
        _ connector: AgentConnector, for client: AgentClient, places: AgentPlaces
    ) throws -> Start {
        if let installed = connector.installedNames.lazy.compactMap(places.program).first {
            return try .find(installed, arguments: [], places: places)
        }
        guard let file = places.downloadedConnector(connector, for: client.id) else {
            throw AgentLaunchError.notInstalled(client.name)
        }
        switch connector.start {
        case .program:
            return try .find(file, arguments: [], places: places)
        case .script(_, let interpreter):
            guard let program = places.program(interpreter) else {
                throw AgentLaunchError.missingInterpreter(interpreter)
            }
            var start = Start.script(file, in: program, places: places)
            start.readable.append("\(places.connectors)/\(client.id)/\(connector.version)")
            return start
        }
    }

    /// What a connector needs to start the client's own program itself.
    private struct Owner {
        var programs: [String] = []
        var programFolders: [String] = []
        var readable: [String] = []

        init() {}

        init(_ path: String, companions: [String], places: AgentPlaces) throws {
            let start = try Start.find(path, arguments: [], places: places)
            let file = AgentContainment.realPath(path)
            let folder = (file as NSString).deletingLastPathComponent
            // The connector doesn't know what a script needs, so macOS starts the interpreter, mostly through `env`.
            // Interpreter options are arguments, never names of additional programs.
            programs = [start.program] + (start.arguments.isEmpty ? [] : [file, "/usr/bin/env"])
                + companions.map { folder + "/" + $0 }.filter(AgentPlaces.isProgram)
            programFolders = start.programFolders
            readable = start.readable
        }
    }

    /// The program to start, and the parts of its installation it needs.
    struct Start: Equatable {
        let program: String
        let arguments: [String]
        /// Installation folders whose programs may be started.
        var programFolders: [String] = []
        /// Installation files and folders that are only read.
        var readable: [String] = []

        /// Finds out what to start for the program at `path`. A script is started through its interpreter,
        /// because the limits name real programs.
        static func find(_ path: String, arguments: [String], places: AgentPlaces) throws -> Start {
            let file = AgentContainment.realPath(path)
            let installation = [installation(of: file)].compactMap { $0 }
            guard let line = interpreterLine(of: file) else {
                return Start(program: file, arguments: arguments, programFolders: installation, readable: installation)
            }
            var words = line.split(whereSeparator: \.isWhitespace).map(String.init)
            if words.first?.hasSuffix("/env") == true {
                words.removeFirst()
                if words.first == "-S" { words.removeFirst() }
            }
            guard let name = words.first, !name.contains("/") || name.hasPrefix("/") else {
                throw AgentLaunchError.failed(path)
            }
            guard let interpreter = name.contains("/") ? name : places.program(name), AgentPlaces.isProgram(interpreter)
            else { throw AgentLaunchError.missingInterpreter(name) }
            var start = script(
                file, in: interpreter, interpreterArguments: Array(words.dropFirst()), arguments: arguments, places: places
            )
            start.programFolders = installation
            start.readable += installation
            return start
        }

        /// Starts `file` in an interpreter, which may read its own installation.
        static func script(
            _ file: String, in interpreter: String, interpreterArguments: [String] = [], arguments: [String] = [],
            places: AgentPlaces
        ) -> Start {
            let real = AgentContainment.realPath(interpreter)
            // In a folder of many programs, such as `~/.local/bin`, it has none of its own to read.
            let above = folder(above: real)
            var readable = [file] + [places.isShared(above) ? above + "/lib" : above].filter { $0.count > 4 }
            // pipx links to a shared Python. Keep the path Python uses to find this environment, and
            // let it read that environment's configuration and packages without opening other tools.
            let environment = folder(above: interpreter)
            let config = environment + "/pyvenv.cfg"
            let isEnvironment = FileManager.default.fileExists(atPath: config)
            if isEnvironment, environment != above {
                // Never follow a link from this environment to an unrelated folder.
                let root = AgentContainment.realPath(environment) + "/"
                readable += [config, environment + "/lib"].filter { AgentContainment.realPath($0).hasPrefix(root) }
            }
            return Start(
                program: isEnvironment ? interpreter : real,
                arguments: interpreterArguments + [file] + arguments,
                readable: readable
            )
        }

        /// The folder a package manager put `path` in, or `nil` for a lone program.
        static func installation(of path: String) -> String? {
            let parts = path.components(separatedBy: "/")
            func folder(after name: String, _ count: Int) -> String? {
                guard let index = parts.firstIndex(of: name), index + count < parts.count - 1 else { return nil }
                return parts[...(index + count)].joined(separator: "/")
            }
            if let index = parts.firstIndex(of: "node_modules"), index + 1 < parts.count {
                return folder(after: "node_modules", parts[index + 1].hasPrefix("@") ? 2 : 1)
            }
            if let folder = folder(after: "Cellar", 2) { return folder }
            return path.contains("/uv/tools/") ? folder(after: "tools", 1) : nil
        }

        /// The first line of a script without its `#!`, or `nil` for a program.
        private static func interpreterLine(of path: String) -> String? {
            guard let file = FileHandle(forReadingAtPath: path) else { return nil }
            defer { try? file.close() }
            guard let head = try? file.read(upToCount: 512), head.starts(with: Data("#!".utf8)) else { return nil }
            let line = head.dropFirst(2).prefix { $0 != 0x0A }
            return String(decoding: line, as: UTF8.self).trimmingCharacters(in: .whitespaces)
        }

        /// The folder that holds `bin`, for a program in `bin`.
        private static func folder(above program: String) -> String {
            ((program as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent
        }
    }
}
#endif
