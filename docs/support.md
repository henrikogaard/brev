# Get help with Brev

Report bugs and problems as a
[GitHub issue](https://github.com/henrikogaard/brev/issues/new/choose). Report a
security problem privately instead, as described in [SECURITY.md](../SECURITY.md).

Issues are public. Never include real mail: no message text, subjects, names,
addresses, attachments, sign-in codes, links, passwords or tokens. Cover them in
screenshots too.

Brev never sends crash reports or logs by itself. You choose what to share.

## Get a crash report on a Mac

1. Open **Console**. It is in Applications > Utilities.
2. Select **Crash Reports** in the sidebar.
3. Find the newest report whose name starts with **Brev**.
4. Control-click it and choose **Reveal in Finder**.
5. Open a copy in TextEdit and read it. A crash report lists the code that was
   running, your Mac model and file paths, which can include your user name.
   Remove anything you do not want to share.
6. Attach the copy to the issue.

## Get a crash report on an iPhone or iPad

1. Open **Settings > Privacy & Security > Analytics & Improvements > Analytics
   Data**.
2. Find the newest entry whose name starts with **Brev**.
3. Open it, tap the Share button and save it to Files.
4. Read it and remove anything private before you attach it.

If you use TestFlight, you can also send feedback from the TestFlight app. That
goes to the developer through Apple and is not public.

## Read Brev's log on a Mac

Brev writes to Apple's system log and keeps no log file of its own. The system
log is short-lived, so look soon after the problem.

1. Open **Console** and select your Mac in the sidebar.
2. Type `eu.brevmail.brev` in the search field and press Return. Choose
   **Subsystem** in the menu that appears next to it.
3. Click **Start**, then make the problem happen again.
4. Copy only the lines that matter, and read them before you share them.
