# Compose, Rich HTML & Draft Preservation

> Consolidates former ADRs `0024`, `0038`, and `0093`.

## Goals

Composing, replying, forwarding, and reopening drafts across devices must feel as fluid as Apple Mail or Mimestream while **never silently flattening formatting or losing attachments**.

## Compose Surface

- **Native text editors:** AppKit `NSTextView` on macOS and UIKit `UITextView` on iOS inside shared `ComposeView` orchestration, supporting both detached windows and the macOS inline docked reply bar under the reader (with quick reply starters, Send, Send Later, Undo Send countdown, and opt-in AI Writer).
- **Rich HTML compose (v2, expanded beyond former ADR-0038 MVP):**
  - Supports bold, italic, underline, strikethrough (`<s>`), headings (`<h1>`–`<h3>`), safe links (`http`/`https`/`mailto`), line breaks, ordered/unordered lists, quoted replies, inline `<code>`, `<pre><code>` code blocks, semantic HTML tables (`<table>`/`<thead>`/`<tbody>`/`<tr>`/`<th>`/`<td>`), inline `cid:` images (PNG, JPEG, GIF, WebP with 10 MiB per-image / 25 MiB aggregate caps), signatures, and multipart attachments.
  - **Clean rich-HTML paste (`ComposeHTMLPasteSanitizer`):** Pasting HTML into rich compose runs a linear balanced-tag sanitizer before converting directly to attributed editor text (never invoking WebKit on untrusted clipboard HTML). Preserves semantic formatting while stripping `<script>`, `<style>`, `<iframe>`, `<object>`, `<embed>`, `<form>`, `<meta>`, `on*` event handlers, remote tracking pixels / external `<img src="http(s)://...">`, unsafe link schemes (`javascript:`, `vbscript:`, `data:`, `file:`), and inline color/background CSS overrides so pasted markup adapts cleanly to Brev light and dark themes.
  - **Inline images & MIME generation:** Inline images receive stable `cid:` content-IDs, render inline in both the native editor and HTML preview (via local in-memory `cid:` → `data:` rewriting with zero external network fetches), round-trip cleanly across draft Save, autosave, and draft reopen (`ComposeDraftRestoration` / `ComposeDraftBodyRestoration`), and emit RFC 2387 `multipart/related` alongside `text/plain` (`multipart/alternative`) and regular attachments (`multipart/mixed`, omitted when only inline images are present).
  - File rows open Quick Look using the pending attachment bytes. Preview staging reuses the share filename sanitizer and a separate temporary directory per request. Dismissal, cancellation and composer close release the copy. A later preview or share prunes stale directories. Previewing has no effect on the draft or upload state.
  - The macOS file picker and iOS Photos and Files pickers prepare a bounded preview away from the main actor. The attachment keeps its original eligible bytes. Photos can convert unsupported or oversized images to JPEG. An import belongs to the current editor, draft and selection. Explicit Save and Send wait for it to finish. Native edits retain their formatting through selection updates, and macOS reconciles Undo and Redo before pending layout updates.
  - **Shared zero-WebKit rich HTML ↔ attributed text pipeline (`ComposeRichHTMLAttributedBuilder` / `ComposeRichTextHTMLSerializer`):** Uses explicit custom semantic attributes (`brevInlineCode`, `brevCodeBlockID`, `brevHeadingLevel`, `brevTableCell` paired with native AppKit `NSTextTable` on macOS) so tables, code blocks, headings, inline code, and `cid:` images edit, serialize, preview, and reopen losslessly across macOS and iOS without network fetches.
- **Recipient autocomplete** starts at two characters in To, Cc or Bcc. The active field, query and sending source own the lookup. Exact matches, saved contacts and previous recipients rank ahead of incidental header matches. Deduplication excludes addresses already selected in any field before limiting the list to eight rows. The address book uses synced Google and CardDAV contacts, optional Apple Contacts and the existing configured CardDAV lookup. The demo uses fixture contacts.
- **Recent correspondents** come from the sending account. Compose also reads at most 250 cached Inbox and 250 cached Sent headers from the selected mailbox, including in detached windows. Header observations never establish that the user sent a message. Removing a suggestion or clearing history suppresses older cached matches.
- **Other compose controls** include per-account signature selection (including explicit "No signature"), single-flight Save/Send guards, and optional Send Later, Undo Send and no-reply follow-up reminders.

