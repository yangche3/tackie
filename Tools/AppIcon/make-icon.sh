#!/bin/bash
# Rebuilds Resources/AppIcon.icns, its preview PNG, and Sticker.png (the collapsed icon)
# from Tools/AppIcon/Icon.swift.
set -euo pipefail
cd "$(dirname "$0")"
TMP=$(mktemp -d)
swiftc -o "$TMP/render" Icon.swift main.swift
"$TMP/render" "$TMP/AppIcon.iconset" ../../Resources/Sticker.png
iconutil -c icns "$TMP/AppIcon.iconset" -o ../../Resources/AppIcon.icns
cp "$TMP/AppIcon.iconset/icon_512x512@2x.png" ../../Resources/AppIcon-preview.png
rm -rf "$TMP"
echo "Wrote Resources/AppIcon.icns"
