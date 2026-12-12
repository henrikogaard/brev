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
#if canImport(NaturalLanguage)
import NaturalLanguage
#endif

/// One cached mail document indexed for offline on-device semantic search (zero network).
public struct LocalSemanticSearchDocument: Equatable, Hashable, Sendable, Codable {
    /// Stable document identifier (typically `MessageHeader.ID`).
    public let id: String
    /// Account identifier isolating vectors per mailbox account.
    public let accountID: String
    /// Folder identifier used to enforce Trash/Spam exclusion at query time.
    public let folderID: String
    /// Sanitized, OTP-redacted searchable text (subject, sender, snippet/body excerpt).
    public let text: String

    /// Creates a semantic search document.
    public init(id: String, accountID: String, folderID: String, text: String) {
        self.id = id
        self.accountID = accountID
        self.folderID = folderID
        self.text = text
    }
}

/// One ranked offline semantic similarity hit.
public struct LocalSemanticSearchHit: Equatable, Hashable, Sendable {
    /// Matched document identifier.
    public let id: String
    /// Cosine similarity score in `0.0 ... 1.0`.
    public let score: Double

    /// Creates a semantic search hit.
    public init(id: String, score: Double) {
        self.id = id
        self.score = score
    }
}

/// Pure, deterministic Reciprocal Rank Fusion (RRF) combiner for hybrid lexical + semantic search.
public enum LocalHybridSearchRanker {
    /// Standard Reciprocal Rank Fusion smoothing constant (`k = 60`).
    public static let defaultK = 60.0

    /// Combines ordered lexical FTS IDs and ranked semantic hits using Reciprocal Rank Fusion.
    /// Items present in both result lists receive combined reciprocal scores and rise to the top.
    public static func reciprocalRankFusion(
        lexicalIDs: [String],
        semanticHits: [LocalSemanticSearchHit],
        k: Double = defaultK,
        limit: Int
    ) -> [String] {
        guard limit > 0 else { return [] }
        let safeK = max(1.0, k)
        var scores: [String: Double] = [:]
        var lexicalRanks: [String: Int] = [:]
        var semanticRanks: [String: Int] = [:]

        for (index, id) in lexicalIDs.enumerated() where lexicalRanks[id] == nil {
            lexicalRanks[id] = index
            scores[id, default: 0] += 1.0 / (safeK + Double(index + 1))
        }

        let sortedSemantic = semanticHits.sorted { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            return lhs.id < rhs.id
        }
        for (index, hit) in sortedSemantic.enumerated() where semanticRanks[hit.id] == nil {
            semanticRanks[hit.id] = index
            scores[hit.id, default: 0] += 1.0 / (safeK + Double(index + 1))
        }

        return scores.keys.sorted { lhs, rhs in
            let lScore = scores[lhs, default: 0]
            let rScore = scores[rhs, default: 0]
            if abs(lScore - rScore) > 1e-12 {
                return lScore > rScore
            }
            let lLex = lexicalRanks[lhs] ?? Int.max
            let rLex = lexicalRanks[rhs] ?? Int.max
            if lLex != rLex {
                return lLex < rLex
            }
            let lSem = semanticRanks[lhs] ?? Int.max
            let rSem = semanticRanks[rhs] ?? Int.max
            if lSem != rSem {
                return lSem < rSem
            }
            return lhs < rhs
        }
        .prefix(limit)
        .map { $0 }
    }
}

