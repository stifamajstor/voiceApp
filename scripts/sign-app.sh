#!/usr/bin/env bash
set -euo pipefail

APP=${1:?Missing app path}
SIGN_IDENTITY=${2:?Missing signing identity}
BUNDLE_ID="com.local.voiceapp"

echo "==> Signing (identity: $SIGN_IDENTITY)"
# Sign nested code inside-out instead of --deep, which would stamp the app's identifier onto
# Sparkle's helpers.
SPARKLE="$APP/Contents/Frameworks/Sparkle.framework"
if [[ -d "$SPARKLE" ]]; then
    for nested in \
        "$SPARKLE/Versions/B/XPCServices/Installer.xpc" \
        "$SPARKLE/Versions/B/XPCServices/Downloader.xpc" \
        "$SPARKLE/Versions/B/Autoupdate" \
        "$SPARKLE/Versions/B/Updater.app" \
        "$SPARKLE"; do
        codesign --force --sign "$SIGN_IDENTITY" --preserve-metadata=entitlements "$nested"
    done
fi
codesign --force --sign "$SIGN_IDENTITY" --identifier "$BUNDLE_ID" "$APP"
codesign --verify --deep --strict "$APP"
