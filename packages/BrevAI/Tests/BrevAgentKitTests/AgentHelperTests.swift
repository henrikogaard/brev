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

        init(_ home: TestHome) {
            service = AgentHelperService(places: home.places, mailTool: nil)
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
        for _ in 0 ..< 100 where kill(process, 0) == 0 {
            try await Task.sleep(for: .milliseconds(30))
        }
        #expect(kill(process, 0) != 0)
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
