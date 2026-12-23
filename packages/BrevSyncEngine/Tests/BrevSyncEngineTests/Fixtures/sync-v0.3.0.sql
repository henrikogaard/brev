-- Written by the v0.3.0 sync store with synthetic data, then dumped table by table.
-- Keep it as v0.3.0 wrote it. Later formats need their own fixture.
BEGIN;
CREATE TABLE accounts (
        id         TEXT PRIMARY KEY,
        created_at INTEGER NOT NULL
    );
INSERT INTO accounts (id, created_at) VALUES ('imap:ola@example.test', 1797946076);
CREATE TABLE folder_sync_state (
        account_id      TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
        folder_id       TEXT NOT NULL,
        uid_validity    INTEGER,
        highest_mod_seq INTEGER,
        uid_next        INTEGER,
        last_sync_date  INTEGER,
        sync_tier       INTEGER NOT NULL DEFAULT 0,
        next_page_token TEXT,
        PRIMARY KEY (account_id, folder_id)
    );
INSERT INTO folder_sync_state (account_id, folder_id, uid_validity, highest_mod_seq, uid_next, last_sync_date, sync_tier, next_page_token) VALUES ('imap:ola@example.test', 'INBOX', 7, 9007199254740993, NULL, NULL, 0, NULL);
INSERT INTO folder_sync_state (account_id, folder_id, uid_validity, highest_mod_seq, uid_next, last_sync_date, sync_tier, next_page_token) VALUES ('imap:ola@example.test', 'Archive', 11, 12, 13, 1796100000, 1, NULL);
CREATE TABLE message_headers (
        account_id  TEXT    NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
        folder_id   TEXT    NOT NULL,
        uid         INTEGER NOT NULL,
        message_id  TEXT    NOT NULL,
        date_ts     INTEGER NOT NULL,
        is_dirty    INTEGER NOT NULL DEFAULT 0,
        header_json BLOB    NOT NULL,
        PRIMARY KEY (account_id, folder_id, uid)
    );
INSERT INTO message_headers (account_id, folder_id, uid, message_id, date_ts, is_dirty, header_json) VALUES ('imap:ola@example.test', 'INBOX', 1, 'INBOX:1', 1796120001, 0, CAST('{"snippet":"Utdrag Faktura","internalDate":1796120500,"references":[],"id":"INBOX:1","isAnswered":false,"threadID":"root@example.test","replyTo":[],"isRead":true,"to":[{"email":"ola@example.test","name":"Ola"}],"isFlagged":false,"messageID":"m1@example.test","cc":[],"bcc":[],"date":1796120001,"subject":"Faktura","hasAttachments":true,"from":{"email":"kari@example.test","name":"\"Kari Nordmann\""},"folderID":"INBOX","isForwarded":false,"labels":["\\Important"]}' AS BLOB));
INSERT INTO message_headers (account_id, folder_id, uid, message_id, date_ts, is_dirty, header_json) VALUES ('imap:ola@example.test', 'INBOX', 2, 'INBOX:2', 1796120002, 1, CAST('{"to":[{"email":"ola@example.test","name":"Ola"}],"isFlagged":true,"isForwarded":false,"hasAttachments":false,"from":{"name":"\"Kari Nordmann\"","email":"kari@example.test"},"folderID":"INBOX","cc":[],"replyTo":[],"id":"INBOX:2","snippet":"Utdrag Møte","isRead":false,"inReplyTo":"root@example.test","bcc":[],"messageID":"m2@example.test","references":["root@example.test"],"date":1796120002,"flagColor":0,"subject":"Møte","threadID":"root@example.test","isAnswered":false}' AS BLOB));
INSERT INTO message_headers (account_id, folder_id, uid, message_id, date_ts, is_dirty, header_json) VALUES ('imap:ola@example.test', 'INBOX', 3, 'INBOX:3', 1796120003, 0, CAST('{"references":["root@example.test"],"inReplyTo":"root@example.test","bcc":[],"threadID":"root@example.test","to":[{"name":"Ola","email":"ola@example.test"}],"snippet":"Utdrag Eldre melding","isRead":true,"messageID":"m3@example.test","subject":"Eldre melding","cc":[],"id":"INBOX:3","isForwarded":false,"hasAttachments":false,"date":1796120003,"folderID":"INBOX","isFlagged":false,"from":{"name":"\"Kari Nordmann\"","email":"kari@example.test"},"isAnswered":false,"replyTo":[]}' AS BLOB));
CREATE TABLE message_bodies (
        account_id  TEXT    NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
        message_id  TEXT    NOT NULL,
        raw_source  BLOB    NOT NULL,
        fetched_at  INTEGER NOT NULL,
        size_bytes  INTEGER NOT NULL,
        original_bytes INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY (account_id, message_id)
    );
