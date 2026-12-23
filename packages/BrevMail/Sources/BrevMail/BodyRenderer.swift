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
import BrevCrypto
import Foundation

/// Document-specific values used by the reader's privacy and link-safety controls.
struct ReaderHTMLAnalysis: Sendable {
    let assets: MessageRemoteContentAssetReport
    let trackerCount: Int
    let linkWarnings: [MessageSecurityLinkWarning]

    init(_ html: String?, precomputedLinkWarnings: [MessageSecurityLinkWarning]? = nil) {
        assets = html.map(MessageRemoteContentDetector.remoteAssetReport) ?? .empty
        trackerCount = assets.hasLikelyTrackers ? html
            .map { MessageRemoteContentDetector.strippingLikelyTrackers($0).removedCount } ?? 0 : 0
        linkWarnings = precomputedLinkWarnings ?? MessageSecurityWarningPolicy.linkWarnings(in: html)
    }
}

/// The output of the body rendering pipeline. Views consume this
/// rather than raw `MessageBody`.
///
/// The crypto seam lets S/MIME processing evolve without restructuring views
/// (ADR-0028 invariant 3).
public struct RenderedBody: Sendable {
    /// HTML content ready for display, or `nil` if unavailable.
    public private(set) var html: String?
    private(set) var htmlAnalysis: ReaderHTMLAnalysis
    /// Plaintext content, or `nil` if unavailable.
    public let plainText: String?
    /// Attachments after any decryption unwrapping.
    public let attachments: [Attachment]
    /// Message signing/decryption status for trust UI.
    public let securityState: MessageSecurityState
    /// Original transport authentication header for the reader's local sender checks.
    public let authenticationResults: String?
    /// Normalized `cid:` identifiers referenced by the pre-rewrite HTML so
    /// attachment filtering stays consistent after `cid:` sources become `data:` URLs.
    let referencedInlineContentIDs: Set<String>

    public init(
        html: String?,
        plainText: String?,
        attachments: [Attachment],
        securityState: MessageSecurityState = .none,
        authenticationResults: String? = nil
    ) {
        self.html = html
        htmlAnalysis = ReaderHTMLAnalysis(html)
        self.plainText = plainText
        self.attachments = attachments
        self.securityState = securityState
        self.authenticationResults = authenticationResults
        referencedInlineContentIDs = MessageInlineCIDRenderPolicy.referencedContentIDs(in: html)
    }

    init(
        html: String?,
        plainText: String?,
        attachments: [Attachment],
        securityState: MessageSecurityState = .none,
        authenticationResults: String? = nil,
        referencedInlineContentIDs: Set<String>
    ) {
        self.html = html
        htmlAnalysis = ReaderHTMLAnalysis(html)
        self.plainText = plainText
        self.attachments = attachments
        self.securityState = securityState
        self.authenticationResults = authenticationResults
        self.referencedInlineContentIDs = referencedInlineContentIDs
    }

    /// Inline attachment enrichment rewrites `cid:` images to `data:` URLs without
    /// changing anchor links, so precomputed `linkWarnings` are retained without
    /// re-scanning multi-megabyte base64 data URIs.
    func replacingHTML(_ html: String?) -> Self {
        var copy = self
        copy.html = html
        copy.htmlAnalysis = ReaderHTMLAnalysis(
            html,
            precomputedLinkWarnings: html == nil ? [] : htmlAnalysis.linkWarnings
        )
        return copy
    }
}

/// Actor that transforms a `MessageBody` into a `RenderedBody`.
///
/// v1 implementation is identity — the body passes through unchanged.
/// The pipeline inserts S/MIME processing before producing `RenderedBody`.
/// The actor boundary ensures decryption work runs
/// off the main thread.
public actor BodyRenderer {
    private let cryptoProcessor: any CryptoBodyProcessing

    public init(cryptoProcessor: any CryptoBodyProcessing = BrevCryptoProcessor()) {
        self.cryptoProcessor = cryptoProcessor
    }

    /// Recomputes privacy metadata off the UI actor after inline attachments are resolved.
    func replacingHTML(in body: RenderedBody, with html: String?) -> RenderedBody { body.replacingHTML(html) }

    /// Render a message body through the pipeline.
    ///
    /// v1: identity transform. v2: decrypt → sanitize → produce
    /// `RenderedBody`.
    public func render(_ body: MessageBody) async -> RenderedBody {
        let interval = MailUIPerformanceDiagnostics.beginInterval("Body Render")
        defer { MailUIPerformanceDiagnostics.endInterval(interval) }
        let processed = await cryptoProcessor.process(body: body)
        let rendered = RenderedBody(
            html: processed.body.html,
            plainText: processed.body.plainText,
            attachments: processed.body.attachments,
            securityState: processed.securityState,
            authenticationResults: body.authenticationResults
        )
        MailUIPerformanceDiagnostics.logBodyRenderFinished(
            hasHTML: rendered.html != nil,
            hasPlainText: rendered.plainText != nil,
            attachmentCount: rendered.attachments.count,
            durationMilliseconds: MailUIPerformanceDiagnostics.durationMilliseconds(since: interval.startedAt)
        )
        return rendered
    }
}
