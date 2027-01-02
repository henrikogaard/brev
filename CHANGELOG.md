# Changelog

All notable changes to Brev are documented here.

## [Unreleased]

### Before you update

- You can't go back to 0.3.0 with the same data. Brev upgrades its local databases on first launch, and 0.3.0 can't open them afterwards.
- Messages you scheduled with Send Later on an IMAP account in 0.3.0 will not be sent. Brev can't check that they are unchanged after the update. A notice tells you how many there are and opens Outbox, where you can cancel each one and send it again from Drafts.
- Undo Send waits 5 seconds on new installs. If you already use Brev, your setting stays as it was, including Off.
- The optional closed-app push relay is gone, together with JMAP push and Gmail push watches. Brev now talks only to your own mail server to check for new mail, and it deletes any relay settings and keys saved on the device. If you ran your own relay, delete its registration on your server.
- The app icon picker is gone. Brev has one new icon, a paper plane with a light and a dark version.
- The new Microsoft 365 connection and the JMAP connection have not been tested against live servers yet. Please report problems.

### Highlights

- **Keep your place in long inboxes.** Brev keeps a smaller set of rows on screen as older mail loads and restores the visible message when new mail arrives. Cleanup of older offline mail includes accounts that finish loading later or need a retry. Deleting a message or collapsing a date far down the list no longer sends you back to the newest mail. The unified inbox reuses the same sorted list for reading and navigation.
- **Dark mode starts in gray.** Brev uses Ash, a neutral gray, in dark mode instead of Graphite with its blue buttons. Light mode is still Paper. If you have saved a choice in Appearance, it stays. In Ash, the selected message is also easier to see when focus moves to another pane.
- **Paper and Graphite** now pair a blue action color with distinct navigation and reading surfaces. Selected rows keep a visible highlight when focus moves, and compact lists have larger text. On iPad, the mailbox heading uses the same contrast as on iPhone and adapts to the column width at larger text sizes.

- **Calendar, Contacts and Tasks live in the main window.** Switch between them and Mail with four buttons. Edit one date of a repeating event or the whole series, work offline, and choose read-only or editing for each service.
- **More of your mail is encrypted on this device.** Brev encrypts messages, drafts and attachments in its mail databases with a key in your Keychain. Downloaded message text and drafts for IMAP accounts are still plain files that rely on FileVault or iPhone data protection. See [PRIVACY.md](PRIVACY.md).
- **Gmail works like Gmail.** Create, rename and nest labels, edit filters and auto-replies, block senders, empty Trash and Spam, send with S/MIME, and get new mail within seconds.
- **Microsoft 365 and Exchange Online** accounts can sign in directly, with search, categories and shared mailboxes.
- **A redesigned Mac, iPhone and iPad app** with 45 themes, colored accounts and mailboxes, folder icons you can choose, and layouts for unfolded iPhone Duo. Every window, sheet, dialog and list has been gone through, so the same thing looks and works the same everywhere.
- **A more capable assistant.** Ask about a mailbox, prepare for a meeting or clean up after a sender. It asks before it changes anything. You choose the AI provider, and AI features stay off until you turn them on.
- **Use the AI apps you already have on your Mac.** Brev finds opencode, Claude Code, Codex, Mistral Vibe and others. Choose one, and Brev uses the sign-in it already has.
- **Simpler Settings, inside the mail window.** Ten pages in everyday language, with what most people change first.

### Mail shortcuts

- Quick Reply shows the sending address and its account color. Choose the address to review or change it in the composer.
- Choose **Copy Message Link** to put a link to one email in your notes or task manager. Open it on a device with that mailbox in Brev.
- On Mac, check unread counts and upcoming appointments, open an inbox or start a message from a specific account in the menu bar. Home and the Mac menu offer **Join** from five minutes before a supported meeting until it ends.
- Move a message to a folder and choose whether to move future mail from the same sender. Stop these moves under **Move by sender** in Settings → Rules → Mail rules.
- Move To shows the folders you used last, and Return moves the message to the marked one.
- The Keyboard Shortcuts window also lists the shortcuts with a single key.
- **Translate Message** shows a translated subject and message on your device. Choose **Show Original** to switch back. Requires macOS 15 or iOS 18 or later and a supported language pair.
- In Snooze, Send Later or a new event, type a time such as “Friday 3pm” or “i morgen kl 10”. Check the preview and choose **Use Time** before confirming.

### Drafts and sending

- Closing a compose or message window, closing the main window or quitting now saves unsaved changes as a draft, including replies written under a message. On Mac, a compose window stays open if the draft can't be saved, so you can try again.
- Forwarding a message includes its attachments and pictures. The files load while you write, and you can remove any of them. Brev waits to send until they are ready and tells you if a file could not be loaded.
- On iPhone and iPad, Brev saves what you are writing when you leave the app. Leaving during the Undo Send countdown stops the send and keeps the message as a draft.
- IMAP, Gmail and Microsoft 365 drafts are stored on this device before they are uploaded. If the upload fails, the draft stays in Drafts, also after a restart, and you can close the compose window. On JMAP accounts it stays only until you quit Brev. These drafts stay visible when the server can't list Drafts.
- A draft can be open in only one window at a time. If you open it again, Brev says so and, on Mac, brings that window forward.
- Deleting a draft that exists only on this device asks first, because it can't go to Trash. On Mac, **Delete Draft** in a compose window asks too. You can't move, archive or report such a draft until it has been saved to the server, and rules and the assistant leave it alone.
- A quick reply that Brev saved to Drafts stays there until the full composer has saved, sent or deleted its own copy. The quick reply bar doesn't touch that draft while it is in Outbox, scheduled or open in another window.
- If you change a Gmail, JMAP or Microsoft 365 draft in another app, Brev opens the newest version. If you have also changed it in Brev, your text becomes a separate draft and nothing is overwritten.
- If Brev can't show everything in a Gmail draft from another app, it says so and leaves the draft unchanged. Drafts with large files no longer stop you from attaching files to a new message.
- Microsoft 365 drafts written in Outlook open with their text, links, basic formatting, simple tables and inline images. If you edit one in Brev, that simpler version replaces the original. If you send it unchanged, the original goes out.
- If a Gmail, JMAP or Microsoft 365 draft is sent or deleted in another app while you edit it, Brev keeps your text in a new draft. Before it sends, it asks you to check Sent, because the message may already have gone out.
- A JMAP or Microsoft 365 message is never saved or sent without an image or attachment that Brev can no longer read. Brev stops and tells you which file is missing.
- If you sign in to a JMAP account again while a message is open, its text, attachments and inline images are kept.
- Signing out of or removing a Gmail or JMAP account warns you about draft text that exists only on this device.
- When Brev can't discard a draft or send a quick reply, it says why.
- IMAP drafts keep their newest text and attachments after a full disk or an interrupted save.
- Undo after deleting drafts can be tried again if the server refuses, and it brings back every draft you deleted while offline. A Gmail draft that you save again after deleting it offline is kept. A failed message can be sent again even if its draft is gone from the server.
- After a crash, Brev reopens the latest version of a formatted draft with its text, formatting, inline images and attachments in place.
- If the connection drops before a send is confirmed, Brev keeps the draft and asks you to check Sent before you try again. On Gmail accounts it also asks if Brev quit in the middle of sending. If the connection drops right after the server accepted the message, Brev counts it as sent and doesn't send it twice.
- Closing a draft that you only opened leaves it as it is. When an IMAP server renumbers the Drafts folder, Brev no longer mixes up drafts.
- Text typed right after a picture, or a signature added there, is no longer lost when the message is saved or sent.
- A recipient name with a comma or other special characters, such as "Doe, John", is sent as one recipient.
- An edit to an IMAP draft that couldn't be uploaded stays in Drafts, even if another device sent or deleted the server's copy.
- Outbox shows who a scheduled message goes to and names the folder that a message moves to. **Move to Drafts** takes a scheduled message back, and Brev asks once before it sends a message again that may already have gone out. On iPhone, it also asks before it discards all waiting changes.
- Send Later holds a message for review if its draft changed or can't be verified. Canceling a schedule keeps newer edits, and the message is always back in Drafts. A Gmail message that is due while you are offline is tried again later. On IMAP accounts, Brev tells you at once if an attachment is missing.
- Opening Brev without a network no longer leaves a Gmail account half working until the next start. Outbox lists your scheduled messages, they go out when the network is back, and your other sender addresses and signatures appear after the next sync.
- The attachment reminder, the external recipient warning and S/MIME errors appear when you press Send, before the Undo Send countdown. The reminder also works in Norwegian. The external recipient warning is now off until you turn it on under Settings → Writing.
- Preview attachments before sending, insert images into the text, and pick recipients from contacts and recent mail. The menus for attaching and formatting are shorter, attached pictures show a thumbnail, and one choice moves them into the text.
- On iPhone and iPad, attach files from Google Drive while you write. Brev waits to send until the file has arrived. Before, a message could go out without it.
- A template you save from a message leaves out your signature and the quoted message.
- The reply field under a message has no white glow in dark themes.
- Bulleted and numbered lists show their markers, and Return on an empty item ends the list.
- On Mac, Escape dismisses an error in the compose window. Quotes, code blocks and tables have room around them, and replies have a labeled Send button.
- Opening a new message or reply on iPhone and iPad waits for the compose sheet to finish appearing before showing the keyboard, preventing a rare freeze on iOS 27.
- Print opens the macOS print dialog, without an extra blank page for short messages. Printed messages and PDFs keep their paragraphs, have white pages also in dark mode, use A4 where that is the usual paper, and have a line between the messages of a conversation.
- Writing stays smooth in long, formatted drafts. Send and Save always use the last thing you wrote.

### Mail

- Gmail accounts with much new mail get up to date again. Brev used to read all changes at once, run into Gmail's limit, throw everything away and start over, which also kept you from opening mail. It now stays below the limit, shows the newest mail first and goes on where it stopped.
- Gmail messages in Trash or Spam no longer show under their labels or in the labels' counts. Before, a message you deleted from a label came back to that label's list.
- When you move Gmail messages with Move To, they leave the list and the unread counts change at once. Before, they stayed until you opened the folder again.
- When an account can't get mail, Brev says why and when it tries again: in the sidebar, in the message you are opening and on the account's page in Settings. A message that had to wait opens by itself.
- Mail made for a wide window is made smaller to fit, instead of being cut off or getting scroll bars of its own. In dark themes, a sender's own black or white background no longer draws a box, table lines are no longer glaring white, and text stays readable.
- The **All folders** badge leaves out Spam and Trash and counts each Gmail message once. Before, a message with three labels counted three times.
- On Gmail, you can archive, move, mark and delete messages that only a search in Gmail found. A search for a date includes the whole last day, and a message you archive or move leaves every open list it was in.
- On Microsoft 365, **Empty Trash** and **Empty Spam** empty the whole folder, search goes past the first page of results, and a message no longer opens without its attachments when the list of them failed to load.
- When an IMAP server renumbers one folder, the other folders stay on your device, and Brev no longer mixes old and new messages in the list.
- On JMAP accounts, a search finds older matches, and a list continues online where the saved mail ends.
- When only some of the messages you chose could be moved or deleted, Brev counts the ones that were, in Subscriptions, Quick Sweep, the message list and the assistant. Marking a folder as read puts the unread marks back if it fails.
- In a conversation, **Show unread only** is off again when you open the next one, and a reply that has loaded keeps its text and height. If printing or saving a PDF fails, Brev says so.
- Reply history that you unfold in a dark theme has the same colors as the rest of the message, and a message no longer jumps in height while it opens.
- Previews of Gmail messages show quotation marks and other signs instead of codes such as `&quot;`.
- Large folders do less work when you use the arrow keys, mark messages as read or load older mail. Brev keeps your place as the list grows, including when a date group is collapsed.
- Search results stay visible while you type. On iPhone, use the filters above the list to narrow a search.
- What Brev has to say about a message has one place and one look: blocked images, read receipts, mailing lists, signatures and warnings. On iPhone and iPad, a lost connection or a stopped sync looks the same above the message list.
- An invitation shows the date, place and organizer, takes your answer and opens in Calendar, also in a conversation. If your answer couldn't be sent, you can try again from there.
- A note that you add to a message shows above it. Before, you had to open the note to see it.
- When something fails, Brev says what didn't happen and why, in plain words. This also goes for AI and for calendars, contacts and tasks that didn't sync.
- **Follow Up** offers the same times as Snooze and shows when a reminder is set. In the message list, a reminder is now a bell, so you can't mistake it for a flag. If Brev has never asked to send notifications, it asks when you set your first reminder. Before, the reminder could pass without a word.
- The times in Snooze, Follow Up and Schedule Send stand in the order they come. “Later today” is only offered before “This evening”, and never when it would be after midnight.
- The menu of a mailbox shows only what you can do with it. On Gmail, it says label everywhere. Before you delete a folder, Brev says what happens to the mail in it.
- Brev asks the same question wherever you delete a message, block a sender or unsubscribe, and says when mail is deleted for good.
- In a conversation, you can choose to always load images from a sender. Before, only single messages offered it.
- Copy the source of a message from **View Source**. On iPhone and iPad, you can share it too.
- The Filters menu shows the search words that Gmail and Microsoft 365 understand. The inbox tabs are larger, and on iPhone the marks for priority follow the text size.
- Choose one font for the mailboxes, the message list and the messages.
- On IMAP accounts, a search for a phrase in quotation marks finds messages with exactly those words together. Before, it found almost nothing.
- On Mac, lines in plain-text mail and conversations are as wide as in other messages, and all category tabs stay visible in a narrow list. All Attachments groups files by month and shows the type, size, date and folder.
- On Mac, Brev no longer stops responding when you return to Mail after resizing the window in Calendar, Contacts or Tasks, or open Subscriptions in a narrow window with the AI Sidebar open. In a narrow window, the sender's name is shown before the address.
- One click or tap confirms when the assistant archives messages, and Undo brings them back. For other bulk changes you still type a phrase.
- On Mac, point at a message to archive, delete, flag or mark it. Arrow keys open and close conversations and step through replies.
- When you archive, move or delete a message, the next one down the list opens. Before, Brev could jump up to an older message of a conversation above it. A search opens its first result.
- On Mac, Undo appears at the bottom of the open message, above the reply field. New Message, Create Task and other small windows open at their full size, with a title bar in the color of your theme.
- On Mac, the buttons in the system's own questions follow the accent color you chose in System Settings. Before, they were always teal.
- Large folders open, scroll and refresh faster. On Mac, your mail is on screen up to a second sooner at launch.
- On Mac, opening an unread message takes about half the work it did, and no longer gets slower the more messages you open. The mail list scrolls more evenly, and older mail is added when you pause instead of in the middle of a scroll.
- On Mac, the buttons above an open message stand at its right edge instead of in the middle of the window. A long sender name is shortened, so every row in the mail list has the same height, and thin lines no longer go missing on displays that aren't Retina.
- Mail that is already on your device shows at launch before Brev has signed in or reached the network. A slow Keychain or mail server no longer holds the window back. If a sign-in is missing, your mail is still there, and Brev asks you to sign in again.
- Newsletters with many pictures, long lists and Settings take less work to show. Preparing cached mail for Spotlight waits until Brev has started.
- Brev asks Gmail about new mail with about half as many requests. A label that you rename or delete in another app can take up to five minutes to change in Brev.
- Changing a setting, or Brev saving something in the background, no longer makes every part of the window do its work again.
- Marking or flagging mail in a large folder or in All Inboxes takes less work, also when you have snoozed conversations.
- With several accounts, one slow mail server no longer holds up the others when Brev starts.
- Marking, flagging, moving and deleting many messages at once takes far fewer requests on Gmail and Microsoft 365.
- When a mail server accepts only part of a change to many messages, Brev keeps that part and retries or reports only the rest. Before, messages that had changed could look as if they hadn't.
- Older mail in large IMAP folders loads with far less data, and opening a message takes fewer trips to the server.
- Searching saved Microsoft 365 mail is much faster, and opening saved mail no longer waits for sync. Opening Gmail messages no longer makes Brev count every label again.
- On JMAP accounts, large syncs, searching saved mail and scrolling far back in it are much faster, and messages open while a sync runs. Changes are no longer missed when Brev can't save them on the first try.
- With **Make recent mail searchable** on, the next message in the list is downloaded while you read, so it opens at once. It follows the choices you made there, such as how far back and **Save data and power**.
- On Mac, the lines between rows, the cards and the color swatches show again in windows with transparency.
- On iPhone, an open message has one bar with Archive, Delete, Move and Reply, and the text gets the rest of the screen. Tap Reply to write under the message, or hold it for Reply All and Forward. The field folds away when it is empty and stays when you have written something.
- On iPhone and iPad, the button for a new message has a fixed place beside Mail, Calendar, Contacts and Tasks. It is there in every mailbox, in Mailboxes and on Home.
- On iPhone and iPad, choose **Select Messages** in the sort and filter menu to select several messages. Mark, Move, Archive and Delete have names and sit at the bottom, within reach of your thumb. The time stays on the sender's line, however long the name is.
- On iPhone, you can select messages in search results and then choose Select All or Cancel. Before, both were hidden during a search.
- On iPhone and iPad, **More** in a message's swipe actions opens at that message.
- On iPhone and iPad, a search says how many results it found above the first one. On iPhone, the choice between one mailbox and all mailboxes sits right above the search field.
- On iPhone and iPad, the hint in an empty search field is easier to read. It now has the theme's own text color instead of a pale gray.
- On iPhone and iPad, the accent marks the main button of a page, such as New Message, Save, Done or a filter that is on. The other buttons at the top and bottom have the color of the text. Today, Flagged and VIP no longer make the filter button look switched on.
- An empty folder says what belongs in it.
- On iPad, the buttons for Mail, Calendar, Contacts and Tasks stay behind the keyboard while you write. With the iPad on its side, they stand under the left column. A message in a window of its own has one toolbar and one title. The sidebar closes when you choose a mailbox with the iPad upright. Undo appears in the message column instead of over the list, and the menu of an open message is as short as on iPhone.
- On iPhone and iPad, an empty message shows where to write, and the buttons at the top of the compose window are larger and clearer.
- On iPhone, the menu at the top of an open message is shorter. It leaves out what the bar already shows and keeps rarely used actions under **More**.
- On iPhone and iPad, a single message starts with its subject, as a conversation does. Both stand in the same place, so the text no longer moves when you step from one to the other.
- On iPhone and iPad, the gray lines in a message that is opening stay until the text is there, instead of leaving an empty space first.
- Opening a conversation on iPhone no longer freezes Brev when the phone is very busy.
- Opening another message or conversation after going back on iPhone always loads its text, and expanding an earlier reply in a conversation keeps the newer replies visible below it.
- Formatted messages open faster on iPhone and iPad by reusing warm WebKit views across back-navigation transitions, and if WebKit takes too long to display a message, Brev shows the plain text with a Try Again button instead of leaving placeholder lines on screen.
- Faster responsiveness across Mac, iPhone and iPad: stepping between single messages and conversations reuses warm WebKit readers instead of rebuilding them, 50+ message conversations fold intermediate runs and bound concurrent WebKit cards while preserving measured heights, link-safety scanning runs off the main thread, typing and moving the cursor in Compose skip unnecessary draft/Handoff rescans, opening sparse Gmail labels, searching 100k+ cached Gmail and IMAP headers and bodies via in-memory trigram and concurrent WAL SQLite FTS5, and reading cached mail or conversations during background sync no longer stall behind full-account scans, actor queues or single-lane IMAP queues, unchanged IMAP page refreshes skip redundant re-encryption and WAL writes, scrolling through large folders appends pages incrementally, and Calendar, Contacts and Tasks cache filtered projections across selections.
- New-mail notifications are on by default after you add an account. Choose all Inbox mail, people and VIPs, or VIPs only. They appear only for unread Inbox mail and can play one of three new tones.
- Home on iPhone and iPad and Today on Mac gather replies, events and tasks. Before, Today left out events after the fourth one. Cleaning up shows who the mail is from first, and Triage on iPhone has four large buttons. The weekday and the date at the top are in the same typeface.
- The Inbox widget uses your theme and account colors, shows clock times and opens the message you tap. It also comes in Lock Screen sizes. With previews off, it says how many messages are unread. Before, it said that you were all caught up.
- On iPhone and iPad, a slow account no longer holds back new-mail alerts from your other accounts. If iOS stops Brev while it checks for mail, you get the alert the next time Brev checks. Before, that mail was never announced.
- New mail from a VIP gives an alert also when much other mail arrives at the same time. Before, Brev looked only at a few of the messages and could miss it.
- Swiping away a new-mail alert no longer opens the message. Tapping an alert while Brev is closed opens the message it is about.
- On iPhone and iPad, Settings → Notifications says when Background App Refresh or Low Power Mode keeps Brev from alerting you while it is closed. Sign-in code alerts can show during a Focus that allows time-sensitive notifications.
- The notification settings link that the system shows for Brev opens Settings → Notifications in Brev.
- An expanded notification shows which account the message came to, and the share sheet shows thumbnails and sizes.
- If Brev closes while it checks the servers of a new IMAP account, the account isn't added until you sign in again. Signing in again to an account keeps the password that works until the new one is accepted. Before, an unchecked account or password was saved, and Brev could wait a long time for it at the next start.
- All Attachments, Subscriptions, Smart Views and saved searches show cached results at once and say when a list is incomplete.
- On iPhone and iPad, **Sign In** for an account restored from a backup opens the sign-in for that account, and **Manage Smart Views** opens Smart Views. Before, the first did nothing and the second opened the front page of Settings.
- On iPad, a message or draft in its own window can use Google Drive.
- A Gmail account no longer gets stuck when very many changes are waiting, for example after a big cleanup in another app. Before, it stopped with "Gmail history exceeded the page limit (100)" and got no new mail. Now Brev starts over from the newest messages. Older mail that you archived, read, starred or deleted in another app meanwhile is corrected too.
- Gmail sync, folder scrolling, and search pace batched requests below Gmail's per-second quota ceiling, retry brief rate limits cleanly instead of immediately locking out the account for 30 seconds, and pause background live-sync loops on iOS to prevent resume bursts.
- Subscriptions, saved searches and the assistant stay open when Brev reloads your mailboxes. Before, Brev could jump back to Inbox.
- In Subscriptions, a sender leaves the list when all their mail is archived and is back at once if you choose Undo. **Archive All** leaves mail alone that you have already filed under Archive, and keeps Gmail stars and labels.
- Changing an IMAP password or signing in again keeps cached mail, drafts and queued changes. The offer to update a password goes away when you remove that account or sign in again.
- If the connection drops while IMAP messages are being copied, Brev asks you to check the destination folder instead of copying them again.
- Brev recognizes Norwegian, Swedish, Danish and German names for Trash and Spam when the mail server doesn't identify those folders. It uses one folder for each, and a folder that the server identifies always wins.
- On JMAP accounts, Brev checks where a message is before it deletes it for good. It keeps a message that is also in another mailbox, that another device moved out of Trash, or that you already sent from another app. Emptying Trash or Spam removes everything that was there when you confirmed and keeps mail that arrives meanwhile.
- When a server renumbers a folder, Brev loads it again and shows queued changes as conflicts, so an action can't reach the wrong message.
- Report Spam, Block Sender, Archive and label menus work on Gmail. Blocking the same sender again no longer adds a second filter. Gmail attachments open again, and a message with another message attached shows its own text.
- Gmail accounts connected over IMAP and SMTP no longer get two copies of each sent message in Sent.
- Deleting messages for good, emptying folders and saving a draft again work on IMAP servers that say only after sign-in that they support it, such as Gmail. Before, Brev refused to delete there, and old copies of a draft stayed in Drafts.
- The warning about an unverified sender always shows its full advice.
- Emails with inline images, wide receipts and dark backgrounds are easier to read. Remote images stay blocked until you allow them, also when a message hides them in unusual HTML.
- On iPhone and iPad, Save on an attachment asks where to put the file. Before, Brev said the file was saved, but it wasn't.
- If you move on to another message before an attachment is ready, Brev drops the Open, Save or Share. Before, Share on iPhone and iPad could bring up the previous message's file later.
- If an address you chose under From has been removed from a Gmail or JMAP account, Brev says so and doesn't send. Before, the message went out from your main address. A Gmail draft written from another of your addresses in another app keeps that address.
- If a JMAP account can't send from its own address, From shows the address that Brev sends from instead. Before, From showed your own address, but the message went out from another one.
- Brev tells you when an attachment can't be saved to the place you chose.
- Turn on **Show mail in Spotlight** to find your mail from the system's own search. Continue reading or writing on another device with Handoff. Share attachments from iPhone.

