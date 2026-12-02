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
@testable import BrevMail
import Foundation
import Testing

@Suite("FolderSidebar disclosure decode cache and precompiled regex helpers", .serialized)
struct FolderSidebarDisclosureAndRegexCacheTests {
    @Test("FolderSidebarSourceExpansionPolicy caches decoded raw Data and invalidates on byte changes")
    func sourceExpansionDecodeCacheHitsAndInvalidates() throws {
        FolderSidebarSourceExpansionPolicy.resetDecodeCacheForTesting()
        let sourceA = MailSourceID(accountID: "acct-a", mailboxID: "mb-a")
        let sourceB = MailSourceID(accountID: "acct-b", mailboxID: "mb-b")
        let payloadA = try JSONEncoder().encode(Set([sourceA]))
        let payloadB = try JSONEncoder().encode(Set([sourceA, sourceB]))

        var decodeCalls = 0
        let customDecoder: (Data) -> Set<MailSourceID>? = { data in
            decodeCalls += 1
            return try? JSONDecoder().decode(Set<MailSourceID>.self, from: data)
        }

        let first = FolderSidebarSourceExpansionPolicy.decodeExpandedSourceIDs(from: payloadA, decode: customDecoder)
        let second = FolderSidebarSourceExpansionPolicy.decodeExpandedSourceIDs(from: payloadA, decode: customDecoder)
        #expect(first == Set([sourceA]))
        #expect(second == Set([sourceA]))
        #expect(decodeCalls == 1)

        // Mutated raw bytes miss cache and decode the updated set.
        let third = FolderSidebarSourceExpansionPolicy.decodeExpandedSourceIDs(from: payloadB, decode: customDecoder)
        let fourth = FolderSidebarSourceExpansionPolicy.decodeExpandedSourceIDs(from: payloadB, decode: customDecoder)
        #expect(third == Set([sourceA, sourceB]))
        #expect(fourth == Set([sourceA, sourceB]))
        #expect(decodeCalls == 2)
    }

    @Test("FolderSidebarSourceExpansionPolicy.encodeExpandedSourceIDs seeds cache and avoids JSON re-decode")
    func sourceExpansionEncodeSeedsCache() {
        FolderSidebarSourceExpansionPolicy.resetDecodeCacheForTesting()
        let sourceA = MailSourceID(accountID: "acct-seed", mailboxID: "mb-seed")
        let encoded = FolderSidebarSourceExpansionPolicy.encodeExpandedSourceIDs(Set([sourceA]))

        var decodeCalls = 0
        let restored = FolderSidebarSourceExpansionPolicy.decodeExpandedSourceIDs(from: encoded) { data in
            decodeCalls += 1
            return try? JSONDecoder().decode(Set<MailSourceID>.self, from: data)
        }
        #expect(restored == Set([sourceA]))
        #expect(decodeCalls == 0)
    }

    @Test("FolderSidebarSourceExpansionPolicy caches malformed payloads and short-circuits empty Data")
    func sourceExpansionHandlesEmptyAndInvalidData() {
        FolderSidebarSourceExpansionPolicy.resetDecodeCacheForTesting()
        var decodeCalls = 0
        let customDecoder: (Data) -> Set<MailSourceID>? = { data in
            decodeCalls += 1
            return try? JSONDecoder().decode(Set<MailSourceID>.self, from: data)
        }

        #expect(FolderSidebarSourceExpansionPolicy.decodeExpandedSourceIDs(from: Data(), decode: customDecoder) == nil)
        #expect(decodeCalls == 0)

        let corrupt = Data("not-json".utf8)
        #expect(FolderSidebarSourceExpansionPolicy.decodeExpandedSourceIDs(from: corrupt, decode: customDecoder) == nil)
        #expect(FolderSidebarSourceExpansionPolicy.decodeExpandedSourceIDs(from: corrupt, decode: customDecoder) == nil)
        #expect(decodeCalls == 1)
    }