INSERT INTO message_bodies (account_id, message_id, raw_source, fetched_at, size_bytes, original_bytes) VALUES ('imap:ola@example.test', 'INBOX:1', X'5375626a6563743a2046616b747572610d0a0d0a5665646c6167742066616b7475726120666f72206875736c6569650d0a', 1797946076, 49, 1);
INSERT INTO message_bodies (account_id, message_id, raw_source, fetched_at, size_bytes, original_bytes) VALUES ('imap:ola@example.test', 'INBOX:2', X'5375626a6563743a204dc3b874650d0a0d0a4c6174696e3a20e6f8e5', 1797946076, 28, 0);
CREATE VIRTUAL TABLE message_search USING fts5(
        account_id UNINDEXED,
        message_id UNINDEXED,
        folder_id UNINDEXED,
        subject,
        snippet,
        participants,
        body,
        subject_normalized,
        snippet_normalized,
        participants_normalized,
        body_normalized
    );
INSERT INTO message_search (rowid, account_id, message_id, folder_id, subject, snippet, participants, body, subject_normalized, snippet_normalized, participants_normalized, body_normalized) VALUES (3, 'imap:ola@example.test', 'INBOX:3', 'INBOX', 'Eldre melding', 'Utdrag Eldre melding', '"Kari Nordmann" kari@example.test Ola ola@example.test', '', 'eldre melding', 'utdrag eldre melding', '"kari nordmann" kari@example.test ola ola@example.test', '');
INSERT INTO message_search (rowid, account_id, message_id, folder_id, subject, snippet, participants, body, subject_normalized, snippet_normalized, participants_normalized, body_normalized) VALUES (4, 'imap:ola@example.test', 'INBOX:1', 'INBOX', 'Faktura', 'Utdrag Faktura', '"Kari Nordmann" kari@example.test Ola ola@example.test', 'Vedlagt faktura for husleie', 'faktura', 'utdrag faktura', '"kari nordmann" kari@example.test ola ola@example.test', 'vedlagt faktura for husleie');
INSERT INTO message_search (rowid, account_id, message_id, folder_id, subject, snippet, participants, body, subject_normalized, snippet_normalized, participants_normalized, body_normalized) VALUES (5, 'imap:ola@example.test', 'INBOX:2', 'INBOX', 'Møte', 'Utdrag Møte', '"Kari Nordmann" kari@example.test Ola ola@example.test', 'Latin: æøå', 'mote', 'utdrag mote', '"kari nordmann" kari@example.test ola ola@example.test', 'latin: aeoa');
CREATE TABLE conversation_links (
    account_id TEXT NOT NULL, folder_id TEXT NOT NULL, uid INTEGER NOT NULL, identifier TEXT NOT NULL,
    PRIMARY KEY(account_id, folder_id, uid, identifier),
    FOREIGN KEY(account_id, folder_id, uid) REFERENCES message_headers(account_id, folder_id, uid) ON DELETE CASCADE
);
INSERT INTO conversation_links (account_id, folder_id, uid, identifier) VALUES ('imap:ola@example.test', 'INBOX', 1, 'm1@example.test');
INSERT INTO conversation_links (account_id, folder_id, uid, identifier) VALUES ('imap:ola@example.test', 'INBOX', 2, 'm2@example.test');
INSERT INTO conversation_links (account_id, folder_id, uid, identifier) VALUES ('imap:ola@example.test', 'INBOX', 2, 'root@example.test');
INSERT INTO conversation_links (account_id, folder_id, uid, identifier) VALUES ('imap:ola@example.test', 'INBOX', 3, 'm3@example.test');
INSERT INTO conversation_links (account_id, folder_id, uid, identifier) VALUES ('imap:ola@example.test', 'INBOX', 3, 'root@example.test');
CREATE VIRTUAL TABLE attachment_search USING fts5(
        account_id UNINDEXED,
        message_id UNINDEXED,
        folder_id UNINDEXED,
        attachment_id UNINDEXED,
        name,
        content,
        content_normalized
    );
