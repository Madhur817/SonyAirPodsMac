#!/usr/bin/env python3
"""Checks the Finder window layout of a mounted release disk image.

    python3 -I check_dmg_layout.py <mount point> <app name> <dmg_settings.py>

Run by make_dmg.sh with dmgbuild's virtual environment (it needs ds_store and
mac_alias). It reads the image's .DS_Store and checks what dmgbuild should
have written: no toolbar, sidebar, status or path bar, the window size, icon
view with a picture background pointing at .background.tiff, and each icon
where dmg_settings.py puts it. It also checks that .background.tiff holds the
@1x and @2x pictures and that nothing else is visible in the window.
"""

import os
import struct
import sys

from ds_store import DSStore
from mac_alias import Alias


def fail(message):
    print(f"::error::Disk image layout: {message}")
    sys.exit(1)


def tiff_sizes(path):
    """(width, height) of each image in a TIFF, read from its IFDs."""
    with open(path, "rb") as f:
        data = f.read()
    order = {b"II": "<", b"MM": ">"}.get(data[:2])
    if order is None or struct.unpack(order + "H", data[2:4])[0] != 42:
        fail(f"{path} isn't a TIFF")
    sizes = []
    offset = struct.unpack(order + "I", data[4:8])[0]
    while offset and len(sizes) < 16:
        (count,) = struct.unpack(order + "H", data[offset:offset + 2])
        tags = {}
        for i in range(count):
            entry = data[offset + 2 + 12 * i: offset + 14 + 12 * i]
            tag, kind, _ = struct.unpack(order + "HHI", entry[:8])
            if tag in (256, 257):  # ImageWidth, ImageLength: SHORT or LONG
                value = struct.unpack(order + ("H" if kind == 3 else "I"), entry[8:10] if kind == 3 else entry[8:12])[0]
                tags[tag] = value
        sizes.append((tags.get(256), tags.get(257)))
        offset = struct.unpack(order + "I", data[offset + 2 + 12 * count: offset + 6 + 12 * count])[0]
    return sizes


def main():
    if len(sys.argv) != 4:
        sys.exit(__doc__)
    mount, app_name, settings_path = sys.argv[1:]
    app = app_name + ".app"

    # The layout dmgbuild was given, read from the same settings file.
    settings = {"defines": {"app": os.path.join(mount, app), "background": ""}}
    with open(settings_path, encoding="utf-8") as f:
        exec(compile(f.read(), settings_path, "exec"), settings, settings)

    visible = sorted(name for name in os.listdir(mount) if not name.startswith("."))
    if visible != sorted([app, "Applications"]):
        fail(f"expected only {app} and Applications in the window, found {visible}")

    background = os.path.join(mount, ".background.tiff")
    if not os.path.isfile(background):
        fail("no .background.tiff")
    sizes = tiff_sizes(background)
    width, height = sizes[0]
    if len(sizes) < 2 or sizes[1] != (2 * width, 2 * height):
        fail(f".background.tiff should hold a picture and its @2x version, has {sizes}")

    store_path = os.path.join(mount, ".DS_Store")
    if not os.path.isfile(store_path):
        fail("no .DS_Store, so Finder would use its default window")
    with DSStore.open(store_path, "r") as store:
        root = store["."]
        try:
            bwsp = root["bwsp"]
            icvp = root["icvp"]
        except KeyError as error:
            fail(f".DS_Store has no {error} record for the window")
        for key in ("ShowToolbar", "ShowSidebar", "ShowStatusBar", "ShowPathbar", "ShowTabView"):
            if bwsp.get(key):
                fail(f"the window shows {key[4:]}")
        (x, y), (w, h) = settings["window_rect"]
        if bwsp.get("WindowBounds") != f"{{{{{x}, {y}}}, {{{w}, {h}}}}}":
            fail(f"window bounds are {bwsp.get('WindowBounds')}, expected {settings['window_rect']}")
        # As wide as the window and at least as tall, so no blank strip shows.
        if width != w or height < h:
            fail(f"the {width} x {height} background doesn't fill the {w} x {h} window")
        if icvp.get("backgroundType") != 2:
            fail(f"the window has no picture background (backgroundType {icvp.get('backgroundType')})")
        target = Alias.from_bytes(icvp["backgroundImageAlias"]).target.filename
        if target != ".background.tiff":
            fail(f"the background points at {target!r}, not .background.tiff")
        if icvp.get("iconSize") != float(settings["icon_size"]):
            fail(f"icon size is {icvp.get('iconSize')}, expected {settings['icon_size']}")
        for name, expected in settings["icon_locations"].items():
            try:
                position = tuple(store[name]["Iloc"])
            except KeyError:
                fail(f"no position for {name}")
            if position != tuple(expected):
                fail(f"{name} is at {position}, expected {tuple(expected)}")

    print(f"Layout OK: {w} x {h} window without toolbar or sidebar, "
          f"{width} x {height} background with @2x, "
          + ", ".join(f"{name} at {tuple(pos)}" for name, pos in settings["icon_locations"].items()))


if __name__ == "__main__":
    main()
