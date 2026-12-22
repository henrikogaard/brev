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

/// One content line of a stored iCalendar object, kept with its original folding.
struct PIMICSLine {
    /// The lines as stored, without line breaks.
    let physical: [String]
    /// The content line without folds.
    let text: String
    /// Uppercased property name.
    let name: String
    /// Parameters in source order, quotes included.
    private(set) var parameters: [(name: String, value: String)]
    let value: String

    /// A new or rewritten content line.
    init(_ text: String) {
        self.init(physical: PIMEventICSWriter.fold(text).components(separatedBy: "\r\n"), text: text)
    }

    fileprivate init(physical: [String], text: String) {
        self.physical = physical
        self.text = text
        // A quoted parameter may contain ':' and ';'. Work on scalars, since a value can start
        // with a combining mark that would otherwise merge with the delimiter.
        var fields: [String] = []
        var field = String.UnicodeScalarView()
        var quoted = false
        var rest = text.unicodeScalars[...]
        while let scalar = rest.popFirst() {
            if scalar == "\"" { quoted.toggle() }
            if !quoted, scalar == ":" || scalar == ";" {
                fields.append(String(field))
                field = String.UnicodeScalarView()
                if scalar == ":" { break }
            } else {
                field.append(scalar)
            }
        }
        name = (fields.first ?? String(field)).uppercased()
        parameters = fields.dropFirst().map { field in
            let pair = field.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            return (String(pair[0]), pair.count == 2 ? String(pair[1]) : "")
        }
        value = String(rest)
    }

    var isDateOnly: Bool { parameter("VALUE")?.uppercased() == "DATE" }

    func parameter(_ name: String) -> String? {
        parameters.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    /// The same line with one parameter added or changed and the others left in place.
    func setting(_ name: String, to newValue: String) -> PIMICSLine {
        var parameters = parameters
        if let index = parameters.firstIndex(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            parameters[index].value = newValue
        } else {
            parameters.append((name, newValue))
        }
        return PIMICSLine(self.name + parameters.map { ";\($0.name)=\($0.value)" }.joined() + ":" + value)
    }
}

/// A component of a stored iCalendar object. Edits touch single properties, so everything
/// Brev does not model keeps its original text and order.
struct PIMICSComponent {
    enum Item {
        case line(PIMICSLine)
        case component(PIMICSComponent)
    }

    let name: String
    var items: [Item] = []

    /// Reads the first `VCALENDAR` in `raw`, or `nil` when its components do not nest.
    init?(calendar raw: String) {
        var physical: [[String]] = []
        // A CRLF is a single Character, so split on scalars. XML readers may already have dropped the CR.
        for line in raw.unicodeScalars.split(whereSeparator: { $0 == "\r" || $0 == "\n" }).map(String.init) {
            if let first = line.unicodeScalars.first, first == " " || first == "\t", !physical.isEmpty {
                physical[physical.count - 1].append(line)
            } else {
                physical.append([line])
            }
        }
        var stack: [PIMICSComponent] = []
        for lines in physical {
            let text = lines[0] + lines.dropFirst().map { String($0.unicodeScalars.dropFirst()) }.joined()
            if text.hasPrefix("BEGIN:") {
                stack.append(PIMICSComponent(name: String(text.dropFirst(6))))
            } else if text.hasPrefix("END:") {
                guard let done = stack.popLast(), done.name == text.dropFirst(4) else { return nil }
                guard !stack.isEmpty else {
                    guard done.name == "VCALENDAR" else { return nil }
                    self = done
                    return
                }
                stack[stack.count - 1].items.append(.component(done))
            } else if !stack.isEmpty {
                stack[stack.count - 1].items.append(.line(PIMICSLine(physical: lines, text: text)))
            }
        }
        return nil
    }

    init(name: String, items: [Item] = []) {
        self.name = name
        self.items = items
    }

    /// The object as stored on the server, with CRLF line endings.
    var serialized: String {
        physicalLines.joined(separator: "\r\n") + "\r\n"
    }

    private var physicalLines: [String] {
        ["BEGIN:" + name] + items.flatMap { item in
            switch item {
            case .line(let line): line.physical
            case .component(let component): component.physicalLines
            }
        } + ["END:" + name]
    }

    /// UTC offsets of the zones this object defines, as `ICSParser` reads them.
    var tzOffsets: [String: Int] {
        PIMEventICSWriter.parseTimezoneOffsets(from: items.flatMap { item -> [String] in
            guard case .component(let component) = item, component.name == "VTIMEZONE" else { return [] }
            return component.unfoldedLines
        })
    }

    /// The content lines of this component and those in it, without folds.
    var unfoldedLines: [String] {
        ["BEGIN:" + name] + items.flatMap { item in
            switch item {
            case .line(let line): [line.text]
            case .component(let component): component.unfoldedLines
            }
        } + ["END:" + name]
    }

    /// The positions of nested components with this name.
    func indices(of name: String) -> [Int] {
        items.indices.filter { self[$0]?.name == name }
    }

    /// The nested component at a position from `indices(of:)`.
    subscript(position: Int) -> PIMICSComponent? {
        get { if case .component(let component) = items[position] { component } else { nil } }
        set { if let newValue { items[position] = .component(newValue) } }
    }

    func lines(_ name: String) -> [PIMICSLine] {
        items.compactMap { item in
            if case .line(let line) = item, line.name == name { line } else { nil }
        }
    }

    /// Replaces the matching properties with `texts`, in place of the first one found.
    mutating func replace(
        _ names: String...,
        with texts: [String],
        where matches: (PIMICSLine) -> Bool = { _ in true }
    ) {
        func isMatch(_ item: Item) -> Bool {
            if case .line(let line) = item { names.contains(line.name) && matches(line) } else { false }
        }
        let firstComponent = items.firstIndex { if case .component = $0 { true } else { false } }
        let position = items.firstIndex(where: isMatch) ?? firstComponent ?? items.endIndex
        items.removeAll(where: isMatch)
        items.insert(contentsOf: texts.map { .line(PIMICSLine($0)) }, at: position)
    }

    /// Rewrites each property with one of `names`; returning `nil` removes it.
    mutating func rewrite(_ names: String..., using transform: (PIMICSLine) -> PIMICSLine?) {
        items = items.compactMap { item in
            guard case .line(let line) = item, names.contains(line.name) else { return item }
            return transform(line).map(Item.line)
        }
    }

    /// Adds a property after the existing ones and before any nested component.
    mutating func append(_ text: String) {
        replace("", with: [text]) { _ in false }
    }

    /// Without a METHOD, DTSTAMP and LAST-MODIFIED record when the item was last changed.
    mutating func markRevised(_ date: Date) {
        rewrite("DTSTAMP", "LAST-MODIFIED") { PIMICSLine($0.name + ":" + PIMEventICSWriter.utcStamp(date)) }
    }
}
