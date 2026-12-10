#!/bin/sh
# Imports a Cody chess avatar head into Broski:  bun piece pawn
#   GLB source: $CODY_AVATARS (defaults to ../chess/packages/content/blender/assets/avatar).
# Writes Packages/BroskiPersona/Sources/BroskiPersona/Resources/<Piece>.usdz and prints the body
# profile + eye anchors to paste into PersonaCharacter.swift.
set -e
cd "$(dirname "$0")/.."
PIECE="${1:?usage: import-piece.sh <pawn|rook|bishop|knight|queen|king> [cap] [split height]}"
SRC="${CODY_AVATARS:-../chess/packages/content/blender/assets/avatar}/$PIECE.glb"
NAME="$(echo "$PIECE" | awk '{ print toupper(substr($0, 1, 1)) substr($0, 2) }')"
OUT=Packages/BroskiPersona/Sources/BroskiPersona/Resources
TMP="$(mktemp -d)"
shift; swift scripts/import-piece.swift "$SRC" "$TMP/$NAME.usda" "$@"
usdcat --flatten "$TMP/$NAME.usda" -o "$TMP/$NAME.usdc"
rm -f "$OUT/$NAME.usdz"
usdzip "$OUT/$NAME.usdz" "$TMP/$NAME.usdc" >/dev/null
rm -rf "$TMP"
echo "✓ $OUT/$NAME.usdz ($(du -h "$OUT/$NAME.usdz" | cut -f1))"
