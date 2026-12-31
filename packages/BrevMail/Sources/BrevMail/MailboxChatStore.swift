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

import BrevAI
import BrevBackend
import BrevDesign
import BrevSettings
import Combine
import Foundation
import SwiftUI

extension EnvironmentValues {
    @Entry var mailboxChatProfileID: String = MailProfile.allMailboxesID
}

/// Storage identity is independent of selection and transient provider reconfiguration counters.
struct MailboxChatKey: Hashable, Codable, Sendable {
    enum Topic: Hashable, Codable, Sendable {
        case folder(String)
        case thread(String)
        case threadMember(folderID: String, messageID: String, identifier: String)
        case sender(String)
        case account
    }

    let source: MailSourceID
    let profile: String
    let provider: String
    let topic: Topic

    init?(
        source: MailSourceID?, profile: String, provider: String?, scope: MailboxChatScope, folder: Folder?,
        threadMember: MessageHeader? = nil
    ) {
        guard let source, let provider, !provider.isEmpty else { return nil }
        self.source = source
        self.profile = profile
        self.provider = provider
        switch scope {
        case .folder:
            guard let folder else { return nil }
            topic = .folder(folder.id)
        case .thread(let id):
            guard !id.isEmpty else { return nil }
            // An RFC Message-ID belongs to the sender and can be reused on an unrelated message.
            if let threadMember, threadMember.messageID == id {
                topic = .threadMember(folderID: threadMember.folderID, messageID: threadMember.id, identifier: id)
            } else {
                topic = .thread(id)
            }
        case .sender(let email):
            let address = email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !address.isEmpty else { return nil }
            topic = .sender(address)
        case .account:
            topic = .account
        }
    }
}

/// Only completed text pairs cross the persistence boundary. Tool output, source cards,
/// in-progress actions, attachment answers and the unsent draft stay out of the archive.
struct MailboxChatExchange: Codable, Equatable, Sendable {
    let prompt: MailboxChatQuestion
    var question: String { prompt.text }
    let answer: String

    // Available for navigation in this process, never encoded.
    var citations: [MailboxChatCitation] = []
    var memoryOnly = false

    private enum CodingKeys: String, CodingKey {
        case prompt = "question"
        case answer
    }

    init(question: String, answer: String, citations: [MailboxChatCitation] = [], id: UUID = UUID()) {
        self.citations = Array(citations.prefix(12))
        prompt = MailboxChatQuestion(MailboxToolRuntime.redactSignInCodes(question), id: id)
        self.answer = MailboxToolRuntime.redactSignInCodes(answer)
    }

    var bytes: Int { question.utf8.count + answer.utf8.count }

    var messages: [AIAgentMessage] {
        [.user(question), .assistant(text: answer)]
    }

    func turns(providerLabel: String) -> [MailboxChatTurnKind] {
        [.question(prompt), .answer(text: answer, citations: citations, providerLabel: providerLabel)]
    }
}

/// A single cache for all Ask Brev presentations. Only the first read suspends,
/// so switching back to a conversation restores it in the same UI transaction.
@MainActor
@Observable
final class MailboxChatStore {
    static let shared: MailboxChatStore = {
        let process = ProcessInfo.processInfo
        let isolated = CoreSpotlightIndexer.isRunningInMockMode()
            || process.environment.keys.contains { $0.hasPrefix("XCTest") }
            || process.processName == "xctest" || process.processName.hasPrefix("swiftpm-testing")
            || process.arguments.first?.contains(".xctest/") == true
            || process.arguments.first?.hasSuffix("PackageTests") == true
        let url = isolated ? nil : AgentMemoryStore.defaultFileURL()?.deletingLastPathComponent()
            .appendingPathComponent("mailbox-chats.brv1")
        return MailboxChatStore(fileURL: url, defaults: isolated ? nil : .standard)
    }()

    private struct Record: Codable, Sendable {
        let key: MailboxChatKey
        var exchanges: [MailboxChatExchange]
    }

    enum Change {
        case appended(MailboxChatKey, MailboxChatExchange, origin: UUID?)
        case conversation(MailboxChatKey)
        case account(String)
    }

