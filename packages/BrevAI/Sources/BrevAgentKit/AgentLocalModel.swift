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

/// Runs a model that Brev has downloaded, with the user's own llama.cpp and without network access.
enum AgentLocalModel {
    /// Programs from llama.cpp that can answer one prompt, best first.
    static let programNames = ["llama-completion", "llama-cli"]

    /// A model file and what to ask it.
    struct Request: Codable, Equatable, Sendable {
        let modelPath: String
        let instructions: String
        let prompt: String
        let maxTokens: Int
    }

    /// The program, arguments and limits for `request`. Mail text goes through private files, never arguments.
    static func plan(for request: Request, places: AgentPlaces, scratch: String) throws -> AgentLaunchPlan {
        guard let program = programNames.lazy.compactMap(places.program).first else {
            throw AgentLaunchError.notInstalled("llama.cpp")
        }
        let instructions = scratch + "/instructions.txt"
        let prompt = scratch + "/prompt.txt"
        for (file, text) in [(instructions, request.instructions), (prompt, request.prompt)] {
            FileManager.default.createFile(
                atPath: file, contents: Data(text.utf8), attributes: [.posixPermissions: 0o600]
            )
        }
        let start = try AgentLaunchPlan.Start.find(program, arguments: [
            "-m", request.modelPath, "--system-prompt-file", instructions, "-f", prompt,
            "-n", String(min(max(request.maxTokens, 32), 2048)), "--no-display-prompt", "--single-turn",
        ], places: places)
        return AgentLaunchPlan(
            program: start.program,
            arguments: start.arguments,
            environment: ["HOME": places.home, "TMPDIR": scratch + "/tmp", "PATH": "/usr/bin:/bin"],
            containment: AgentContainment(
                home: places.home, programs: [start.program], programFolders: start.programFolders,
                writable: [scratch], readable: [request.modelPath] + start.readable, hasNetwork: false
            )
        )
    }
}
#endif
