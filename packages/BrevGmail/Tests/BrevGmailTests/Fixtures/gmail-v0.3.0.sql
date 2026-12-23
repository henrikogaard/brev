-- Written by the v0.3.0 Gmail store with synthetic data, then dumped table by table.
-- Keep it as v0.3.0 wrote it. Later formats need their own fixture.
BEGIN;
CREATE TABLE gmail_accounts (
    account_id TEXT PRIMARY KEY NOT NULL,
    email_address TEXT NOT NULL,
    history_id TEXT,
    last_full_sync_at REAL,
    last_delta_sync_at REAL,
    metadata_headers_version INTEGER NOT NULL DEFAULT 0
);
INSERT INTO gmail_accounts (account_id, email_address, history_id, last_full_sync_at, last_delta_sync_at, metadata_headers_version) VALUES ('gmail-api:101', 'ola@example.test', '1001', 1796000000.0, 1796100000.0, 1);
INSERT INTO gmail_accounts (account_id, email_address, history_id, last_full_sync_at, last_delta_sync_at, metadata_headers_version) VALUES ('gmail-api:202', 'jobb@example.test', '2002', 1796000000.0, 1796100000.0, 1);
CREATE TABLE gmail_labels (
    account_id TEXT NOT NULL,
    label_id TEXT NOT NULL,
    name TEXT NOT NULL,
    type TEXT,
    label_list_visibility TEXT,
    message_list_visibility TEXT,
    color_json BLOB,
    messages_total INTEGER,
    messages_unread INTEGER,
    threads_total INTEGER,
    threads_unread INTEGER,
    PRIMARY KEY (account_id, label_id),
    FOREIGN KEY (account_id) REFERENCES gmail_accounts(account_id) ON DELETE CASCADE
);
INSERT INTO gmail_labels (account_id, label_id, name, type, label_list_visibility, message_list_visibility, color_json, messages_total, messages_unread, threads_total, threads_unread) VALUES ('gmail-api:101', 'INBOX', 'INBOX', 'system', NULL, NULL, NULL, 2, 1, NULL, NULL);
INSERT INTO gmail_labels (account_id, label_id, name, type, label_list_visibility, message_list_visibility, color_json, messages_total, messages_unread, threads_total, threads_unread) VALUES ('gmail-api:101', 'UNREAD', 'UNREAD', 'system', NULL, NULL, NULL, NULL, NULL, NULL, NULL);
INSERT INTO gmail_labels (account_id, label_id, name, type, label_list_visibility, message_list_visibility, color_json, messages_total, messages_unread, threads_total, threads_unread) VALUES ('gmail-api:101', 'Label_1', 'Kvitteringer/2026', 'user', 'labelShow', 'show', CAST('{"textColor":"#ffffff","backgroundColor":"#16a765"}' AS BLOB), NULL, NULL, NULL, NULL);
INSERT INTO gmail_labels (account_id, label_id, name, type, label_list_visibility, message_list_visibility, color_json, messages_total, messages_unread, threads_total, threads_unread) VALUES ('gmail-api:202', 'INBOX', 'INBOX', 'system', NULL, NULL, NULL, 2, 1, NULL, NULL);
INSERT INTO gmail_labels (account_id, label_id, name, type, label_list_visibility, message_list_visibility, color_json, messages_total, messages_unread, threads_total, threads_unread) VALUES ('gmail-api:202', 'UNREAD', 'UNREAD', 'system', NULL, NULL, NULL, NULL, NULL, NULL, NULL);
INSERT INTO gmail_labels (account_id, label_id, name, type, label_list_visibility, message_list_visibility, color_json, messages_total, messages_unread, threads_total, threads_unread) VALUES ('gmail-api:202', 'Label_1', 'Kvitteringer/2026', 'user', 'labelShow', 'show', CAST('{"backgroundColor":"#16a765","textColor":"#ffffff"}' AS BLOB), NULL, NULL, NULL, NULL);
CREATE TABLE gmail_messages (
    account_id TEXT NOT NULL,
    message_id TEXT NOT NULL,
    thread_id TEXT,
    internal_date INTEGER,
    content_hash INTEGER,
    message_json BLOB NOT NULL,
    PRIMARY KEY (account_id, message_id),
    FOREIGN KEY (account_id) REFERENCES gmail_accounts(account_id) ON DELETE CASCADE
);
INSERT INTO gmail_messages (account_id, message_id, thread_id, internal_date, content_hash, message_json) VALUES ('gmail-api:101', 'm-1', 't-1', 1796120000000, 3552198692959249743, CAST('{"labelIds":["INBOX","UNREAD","Label_1"],"internalDate":"1796120000000","threadId":"t-1","id":"m-1","snippet":"Snippet Faktura","historyId":"900","payload":{"partId":"","headers":[{"value":"Faktura","name":"Subject"},{"value":"\"Kari Nordmann\" <kari@example.test>","name":"From"},{"value":"Ola <ola@example.test>","name":"To"},{"value":"Tue, 01 Dec 2026 12:00:00 +0100","name":"Date"},{"value":"<m-1@example.test>","name":"Message-ID"}],"mimeType":"multipart\/mixed","parts":[{"partId":"1","headers":[],"body":{"size":9,"attachmentId":"remote-att-1"},"mimeType":"application\/pdf","parts":[],"filename":"faktura.pdf"}]}}' AS BLOB));
INSERT INTO gmail_messages (account_id, message_id, thread_id, internal_date, content_hash, message_json) VALUES ('gmail-api:101', 'm-2', 't-1', NULL, -1342252828056628022, CAST('{"labelIds":["INBOX"],"snippet":"Snippet Svar på faktura","id":"m-2","historyId":"900","threadId":"t-1","payload":{"headers":[{"name":"Subject","value":"Svar på faktura"},{"name":"From","value":"\"Kari Nordmann\" <kari@example.test>"},{"name":"To","value":"Ola <ola@example.test>"},{"name":"Date","value":"Tue, 01 Dec 2026 12:00:00 +0100"},{"name":"Message-ID","value":"<m-2@example.test>"}],"parts":[],"mimeType":"text\/plain","partId":""}}' AS BLOB));
INSERT INTO gmail_messages (account_id, message_id, thread_id, internal_date, content_hash, message_json) VALUES ('gmail-api:202', 'm-1', 't-1', 1796120000000, 3552198692959249743, CAST('{"id":"m-1","payload":{"parts":[{"parts":[],"mimeType":"application\/pdf","filename":"faktura.pdf","partId":"1","headers":[],"body":{"attachmentId":"remote-att-1","size":9}}],"mimeType":"multipart\/mixed","partId":"","headers":[{"name":"Subject","value":"Faktura"},{"name":"From","value":"\"Kari Nordmann\" <kari@example.test>"},{"name":"To","value":"Ola <ola@example.test>"},{"name":"Date","value":"Tue, 01 Dec 2026 12:00:00 +0100"},{"name":"Message-ID","value":"<m-1@example.test>"}]},"snippet":"Snippet Faktura","threadId":"t-1","historyId":"900","internalDate":"1796120000000","labelIds":["INBOX","UNREAD","Label_1"]}' AS BLOB));
INSERT INTO gmail_messages (account_id, message_id, thread_id, internal_date, content_hash, message_json) VALUES ('gmail-api:202', 'm-2', 't-1', NULL, -1342252828056628022, CAST('{"labelIds":["INBOX"],"snippet":"Snippet Svar på faktura","id":"m-2","historyId":"900","threadId":"t-1","payload":{"partId":"","headers":[{"name":"Subject","value":"Svar på faktura"},{"name":"From","value":"\"Kari Nordmann\" <kari@example.test>"},{"name":"To","value":"Ola <ola@example.test>"},{"name":"Date","value":"Tue, 01 Dec 2026 12:00:00 +0100"},{"name":"Message-ID","value":"<m-2@example.test>"}],"parts":[],"mimeType":"text\/plain"}}' AS BLOB));
CREATE TABLE gmail_message_labels (
    account_id TEXT NOT NULL,
    message_id TEXT NOT NULL,
    label_id TEXT NOT NULL,
    PRIMARY KEY (account_id, message_id, label_id),
    FOREIGN KEY (account_id, message_id)
        REFERENCES gmail_messages(account_id, message_id) ON DELETE CASCADE,
    FOREIGN KEY (account_id, label_id)
        REFERENCES gmail_labels(account_id, label_id) ON DELETE CASCADE
);
INSERT INTO gmail_message_labels (account_id, message_id, label_id) VALUES ('gmail-api:101', 'm-1', 'INBOX');
INSERT INTO gmail_message_labels (account_id, message_id, label_id) VALUES ('gmail-api:101', 'm-1', 'UNREAD');
INSERT INTO gmail_message_labels (account_id, message_id, label_id) VALUES ('gmail-api:101', 'm-1', 'Label_1');
INSERT INTO gmail_message_labels (account_id, message_id, label_id) VALUES ('gmail-api:101', 'm-2', 'INBOX');
INSERT INTO gmail_message_labels (account_id, message_id, label_id) VALUES ('gmail-api:202', 'm-1', 'INBOX');
INSERT INTO gmail_message_labels (account_id, message_id, label_id) VALUES ('gmail-api:202', 'm-1', 'UNREAD');
INSERT INTO gmail_message_labels (account_id, message_id, label_id) VALUES ('gmail-api:202', 'm-1', 'Label_1');
INSERT INTO gmail_message_labels (account_id, message_id, label_id) VALUES ('gmail-api:202', 'm-2', 'INBOX');
CREATE TABLE gmail_bodies (
    account_id TEXT NOT NULL,
    message_id TEXT NOT NULL,
    body_json BLOB NOT NULL,
    PRIMARY KEY (account_id, message_id),
    FOREIGN KEY (account_id) REFERENCES gmail_accounts(account_id) ON DELETE CASCADE
);
INSERT INTO gmail_bodies (account_id, message_id, body_json) VALUES ('gmail-api:101', 'm-1', CAST('{"messageID":"m-1","html":"<p>Beløp 100 kr<\/p>","isBulkPrecedence":false,"plainText":"Beløp 100 kr","attachments":[]}' AS BLOB));
CREATE TABLE gmail_raw_sources (
    account_id TEXT NOT NULL,
    message_id TEXT NOT NULL,
    raw_source TEXT NOT NULL,
    PRIMARY KEY (account_id, message_id),
    FOREIGN KEY (account_id) REFERENCES gmail_accounts(account_id) ON DELETE CASCADE
);
INSERT INTO gmail_raw_sources (account_id, message_id, raw_source) VALUES ('gmail-api:101', 'm-1', CAST(X'5375626a6563743a2046616b747572610d0a0d0a42656cc3b87020313030206b720d0a' AS TEXT));
INSERT INTO gmail_raw_sources (account_id, message_id, raw_source) VALUES ('gmail-api:101', 'm-2', X'5375626a6563743a20537661720d0a0d0a4c6174696e3a20e6f8e5');
CREATE TABLE gmail_attachments (
    account_id TEXT NOT NULL,
    attachment_id TEXT NOT NULL,
    data BLOB NOT NULL,
    PRIMARY KEY (account_id, attachment_id),
    FOREIGN KEY (account_id) REFERENCES gmail_accounts(account_id) ON DELETE CASCADE
);
INSERT INTO gmail_attachments (account_id, attachment_id, data) VALUES ('gmail-api:101', 'gmail-attachment:m-1:1', X'255044462d312e340a');
INSERT INTO gmail_attachments (account_id, attachment_id, data) VALUES ('gmail-api:101', 'older-attachment-id', CAST('other' AS BLOB));
CREATE TABLE gmail_staged_drafts (
    account_id TEXT NOT NULL,
    draft_id TEXT NOT NULL,
    remote_id TEXT,
    draft_json BLOB NOT NULL,
    PRIMARY KEY (account_id, draft_id),
    FOREIGN KEY (account_id) REFERENCES gmail_accounts(account_id) ON DELETE CASCADE
);
INSERT INTO gmail_staged_drafts (account_id, draft_id, remote_id, draft_json) VALUES ('gmail-api:101', 'draft-local', NULL, CAST('{"subject":"Aldri lagret","id":"draft-local","htmlBody":"<p>Bare her<\/p>","cc":[],"attachmentIDs":["stage-1","stage-2"],"securityMode":{"none":{}},"bcc":[],"to":[{"name":"Kari","email":"kari@example.test"}],"identityID":"ola@example.test"}' AS BLOB));
INSERT INTO gmail_staged_drafts (account_id, draft_id, remote_id, draft_json) VALUES ('gmail-api:101', 'draft-saved', 'r-77', CAST('{"subject":"Re: Faktura","remoteID":"r-77","id":"draft-saved","htmlBody":"<p>Takk<\/p>","threadID":"t-1","cc":[],"attachmentIDs":[],"securityMode":{"none":{}},"inReplyToMessageID":"<m-1@example.test>","bcc":[],"to":[]}' AS BLOB));
CREATE TABLE gmail_staged_attachments (
    account_id TEXT NOT NULL,
    attachment_id TEXT NOT NULL,
    draft_id TEXT NOT NULL,
    attachment_json BLOB NOT NULL,
    byte_count INTEGER NOT NULL,
    PRIMARY KEY (account_id, attachment_id),
    FOREIGN KEY (account_id) REFERENCES gmail_accounts(account_id) ON DELETE CASCADE
);
INSERT INTO gmail_staged_attachments (account_id, attachment_id, draft_id, attachment_json, byte_count) VALUES ('gmail-api:101', 'stage-1', 'draft-local', CAST('{"isInline":false,"draftID":"draft-local","mimeType":"application\/pdf","filename":"tilbud.pdf","id":"stage-1","data":"JVBERi10aWxidWQ="}' AS BLOB), 11);
INSERT INTO gmail_staged_attachments (account_id, attachment_id, draft_id, attachment_json, byte_count) VALUES ('gmail-api:101', 'stage-2', 'draft-local', CAST('{"draftID":"draft-local","contentID":"logo@brev","mimeType":"image\/png","id":"stage-2","isInline":true,"filename":"logo.png","data":"iVBORwD\/"}' AS BLOB), 6);
CREATE TABLE gmail_scheduled_sends (
    account_id TEXT NOT NULL,
    draft_id TEXT NOT NULL,
    draft_json BLOB NOT NULL,
    mime BLOB NOT NULL,
    scheduled_at REAL NOT NULL,
    state TEXT NOT NULL DEFAULT 'waiting',
    attempt_id TEXT,
    owner_id TEXT,
    attempt_count INTEGER NOT NULL DEFAULT 0,
    next_attempt_at REAL,
    last_error TEXT,
    PRIMARY KEY(account_id, draft_id),
    FOREIGN KEY(account_id) REFERENCES gmail_accounts(account_id) ON DELETE CASCADE
);
INSERT INTO gmail_scheduled_sends (account_id, draft_id, draft_json, mime, scheduled_at, state, attempt_id, owner_id, attempt_count, next_attempt_at, last_error) VALUES ('gmail-api:101', 's-waiting', CAST('{"subject":"Planlagt s-waiting","id":"s-waiting","htmlBody":"<p>s-waiting<\/p>","cc":[],"attachmentIDs":[],"securityMode":{"none":{}},"bcc":[],"to":[],"scheduledFor":821692800}' AS BLOB), X'5375626a6563743a20506c616e6c61677420732d77616974696e670d0a0d0a732d77616974696e670d0a', 1800000000.0, 'waiting', NULL, NULL, 0, NULL, NULL);
INSERT INTO gmail_scheduled_sends (account_id, draft_id, draft_json, mime, scheduled_at, state, attempt_id, owner_id, attempt_count, next_attempt_at, last_error) VALUES ('gmail-api:101', 's-retry', CAST('{"attachmentIDs":[],"subject":"Planlagt s-retry","to":[],"id":"s-retry","bcc":[],"scheduledFor":821692860,"htmlBody":"<p>s-retry<\/p>","cc":[],"securityMode":{"none":{}}}' AS BLOB), X'5375626a6563743a20506c616e6c61677420732d72657472790d0a0d0a732d72657472790d0a', 1800000060.0, 'waiting', NULL, 'run-1', 1, 1800000900.0, 'Offline');
INSERT INTO gmail_scheduled_sends (account_id, draft_id, draft_json, mime, scheduled_at, state, attempt_id, owner_id, attempt_count, next_attempt_at, last_error) VALUES ('gmail-api:101', 's-review', CAST('{"subject":"Planlagt s-review","id":"s-review","htmlBody":"<p>s-review<\/p>","cc":[],"attachmentIDs":[],"securityMode":{"none":{}},"bcc":[],"to":[],"scheduledFor":821692920}' AS BLOB), X'5375626a6563743a20506c616e6c61677420732d7265766965770d0a0d0a732d7265766965770d0a', 1800000120.0, 'needsReview', NULL, 'run-1', 1, NULL, 'Offline');
INSERT INTO gmail_scheduled_sends (account_id, draft_id, draft_json, mime, scheduled_at, state, attempt_id, owner_id, attempt_count, next_attempt_at, last_error) VALUES ('gmail-api:101', 's-delivering', CAST('{"attachmentIDs":[],"subject":"Planlagt s-delivering","to":[],"id":"s-delivering","bcc":[],"scheduledFor":821692980,"htmlBody":"<p>s-delivering<\/p>","cc":[],"securityMode":{"none":{}}}' AS BLOB), X'5375626a6563743a20506c616e6c61677420732d64656c69766572696e670d0a0d0a732d64656c69766572696e670d0a', 1800000180.0, 'delivering', 'CA97848D-2290-4F3E-A31C-7886AB2307BE', 'run-1', 1, NULL, NULL);
CREATE INDEX gmail_messages_thread_idx
    ON gmail_messages(account_id, thread_id);
CREATE INDEX gmail_staged_drafts_remote_idx ON gmail_staged_drafts(account_id, remote_id);
CREATE INDEX gmail_staged_attachments_draft_idx ON gmail_staged_attachments(account_id, draft_id);
CREATE INDEX gmail_scheduled_due_idx ON gmail_scheduled_sends(account_id, state, scheduled_at);
CREATE INDEX gmail_conversation_idx ON gmail_messages (
    account_id, COALESCE(NULLIF(thread_id, ''), message_id), message_id
);
CREATE INDEX gmail_messages_received_idx
    ON gmail_messages(account_id, internal_date DESC, message_id);
CREATE INDEX gmail_message_labels_label_idx
    ON gmail_message_labels(account_id, label_id, message_id);
PRAGMA user_version = 6;
COMMIT;