    let changes = PassthroughSubject<Change, Never>()

    private static let retentionKey = "mail.chat.saveHistoryOnDevice.v1"
    private let defaults: UserDefaults?
    private(set) var savesHistory: Bool
    var supportsPersistence: Bool { fileURL != nil }

    private let fileURL: URL?
    private let cipher: LocalStoreCipher
    private var records: [Record] = []
    @ObservationIgnored private var readingPositions: [MailboxChatKey: UUID] = [:]
    private var drafts: [MailboxChatKey: String] = [:]
    private var draftOrder: [MailboxChatKey] = []
    private(set) var isUnavailable = false
    private var read: Task<[Record], Error>?
    private var write: Task<Void, Error>?
    private var loaded: Bool
    private var canWrite = true
    private static let maxChats = 128
    static let maxExchanges = 16
    private static let maxBytes = 64 * 1024

    init(fileURL: URL?, cipher: LocalStoreCipher = .defaultForDiskStore(), defaults: UserDefaults? = nil) {
        self.fileURL = fileURL
        self.defaults = defaults
        savesHistory = defaults?.object(forKey: Self.retentionKey) as? Bool ?? true
        self.cipher = cipher
        loaded = fileURL == nil
    }

    func setSavesHistory(_ enabled: Bool) {
        guard enabled != savesHistory, supportsPersistence else { return }
        defaults?.set(enabled, forKey: Self.retentionKey)
        savesHistory = enabled
        guard !enabled else { return }
        // An opt-in later on must not silently re-save conversations kept in RAM.
        for index in records.indices {
            for pair in records[index].exchanges.indices {
                records[index].exchanges[pair].memoryOnly = true
            }
        }
        loaded = true
        read = nil
        canWrite = true
        persist(erase: true)
    }

    func prepare() async {
        guard !loaded, let fileURL else { return }
        if !savesHistory {
            loaded = true
            persist(erase: true)
            return
        }
        if read == nil {
            read = Task.detached(priority: .userInitiated) { [cipher] in
                guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
                let data = try Data(contentsOf: fileURL)
                guard LocalStoreCipher.isEncrypted(data) else { throw LocalStoreCipherError.malformedEnvelope }
                return try JSONDecoder().decode([Record].self, from: cipher.open(data))
            }
        }
        guard let result = await read?.result, !loaded else { return }
        read = nil
        loaded = true
        switch result {
        case .success(let stored): records = stored
        case .failure:
            // Never overwrite an archive that could not be opened, even with an empty one.
            canWrite = false
            isUnavailable = true
        }
    }

    func hasConversation(for key: MailboxChatKey) -> Bool {
        drafts[key] != nil || records.contains { $0.key == key }
    }

    func exchanges(for key: MailboxChatKey) -> [MailboxChatExchange] {
        records.first { $0.key == key }?.exchanges ?? []
    }

    /// Scroll events stay in memory and never invalidate other chat views.
    func readingPosition(for key: MailboxChatKey) -> UUID? { readingPositions[key] }

    func setReadingPosition(_ position: UUID, for key: MailboxChatKey) {
        guard records.contains(where: { $0.key == key }) else { return }
        readingPositions[key] = position
    }

    func draft(for key: MailboxChatKey) -> String { drafts[key] ?? "" }

    func setDraft(_ text: String, for key: MailboxChatKey) {
        guard text.utf8.count <= Self.maxBytes else { return }
        guard !text.isEmpty else {
            draftOrder.removeAll { $0 == key }
            drafts[key] = nil
            return
        }
        if drafts[key] == nil {
            if draftOrder.count == Self.maxChats { drafts[draftOrder.removeFirst()] = nil }
            draftOrder.append(key)
        }
        drafts[key] = text
    }

