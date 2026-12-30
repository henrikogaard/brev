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
@testable import BrevAgentKit
import Foundation
import Testing

/// Starts stand-in clients that try to do what they should not.
@Suite("Limits around an AI client")
struct AgentContainmentTests {
    /// Runs a shell script as the client `probe` and returns what it printed.
    private func run(
        _ script: String, in home: TestHome, helpers: [String] = [], toolSocket: String? = nil, hasNetwork: Bool = true
    ) async throws -> [String] {
        try home.program("probe-acp", "#!/bin/bash\n" + script)
        let scratch = try AgentProcessHost.makeScratch()
        let client = AgentClient(
            id: "probe", name: "Probe", website: "https://example.org", commands: [.init(program: "probe-acp")],
            folders: .init(own: [".probe", ".probe.json*"], settings: [".probe/settings.json"], readable: [".shared"]),
            helpers: helpers, environment: ["PROBE_WORK": "{scratch}"]
        )
        var plan = try AgentLaunchPlan.make(
            for: client, places: home.places, scratch: scratch, mailTool: "/bin/echo", toolSocket: toolSocket
        )
        if !hasNetwork {
            var limits = plan.containment
            limits.hasNetwork = false
            plan = AgentLaunchPlan(
                program: plan.program, arguments: plan.arguments, environment: plan.environment, containment: limits
            )
        }
        let host = AgentProcessHost()
        let (lines, feed) = AsyncStream.makeStream(of: String.self)
        try host.start(plan, id: "probe", scratch: scratch) {
            feed.yield(String(decoding: $0, as: UTF8.self))
        } onEnd: { _ in feed.finish() }
        return await lines.reduce(into: []) { $0.append($1) }
    }

    @Test("It cannot start other programs, except Brev's mail tool")
    func programs() async throws {
        let home = try TestHome()
        let output = try await run("""
        /bin/ls / >/dev/null 2>&1 && echo "started ls"
        /bin/sh -c true 2>/dev/null && echo "started a shell"
        /usr/bin/open https://example.org 2>/dev/null && echo "opened a link"
        /bin/echo "mail tool"
        """, in: home)
        #expect(output == ["mail tool"])
    }

    @Test("It reads its own folders, not the rest of the home folder")
    func reading() async throws {
        let home = try TestHome()
        try home.write("private\n", to: "Documents/letter.txt")
        try home.write("own\n", to: ".probe/state")
        try home.write("own too\n", to: ".probe.json.lock")
        try home.write("shared\n", to: ".shared/skill")
        let output = try await run("""
        for file in Documents/letter.txt .probe/state .probe.json.lock .shared/skill; do
          { read -r text < "$HOME/$file"; } 2>/dev/null && echo "$text"
        done
        for file in "$HOME"/Documents/*; do case "$file" in *letter*) echo "listed" ;; esac; done
        """, in: home)
        #expect(output == ["own", "own too", "shared"])
    }

    @Test("It writes to its own folders, but never changes its settings")
    func writing() async throws {
        let home = try TestHome()
        try home.write("original", to: ".probe/settings.json")
        try home.write("original", to: ".shared/skill")
        try home.write("original", to: "Documents/letter.txt")
        _ = try await run("""
        for file in .probe/state .probe.json.tmp .probe/settings.json .shared/skill Documents/letter.txt .zshrc; do
          { echo "changed" > "$HOME/$file"; } 2>/dev/null
        done
        { echo "changed" > "$PROBE_WORK/note"; } 2>/dev/null
        """, in: home)
        #expect(home.text(of: ".probe/state") == "changed\n")
        #expect(home.text(of: ".probe.json.tmp") == "changed\n")
        for file in [".probe/settings.json", ".shared/skill", "Documents/letter.txt"] {
            #expect(home.text(of: file) == "original", "\(file)")
        }
        #expect(home.text(of: ".zshrc") == nil)
    }