INSERT INTO attachment_search (rowid, account_id, message_id, folder_id, attachment_id, name, content, content_normalized) VALUES (1, 'imap:ola@example.test', 'INBOX:1', 'INBOX', 'part-2', 'faktura.pdf', 'Kontonummer og beløp', 'kontonummer og belop');
CREATE TABLE imap_page_windows (
    account_id TEXT NOT NULL,
    folder_id TEXT NOT NULL,
    page_key TEXT NOT NULL,
    uid INTEGER NOT NULL,
    PRIMARY KEY (account_id, folder_id, page_key, uid),
    FOREIGN KEY (account_id, folder_id)
        REFERENCES folder_sync_state(account_id, folder_id) ON DELETE CASCADE,
    FOREIGN KEY (account_id, folder_id, uid)
        REFERENCES message_headers(account_id, folder_id, uid) ON DELETE CASCADE
);
INSERT INTO imap_page_windows (account_id, folder_id, page_key, uid) VALUES ('imap:ola@example.test', 'INBOX', 'first', 1);
INSERT INTO imap_page_windows (account_id, folder_id, page_key, uid) VALUES ('imap:ola@example.test', 'INBOX', 'first', 2);
INSERT INTO imap_page_windows (account_id, folder_id, page_key, uid) VALUES ('imap:ola@example.test', 'INBOX', '1', 3);
CREATE TABLE imap_legacy_imports (
    account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
    folder_id TEXT NOT NULL,
    PRIMARY KEY (account_id, folder_id)
);
INSERT INTO imap_legacy_imports (account_id, folder_id) VALUES ('imap:ola@example.test', 'Sent');
CREATE TABLE imap_legacy_recovery (
        account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
        folder_id TEXT NOT NULL,
        message_id TEXT NOT NULL,
        header_json TEXT,
        uid_validity INTEGER,
        header_confirmed INTEGER NOT NULL DEFAULT 0,
        source_confirmed INTEGER NOT NULL DEFAULT 0,
        PRIMARY KEY (account_id, message_id)
    );
INSERT INTO imap_legacy_recovery (account_id, folder_id, message_id, header_json, uid_validity, header_confirmed, source_confirmed) VALUES ('imap:ola@example.test', 'Sent', 'Sent:40', '{"inReplyTo":"root@example.test","references":["root@example.test"],"bcc":[],"threadID":"root@example.test","to":[{"name":"Ola","email":"ola@example.test"}],"snippet":"Utdrag Sendt før oppgradering","isRead":true,"messageID":"m40@example.test","subject":"Sendt før oppgradering","cc":[],"id":"Sent:40","isForwarded":false,"hasAttachments":false,"date":1796120040,"folderID":"Sent","isFlagged":false,"from":{"name":"\"Kari Nordmann\"","email":"kari@example.test"},"isAnswered":false,"replyTo":[]}', 3, 0, 0);
CREATE TABLE message_search_index (
        account_id TEXT NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
        message_id TEXT NOT NULL,
        folder_id  TEXT NOT NULL,
        fts_rowid  INTEGER NOT NULL,
        PRIMARY KEY (account_id, message_id)
    );
INSERT INTO message_search_index (account_id, message_id, folder_id, fts_rowid) VALUES ('imap:ola@example.test', 'INBOX:1', 'INBOX', 4);
INSERT INTO message_search_index (account_id, message_id, folder_id, fts_rowid) VALUES ('imap:ola@example.test', 'INBOX:2', 'INBOX', 5);
INSERT INTO message_search_index (account_id, message_id, folder_id, fts_rowid) VALUES ('imap:ola@example.test', 'INBOX:3', 'INBOX', 3);
CREATE INDEX idx_msg_message_id
        ON message_headers (account_id, message_id);
CREATE INDEX idx_msg_date
        ON message_headers (account_id, folder_id, date_ts DESC);
CREATE INDEX idx_conversation_identifier
    ON conversation_links(account_id, identifier, folder_id, uid);
CREATE INDEX idx_imap_window_header
    ON imap_page_windows(account_id, folder_id, uid);
CREATE INDEX idx_imap_attachment_headers
    ON message_headers(account_id, folder_id, json_extract(CAST(header_json AS TEXT), '$.hasAttachments'));
CREATE INDEX idx_imap_recovery_folder ON imap_legacy_recovery(account_id, folder_id, header_confirmed);
CREATE INDEX idx_message_search_folder
        ON message_search_index (account_id, folder_id);
CREATE INDEX idx_msg_dirty
        ON message_headers (account_id, message_id)
        WHERE is_dirty = 1;
PRAGMA user_version = 11;
COMMIT;
