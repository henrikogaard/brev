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

import Foundation

/// Decides which tools an agent may use when it asks: Brev's own, and nothing else.
///
/// Brev's tools ask for approval inside Brev before they change anything, so a second question adds nothing.
/// Whatever else an agent wants to do on this Mac is refused.
enum ACPToolPermission {
    /// Returns the answer that allows this one call, or `nil` when it must be refused.
    ///
    /// - Parameters:
    ///   - request: The parameters of `session/request_permission`.
    ///   - known: What the agent has said about its calls so far, by identifier. Some agents only repeat the
    ///     identifier when they ask.
    static func allowingOption(for request: [String: Any], known: [String: [String: Any]]) -> String? {
        let asked = request["toolCall"] as? [String: Any] ?? [:]
        let earlier = (asked["toolCallId"] as? String).flatMap { known[$0] } ?? [:]
        guard isBrevTool(combined(earlier, with: asked)) else { return nil }
        let options = request["options"] as? [[String: Any]] ?? []
        return options.first { $0["kind"] as? String == "allow_once" }?["optionId"] as? String
    }

    /// What an agent has said about a call, with `news` on top. Nothing it said gets lost, only replaced: without the
    /// name of the tool, only the title would be left to go by.
    static func combined(_ known: [String: Any], with news: [String: Any]) -> [String: Any] {
        known.merging(news) { old, new in
            guard let old = old as? [String: Any] else { return old is String && !(new is String) ? old : new }
            return (new as? [String: Any]).map { combined(old, with: $0) } ?? old
        }
    }

    private static func isBrevTool(_ call: [String: Any]) -> Bool {
        let input = call["rawInput"] as? [String: Any] ?? [:]
        // No tool of Brev's takes any of these, so this is another tool, whatever it is called.
        guard ["command", "cmd", "code", "url", "path", "file_path"].allSatisfy({ input[$0] == nil }) else { return false }

        // The agent's own name for the tool counts. Its title may hold text from the model.
        let programs = [call["name"] as? String].compactMap { $0 } + toolNames(in: call["_meta"])
        let names = programs.filter { !dispatchers.contains($0) } + target(of: input)
        if !names.isEmpty { return names.allSatisfy(isBrevName) }
        return programs.isEmpty && (call["title"] as? String).map(isBrevName) == true
    }

    /// Tools that only pass a call on to a tool server, which is named in their input.
    private static let dispatchers: Set<String> = ["use_tool", "call_mcp_tool", "mcp_call_tool"]

    /// The tool a dispatcher is asked to call.
    private static func target(of input: [String: Any]) -> [String] {
        func value(_ keys: [String]) -> String? { keys.lazy.compactMap { input[$0] as? String }.first }
        guard let tool = value(["tool", "tool_name", "toolName", "ToolName"]) else { return [] }
        let server = value(["server", "server_name", "serverName", "ServerName"])
        return [server.map { "\($0)/\(tool)" } ?? tool]
    }

    /// Tool names an agent adds to a call as extra information. Some put their maker first: `maker.example/toolName`.
    private static func toolNames(in meta: Any?) -> [String] {
        guard let meta = meta as? [String: Any] else { return [] }
        let groups = [meta] + meta.values.compactMap { $0 as? [String: Any] }
        return groups.flatMap { group in
            group.compactMap { key, value in
                ["tool_name", "toolName"].contains(key.split(separator: "/").last) ? value as? String : nil
            }
        }
    }

    /// Whether `name` is how an agent writes a tool on the server called `brev`.
    private static func isBrevName(_ name: String) -> Bool {
        name.wholeMatch(of: #/(?:mcp__?)?brev(?:__?|: |[.\/:-])[a-z][a-z_]*/#) != nil
    }
}
