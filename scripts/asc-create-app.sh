#!/bin/sh
# Registers the bundle id and creates the Broski App Store Connect record (iOS + macOS, universal
# purchase) on the joeblaudev account.   bun asc:create
#
# Apple only allows app-record creation with an Apple ID session (not an ASC API key), so fastlane
# asks for the password + 2FA the first time and caches the session. produce is idempotent.
#   APPLE_ID=…  TEAM_ID=…  APP_NAME="Broski AI" bun asc:create   to override.
set -e
APPLE_ID="${APPLE_ID:-joeblaudev@gmail.com}"
TEAM_ID="${TEAM_ID:-K78G42H4U2}"
APP_NAME="${APP_NAME:-Broski}"
BUNDLE=com.joeblau.broski
export FASTLANE_HIDE_CHANGELOG=1 FASTLANE_SKIP_UPDATE_CHECK=1 FASTLANE_OPT_OUT_USAGE=1

echo "── App Store Connect: \"$APP_NAME\" ($BUNDLE) on team $TEAM_ID as $APPLE_ID"
fastlane produce create \
  --username "$APPLE_ID" \
  --team_id "$TEAM_ID" \
  --app_identifier "$BUNDLE" \
  --app_name "$APP_NAME" \
  --sku "broski-$(date +%Y%m%d)" \
  --platforms ios,osx \
  --language en-US \
  || {
    echo "✖ produce failed. If the name is taken: APP_NAME=\"Broski Persona\" bun asc:create" >&2
    echo "  If 2FA loops: fastlane spaceauth -u $APPLE_ID, then retry." >&2
    exit 1
  }
echo "✓ $BUNDLE is registered and has an App Store Connect record."
