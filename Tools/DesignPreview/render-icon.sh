#!/bin/zsh
# Use the renderer shipped with Icon Composer, not the asset compiler named ictool.
set -euo pipefail
cd "$(dirname "$0")/../.."
developer="${DEVELOPER_DIR:-$(xcode-select -p)}"
[[ "$developer" == *.app ]] && developer="$developer/Contents/Developer"
renderer="$developer/../Applications/Icon Composer.app/Contents/Executables/ictool"
if [[ ! -x "$renderer" ]]; then
  echo "Select a full Xcode installation with Icon Composer to export icon previews." >&2
  exit 1
fi

sourceIcon="$PWD/Resources/AppIcon.icon"
out="$PWD/build/icon-preview"
mkdir -p "$out"
for generation in 26 27; do
  for appearance in Default Dark ClearLight ClearDark TintedLight TintedDark; do
    args=()
    if [[ "$appearance" == Tinted* ]]; then
      args=(--tint-color 0.60 --tint-strength 0.70)
    fi
    file="$out/macOS-$generation-$appearance.png"
    "$renderer" "$sourceIcon" --export-image --output-file "$file" \
      --platform macOS --design-generation "$generation" --rendition "$appearance" \
      --width 256 --height 256 --scale 1 "${args[@]}" >/dev/null
    [[ -s "$file" ]]
    printf '%s\n' "$file"
  done
done
