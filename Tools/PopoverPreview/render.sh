#!/bin/bash
# Draws the menu bar popover for made-up headsets into PNGs (macOS only).
# Compiles RenderPopover.swift with the app's sources, minus the app's
# entry point, so it shows the popover exactly as the app builds it.
#
# Usage: Tools/PopoverPreview/render.sh <output directory>
set -euo pipefail
cd "$(dirname "$0")/../.."
OUT="${1:-popover-preview}"
BUILD="$(mktemp -d)"
trap 'rm -rf "$BUILD"' EXIT

SOURCES=()
while IFS= read -r -d '' file; do
    SOURCES+=("$file")
done < <(find OpenSoundLink -name '*.swift' ! -name 'OpenSoundLinkApp.swift' -print0)

xcrun swiftc -parse-as-library -swift-version 5 -Onone \
    -target "$(uname -m)-apple-macos13.0" \
    -module-name OpenSoundLink \
    -o "$BUILD/RenderPopover" \
    "${SOURCES[@]}" Tools/PopoverPreview/RenderPopover.swift
"$BUILD/RenderPopover" "$OUT"
