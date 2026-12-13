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

import BrevBackend
import Foundation

/// Financial message classification returned by `InvoiceRadar` (Slice 7).
public enum InvoiceRadarCategory: String, Codable, Equatable, Sendable {
    case paymentFailed
    case invoiceDue
    case receipt
}

/// One detected billing/invoice/receipt email surfaced by `InvoiceRadar`.
public struct InvoiceRadarItem: Identifiable, Equatable, Sendable {
    public var id: MessageHeader.ID { header.id }
    public let header: MessageHeader
    public let sourceID: MailSourceID?
    public let category: InvoiceRadarCategory
    public let vendor: String
    public let amountText: String?

    /// Creates an invoice radar item.
    public init(
        header: MessageHeader,
        sourceID: MailSourceID?,
        category: InvoiceRadarCategory,
        vendor: String,
        amountText: String?
    ) {
        self.header = header
        self.sourceID = sourceID
        self.category = category
        self.vendor = vendor
        self.amountText = amountText
    }
}

/// Proposed non-destructive receipt filing target computed by `InvoiceRadar`.
public struct ReceiptFilingProposal: Equatable, Sendable {
    public let targetFolder: Folder
    public let items: [InvoiceRadarItem]

    /// Creates a receipt filing proposal.
    public init(targetFolder: Folder, items: [InvoiceRadarItem]) {
        self.targetFolder = targetFolder
        self.items = items
    }
}

/// Zero-network, multilingual (English + Norwegian Bokmål) scanner identifying
/// failed payments, unpaid invoices, and paid receipts across cached mail.
public enum InvoiceRadar {
    private static let amountRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?i)(?:(?:USD|EUR|NOK|GBP|SEK|DKK|kr\.?|\$|€|£)\s*\d(?:[\d\s.,]*\d)?|\d(?:[\d\s.,]*\d)?\s*(?:USD|EUR|NOK|GBP|SEK|DKK|kr\.?))"#
    )

    private static let failureKeywords = [
        "payment failed", "card declined", "billing failed", "charge failed",
        "betaling", "mislyktes", "kunne ikke belaste", "avvist", "past due", "forfalt",
    ]
    private static let invoiceKeywords = [
        "invoice", "faktura", "amount due", "forfallsdato", "til betaling", "bill ready",
    ]
    private static let receiptKeywords = [
        "receipt", "kvittering", "order confirmation", "ordrebekreftelse",
        "payment received", "betaling mottatt", "thank you for your payment", "takk for betalingen",
    ]

    /// Scans cached headers (excluding Trash and Spam) for financial notices and extracts amounts.
    public static func scan(
        headers: [MessageHeader],
        excludedFolderIDs: Set<Folder.ID> = [],
        sourceID: MailSourceID? = nil
    ) -> [InvoiceRadarItem] {
        var results: [InvoiceRadarItem] = []
        for header in headers {
            guard !excludedFolderIDs.contains(header.folderID) else { continue }
            let combined = "\(header.subject) \(header.snippet)".lowercased()
            let category: InvoiceRadarCategory
            if matchesFailure(combined) {
                category = .paymentFailed
            } else if receiptKeywords.contains(where: { combined.contains($0) }) {
                category = .receipt
            } else if invoiceKeywords.contains(where: { combined.contains($0) }) {
                category = .invoiceDue
            } else {
                continue
            }

            let vendor = normalizedVendor(from: header.from)
            let amount = extractAmount(in: "\(header.subject) \(header.snippet)")
            results.append(InvoiceRadarItem(
                header: header,
                sourceID: sourceID,
                category: category,
                vendor: vendor,
                amountText: amount
            ))
        }
        return results.sorted { lhs, rhs in
            let lRank = sortRank(lhs.category)
            let rRank = sortRank(rhs.category)
            if lRank != rRank { return lRank < rRank }
            return lhs.header.date > rhs.header.date
        }
    }

    /// Suggests a reversible receipt-filing target folder (preferring Receipts/Kvitteringer/Finance, falling back to Archive or
    /// Gmail All Mail).
    public static func proposeReceiptFiling(
        items: [InvoiceRadarItem],
        folders: [Folder]
    ) -> ReceiptFilingProposal? {
        let receipts = items.filter { $0.category == .receipt }
        guard !receipts.isEmpty else { return nil }
        let eligible = folders.filter { $0.role != .trash && $0.role != .spam }
        let preferredNames = ["receipts", "kvitteringer", "invoices", "faktura", "finance", "økonomi", "accounting"]
        let target = eligible.first { folder in
            let lower = folder.name.lowercased()
            return preferredNames.contains(where: { lower.contains($0) })
        } ?? eligible.first { $0.role == .archive }
            ?? eligible.first { $0.role == .allMail }
        guard let target else { return nil }
        let unfiled = receipts.filter { $0.header.folderID != target.id }
        guard !unfiled.isEmpty else { return nil }
        return ReceiptFilingProposal(targetFolder: target, items: unfiled)
    }

    /// Extracts the first currency amount token from text, if present.
    public static func extractAmount(in text: String) -> String? {
        guard let regex = amountRegex else { return nil }
        let range = NSRange(text.startIndex ..< text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              let swiftRange = Range(match.range, in: text)
        else { return nil }
        return text[swiftRange].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func matchesFailure(_ lower: String) -> Bool {
        if lower.contains("payment failed") || lower.contains("card declined")
            || lower.contains("billing failed") || lower.contains("past due")
            || lower.contains("kunne ikke belaste") || lower.contains("forfalt") {
            return true
        }
        return lower.contains("betaling") && lower.contains("mislyktes")
    }

    private static func sortRank(_ category: InvoiceRadarCategory) -> Int {
        switch category {
        case .paymentFailed: return 0
        case .invoiceDue: return 1
        case .receipt: return 2
        }
    }

    private static func normalizedVendor(from sender: Correspondent) -> String {
        let trimmed = sender.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmed.isEmpty { return trimmed }
        if let atIndex = sender.email.lastIndex(of: "@") {
            return String(sender.email[sender.email.index(after: atIndex)...])
        }
        return sender.email
    }
}
