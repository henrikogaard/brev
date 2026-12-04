#!/usr/bin/env python3
"""Regenerates the Nightly artwork, the Icon Composer bundles and the flat app
icon sets from the layers in this folder.

Run from the repository root: python3 assets/app-icon/generate-icon-bundles.py
"""

import json
import os
import shutil
import subprocess

NONE = {"kind": "none", "opacity": 0.5}
NEUTRAL = {"kind": "neutral", "opacity": 0.5}


def specializations(light, dark, tinted):
    return [{"value": light}, {"appearance": "dark", "value": dark}, {"appearance": "tinted", "value": tinted}]


def layer(name, hidden):
    entry = {"glass": False, "image-name": f"{name}.png", "name": name}
    if len(set(hidden)) > 1:
        entry["hidden-specializations"] = specializations(*hidden)
    elif hidden[0]:
        entry["hidden"] = True
    return entry


def bundle(path, background="assets/app-icon", tinted_plane="light"):
    """Writes one .icon bundle that shows the light layers in light mode and the
    dark layers in dark mode. `background` is the folder holding the background
    layers; `tinted_plane` is the plane that takes the tint."""
    shutil.rmtree(path, ignore_errors=True)
    os.makedirs(f"{path}/Assets")
    groups = []
    # Front to back. Tinted and clear modes keep only the plane.
    for kind, in_tinted, shadow in [("plane", True, NEUTRAL), ("shadow", False, NONE), ("background", False, NONE)]:
        modes = {
            "light": (False, True, not (in_tinted and tinted_plane == "light")),
            "dark": (True, False, not (in_tinted and tinted_plane == "dark")),
        }
        layers = []
        for mode, hidden in modes.items():
            source = background if kind == "background" else "assets/app-icon"
            shutil.copyfile(f"{source}/{mode}/{kind}.png", f"{path}/Assets/{kind}-{mode}.png")
            layers.append(layer(f"{kind}-{mode}", hidden))
        groups.append({"layers": layers, "shadow": shadow, "specular": False,
                       "translucency": {"enabled": False, "value": 0.5}})
    document = {"fill": "automatic", "groups": groups, "supported-platforms": {"squares": "shared"}}
    with open(f"{path}/icon.json", "w") as file:
        json.dump(document, file, indent=2)
        file.write("\n")


subprocess.run(["swift", "assets/app-icon/derive-artwork.swift"], check=True)
bundle("apps/macOS/Resources/AppIcon.icon")
bundle("apps/macOS/Resources/AppIcon-Nightly.icon", background="assets/app-icon/nightly", tinted_plane="dark")
bundle("apps/iOS/Resources/AppIcon.icon")
