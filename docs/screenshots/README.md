# Brev screenshots and website assets

Use [manifest.json](manifest.json) to find a screen by device or feature. Paths
start at the repository root, and each entry has the size in pixels and an alt
text. The PNGs are whole windows and screens without device frames or titles.

All pictures use **Ash**, a neutral dark grey theme, whatever the page around
them looks like. Brev starts in Ash in dark mode and in Paper in light mode.

<img src="macos-mail.png" alt="Brev on Mac with the inbox to the left and a conversation about a weekend in Hemsedal open to the right">

## All pictures

| Device | View | Size (px) |
| --- | --- | --- |
| Mac | [Mail](macos-mail.png) | 2560 × 1600 |
| Mac | [Calendar](macos-calendar.png) | 2560 × 1600 |
| Mac | [Contacts](macos-contacts.png) | 2560 × 1600 |
| Mac | [Tasks](macos-tasks.png) | 2560 × 1600 |
| Mac | [Today](macos-today.png) | 2560 × 1600 |
| Mac | [Search](macos-search.png) | 2560 × 1600 |
| Mac | [Ask Brev](macos-ask.png) | 2560 × 1600 |
| iPhone | [Inbox](ios-inbox.png) | 1206 × 2622 |
| iPhone | [Conversation](ios-reader.png) | 1206 × 2622 |
| iPhone | [Quick reply](ios-reply.png) | 1206 × 2622 |
| iPhone | [Home](ios-home.png) | 1206 × 2622 |
| iPhone | [Calendar](ios-calendar.png) | 1206 × 2622 |
| iPhone | [Event](ios-event.png) | 1206 × 2622 |
| iPhone | [Contacts](ios-contacts.png) | 1206 × 2622 |
| iPhone | [Tasks](ios-tasks.png) | 1206 × 2622 |
| iPhone | [Compose](ios-compose.png) | 1206 × 2622 |
| iPhone | [Appearance](ios-appearance.png) | 1206 × 2622 |
| iPhone | [Theme picker](ios-picker.png) | 1206 × 2622 |
| iPad | [Search](ipad-search.png) | 2420 × 1668 |
| iPad | [Home](ipad-home.png) | 2420 × 1668 |
| iPhone Duo | [Inbox](duo-inbox.png) | 1398 × 2034 |
| iPhone Duo | [Conversation](duo-reader.png) | 1398 × 2034 |

<p align="center">
  <img src="ipad-search.png" width="48%" alt="A search beside the conversation it found, on an iPad on its side">
  <img src="ipad-home.png" width="48%" alt="Home on an iPad on its side">
</p>

<p align="center">
  <img src="ios-inbox.png" width="23%" alt="The inbox on iPhone">
  <img src="ios-home.png" width="23%" alt="Home on iPhone">
  <img src="ios-calendar.png" width="23%" alt="The agenda on iPhone">
  <img src="ios-tasks.png" width="23%" alt="Tasks on iPhone">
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

## Before you use a picture

- Show it at a size where the text can be read. Close-ups work at the size they
  have in the app. On a phone, use an iPhone picture instead of a small Mac window.
- Text in the picture needs a contrast of at least 4.5:1 at the size it is shown.
  Only controls that are turned off may be lower. Check again when you use
  another theme.
- Never cut a word or a row in a close-up. In a whole window, a list may run past
  the edge, as it does in the app.
- Use at least two pixels for each point, and reserve the space before the picture loads.
- Write a short caption about what the screen lets someone do. Use only made-up
  people, companies and addresses.

## Where the pictures come from

They show Brev at [00c0bb62](https://github.com/henrikogaard/brev/commit/00c0bb625b48b6e2281a8d4d5625c36278ca81d8)
with the Back button from [#553](https://github.com/henrikogaard/brev/pull/553),
and were taken on 1 January 2027. All Mac windows are 1280 × 800 points at 2×, so
the buttons for Mail, Calendar, Contacts and Tasks stay in the same place when a
gallery changes picture. iPhone 17 Pro, iPhone Duo and iPad Pro 11-inch ran in
Simulator on iOS 27.2.

Temporary code supplied the messages, people, events and tasks, the answer from
Ask Brev, and the clock, which says 14 January 2027 at 09:41. It is not part of
the app. No real mailbox or service was connected.

Brev is open source under the [MIT license](../../LICENSE). See the
[README](../../README.md) for platform and provider support and the
[privacy policy](../../PRIVACY.md) for the exact promises.