### Calendar, Contacts and Tasks

- On Mac, an open event, contact or task has a **Back** button. It returns to what you had before, such as the week in Agenda. Escape does the same.
- On iPhone, event dots in Month view stay visible when you select a day, even if the calendar color is close to the highlight.
- Changes made offline wait in a queue and show **Pending sync**. If the item changed on the server, Brev asks what to keep. Changes to the same event are sent in the order you made them, and later ones wait while you decide about an earlier one. You can still delete the event meanwhile.
- Moving or editing an event, contact or task removes the original only after the server confirms the new copy.
- Editing all dates of a repeating event keeps dates you changed or removed earlier, alarms, time zones and details that Brev doesn't show. The exception is a new time in Google Calendar, which resets those dates. **This and Future Events** keeps the total number of repeats, but later changes to single dates can be lost, and details that Brev doesn't show stay with the earlier dates. Brev asks first when a save can undo earlier changes to single dates.
- Checking off or editing a CalDAV task keeps its repeat rule, alarms and other fields. Editing, moving or deleting one date of a repeating task changes only that date, and the delete dialog says what will be deleted.
- A new task is due on a day, and you add a time only when you need one. Google Tasks keeps only the day, so Brev no longer offers a time there. Before, it dropped the time you had chosen.
- Moving a repeating event to another calendar keeps its changed dates, deleted dates and other details. If it can't be moved to another account without losing something, Brev leaves it where it is and says why.
- You can change or delete single dates of a repeating event offline, also before the event itself has been sent. Changing one date and then the whole series no longer gives duplicate, missing or leftover dates.
- Tasks without a time zone keep their time of day when you travel. An invitation to only some dates of an event keeps the other dates, and in Google Calendar you can edit or delete the date you were invited to.
- If a server may already have saved a new item, Brev checks for it or asks you, so you don't get two copies.
- When a calendar, contact or task server is busy or down for a while, your changes wait and are sent later. A read-only calendar no longer asks you to sign in again.
- Discarding a change that the server rejected brings back the server's version. Discarding a new item also removes its changed dates and any copy you moved to another list.
- If the photo of a Google contact can't be uploaded or removed, Brev tries again with only the photo, so your later edits are kept. When you change a photo several times, the one you chose last is used, and a photo that is still being sent doesn't hold back your other contacts. Brev asks before a delayed photo replaces one from another device.
- Removing the place, notes, last guest, last reminder or last attachment of a Google event now reaches Google. An edit sends only what you changed, so it keeps the calendar's default reminder and changes from other devices.
- A Google event can change between timed and all-day. A repeating Google event shows all its dates after you give the whole series a new time.
- Deleting a Google event that is already deleted on another device no longer shows an error.
- Editing a Google contact keeps its groups and no longer translates its labels.
- Attach from Google Drive only offers choices that work for the file you picked.
- All-day events stay on the same dates across time zones.
- Find a time zone by its city and choose it with Return. Phone numbers, addresses and places open in the system's own apps.
- Pick a 12-hour or 24-hour clock for every time in Brev, from the message list to the calendar. Week, Month and Agenda have new layouts on every device.
- The agenda lists an event that is still going on under the day you chose, and the lines for the hours no longer run through events.
- On Mac, the agenda shows the whole week beside it, with hour lines, taller hours and events in the color of their calendar. In Contacts, the menu for jumping to a letter is in the list's heading.
- On Mac, a sidebar lists your calendars, contact groups and task lists. Tick the calendars you want to see. The chosen day, open tasks and upcoming birthdays show until you select something.
- Contact edits stay in the original account and address book and keep custom fields.
- Repeating CalDAV events with moved dates sync without a crash. An incomplete server answer no longer hides events you already have.
- Sync All handles several accounts at once and skips reloading when nothing changed. Searching a large address book is faster.
- An event, contact or task that you edit while it syncs no longer goes back to the older copy. Removing a source while it syncs removes all of it.
- If a change you make offline can't be put in the queue, Brev says so and shows the item as it was. Before, it looked saved but was never sent.
- Moving the start of an event keeps its length. A weekly event moves its weekday along, and an end date for the repeat includes that day.
- An event that lasts longer than the time between its repeats shows on all its days.
- If a calendar server sends Brev to another address while it saves, Brev reports an error. Before, the change could look saved when it wasn't.

### Ask Brev and AI Writer

- If you ask questions in two windows, both answers appear in the conversation. A reply from the other window keeps your place while you read. **Try Again** leaves your draft and its attachment permission for your next message. Brev saves chat history alongside your mail when you quit or leave the app.
- On Mac, cancelling setup stops the assistant being tested. If an assistant asks you to sign in on your first question, trying again starts a fresh connection.
- Keep separate conversations in **Inbox**, **This thread** and **This sender**. Opening other mail leaves your Inbox conversation in place. Brev saves completed questions and answers encrypted on this device. Use **Start Over** to clear one conversation or **Chat History** to turn off saving and remove all saved chats.
- Ask Brev updates long answers in batches and leaves the sender history alone while you chat. Mail tools check the selected mailbox and conversation before returning results.
- Switching between linked IMAP replies keeps the answer in progress. When you return to an earlier reply, your assistant remembers what you asked in between. Refreshing a provider keeps your choice of Inbox, This thread or This sender.
- In Inbox and sender chats, a question about the selected message still refers to the message you had open when you pressed Send. Tapping Send twice while the question is queued sends it once.
- On Mac, Brev checks the connector, sign-in, session and mail bridge before changing your assistant. If setup stops, Settings explains how to sign in and try again.
- Brev recognizes sign-in requests from assistants that quit during setup. Mistral Vibe has more time to load its Python packages. Gemini CLI starts in a single process, and Brev explains how to turn off usage statistics if Gemini tries to launch a blocked process.

- The assistant is called **Ask Brev** on every device. It starts with examples, shows the messages behind an answer, and has **Try Again** and **Start Over**.
- AI Writer keeps your signature and the message you reply to. Before, **Replace Draft** removed both, and your own text was improved together with the quoted message.
- A suggestion from AI Writer shows who wrote it and what it replaces. Describe a message in your own words to have it written. Suggested replies are no longer cut off.
- The summary of a conversation lists the next steps.
- When only the connection is gone, Brev no longer says that your ChatGPT sign-in has expired.

### Settings and accounts

- Adding an account is redesigned. Enter your address, and Brev finds the servers and shows only what it needs from you. The last step offers Calendar, Contacts and Tasks for the same account.

- Removing an account or a connected source, or signing out, tells you how many drafts, scheduled messages and unsynced changes will be lost. On Mac, signing out now asks first.
- Removing one account no longer signs you out of another or deletes its drafts. When a sign-in expires, the account stays in Settings, and signing in again keeps its mail and drafts on this device.
- Google calendars, contacts and tasks sync again after you sign in again, with your waiting changes kept. A Gmail account over IMAP says that you need to sign in when Google has revoked its access.
- On Mac, Settings opens inside the mail window, with its pages where your mailboxes usually are. It opens in its own window only when the mail window is busy with a reply or a dialog, or when you have no account yet.
- Settings has ten pages on Mac, iPhone and iPad: Accounts, Appearance, Mailboxes, Writing, Notifications, Rules, AI, Privacy, Storage and General. Each starts with what most people change, and the rest is one click away.
- Everything about one account, such as its signature, auto-reply, folders and calendars, is on that account's page. VIP, trusted and blocked senders are with the rules. Import, export and backup are in Storage.
- Search in Settings finds each setting by its name or by other words for it, such as “do not disturb” for quiet hours, and opens the page at that row.
- The AI page lists the AI apps on your Mac first. Claude Code and Codex also need a connector. Brev shows where it comes from and how big it is, and downloads it only when you say yes. Apple Intelligence, downloaded models, Ollama, LM Studio and services with your own key are under **Add Another…**.
- Each mail account can have its own assistant or none. **Calendar in summaries** controls meeting details in thread summaries. Chat can use cached events and tasks across accounts.
- AI in the compose window works with your own accounts. Before, it only worked in the demo.
- AI apps outside Brev can reach your mail when you turn on **Let other AI apps read mail**. In 0.3.0 the switch had no effect in the downloaded app.
- Downloaded AI models start on Mac when you have llama.cpp. Before, macOS stopped them. Adding your own AI service works too. Before, it could not be saved.
- When you add Anthropic, OpenAI or Google Gemini with your own key, Brev suggests a model that the service still has. If a service has shut down the model you chose, Brev says so and asks you to choose another.
- Google Gemini no longer stops with an error when an answer needs your mail.
- Messages that you chose to keep offline stay on your device when you change how much mail Brev keeps or download all mail.
- Buttons, menus, switches, view selectors and text fields look like the ones in Apple's own apps, in the colors of your theme. Notices and warnings stand on a quiet gray surface, and only the symbol has a color. Before, buttons and fields had heavy outlines, a warning colored its whole box, and a long error above the message list was cut short.
- The selected row has the same soft, rounded fill in Mail, Calendar, Contacts and Tasks, and **Pinned** is a heading like the dates in the message list. On iPhone, the button that sends a quick reply is as tall as the field, the mail behind the field no longer shows through, and a long choice in Settings starts right under its title.
- On Mac, all dialogs share one layout, with Cancel and the main button in the same place. Smart Views and Profiles have their own pages under Settings → Mailboxes on every device.
- Settings shows the same folder names as the sidebar.
- On iPhone and iPad, the form for a Smart View has the same layout as the one for a rule, and the examples in empty fields are easier to read.
- On iPhone and iPad, a button in Settings that you can't use yet is gray, and **Reading pane** shows only where there is room for one.
- **Try Again** for a change that didn't go through, and **Download All Mail Now** under Storage, show only for accounts where they work. On Gmail, the first did nothing and the second was always gray.
- Mail that you import from Settings goes to On My Mac, and **Import** in the File menu offers only accounts that can take it. Local mail from a backup shows at once.
- Settings says when the system has blocked Contacts and takes you to the right place. Before, the switch did nothing.
- To pause a calendar, contacts or task service, turn off **Sync automatically**. You can also remove it and keep a copy on this device. The separate **Disconnect** is gone.
- Norwegian now covers AI and agent settings, the mailbox assistant, automation, import, sign-in, notifications, undo messages and quiet hours. Counts read correctly, and when a mail server refuses an action, Brev explains it in your language first.
- Setup recognizes work addresses hosted by Microsoft 365 and explains why sign-in is unavailable when it is.
- Automatic is the new default mail fetch schedule.
- About shows third-party licenses on Mac and links to a form for reporting a problem.
- VoiceOver, Dynamic Type, keyboard and high-contrast support improved across mail, compose and Settings. The shortcut list on Mac now matches the menus.
- You can add and edit rules on iPhone and iPad, and connect calendar, contact and task services on iPad. Before, Settings closed as soon as the form opened. Your first rule turns rules on, and Gmail rules add and remove labels by name.
- Automatic replies on Gmail no longer have **Reset counter**. Gmail doesn't offer it, so it always failed.
- Rules in Brev and on the server use the same form, with several conditions and actions and a menu with your folders. The list names the folder a rule moves mail to.
- Turning a Gmail auto-reply off, or changing only its dates or subject, keeps the formatting of its text.

### Security and privacy

- The privacy notice now explains which notes sync through iCloud, when backups contain messages and how we handle support and website visits. It links to the policy and terms in English and Norwegian.
- An AI app that Brev starts on your Mac runs with limits that macOS enforces. It can use its own folders and Brev's mail tools, but not the rest of your home folder, other disks or the clipboard. It stops after five minutes without use. The app sends what it is shown to its own provider and keeps its own history. [PRIVACY.md](PRIVACY.md) explains the details.
- The AI app you choose can read the accounts you have left on for AI, one account per conversation. External clients on this Mac share the permissions you give them. You can allow calendar, task or memory access even with no mail accounts selected.
- When you use your own OpenAI key, Brev asks OpenAI not to store the answers.
- Settings now explains that choosing or adding an assistant turns on AI, what it can find in downloaded mail and memory, and how writing examples can include mail to others at the same domain. Ask Brev needs permission for each question that uses indexed attachment text. Other Mac apps with separate mail access can read excerpts without asking each time.
- Sign Out explains which linked copies stay on the device. Account removal flags search text that can remain. The image prompt covers existing exceptions. The privacy notice covers those copies, unencrypted IMAP caches, the Mac agent activity log and automatic sharing of usage and crash data through TestFlight.
- Ogard Labs AS (Norwegian organisation number 938 990 948) provides Brev and is its data controller from 24 December 2026. The privacy policy, the terms and the About page name the company. The privacy contact is still privacy@brevmail.eu. The policy links to the services Brev can connect to and explains that they may process information outside the EEA.
- Brev no longer looks for an address book on your mail domain when you add a Google or Microsoft account over IMAP. That lookup sent the account's sign-in token to the domain's web server, which on a custom domain is not Google's or Microsoft's. Accounts that use the Gmail or Microsoft 365 connection were not affected.
- Signing in to a Microsoft account over IMAP always uses Microsoft's mail servers. If the account's address was at another provider, such as Gmail, Brev sent the sign-in token to that provider's server.
- Removing a native Gmail API or Google XOAUTH2 IMAP account sends a best-effort token revocation request (`https://oauth2.googleapis.com/revoke`) after local data and Keychain credentials are cleared.
- Before you remove or sign out of a Google account, Brev now says that you may need to sign in again on your other devices.
- Photos from Contacts now follow their setting, **Photos from Contacts**. If you never turned it on, Brev could still show them when it had access to Contacts. Turn it on in Settings to keep them.
- Rendered HTML messages use a non-persistent WebKit data store (`no-referrer`, reset across reused readers) and keep unencrypted `http://` subresources blocked even when remote images are allowed (HTTPS-only remote assets).
- Updated `PRIVACY.md`, `docs/design/privacy-and-security.md`, `docs/security-posture.md`, and added `docs/google-oauth-casa-prep.md` with Google API Services User Data Policy (Limited Use) disclosures, exact Google scopes, cryptography inventory, and ADA-CASA AL1 submission readiness documentation.
- Mail works again after you restore a backup to a new device or reset the Keychain. Brev downloads it again and tells you which drafts and scheduled messages could not be restored.
- The mail widget no longer shows senders and subjects from an account you signed out of or removed, and it shows “Sign-in code” instead of a subject with a code in it.
- While images from the internet are blocked, a message can't load them through addresses written to avoid detection, or make your device look up the sender's server.
- An outside AI app can't change messages in Trash or Spam, or messages that Brev can't show you when it asks for your approval. If a mail server accepts only part of a change, the app is told.
- Brev removes your ChatGPT sign-in from error messages that repeat it.
- The assistant says when a delete is permanent before you confirm it.
- Sign-in codes and links expire while a panel, notification or confirmation is open, also after your Mac wakes up. Choose per account what happens to the email after you use one.
- A connection to a server whose certificate Brev doesn't trust fails with a clear error within 30 seconds.
- On macOS 27, connections offer post-quantum key exchange when the server supports it. S/MIME does not.
- Brev detects incoming S/MIME mail but doesn't decrypt it or check signatures yet. It says so in plain words above the message.
- Add a certificate from a file on every device. Brev no longer signs or encrypts with a certificate that has expired.
- Welcome says what Brev is before it asks about your privacy.

## [0.3.0] - 2026-11-26

