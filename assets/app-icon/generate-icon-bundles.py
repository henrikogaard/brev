#!/usr/bin/env python3
"""Regenerates the Icon Composer bundles from the layers in this folder.

Run from the repository root: python3 assets/app-icon/generate-icon-bundles.py
"""

import json
import os
import shutil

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


def bundle(path, adaptive):
    """Writes one .icon bundle. `adaptive` bundles show the light layers in light
    mode and the dark layers in dark mode; the others always show the dark layers."""
    shutil.rmtree(path, ignore_errors=True)
    os.makedirs(f"{path}/Assets")
    groups = []
    # Front to back. Tinted and clear modes keep only the plane.
    for kind, in_tinted, shadow in [("plane", True, NEUTRAL), ("shadow", False, NONE), ("background", False, NONE)]:
        if adaptive:
            modes = {
                "light": (False, True, not in_tinted),  # the brighter plane takes the tint
                "dark": (True, False, True),
            }
        else:
            modes = {"dark": (False, False, not in_tinted)}
        layers = []
        for mode, hidden in modes.items():
            shutil.copyfile(f"assets/app-icon/{mode}/{kind}.png", f"{path}/Assets/{kind}-{mode}.png")
            layers.append(layer(f"{kind}-{mode}", hidden))
        groups.append({"layers": layers, "shadow": shadow, "specular": False,
                       "translucency": {"enabled": False, "value": 0.5}})
    document = {"fill": "automatic", "groups": groups, "supported-platforms": {"squares": "shared"}}
    with open(f"{path}/icon.json", "w") as file:
        json.dump(document, file, indent=2)
        file.write("\n")


bundle("apps/macOS/Resources/AppIcon.icon", adaptive=True)
bundle("apps/macOS/Resources/AppIcon-Nightly.icon", adaptive=False)
bundle("apps/iOS/Resources/AppIcon.icon", adaptive=True)
