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
import CryptoKit
import Foundation
import Testing

@Suite("The link between Brev and its helper")
struct AgentHelperTests {
    /// The helper's service behind a listener in this process, over real XPC.
    private final class Helper {
        let link: AgentHelperLink
        private let listener = NSXPCListener.anonymous()
        private let service: AgentHelperService

        init(_ home: TestHome, requirement: String? = nil) {
            service = AgentHelperService(places: home.places, mailTool: nil, requirement: requirement)
            listener.delegate = service
            listener.resume()
            link = AgentHelperLink(endpoint: listener.endpoint)
        }

        deinit { listener.invalidate() }
    }

    private static let echo = """
    #!/bin/bash
    echo "started $$"
    while read -r line; do echo "got $line"; done
    """

    @Test("Lines go both ways, in order, and the client ends when Brev lets go")
    func conversation() async throws {
        let home = try TestHome()
        try home.program("echo-acp", Self.echo)
        let helper = Helper(home)
        let run = try await helper.link.start(.known("program:echo-acp"))
        #expect(run.folder.contains("brev-agent-"))
        var lines = run.lines.makeAsyncIterator()
        let first = try #require(await lines.next().map { String(decoding: $0, as: UTF8.self) })
        let process = try #require(Int32(first.dropFirst("started ".count)))
        for number in 0 ..< 200 {
            await helper.link.send(Data("line \(number)".utf8), to: run.id)
        }
        for number in 0 ..< 200 {
            #expect(await lines.next() == Data("got line \(number)".utf8))
        }
        await helper.link.stop(run.id)
        #expect(await lines.next() == nil)
        for _ in 0 ..< 400 where kill(process, 0) == 0 {
            try await Task.sleep(for: .milliseconds(30))
        }
        #expect(kill(process, 0) != 0)
    }

    @Test("A pipx Vibe launcher can read its own virtual environment and no neighboring tools")
    func pipxEnvironment() async throws {
        let home = try TestHome()
        let root = ".local/share/pipx/venvs"
        let tool = root + "/mistral-vibe"
        // A stand-in interpreter checks actual file access inside the helper's sandbox.
        try home.link(tool + "/bin/python", to: "/bin/bash")
        try home.write("configuration\n", to: tool + "/pyvenv.cfg")
        try home.write("package\n", to: tool + "/lib/python3/site-packages/vibe/__init__.py")
        try home.write("neighbor\n", to: root + "/other/pyvenv.cfg")
        let script = try home.write("""
        #!\(home.path)/\(tool)/bin/python
        for file in mistral-vibe/pyvenv.cfg mistral-vibe/lib/python3/site-packages/vibe/__init__.py other/pyvenv.cfg; do
          if read -r word 2>/dev/null < "$HOME/\(root)/$file"; then echo "$word"; fi
        done
        """, to: tool + "/bin/vibe-acp", isProgram: true)
        try home.link(".local/bin/vibe-acp", to: script)
        let helper = Helper(home)
        let run = try await helper.link.start(.known("mistral-vibe"))
        var lines: [String] = []
        for await line in run.lines {
            lines.append(String(decoding: line, as: UTF8.self))
        }
        #expect(lines == ["configuration", "package"])
        withExtendedLifetime(helper) {}
    }

    @Test("The helper listens to a program with the right signature and to no other")
    func signature() async throws {
        let home = try TestHome()
        try home.program("echo-acp", Self.echo)
        let own = try #require(Self.ownIdentifier())
        for (name, isRight) in [(own, true), ("eu.brevmail.someone-else", false)] {
            let helper = Helper(home, requirement: "identifier \"\(name)\"")
            let run = try? await helper.link.start(.known("program:echo-acp"))
            #expect((run != nil) == isRight)
            if let run { await helper.link.stop(run.id) }
            withExtendedLifetime(helper) {}
        }
    }