    @Test("It cannot swap the folder that holds its settings for another one")
    func swapping() async throws {
        let home = try TestHome()
        try home.write("original", to: ".probe/settings.json")
        let output = try await run("""
        /bin/mkdir "$PROBE_WORK/new" && echo "changed" > "$PROBE_WORK/new/settings.json" && echo "prepared"
        /bin/mv "$HOME/.probe" "$PROBE_WORK/old" 2>/dev/null && echo "moved"
        /bin/mv "$PROBE_WORK/new" "$HOME/.probe" 2>/dev/null
        """, in: home, helpers: ["/bin/mkdir", "/bin/mv"])
        #expect(output == ["prepared"])
        #expect(home.text(of: ".probe/settings.json") == "original")
    }

    @Test("It reaches Brev's socket, not those of other programs, whatever Brev asks for")
    func sockets() async throws {
        let home = try TestHome()
        // Socket paths have to be short.
        let folder = "/tmp/brev-\(UUID().uuidString.prefix(8))"
        try FileManager.default.createDirectory(atPath: folder + "/shared", withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        home.sharedFolder = folder + "/shared"
        let brev = try LocalSocket(folder + "/shared/brev.sock")
        let docker = try LocalSocket(folder + "/docker.sock")
        let link = folder + "/shared/link.sock"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: docker.path)
        for (asked, reached) in [(brev.path, ["brev"]), (docker.path, []), (link, [])] {
            let output = try await run("""
            for name in shared/brev docker shared/link; do
              /usr/bin/nc -U "\(folder)/$name.sock" </dev/null 2>/dev/null && echo "${name#shared/}"
            done
            """, in: home, helpers: ["/usr/bin/nc"], toolSocket: asked)
            #expect(output == reached)
        }
        withExtendedLifetime(brev) {}
        withExtendedLifetime(docker) {}
    }

