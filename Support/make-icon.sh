#!/bin/bash
# Regenera Support/AppIcon.icns a partir de Support/make-icon.swift
set -euo pipefail
cd "$(dirname "$0")"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
SET="$TMP/AppIcon.iconset"
mkdir "$SET"

swift make-icon.swift "$TMP/icon.png"
for size in 16 32 128 256 512; do
    sips -z $size $size "$TMP/icon.png" --out "$SET/icon_${size}x${size}.png" >/dev/null
    double=$((size * 2))
    sips -z $double $double "$TMP/icon.png" --out "$SET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$SET" -o AppIcon.icns
cp "$TMP/icon.png" icon-preview.png
echo "Icono generado: Support/AppIcon.icns"
