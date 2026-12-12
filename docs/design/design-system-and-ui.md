# Design System, Themes, Avatars & UI

> Consolidates former ADRs `0002`, `0003`, `0015`, `0017`, `0018`, `0019`, `0025`, `0033`, `0058`, and `0083`.

## Theme Token System (Hard Invariant)

All visual colors flow through `@Environment(\.brevTheme)` (`BrevTheme` in `packages/BrevThemes/`), never literal colors:

- **Hard rule (mechanically enforced by SwiftLint `no_literal_colors_in_views` and `scripts/privacy-audit.sh`):** No `Color.blue`, `Color(hex:)`, or `UIColor.*` literals in `apps/` or `packages/{BrevDesign,BrevMail,BrevSettings}/`. `Color.clear` is the only allowed structural exception.
- **Semantic tokens:** Surfaces (`bgPrimary`, `bgSecondary`, `bgTertiary`), text (`textPrimary`, `textSecondary`, `textTertiary`), accents & status (`accent`, `accentMuted`, `success`, `warning`, `danger`, `info`), structure (`border`, `separator`, `selection`), and `avatarPalette`.
- **Category colours (#405):** `BrevTheme.categoryColor(_:)` gives every theme eight identity hues (`BrevCategoryColor`: blue, teal, green, yellow, orange, red, pink, purple). They are derived from the theme's mode and surfaces rather than stored, so built-in and JSON themes need no schema change: icon tones reach 3:1 on `bgPrimary`/`bgSecondary`, `readableCategoryColor(_:)` reaches 4.5:1 for chip text, and `categoryChipFill(_:)` is the matching chip tint. They carry identity only (mailbox type, label, account), never status, which stays on `success`/`warning`/`danger`/`info`. On macOS, `MailIdentityColorPolicy` maps system mailboxes to hues (custom folders stay neutral), labels by a stable FNV-1a hash of the name, and accounts by sidebar order starting blue, red.
- **Built-in & custom themes:** Ships IDE-inspired and monochrome light/dark theme pairs plus JSON user themes in `themes/`, independent light/dark pairing, and configurable application accent color. Sheets and panels apply `.brevSheetAppearance(theme)`.
- **Window materials (macOS):** Optional window translucency (`Off`, `Sidebars only`, `Full windows`) with live opacity controls and strict respect for macOS `Reduce Transparency` (solid surfaces when enabled).

## Sender Avatars (Relaxed from Former ADR-0003)

- Cascading resolution chain in `packages/BrevAvatars/`: **Apple Contacts (opt-in) → in-memory cache → BIMI → Domain favicon → Gravatar → themed initials**.
- **SVG safety:** BIMI SVG payloads referencing external images/stylesheets are rejected before rendering so an avatar fetch can never leak secondary requests.
- **Relaxed default posture:** Keep **Gravatar** (which hashes sender email addresses to a third party) strictly opt-in, and surface clear first-run opt-in toggles in the **Privacy & Convenience Choices** walkthrough (re-openable anytime from **Settings → Privacy & Security → Privacy → Review Privacy & Convenience Choices…**) separating domain-only **BIMI / Domain favicons** from **Gravatar** so users can opt into richer sender logos without flipping any zero-network default silently.

## Multi-Source Workspace & Platform Ergonomics

- **Multi-source mail workspace:** Unified Inbox and per-account navigation over multiple heterogeneous backends, with source-owned operations, local Profiles (filtering visible accounts without signing out), Favourites above collapsible accounts, capability-gated sidebar folder context actions (create/rename/delete/empty trash), and provider-agnostic colored flags (`orange`, `red`, `purple`, `blue`, `yellow`, `green`, `gray`).
- **macOS visual identity (#405):** Brev keeps the native three-column structure but not Apple Mail's finish: coloured mailbox icons and label chips, account cards above the mailboxes, three-line rows with clock times, a title-sized mailbox name over the list, reader actions, the AI Sidebar button and Brev's own mailbox-sidebar toggle without the macOS 26 glass capsules (`sharedBackgroundVisibility(.hidden)`; the system toggle is removed with `toolbar(removing: .sidebarToggle)` on macOS 26 and the split view starts at `.all`, since SwiftUI equates `.automatic` with `.doubleColumn`), and the AI Sidebar on the mailbox sidebar's surface with its Sender / Mailbox chat tabs in the inspector's toolbar row, the sender shown as a card and an ask field anchored at the bottom. iOS/iPadOS keep the #398 presentation.
- On macOS, the Today smart view shows the digest until a message is selected. Empty mailboxes explain themselves in the list. The sender inspector follows the current message and mailbox chat can stay open across selections. The reader uses a bounded prose measure and preserves horizontal scrolling inside HTML code blocks.
- Focus Reading (⌃⌘R on macOS) temporarily hides adjacent panes while keeping the reader mounted. Escape closes Find first, then exits Focus Reading and restores the previous columns. Find in Message (⇧⌥⌘F) collects counts in reading order. Each plain message searches its prose and quoted replies together and publishes the complete set of results when the query is still current. Return and Shift-Return move between hits, including those in folded replies. Mailbox search and Forward retain their shortcuts.
- Each HTML document keeps a loading placeholder until its own first paint. With remote images enabled, local text can appear before images finish. A failed navigation or WebKit process exit gets one automatic retry. A second failure offers cached or locally extracted plain text and manual retry, with the same remote-content policy.
- Plain text reuses quote boundaries for the current body revision. Long messages prepare off the main actor and discard superseded results. Native font descriptors are read on the main actor in short batches before run formatting continues in the background. The reader can fold long, trailing reply history after original prose and reveals it while searching. Wide data tables scroll within the reading column and explicit sender alignment takes precedence over inferred currency alignment.
- **App icon (#408):** One paper-plane Icon Composer bundle per app (`Resources/AppIcon.icon`) that the system switches between light and dark artwork; tinted and clear modes keep only the plane. There is no in-app icon picker and no alternate icon. macOS 14–15 and iOS 17 use the light fallback `actool` emits, and Nightly (`AppIcon-Nightly.icon`) puts the same plane on an indigo background in light and dark. A flat `.appiconset` with the same name sits beside each bundle for Xcode older than 26, which cannot read `.icon` (pull-request CI builds with it); Xcode 26+ uses the bundle. Layers and the generator for bundles, Nightly artwork and flat sets live in `assets/app-icon/`; the sign-in brand mark is the `BrevAppIcon` image set in BrevMail.
- **macOS Settings (#405):** Settings uses the mail window's vocabulary, and its panes are built only from the shared pieces in `SettingsSectionComponents.swift`:
  - One surface per `SettingsGroup`; no cards inside it. Editable lists are `SettingsList` (flat rows, hairlines between), disclosures are `SettingsDisclosureRow`, and notes are an unboxed `SettingsInfoCallout`.
  - Buttons are `SettingsButton`, the compact `BrevButton`: `.primary` only for the action that saves or starts a setup, `.secondary` for the rest, `.destructive` (danger outline, no fill, so the red text keeps its contrast in every theme) for deleting more than a row. Deleting or moving one row is a flat `SettingsDeleteButton` or `SettingsIconButton`. A deletion that is slow or impossible to undo passes `confirmationTitle`.
  - `SettingsChipPicker` switches what is shown (a category's panes, rule sources, log filters); a segmented control or popup sets a value.
  - Colour means identity: category icons (`SettingsCategory.identityColor`), mailbox types and account badges (`SettingsAccountBadge`, from `MailIdentityColorPolicy`, so an account has one colour in both windows). Row symbols stay neutral.
  - iOS Settings stays a native `Form`; the shared pieces draw plain rows there.
- **macOS native craft:** Three-column layout, native menu bar and `NSToolbar`, single-key shortcuts (`J`/`K`, `E`, `H`, `R`), `⌘K` command palette, sequential Triage mode, detached reader/compose windows, and Apple Mail pointer-vs-keyboard focus semantics.
- **iPad & iPhone native craft:** Multi-window/auxiliary scene support on iPad (`UIWindowScene`), compact stacked reader and native sheets on iPhone, and Dynamic Type bounds on dense mail chrome so controls stay reachable and readable at accessibility text sizes without clipping.

## Home-Screen Widgets (`BrevWidgets`)

- `BrevMacWidgets` and `BrevMailWidgets` depend **only** on the lightweight `BrevWidgets` package—never `BrevBackend`, Realm, SQLite, or the network.
- The main app writes a sanitized, bounded JSON snapshot file into the shared App Group container (excluding sign-in codes and sensitive bodies); widgets render purely from that snapshot.

## Localization (`en` & `nb`)

- Every user-visible string uses Xcode String Catalogs (`Localizable.xcstrings`): `String(localized:)` / `Text(_:)` in app targets and `String(localized:bundle:.module)` / `Text(_:bundle:.module)` in SPM packages.
- Bare string literals in `Text`, `NSAlert`, `LocalizedError.errorDescription`, or accessibility labels are prohibited. Every shipped key carries both English (`en`) and Norwegian Bokmål (`nb`) translations without xcstringstool symbol collisions.