- iOS 26/27 HIG polish and iPhone Duo (`iPhone19,4`) foldable adaptive support:
  - Added `MailRootSizeClassTransitionPolicy` and live `horizontalSizeClass` handling in `BrevMailRootView` so unfolding from a compact message reader to regular split view clears `compactReaderHeader`, preserves live or fallback selection, restores `.doubleColumn` split visibility when compact navigation had set `.detailOnly`, and renders the active message instead of a blank pane; folding back preserves an actively read message in the compact reader (or keeps `.bottomStack` mounted directly) and returns cleanly to the message list / sidebar when no message is selected.
  - Replaced `.userInterfaceIdiom == .pad` layout gates with size-class-driven policies (`MailPanePlatformPolicy`, `MessageDetailView.readerLayout`, `FolderSidebar.sidebarMetrics`, and `ComposeLayoutPolicy`) so unfolded foldable phones (`horizontalSizeClass == .regular`, `verticalSizeClass == .regular`) receive split-view column bounds (`220/250/360 pt` sidebar, `280/340/460 pt` message list fitting `669 pt` portrait and `951 pt` landscape cleanly), bounded reader margins, and non-clipping regular-width compose sheets while keeping `MailDetachWindowPolicy` gated to iPad multi-window scenes.
  - Added reusable iOS 26+ `.brevIOSSoftScrollEdge(edges:)` (`IOSScrollEdgeEffectPolicy`) with single structural view identity across Reduce Transparency toggles, and applied it to iOS `FolderSidebar`, `UnifiedInboxListView`, `MessageListView`, `MessageDetailView`, and `ThreadConversationView`.
  - Added Apple Mail's native iOS Mailboxes bottom bar (`toolbarSidebar`: quiet centered sync status via `FolderSidebarSyncStatus` + trailing Compose button), kept `Manage Profiles` reachable on single-profile iOS workspaces while falling back to Apple's collapsing `.large` `"Mailboxes"` title when profile management is absent (`MailRootSettingsToolbarPolicy`), and applied themed `.listRowSeparatorTint(theme.separator.color)` on iOS message lists and Mailboxes rows.

- macOS 26/27 sidebar visual hierarchy and indentation polish:
  - Softened macOS sidebar section titles (`Favorites`, `Smart Views`, and account headings) to `.brevFont(.footnote).fontWeight(.medium)` using `FolderSidebarSectionHeaderStyle.titleColor(in:)` (`theme.textTertiary.color.opacity(0.76)`) and hid the resting `Smart Views` disclosure chevron until hover or keyboard focus (`FolderSidebarSectionHeaderActionVisibility.accountDisclosureChevronOpacity`).
  - Separated macOS section headers onto an outer left rail (`FolderSidebarLayoutMetrics.macOSSectionHeaderLeadingInset = 4 pt`, shared with the profile switcher pill and whisper footer) and indented all top-level row icons (`Favorites`, `Smart Views` items, `Assistant`, `Outbox`, `Plugins`, and depth-0 folders) cleanly inward past the leading subfolder disclosure gutter (`macOSRowLeadingInset = 18 pt`, 14 pt inward) so subfolder `>` chevrons tuck neatly beneath section titles.
  - Increased macOS sidebar icon-to-label spacing to `BrevSpacing.sm` (`8 pt`), softened monochrome row icon tones (`theme.textTertiary.color.opacity(0.82)` at rest, `theme.textSecondary.color` when selected), elevated selected row labels to `.semibold`, updated row selection and hover pills to smooth continuous `10 pt` corners (`FolderSidebarSelectionPresentation.cornerRadius`), and added calm `BrevSpacing.md` (`12 pt`) inter-section vertical breathing room (`BrevSpacing.xxs` below section headers).

- Liquid Glass contrast polish (macOS 26/27 & iPadOS 26/27):
  - Fixed `BrevGlassCapsuleModifier` and untinted `BrevGlassRoundedSurfaceModifier` in `BrevDesign` (`BrevLiquidGlass.swift`) to apply `.glassEffect(...)` directly to `content` instead of wrapping `Color.clear.glassEffect(...)` + an opaque `.overlay` fill inside `.background`, eliminating the gray veil over `ReaderQuickReplyBar` placeholder text and expand icons inside `GlassEffectContainer` while keeping tinted panels (`MailCommandPalette`) high-contrast over mail content.
  - Applied explicit `prompt: Text(placeholder).foregroundStyle(theme.textSecondary.color)` in `ReaderQuickReplyBar` on both macOS and iOS for consistent placeholder legibility.
  - Replaced `.buttonStyle(.glass)` on macOS docked inline reply `Later` and `Write` controls (`ComposeView.inlineLaterButton` and `ComposeView.inlineWriteMenu`) with `.buttonStyle(.plain)` + `.composeGlassCapsule(...)` so Dark Mode monochrome accent tinting no longer paints an unreadable white-on-white pill.

- macOS 26 Native Liquid Glass sidebar declutter (Wave 1):
  - Let macOS 26 `NavigationSplitView`'s native floating Liquid Glass sidebar column shine cleanly (`FolderSidebarSurfacePolicy`, `brevMacSidebarPaneSurface()`, `scrollEdgeEffectStyle(.soft, for: .vertical)`) without painting an opaque flat slab over it, while falling back to the themed surface when Reduce Transparency is enabled or on macOS < 26.
  - Hid the top macOS profile switcher banner when only a single profile (or All Mailboxes) exists (`FolderSidebarProfileSwitcherPolicy`), keeping `Manage Profiles` accessible in section context menus and Settings, and refined multi-profile switching into a compact native capsule pill.
  - Replaced permanent trailing `•••` and `+` section-header clutter with hover-revealed actions plus full right-click context menus while preserving VoiceOver and keyboard accessibility.
  - Promoted each macOS account directly to its own calm `11 pt` semibold collapsible section header (removing the redundant `Accounts` wrapper and trailing `count >` collisions).
  - Updated macOS sidebar rows to calm regular weight (medium when selected), monochrome muted SF Symbols (`theme.textSecondary.color` unselected, `theme.textPrimary.color` selected), leading subfolder disclosure chevrons aligned to one shared icon rail, and default-collapsed nested subfolders on fresh mailboxes (`FolderDisclosureState`).
  - Replaced the bordered macOS sidebar footer card with a borderless whisper strip showing quiet sync status and a hover-responsive Settings gear button.

