#!/bin/bash
# Fills in the Homebrew cask template for one release.
#
#   APP_NAME=<name> packaging/homebrew/render_cask.sh <version> <dmg sha256> <bundle id> <owner/repo> <out dir>
#
# Writes <out dir>/<token>.rb, where the token is the app name lowercased with
# spaces as dashes, and prints the token. release.yml publishes the result to
# <owner>/homebrew-tap; build.yml renders it from each build's disk image and
# lints it with `brew style` and `brew audit`.
set -euo pipefail

if [ "$#" -ne 5 ] || [ -z "${APP_NAME:-}" ]; then
  echo "usage: APP_NAME=<name> $0 <version> <sha256> <bundle id> <owner/repo> <out dir>" >&2
  exit 64
fi
VERSION="$1" SHA256="$2" BUNDLE_ID="$3" REPOSITORY="$4" OUT="$5"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# The one template here; its file name doesn't matter.
TEMPLATES=("$HERE"/*.rb)
if [ "${#TEMPLATES[@]}" -ne 1 ] || [ ! -f "${TEMPLATES[0]}" ]; then
  echo "::error::Expected exactly one cask template in packaging/homebrew/" >&2
  exit 1
fi
TOKEN=$(printf '%s' "$APP_NAME" | tr '[:upper:] ' '[:lower:]-')
CASK="$OUT/$TOKEN.rb"
mkdir -p "$OUT"
{
  echo "# Written by the release workflow of https://github.com/$REPOSITORY; the next release replaces it."
  # Drop the template's own header comment, fill in the placeholders.
  sed -e '/^#/d' \
      -e "s|__CASK_TOKEN__|$TOKEN|g" \
      -e "s|__APP_NAME__|$APP_NAME|g" \
      -e "s|__VERSION__|$VERSION|g" \
      -e "s|__SHA256__|$SHA256|g" \
      -e "s|__BUNDLE_ID__|$BUNDLE_ID|g" \
      -e "s|__REPOSITORY__|$REPOSITORY|g" \
      "${TEMPLATES[0]}"
} > "$CASK"
if grep -n '__[A-Z0-9_]*__' "$CASK" >&2; then
  echo "::error::The cask still has placeholders (listed above)" >&2
  exit 1
fi
if command -v ruby >/dev/null; then ruby -c "$CASK" >&2; fi
echo "$TOKEN"
