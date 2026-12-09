#!/bin/sh
# Build Broski and launch it.   bun broski:ios | bun broski:ipad | bun broski:mac | bun broski:device
#   SIM="iPhone 17" bun broski:ios   picks a different simulator.
set -e
cd "$(dirname "$0")/.."
TARGET="${1:-mac}"
DD=build/DerivedData
xcodegen generate --quiet

case "$TARGET" in
  mac)
    xcodebuild -project Broski.xcodeproj -scheme Broski -configuration Debug \
      -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath "$DD" \
      -allowProvisioningUpdates -quiet build
    if pgrep -x Broski >/dev/null; then
      pkill -x Broski || true
      while pgrep -x Broski >/dev/null; do sleep 0.2; done
    fi
    open "$DD/Build/Products/Debug/Broski.app"
    ;;
  ios|ipad)
    if [ -z "$SIM" ]; then
      # Newest available iPhone / iPad Pro simulator.
      if [ "$TARGET" = ios ]; then PATTERN='iPhone [0-9]+ Pro \('; else PATTERN='iPad Pro 13-inch'; fi
      SIM="$(xcrun simctl list devices available | grep -E "$PATTERN" | tail -1 | sed -E 's/^ *(.*) \([0-9A-F-]{36}\).*/\1/')"
    fi
    UDID="$(xcrun simctl list devices available | grep -F "$SIM (" | head -1 | grep -oE '[0-9A-F-]{36}')"
    [ -n "$UDID" ] || { echo "✖ no simulator named \"$SIM\"" >&2; exit 1; }
    echo "▸ $SIM"
    xcrun simctl boot "$UDID" 2>/dev/null || true
    open -b com.apple.iphonesimulator --args -CurrentDeviceUDID "$UDID" 2>/dev/null || true
    xcodebuild -project Broski.xcodeproj -scheme Broski -configuration Debug \
      -destination "id=$UDID" -derivedDataPath "$DD" -quiet build
    xcrun simctl install "$UDID" "$DD/Build/Products/Debug-iphonesimulator/Broski.app"
    xcrun simctl launch --terminate-running-process "$UDID" com.joeblau.broski >/dev/null
    ;;
  device)
    # A connected iPhone/iPad. DEVICE="ᴀɪʀ" (name) or a UDID picks one; default: first available iPhone.
    LIST="$(xcrun devicectl list devices 2>/dev/null | grep physical | grep -E 'available|connected')"
    if [ -n "$DEVICE" ]; then LINE="$(echo "$LIST" | grep -F "$DEVICE" | head -1)"
    else LINE="$(echo "$LIST" | grep 'iPhone' | head -1)"; fi
    UDID="$(echo "$LINE" | grep -oE '[0-9A-F]{8}-[0-9A-F]{16}' | head -1)"
    [ -n "$UDID" ] || { echo "✖ no available device${DEVICE:+ matching \"$DEVICE\"} (unlock it and check it's paired)" >&2; exit 1; }
    echo "▸ $(echo "$LINE" | sed -E 's/ +[0-9A-F]{8}-.*//')"
    xcodebuild -project Broski.xcodeproj -scheme Broski -configuration Debug \
      -destination "id=$UDID" -derivedDataPath "$DD" -allowProvisioningUpdates -quiet build
    xcrun devicectl device install app --device "$UDID" "$DD/Build/Products/Debug-iphoneos/Broski.app" >/dev/null
    xcrun devicectl device process launch --terminate-existing --device "$UDID" com.joeblau.broski >/dev/null
    echo "✓ launched on device"
    ;;
  *)
    echo "usage: run.sh <ios|ipad|mac|device>" >&2; exit 1 ;;
esac