- macOS Assistant crash fix and UI/UX Polish Wave A (#369, #294, #295, #300):
  - Fixed P1 macOS Assistant `_dispatch_assert_queue_fail` crash on prompt submit (#369) by routing backend resolution through `MailboxChatSearchBridge` on `@MainActor` before running off-main local searches (and removing `@MainActor` `View` captures from iOS `MailboxChatPanel` and macOS `MailContextColumn` search closures).
  - Polished the macOS Assistant empty state (#294) into a centered hero with a subtle provider trust badge (`"On this Mac"`), concise headline and subtitle, a 2×2 grid of four grounded localized starter prompt cards (`en` + `nb`), and an inline composer that docks to the bottom once conversation turns exist.
  - Improved the macOS `⌘K` Command Palette (#300) to rank contextual **Mail Actions** (`New Message`, `Reply`, `Archive`, `Snooze`, `Get New Mail`) and **Jump To** (`Assistant`, `Today`, `Inbox`, `Settings…`) ahead of macOS app/window boilerplate (`About…`, `Hide…`, `Hide Others`, `Show All`, `Quit…`), with subtle unfiltered section headers, right-aligned shortcut keycaps, and a theme-token rounded selected-row highlight fill.
  - Polished macOS Subscriptions and the People/Updates inbox split (#295): moved `Unsubscribe` and `Archive all` onto a non-truncating secondary action row in `SubscriptionsView` so full labels never ellipsize at default 3-pane list widths, classified automated CI/deployment/infra notifications (such as Vercel `"Production deployment succeeded"`) under **Updates** instead of **People** without misclassifying human local parts, and kept subtle date section headers (`Today`, `Yesterday`, `This week`) visible under the `People` filter.

- Native Liquid Glass Wave 2 — shared `BrevDesign` Liquid Glass primitives and floating glass reader/HUD chrome:
  - Added reusable, `#if compiler(>=6.2)` + OS 26+ availability-guarded Liquid Glass primitives in `BrevDesign` (`BrevLiquidGlassPolicy`, `BrevGlassContainer`, `View.brevGlassCapsule`, and `View.brevGlassSurface(cornerRadius:interactive:tint:)`) with automatic Reduce Transparency opaque fallbacks and `.regularMaterial` OS < 26 fallbacks.
  - Upgraded `ReaderQuickReplyBar` into a floating `BrevGlassContainer` dock with an expanding continuous-corner glass reply capsule (housing the borderless field and inline trailing Open in Composer action), a separate circular glass Send button (`34 pt` macOS / `44 pt` iOS), floating glass status/Undo Send countdown pills, and a subtle non-hit-testing bottom scroll fade (`ReaderQuickReplyBottomFade`) behind the bottom `safeAreaInset` dock in `MessageDetailView` and `ThreadConversationView`.
  - Upgraded the macOS `⌘K` Command Palette (`MailCommandPalette`) to a Spotlight-style continuous-corner (`18 pt`) Liquid Glass surface while preserving theme tinting, text contrast, and selection row highlights.
  - Upgraded `MailUndoToast` undo, retry, and progress feedback to floating Liquid Glass HUD capsules (`brevGlassCapsule`) while retaining 44 pt iOS touch targets and VoiceOver announcements.

- Rich compose Dark Mode contrast (#361): fixed iOS `UITextView` rich compose
  body text and typing attributes staying dark when switching from Light to Dark
  Mode (including `UITraitUserInterfaceStyle` updates and Dark Mode draft
  reopen), and re-resolved macOS `NSTextTableBlock` header backgrounds, table
  cell borders, and inline-code/code-block surface colors on appearance switches
  while preserving explicit user-authored colors and formatting traits.

- macOS reader, dark compose, and Settings polish (#302, #306, #281):
  - Anchored the macOS reader quick-reply bar (`ReaderQuickReplyBar`) to the bottom edge of both single-message (`MessageDetailView`) and thread (`ThreadConversationView`) panes via `safeAreaInset(edge: .bottom)` so short threads no longer float the reply bar mid-pane.
  - Normalized macOS reader body copy to regular weight (`font-weight: 400`, `-webkit-font-smoothing: antialiased`) with calmer `1.55` line height across HTML and plain-text messages.
  - Fixed docked inline reply defaults (#302): matched the `From` sender identity to the addressed account in `To`/`Cc` before falling back to the default account, and placed the initial macOS caret at offset `0` on the leading blank line above the `"On <date> ... wrote:"` attribution line.
  - Unified the macOS Compose Schedule Send (`Later`) toolbar button inside the glass Send capsule across Light and Dark Mode by propagating `BrevTheme` and `NSAppearance` into `MacComposeToolbarDelegate`, and inset macOS rich-compose `NSTextTable` width/trailing margin so all 4 outer borders render crisply in both modes.
  - De-duplicated the redundant `"Privacy"` section title beneath `Privacy & Security` segmented tabs, lifted ON-switch contrast in dark monochrome themes (`Brev Mono Dark`, `Brev Mono Grey`) with a theme-token high-contrast switch style, and gated the built-in `Example Plugin` behind an opt-in **Show Example Plugin** toggle in Developer Settings (`BREV_SHOW_EXAMPLE_PLUGIN=1`).

- Native macOS 26 & iOS 26 Liquid Glass Composer (Wave 3):
  - Elevated the macOS docked inline reply into a continuous 16 pt inset card with subtle hairline border and shadow, upgraded `inlineBottomBar` into a macOS 26 `GlassEffectContainer` grouping prominent accent-tinted `.buttonStyle(.glassProminent)` Send, `.buttonStyle(.glass)` `Later` and `Write ✦`, and an interactive glass `(Attach · Format)` capsule without a full-width top divider, with full `< 26` and Reduce Transparency fallbacks.
  - Upgraded the detached macOS compose window toolbar (`MacMailAuxiliaryWindowPresenter`) so the macOS 26 `NSToolbar` Send item uses native `.prominent` accent tinting when sendable alongside glass-matched `Later` and a secondary `(Format · Attach · More)` group, and turned the macOS `Aa` rich-text control into a bottom-floating `GlassEffectContainer` formatting pill bar with an AI `Write ✦` cluster that preserves `NSTextView` focus.
  - Upgraded the iOS 26 Compose sheet chrome (`mobileToolbar`, `mobileUtilityToolbar`, `ComposeLaterButtonView`) with `GlassEffectContainer`-grouped circular glass `✕` Cancel and `↑` Send (`34 pt` visual circle in `44×44` tap target), glass `Later` pill, `.scrollEdgeEffectStyle(.soft, for: .top)`, and a floating bottom utility glass pill cluster (`Attach`, `Format`, `More`, optional `Write ✦`) with no harsh full-width divider.

- SQLite sync-store performance and SQLite 3.54 query-plan fixes (#358, #359):
  - Added schema v11 `message_search_index` (`(account_id, message_id) -> fts_rowid`, plus `idx_message_search_folder`) and the partial covering index `idx_msg_dirty` (`WHERE is_dirty = 1`) in `SQLiteSyncStore`, with transactional v10→v11 backfill and duplicate-row pruning. Eliminated O(N²) full FTS5 table scans on `UNINDEXED` columns during bulk `upsertHeaders` and O(N) scans during flag-only updates, body updates, deletes, metrics counts, and tokenless body joins (reducing 50k `IMAPHeaderReadBaselineTests` runtime from 399.4 s to 4.03 s and 50k `flag-persist` median latency from 5.587 ms to 0.176 ms in Release on Apple M6 / macOS 27.0 / SQLite 3.54.0).
  - Pinned `INDEXED BY idx_imap_attachment_headers` on the left `UNION` branch of `SQLiteSyncStore.attachmentOrCachedBodyHeadersSQL` so SQLite 3.54's `MERGE (UNION)` planner cannot regress attachment candidate selection to a folder-wide primary-key scan.

- iOS ergonomics & polish (#281, #360):
  - Added a subtle theme-aware bottom fade gradient (`MessageListBottomBarFade`, `Color.clear` → `theme.bgPrimary.color`) behind the floating iOS bottom search/compose Liquid Glass dock on both single-folder (`MessageListView`) and unified (`UnifiedInboxListView`) lists so rows glide underneath without sender/snippet collision, and shortened the iOS search prompt to `"Search mail or ask…"` (`nb`: `"Søk i e-post eller spør…"`).
  - Aligned the expanded iOS `ThreadMessageCard` trailing metadata cluster (timestamp, collapse chevron, and HTML display overflow `⋯` menu) onto a shared vertical center baseline via `VerticalAlignment.threadCardHeaderMetadata` while preserving 44 pt touch targets.
  - Sized the iOS Compose top bar circular Send (`↑`) pill to a proportionate 34 pt visual diameter centered inside its 44×44 pt tap target (`ComposeLayoutPolicy.sendButtonVisualDiameter`), preventing it from crowding the sheet corner bezel in Landscape while staying aligned with `Cancel`, title, and `Later`.
  - Upgraded iOS `Mailboxes` (`FolderSidebar`) so the top-left gear button opens Settings directly in 1 tap (`accessibilityLabel("Settings")`) and separated Profile switching (`All Mailboxes`, profiles, `Manage Profiles`) into a dedicated inline `Mailboxes ⌄` navigation title menu (#360).
  - Applied native iOS 26+ soft top scroll-edge chrome (`scrollEdgeEffectStyle(.soft, for: .top)`) and matching grouped `theme.bgSecondary.color` backdrop across iOS `SettingsView` and `SectionScaffold` panes without altering macOS Settings chrome.

- iOS Settings access, Landscape/AXL layout fixes, and Norwegian AX hints (#360, #362, #363):
  - Wired `FolderSidebar`'s leading gear menu `onOpenSettings` callback on iOS (iPhone and iPad) via `MailRootSettingsToolbarPolicy.sidebarSettingsAction` so **Settings** is directly reachable from the `Mailboxes` root screen while preserving macOS's footer-only Settings wiring (#360).
  - Updated `ComposeView` on iOS compact vertical height (iPhone Landscape) to pin the top navigation bar (`Cancel`, title, `Later`, `Send`) and bottom utility bar (`Attach`, `Aa`, `⋯`) at compact 44 pt heights around a scrollable header + body column (`minHeight: 160`, interactive keyboard dismissal) so software keyboards no longer push the top bar off-screen or occlude the body and formatting controls (#362).
  - Updated `PrivacyOnboardingSheet` at Dynamic Type accessibility sizes (`AXL`+) to scroll header, cards, and full-width wrapping footer actions together, stack card headers above wrapping scope badges (removing rigid single-line horizontal `.fixedSize`), and keep macOS default snapshots unchanged (#362).
  - Replaced the interpolated English verb in `MessageListDateSectionHeader`'s accessibility hint with two complete localized strings (`"Double-tap to expand this section"` / `"Double-tap to collapse this section"`) with full `en` and `nb` (`"Dobbelttrykk for å utvide denne delen"` / `"Dobbelttrykk for å skjule denne delen"`) entries in `BrevMail`'s String Catalog (#363).

- Native JMAP mail backend (`BrevJMAP`, RFC 8620 / RFC 8621): added the MIT-licensed
  `packages/BrevJMAP/` SPM package implementing strict-HTTPS session discovery
  (`/.well-known/jmap` or explicit HTTPS session URL, rejecting non-HTTPS URLs,
  embedded credentials, and insecure redirects, and stripping `Authorization` headers
  on cross-origin redirects), batched JSON API calls with `#resultRef` back-references,
  `Mailbox/get` + `Mailbox/set` folder management, single-round-trip `Email/query` +
  `Email/get` listing and structured server search, body/attachment/raw-source
  downloads via percent-encoded `downloadUrl` templates, `Email/set` mutations
  (read, flag, Apple `$MailFlagBit0..2` flag colors, move, copy, trash/destroy),
  `Blob/upload` + `Email/set` drafts and batched `EmailSubmission/set` outbound send,
  `Mailbox/changes` + `Email/changes` delta sync with `cannotCalculateChanges` recovery,
  RFC 8620 §7.3 `EventSource` SSE live updates with bounded backoff, and RFC 8620 §7.2
  `PushSubscription/set` WebPush hooks; added Keychain-only `JMAPAccountConnector`
  wiring across `BrevMail`, `BrevMacOS`, and `BrevIOS`, plus the `JMAPAccountSetupView`
  (one-click Fastmail preset and custom JMAP server entry) in English and Norwegian (`nb`).

- On-device AI downloaded local models (#304, Slice 2): added
  `LocalModelCatalog` (curated open-weights models with parameter count,
  quantization, size, SPDX license, HTTPS URL, RAM note, and SHA-256 digest),
  `LocalModelDownloadManager` (strictly user-initiated HTTPS streaming downloads
  with live progress, cancel/delete, streaming SHA-256 verification that deletes
  partial files on mismatch or cancellation, and backup-excluded storage under
  `Application Support/Brev/LocalModels/`), `LocalDownloadedModelAIBackend` and
  `AIProviderKind.onDeviceDownloadedModel` (`"On this Mac (download a model)"`)
  with zero bundled weights, zero network during inference, and `"On this Mac"`
  attribution, plus the Local Models management card in Settings → AI Writer.
- Generic IMAP sign-in code & link detection (#5): added an RFC 8601
  `Authentication-Results` parser and domain-alignment verifier
  (`AuthenticationResultsParser`, `IMAPSignInReceiverProvenance`,
  `AuthenticationResultsSignInTrustAssessor`) in `BrevBackend` and wired
  `IMAPSMTPBackend` (`SignInTrustAssessing`, `.trustedSignInAssessment`) so
  opted-in public-hostname IMAP providers (Fastmail, iCloud IMAP, Gmail IMAP,
  Outlook/Exchange IMAP, Migadu, Mailbox.org, and custom domains) verify the
  top-most server-prepended `Authentication-Results` header (`dmarc=pass`
  matching a single `From` domain plus aligned `dkim=pass` or `spf=pass`, with
  no untrusted `Received` hop above it) via header-only `BODY.PEEK[HEADER]`
  (never falling back to full `BODY.PEEK[]`) within the 10-minute server
  `INTERNALDATE` freshness window before reading a fresh Inbox message body.
  Loopback and IP-literal IMAP hosts (such as default Proton Bridge on
  `127.0.0.1`) fail closed because receiver provenance cannot be verified from
  a loopback host. Per-account opt-in remains off by default, and Settings
  explains the verification rule in English and Norwegian.
- Closed-app push options with zero Brev proxy (#11): added opt-in, device-local
  **Settings → Notifications → Closed-App Push (Self-Hosted)** (off by default,
  excluded from `.brevbackup` and iCloud preference sync) supporting both
  user-hosted HTTPS push relays and RFC 8620 §7.2 JMAP WebPush
  `PushSubscription/set` registration with locally generated RFC 8291 P-256
  encryption keys, Keychain-only bearer and private-key storage, strict HTTPS
  endpoint validation (rejecting `http://` and embedded URL credentials), and
  `PushWakeCoordinator` handling opaque wake triggers to run bounded local sync
  strictly for opted-in accounts.
- iOS outbound S/MIME signing & encryption (`docs/design/privacy-and-security.md`): added a cross-platform pure-Swift RFC 8551 / RFC 5652 CMS DER encoder (`PureSwiftCMSEncoder` + `ASN1DER` / `X509CertificateParser`) in `BrevCrypto` built solely on Apple's `Security`, `CryptoKit`, and `CommonCrypto` frameworks (SHA-256 detached `SignedData` for RSA and ECDSA signing keys; AES-256-CBC + RSA PKCS#1 `EnvelopedData` for single and multiple recipients), removed the macOS-only gates on `SMIMEOutboundMessagePreparer`, `OutboundMessagePreparerFactory`, `KeychainSMIMEResolver`, and `Settings → Security`, and kept fail-closed local-Keychain behavior on both platforms without downgrading to plaintext.
- Onboarding privacy & convenience choices: added an optional, plain-language **Privacy & Convenience Choices** walkthrough presented once after first-run account setup (suppressed in demo/mock mode, automated tests, and for existing users) and re-openable anytime from **Settings → Privacy & Security → Privacy → Review Privacy & Convenience Choices…** (also indexed in Settings Search). Every opt-in convenience starts strictly off by default (sender domain/Gravatar avatars, trusted-sender remote images, iCloud preference sync, macOS background mail checks, background recent-mail & attachment indexing, and zero-network on-device Apple Intelligence + optional proactive triage; no cloud/BYOK providers), with explicit **Keep defaults (all off)** and **Save choices** actions and a device-local completion flag excluded from iCloud sync and `.brevbackup` exports.
- Rich HTML compose beyond MVP (#3):
  - **Inline images (`cid:`):** Added WebP support alongside PNG, JPEG, and GIF
    (with magic-byte sniffing, 10 MiB per-image and 25 MiB aggregate caps, and
    fail-closed format/size validation), local in-memory `cid:` image rendering
    inside HTML Preview and preserved quote previews with zero external network
    fetches, lossless draft Save/autosave/reopen restoration of `cid:` inline
    images, and cleaner RFC 2387 `multipart/related` MIME output (omitting
    redundant `multipart/mixed` wrappers when only inline images are present).
  - **Clean rich-HTML paste (`ComposeHTMLPasteSanitizer`):** Wired a linear
    HTML paste sanitizer into macOS and iOS rich compose editors that preserves
    semantic formatting (bold, italic, underline, strikethrough, `h1`–`h3`,
    safe `http`/`https`/`mailto` links, lists, blockquotes, tables, inline
    `code`, and `<pre><code>` blocks) while stripping scripts, styles, iframes,
    forms, `on*` handlers, remote images/tracking pixels, unsafe link schemes,
    and inline color/background CSS so pasted HTML adapts to light and dark
    themes.
  - **Tables, code blocks, headings, and strikethrough:** Added Format menu
    actions and lossless serialization, preview styling, and draft reopening
    for semantic HTML tables (`<table>`/`<thead>`/`<tbody>`/`<tr>`/`<th>`/`<td>`),
    `<pre><code>` code blocks, inline `<code>`, `<h1>`–`<h3>` headings, and
    `<s>` strikethrough while preserving all PR #350 quoted-thread invariants.
- Opt-in background recent-mail and attachment indexing (#7): added device-local **Settings → Sync & Storage → Mail Storage → Background indexing** (strictly off by default, excluded from iCloud preference sync, included in portable settings backups without enabling `isEnabled` on restore) with 30/90/365-day lookback windows, optional text extraction for eligible non-inline attachments up to 10 MiB (PDF, plain text, RTF, HTML), automatic pausing on cellular/Low Data Mode/Low Power Mode via **Wi-Fi & power friendly**, Trash/Spam exclusion (including multi-label messages), unread-flag preservation, persisted per-account progress cursors, and live status/Pause/Resume/Index now/Reset controls wired into `AppSession` and `BackgroundMailCoordinator`.
- Proactive opt-in on-device AI summaries and priority triage: added
  `AIBackend.isOnDeviceZeroNetwork` (enabled only for zero-network on-device
  backends such as `AppleIntelligenceAIBackend`), the opt-in
  **Automatic on-device summaries & priority** toggle in Settings → Writing →
  AI Writer (off by default, disabled for cloud/BYOK providers), a bounded
  cancellable in-memory `ProactiveOnDeviceTriageEngine` and
  `OnDeviceThreadTriageStore` (cache-only input, Trash/Spam exclusion, sign-in
  code redaction, fingerprint invalidation, immediate cache wipe on opt-out),
  compact `Urgent` / `Needs reply` badges and `"On this Mac"` summary previews
  in message list rows, and an automatic `"On this Mac"` summary card in the
  thread conversation header alongside the manual `Summarize` action.
- Lossless draft reopening for nested, styled, and webmail quoted HTML (#278):
  drafts containing nested `<blockquote>` threads, Apple Mail `<blockquote type="cite">`,
  Gmail `.gmail_quote`, Outlook `#divRplyFwdMsg`, or rich webmail tables inside
  the quoted section now reopen cleanly in rich compose instead of being
  refused. Brev splits the editable top reply from the quoted thread using a
  balanced-tag HTML scanner, keeps the quoted HTML tail byte-for-byte intact
  across Save, autosave, and Send, shows a collapsible non-editable **Quoted
  message preserved** preview below the editor, and continues to fail closed on
  malformed quotes, unsupported editable-prefix markup, plain-text mode on rich
  drafts, and pending/failed/cancelled draft loads.
- Trusted-sender remote image tier (#8): added opt-in **Settings → Privacy & Security → Privacy → Load remote images for trusted senders** (off by default, excluded from iCloud preference sync) to automatically load remote images from exact addresses in local Contacts or people you have previously emailed/replied to without prompting for Contacts access or making extra network calls, while continuing to strip tracking pixels before rendering in both single-message and thread readers.
- Local MCP `create_draft` tool (#6): local MCP clients can now propose
  plain-text drafts (with optional reply threading via an in-scope
  `in_reply_to_message_id`) behind a mandatory per-call in-app approval sheet
  showing account, recipients, subject, and a bounded redacted body preview.
  Approved calls save a draft for manual review via `backend.save(draft:)` and
  never send mail; `send_message`, `delete_message`, `move_to_trash`,
  `empty_trash`, and credential/settings mutations remain permanently excluded.

- Replaced the 95-file `ADRs/` directory and protected-path `adr-required` CI
  gate with 10 living subsystem design documents under `docs/design/`,
  discarding 24 obsolete/micromanagement records and relaxing overly
  restrictive policies around rich compose/draft reopening, on-device AI,
  avatars, background attachment indexing, generic IMAP sign-in codes, iOS
  outbound S/MIME, closed-app push options, and local MCP draft creation.

- Local MCP agent access on macOS (#305, ADR-0095): added opt-in **Settings →
  Agent access** (off by default, per-account toggles, device-local only,
  excluded from backups and iCloud sync), an in-process local MCP broker over a
  `0600` user-private Unix domain socket with peer-UID verification and zero
  listening network ports, the `brev-mcp` stdio helper bridge, cache-only read
  tools (`list_accounts`, `list_folders`, `search_messages`, `read_message`)
  with ADR-0088 sign-in code redaction, per-call in-app approval sheets for
  `archive_messages` and `label_messages` (max 25 messages, 60s fail-closed
  timeout, single active prompt, no send/delete/Trash/Spam tools), and a
  bounded 1,000-entry local audit log with filtering and one-click clear.
- On-device AI with Apple Intelligence (#304, ADR-0094 Slice 1): added
  `AppleIntelligenceAIBackend` backed by Apple's `FoundationModels` framework on
  macOS 26+ and iOS 26+ with zero network calls, zero API keys, conservative
  provider-neutral context budgets (`AIBackendContextBudget.onDevice`), live
  availability gating with plain-language disabled reasons in Settings → AI, and
  localized `"On this Mac"` / `"On this iPhone"` / `"On this iPad"` transparency
  labels wherever AI output appears. AI remains off by default.
- Searching from any mailbox now searches across all visible accounts by default while letting you narrow to the current folder and keeping source-aware result routing (#296).
- Search for “pdf” or “med PDF” to filter downloaded mail by attachment type.
- iOS lock-screen-safe sign-in notifications (#239, ADR-0088 accepted iOS
  amendment): opted-in accounts with `.trustedSignInAssessment` post
  time-sensitive iOS notifications containing only the sender and generic copy
  (zero raw codes or links in Notification Center), with biometric-gated
  background **Copy code** (`.localOnly`, 60-second expiration), foreground
  host-confirming **Open link**, and automatic Notification Center cleanup on
  use, consent withdrawal, or 10-minute expiry. Gmail's
  `.trustedSignInAssessment` capability remains off pending live E1–E5 evidence.
- Search for messages by sender name and relative date in English or Norwegian, for example “from Maya last week” or “fra Maya forrige uke”. Remove a chip to broaden the results (#296).
- The reader flags sender domains that resemble a familiar correspondent or brand. Expand the warning to check the address and see why it was flagged (#301).
- On Mac, press ⌘K to search menu commands, accounts, mailboxes and settings.
- On Mac, single-key shortcuts act on the selected message while the message list or reader has focus (`E` archive, `R` reply, `S` star, `#` delete, `H` snooze, `J`/`K` next and previous) and pause while typing; toggle them in Settings → Mailbox View (#300).
- Cached expired snoozed messages outside the loaded Inbox page now reappear
  on Inbox open and at wake without a timer-triggered provider reload (#297).
- Conversation snoozing now includes messages stored in local folders, using
  complete local headers without network access (#297).
- Snoozing a message now covers its RFC-linked conversation using cached mail,
  including newly discovered replies; unrelated messages are not grouped by
  subject or provider thread identifiers (#297).
- Snoozed messages return to newest-first Inbox ordering when they wake;
  message timestamps and provider data remain unchanged (#297).
- Assistant sidebar destination (#294): clicking Assistant in the sidebar or
  "Ask about my mail" on Today now opens a full Assistant view beside the
  sidebar with grounded conversation cards grouped into Needs you, Worth a
  look, and Updates & newsletters, summary chips, and one-click reply/follow-up
  chips linked directly to local messages. AI remains off by default and only
  runs on explicit send.
- Actionable notifications & optional macOS drop-down panel (#307): Mark as
  Read and Archive notification actions now run in the background without
  foregrounding the app, buffer during cold launch, route through the offline
  mutation queue, and keep working when no main window is open on macOS. An
  opt-in macOS new-mail drop-down panel (off by default in Settings →
  Notifications) shows the sender, one-line preview, and Archive / Mark as Read
  / Reply buttons near the top of the screen and auto-dismisses, while
  excluding sign-in code messages (ADR-0088).
- Triage mode (#293): start sequential, full-window conversation triage from the
  Today page or Message → Start Triage (`⇧⌘T`). Process one conversation at a
  time with single-key shortcuts (`E` archive, `H` snooze until tomorrow, `R`
  reply, `J` skip, `Esc` done), next-body preloading, `⌘Z` undo, and exact list
  position restoration on exit.
- Sign-in codes on screen (#239, ADR-0088): added the non-activating macOS
  bottom-center floating panel (`SignInCodePanelController` with
  `org.nspasteboard.ConcealedType` clipboard writes, change-count-guarded
  auto-clear, and app-active-only Escape dismissal), wired `AppSession`
  ownership and Settings consent-change cancellation, added opt-in-gated
  reader/list/Today sign-in code surfaces, updated `PRIVACY.md` and ADR-0006,
  and drafted the Proposed iOS notification privacy amendment in ADR-0088.
  Gmail's `.trustedSignInAssessment` capability remains off pending E1–E5 live
  evidence.
- Inbox split into People and Updates, plus Subscriptions view (#295, ADR-0035
  amendment, ADR-0006): adds the two-way **People & Updates** inbox mode
  showing live counts (**People N · Updates M · All**), deterministic local
  classification with remembered per-sender People/Updates overrides,
  expandable per-sender bundles in Updates with undoable bundle archive, and a
  **Subscriptions** sidebar mailbox built locally from cached `List-Unsubscribe`
  headers with explicit unsubscribe confirmation and undoable Archive all.
- Tracking pixels are removed before a message renders, even when remote
  images are allowed, so senders can't tell when you opened their mail. The
  reader shows a quiet "Blocked 2 trackers" note (#299).
- Privacy adds a default-on "Remove tracking pixels" setting, independent of
  remote-content permission. The reader reports trackers removed or likely to
  load according to that setting (#299).
- Compose Undo Send now shows a compact countdown toast with a ring and Undo
  action for the configured delay (#297).
- Add an explicitly approved isolated mock content-QA build option for native
  body rendering and read-only attachment picking; strict and shipping permissions stay unchanged.
- Full compose now has a localized Later action beside Send on macOS and iOS.
  Later opens the existing schedule sheet, which explains that delivery needs
  Brev running and connected. Demo and isolated Mock accounts retain explicitly
  scheduled messages locally across restarts and deliver them after reconnect.
  Established Mock schedule data that goes missing or corrupt now surfaces the
  existing local-storage error during folder and message loading instead of
  appearing as an empty queue.

### Changed

- Search accepts folder phrases such as “in Sent” and “i Sendt”. The folder chip
  uses each mailbox’s own folder and can be removed independently (#296).

- macOS sidebar (#306): the account switcher is now the sidebar's title, an
  Assistant row sits right under it when AI is on, Inbox, Drafts, Archive, Spam
  and the other mailboxes get theme-coloured icons, Accounts has a "+" to add an
  account, and a footer shows who is signed in, whether mail is up to date or
  offline, and a Settings button.
- Message list (#306): the list header shows the unread count ("Personal ·
  67 unread"), the category tabs are soft pills on macOS too, a thread's
  message count sits right after the sender, and the attachment clip sits
  beside the time.
- Message list (#306): when the list holds mail from more than one account,
  each avatar has a small dot in that account's colour. Colours come from the
  theme's avatar palette, taken in sidebar order.
- Reader on macOS (#302): the "Reply to…" bar's expand button now opens the
  full composer docked under the reader instead of a sheet. It stays open while
  you read other mail and closes on Send or Close, which save the Draft as
  before.
- Docked reply on macOS (#302): with AI Writer on, quick reply starters (Reply,
  Say yes, Decline politely, Ask for more time, Ask a question) and a
  "Describe your reply" field sit under the fields. They run only when clicked
  and show the usual AI preview before anything lands in the Draft. They are
  hidden when AI Writer is off.
- Docked reply on macOS (#302): Send, Later (schedule send) and Write (AI
  Writer) now sit in a bar at the bottom of the reply, with attach and
  formatting on the right. Later and Write appear only when the account
  supports them. Send keeps ⌘↩ and Undo Send.
- macOS reader toolbar (#306): actions sit in capsules. Reply, Reply All and
  Forward share one; Archive, Delete, Move and Snooze share the next, then
  More. The AI Sidebar button has its own, and search sits at the far right.
  On a narrow reader, Reply All, Forward, Move and Snooze fold into More.
- macOS reader (#306): the message column is centred in a wide reader. A
  thread's header names who is in it, shows the message count as a chip,
  and has a Summarize link next to it instead of only in the ••• menu.
- macOS reader attachments (#306): attachments are cards in a grid, each
  with a file-type icon, the name, the kind and size ("PDF · 240 KB"), the
  main action and a ••• menu. Hover, double-click to open and drag-out still
  work.
- Reader threads (#306): an expanded message in a thread now lists its
  attachments, with the same cards (macOS) or rows (iOS) and actions as the
  single-message reader: preview, save, open, Save All, double-click and
  drag-out. Inline images and the calendar invite stay where they were.
  Save to Google Drive is still only in the single-message reader.
- macOS compose: the Format menu's Bold, Italic and Clear Formatting now work,
  Cmd-B, Cmd-I and Cmd-U format the message body instead of reaching the main
  menu (where Cmd-U marked a message read), and Insert Link applies the link even
  when the link sheet moved focus. Reopened Drafts use the editor font instead of
  Times. A Light or Dark editor that differs from the window paints its own
  background so the text stays readable.
- macOS compose header: To, Cc, Bcc, From and Subject share one label column
  whose labels start on the body text's left edge. Every header row, Cc and Bcc
  included, has the same height and one hairline below it that runs to the
  window edge. The collapsed row reads "From" with a Cc/Bcc control, and a
  refused Draft shows its explanation once. The link
  sheet's "Display text" label and the empty Templates text are now translated.
- iOS compose header: the labels start on the body text's left edge. Every header
  row, Cc and Bcc included, has the same height and one hairline below it that
  runs to the screen edge. The label column grows with the text size, so
  "Subject" stays on one line.
- A saved Draft with a bulleted or numbered list made in Brev reopens with its
  list intact instead of being refused. Nested lists stay refused.
- Closing a detached message window no longer crashes Brev (#286).
- New-message recovery now only reopens a message after a crash or forced quit.
  Closing a compose window normally forgets it, and a Draft that cannot be
  restored no longer blocks New Message: it opens blank with a note that any
  saved copy is still in Drafts. Drafts themselves are never changed.

- Reopening a supported locally saved formatted draft or new-message recovery
  preserves its original HTML on an unchanged Save/autosave and its emphasis,
  links, line breaks, owned attachments and metadata when edited. Pending,
  cancelled or unproven restoration cannot overwrite or send the original.
  Missing local proof, unsupported formatting, inline content and formatted
  drafts opened in plain-text mode show an explanation and a non-destructive
  Close action. Returning from HTML preview preserves the edited rich body.
  The supported restoration subset is text, line breaks, bold, italic, underline
  and links, plus `<p>` and `<div>` as line structure and Brev's own flat quotes.
  Saved replies and forwards reopen, and lock their quote again when it was saved
  with this version. A Draft with no local copy opens from the Drafts folder unless
  it has attachments. Opening a Gmail Draft from the list now asks Gmail for its
  draft ID, so it needs a connection and saves back to the same Draft. Lists,
  nested or styled quotes and inline/CID images are
  currently refused rather than flattened. Recovery still uses a
  text-only hint: missing or stale canonical proof is refused, so arbitrary
  unsaved/pre-autosave formatted content cannot be reconstructed.

- macOS rich compose no longer resets bold, italic or typing emphasis during
  editor updates, including pending emphasis before the first character.
  Existing rich text and authored typing fonts keep their formatting when reader
  typography changes; new, untouched empty and plain-text editors follow reader defaults.
  Body and typing colors still follow Light/Dark appearance changes, with protected
  quotes retaining their separate theme color.

- Message bodies with rich rendering disabled now follow the selected reader
  font and text size, retaining bold, italic and links. Font changes also apply
  to already displayed native message bodies; original HTML rendering is unchanged.

- Reopening locally saved mock and IMAP drafts restores attachment rows from
  their owned staged bytes. Saving, autosaving and adding or removing files
  preserve the intended attachment set without uploading retained files again.
  Reopened drafts stay in their original account/mailbox. Unavailable,
  oversized and inline-image drafts are left unchanged with an explanation
  rather than opened for unsafe editing; server-only attachment downloads are
  not added.

- Ambiguous historical IMAP cache records are retained locally for recovery
  but hidden until ordinary server fetches confirm them. Temporary offline
  gaps replace potentially resurrected deleted mail. Clear Cache discards
  recovery payloads while retaining minimal anti-replay identifiers; account
  removal deletes those identifiers too.

- Plain-text readers share a leading-aligned readable column on wide layouts,
  scaled with the selected font size. Sender HTML, print and compose keep their existing layout.

- Reuse the current list presentation's reader navigation context during
  repeated selection, preserving reply visibility and refreshing changed headers.

- IMAP cache maintenance uses selective header queries and row-level updates.
  The historical JSON header writer is now test-only; production keeps a
  read-only migration reader and a memory-only fallback when the index is unavailable.

- Indexed IMAP accounts migrate legacy header caches on first folder access.
  Cached page cursors and individual header lookups use bounded index reads;
  legacy files are removed only after a successful import.

- IMAP pages dual-write their headers and paging metadata transactionally to
  the local index while retaining the legacy cache during the staged rollout.

- Prepare transactional IMAP page-window metadata in cache schema v7. Existing
  mail reads still use the current cache paths; the SQLite read cutover remains
  gated on performance measurements.

### Fixed

- macOS Release/Nightly archives: set `SKIP_INSTALL = YES` on the embedded
  `BrevMCPHelper` (`brev-mcp`) command-line tool target in
  `apps/macOS/Project.swift` (and regenerated `BrevMacOS.xcodeproj`) so
  `xcodebuild archive` produces an Application Archive with
  `ApplicationProperties` instead of a Generic Xcode Archive containing
  `Products/usr/local/bin/brev-mcp`, restoring `xcodebuild -exportArchive`
  Developer ID exports while keeping `Brev.app/Contents/Helpers/brev-mcp`
  embedded.

- AI Writer speaks Norwegian: the action names (Shorten, Translate and the
  others), Replace Draft, Replace Subject and Replace Selection, and the
  "why is this unavailable" messages now follow the app language.
- macOS docked reply (#302): the AI Writer preview now has room to show the
  draft. While a preview is open, the From, To and Subject fields and the
  reply starters step aside, and they come back when you use or cancel it.
- A new message's folded "From … Cc/Bcc" row shows the signature picker again,
  so a signature can be chosen without opening Cc and Bcc first (macOS and iOS).

- Clicking a conversation's disclosure chevron now preserves its hit target
  through adaptive row layout instead of activating the parent message.

- Opening a new composer no longer recovers already-sent content when an
  earlier autosave consumed the compose presentation request. Send and successful
  discard clear only the matching draft's recovery entry, preserving other drafts.

- Command-Return in a detached macOS composer now reaches Send while a message
  field or body editor has focus, using the same validation and undo-send action
  as the toolbar button, including when Caps Lock is on. Holding the keys does
  not repeatedly trigger Send.

- Double-clicking a Drafts row no longer opens an extra reader window alongside
  the composer. Other folders retain double-click reader detachment.

- Collapsed conversations keep their visible row highlighted when a hidden
  reply is selected, and keyboard/menu navigation scrolls to that row. Expanded
  conversations highlight only the selected reply; the reader target is unchanged.

- macOS native UI validation can use `--isolated-mock` for a fresh, mock-only
  sandbox with no production App Group or live-account access.

- If an IMAP recovery index cannot open, stale external body/source caches
  stay unavailable rather than bypassing recovery checks. Fresh server reads
  remain available.

- Destructive IMAP actions now complete legacy-cache migration before
  changing server messages. Migration failure stops the action instead of
  silently queueing it, and headers deleted by these actions cannot return
  through a later first import. Pre-marker historical ambiguity is handled
  by the recovery quarantine; already-completed imports are not reclassified.

- Cached attachment enumeration retains messages whose attachments exist only
  in raw-source or parsed-body caches, even when the header flag is false.
  Cache schema v9 adds the selective attachment index to existing v7/v8 stores
  transactionally instead of limiting it to fresh databases.

- Retrying a legacy IMAP cache import after failed file cleanup no longer
  restores messages already removed from the index. Cached-page threading
  shares bounded reply-link lookups instead of traversing once per message.

- Cache-only IMAP search includes legacy folders before their first open.
  Date repair now targets only missing-date sentinels and starts only from
  cached pages that need it; retention preserves exact fractional-date cutoffs.

- Calendar, Contacts and Tasks now show a centered, per-surface empty state
  with a single action to open Calendar & Contacts settings and connect an
  account.
- Thread readers open on the newest message by default, and message-list counts no longer repeat.
- On iPad and Mac, quick reply follows the conversation; on iPhone, Reply offers Reply All and Forward on long press.
- Unread messages use dots instead of bars, thread cards no longer show accent bars, and Compose has its own iPhone toolbar button.
- macOS reader actions and conversation controls align as a trailing group, and Appearance segmented rows use the theme's monochrome accent, share equal widths, and align at a trailing edge.
- iOS Mailboxes groups Smart Views with Favourites and accounts in one card; compose recipients use compact chips with aligned labels, non-overlapping remove controls, and a compact one-line To row that still wraps when needed. Compact All Inboxes hides redundant folder statistics with consistent date-header spacing.
- Compose field labels share a locale-sized, trailing-aligned column on Mac, and the To row separator now appears on both platforms.
- Repeating calendar events now show every projected date in the
  agenda, day, week, and month views, and the agenda shows a navigable
  30-day range (ADR-0089).
- Creating a repeating Google Calendar event with the "Local" time zone no
  longer fails; the series is pinned to the device time zone, which Google
  requires for recurring events.
- Repeating calendar events with excluded, moved, or cancelled dates now
  show their remaining dates instead of only the first one.
- Calendar: the "event is no longer synced" notice from a stale event link
  now has a close button and clears when you navigate or pick an event.
- Calendar event-detail actions stack vertically when the available width
  cannot fit their labels, preserving readability at accessibility text sizes.
- Calendar: saving “This and Future Events” at the start of a series
  updates the existing series instead of leaving a duplicate with an
  invalid end date. Later splits preserve the original series' fields.
- Contacts detail actions stack vertically when their labels cannot fit,
  while standard contact labels are localized and arbitrary custom labels
  retain their original spelling.
- Settings → Calendar & Contacts lists each collection on one line with a
  trailing switch, gives source switches their own rows, moves cached
  counts into the status line, and drops the empty separator rows on iOS.
- Message-list thread counts sit beside arrival times, Mac thread chevrons appear on hover or selection, and iPhone separators align with sender names. Mac folder unread counts appear in the window subtitle, date sections collapse only on Mac, and selected rows use the system highlight without a leading bar.
- Mac search keeps its mailbox scope visible, shows only structured filter tokens, and reports partial results only when a mailbox search fails.
- Reader body text aligns with the sender column, and the Mac conversation summary shows only its message count.
- iPhone Mailboxes uses a leading Settings gear menu, keeps Edit trailing, uses outline row icons, and spells Favorites consistently; Calendar, Contacts and Tasks no longer have an Apps header.
- iPhone compose collapses optional recipient and sender fields into a localized summary, truncates long recipient chips, and uses a circular theme-backed Send button.
- Mac compose uses a unified native toolbar for Send, formatting, attachments, and secondary actions, with a live subject title and localized fallback.
- Mac compose labels share a locale-sized trailing column, and To fields have an inset separator.

- Drive attachment uploads use correctly separated multipart parts. Cancelling
  a transfer stays a cancellation, and a later upload no longer reuses an
  invalidated session.

### Added
- Compose (including inline reply) can optionally add a three-day no-reply follow-up reminder; sent copies with an active reminder appear in the **Waiting** smart view and surface in **Today** when overdue, clearing automatically when a reply arrives.
- Opted-in remote server drafts are saved before sending so canonical draft metadata and follow-up identifiers stay aligned across providers, and Waiting searches filter strictly over source-owned cached Sent messages.

- macOS Today page (#292): with no message open, the reader greets you and
  lists conversations from people that wait on you and sent mail still waiting
  on a reply, plus a count of unread updates. It reads only mail already on
  this Mac, with fixed rules and no AI. "Ask about my mail" opens the
  assistant when AI is on.
- Notifications settings explains sign-in code and link availability per account.
  The feature remains unavailable until provider trust evidence and panel wiring are complete.
- Calendar event attachments backed by Google Drive can be saved as a
  copy to a folder you choose. The event keeps its original link.
- README shows demo screenshots of the macOS and iOS apps in light and dark
  mode, kept in `docs/screenshots/` and switched by `prefers-color-scheme`.
- Removed sources with retained, disconnected caches remain browsable as
  read-only Contacts, Calendar, and Tasks data without restoring an active
  source.

### Changed

- iOS TestFlight builds are made by one script, `scripts/release-ios-beta.sh`, on the release machine. It runs the launch regression and export checks, takes the next build number from a counter, verifies the archive and uploads it. `--dry-run` signs and exports without uploading.

## [0.2.8] - 2026-10-11

### Changed

- Mac reader: the related-mail strip above a message is quiet until it has something to say. The "Showing cached conversation" sentence and the always-visible Spam and Trash button are gone; an untouched conversation shows only Load related mail, and Spam and Trash appears after a lookup has run. Norwegian wording is clearer ("Last inn relatert e-post", "Inkluder søppelpost og søppel").
- App icons: Frost, Smoke and Obsidian glass envelopes replace the old finishes. Smoke is the default; saved icon choices keep their corresponding finish. Compact drawings keep small Dock icons sharp, and the login screen uses Smoke.

## [0.2.7] - 2026-10-10

### Added

- Mac message list keyboard: Delete moves the selected message (or the checked messages) to Trash with the usual undo, Escape clears the checked messages, Home and End jump to the first and last message, and Page Up and Page Down move ten messages at a time. The Keyboard Shortcuts window lists them.

### Changed

- iOS Settings: Add DAV Source and Reconnect Source open as a page on the Settings stack instead of a sheet over the Settings sheet. On iOS 27 the nested sheet made SwiftUI close the whole Settings sheet. iPad and Mac keep the sheet.
- iOS: Settings opens as a sheet over the mailbox instead of replacing it, so list selection and scroll position survive, and it follows the app theme and color scheme. The root is one grouped list under the task headers App, Reading & Composing, Organization and so on, and its rows push straight to their pane and use the standard list row height; the extra category level and the clipped "Accounts & Connectio…" title are gone.
- iOS: every Settings pane is a native inset-grouped form. Explanations moved from always-visible captions under each switch into section footers, pills became plain rows, and nested cards are gone. Mac Settings is unchanged.
- iOS Accounts: each account opens its own page with a labeled "Show in Mail" switch per mailbox and a checkmark list for the default mailbox. Sign out and Remove ask for confirmation; so do removing a restored account, a Privacy allowlist entry, an AI provider and a Smart View.
- iOS Notifications: "Show dock badge" is now "App icon badge", the delivery explanation is plain language, per-account switches sit one level down, and a denied permission shows an Open Settings row. The Test notification row only appears once notifications are allowed instead of fading below contrast.
- iOS Smart Views: reorder by dragging (Edit, then drag) instead of up and down buttons, and the editor and saved-search sheets have Cancel and Save in the navigation bar. Folder Sync lists folders and opens one page per folder instead of a three-column table.
- iOS Calendar, Contacts and Tasks: the "no sources" screens name the real Settings path and have a button that opens Calendar & Contacts settings directly, and the search field stays hidden until there is something to search. Done sits at the trailing end of the navigation bar in the primary text colour. Calendar moves the layout menu, range title and + into the navigation bar and Today, previous, next and sync into the bottom bar, with 44 pt controls and labels such as "Next Week". On iPhone the month grid shows event dots, each day is one button whose label lists its events ("Wednesday, October 14, 3 events: Standup, Review, Lunch"), and day and week blocks speak their time and place. Tasks use a native Add/Save sheet with Cancel, rows keep the completion switch as its own 44 pt control, overdue tasks say "Overdue", and deleting a task asks first. Mac Calendar, Contacts and Tasks windows are unchanged.

- Mac message list multi-select: Command-click toggles a message, Shift-click selects the range from the last selected message, Shift-Up and Shift-Down extend it, and Edit > Select All Messages (Command-A, while the list has focus) selects every message in view. With two or more messages selected the reading pane shows how many are selected, with Mark Read, Mark Unread, Flag, Archive and Delete buttons.
- Mac message list: a plain click or arrow key now returns to a single selected message instead of toggling checked messages.
- Mac thread cards highlight on hover, show an "Expand message" or "Collapse message" tooltip, and have a clearer expand chevron. The reader's "More message actions" menu now has a tooltip.
- iOS message list: a Select button in the navigation bar enters selection mode like iOS Mail. Select All and Cancel replace the bar's buttons, Mark, Move, Archive and Delete sit in the bottom bar with 44 pt targets that grow with Dynamic Type, and any action ends the mode. The long-press "Select" still works, and unticking the last row no longer drops you out of selection mode.
- iOS message list: unread rows show a leading accent dot and a semibold sender; read rows have neither. Swipe right toggles read; swipe left shows More, Flag and Archive (Delete when the account has no Archive folder), with a full swipe archiving. More opens an action sheet (Reply, Reply All, Forward, Snooze, Move, Junk). The long-press menu leads with Reply, Mark and Move/Archive/Delete and folds everything else under More.
- iOS message list: All Inboxes uses the same compact rows as a single mailbox. Date headings are plain headings instead of tiny collapse buttons. The title is the navigation title with the unread count under it, the Refresh button is gone on iPhone (pull down to fetch new mail, which now runs the same refresh as the Refresh command), and the empty and error states use the system layout with readable colors.
- iOS Mailboxes is a native inset-grouped list like iOS Mail: Favourites, Smart Views, Calendar/Contacts/Tasks, then one collapsible section per account. Rows share one style with the unread count as trailing secondary text, the title is a large "Mailboxes" (or the active profile name), the profile switcher moved to a toolbar menu, and Edit opens the favourites editor. The leading "Inbox ›" shortcut is gone; open a mailbox and Back reads "Mailboxes". Long account names wrap instead of truncating.
- iOS: Move To, Copy To, Note, Properties, View Source, Show Headers, Create Task, Create Meeting, Follow Up, Outbox and Choose Mailboxes are native sheets with a navigation bar (Cancel on the left, Save, Create, Done or Continue on the right), grouped lists and forms, a system search field for folders, and sensible detents. Choose Mailboxes gains a Skip button and lists the default mailbox as a checkmark list whose rows say "Make <mailbox> the default" to VoiceOver. The Ask AI sheet has a title and Done, says "on this device", names the sender by display name instead of the address's local part, and drops the Command-Return hint. The Mac dialogs are unchanged.
- iOS sheets share one appearance modifier that reads the saved appearance settings, so a sheet follows the system when Brev does and stays pinned when a theme is pinned, instead of pinning its own colour scheme from a theme that could be stale. Sheets also paint the theme's background and tint.
- iOS search uses the system search field like iOS Mail: tap it for Cancel, a Current mailbox / All mailboxes scope bar, suggestions (recent searches, suggested filters and senders from mail already on this device) and tokens for Unread, Flagged, Has attachments, a sender, a date or a From/Subject scope, which replace the chip row. The stacked "This folder · Filters", chip and status bands above results are gone; a single footnote under the results appears only while cached matches wait on the server, an attachment-content scan runs, or a search failed. Recent searches stay on this device (PRIVACY.md). Mac search is unchanged.
### Added

- iOS: the compose paperclip is now a menu like iOS Mail's. It offers Photo Library, Take Photo (only on devices with a camera), Attach File and Scan Documents (only where the document scanner is supported; a scan is attached as one PDF). Photos, camera pictures and scans are processed on the device and nothing is uploaded until you send the message. Brev asks for camera access only when you pick Take Photo or Scan Documents.

- Mac reader attachments behave like Apple Mail: drag a row to Finder, a compose window or another app to copy the file with its original name, double-click a row to open it in its default app, and see the filename and size when you hover. Messages with two or more attachments get a "Save All…" button that saves them into a folder you choose without overwriting existing files.

### Fixed

- Opening a folder no longer fetches its first page of messages twice.
- The reading font in Settings > Appearance > Fonts now also applies to the reader's labels, buttons, and thread headers, not just message text.
- iOS Settings: the Mac-only cache path, the Mac-only import tools, the capability roadmap and the "System accent is available on Mac" note no longer appear, an untranslated "Calculating..." is localized, and settings search no longer offers rows that do not exist on iPhone. "Rules & Organisation" is now "Rules & Organization".
- iOS Appearance: the mail preview text now follows Dynamic Type.
- Accessibility: all 37 built-in themes now meet WCAG contrast for accent, warning and danger text (4.5:1) and for success and info glyphs (3:1). 31 palette colours across 15 themes (Brev Paper, Brev Forest, Nord, Nordic, Gruvbox, Solarized, Catppuccin Latte, One Dark Pro, Blurple Night, Pearl Light, Tender and Tomorrow) were adjusted in lightness only. Outlined buttons use a 3:1 outline, and selected filter chips keep readable text on their accent tint.
- Accessibility: icon buttons, filter chips, status banners and buttons grow with Dynamic Type and keep a 44 pt touch target on iPhone and iPad. A new Reduce Motion helper is available for animations.
- iOS add-account: the email field offers saved Keychain credentials (and the password field fills from Keychain, which matters most when signing in again), Return in Email runs Find settings and then moves to the password, host and port fields use the URL and number keyboards without autocapitalisation or autocorrect, and VoiceOver reads each field's label instead of its placeholder.
- iOS login: a build without a Google client no longer shows developer instructions; it says Google sign-in is unavailable and that a Gmail account can still be added with an app password. Explanations on the page are larger, and a failed sign-in or restore is announced to VoiceOver.
- iOS: a locked Keychain on iPhone or iPad says "Your device is locked" instead of "Mac Keychain is locked". The sign-in-required and sync banners are localized (Norwegian included), the "Sign in again" button is 44 pt and separately focusable for VoiceOver.
- iOS: the share extension is a native sheet. It lists the text, links and files being shared with Cancel and Open Brev in the navigation bar, uses Dynamic Type text styles and system colors, and fills the sheet instead of sitting in a fixed 300 pt card.
- iOS: the Mail widget showed Apple's "please adopt containerBackground" placeholder instead of your mail; it now draws normally and hides sender and subject when the device is locked or content is hidden.
- iOS: the notification content extension scales with Dynamic Type, uses a neutral avatar colour and no longer repeats the sender, subject and body above itself.
- Norwegian: the widget and the share extension are translated; counts read correctly ("I går, 1 melding", "1 filter aktivt", "1 vedlegg"); unsubscribe, remote-content, read-receipt, attachment-action, recipient-source and attachment-status messages are translated. English "1 days before" for a one-day calendar reminder now reads "1 day before".
- iOS compose now behaves like iOS Mail when you close it. Cancel on a draft you have edited asks Delete Draft or Save Draft, and Cancel on an untouched compose or reply just closes it (a reply no longer leaves a stray draft). Swiping the sheet down on an edited draft is blocked and shows the same choice, and Cancel and swipe-down are disabled while a send is counting down. Discard Draft in the ••• menu now asks before deleting.
- iOS compose opens with the keyboard up: New Message focuses To, a reply puts the cursor above the quoted message, and Return moves To, Cc, Bcc, Subject and the body in order.
- iOS compose text follows Dynamic Type. The message body, which previously ignored the system text size and showed a reply's quote in a tiny default font, and the toolbar icons now scale. At the largest accessibility sizes the title yields so Cancel and Send stay on screen.
- iOS Insert Link, Schedule Send and Templates are native sheets with Cancel/Done in the navigation bar. The link field uses the URL keyboard, Schedule Send scrolls on small phones, and templates are searchable with the system search field.
- iOS Google Drive sheets no longer impose a 560 pt minimum width that made them wider than an iPhone screen; they get a navigation bar with Cancel and a scalable icon.
- Reply attribution lines are localized and use your local time ("Den 9. okt. 2026 kl. 10:13 skrev …:") instead of English text in UTC. Signature placement still recognises English lines in older drafts.
- iOS recipient chips read as one VoiceOver element with Remove as an action instead of two stops.
- iOS compose no longer logs "Modifying state during view update" while the body editor is created or its text is replaced.
- iOS: opening a message on iPhone now pushes the reader with the system animation, and swiping from the left edge goes back to the list (the Back button names the mailbox). The list behind it is no longer visible to VoiceOver.
- iOS: the reader has the Apple Mail action bar. Archive (or Delete when the account has no Archive folder), Move, a Reply menu (Reply, Reply All, Forward) and New Message sit along the bottom; previous and next message chevrons sit in the navigation bar. The duplicate bottom ••• menu is gone: the one ••• menu in the navigation bar now holds the message actions, related mail, Original and "Ask AI", for single messages and conversations alike. The conversation header no longer shows the mailbox address, and expanded conversation cards show "to …" like the single-message header.

### Fixed

- iOS message list text and controls follow Dynamic Type up to the accessibility sizes (date headings, status icons, category tabs, bulk actions). VoiceOver no longer reads the avatar initials before the sender, and reads the date as "25 minutes ago" instead of "25m". At accessibility sizes the thread count moves under the sender so names are not cut to "Marte Solh…".
- iOS: archiving, deleting or moving a message from the reader now shows the "Archived/Deleted/Moved" toast with Undo above the bottom bar and announces it to VoiceOver, then shows the next message with a slide, or goes back to the list when none is left. Undo and Dismiss on toasts are 44 pt targets on iPhone.
- iOS: the reader header's sender row and "to …" row are 44 pt tall, and tapping the sender opens their contact card. The quick-reply bar has 44 pt buttons, a Send return key, a themed placeholder, a Dynamic Type send glyph, and VoiceOver announcements for sending, sent and failure. Collapsed conversation cards read sender, date and snippet as one element, the conversation subject is a heading, and the thread animations honour Reduce Motion.
- iOS Mailboxes VoiceOver: counts read as "16 unread", the selected mailbox is marked selected, section titles are headers, and a collapsed account announces its unread count with its state.
- iPad: Reply, Reply All, Forward and New Message open compose as a form sheet over the current window instead of a separate full-window scene, and a relaunch no longer restores a stray compose window. The detached reader and compose windows now follow the app theme and color scheme.


- The attachment count above a message's attachments reads "1 attachment" or "2 attachments" (and "1 vedlegg" in Norwegian) using proper plural rules.

## [0.2.6] - 2026-10-09

### Added

- Settings > Appearance > Fonts picks a font for the sidebar, the message list, and reading (compose uses the reading font), with a "Use One Font Everywhere" shortcut. Your current message font carries over to the list and reader. The Message font row in Mailbox View moved here, and Reset to Defaults now resets fonts too.

### Changed

- iOS: the message reader header now follows Apple Mail. The avatar, a single-line sender name and a short date (time today, weekday this week, day and month this year) share the first row, the "to" line sits beneath, and the subject follows in semibold above a hairline. The sender address and full date moved into the expanded recipient details. Conversation cards use the same name and short date row.
- iOS: the related-conversation bar no longer sits above the reader. "Load related mail", "Retry" and "Include Spam and Trash" moved into the reader's ••• menu, the Original/dark rendering switch moved there too, and a single footnote line reports loading, failed or partial lookups. macOS keeps the existing bar and body toggle.

### Fixed

- iOS: the snooze sheet now looks like a native iOS sheet. It has a navigation bar with Cancel, an inset-grouped list that follows the active Brev theme, quick options that show their wake time (with new "This evening" and "This weekend" options when they apply), and a "Choose date & time…" screen with a graphical calendar and the Snooze button in the navigation bar. The sheet follows the app's dark mode, and the wake time wraps below the title at large text sizes. macOS keeps its existing layout.
- Mac toolbar band and Inbox category bar no longer carry an extra theme-colour layer, so they match the translucent panes beneath them.
- iOS add-account sheet follows the app theme and dark mode instead of rendering the light theme (white background, invisible title). Add now sits in the navigation bar, Test connection appears only with manual server fields, and the provider shortcuts use themed buttons.
- Mac message list does less work on the main thread: pinned-message state no longer re-encodes every loaded message on each list change (about 3 ms to 0.02 ms per change in a 10,000-message folder), the reader finds the selected message without scanning the folder, and sender photos stay visible while rows scroll instead of flashing initials first.
- Mac releases are built with the macOS 26 SDK, so the app uses the current macOS design (toolbar buttons get their glass backgrounds) instead of running in compatibility mode.

## [0.2.5] - 2026-10-08

### Added

- Sidebar account rows show an account icon and collapsed Inbox unread count; mailbox titles show unread counts for the selected Inbox or folder.
- Readers support quick replies with Undo Send and an option to continue in the full composer.

### Changed

- Mac Inbox categories use plain icon-and-label tabs with an underlined selection on one shared blurred surface, so scrolling mail remains visible behind the filters. Reduce Transparency keeps the surface opaque.

### Fixed

- Expanding a quick reply preserves the typed text when the full quoted message loads, and the placeholder names the reply recipient; detached iPad replies preserve the same prefill. Quick reply skips self-authored latest messages, hides when no replyable message exists, and keeps queued sends on the originating account.
- Mac toolbar mailbox titles and unread pills retain their full width instead of truncating.
- IMAP messages now load when the server places the UID after the body
  literal, as Microsoft Exchange can do, while still rejecting data for
  a different UID.
- On iOS, Calendar, Contacts and Tasks now follow the active Brev theme. In dark
  mode they had rendered the light theme over a dark background, leaving event
  titles near-invisible.

## [0.2.4] - 2026-10-08

### Fixed

- Mac mailbox titles and account names sit beside the filter button to save vertical space. Category controls stay on an opaque surface; blur is confined to the top toolbar. All Inboxes and other cross-account views no longer show the last account's name.
- Mac mailbox rows and message content scroll behind the native toolbar up to the window edge, with blur rather than being cut off below it.

## [0.2.3] - 2026-10-08

### Fixed

- Mac installers now include an Applications shortcut for drag-to-install and no longer expose Xcode export logs or plists. Stable and Nightly packaging both verify the mounted installer layout before publication.

## [0.2.2] - 2026-10-07

### Fixed

- Mac auto-update no longer fails with "An error occurred while running the updater": signed builds now carry the sandbox entitlement Sparkle's installer needs. Installs of 0.2.0 or 0.2.1 need one manual download of the next release; updates work from then on.

## [0.2.1] - 2026-10-07

### Added

- Appearance settings have a **Reset to Defaults** button that restores the default themes, accent, window style, text size, density and app icon after confirmation.
- The Mac toolbar has a trailing button to show or hide the AI Sidebar.

### Changed

- Settings groups use rounded grouped surfaces with plain headings, like System Settings.

### Fixed

- The top of the reading pane no longer takes on colours from the selected message; it fades from the theme background instead of blurring the message.
- The inbox category bar is solid, and the message list no longer draws a blur band below the list header.
- Gmail inbox categories (`CATEGORY_UPDATES` and similar), `UNREAD` and `CHAT` no longer appear as sidebar folders or label chips, and `STARRED`/`IMPORTANT` show localized names.

- Signed Release and Nightly builds install a Developer ID provisioning profile for the macOS widget extension, which every signed archive since the widget was added had been missing.

### Changed

- Sparkle update signing uses a new EdDSA key starting with 0.2.0. Installs of 0.1.0 or a September Nightly cannot auto-update to it; install 0.2.0 manually once, and later updates work normally.

### Fixed

- Signed release jobs use a replacement signing environment after the original
  environment stopped assigning runners. Existing release tags can be retried
  through the current workflow without moving the tag.

## [0.2.0] - 2026-10-06

### Fixed

- Calendar and Contacts QA follow-ups: event writes that add attendees
  now set `ORGANIZER` so scheduling servers can send invitations (the
  basic-auth username when it is mailbox-shaped, else the source's
  principal URL); the attendee field rejects non-addresses with an
  inline hint instead of accepting them; sync failures on source rows
  show the readable error text instead of raw enum case names like
  `missingCredential`; RSVP reply badges and confirmation sentences
  localize; and Settings refreshes source rows and cached counts when a
  background sync pass lands while the section is open.
- Norwegian mail and backend strings now localize in every interpolated
  message. The string catalogs carried keys with raw `\(…)` source text, but
  `String(localized:)` looks up the `%@`/`%lld` format key, so 168 entries
  could never match and silently fell back to English. All keys and their
  translations now use the format specifiers the runtime generates.
- Settings and auxiliary macOS windows now share Mail's appearance policy.
  Appearance and Settings section controls adapt to narrow widths and large
  text; theme/icon names wrap, and dismissal/reset controls remain readable.
- Performance exports require a process and run start, exclude unrelated
  test timings, and no longer treat body fetch as visible message opening or
  list reload as launch time. Sparse or missing measurements cannot silently
  pass the budget gate.
- The desktop now starts in Compact list density as ADR-0085 describes. The
  call-site wiring that PR #180 described was missing from its merge, so a
  fresh install still opened Comfortable; every density `@AppStorage` default
  and the settings preview now use `MailboxListDensity.platformDefault`, while
  stored preferences keep winning.
- Unblocking a sender in Settings now updates open message lists immediately;
  the "Blocked sender" indicator disappears without restarting the view.
  Saving the blocklist posts a change notification that lists observe, and
  message rows derive their status glyphs once per render.

### Added

- Appearance separates Theme, macOS System accent, and Custom accent from
  light/dark mode. Quiet theme accents remain the default; saved custom
  colors survive source changes, while effective controls adjust for contrast.
- Sidebar account/app groups and matching neutral management menus reduce
  visual competition without removing favorites, Smart Views, or destinations.

- Desktop Favourites puts All Inboxes and each account inbox above collapsible
  accounts, with editable Drafts/Sent shortcuts and saved order/visibility.
  Compact rows follow desktop sizing; arrow navigation stays in the sidebar
  until Return or Right opens the mailbox.
- Brev Mono Grey is the new default dark theme, with softer charcoal surfaces
  and readable text contrast. Existing saved themes and accents are preserved.
- Appearance now offers Off, Sidebars only, and Full windows transparency,
  with labelled opacity sliders and a preview of Mail/Settings and
  Compose/message windows. Full windows covers all of these surfaces;
  Sidebars only keeps content and auxiliary windows opaque.

- Settings now uses eight task categories plus About & Updates on both
  platforms, with subpages for Writing, mailboxes, privacy, and storage.
  Send safety precedes expandable recipient history; remote-image and avatar
  permissions live in Privacy, browser choice in Reading, and preference sync
  in Sync & Storage. Existing settings and search destinations are preserved.
- iPhone mailbox navigation uses inset Favourites, account, and utility groups,
  aligned counts, and a checkmark-based shortcut editor. Large text wraps
  without icon overlap and keeps the unread/draft count meaning visible.

- iOS mailbox Favourites show All Inboxes and each account inbox first, with
  editable Drafts/Sent shortcuts and saved ordering, visibility, and account
  expansion. Inbox counts use unread mail; Drafts uses the total draft count.

- The nightly release workflow now ships the newest commit with a
  passing Build run (instead of refusing when main's head only has
  cancelled runs), runs at 23:47 UTC to avoid the busiest GitHub
  runner-provisioning window, and a bounded watchdog re-runs failed
  jobs when the macOS runner was never acquired — up to three total
  attempts, never masking genuine build failures.

- Manual runner startup diagnostics compare macOS runner pools and release
  environment access without building or publishing an app.

- Home Screen widgets (ADR-0083): a "Mail" widget in small and medium
  sizes on iOS and macOS shows the unified-inbox unread count — the
  same number as the app badge — plus the three newest senders and
  subjects. Content updates after each sync via a shared
  `WidgetSnapshot.json`; the widget performs no network requests and
  honors Settings → Notifications "Show previews".

- Calendar, Contacts, and Tasks sources now stay fresh on their own:
  sources with sync enabled pick up remote changes on the configured
  fetch interval (the same setting that governs mail), while the app
  is open — no more manual Sync Now to see edits made elsewhere.
  Sync remains strictly opt-in per source.


### Changed

- The desktop message list shows a compact header with the mailbox name and
  account context, matching the iPhone header, instead of leaving the column
  untitled.


### Changed

- Mail toolbar controls show a hover tooltip matching the name VoiceOver
  announces.
- Settings popups share one trailing column, callouts fill their row, pane
  headings stop repeating the tab that names them, and Mailbox View shows
  Reading, Message list, Folders and Browser in a single scroll.
- The macOS composer shows Send as a filled accent button with an obvious
  disabled state.
- Appearance is resolved once at the app root, so settings, account setup,
  PIM covers and compose inherit the same theme.
- The desktop message list has a compact header with the mailbox and account
  context.
- Message rows mark unread with a thin leading bar, keep status glyphs beside
  the subject, and close with a hairline separator.
- Favourites start with All Inboxes only (account inboxes remain available in
  the editor) and the Smart Views header uses the same text action as
  Favourites.
- macOS starts with the Compact list density instead of Comfortable
  (ADR-0085); an existing choice still wins.
- The reader's toolbar actions sit with the search field at the trailing edge
  of the window.


### Fixed

- Settings → Folder Sync now resolves the mailbox Mail is effectively showing
  when the mailbox list is open, instead of an empty "Choose mailbox" scope
  with no folders. An explicit mailbox selection still wins; the zero-account
  empty state is unchanged.
- Mail status banners, error messages, and empty states now follow the app
  language: refresh/load/search failures, message and folder actions, and the
  "no messages" states for search, filters, smart views, and empty folders
  resolve through the BrevMail String Catalog instead of hardcoded English.
- Gmail delta sync no longer aborts when a changed message was permanently
  deleted server-side. A missing message detail removes the local copy instead
  of failing the whole sync with an HTTP 404 error and stalling new mail.

- Fixed an immediate iPhone launch crash caused by mailbox view construction
  exhausting the main-thread stack in Release builds.

- Transparent Mail and Settings sidebars are no longer covered by opaque root
  backgrounds. Window opacity reaches 100%; the desktop's inactive message-card
  opacity control has been removed from its flat reader layout.

- Compact desktop sizing preserves native toolbar button proportions while
  keeping sidebar, message-list and reader content at the selected density.

- Desktop Settings responds to arrow keys when its sidebar has keyboard focus,
  and search results can be activated across the full row.

- Desktop Appearance now controls shared text size and interface density,
  including sidebars, mail views, settings, and auxiliary editors. Existing
  size/density preferences are preserved; Settings search routes to Appearance.

- iPhone and iPad mailbox rows remove excess outer padding, retaining
  44-point touch targets while showing more folders on screen.
- iPhone message rows, inline replies, and conversation identity now scale
  coherently with Dynamic Type and stack at accessibility sizes. Sender
  addresses remain readable at ordinary phone widths.
- Rich message bodies recalculate their height when a reader is resized,
  preserving the final lines without reopening the message.
- Invalid To, Cc, or Bcc recipients prevent sending and display a visible
  correction message; unfinished drafts can still be saved.
- Search keeps mailbox scope visible and groups secondary controls in a
  Filters menu. Unverified result coverage includes an explanation and Retry.
- Mail search controls, message counts, and compose feedback use Norwegian
  translations; elapsed message ages use consistent positive durations.

- Standard mailbox names — Inbox, Sent, Drafts, Trash, Spam, Archive,
  Snoozed, Scheduled, Flagged, and All Mail — now follow the app language
  instead of always showing English, so a Norwegian interface shows
  Innboks, Sendt, Utkast, Søppel, Søppelpost, Arkiver, Utsatt, Planlagt,
  Flagget, and All e-post. The message-list header uses the same name as
  the mailbox sidebar instead of the raw server folder name.

- Google Drive Picker configuration now reaches both app bundles and the local,
  nightly, and release builds. Local configuration reports presence only and
  passes the API key through a protected temporary xcconfig.

- The reader's related-conversation bar no longer overflows at
  accessibility Dynamic Type sizes: its Retry / Load / Spam-and-Trash
  chips now stack full-width beneath the status message instead of
  squeezing into hyphenated columns.

- The top status banner on iPhone — including the sign-in-required
  banner — now presents as an inset rounded card below the navigation
  bar instead of a full-width band flush against it.

- The re-authentication sheet titles itself "Sign in again" when the
  account re-authenticates via OAuth (Google or Microsoft) instead of
  the password-centric "Update mail password".

- Fixed a build blocker introduced by the Norwegian localization import:
  Xcode 27's string-symbol generation rejected ~100 colliding catalog
  keys (case/punctuation variants like `Block Sender`/`Block Sender…`,
  reserved `Type`, un-nameable `?`). Keys were de-duplicated behind
  explicit lookup keys with identical English text, so nothing visible
  changed — builds now succeed on both older and newer toolchains.

- Stable release builds now receive the configured Microsoft OAuth client ID
  during project generation and archiving, enabling the existing Outlook
  IMAP/SMTP sign-in option when the repository secret is set.

- A rejected mailbox credential now offers "Sign in again" in the
  mailbox sync banner instead of a Retry that instantly re-fails —
  pressing it opens the pre-filled "Reconnect your mailbox" flow on
  both macOS and iOS. Previously the banner reported a generic sync
  problem for authentication failures.

- A native Gmail account whose sign-in is rejected now repairs through
  Google sign-in ("Sign in with Google again") instead of the IMAP
  password sheet, which could never fix an OAuth grant. The mailbox sync
  banner's "Sign in again" action takes the same route on both platforms;
  other accounts keep the pre-filled reconnect flow.

- iPhone: a sync warning no longer covers the mailbox navigation bar —
  the status rail now renders inside each column below its nav bar
  instead of over the split view, restoring VoiceOver access to the
  back button, mailbox title, filter and refresh controls.

- Compose accessibility: the To/Cc/Bcc fields announce their field name
  (not just the placeholder) and the message body editor reports
  "Message body" to VoiceOver.

- iOS Google sign-in now carries the extra scopes a feature asks for
  (Calendar, Contacts, Tasks), so enabling a Google PIM feature no
  longer bounces back with "Google did not grant the requested
  access." The macOS authorize URL already included them; the iOS
  arm dropped them.

- Calendar & Contacts settings: "Reconnect…" on a Google source now
  re-runs Google authorization instead of opening the DAV credential
  form (which could never fix an OAuth failure). The row reads
  "Re-authorize with Google…".

- A Google source failing because the sign-in project lacks the
  Calendar/People/Tasks API now says so — "not enabled for Brev's
  sign-in project" — instead of telling you to reconnect when
  reconnecting cannot fix it.

- iPhone PIM covers (Calendar / Contacts / Tasks opened from Mailboxes →
  More) no longer lay out wider than the screen in portrait — the macOS
  window minimum no longer applies on iOS, so row text and the Done
  button stay on-screen.

- macOS Calendar / Contacts / Tasks windows now pick up a DAV source
  connected while the window is open — previously they stayed on
  "No sources connected" until closed and reopened.

- iPhone landscape reader: the "Back to messages" button is tappable
  again — the floating action bar now moves into the top bar in
  compact-height (its hit region covered the back control on iOS 26+).

- Removing the last account no longer leaves a dangling record that
  raises a permanent "Account couldn't be restored" alert and an
  "incomplete settings" banner on the next launch. Demo/preview
  accounts are now session-scoped (never written to the account store),
  and restore silently purges any stale preview record.

- Add mail account sheet: a failed connect now shows its error inline
  above the action buttons instead of only on the LoginView behind the
  sheet (the scrollable status section was gated on discovery and below
  the fold on iPhone).

- iPhone/iPadOS message lists now reserve real bottom space for the
  floating toolbar pill, so the last row is never born underneath it.
- The reader no longer flashes an empty beat while a body loads — a
  text skeleton fills the space instead; messages that truly have no
  body say so plainly.
- Sign-in: the Google-not-configured caption no longer stacks under an
  error banner — the error takes priority.

- macOS toolbar: the search-scope picker is now a compact menu instead
  of heavy segmented chips.
- macOS composer: Send is a text accent action in the chrome row (was a
  filled capsule), matching iOS; the From row label aligns with the
  field gutter.
- Add DAV Source / Reconnect sheets show a Username field labelled
  "Username (usually your email address)" on both platforms.

- Stub-DAV seed data now uses floating local times so the demo events
  and tasks land at sensible morning hours in the reader's own
  timezone instead of drifting with UTC offsets.

- iOS: the mailbox search field moved to a floating glass capsule above
  the bottom bar — the same bottom-search idiom iOS Mail uses — instead
  of a bordered band at the top of the list. The capsule rides up with
  the keyboard and renders Liquid Glass where the translucency
  preference enables it.




- Add DAV Source / Reconnect sheets now show server-side failures
  (rejected credentials, TLS errors, unreachable host) as an inline
  callout after Connect is tapped — previously they only surfaced in the
  section callout behind the sheet, which is unreachable on iOS.
- DAV source connect/reconnect validation now bounds each request at
  15 s, so a dead endpoint or stalled TLS handshake surfaces an error
  callout promptly instead of ~30 s. Steady-state DAV sync keeps the
  previous request timeout.


- Onboarding no longer flips to "Reconnect your mailbox" after a failed
  first-time account add — the repair title and subtitle now appear only
  when a stored account actually awaits re-authentication. The error
  callout itself still describes the failure.



- Onboarding: a build generated without a Google OAuth client ID now
  explains that Google sign-in isn't configured and points at adding a
  mail account, instead of silently omitting the Google row.

- DAV setup: a credentials rejection that arrives through
  URLSession's authentication-challenge path (401/407 carrying
  `WWW-Authenticate`) now surfaces "The server rejected these
  credentials…" instead of the misleading "could not be reached" copy.- IMAP: `SELECT` no longer appends `(CONDSTORE)` to servers that don't
  advertise the capability — those servers (e.g. mailo.com) rejected the
  command outright, so no mailbox could be opened on them.
- SMTP: accounts on servers that advertise only `AUTH LOGIN` now
  authenticate and send; `AUTH PLAIN` is still preferred when offered.
- iPhone composer: the To field no longer commits partial addresses —
  iOS autocorrect/autocapitalise appended a space mid-typing and the
  space separator committed a bogus chip ("He"). Space now commits only
  once the text already looks like an email address; the field also
  uses the email keyboard with autocorrection off.
- iPhone composer: Cc/Bcc stay pinned to the first line of the To row
  and the suggestion list spans the full field width underneath.
- Event, contact, and task detail panes explain hidden Edit/Delete:
  a read-only DAV collection says so, and a source without "Allow
  editing" points at Settings — previously the panes silently showed
  no actions.
- iPhone/iPad composer polish: the header now follows Apple Mail — a
  centred title and Send rendered as accent text instead of a heavy
  capsule, and the From row sits above Subject instead of below it. The
  keyboard utility bar gains a dedicated Format (Aa) menu, and the From
  row drops the redundant person icon.
- macOS reader re-measures the message body after the window or pane
  narrows, so text wraps at ~700 pt instead of clipping mid-line.

- Contacts and Tasks editing: retrying a change after "…changed on the
  server" now lands — the write re-reads the synced record's href/etag
  instead of replaying the stale `If-Match` the editor captured. Same
  fix as the calendar write path; deletes re-resolve the same way.
- Event, contact, and task editors: a failed save (e.g. "changed
  on the server") now shows the error callout at the top of the form
  instead of below the fold — conflicts are visible without scrolling.- iPhone thread view opens with the latest (or first unread) message
  expanded instead of every message collapsed.
- Calendar editing: retrying an event edit after "This event changed on
  the server" now actually lands — the write re-reads the synced
  record's href/etag instead of replaying the stale `If-Match` the
  editor captured at open time, which 412'd on every retry. Deletes
  re-resolve the same way.
- Add Account: the whole "Advanced setup" row toggles, and Manual
  IMAP/SMTP shows the server form instead of a dead-end warning; the iOS
  sheet gains a navigation title and Cancel.
- Settings → Calendar & Contacts labels the per-source toggles
  ("Background sync", "Allow editing") and stops truncating collection
  names on iPhone.
- macOS Window menu gains "Message Viewer" (⌘0), which also reopens the
  main viewer after the last window is closed.
- iOS: Calendar, Contacts, Tasks and Settings are now real in-scroll
  sidebar rows under a "More" section at the foot of the mailbox tree
  instead of floating pill chips that overlapped the last mailbox rows.
- macOS compose: To/Cc/Bcc labels now share one fixed-width, right-aligned
  gutter with From/Subject, and reply quotes render an accent bar beside
  the muted quoted text instead of only raw `>` prefixes.
- Settings: the "Applies to all mailboxes" note now sits under the pane
  subtitle instead of floating as an orphan banner above the section title.
- macOS search options now use system segmented controls for search
  location, folder scope, and field scope instead of custom capsule
  chips.
- iPad calendar now opens with the agenda column visible and shows a
  single empty state instead of stacking "No events" beside "No event
  selected".
- Calendar, Contacts, and Tasks lists now use the same neutral
  selection fill as the mail list instead of the system accent
  highlight.
- macOS Tasks window now opens at a sensible default size instead of a
  minimal window with toolbar overflow.
- Calendar month view gains grid lines, a semibold weekday header,
  and event chips tinted by their calendar colour.
- iPhone Settings → Accounts: per-mailbox rows give the name and email
  the full width and move the enable switch and default control to a
  second line; "Add account" is a plain accent row instead of a boxed
  button.
- macOS message list: expanded thread children keep their unread dot in
  the parent's dot column while the child avatar and text stay indented.
- iPhone mailboxes root shows a text "Inbox ›" back button, and the
  inbox's last row now scrolls fully clear of the floating bottom bar.
- Sidebar folder rows now keep parent and leaf glyphs in one flush-left
  column, with trailing disclosure controls and a larger macOS hit target.
- DAV source connection now uses a native grouped form with platform-appropriate
  pickers, field chrome, and inline validation after input.
- Message-list rows now use a compact Apple Mail-style leading order:
  selection control, unread indicator, avatar, then message content.
- macOS: the pane holding keyboard focus now owns the selection tint —
  the selected row in the unfocused column demotes to the quieter
  background fill and a dimmed indicator (the Apple Mail cue that
  replaces the drawn focus ring removed earlier), including expanded
  inline thread children.
- Sent and saved-draft copies no longer show raw markup: the mock backend
  now stores the draft's `htmlBody` as the `text/html` body plus a stripped
  `text/plain` rendering (matching real multipart/alternative messages), and
  the outgoing `text/plain` alternative part unescapes HTML entities and
  keeps line breaks instead of concatenating markup.
- Editing or deleting a synced calendar event, contact, or task now
  targets the resource's stored href instead of re-deriving
  `{uid}.ics/.vcf` — a server-side rename (or a server that never used
  the uid-filename convention) no longer leaves the item permanently
  unwritable with 412 conflicts. Sync also drops a stale cached copy
  when an incoming item shares its UID under a different href.
- Saving a mail profile immediately reconciles navigation with its new
  membership, including when the selected mailbox is removed from the profile.

### Performance

- The first rich-HTML message open of a session no longer pays the
  WebKit process spawn and remote-content rule-list compile on the open
  path: a hidden renderer is pre-warmed during the background startup
  phase (skipped when bodies render as plain text).
- Mail root view no longer re-decodes the VIP sender list and custom
  mail profiles from persisted JSON on every SwiftUI update pass; both
  are decoded once and refreshed when the stored values change.
- Gmail sync, ICS parsing, meeting-time suggestions, and CalDAV
  freebusy requests now reuse cached date formatters instead of
  constructing one per record.

### Export fixes

- Message exports with the same subject keep independent temporary files.
  Long Unicode subjects now produce bounded filenames, and iOS export failures
  use the package localization catalog.

### Added

- App Intents / Shortcuts: "Check Mail" (foregrounds Brev and refreshes —
  also when the app was already active, via an explicit handoff request)
  and "New Message" (opens the composer with optional To / Subject /
  Body) on both macOS and iOS, exposed to Shortcuts and Siri phrases.
- `brev://compose?to=…&subject=…&body=…` accepts direct fields
  (attachments remain confined to the share handoff), and a bare
  `brev://compose` opens a blank composer.

- Norwegian Bokmål (`nb`) — Brev's first non-English locale (ADR-0058
  amendment). All shipped string catalogs carry `nb` translations
  (BrevMail, BrevSettings, BrevBackend, BrevDesign, BrevCalendar,
  BrevGmail, BrevAI, and both apps' Localizable + InfoPlist strings);
  terminology follows Apple Mail's Norwegian conventions.

- iOS: the on-device store (Realm files, attachments, cached bodies)
  is now marked `NSFileProtectionCompleteUntilFirstUserAuthentication`
  at launch — its contents are encrypted at rest and become readable
  only after the device has been unlocked once since boot (ADR-0082
  Layer A). macOS is unchanged (FileVault already covers it).


- The unified inbox and saved-search lists now have full keyboard
  navigation on macOS: arrow keys move the selection through the merged
  timeline (expanded threads included), Return activates the selected row,
  and the sidebar hand-off moves the keyboard session to the list.
- Calendar/Contacts source foundation (ADR-0072): provider-neutral source
  records, a serial lifecycle coordinator covering connect / reconnect /
  sync opt-in / removal, and CalDAV/CardDAV setup validation (manual
  endpoints and RFC 6764 discovery with HTTPS enforcement and
  credential-safe redirect handling). Sync scheduling lands in a later
  slice.
- Settings Calendar & Contacts source management (ADR-0072): connect
  CalDAV/CardDAV sources with discovery or manual endpoints, see each
  source's shared status, opt into background sync per source, reconnect
  credentials, and remove sources with an explicit keep-or-delete cache
  choice. Unsent source drafts are always deleted on removal; provider
  data is never touched.
- Google Calendar/Contacts enablement (ADR-0072): each Google mail account
  in Settings → Calendar & Contacts can enable Calendar or Contacts through
  a fresh Google authorization that adds the feature's read-only scope. The
  new grant is installed only when it covers mail plus the requested scopes
  for the same account; declining changes nothing. Sync itself is not
  scheduled yet.
- Linked sources on account removal (ADR-0072): removing a mail account
  now lists its linked Calendar/Contacts sources and removes them with an
  explicit keep-or-delete cache choice, so no source is silently orphaned.
  Unsent source drafts are always deleted; provider data is never touched.
- Calendar/Contacts collection discovery (ADR-0072): connected sources now
  list their calendars or address books/contact groups in Settings —
  CalDAV/CardDAV via home-set PROPFIND, Google via the account's shared
  grant. Each collection can be shown or hidden; the choice survives
  refreshes, and a failed refresh never blanks the cached list.
- Calendar event sync (ADR-0072): "Sync Now" on a calendar source (or
  enabling its sync) reads events from the visible calendars into a local
  cache — Google via paged `events.list` with sync-token incremental
  passes and full-resync recovery, CalDAV via RFC 6578
  `sync-collection` or a bounded ETag-diff fallback. Hidden calendars
  are skipped, a failed collection keeps its last snapshot, and each
  event keeps the provider's original payload for round-trip fidelity.
  Browsing views land in a later slice.
- Contact sync (ADR-0072): "Sync Now" on a contacts source (or enabling
  its sync) reads contacts into a local cache — Google via paged
  `people.connections.list` with sync-token incremental passes and
  full-resync recovery, CardDAV via RFC 6578 `sync-collection` or an
  ETag-diff fallback. Hidden address books are skipped, a failed
  collection keeps its last snapshot, photo URLs stay unfetched
  references, and each contact keeps the provider's original payload for
  round-trip fidelity. Browsing views land in a later slice.
- Task sync (ADR-0072): a Tasks source kind joins Calendar & Contacts —
  Google accounts can enable Tasks with the `tasks.readonly` scope, and
  CalDAV sources can be connected as task sources where only
  VTODO-capable collections are listed. "Sync Now" reads tasks into a
  local cache — Google via paged `tasks.list` with `updatedMin`
  incremental passes and full-resync recovery, CalDAV via RFC 6578
  `sync-collection` or a VTODO-filtered ETag-diff fallback. Task sync
  is read-only; browsing lands in a later slice.
- Task writes (ADR-0072 #12): the Editing opt-in on tasks sources
  unlocks create, edit, complete, reorder/reparent, move, and delete —
  Google via `tasks.insert`/`patch`/`delete`/`move` after
  re-authorizing the `tasks` scope, CalDAV via VTODO `PUT`/`DELETE`
  with ETag preconditions. Cross-list moves are a delete+create on both
  providers.
- Tasks browsing and authoring (ADR-0072 #12): a Tasks surface on macOS
  (Window menu) and iOS (sidebar footer) lists synced tasks grouped by
  list with a completed toggle, local search, staleness banners, and a
  detail pane with Copy Link. On writable sources the surface offers
  New/Edit/Delete plus per-row completion; Create Task from a message
  can now write straight into a provider task list instead of only
  Apple Reminders or the share sheet.
- Google Drive attachments (#14): on Gmail API accounts, compose gains
  an Attach from Google Drive action and the reader gains Save to
  Google Drive. Both sit behind a one-time opt-in that re-authorizes
  the account with the narrow `drive.file` scope — Brev can only
  reach files you pick in Google's own chooser and files it created.
  Picked files can attach as bytes (Workspace files export to PDF,
  Office, or CSV) or as a link; saving uploads to a picked folder with
  a rename-or-replace choice on name clashes, with live upload progress
  and a working cancel. The event editor can also attach a picked
  Drive file to a calendar event as a link — providers store the URL,
  never the bytes — and event attachments round-trip through CalDAV
  (`ATTACH;VALUE=URI`) and Google Calendar (`attachments[]`).
- iOS/macOS parity (#79): the iOS reader and thread cards can now Save
  As a message to an .eml file through the share sheet, matching the
  macOS overflow-menu action, and iPad hardware-keyboard users get a
  Help → Keyboard Shortcuts command that opens the same reference the
  macOS window shows.
- Calendar browsing (ADR-0072): a Calendar surface on macOS (Window
  menu) and iOS (sidebar footer) shows synced events in a day-grouped
  agenda with per-calendar colors, cancelled-event strikethrough, and a
  read-only detail covering time zone, recurrence, location, join link,
  organizer, attendees with RSVP state, reminders, and notes. Search
  runs against the local cache only; hidden calendars stay hidden, a
  failed source keeps its cached events with a staleness banner, and
  browsing never contacts a provider. Day/week/month grid views land in
  a later slice.
 - Contacts browsing (ADR-0072): a Contacts surface on macOS (Window
   menu) and iOS (sidebar footer) shows synced contacts in an
   alphabetically sectioned list with monogram avatars, a group filter,
   and a read-only detail covering labeled emails (mailto: links),
   phones, addresses, notes, and group memberships. Search runs against
   the local cache only; hidden address books and groups stay hidden, a
   failed source keeps its cached contacts with a staleness banner, and
   browsing never contacts a provider. Contact editing lands with #9.
 - Calendar day/week/month grids (ADR-0072): the Calendar surface gains a
   layout picker — agenda, day, week, and month — sharing one selection
   and date anchor with previous/today/next navigation. Day and week
   render hour lanes with overlapping events split side by side and an
   all-day strip on top; the month grid shows up to three chips per day
   with a "+N more" overflow, and tapping a day opens it in the day
  layout. Multi-day and all-day events cover every day they span.
- Calendar editing opt-in and write pipeline (ADR-0072): calendar
  sources gain an Editing toggle in Settings → Calendar & Contacts.
  Google sources re-authorize with the calendar.events scope before the
  capability flips; CalDAV sources opt in locally. Behind it, a
  provider-neutral write service creates, updates, and deletes events
  through Google Calendar or CalDAV with ETag/If-Match conflict
  preconditions, and the local cache updates in place. The editor UI
  lands in the next slice.
- Calendar event editor (ADR-0072): on sources with Editing enabled,
  the Calendar surface gains a New Event button and per-event Edit and
  Delete actions. The editor covers title, all-day, times and time
  zone, repeating rules, the target calendar (moving an event between
  calendars is supported), location, attendees, reminders, and notes.
  Changes to repeating events can apply to the whole series or start a
  new series from that date; Google notifies invitees on save or
  delete.
- Contact editing opt-in and write pipeline (ADR-0072): contacts
  sources gain the same Editing toggle — Google re-authorizes with the
  contacts scope, CardDAV opts in locally. Behind it, a
  provider-neutral write service creates, updates, and deletes
  contacts through Google People or CardDAV with etag/If-Match
  conflict preconditions; CardDAV updates merge into the stored vCard
  so unknown fields survive, and Google updates are masked to the
  fields Brev owns. The contact editor UI lands in the next slice.
- Contact editor (ADR-0072): on sources with Editing enabled, the
  Contacts surface gains a New Contact button and per-contact Edit and
  Delete actions. The editor covers names, nickname, organization and
  title, labeled emails/phones/addresses, group membership (Google
  contact groups as toggles, CardDAV categories as text), the target
  address book (moving a CardDAV contact between books is supported),
  and notes. Delete asks for confirmation and names the provider
  impact; unknown provider fields are preserved on every edit.
- Contact photos, dates, and URLs (ADR-0072, #9): the editor can set,
  replace, or remove a contact photo on both platforms — CardDAV
  encodes it inside the vCard, Google uploads through the dedicated
  contact-photo endpoints — and edits labeled dates (birthday,
  anniversary, custom; year optional) and URLs through both writers.
  The detail pane shows them all, and synced provider values survive
  edits they are not part of.
- Review-first duplicate suggestions (ADR-0072, #9): the contact
  detail pane lists Possible Duplicates — contacts sharing an email,
  phone, or name — with a Review action that opens the candidate.
  Suggestions never merge or modify any record.
- Create Event from Message (ADR-0072, #10): the message action now
  opens the shared calendar editor — subject, attendees, received
  timestamp, and a Brev deep link pre-filled — with the writable
  calendar picker when the session has an editable calendar source.
  Sessions without one keep the previous Apple Calendar sheet.
- Contact actions from mail (ADR-0072, #10): the sender panel can open
  the shared contact card for a known sender — with Edit and Delete on
  writable sources — or add an unknown sender through the shared
  contact editor. Compose autocomplete now searches every synced
  contacts source and labels each suggestion with its source.
- Invite RSVP reconciliation (ADR-0072, #10): answering a calendar
  invite now also updates the matching synced event's attendee state
  on writable calendars. The confirmation states the mail result and
  the calendar result separately — reply-only, read-only, unmatched,
  and failed updates are each called out.
- Event and contact deep links (ADR-0072, #10): brev://event and
  brev://contact links reopen the synced item in the Calendar or
  Contacts surface on macOS and iOS — Copy Link on each detail pane,
  Open in Calendar on synced invites, Open in Contacts on the sender
  contact card. A link whose record left the cache fails safe with an
  inline notice instead of landing on an unrelated item.
- Participant contact actions (ADR-0072, #10): recipient chips in the
  message reader open the shared contact card — or the shared editor
  pre-filled when the participant is not in any synced contacts
  source — with the same provenance and capability gating as the
  sender panel.
- Google Meet conferences (ADR-0072, #13): synced conferences render
  in the event detail with name, status, a join button, and tappable
  dial-in numbers. On a Google target the editor offers "Add Google
  Meet video call," which requests a new conference on save and keeps
  the pending state until Google fills in the entry points; edits and
  moves never lose an existing conference, and CalDAV events carry
  synced conferences through CONFERENCE properties.
- Conversation metadata foundation: source-owned members, explicit cached coverage,
  conservative RFC reply-link resolution and indexed Gmail cached-thread lookup.
  This prepares cross-folder reading; reader integration and related-mail loading
  are still pending. Gmail's cache migration preserves existing mail and scheduled
  drafts. The IMAP cache also indexes existing reply identifiers across folders,
  with explicit partial coverage when traversal reaches its bounds.
- Cross-folder conversations: the reader now shows related messages from other
  folders (including Sent and Archive) using cached metadata, with an explicit
  "Load related mail" action that asks the provider for related headers across
  all eligible folders in the account. A per-mailbox "Automatically load related
  mail" preference in Settings › Folder Sync can enable the same metadata-only
  lookup on conversation open; it defaults off, fetches no bodies or
  attachments, and never marks mail read.
- Optional background mail on macOS: keep checking mail with no window open,
  see status in the menu bar, and open Brev at login (Settings ›
  Notifications; off by default).
- Back up and restore Brev settings and account setup from Settings ›
  Import / Export, on macOS and iOS. Backups never include passwords or
  tokens; restored accounts ask you to sign in. Backups can now include
  local folders as `mail/*.mbox` payloads (on by default when local
  folders exist).
- Durable local folders ("On My Mac" / "On My iPhone") keep mail on this
  device outside every cache — nothing is evicted, uploaded, or removed
  until you delete a folder. On macOS and iOS, create folders from the
  sidebar and use Copy/Move to Local Folder on any message. Local folders
  are searchable and browsable like any account. MBOX/Maildir import into
  a local folder remains macOS-only for now.
- Optional attachment-content indexing per account (Settings › Folder Sync ›
  "Search inside attachments"): Brev extracts text locally from attachments
  already cached on this device — nothing is downloaded for indexing — so
  message search can match attachment text and label the hit with "Found in
  <name>". Turning the toggle off deletes the account's attachment index;
  Mail Storage shows its size with Rebuild/Remove actions.
- Brev Nightly: a separate pre-release app (`Brev Nightly.app`,
  `eu.brevmail.brev.nightly`) with its own app icon, preferences, and
  Sparkle feed. Update feeds are now hosted on GitHub Pages with DMGs on
  GitHub Releases; Settings › Updates shows the installed release ring and
  links to the other ring's download.

### Changed

- Privacy & Security and Calendar & Contacts now lead with the controls
  people change: the S/MIME key-material list, draft editor, and destructive
  actions sit behind "Manage key material", the import/export toggles behind
  "Advanced", and the calendar, contact, and task capability lists behind
  "Capabilities and roadmap". Settings search still reaches every relocated
  control and opens its disclosure; persisted values are unchanged.
- The Calendar, Contacts, and Tasks status in the README now matches shipped
  scope: browsing and authoring on connected Google and DAV sources, with
  scoped calendar/contact results inside mail search still roadmap.

- Folder rows in the mailbox sidebar align flush under the section headers
  (a narrower depth indent on both platforms), and a new Settings →
  Mailbox View → Folders → "Sidebar icons" toggle hides the leading
  icons for a denser, text-only rail.
- Settings section rows align flush under their group headers on macOS and
  honor the same "Sidebar icons" toggle on both platforms; on iOS,
  section rows are tappable again (a competing gesture that suppressed
  navigation was dropped).
- The AI sidebar's sender scope chip shows the address's local part
  (e.g. `marte.solheim`) instead of a truncated full address; the
  complete address stays on the accessibility label. Disabled scope
  chips now explain what unlocks them, and Command-Return sends the
  chat question (Return still inserts a newline).
- Desktop sidebar uses compact account headings, aligned top-level folders,
  regular-weight labels, quieter counts and a single rounded selection fill.
  A compact scope menu sits above All Inboxes on Mac and in the navigation
  bar on iPhone; custom profiles keep their names. Smart Views uses a quiet
  section heading with one menu for create/manage actions.
- Reader headers group secondary conversation controls into one menu, with
  larger message controls on iOS. Message bodies follow iOS Dynamic Type,
  and built-in themes use more legible secondary text colors.
- Mail toolbars emphasize the primary actions. Desktop columns start with a
  narrower sidebar and wider message list, while narrow rows keep sender and
  date readable. The iPhone inbox shows account context and groups its status
  with Compose at the bottom.
- Compose puts attachments and Send first, shows the compose mode on iPhone,
  and groups formatting and delivery options in secondary menus. Account
  settings show the fetch-interval explanation once.

- The Beta update channel is retired in favour of the Stable/Nightly
  release rings (ADR-0080). The Stable/Beta picker is gone — the ring is
  fixed per build — and update checks moved from `updates.brevmail.eu` to
  `henrikogaard.github.io` / `github.com`.
- Signed releases are now automated: pushing a `vX.Y.Z` tag builds, signs,
  notarizes, and publishes a Stable release, and a Nightly build ships from
  `main` each night (00:30 UTC) when main has moved (ADR-0080).

- Mail import now defaults to a new local folder named after the imported
  file; provider folder destinations remain available in the destination step.
- Related-mail auto-loading is now set per mailbox under Settings › Folder Sync;
  Smart Views has its own sidebar icon.
- Performance: message lists and unified inbox no longer rescan every header
  per render pass (blocked senders, follow-ups, snooze/done state, last-week
  counts, and search chips are indexed once per change); expanding a long
  thread shares a bounded pool of renderers and fetches instead of one
  WebKit view and parallel fetch per card; Gmail refresh diffs lightweight
  message summaries instead of decoding the whole table twice; local search
  skips redundant index joins and rewrites; and launch does less blocking
  work (local search index opens on first use, the key-material migration
  runs once, and several settings payloads decode once instead of per
  evaluation).
- Automatic mail fetching now backs off after consecutive failures instead
  of polling a stuck account at full rate.
- Cross-platform consistency: the iOS reader now exposes the same
  capability-gated action menu as the message list (Reply All, Mark
  Read/Unread, Move To, Snooze, Done, Block Sender, Print, Export PDF),
  thread cards offer the same menu per message, and iPad can open a
  detached reader window from list context menus. Sheets no longer carry
  macOS minimum sizes on iOS, icon buttons meet the 44 pt touch target,
  iPad hardware keyboards get ⌘⌥Z mail undo without replacing native text Undo/Redo, action labels share one
  canonical wording, and shared `BrevIconButton`/quiet-surface/chip
  components replace hand-rolled copies.

### Fixed

- Keep the Create Folder field visible in short folder destination sheets.
- Preserve supplied plain-text paragraphs while attributed HTML import is pending
  or fails.
- Stop the iPhone conversation reader from repeatedly invalidating its command
  environment and remaining stuck at Loading message; a cancelled body-load
  permit waiter no longer suspends forever, and the load timeout now also
  bounds the permit queue wait.
- Keep compose recipient fields within the available width and allow the form
  to scroll at accessibility text sizes while Close, Send and More stay visible.
- Simplify the desktop compose toolbar by grouping duplicate secondary actions
  in its menu and giving Send a visible label.

- Keep the iPhone conversation account address secondary at accessibility text
  sizes and label the compact message-loading indicator.

- Align iOS account headers with top-level mailbox folders; keep disclosure
  arrows at the trailing edge and indentation only for nested folders.

- iOS compose overflow retains registered plug-in contributions, and opening
  a unified-inbox message in another window preserves the original selection.

- Keep Offline runs in detached readers without opening extra mailbox windows; busy readers disable Reply and Forward.

- Cancelling permanent Delete preserves the conversation; confirmed deletion retains its source and folder.

- iPad shortcut help no longer advertises the macOS-only Settings shortcut.

- Detached-reader controls and thread-summary Retry use 44-point touch targets on iOS.

- Reader actions reserve space for snooze/delete/block confirmations and reject Block Sender while the mailbox is busy.

- macOS detached readers stay open when their mailbox cannot accept an action or present another dialog.

- Offline detached readers resolve exact cached folder membership even when the folder catalog is unavailable.

- Cancelling Block Sender preserves the current conversation; folder activation waits for confirmation.

- Reader presentation actions preserve the current conversation and remain available during transient folder-load errors.

- Detached readers preserve their originating folder, including Gmail labels; cross-folder actions activate the correct mutation context.

- Native Gmail detached readers look up cached messages by ID without decoding whole folders.

- iPad detached reader commands reach their mailbox even when Settings is open in another scene.

- Unified Inbox reader navigation applies the same category, mailbox and saved
  search filters as the list when reconciling Snooze, Done and Undo.

- Detached readers can resolve native Gmail headers through the cache-only
  backend contract. Removed accounts no longer fall back to another account.
- iPhone template, signature and local-rule rows keep their text and primary controls
  visible, with reorder and Delete actions in an accessible overflow menu.

- TestFlight/App Store Release builds now ignore demo-mailbox requests even if
  a future app integration accidentally injects one; CI compiles and tests this
  path under Release optimization.
- iOS: the account-restore error alert now also appears when every account
  fails to restore, and its "Open Settings" action is reachable from the
  login screen, so accounts no longer vanish silently behind the login page.
- iOS: notifications that offer a quick reply now also show the rich
  sender/subject/snippet preview.
- iOS: sharing very large text into Brev now explains that the text was left
  out (with any links and attachments still included) instead of silently
  failing to open the app.
- iOS: the app's privacy manifest now declares its UserDefaults required-reason
  API usage, preventing App Store Connect ITMS-91053 warnings.

- Nightly release archives now receive the configured Google OAuth values, so
  scheduled and manually dispatched builds can pass the archive preflight.

- Nightly release planning now scopes its GitHub Actions Build lookup
  explicitly, allowing the no-checkout gate to run on scheduled builds.

- Gmail search now publishes results page by page without the former 5,000-result
  cap. Cached-only searches work disconnected and respect secondary labels.
  Auto search previews one bounded cache page before contacting Gmail, while
  offline fallback walks all cache pages.
- Gmail custom-label filters use stable IDs, negative read/star/attachment filters
  are preserved, and All Mail excludes Spam/Trash consistently. Cancellation,
  retired-account responses, repeated cursors and later-page errors cannot report
  successful completion; authentication and retry errors retain their types.

- IMAP search shows cached matches and server pages as they arrive in folder and
  unified lists. A shared compact status row identifies cached-only coverage,
  incomplete results and Retry. Open messages stay selected while paging.
- Repeated searches reject stale progress and completion callbacks. Late mailbox
  failures preserve already loaded rows. Attachment-presence and absence searches
  both disclose possible message-data downloads while fetching.
- Faster folder and list performance: header-cache writes are coalesced instead
  of rewriting a folder's JSON on every page load or flag update, "load more"
  merges append without re-sorting the whole folder, CONDSTORE flag deltas only
  re-index the messages that changed, all-folders local search issues one
  scoped index query instead of one per folder, and list/thread projections are
  reused across unrelated redraws instead of being re-derived.

- IMAP searches use server pages to return matches beyond the previous
  50-result display limit. Ordinary searches follow server pages without
  downloading message bodies, and cached matches no longer hide older online
  results. Cache-only search remains local and returns all cached matches.
- Search rejects canceled responses, repeated cursors, and interrupted later
  pages instead of reporting incomplete server results as success. Legacy
  nonpaged ordinary adapters report when their bounded limit prevents completion.

- IMAP scheduled messages now offer Outbox time changes, cancellation, and
  reviewed retry. Interrupted or uncertain delivery and unavailable local drafts
  remain visible for review. Reconnect respects backoff, and automatic retries
  stop after ten failures. Active delivery blocks edits only to that message.
- Account teardown drains local schedule edits and rejects stale delivery cleanup,
  preserving replacement drafts. Scheduling reports a failed local staging write
  instead of claiming the message was queued.

- Gmail Send Later stores submitted content and delivery intent durably. Outbox
  shows waiting, delivering and review states, with time changes, cancellation
  and an explicit reviewed retry. Interrupted delivery is not retried silently.
- Outbox counts update for the selected account without reloading message bodies.
  Unsupported signing/encryption requests are rejected instead of sent as plaintext.

- Gmail draft and attachment staging survives app restarts in the local SQLite
  store. Cache refreshes preserve unsent compose content, account removal clears
  it, and local storage failures no longer turn confirmed sends into failed sends.

- Folder exports include every page and preserve original message bodies and
  attachments. Shared progress and cancellation controls identify the mailbox
  being exported; failed or canceled work leaves existing output intact.
- Settings offers an independent export mailbox selector, and EML exports create
  a new folder without overwriting previous files. Export privacy copy now
  explains when original messages are downloaded.

- Save As writes the original MIME bytes for a message, preserving non-UTF8
  content and attachments. It is offered only by backends with byte-preserving
  export support.

- IMAP and Gmail original-message retrieval preserves MIME encodings and
  attachment bytes through the source cache. Byte-preserving reads refresh
  older text-only entries and support cached source access while offline.

- Undo reopens the restored message with its current provider ID, including older
  mail outside the first refreshed page. It preserves a different folder or
  message selected while the reversal was running.

- Mail Undo covers toolbar, row and bulk flag/move/trash actions using provider
  destination identities. IMAP validates mailbox generations before reversing
  moves; Gmail preserves unrelated labels. Native macOS Undo keeps text editing
  separate, and account retirement invalidates pending Undo.
- Partial bulk moves retain Undo for confirmed folder operations and restore only
  failed rows. Moving to the current folder leaves the list unchanged.
- MBOX escaping preserves non-UTF8 message bytes while quoting separator lines.

- Failed mail Undo actions now show an error with Retry Undo instead of silently
  discarding the failure. Reversals run once at a time and refresh mail on success.

- Selecting an unflagged reply inside a filtered conversation keeps the reader
  open with that reply and the conversation context.
- Smart Views share a compact condition editor in Mail and Settings, with
  all/any matching, text comparisons, dates, status, mailbox, and folder rules.
  Existing saved filters retain their scope when edited.
- Smart Views settings can hide the entire sidebar section, show or hide each
  built-in/custom view, and reorder them together without deleting definitions.
- Saved message views search cached folders across the active profile, with
  explicit Sent/Trash inclusion and duplicate handling for label providers.
  They use all cached IMAP headers rather than the ordinary search-result cap,
  and preserve complete Gmail label membership for positive/negative folder rules.

- Profiles now sit above independently collapsible mailbox groups. Multiple
  inbox/folder trees can stay open together, and expansion choices are saved
  locally across profile changes and relaunches.
- Mailbox headers are compact single lines, with addresses available on hover
  and unread counts on collapsed groups. All Inboxes uses the active profile.
- Folder rows use source-scoped identities so identical provider folder IDs
  remain distinct when several mailboxes are expanded together.

- Mail split gaps and the AI Sidebar resize gutter now paint themed backdrops,
  preventing bright window backing from showing as thick white dividers.
- AI Sidebar resizing uses stable pointer coordinates, responds immediately
  when reversing from a width limit, and commits the final release position.
- Settings groups Accounts with Appearance under App. Advanced and Extensions
  use the same section headings and flat row alignment as the other groups.

- Settings follows the selected mailbox with an explicit source selector in
  Folder Sync. New retention overrides are isolated by account, mailbox, and
  folder; legacy preferences remain available until overridden.
- Folder Sync uses compact hierarchical rows, a folder filter, and labeled
  retention and visibility controls. Settings navigation shares Mail's
  selection palette, with clearer account and mailbox defaults.
- Settings search finds control names and opens the matching location.
  Appearance includes a sample-mail preview and expandable window details;
  Mailbox View separates reading, list, folder, and sender-image preferences.

- Default Mono Light and Mono Dark metadata now meets 4.5:1 contrast across
  normal, hover, and selected surfaces. Mail rows use opaque selection fills
  with separate indicators; custom accents no longer wash out selected text.
- New macOS windows prefer a 1440x820 layout and a 420-point message list.
  Conversations use a bounded 840-point reading column, tighter headers, and
  a message display menu. Dark reading canvases match the app background.
- Split the root view's modifier chain to avoid hosted-compiler type-check
  timeouts while preserving its lifecycle and presentation behavior.

- Reading a message keeps Unified Inbox, smart views, and saved searches open.
  Late list/page responses no longer replace a different profile or search.
- Bulk actions retain successful account changes when another account fails;
  failed messages remain selected with partial-success feedback.
- Profiles retain unavailable mailbox memberships and their active selection.
  Account restoration updates the workspace without resetting navigation.
- Pins are now scoped to account, mailbox, and message. Profile loads never
  prune pins elsewhere. Legacy unscoped records are retained; an in-app notice
  explains that older messages must be pinned again to assign their mailbox.
- Gmail lists cached headers before reconciliation and bounds missing-message
  requests to four at a time. Unified Inbox publishes healthy sources as they
  finish, keeps cached content readable during refresh, and debounces searches.

- The inbox category bar now floats over the message list instead of
  sitting above it, so rows scroll beneath it and fade out behind its
  translucent chrome — restoring the "list hides behind the blur"
  reading at the top of the list on accounts with Gmail categories.

- The message list's scroll-edge blur now sits on the list's own scroll
  viewport instead of the pane top, so rows fade out where they actually
  clip — below the inbox category, bulk-action, and search bars when
  those are shown. On accounts without those bars the band keeps its
  previous position under the toolbar.

- Gmail accounts on the native Gmail API adapter no longer open messages
  as an empty body showing only the list snippet. Label sync stores
  metadata-format messages (headers without body parts), and the body
  read wrongly treated any stored payload as complete; it now performs
  a full-format fetch whenever the stored payload yields no content.

- Opening a message no longer poisons the shared IMAP session. Cancelling
  an in-flight background read (which every message open does) tore down
  the connection while leaving it marked authenticated, so the next body
  fetch ran on a dead socket and the reader silently kept the list
  snippet. The cancellation teardown now invalidates the session so the
  next operation reconnects and logs in again. The structured-body
  fallback path also logs the error it previously swallowed (subsystem
  `eu.brevmail.brev`, category `IMAPBodyFetch`).
- The reader now shows a visible "Showing a preview only" notice with a
  retry action when the full message body fails to download; previously
  the failure was silent and the cached snippet looked like the whole
  message. The underlying error is logged to the `eu.brevmail.brev`
  subsystem (category `MessageBodyLoad`).
- macOS reader and message-list panes no longer lose their translucent
  look when SwiftUI rebuilds split-view chrome after the last layout
  pass: the transparency repair now verifies its own settled pass and
  re-arms while it keeps finding restored opaque fills. The scroll-edge
  blur band also retries briefly while the material's layer tree is
  still building, and logs (subsystem `eu.brevmail.brev`, category
  `ScrollEdgeBlur`) if it has to disable itself.
- Mail import on macOS: the file picker accepts choosing a Maildir
  folder again. The content-type filter was disabling directory
  selection, making the advertised Maildir import unreachable;
  non-Maildir folders are still rejected by the importer itself.
- Opening a `mailto:` link and a `brev://` deep link in the same open
  event no longer drops the deep link; both are handed to the app
  instead of only the last matching URL.

- Reader and conversation-card actions execute in one owning window. Detached
  sheet actions return to a visible mailbox window; iPad handoffs execute once
  and do not replay when restoring a window. Snooze, Done, and undo keep folder
  and unified-inbox reader navigation aligned with visible messages.
- Thread-card PDF export errors use localized package strings on both platforms.
  The detached reader overflow icon follows the theme text color.

- iPhone mailboxes: keep search at one-row height, use larger sender and subject
  text with previews and two-line subjects, label Mailboxes/Inbox navigation,
  move Compose to the bottom toolbar, and remove duplicate Settings controls.
  Folder rows no longer reserve an empty desktop disclosure column; nested
  folders retain indentation and a separate expand/collapse target.

## [0.1.0] - 2026-08-28

### Added

- Initial public source baseline for the native macOS and iOS apps.
- Native Gmail API support for Gmail and Google Workspace accounts.
- Standards-based IMAP/SMTP support for other mail providers.
- Local-first mail storage, search, compose, settings, and privacy controls.

[Unreleased]: https://github.com/henrikogaard/brev/compare/v0.1.0...HEAD
[0.1.0]: https://github.com/henrikogaard/brev/releases/tag/v0.1.0
