#!/usr/bin/env bash
# Verify the iOS snapshot lane's required references and explicit debt list.

set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
snapshot_root="$repo_root/packages/BrevMail/Tests/BrevMailTests/__Snapshots__"
metadata="$repo_root/docs/qa/ios-snapshot-baselines.md"
workflow="$repo_root/.github/workflows/build.yml"
pixel_suites="$repo_root/.github/snapshots/ios.txt"

required=(
  "$snapshot_root/ComposeViewSnapshotTests/longRecipientAddress.long-recipient-compose.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/BrevSettingsSnapshotTests/davConnectSheetRendersSubmissionError.submission-error.png"
  "$snapshot_root/PIMNativeChromeSnapshotTests/agenda-variant.agenda-light.png"
  "$snapshot_root/PIMNativeChromeSnapshotTests/agenda-variant.agenda-dark.png"
  "$snapshot_root/PIMNativeChromeSnapshotTests/agenda-variant.agenda-ax3.png"
  "$snapshot_root/PIMNativeChromeSnapshotTests/dayGrid-variant.day-light.png"
  "$snapshot_root/PIMNativeChromeSnapshotTests/dayGrid-variant.day-dark.png"
  "$snapshot_root/PIMNativeChromeSnapshotTests/dayGrid-variant.day-ax3.png"
  "$snapshot_root/PIMNativeChromeSnapshotTests/weekGrid-variant.week-light.png"
  "$snapshot_root/PIMNativeChromeSnapshotTests/weekGrid-variant.week-dark.png"
  "$snapshot_root/PIMNativeChromeSnapshotTests/weekGrid-variant.week-ax3.png"
  "$snapshot_root/PIMNativeChromeSnapshotTests/monthGrid-variant.month-light.png"
  "$snapshot_root/PIMNativeChromeSnapshotTests/monthGrid-variant.month-dark.png"
  "$snapshot_root/PIMNativeChromeSnapshotTests/monthGrid-variant.month-ax3.png"
  "$snapshot_root/PIMNativeChromeSnapshotTests/taskDetail-variant.task-detail-light.png"
  "$snapshot_root/PIMNativeChromeSnapshotTests/taskDetail-variant.task-detail-dark.png"
  "$snapshot_root/PIMNativeChromeSnapshotTests/taskDetail-variant.task-detail-ax3.png"
  "$snapshot_root/PIMNativeChromeSnapshotTests/noSources-variant.no-sources-calendar-ax3.png"
  "$snapshot_root/PIMNativeChromeSnapshotTests/noSources-variant.no-sources-calendar-dark.png"
  "$snapshot_root/PIMNativeChromeSnapshotTests/noSources-variant.no-sources-calendar-light.png"
  "$snapshot_root/MessageDetailViewSnapshotTests/noSelectionPlaceholder.no-selection.png"
  "$snapshot_root/PIMNativeChromeSnapshotTests/workspace-variant.switcher-ax3.png"
  "$snapshot_root/PIMNativeChromeSnapshotTests/workspace-variant.switcher-dark.png"
  "$snapshot_root/PIMNativeChromeSnapshotTests/workspace-variant.switcher-light.png"
  "$snapshot_root/PIMNativeChromeSnapshotTests/workspacePositions.dock-envelope.png"
  "$snapshot_root/PIMNativeChromeSnapshotTests/workspacePositions.dock-calendar.png"
  "$snapshot_root/PIMNativeChromeSnapshotTests/workspacePositions.dock-person-2.png"
  "$snapshot_root/PIMNativeChromeSnapshotTests/workspacePositions.dock-checklist.png"
  "$snapshot_root/PIMNativeChromeSnapshotTests/composeBesideWideDock-landscape.column.png"
  "$snapshot_root/PIMNativeChromeSnapshotTests/composeBesideWideDock-landscape.wide.png"
  "$snapshot_root/PIMNativeChromeSnapshotTests/flatDirectory.flat.png"
  "$snapshot_root/PIMNativeChromeSnapshotTests/portraitDirectory.drawer.png"
  "$snapshot_root/PhoneMessageListSnapshotTests/portraitDrawerHeading.inbox.png"
  "$snapshot_root/PhoneMessageListSnapshotTests/smallestRows-dark.small-compact-dark.png"
  "$snapshot_root/PhoneMessageListSnapshotTests/smallestRows-dark.small-compact-light.png"
  "$snapshot_root/PhoneMailboxSnapshotTests/askBrev.graphite.png"
  "$snapshot_root/PhoneMailboxSnapshotTests/home-dark.graphite.png"
  "$snapshot_root/PhoneMailboxSnapshotTests/home-dark.paper.png"
  "$snapshot_root/PhoneMailboxSnapshotTests/liveSearchResults-dark.graphite.png"
  "$snapshot_root/PhoneMailboxSnapshotTests/liveSearchResults-dark.paper.png"
  "$snapshot_root/PhoneMailboxSnapshotTests/profiles-hasOwn.none.png"
  "$snapshot_root/PhoneMailboxSnapshotTests/profiles-hasOwn.work.png"
  "$snapshot_root/PhoneMailboxSnapshotTests/accountServices-dark.dark.png"
  "$snapshot_root/PhoneMailboxSnapshotTests/accountServices-dark.light.png"
  "$snapshot_root/PhoneMailboxSnapshotTests/outbox-accessibility.accessibility.png"
  "$snapshot_root/PhoneMailboxSnapshotTests/outbox-accessibility.standard.png"
  "$snapshot_root/PhoneMailboxSnapshotTests/organizerPicker.services.png"
  "$snapshot_root/PhoneMessageListSnapshotTests/expandedSelection-dark.nested-selection-dark.png"
  "$snapshot_root/PhoneMessageListSnapshotTests/expandedSelection-dark.nested-selection-light.png"
  "$snapshot_root/PhoneMailboxSnapshotTests/detachedReader.detached-reader.png"
  "$snapshot_root/PhoneMailboxSnapshotTests/summaryRetry.summary-retry.png"
  "$snapshot_root/PhoneMailboxSnapshotTests/inbox-dark.dark.png"
  "$snapshot_root/PhoneMailboxSnapshotTests/inbox-dark.light.png"
  "$snapshot_root/PhoneMailboxSnapshotTests/compactAccessibilityHeading-size.nb-ax3.png"
  "$snapshot_root/PhoneMailboxSnapshotTests/compactAccessibilityHeading-size.nb-ax5.png"
  "$snapshot_root/PhoneMailboxSnapshotTests/folderAppearance-accessibility.accessibility.png"
  "$snapshot_root/PhoneMailboxSnapshotTests/folderAppearance-accessibility.dark.png"
  "$snapshot_root/PhoneMailboxSnapshotTests/mailboxes-dark.dark.png"
  "$snapshot_root/PhoneMailboxSnapshotTests/mailboxes-dark.light.png"
  "$snapshot_root/PhoneMailboxSnapshotTests/twoAccountMailboxes-dark.dark.png"
  "$snapshot_root/PhoneMailboxSnapshotTests/twoAccountMailboxes-dark.light.png"
  "$snapshot_root/PhoneMailboxSnapshotTests/conversation-accessibility.accessibility.png"
  "$snapshot_root/PhoneMailboxSnapshotTests/conversation-accessibility.standard.png"
  "$snapshot_root/PhoneMailboxSnapshotTests/phoneCompose-accessibility.accessibility.png"
  "$snapshot_root/PhoneMailboxSnapshotTests/phoneCompose-accessibility.standard.png"
  "$snapshot_root/PhoneMailboxSnapshotTests/narrowCompose.narrow-compose.png"
  "$snapshot_root/BrevMailRootViewSnapshotTests/rootViewCompactLayout.root-compact.png"
  "$snapshot_root/BrevMailRootViewSnapshotTests/rootViewWideLayout.root-wide.png"
  "$snapshot_root/MessageDetailViewSnapshotTests/bodyLoadErrorState.body-load-error.png"
  "$snapshot_root/FolderSidebarSnapshotTests/allInboxesGlobalAlignment.all-inboxes-global-alignment.png"
  "$snapshot_root/MailRootStatusRailSnapshotTests/downloadingRailStacksAboveWorkspace.downloading-rail.png"
  "$snapshot_root/MessageListRowSnapshotTests/readMessageSender.read-subject-emphasis.png"
  "$snapshot_root/ThreadInlineChildRowSnapshotTests/selectedChildRow.selected-child.png"
  "$snapshot_root/MegaThreadConversationSnapshotTests/megaThreadPhoneStates-_.phone-folded-light.png"
  "$snapshot_root/MegaThreadConversationSnapshotTests/megaThreadPhoneStates-_.phone-folded-dark.png"
  "$snapshot_root/MegaThreadConversationSnapshotTests/megaThreadPhoneStates-_.phone-step-revealed-light.png"
  "$snapshot_root/MegaThreadConversationSnapshotTests/megaThreadPhoneStates-_.phone-unfolded-light.png"
  "$snapshot_root/MegaThreadConversationSnapshotTests/megaThreadPhoneStates-_.phone-narrow-ax3.png"
  "$snapshot_root/MegaThreadConversationSnapshotTests/megaThreadPhoneStates-_.phone-folded-nb.png"
  "$snapshot_root/MailContextColumnSnapshotTests/senderPanelLoadedState.sender-panel-loaded.png"
  "$snapshot_root/ComposeNativeSheetsSnapshotTests/description.description.png"
  "$snapshot_root/ComposeNativeSheetsSnapshotTests/suggestion-largeText.standard.png"
  "$snapshot_root/ComposeNativeSheetsSnapshotTests/suggestion-largeText.ax3.png"
  "$snapshot_root/ImportProgressBannerSnapshotTests/notices.light.png"
  "$snapshot_root/ImportProgressBannerSnapshotTests/notices.dark.png"
  "$snapshot_root/ImportProgressBannerSnapshotTests/notices.ax3.png"
  "$snapshot_root/ReaderNoticeSnapshotTests/invitations.phone-invitations-light.png"
  "$snapshot_root/ReaderNoticeSnapshotTests/invitations.phone-invitations-dark.png"
  "$snapshot_root/ReaderNoticeSnapshotTests/invitations.phone-invitations-ax3.png"
  "$snapshot_root/ReaderNoticeSnapshotTests/note.phone-note-light.png"
  "$snapshot_root/ReaderNoticeSnapshotTests/note.phone-note-dark.png"
  "$snapshot_root/ReaderNoticeSnapshotTests/note.phone-note-ax3.png"
  "$snapshot_root/ReaderNoticeSnapshotTests/notices.phone-notices-light.png"
  "$snapshot_root/ReaderNoticeSnapshotTests/notices.phone-notices-dark.png"
  "$snapshot_root/ReaderNoticeSnapshotTests/notices.phone-notices-ax3.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/CompactSettingsRowSnapshotTests/compactItems-page.rules-320.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/CompactSettingsRowSnapshotTests/compactItems-page.templates-320.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/CompactSettingsRowSnapshotTests/compactSignature-width.signature-320.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/CompactSettingsRowSnapshotTests/compactSignature-width.signature-375.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.root-light.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.root-dark.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.root-ax3.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.split-root-dark.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.accounts-light.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.accounts-dark.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.accounts-ax3.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.notifications-light.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.notifications-dark.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.notifications-ax3.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.appearance-light.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.appearance-dark.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.appearance-ax3.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.themes-light.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.themes-dark.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.themes-ax3.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.pim-sources-light.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.pim-sources-dark.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.pim-sources-ax3.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.page-mailboxes-light.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.page-writing-light.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.page-rules-light.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.page-storage-light.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.page-general-light.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.page-ai-light.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.page-privacy-light.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.ai-memory-light.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.subpage-folders-light.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.subpage-appearance-details-light.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.subpage-sidebar-folders-light.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.subpage-smart-views-light.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.subpage-writing-details-light.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.subpage-notification-accounts-light.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.subpage-follow-ups-light.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.subpage-vip-senders-light.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.subpage-trusted-senders-light.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.subpage-blocked-senders-light.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.subpage-sender-images-light.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.subpage-backup-light.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.subpage-storage-details-light.png"
  "$snapshot_root/SnoozePickerSnapshotTests/followUp.follow-up.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.ai-accounts-light.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.ai-add-light.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.ai-edit-light.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.ai-fact-light.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.ai-in-use-light.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.ai-key-light.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.rule-local-light.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.rule-server-light.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.smart-view-light.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.smart-view-attachments-light.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.subpage-about-light.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.subpage-account-light.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.subpage-auto-reply-light.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.subpage-encryption-light.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.subpage-export-mail-light.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.subpage-mail-rules-light.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.subpage-profiles-light.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.subpage-recent-recipients-light.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.subpage-service-light.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.subpage-signatures-light.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.subpage-templates-light.png"
  "$repo_root/packages/BrevSettings/Tests/BrevSettingsTests/__Snapshots__/SettingsFormSnapshotTests/forms.template-light.png"
)

