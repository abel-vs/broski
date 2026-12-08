#!/bin/sh
# Regenerates Broski's head: sculpt → Head.usda → Head.usdz (used by `bun head`).
set -e
cd "$(dirname "$0")/.."
OUT=Packages/BroskiPersona/Sources/BroskiPersona/Resources
TMP="$(mktemp -d)"
swift scripts/make-head.swift "$TMP/Head.usda"
usdcat --flatten "$TMP/Head.usda" -o "$TMP/Head.usdc"
rm -f "$OUT/Head.usdz"
usdzip "$OUT/Head.usdz" "$TMP/Head.usdc" >/dev/null
rm -rf "$TMP"
echo "✓ $OUT/Head.usdz ($(du -h "$OUT/Head.usdz" | cut -f1))"
