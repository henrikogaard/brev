# Brev screenshots and website assets

Use [manifest.json](manifest.json) to select a screen by device, theme or
feature. Paths start at the repository root. Each screenshot entry gives the
pixel size and suggested alt text. The PNGs are full native captures without
device frames, titles or marketing overlays.

## Suggested page sequence

**Mail, Calendar, Contacts and Tasks in one window.**

Find the message about Friday’s trip, answer the right person and check the
weekend plan. Brev connects to the accounts you already use and keeps a
searchable copy of your mail on your device.

1. **Start with the conversation.** Use the Mac mail window at desktop widths.
   On a phone, lead with the iPhone inbox. Let the app fill the available
   width. Shrinking the entire Mac window into a phone column hides the text.
2. **Show the handoff from inbox to reply.** Pair the iPhone inbox and reader.
   The same conversation is visible in both. Quick Reply addresses the
   selected message in the thread.
3. **Make room for the week.** Show the Mac week view beside the iPad agenda.
   The schedule uses a 24-hour clock. Calendar also offers 12-hour and system
   time under Settings.
4. **Show the rest of the workspace.** Use Contacts and Tasks together. The
   studio team and the winter catalogue are part of the same fictional project.
5. **Show how Brev adapts.** Pair the Duo drawer with the unfolded reader.
   The landscape iPad view adds a third column for mailboxes.
6. **Show the choices.** Use the iPhone theme picker for the two previews and
   Appearance for the independent accent and font controls.