    func append(_ exchange: MailboxChatExchange, to key: MailboxChatKey, origin: UUID? = nil) {
        guard exchange.bytes <= Self.maxBytes,
              !AgentMemorySecretFilter.containsSensitiveSecret(exchange.question),
              !AgentMemorySecretFilter.containsSensitiveSecret(exchange.answer) else { return }
        var pairs = exchanges(for: key)
        var stored = exchange
        stored.memoryOnly = !savesHistory
        pairs.append(stored)
        var bytes = pairs.reduce(0) { $0 + $1.bytes }
        while pairs.count > Self.maxExchanges || bytes > Self.maxBytes {
            bytes -= pairs.removeFirst().bytes
        }
        records.removeAll { $0.key == key }
        records.append(Record(key: key, exchanges: pairs))
        if records.count > Self.maxChats { readingPositions[records.removeFirst().key] = nil }
        changes.send(.appended(key, stored, origin: origin))
        persist()
    }

    func clear(_ key: MailboxChatKey) {
        setDraft("", for: key)
        readingPositions[key] = nil
        changes.send(.conversation(key))
        records.removeAll { $0.key == key }
        persist()
    }

    func removeAccount(_ accountID: String) async {
        changes.send(.account(accountID))
        await prepare()
        readingPositions = readingPositions.filter { $0.key.source.accountID != accountID }
        draftOrder.removeAll { $0.source.accountID == accountID }
        drafts = drafts.filter { $0.key.source.accountID != accountID }
        guard records.contains(where: { $0.key.source.accountID == accountID }) else { return }
        records.removeAll { $0.key.source.accountID == accountID }
        persist()
        _ = await write?.result
    }

    func flush() async throws {
        try await Self.waitForWrites { self.write }
    }

    /// A reply or a clear can enqueue a newer archive while the previous one
    /// is saving. Only the last replacement determines the final disk state.
    static func waitForWrites(_ latest: () -> Task<Void, Error>?) async throws {
        var pending = latest()
        while let current = pending {
            do {
                try await waitForWrite(current)
            } catch {
                try Task.checkCancellation()
                pending = latest()
                if pending == current { throw error }
                continue
            }
            pending = latest()
            if pending == current { return }
        }
    }

    /// A suspended keychain or disk write must not hold the Mac quit deadline
    /// open. Cancelling the caller stops waiting, leaving the atomic save alone.
    static func waitForWrite(_ write: Task<Void, Error>) async throws {
        try Task.checkCancellation()
        let (completion, signal) = AsyncThrowingStream<Void, Error>.makeStream()
        Task {
            do {
                try await write.value
                signal.finish()
            } catch {
                signal.finish(throwing: error)
            }
        }
        for try await _ in completion {}
        try Task.checkCancellation()
    }

    private func persist(erase: Bool = false) {
        guard loaded, canWrite, let fileURL, erase || savesHistory else { return }
        // Serialize atomic replacements, including a clear that arrives during a write.
        let pending = Task.detached(priority: .utility) { [previous = write, records, cipher] in
            _ = await previous?.result
            if erase {
                if FileManager.default.fileExists(atPath: fileURL.path) {
                    guard try fileURL.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                        throw CocoaError(.fileWriteNoPermission)
                    }
                    try FileManager.default.removeItem(at: fileURL)
                }
                return
            }
            let onDisk = records.compactMap { record -> Record? in
                let exchanges = record.exchanges.filter { !$0.memoryOnly }
                return exchanges.isEmpty ? nil : Record(key: record.key, exchanges: exchanges)
            }
            let directory = fileURL.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let sealed = try cipher.seal(JSONEncoder().encode(onDisk))
            #if os(iOS)
            try sealed.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            #else
            try sealed.write(to: fileURL, options: .atomic)
            _ = chmod(fileURL.path, mode_t(0o600))
            #endif
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            var url = fileURL
            try url.setResourceValues(values)
        }
        write = Task { [weak self] in
            do {
                try await pending.value
                self?.isUnavailable = false
            } catch {
                self?.isUnavailable = true
                throw error
            }
        }
    }
}

struct MailboxChatStorageWarning: View {
    var body: some View {
        BrevInlineStatus(
            message: String(
                localized: "Chat history is unavailable. New answers may only be kept until you quit Brev.",
                bundle: .module
            ),
            tone: .warning,
            lineLimit: nil
        )
        .brevInlineStatusPlacement(.form)
        .padding(BrevSpacing.md)
    }
}