    @Test("FolderDisclosureState caches decoded bytes and seeds cache on encode")
    func folderDisclosureStateDecodeCache() {
        FolderDisclosureState.resetDecodeCacheForTesting()
        let sourceA = MailSourceID(accountID: "acct-1", mailboxID: "mb-1")
        let initial = FolderDisclosureState(
            expandedBySource: [sourceA: ["projects"]],
            usesDefaultCollapsed: true
        )
        let encoded = FolderDisclosureState.encode(initial)

        var decodeCalls = 0
        let customDecoder: (Data) -> FolderDisclosureState? = { data in
            decodeCalls += 1
            return try? JSONDecoder().decode(FolderDisclosureState.self, from: data)
        }

        // Seeded directly by encode(_:).
        #expect(FolderDisclosureState.load(from: encoded, defaultCollapsed: false, decode: customDecoder) == initial)
        #expect(decodeCalls == 0)

        // After reset, decodes once then hits cache.
        FolderDisclosureState.resetDecodeCacheForTesting()
        #expect(FolderDisclosureState.load(from: encoded, defaultCollapsed: false, decode: customDecoder) == initial)
        #expect(FolderDisclosureState.load(from: encoded, defaultCollapsed: false, decode: customDecoder) == initial)
        #expect(decodeCalls == 1)
    }

    @Test("ComposeHTMLPasteSanitizer caches compiled attribute regexes case-insensitively")
    func composeHTMLPasteSanitizerCachesAttributeRegex() throws {
        let hrefLower = try #require(ComposeHTMLPasteSanitizer.attributeRegex(for: "href"))
        let hrefUpper = try #require(ComposeHTMLPasteSanitizer.attributeRegex(for: "HREF"))
        let src = try #require(ComposeHTMLPasteSanitizer.attributeRegex(for: "src"))

        #expect(hrefLower === hrefUpper)
        #expect(hrefLower !== src)

        let sanitized = try #require(ComposeHTMLPasteSanitizer.sanitize(
            #"<p><a HREF="https://example.com/docs">Docs</a></p>   <p>Next<br></p>"#
        ))
        #expect(sanitized.contains(#"href="https://example.com/docs""#))
        #expect(sanitized.contains("Docs"))
        #expect(sanitized.contains("Next"))
    }

    @Test("MessageSecurityWarningPolicy precompiled regexes detect deceptive links, bare domains, and IDN hosts")
    func messageSecurityWarningPolicyRegexBehavior() {
        let header = MessageHeader(
            id: "sec-regex-1",
            threadID: "sec-regex-1",
            folderID: "INBOX",
            from: Correspondent(name: "billing@trustedbank.com", email: "alert@phish-sender.example"),
            to: [Correspondent(email: "user@example.test")],
            subject: "Verify account",
            snippet: "Click to verify",
            date: Date(timeIntervalSince1970: 1_700_000_000)
        )
        let html = """
        <p><a href="https://evil.example/login"><span>https://trustedbank.com/account</span></a></p>
        <p><a href="https://xn--pple-43d.com/reset">Reset password</a></p>
        """
        let analysis = MessageSecurityWarningPolicy.analyze(header: header, bodyHTML: html)

        #expect(analysis.warnings.contains {
            if case .displayNameDomainMismatch(let displayed, let sender) = $0.kind {
                return displayed == "trustedbank.com" && sender == "phish-sender.example"
            }
            return false
        })
        #expect(analysis.linkWarnings.contains {
            $0.reason == .deceptiveText && $0.displayedHost == "trustedbank.com" && $0.destinationHost == "evil.example"
        })
        #expect(analysis.linkWarnings.contains {
            $0.reason == .internationalizedDomain && $0.destinationHost == "xn--pple-43d.com"
        })
    }

    @Test("ComposeInlineImageRegistry precompiled regexes extract double, single, and unquoted cid sources")
    func composeInlineImageRegistryPrecompiledRegexes() {
        let html = """
        <img alt="a" src="cid:img-double@brev" />
        <IMG SRC='cid:img-single@brev'>
        <img src=cid:img-unquoted@brev width=100>
        <img src="https://example.com/remote.png">
        """
        let cids = ComposeInlineImageRegistry.contentIDs(inHTML: html)
        #expect(cids == Set(["img-double@brev", "img-single@brev", "img-unquoted@brev"]))
    }
}
