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
| Mac | Mail | 2920 × 1692 | [Light](macos-mail-light.png) | [Dark](macos-mail-dark.png) |
| Mac | Calendar | 2780 × 1532 | [Light](macos-calendar-light.png) | [Dark](macos-calendar-dark.png) |
| Mac | Contacts | 2180 × 1420 | [Light](macos-contacts-light.png) | [Dark](macos-contacts-dark.png) |
| Mac | Tasks | 2180 × 1420 | [Light](macos-tasks-light.png) | [Dark](macos-tasks-dark.png) |
| iPhone | Inbox | 1206 × 2622 | [Light](ios-inbox-light.png) | [Dark](ios-inbox-dark.png) |
| iPhone | Conversation | 1206 × 2622 | [Light](ios-reader-light.png) | [Dark](ios-reader-dark.png) |
| iPhone | Calendar | 1206 × 2622 | [Light](ios-calendar-light.png) | [Dark](ios-calendar-dark.png) |
| iPhone | Contacts | 1206 × 2622 | [Light](ios-contacts-light.png) | [Dark](ios-contacts-dark.png) |
| iPhone | Tasks | 1206 × 2622 | [Light](ios-tasks-light.png) | [Dark](ios-tasks-dark.png) |
| iPad | Calendar | 1668 × 2420 | [Light](ipad-calendar-light.png) | [Dark](ipad-calendar-dark.png) |
| iPad | Mail | 1668 × 2420 | [Light](ipad-mail-light.png) | [Dark](ipad-mail-dark.png) |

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
- The colors below come from [Brev’s theme definitions](../../packages/BrevThemes/Sources/BrevThemes/BuiltIns.swift).
  They describe the app surfaces. Check contrast again if placing text on
  a different background.

| Theme | Canvas | Panel | Primary text | Accent |
| --- | --- | --- | --- | --- |
| Brev Mono Light | `#FFFFFF` | `#F5F5F5` | `#151515` | `#1F1F1F` |
| Basalt Shore | `#14181A` | `#1F2527` | `#E5EDED` | `#7FD8C4` |

## Scope and provenance

Captured on 15 December 2026 in English from [e64d4854](https://github.com/henrikogaard/brev/commit/e64d4854ba328310ad0e8b3655137a8ca1ee0303).
The Mac app captured its own test window on macOS 27. The iPhone 17 Pro and
iPad Pro 11-inch (M5) ran iOS and iPadOS 27.2 in Simulator.
Temporary fixtures supplied fictional messages, people, events and tasks and
opened the relevant screens in the test builds. The shipping interface is
unchanged. No real mailbox or service account was connected.

Brev is open source under the [MIT license](../../LICENSE). See the
[README](../../README.md) for platform and provider support and the
[privacy policy](../../PRIVACY.md) for the exact promises. Brev collects no
telemetry. Mail goes to the configured provider. Optional integrations can
contact other services. Editing and sync depend on the permissions granted
for each source.