Offer [Download the Mac nightly](https://github.com/henrikogaard/brev/releases/tag/nightly)
as a pre-release and [View the source](https://github.com/henrikogaard/brev)
as the secondary action. Check distribution before advertising an App Store
release, a public TestFlight invitation or a stable download.

## Original screenshots

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="macos-mail-dark.png">
  <img src="macos-mail-light.png" alt="Brev on Mac with a conversation open beside the inbox and sender details">
</picture>

| Device | View | Size (px) | Light | Dark |
| --- | --- | --- | --- | --- |
| Mac | Mail | 1460 × 826 | [Paper](macos-mail-light.png) | [Graphite](macos-mail-dark.png) |
| Mac | Calendar | 1460 × 826 | [Paper](macos-calendar-light.png) | [Graphite](macos-calendar-dark.png) |
| Mac | Contacts | 1460 × 826 | [Paper](macos-contacts-light.png) | [Graphite](macos-contacts-dark.png) |
| Mac | Tasks | 1460 × 826 | [Paper](macos-tasks-light.png) | [Graphite](macos-tasks-dark.png) |
| iPhone | Inbox | 1206 × 2622 | [Paper](ios-inbox-light.png) | [Graphite](ios-inbox-dark.png) |
| iPhone | Conversation | 1206 × 2622 | [Paper](ios-reader-light.png) | [Graphite](ios-reader-dark.png) |
| iPhone | Calendar | 1206 × 2622 | [Paper](ios-calendar-light.png) | [Graphite](ios-calendar-dark.png) |
| iPhone | Contacts | 1206 × 2622 | [Paper](ios-contacts-light.png) | [Graphite](ios-contacts-dark.png) |
| iPhone | Tasks | 1206 × 2622 | [Paper](ios-tasks-light.png) | [Graphite](ios-tasks-dark.png) |
| iPad | Calendar | 1668 × 2420 | [Paper](ipad-calendar-light.png) | [Graphite](ipad-calendar-dark.png) |
| iPad | Mail | 1668 × 2420 | [Paper](ipad-mail-light.png) | [Graphite](ipad-mail-dark.png) |
| iPhone | Compose | 1206 × 2622 | [Paper](ios-compose-light.png) | [Graphite](ios-compose-dark.png) |
| iPhone | Appearance | 1206 × 2622 | [Paper](ios-appearance-light.png) | [Graphite](ios-appearance-dark.png) |
| iPhone | Theme picker | 1206 × 2622 | [Paper](ios-picker-light.png) | [Graphite](ios-picker-dark.png) |
| iPad | Mail in landscape | 2420 × 1668 | [Paper](ipad-landscape-mail-light.png) | [Graphite](ipad-landscape-mail-dark.png) |
| iPhone Duo | Mail in landscape | 2853 × 2007 | [Paper](duo-mail-light.png) | [Graphite](duo-mail-dark.png) |
| iPhone Duo | Inbox in portrait | 2007 × 2853 | [Paper](duo-drawer-light.png) | [Graphite](duo-drawer-dark.png) |

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="ipad-mail-dark.png">
    <img src="ipad-mail-light.png" width="48%" alt="Brev on iPad showing the inbox and the selected message">
  </picture>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="ipad-calendar-dark.png">
    <img src="ipad-calendar-light.png" width="48%" alt="Brev on iPad showing the agenda and meeting details">
  </picture>
</p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="ios-inbox-dark.png">
    <img src="ios-inbox-light.png" width="23%" alt="iPhone inbox">
  </picture>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="ios-calendar-dark.png">
    <img src="ios-calendar-light.png" width="23%" alt="Calendar agenda with 24-hour times">
  </picture>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="ios-contacts-dark.png">
    <img src="ios-contacts-light.png" width="23%" alt="iPhone contact directory">
  </picture>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="ios-tasks-dark.png">
    <img src="ios-tasks-light.png" width="23%" alt="iPhone task lists">
  </picture>
</p>

## App artwork and sound

| Asset | Light | Dark |
| --- | --- | --- |
| App icon | [Light icon](../../assets/app-icon/light/full_masked.png) | [Dark icon](../../assets/app-icon/dark/full_masked.png) |
| Transparent mark | [Light plane](../../assets/app-icon/light/plane.png) | [Dark plane](../../assets/app-icon/dark/plane.png) |

Use the masked icon as supplied. The separate plane works on a custom
background. The indigo Nightly artwork is for the preview channel.
See [artwork notes](../../assets/app-icon/README.md) for the original layers.

For a user-initiated audio preview, use the actual notification sounds
[Chime](../../apps/Shared/Sounds/BrevChime.wav),
[Ripple](../../apps/Shared/Sounds/BrevRipple.wav) and
[Tap](../../apps/Shared/Sounds/BrevTap.wav). Leave playback off on page load.

## Presentation

- Match the image to the page theme using a `<picture>` element. Use the
  light PNG as the fallback. Each pair shares a composition.
- Reserve the displayed aspect ratio before loading. Use the unmodified PNG
  as the master. For the site, export responsive sizes and inspect the
  smallest text at its displayed size. Keep the native corners of Mac windows.
- Use a short caption to explain what the screen lets someone do. If a
  second image repeats that information for decoration, give it empty alt text.
- The colors below come from [Brev’s theme definitions](../../packages/BrevThemes/Sources/BrevThemes/WorkspaceThemes.swift).
  They describe the app surfaces. Check contrast again if placing text on
  a different background.

| Theme | Canvas | Control | Primary text | Accent |
| --- | --- | --- | --- | --- |
| Paper | `#FAF9F6` | `#EFEDE8` | `#232220` | `#75552F` |
| Graphite | `#1C1C1D` | `#262627` | `#F3F2F0` | `#C9C9CD` |

Paper and Graphite are the default pair. Brev includes 45 themes in total,
with 11 light and 34 dark choices. Accent colors can be set independently.

## Scope and provenance

All four Mac views use the same 1460 × 826 window. The mode switcher stays
in the same place when the gallery changes views. The Mac images were
captured on 17 December 2026 from [90ad63ad](https://github.com/henrikogaard/brev/commit/90ad63adfed81a657fcb903c7f26e9b66fe0dec8).
The mobile images were captured on 16 and 17 December from [6746ec14](https://github.com/henrikogaard/brev/commit/6746ec14072dffee83c3bcec2852ef480a4c66eb).
The Mac app captured its own test window on macOS 27 at 1×. The iPhone 17 Pro,
iPhone Duo and iPad Pro 11-inch (M5) ran in Simulator on 27.2. The iPad status
bar uses the simulator’s Norwegian date format. The available builds may differ from these English previews.
Temporary fixtures supplied fictional messages, people, events and tasks and
opened the relevant screens in the test builds. The organizer lists show
read-only data. No real mailbox or service account was connected.

The 14 Mail images dated 17 December in the manifest use local illustrations
to show how Gravatar portraits and BIMI logos look alongside initials. The
sender marks are fictional. The test builds made no live avatar lookups.
Each image uses the capture date and source commit at the top of the
manifest unless its entry specifies otherwise.

Brev is open source under the [MIT license](../../LICENSE). See the
[README](../../README.md) for platform and provider support and the
[privacy policy](../../PRIVACY.md) for the exact promises. Brev collects no
telemetry. Mail goes to the configured provider. Optional integrations can
contact other services. Editing and sync depend on the permissions granted
for each source.