    @Test("A long group path permits only Brev's private fallback socket", arguments: ["s", "n", "a10bcd"])
    func longMailSocketPath(tag: String) throws {
        let home = try TestHome()
        let folder = "/tmp/brev-\(UUID().uuidString.prefix(8))"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(atPath: folder) }
        let socket = try LocalSocket(folder + "/b-\(getuid())-\(tag).sock")
        defer { withExtendedLifetime(socket) {} }
        func resolve(_ path: String) -> String? {
            home.places.toolSocket(path, temporaryDirectory: folder)
        }
        let short = AgentPlaces(home: home.path, sharedFolder: "/tmp/short")
        #expect(chmod(socket.path, 0o600) == 0)
        #expect(short.toolSocket(socket.path, temporaryDirectory: folder) == nil)
        home.sharedFolder = home.path + "/" + String(repeating: "x", count: 101)
        #expect(resolve(socket.path) == AgentContainment.realPath(socket.path))
        #expect(home.places.toolSocket(socket.path) == nil)
        let link = folder + "/b-\(getuid())-abcdef.sock"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: socket.path)
        #expect(resolve(link) == nil)
        #expect(chmod(socket.path, 0o640) == 0)
        #expect(resolve(socket.path) == nil)
    }

    @Test("Only the XPC helper's own sandboxed host can use its temporary socket folder", arguments: [
        ("eu.brevmail.brev", "s"),
        ("eu.brevmail.brev.nightly", "n"),
        ("eu.brevmail.brev.test.d20261230", "302d8a"),
    ])
    func sandboxedMailSocketPath(bundleID: String, tag: String) throws {
        let home = try TestHome()
        let temporary = "/tmp/brev-\(UUID().uuidString.prefix(8))"
        let folder = temporary + "/" + bundleID
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: temporary) }
        let socket = try LocalSocket(folder + "/b-\(getuid())-\(tag).sock")
        defer { withExtendedLifetime(socket) {} }
        func resolve(_ helperID: String?) -> String? {
            home.places.toolSocket(socket.path, temporaryDirectory: temporary, helperBundleID: helperID)
        }

        let helperID = bundleID + AgentHelperService.nameSuffix
        #expect(chmod(socket.path, 0o600) == 0)
        home.sharedFolder = temporary + "/shared"
        #expect(resolve(helperID) == nil)
        home.sharedFolder = home.path + "/" + String(repeating: "x", count: 101)
        #expect(resolve(helperID) == AgentContainment.realPath(socket.path))
        #expect(resolve(bundleID + ".other" + AgentHelperService.nameSuffix) == nil)
        #expect(resolve(bundleID) == nil)
        #expect(resolve(nil) == nil)
        #expect(chmod(socket.path, 0o640) == 0)
        #expect(resolve(helperID) == nil)
    }

    @Test("A downloaded model has no network")
    func network() async throws {
        let home = try TestHome()
        let server = try LocalServer()
        let script = "{ exec 3<>/dev/tcp/127.0.0.1/\(server.port); } 2>/dev/null && echo connected || echo refused"
        #expect(try await run(script, in: home) == ["connected"])
        #expect(try await run(script, in: home, hasNetwork: false) == ["refused"])
    }

    @Test("Unusual characters in a path cannot add rules")
    func quoting() {
        let limits = AgentContainment(
            home: "/Users/a\"b", programs: ["/x\") (allow process-exec*) (literal \"/y"], writable: ["/w.a*"]
        )
        #expect(limits.profile.contains(#"(literal "/x\") (allow process-exec*) (literal \"/y")"#))
        #expect(limits.profile.contains(##"(regex #"^/w\.a")"##))
    }

    @Test("Everything a client has started ends with it")
    func ending() async throws {
        let home = try TestHome()
        // A client that ignores a request to end, with a child that would live on.
        try home.program("probe-acp", "#!/bin/bash\ntrap '' TERM\n/bin/sleep 60 &\necho $!\nwait\n")
        let scratch = try AgentProcessHost.makeScratch()
        let client = AgentClient(
            id: "probe", name: "Probe", website: "https://example.org", commands: [.init(program: "probe-acp")],
            helpers: ["/bin/sleep"]
        )
        let plan = try AgentLaunchPlan.make(for: client, places: home.places, scratch: scratch, mailTool: nil)
        let host = AgentProcessHost()
        let (lines, feed) = AsyncStream.makeStream(of: String.self)
        try host.start(plan, id: "probe", scratch: scratch) {
            feed.yield(String(decoding: $0, as: UTF8.self))
        } onEnd: { _ in feed.finish() }
        var iterator = lines.makeAsyncIterator()
        let child = try #require(await iterator.next().flatMap { Int32($0) })
        #expect(kill(child, 0) == 0)
        host.stop(id: "probe")
        for _ in 0 ..< 400 where kill(child, 0) == 0 || FileManager.default.fileExists(atPath: scratch) {
            try await Task.sleep(for: .milliseconds(30))
        }
        #expect(kill(child, 0) != 0)
        #expect(!FileManager.default.fileExists(atPath: scratch))
        #expect(host.isEmpty)
    }

    @Test("Only work folders of a helper that is gone are removed")
    func leftovers() throws {
        let mine = try AgentProcessHost.makeScratch()
        defer { try? FileManager.default.removeItem(atPath: mine) }
        // Process numbers stay below 100,000 on macOS.
        let old = mine.replacingOccurrences(of: "-\(getpid())-", with: "-999999-")
        try FileManager.default.createDirectory(atPath: old, withIntermediateDirectories: true)
        AgentProcessHost.removeLeftovers()
        #expect(!FileManager.default.fileExists(atPath: old))
        #expect(FileManager.default.fileExists(atPath: mine))
    }
}

/// Accepts connections on a socket in the file system.
private final class LocalSocket {
    let path: String
    private let descriptor: Int32

    init(_ path: String) throws {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
        let isBound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0 && listen(descriptor, 4) == 0
            }
        }
        self.path = path
        self.descriptor = descriptor
        guard isBound else { throw POSIXError(.EADDRNOTAVAIL) }
        DispatchQueue.global().async {
            while case let visitor = accept(descriptor, nil, nil), visitor >= 0 {
                close(visitor)
            }
        }
    }

    deinit { close(descriptor) }
}

/// Accepts connections on a free local port.
private final class LocalServer {
    let port: Int
    private let descriptor: Int32

    init() throws {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let isBound = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { address in
                bind(descriptor, address, size) == 0 && listen(descriptor, 4) == 0
                    && getsockname(descriptor, address, &size) == 0
            }
        }
        self.descriptor = descriptor
        port = Int(UInt16(bigEndian: address.sin_port))
        guard isBound else { throw POSIXError(.EADDRNOTAVAIL) }
    }

    deinit { close(descriptor) }
}
#endif
