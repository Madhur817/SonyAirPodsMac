#!/bin/bash
# Makes the release disk image from a built app and checks it.
#
#   packaging/dmg/make_dmg.sh <path/to/App.app> <out.dmg> [expected version]
#
# Called by .github/workflows/release.yml (the published .dmg) and build.yml
# (every push, so each build's artifact carries a disk image to try). Runs on
# macOS; needs Python 3.10 or newer, and fetches dmgbuild from PyPI into a
# virtual environment (pinned with hashes in requirements.txt).
#
# Opening the image shows a fixed 640 x 388 window, no toolbar or sidebar,
# with a background picture (background.png and @2x, drawn by
# make_background.py) of an arrow from the app to an Applications shortcut.
# dmgbuild writes that layout into the image's .DS_Store itself: no Finder
# or AppleScript, which are unreliable on CI runners. The image is UDZO
# (zlib level 9) with HFS+, so every supported macOS opens it.
#
# After building, the script mounts the image read-only, the way a user
# would, and checks it: the Applications shortcut, the app's code signature
# and version, and the window layout (check_dmg_layout.py).
set -euo pipefail

if [ "$#" -lt 2 ] || [ "$#" -gt 3 ]; then
  echo "usage: $0 <App.app> <out.dmg> [expected version]" >&2
  exit 64
fi
APP="${1%/}"
DMG="$2"
EXPECTED_VERSION="${3:-}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SETTINGS="$HERE/dmg_settings.py"

error() { echo "::error::$*" >&2; exit 1; }

[ -d "$APP" ] || error "No app at $APP"
APP_NAME="$(basename "$APP" .app)"
INFO="$APP/Contents/Info.plist"
plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$2" 2>/dev/null || true; }

# dmgbuild in its own virtual environment. /usr/bin/python3 can be too old,
# so take the newest Python 3.10+ on PATH.
VENV="${DMGBUILD_VENV:-${RUNNER_TEMP:-${TMPDIR:-/tmp}}/dmgbuild-venv}"
if [ ! -x "$VENV/bin/dmgbuild" ]; then
  PYTHON=""
  for candidate in python3.13 python3.12 python3.11 python3.10 python3; do
    if command -v "$candidate" >/dev/null &&
       "$candidate" -c 'import sys; sys.exit(sys.version_info < (3, 10))' 2>/dev/null; then
      PYTHON="$candidate"
      break
    fi
  done
  [ -n "$PYTHON" ] || error "dmgbuild needs Python 3.10 or newer"
  echo "Installing dmgbuild with $("$PYTHON" --version) into $VENV"
  "$PYTHON" -m venv "$VENV"
  "$VENV/bin/python" -m pip install --quiet --disable-pip-version-check \
    --only-binary :all: --require-hashes -r "$HERE/requirements.txt"
fi

# The volume icon is the app's own, when the build produced one.
ICON_FILE="$(plist CFBundleIconFile "$INFO")"
ICON=""
if [ -n "$ICON_FILE" ]; then
  ICON="$APP/Contents/Resources/${ICON_FILE%.icns}.icns"
  [ -f "$ICON" ] || ICON=""
fi

mkdir -p "$(dirname "$DMG")"
rm -f "$DMG"
# hdiutil now and then fails with "Resource busy" on CI runners.
for attempt in 1 2 3; do
  if "$VENV/bin/dmgbuild" -s "$SETTINGS" \
       -D app="$APP" -D background="$HERE/background.png" -D icon="$ICON" \
       "$APP_NAME" "$DMG"; then
    break
  fi
  rm -f "$DMG"
  [ "$attempt" -lt 3 ] || error "dmgbuild couldn't create the disk image"
  echo "dmgbuild failed; trying again"
  sleep $((attempt * 5))
done
hdiutil verify "$DMG"
FORMAT="$(hdiutil imageinfo -format "$DMG" 2>/dev/null || true)"
[ "$FORMAT" = "UDZO" ] || error "The disk image is $FORMAT, expected UDZO"

# Open the image the way a user would and check what's inside.
MOUNT="$(mktemp -d)"
hdiutil attach "$DMG" -readonly -nobrowse -noautoopen -mountpoint "$MOUNT" >/dev/null
trap 'hdiutil detach "$MOUNT" -force >/dev/null 2>&1 || true' EXIT
ls -la "$MOUNT"
[ "$(readlink "$MOUNT/Applications")" = "/Applications" ] || error "The disk image has no Applications shortcut"
codesign --verify --deep --verbose=2 "$MOUNT/$APP_NAME.app"
if [ -n "$EXPECTED_VERSION" ]; then
  VERSION="$(plist CFBundleShortVersionString "$MOUNT/$APP_NAME.app/Contents/Info.plist")"
  [ "$VERSION" = "$EXPECTED_VERSION" ] || error "The app in the disk image is version '$VERSION', expected $EXPECTED_VERSION"
fi
if [ -n "$ICON" ]; then
  [ -f "$MOUNT/.VolumeIcon.icns" ] || error "The disk image has no volume icon"
fi
"$VENV/bin/python" -I "$HERE/check_dmg_layout.py" "$MOUNT" "$APP_NAME" "$SETTINGS"
hdiutil detach "$MOUNT" >/dev/null
trap - EXIT
rmdir "$MOUNT" 2>/dev/null || true

echo "Made $DMG ($(du -h "$DMG" | cut -f 1))"