    /// The name in the signature of the program that runs these tests.
    private static func ownIdentifier() -> String? {
        var code: SecCode?
        var staticCode: SecStaticCode?
        var information: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, [], &information) == errSecSuccess
        else { return nil }
        return (information as? [CFString: Any])?[kSecCodeInfoIdentifier] as? String
    }

    /// A helper that takes note of what it should do and never answers.
    private final class SilentHelper: NSObject, NSXPCListenerDelegate, AgentHelperCommands, @unchecked Sendable {
        let listener = NSXPCListener.anonymous()
        private let lock = NSLock()
        private var notes: [String] = []
        private var replies: [Any] = []

        var log: [String] { lock.withLock { notes } }

        override init() {
            super.init()
            listener.delegate = self
            listener.resume()
        }

        func listener(_: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
            connection.exportedInterface = NSXPCInterface(with: AgentHelperCommands.self)
            connection.exportedObject = self
            connection.resume()
            return true
        }

        private func note(_ text: String, reply: Any? = nil) {
            lock.withLock {
                notes.append(text)
                if let reply { replies.append(reply) }
            }
        }

        func findClients(reply: @escaping (Data) -> Void) { note("find", reply: reply) }
        func start(_: Data, id: String, reply: @escaping (String?, Data?) -> Void) { note("start \(id)", reply: reply) }
        func send(_: Data, to id: String) { note("send \(id)") }
        func stop(_ id: String) { note("stop \(id)") }
        func installConnector(for _: String, reply _: @escaping (Data?) -> Void) {}
        func cancelInstall(for _: String) {}
        func removeConnector(for _: String, reply _: @escaping (Data?) -> Void) {}
        func runLocalModel(_: Data, id _: String, reply _: @escaping (String?, Data?) -> Void) {}
        func removeOldBridge(reply _: @escaping () -> Void) {}
    }

    @Test("Brev can give up on a client that is slow to start, and the helper then stops it")
    func givesUp() async throws {
        let helper = SilentHelper()
        let link = AgentHelperLink(endpoint: helper.listener.endpoint)
        // Something else keeps the helper busy, so it won't end just because this start is given up.
        let other = Task { try await link.findClients() }
        let start = Task { try await link.start(.known("opencode")) }
        for _ in 0 ..< 400 where helper.log.count < 2 {
            try await Task.sleep(for: .milliseconds(30))
        }
        start.cancel()
        await #expect(throws: CancellationError.self) { _ = try await start.value }
        for _ in 0 ..< 400 where helper.log.count < 3 {
            try await Task.sleep(for: .milliseconds(30))
        }
        let started = try #require(helper.log.first { $0.hasPrefix("start ") })
        #expect(helper.log.last == started.replacingOccurrences(of: "start", with: "stop"))
        helper.listener.invalidate()
        other.cancel()
    }

    @Test("A client that fails says why")
    func failure() async throws {
        let home = try TestHome()
        try home.program("broken-acp", "#!/bin/bash\necho 'Sign in first' >&2\nexit 3\n")
        let helper = Helper(home)
        let (problems, feed) = AsyncStream.makeStream(of: String?.self)
        let run = try await helper.link.start(.known("program:broken-acp")) { feed.yield($0); feed.finish() }
        for await _ in run.lines {}
        #expect(await problems.first { _ in true } == "Sign in first")
        withExtendedLifetime(helper) {}
    }

    @Test("A missing client, a missing command and an unknown connector are told apart")
    func errors() async throws {
        let helper = try Helper(TestHome())
        await #expect(throws: AgentLaunchError.notInstalled("OpenCode")) {
            _ = try await helper.link.start(.known("opencode"))
        }
        await #expect(throws: AgentLaunchError.notInstalled("no-such-command")) {
            _ = try await helper.link.start(.custom(command: "no-such-command", arguments: []))
        }
        await #expect(throws: AgentConnectorError.unavailable) {
            try await helper.link.installConnector(for: "opencode") { _ in }
        }
        withExtendedLifetime(helper) {}
    }

    @Test("A command the user typed gets its arguments")
    func customCommand() async throws {
        let home = try TestHome()
        let program = try home.write("#!/bin/bash\necho \"$1|$2\"\n", to: "tools/agent", isProgram: true)
        let helper = Helper(home)
        let run = try await helper.link.start(.custom(command: program, arguments: ["one two", "three"]))
        var lines = run.lines.makeAsyncIterator()
        #expect(await lines.next() == Data("one two|three".utf8))
        withExtendedLifetime(helper) {}
    }

    @Test("A downloaded model answers once and never sees the text as an argument")
    func localModel() async throws {
        let home = try TestHome()
        let model = try home.write("weights", to: "models/model.gguf")
        try home.program("llama-cli", """
        #!/bin/bash
        while [ $# -gt 0 ]; do
          case "$1" in -m) model=$2 ;; -f) prompt=$2 ;; --system-prompt-file) system=$2 ;; esac
          shift
        done
        echo "$(<"$model") | $(<"$system") | $(<"$prompt")"
        """)
        let helper = Helper(home)
        let answer = try await helper.link.runLocalModel(
            at: model, instructions: "Be brief", prompt: "Hello", maxTokens: 64
        )
        #expect(answer == "weights | Be brief | Hello")
        withExtendedLifetime(helper) {}
    }

    @Test("A model's answer keeps its empty lines and loses the program's end mark", arguments: [
        (#"Hi Kim,\n\nSee you at 11.\n\nBest,\nJo [end of text]\n\n\n"#, "Hi Kim,\n\nSee you at 11.\n\nBest,\nJo"),
        (#"One line without an end"#, "One line without an end"),
        (#"\n\n"#, ""),
    ])
    func localModelText(written: String, answer: String) async throws {
        let home = try TestHome()
        let model = try home.write("weights", to: "models/model.gguf")
        try home.program("llama-completion", "#!/bin/bash\nprintf '\(written)'\n")
        let helper = Helper(home)
        #expect(try await helper.link.runLocalModel(at: model, instructions: "", prompt: "", maxTokens: 64) == answer)
        withExtendedLifetime(helper) {}
    }

    @Test("A model program that crashes, is killed or fails is an error, not an empty answer", arguments: [
        ("echo 'Library not loaded' >&2; kill -ABRT $$", "Library not loaded"),
        ("kill -KILL $$", ""),
        ("exit 3", ""),
    ])
    func localModelCrash(script: String, problem: String) async throws {
        let home = try TestHome()
        let model = try home.write("weights", to: "models/model.gguf")
        try home.program("llama-completion", "#!/bin/bash\necho half an answer\n\(script)\n")
        let helper = Helper(home)
        await #expect(throws: AgentLaunchError.failed(problem)) {
            _ = try await helper.link.runLocalModel(at: model, instructions: "", prompt: "", maxTokens: 64)
        }
        withExtendedLifetime(helper) {}
    }

    @Test("A model program may read its own libraries, but never the home folder")
    func localModelLibraries() throws {
        let home = try TestHome()
        let request = AgentLocalModel.Request(modelPath: "/m.gguf", instructions: "", prompt: "", maxTokens: 64)
        let program = try home.write("program", to: "llama/build/bin/llama-completion", isProgram: true)
        let places = AgentPlaces(home: home.path, programFolders: [home.path + "/llama/build/bin"])
        let plan = try AgentLocalModel.plan(for: request, places: places, scratch: home.path)
        let folder = (AgentContainment.realPath(program) as NSString).deletingLastPathComponent
        #expect(plan.containment.readable.contains(folder))
        #expect(!plan.containment.hasNetwork)

        try home.write("program", to: "llama-completion", isProgram: true)
        let loose = AgentPlaces(home: AgentContainment.realPath(home.path), programFolders: [home.path])
        let second = try AgentLocalModel.plan(for: request, places: loose, scratch: home.path)
        #expect(!second.containment.readable.contains(loose.home))
    }

    @Test("The old background program is removed")
    func oldBridge() async throws {
        let home = try TestHome()
        try home.write("not a real job", to: "Library/LaunchAgents/eu.brevmail.agent-bridge.plist")
        let old = OldAgentBridge(home: home.path)
        #expect(old.isInstalled)
        // `remove` also asks launchd to stop the job. Skip when this Mac really has it, so the test leaves it alone.
        guard !OldAgentBridge().isInstalled else { return }
        let helper = Helper(home)
        try await helper.link.removeOldBridge()
        #expect(!old.isInstalled)
        withExtendedLifetime(helper) {}
    }
}

@Suite("Installing a connector")
struct AgentConnectorInstallerTests {
    /// A client whose connector is an archive on disk.
    private func client(_ home: TestHome, change: (inout Data) -> Void = { _ in }) throws -> AgentClient {
        try home.write("console.log('hi')", to: "build/package/dist/index.js")
        let archive = home.path + "/connector.tgz"
        let tar = try Process.run(
            URL(fileURLWithPath: "/usr/bin/tar"),
            arguments: ["-czf", archive, "-C", home.path + "/build", "package"]
        )
        tar.waitUntilExit()
        let url = URL(fileURLWithPath: archive)
        var data = try Data(contentsOf: url)
        let good = data
        change(&data)
        try data.write(to: url)
        let download = AgentConnector.Download(
            url: url, bytes: Int64(good.count), checksum: .sha512(Self.sha512(good))
        )
        return AgentClient(
            id: "probe", name: "Probe", website: "https://example.org",
            connector: AgentConnector(
                installedNames: [], clientProgram: "probe", clientVariable: "PROBE", version: "2.0",
                downloads: ["arm64": download, "x86_64": download],
                start: .script("package/dist/index.js", interpreter: "node")
            )
        )
    }

    private static func sha512(_ data: Data) -> String {
        Data(SHA512.hash(data: data)).base64EncodedString()
    }

    private let folder = "Library/Application Support/Brev/Connectors/probe"

    @Test("The checked file is unpacked, and an older version goes away")
    func install() async throws {
        let home = try TestHome()
        try home.write("old", to: folder + "/1.0/package/dist/index.js")
        let client = try client(home)
        try await AgentConnectorInstaller(places: home.places).install(for: client) { _ in }
        #expect(home.text(of: folder + "/2.0/package/dist/index.js") == "console.log('hi')")
        #expect(try FileManager.default.contentsOfDirectory(atPath: home.path + "/" + folder) == ["2.0"])
        try AgentConnectorInstaller(places: home.places).remove(for: client)
        #expect(!FileManager.default.fileExists(atPath: home.path + "/" + folder))
    }

    @Test("A file with the wrong content or size is thrown away", arguments: [true, false])
    func unexpectedFile(keepsSize: Bool) async throws {
        let home = try TestHome()
        let client = try client(home) { data in
            if keepsSize { data[data.count / 2] ^= 0xFF } else { data.append(0) }
        }
        await #expect(throws: AgentConnectorError.unexpectedFile) {
            try await AgentConnectorInstaller(places: home.places).install(for: client) { _ in }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: home.path + "/" + folder).isEmpty)
    }

    @Test("A file that cannot be fetched is reported as a download problem")
    func missingFile() async throws {
        let home = try TestHome()
        let client = try client(home)
        try FileManager.default.removeItem(atPath: home.path + "/connector.tgz")
        do {
            try await AgentConnectorInstaller(places: home.places).install(for: client) { _ in }
            Issue.record("Expected a download error")
        } catch AgentConnectorError.download(let detail) {
            #expect(!detail.isEmpty)
        }
    }
}
#endif
