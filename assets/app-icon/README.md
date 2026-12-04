# App icon artwork

Brev's icon is a metal origami paper plane with a light and a dark version.

## Origin

The starting point was Henrik's concept render of the plane. The layers here
were reconstructed from it: the plane faces, folds and ridge highlights were
redrawn as separate layers, with the ridges rebuilt as anti-aliased vector
strokes measured from the render, and the background and cast shadow separated
out. The reconstruction scripts were one-off and are not part of the repository;
these 1024 px PNGs are the source of truth.

| File | Content |
| --- | --- |
| `light/`, `dark/` `background.png` | Full-bleed background |
| `shadow.png` | The plane's cast shadow, with alpha |
| `plane.png` | The plane, with alpha |
| `full.png` | Square composite of the three layers |
| `full_masked.png` | The composite masked to the app-icon squircle |
| `nightly/light/`, `nightly/dark/` | Generated Nightly `background.png`, `full.png` and `full_masked.png` |

## Nightly

Nightly keeps the release plane and shadow on an indigo background, so the two
apps can be told apart in light and in dark mode. `derive-artwork.swift` makes
the background from the release one: every pixel keeps its own luma, so the
brushed texture and lighting stay, and fixed per-channel offsets move it to
blue-violet. Tinted and clear modes drop the background and discard hue, so
there Nightly tints the darker plane and release the lighter one.

## Icon Composer bundles and flat icon sets

Run from the repository root after changing a layer:

```sh
python3 assets/app-icon/generate-icon-bundles.py
```

It needs `python3` and `swift`. It rewrites the Nightly artwork,
`apps/macOS/Resources/AppIcon.icon`, `apps/iOS/Resources/AppIcon.icon`,
`apps/macOS/Resources/AppIcon-Nightly.icon`, and the PNGs of the `.appiconset`
folders with the same names in the asset catalogs. Xcode compiles them with
`actool`.

- Xcode 26 and later use the `.icon` bundle. Older Xcode (pull-request CI on
  `macos-15`) cannot read it and builds from the flat `.appiconset`, which is the
  light composite: on the 824/1024 icon grid for macOS, full-bleed and opaque
  for iOS. Edit neither by hand.

- Light mode shows the light layers and dark mode the dark layers. Tinted and
  clear modes show only the plane, on the system's background.
- Glass, specular highlights and translucency are off so the artwork is shown
  as drawn.
- macOS 14–15 and iOS 17 get the light icon from the fallbacks `actool` emits.

The README icon (`assets/icon.png`) is `light/full_masked.png` at 512 px, and
the sign-in screen uses the masked composites in
`packages/BrevMail/Sources/BrevMail/Resources/BrevBrandAssets.xcassets/BrevAppIcon.imageset`:

```sh
sips -Z 512 assets/app-icon/light/full_masked.png --out assets/icon.png
B=packages/BrevMail/Sources/BrevMail/Resources/BrevBrandAssets.xcassets/BrevAppIcon.imageset
sips -Z 512 assets/app-icon/light/full_masked.png --out $B/light.png
sips -Z 512 assets/app-icon/dark/full_masked.png --out $B/dark.png
```
