#!/bin/sh
# Build Broski and launch it.   bun broski:ios | bun broski:ipad | bun broski:mac
#   SIM="iPhone 17" bun broski:ios   picks a different simulator.
#   Extra arguments go to the app: bun broski:ios -BroskiCharacter pawn -BroskiLive YES
#   OPENAI_API_KEY from .env (gitignored) is passed to the app for GPT Live.
set -e
cd "$(dirname "$0")/.."
TARGET="${1:-mac}"
[ $# -gt 0 ] && shift   # the rest are app launch arguments, e.g. -BroskiLive YES
DD=build/DerivedData
xcodegen generate --quiet
# Local secrets (gitignored), e.g. OPENAI_API_KEY for GPT Live; passed to the app's environment.
if [ -f .env ]; then set -a; . ./.env; set +a; fi

case "$TARGET" in
  mac)
    if ! xcodebuild -project Broski.xcodeproj -scheme Broski -configuration Debug \
      -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath "$DD" \
      -allowProvisioningUpdates -quiet build >/dev/null 2>&1; then
      # No signing identity for the project's team on this Mac: build ad hoc for local runs.
      echo "▸ team signing unavailable, building ad hoc"
      xcodebuild -project Broski.xcodeproj -scheme Broski -configuration Debug \
        -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath "$DD" -quiet build \
        CODE_SIGN_IDENTITY="-" CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=""
    fi
    if pgrep -x Broski >/dev/null; then
      pkill -x Broski || true
      while pgrep -x Broski >/dev/null; do sleep 0.2; done
    fi
    # Launch through LaunchServices so macOS treats Broski itself as the app using the microphone
    # (started from a terminal, the terminal's own permission would apply). `open --env NAME` alone
    # would set it empty, so the value goes along (briefly visible to local `ps`, like any env var).
    APP="$DD/Build/Products/Debug/Broski.app"
    if [ -n "${OPENAI_API_KEY:-}" ]; then
      open -n --env "OPENAI_API_KEY=$OPENAI_API_KEY" "$APP" --args "$@"
    else
      open -n "$APP" --args "$@"
    fi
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
    # simctl hands SIMCTL_CHILD_* variables to the app's environment.
    SIMCTL_CHILD_OPENAI_API_KEY="${OPENAI_API_KEY:-}" \
      xcrun simctl launch --terminate-running-process "$UDID" com.joeblau.broski "$@" >/dev/null
    ;;
  *)
    echo "usage: run.sh <ios|ipad|mac>" >&2; exit 1 ;;
esac