## Draft Reopening & Quote Preservation (Relaxed from Former ADRs `0038`/`0093`)

- **Core safety rule:** Brev must never silently destroy existing rich formatting, quoted thread history, or attachments when reopening a draft saved by Brev or by another client (webmail, iOS Mail, Gmail).
- **Current implementation:** Restores canonical local drafts, Brev-generated lists, flat `<blockquote>` quotes, and server-sourced replies/forwards with locked quote boundaries and preserved attachments. When a draft contains nested or styled `<blockquote>` elements, Apple Mail `<blockquote type="cite">`, Gmail `.gmail_quote`, Outlook `#divRplyFwdMsg`, or complex webmail HTML inside the quoted thread section, `ComposeDraftQuoteSplitter` uses a linear balanced-tag HTML scanner to split the body into an editable top reply prefix and a byte-for-byte `preservedQuotedHTML` tail:
  - No-edit Save and autosave keep `originalHTML` intact byte-for-byte.
  - Editing the top reply area reassembles the serialized rich top HTML with the untouched `preservedQuotedHTML` tail on Save and Send (and combines edited top plain text with extracted quoted plain text for plain-text consumers).
  - `ComposeView` displays a collapsible, non-editable **"Quoted message preserved"** section below the editor (and includes a script-sanitized preview copy in HTML Preview with remote content disabled).
  - Plain-text mode, malformed/unbalanced quotes, and unsupported markup in the editable top prefix still fail closed.
- **Editable subset and its limits:** The strict importer (`ComposeRichHTMLAttributedBuilder`, `strict: true`) accepts only lowercase semantic elements (those the serializer writes, plus the `b`, `i`, `del` and `strike` aliases and `<p>`) with no attributes except a safe `href`, `dir` on `<p>`/`<div>`, and `src`/`alt` on locally backed `cid:` images. A `<blockquote>` holds only text and line breaks. Nested lists, list items holding blocks or loose text, `<div>` inside `<div>`, blocks inside `<p>`, styled tables or cells, remote or unbacked images, bodies over 1 MiB, and rich content in the plain-text editor stay refused; outside a split quote tail they fail closed instead of being flattened. Before editing, the imported body is serialized and imported again, and the draft opens only if both imports have the same text and semantics.
- **Serializer round trip:** What the editor writes reopens with the same text, emphasis, links and list structure, and serializing the reopened body reproduces the saved bytes, so repeated Save and autosave cannot drift (`ComposeRichDraftRoundTripTests`). A formatted line starting with `>` keeps the `>` as text (`&gt;`); only an unformatted `>` line becomes a `<blockquote>`. A blank line after a list, heading, code block or table is written as `<div><br></div>`. Trailing blank lines and trailing spaces are trimmed when a draft is first saved.
- **Refused recovery:** A refused crash recovery opens a blank new message with a note and forgets only its recovery pointer. The saved Draft is never changed.
- **Fail-closed only on true data-loss risk:** Pending, failed, or cancelled draft loads still block Save/Send/autosave so partial state can never overwrite a remote draft.

## Crash Recovery

- Crash recovery snapshots exist strictly for **unsaved new messages** after an unexpected crash or force-quit (replies/forwards rely on normal Drafts autosave).
- Normal Send, Discard or Close clears only matching recovery state in the selected mailbox. Stale async callbacks cannot overwrite newer drafts.
- Discard cancels pending autosave and awaits any active write. An untouched provider needs no deletion. A staged draft uses its local ID with the last confirmed remote ID, while an unsaved edit of a server-only draft uses the provider identity. Failure keeps the editor open for retry. A draft stays with its mailbox once staging starts.
- Recovery requires matching owned local draft/attachment bytes and never triggers silent network reconstruction.

## iOS Share Extension Attachment Handoff

- `BrevShareExtension` writes shared files, images, PDFs, and mixed payloads into a scoped App Group handoff directory with a manifest token and launches the main app via a short `brev://compose?handoff=<id>` URL, avoiding URL-length limits and surviving cold launches cleanly. The main app imports the bytes into the draft and deletes the temporary handoff directory.
