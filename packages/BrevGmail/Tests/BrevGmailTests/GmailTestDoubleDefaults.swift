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

@testable import BrevGmail
import Foundation

// Production types must implement every Gmail API call. These throwing
// defaults exist only so test doubles need not implement calls they never
// exercise. They live in the test target on purpose: in Sources a missing
// production member compiled silently and failed every send at runtime.

extension GmailAPITransporting {
    func getThread(threadID: String, metadataHeaders: [String] = []) async throws -> GmailThread {
        throw GmailAPIError.invalidRequest
    }

    func createDraft(rawMIME: String, threadID: String? = nil) async throws -> GmailDraft {
        throw GmailAPIError.invalidRequest
    }

    func updateDraft(id: String, rawMIME: String, threadID: String? = nil) async throws -> GmailDraft {
        throw GmailAPIError.invalidRequest
    }

    func listDrafts(maxResults: Int, pageToken: String?) async throws -> GmailDraftPage {
        throw GmailAPIError.invalidRequest
    }

    func deleteDraft(id: String) async throws { throw GmailAPIError.invalidRequest }
    func sendDraft(id: String) async throws -> GmailMessage { throw GmailAPIError.invalidRequest }

    func sendMessage(rawMIME: String, threadID: String? = nil) async throws -> GmailMessage {
        throw GmailAPIError.invalidRequest
    }

    func listSendAs() async throws -> [GmailSendAs] { throw GmailAPIError.invalidRequest }
}

extension GmailAPIClientProtocol {
    func watchMailbox(topicName: String, labelIDs: [String]) async throws -> GmailWatchResponse {
        throw GmailAPIError.invalidRequest
    }

    func stopWatch() async throws { throw GmailAPIError.invalidRequest }

    func modifyMessageLabels(id: String, addLabelIDs: [String],
                             removeLabelIDs: [String]) async throws -> GmailMessage { throw GmailAPIError.invalidRequest }
    func modifyThreadLabels(id: String, addLabelIDs: [String],
                            removeLabelIDs: [String]) async throws -> GmailThread { throw GmailAPIError.invalidRequest }
    func trashMessage(id: String) async throws -> GmailMessage { throw GmailAPIError.invalidRequest }
    func untrashMessage(id: String) async throws -> GmailMessage { throw GmailAPIError.invalidRequest }
    func deleteMessage(id: String) async throws { throw GmailAPIError.invalidRequest }
    func trashThread(id: String) async throws -> GmailThread { throw GmailAPIError.invalidRequest }
    func untrashThread(id: String) async throws -> GmailThread { throw GmailAPIError.invalidRequest }
    func deleteThread(id: String) async throws { throw GmailAPIError.invalidRequest }
    func batchModifyMessageLabels(messageIDs: [String], addLabelIDs: [String], removeLabelIDs: [String]) async throws {
        throw GmailAPIError.invalidRequest
    }

    func batchDeleteMessages(messageIDs: [String]) async throws { throw GmailAPIError.invalidRequest }
    func createLabel(_ label: GmailLabelWrite) async throws -> GmailLabel { throw GmailAPIError.invalidRequest }
    func patchLabel(id: String, with label: GmailLabelWrite) async throws -> GmailLabel { throw GmailAPIError.invalidRequest }
    func deleteLabel(id: String) async throws { throw GmailAPIError.invalidRequest }
    func createDraft(rawMIME: String, threadID: String? = nil) async throws -> GmailDraft { throw GmailAPIError.invalidRequest }
    func updateDraft(id: String, rawMIME: String,
                     threadID: String? = nil) async throws -> GmailDraft { throw GmailAPIError.invalidRequest }
    func deleteDraft(id: String) async throws { throw GmailAPIError.invalidRequest }
    func sendDraft(id: String) async throws -> GmailMessage { throw GmailAPIError.invalidRequest }
    func sendMessage(rawMIME: String, threadID: String? = nil) async throws -> GmailMessage { throw GmailAPIError.invalidRequest }
    func listSendAs() async throws -> [GmailSendAs] { throw GmailAPIError.invalidRequest }
    func getVacationSettings() async throws -> GmailVacationSettings { throw GmailAPIError.invalidRequest }
    func updateVacationSettings(_ settings: GmailVacationSettings) async throws -> GmailVacationSettings {
        throw GmailAPIError.invalidRequest
    }

    func listFilters() async throws -> [GmailFilter] { throw GmailAPIError.invalidRequest }
    func createFilter(_ filter: GmailFilter) async throws -> GmailFilter { throw GmailAPIError.invalidRequest }
    func deleteFilter(id: String) async throws { throw GmailAPIError.invalidRequest }
}
