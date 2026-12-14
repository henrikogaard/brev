# iPhone and iPad review, 14 December 2026

TestFlight 0.3.0 (108) was built from `df24f8c5`. The screens below were
checked in a separate debug build based on that commit, using mock mail
and Norwegian UI on macmini-devbox with Xcode 27.2 (27B52).

| Simulator | Run conditions |
| --- | --- |
| iPhone 18 Pro | iOS 27.2 (24B8117), portrait, light and dark, Large and accessibility extra large |
| iPhone Duo | iOS 27.2 (24B91016s), dark, Large, outer 466 × 678 pt and inner 951 × 669 pt |
| iPad Pro 11-inch (M5) | iPadOS 27.2 (24B8117), portrait, full and narrow window, light and dark, Large and accessibility extra large |

## Surface checks

| Surface | iPhone | iPad |
| --- | --- | --- |
| Mailboxes and profiles | Selected inbox, account labels, counts, Smart Views and utility dock visible. Checked larger text. | Checked sidebar, source rows and folder selection. |
| Message list and reader | Opened a single message and checked toolbar and reply placement. On Duo the same message remained open through a fold cycle. | A fresh portrait launch showed the list alongside the empty reader. Opened a conversation and a single message. The selected message remained visible after narrowing the window and enlarging text. |
| Compose | Typed a Quick Reply and expanded it. Recipient, body and quote carried over. | Opened compose with the keyboard visible. Checked separate image and file actions in the attachment menu. |
| Search and filters | Opened the filter and sort controls. Checked compact options in snapshots. | Entered a query, saw one match and cleared the search. |
| Settings | Opened Accounts and the account picker. Settings stayed open on Duo. | Opened Appearance from the split sidebar and checked its title and controls. |
| Setup and errors | Checked the email route and blank email validation. First-run privacy layout covered separately by tests. | No fresh-account sign-in. Demo mail bypasses first run. |
| Calendar, Contacts, Tasks | Checked each disconnected screen, setup action and Done. Populated contact and task rows covered in snapshots. | No live calendar or directory. Regular-width empty covers covered by snapshots. |
| Assistant | Rendered both attachment controls at 320 pt in selected and unselected states and tested the attachment capability gate. | No configured provider. |
| Keyboard and accessibility | On Duo the same process survived folding and unfolding from the inbox, reader, Quick Reply, Mailboxes and Settings. The reply kept its recipient, text, cursor and onscreen keyboard. | The narrower reader displayed larger text. Further input after resizing was unavailable because the simulator input tool quarantined that session. |

## Verification scope

Compared the same suites with unmodified `df24f8c5` on the same simulator
and locale (en / en_US). The remaining mismatches against checked-in
references were byte-identical to the base render on 27.2.

| Suite | Residual differences |
| --- | --- |
| Mail | 24 images across compact reader, compose sheets, utility sheets, calendar grid and list fixtures |
| Settings | 12 images across accounts, notifications, sign-in codes and source forms |

The Mac mini had no iOS 27.0 simulator. No physical device, external
keyboard, spoken VoiceOver, system Reduce Transparency toggle, offline
provider, live account, connected DAV service, configured assistant or
outgoing delivery was exercised. Only simulator drafts and demo mail were
used. This pass does not establish physical Duo behaviour on build 108.
