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

/// A home folder of its own for one test, with stand-in programs.
final class TestHome {
    let path: String
    /// Where Brev's mail tools answer. A test with a real socket needs a short path.
    var sharedFolder: String?
    var places: AgentPlaces {
        AgentPlaces(
            home: path, programFolders: [path + "/.local/bin", "/usr/bin", "/bin"], sharedFolder: sharedFolder
        )
    }

    init() throws {
        path = AgentContainment.realPath(NSTemporaryDirectory()) + "/brev-home-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: path + "/.local/bin", withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(atPath: path) }

    /// Writes a file below the home folder and returns its path.
    @discardableResult
    func write(_ text: String, to file: String, isProgram: Bool = false) throws -> String {
        let full = path + "/" + file
        try FileManager.default.createDirectory(
            atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true
        )
        try Data(text.utf8).write(to: URL(fileURLWithPath: full))
        if isProgram { chmod(full, 0o755) }
        return full
    }

    /// Makes a link below the home folder, in place of what is there. `target` may be a relative path.
    func link(_ name: String, to target: String) throws {
        let full = path + "/" + name
        try? FileManager.default.removeItem(atPath: full)
        try FileManager.default.createDirectory(
            atPath: (full as NSString).deletingLastPathComponent, withIntermediateDirectories: true
        )
        try FileManager.default.createSymbolicLink(atPath: full, withDestinationPath: target)
    }

    @discardableResult
    func program(_ name: String, _ text: String = "#!/bin/bash\n") throws -> String {
        try write(text, to: ".local/bin/" + name, isProgram: true)
    }

    func text(of file: String) -> String? {
        try? String(contentsOfFile: path + "/" + file, encoding: .utf8)
    }
}
#endif