/// Offline, zero-network on-device semantic vector index for cached mail.
///
/// Combines Apple `NaturalLanguage` on-device sentence embeddings (when locally present on the host OS)
/// with deterministic bilingual English/Norwegian concept & stem vectors so semantic search works
/// offline with zero external model downloads and degrades gracefully on any OS/CI environment.
public actor LocalSemanticSearchIndex {
    /// Default per-account vector retention cap so the shared in-memory index stays bounded.
    public static let defaultMaxDocumentsPerAccount = 1000

    /// Monotonic clear/removal lifecycle generation token for one account so searches suspended
    /// across account removal or consent revocation cannot repopulate cleared semantic vectors.
    public struct AccountGeneration: Equatable, Sendable {
        /// Global `clearAll()` epoch.
        public let global: UInt64
        /// Per-account `clear(accountID:)` epoch.
        public let account: UInt64

        /// Creates an account lifecycle generation token.
        public init(global: UInt64, account: UInt64) {
            self.global = global
            self.account = account
        }
    }

    /// Returns `true` only for plain positive free-text queries (rejecting negation `-term` / `!term`,
    /// exact-match `+term`, boolean operators `NOT` / `OR` / `AND`, grouping `()` / `{}`, quoted phrases,
    /// trailing colons, and `key:` search operators) so offline semantic tokenization never reintroduces
    /// excluded or structured expressions positively.
    public static func supportsSemanticQuery(_ queryText: String) -> Bool {
        let trimmed = queryText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2 else { return false }
        if trimmed.contains(where: { $0 == "(" || $0 == ")" || $0 == "{" || $0 == "}" || $0 == "\"" }) {
            return false
        }
        let tokens = trimmed.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
        guard !tokens.isEmpty else { return false }
        for token in tokens {
            if token.hasPrefix("-") || token.hasPrefix("+") || token.hasPrefix("!") || token.hasSuffix(":") {
                return false
            }
            let upper = token.uppercased()
            if upper == "NOT" || upper == "OR" || upper == "AND" {
                return false
            }
            if token.range(of: #"^[A-Za-z][A-Za-z0-9_-]*:"#, options: .regularExpression) != nil {
                return false
            }
        }
        return true
    }

    private struct IndexedRecord: Codable, Sendable {
        let id: String
        let folderID: String
        let textHash: Int
        let denseVector: [Double]?
        let sparseVector: [String: Double]
        var lastTouchedSequence: UInt64

        init(
            id: String,
            folderID: String,
            textHash: Int,
            denseVector: [Double]?,
            sparseVector: [String: Double],
            lastTouchedSequence: UInt64 = 0
        ) {
            self.id = id
            self.folderID = folderID
            self.textHash = textHash
            self.denseVector = denseVector
            self.sparseVector = sparseVector
            self.lastTouchedSequence = lastTouchedSequence
        }

        private enum CodingKeys: String, CodingKey {
            case id
            case folderID
            case textHash
            case denseVector
            case sparseVector
            case lastTouchedSequence
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            id = try container.decode(String.self, forKey: .id)
            folderID = try container.decode(String.self, forKey: .folderID)
            textHash = try container.decode(Int.self, forKey: .textHash)
            denseVector = try container.decodeIfPresent([Double].self, forKey: .denseVector)
            sparseVector = try container.decode([String: Double].self, forKey: .sparseVector)
            lastTouchedSequence = try container.decodeIfPresent(UInt64.self, forKey: .lastTouchedSequence) ?? 0
        }
    }

    private struct SnapshotPayload: Codable, Sendable {
        let version: Int
        let accounts: [String: [String: IndexedRecord]]
    }

    private var recordsByAccount: [String: [String: IndexedRecord]] = [:]
    private var touchSequence: UInt64 = 0
    private var globalClearGeneration: UInt64 = 0
    private var clearGenerationByAccount: [String: UInt64] = [:]
    private let enableNativeEmbeddings: Bool
    private let maxDocumentsPerAccount: Int

    /// Returns the current clear/removal generation token for `accountID`.
    public func accountGeneration(for accountID: String) -> AccountGeneration {
        AccountGeneration(
            global: globalClearGeneration,
            account: clearGenerationByAccount[accountID] ?? 0
        )
    }

    /// Creates an offline semantic search index.
    /// - Parameters:
    ///   - enableNativeEmbeddings: When `true`, uses locally installed Apple `NaturalLanguage`
    ///     embeddings when available without triggering any network download.
    ///   - maxDocumentsPerAccount: Maximum retained documents per account before LRU eviction.
    public init(
        enableNativeEmbeddings: Bool = true,
        maxDocumentsPerAccount: Int = LocalSemanticSearchIndex.defaultMaxDocumentsPerAccount
    ) {
        self.enableNativeEmbeddings = enableNativeEmbeddings
        self.maxDocumentsPerAccount = max(1, maxDocumentsPerAccount)
    }

    /// Indexes or updates cached documents for `accountID` only when `expectedGeneration` still
    /// matches the account's current clear/removal generation, returning `false` if a concurrent
    /// clear invalidated this write.
    @discardableResult
    public func upsert(
        _ documents: [LocalSemanticSearchDocument],
        forAccountID accountID: String,
        expectedGeneration: AccountGeneration
    ) -> Bool {
        guard accountGeneration(for: accountID) == expectedGeneration else {
            return false
        }
        let matching = documents.filter { $0.accountID == accountID }
        upsert(matching)
        return true
    }

    /// Indexes or updates cached documents for offline semantic similarity queries, evicting
    /// oldest records beyond `maxDocumentsPerAccount`.
    public func upsert(_ documents: [LocalSemanticSearchDocument]) {
        var touchedAccounts: Set<String> = []
        for document in documents {
            let trimmed = document.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            touchSequence &+= 1
            let seq = touchSequence
            let hash = Self.stableHash(trimmed)
            if var existing = recordsByAccount[document.accountID]?[document.id],
               existing.textHash == hash,
               existing.folderID == document.folderID {
                existing.lastTouchedSequence = seq
                recordsByAccount[document.accountID]?[document.id] = existing
                continue
            }
            let sparse = Self.buildSparseVector(for: trimmed)
            let dense = enableNativeEmbeddings ? Self.computeDenseEmbedding(for: trimmed) : nil
            let record = IndexedRecord(
                id: document.id,
                folderID: document.folderID,
                textHash: hash,
                denseVector: dense,
                sparseVector: sparse,
                lastTouchedSequence: seq
            )
            recordsByAccount[document.accountID, default: [:]][document.id] = record
            touchedAccounts.insert(document.accountID)
        }
        for accountID in touchedAccounts {
            evictExcessRecordsIfNeeded(for: accountID)
        }
    }

    private func evictExcessRecordsIfNeeded(for accountID: String) {
        guard var bucket = recordsByAccount[accountID], bucket.count > maxDocumentsPerAccount else {
            return
        }
        let overflow = bucket.count - maxDocumentsPerAccount
        let victims = bucket.values
            .sorted { lhs, rhs in
                if lhs.lastTouchedSequence != rhs.lastTouchedSequence {
                    return lhs.lastTouchedSequence < rhs.lastTouchedSequence
                }
                return lhs.id < rhs.id
            }
            .prefix(overflow)
        for victim in victims {
            bucket.removeValue(forKey: victim.id)
        }
        recordsByAccount[accountID] = bucket
    }

    /// Removes indexed documents for `accountID`.
    public func remove(accountID: String, ids: Set<String>) {
        guard !ids.isEmpty, var bucket = recordsByAccount[accountID] else { return }
        for id in ids {
            bucket.removeValue(forKey: id)
        }
        recordsByAccount[accountID] = bucket
    }

    /// Clears all indexed semantic vectors for `accountID`.
    public func clear(accountID: String) {
        clearGenerationByAccount[accountID, default: 0] &+= 1
        recordsByAccount.removeValue(forKey: accountID)
    }

    /// Clears all indexed semantic vectors across every account.
    public func clearAll() {
        globalClearGeneration &+= 1
        recordsByAccount.removeAll()
    }

    /// Returns the number of cached documents currently indexed for `accountID`.
    public func documentCount(accountID: String) -> Int {
        recordsByAccount[accountID]?.count ?? 0
    }

    /// Searches locally indexed documents for `accountID` excluding `excludedFolderIDs`.
    /// When `allowedIDs` is provided, only documents in that set are scored and counted toward `limit`.
    public func search(
        query: String,
        accountID: String,
        excludedFolderIDs: Set<String> = [],
        allowedIDs: Set<String>? = nil,
        limit: Int = 25,
        minimumScore: Double = 0.22
    ) -> [LocalSemanticSearchHit] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, limit > 0, let bucket = recordsByAccount[accountID], !bucket.isEmpty else {
            return []
        }

        let querySparse = Self.buildSparseVector(for: trimmed)
        let queryDense = enableNativeEmbeddings ? Self.computeDenseEmbedding(for: trimmed) : nil

        var hits: [LocalSemanticSearchHit] = []
        hits.reserveCapacity(min(bucket.count, limit))

        for record in bucket.values where !excludedFolderIDs.contains(record.folderID) {
            if let allowedIDs, !allowedIDs.contains(record.id) {
                continue
            }
            let sparseScore = Self.sparseCosine(querySparse, record.sparseVector)
            let finalScore: Double
            if let qDense = queryDense, let rDense = record.denseVector, qDense.count == rDense.count {
                // Calibrate Apple NLEmbedding dense cosine similarity above the ~0.55 background
                // baseline for unrelated English sentences so unrelated spam never leaks into hits.
                let rawDense = Self.denseCosine(qDense, rDense)
                let calibratedDense = max(0.0, (rawDense - 0.55) / 0.45)
                if sparseScore > 0 {
                    finalScore = max(sparseScore, (0.55 * calibratedDense) + (0.45 * sparseScore))
                } else {
                    finalScore = rawDense >= 0.72 ? calibratedDense : 0.0
                }
            } else {
                finalScore = sparseScore
            }

            if finalScore >= minimumScore {
                hits.append(LocalSemanticSearchHit(id: record.id, score: min(1.0, finalScore)))
            }
        }

        hits.sort { lhs, rhs in
            if abs(lhs.score - rhs.score) > 1e-9 {
                return lhs.score > rhs.score
            }
            return lhs.id < rhs.id
        }
        return Array(hits.prefix(limit))
    }

    /// Encodes the in-memory index so callers can persist it through encrypted local storage (`LocalStoreCipher`).
    public func exportSnapshotData() throws -> Data {
        let payload = SnapshotPayload(version: 1, accounts: recordsByAccount)
        return try JSONEncoder().encode(payload)
    }

    /// Restores a previously exported snapshot into memory and advances LRU sequence tracking.
    public func importSnapshotData(_ data: Data) throws {
        let payload = try JSONDecoder().decode(SnapshotPayload.self, from: data)
        guard payload.version == 1 else { return }
        recordsByAccount = payload.accounts
        let maxRestoredSequence = recordsByAccount.values
            .flatMap(\.values)
            .map(\.lastTouchedSequence)
            .max() ?? 0
        touchSequence = max(touchSequence, maxRestoredSequence)
        for accountID in recordsByAccount.keys {
            evictExcessRecordsIfNeeded(for: accountID)
        }
    }

    // MARK: - Embedding & Concept Vectorization

    private static func computeDenseEmbedding(for text: String) -> [Double]? {
        #if canImport(NaturalLanguage)
        let bounded = String(text.prefix(512))
        let languages: [NLLanguage] = [.english, .norwegian]
        for language in languages {
            if let embedding = NLEmbedding.sentenceEmbedding(for: language),
               let raw = embedding.vector(for: bounded),
               !raw.isEmpty {
                return normalizeDense(raw)
            }
        }
        #endif
        return nil
    }

    private static func normalizeDense(_ values: [Double]) -> [Double]? {
        let norm = sqrt(values.reduce(0.0) { $0 + ($1 * $1) })
        guard norm > 1e-9 else { return nil }
        return values.map { $0 / norm }
    }

    private static func denseCosine(_ lhs: [Double], _ rhs: [Double]) -> Double {
        guard lhs.count == rhs.count, !lhs.isEmpty else { return 0 }
        var dot = 0.0
        for idx in lhs.indices {
            dot += lhs[idx] * rhs[idx]
        }
        return dot
    }

    private static func sparseCosine(_ lhs: [String: Double], _ rhs: [String: Double]) -> Double {
        guard !lhs.isEmpty, !rhs.isEmpty else { return 0 }
        let (smaller, larger) = lhs.count <= rhs.count ? (lhs, rhs) : (rhs, lhs)
        var dot = 0.0
        for (key, value) in smaller {
            if let other = larger[key] {
                dot += value * other
            }
        }
        return dot
    }

    private static func buildSparseVector(for text: String) -> [String: Double] {
        let folded = text
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
            .lowercased()
        let rawTokens = folded
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
            .filter { $0.count >= 2 && !stopWords.contains($0) }

        var weights: [String: Double] = [:]
        for token in rawTokens {
            let stemmed = stem(token)
            weights["t:\(stemmed)", default: 0] += 1.0
            if let concepts = conceptMap[stemmed] ?? conceptMap[token] {
                for concept in concepts {
                    weights["c:\(concept)", default: 0] += 1.35
                }
            }
            if stemmed.count >= 4 {
                let chars = Array(stemmed)
                for idx in 0 ... (chars.count - 3) {
                    let gram = String(chars[idx ..< (idx + 3)])
                    weights["g:\(gram)", default: 0] += 0.25
                }
            }
        }

        let norm = sqrt(weights.values.reduce(0.0) { $0 + ($1 * $1) })
        guard norm > 1e-9 else { return [:] }
        return weights.mapValues { $0 / norm }
    }

    private static func stem(_ token: String) -> String {
        guard token.count > 4 else { return token }
        let suffixes = [
            "inger",
            "else",
            "ende",
            "tion",
            "ment",
            "ing",
            "ene",
            "ene",
            "ers",
            "ies",
            "ed",
            "es",
            "er",
            "en",
            "et",
            "s"
        ]
        for suffix in suffixes where token.hasSuffix(suffix) && token.count - suffix.count >= 3 {
            return String(token.dropLast(suffix.count))
        }
        return token
    }

    private static func stableHash(_ text: String) -> Int {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in text.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1_099_511_628_211
        }
        return Int(truncatingIfNeeded: hash)
    }

    private static let stopWords: Set<String> = [
        "the", "and", "for", "with", "from", "that", "this", "your", "have", "are", "was", "will",
        "our", "about", "into", "out", "all", "can", "you", "not", "but", "has", "had",
        "det", "som", "til", "fra", "med", "for", "har", "kan", "vil", "ikke", "den", "din", "ditt",
        "eller", "ved", "paa", "her", "der", "alle",
    ]

    /// Bilingual English + Norwegian semantic concept clusters used to bridge synonyms offline
    /// without external model weights or network downloads.
    private static let conceptMap: [String: [String]] = {
        let clusters: [String: [String]] = [
            "travel_flight": [
                "flight", "airline", "boarding", "itinerary", "pnr", "airport", "gate", "seat", "luggage",
                "sas", "norwegian", "lufthansa", "klm", "delta", "united", "ryanair", "trip", "booking",
                "fly", "flybillett", "flyplass", "reise", "reiserute", "innsjekk", "bestilling", "bekreftelse",
                "confirmation", "ticket", "billett", "hotel", "hotell", "reservation", "reservasjon",
            ],
            "billing_invoice": [
                "invoice", "receipt", "billing", "payment", "paid", "charge", "charged", "refund", "credit",
                "subscription", "renewal", "statement", "due", "overdue", "failed", "declined", "card",
                "faktura", "kvittering", "betaling", "belop", "forfall", "forfallsdato", "kort", "abonnement",
                "mislyktes", "refusjon", "regning", "bank", "stripe", "vipps", "tax", "skatt", "skatteetaten",
                "accounting", "regnskap", "mva", "vat", "expense", "utlegg",
            ],
            "meeting_calendar": [
                "meeting", "calendar", "invite", "invitation", "agenda", "zoom", "teams", "meet", "sync",
                "standup", "workshop", "schedule", "reschedule", "conflict", "overlap", "slot", "availability",
                "mote", "kalender", "invitasjon", "tidspunkt", "avtale", "ledig", "kollisjon", "dobbelbook",
            ],
            "delivery_shipping": [
                "package", "parcel", "delivery", "shipping", "shipped", "tracking", "courier", "order",
                "posten", "bring", "postnord", "helthjem", "dhl", "fedex", "ups", "hentekode", "pakke",
                "levering", "sending", "sporing", "ordre", "bestilt",
            ],
            "security_account": [
                "security", "alert", "warning", "breach", "vulnerability", "password", "signin", "login",
                "device", "suspicious", "unauthorized", "backup", "outage", "incident", "resolved",
                "sikkerhet", "varsel", "advarsel", "passord", "innlogging", "enhet", "hendelse", "nedetid",
            ],
            "contract_legal": [
                "contract", "agreement", "nda", "terms", "signature", "sign", "signed", "proposal",
                "renewal", "legal", "clause", "policy", "kontrakt", "avtale", "signatur", "vilkar",
            ],
        ]

        var map: [String: [String]] = [:]
        for (concept, terms) in clusters {
            for term in terms {
                let normalized = term.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current).lowercased()
                map[normalized, default: []].append(concept)
                let stemmedTerm = stem(normalized)
                if stemmedTerm != normalized {
                    map[stemmedTerm, default: []].append(concept)
                }
            }
        }
        return map
    }()
}
