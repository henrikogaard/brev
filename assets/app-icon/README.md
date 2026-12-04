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

## Icon Composer bundles

Run from the repository root after changing a layer:

```sh
python3 assets/app-icon/generate-icon-bundles.py
```

It rewrites `apps/macOS/Resources/AppIcon.icon`,
`apps/iOS/Resources/AppIcon.icon` and
`apps/macOS/Resources/AppIcon-Nightly.icon`. Xcode compiles them with `actool`.

- Light mode shows the light layers and dark mode the dark layers. Tinted and
  clear modes show only the plane, on the system's background.
- Glass, specular highlights and translucency are off so the artwork is shown
  as drawn.
- macOS 14–15 and iOS 17 get the light icon from the fallbacks `actool` emits.
- Nightly shows the dark artwork in both appearances.

The README icon (`assets/icon.png`) is `light/full_masked.png` at 512 px, and
the sign-in screen uses the masked composites in
`packages/BrevMail/Sources/BrevMail/Resources/BrevBrandAssets.xcassets/BrevAppIcon.imageset`:

```sh
sips -Z 512 assets/app-icon/light/full_masked.png --out assets/icon.png
B=packages/BrevMail/Sources/BrevMail/Resources/BrevBrandAssets.xcassets/BrevAppIcon.imageset
sips -Z 512 assets/app-icon/light/full_masked.png --out $B/light.png
sips -Z 512 assets/app-icon/dark/full_masked.png --out $B/dark.png
```
