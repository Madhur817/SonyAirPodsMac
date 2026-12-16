# dmgbuild settings for the release disk image; make_dmg.sh passes them with
#   dmgbuild -s dmg_settings.py -D app=<.app> -D background=<background.png>
#            -D icon=<.icns or empty> <volume name> <out.dmg>
# dmgbuild runs this file with `defines` (the -D values) in scope. It writes
# the window layout into the image's .DS_Store itself, without Finder or
# AppleScript, which is why it works on CI runners.

import os.path

_app = defines["app"]  # noqa: F821 (provided by dmgbuild)
_app_name = os.path.basename(_app.rstrip("/"))

# The layout. Positions are icon centres in points from the top left of the
# window's content. make_background.py reads them to draw the arrow and pads:
# rerun it after changing them and commit both PNGs.
ICON_CENTRES = {
    _app_name: (160, 168),
    "Applications": (480, 168),
}
WINDOW_ORIGIN = (200, 140)
WINDOW_SIZE = (640, 388)   # with the title bar; the background is 640 x 400

format = "UDZO"
compression_level = 9
filesystem = "HFS+"

files = [_app]
symlinks = {"Applications": "/Applications"}
if defines.get("icon"):  # noqa: F821
    icon = defines["icon"]  # noqa: F821  (the volume icon: the app's own)

# background@2x.png next to it is found and joined into one HiDPI TIFF,
# stored as .background.tiff at the top of the image.
background = defines["background"]  # noqa: F821

window_rect = (WINDOW_ORIGIN, WINDOW_SIZE)
default_view = "icon-view"
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False
include_icon_view_settings = True
include_list_view_settings = False
arrange_by = None
show_icon_preview = False
show_item_info = False
label_pos = "bottom"
icon_size = 128
text_size = 13
icon_locations = ICON_CENTRES