for reference in "${required[@]}"; do
  if [[ ! -s "$reference" ]]; then
    echo "ios-snapshot-baselines: required reference is missing or empty: ${reference#"$repo_root/"}" >&2
    exit 1
  fi
done

if [[ ! -s "$metadata" ]]; then
  echo "ios-snapshot-baselines: missing metadata: ${metadata#"$repo_root/"}" >&2
  exit 1
fi

# A removed/renamed suite must be accounted for in the metadata before it can
# disappear from the required lane. This catches stale workflow selectors such
# as the retired BrevMailV2SnapshotTests target.
if grep -Fq 'BrevMailV2SnapshotTests' "$workflow" "$pixel_suites"; then
  echo "ios-snapshot-baselines: build.yml or ios.txt still selects retired BrevMailV2SnapshotTests" >&2
  exit 1
fi

for suite in \
  BrevMailSnapshotTests \
  BrevMailViewSnapshotTests \
  MessageNoteSheetSnapshotTests \
  AllAttachmentsViewSnapshotTests \
  ImportProgressBannerSnapshotTests \
  MessageRawSourceSheetSnapshotTests; do
  if ! grep -Fq "$suite" "$metadata"; then
    echo "ios-snapshot-baselines: deferred suite is not documented: $suite" >&2
    exit 1
  fi
done

echo "ios-snapshot-baselines: required references and deferred-suite metadata are present"
