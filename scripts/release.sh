#!/usr/bin/env bash
# Prepare a signed release from HEAD without changing tracked files or creating a tag.
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ $# == 0 ]]; then
    SIGN_IDENTITY=- scripts/build-app.sh
elif [[ $# != 1 || $1 != --skip-build ]]; then
    echo "Usage: scripts/release.sh [--skip-build]" >&2
    exit 1
fi

REPO=stifamajstor/voiceApp
IDENTITY=9D5437F1B3C9A6814EA63449D6E57DDB29A02516
# First main commit after the last manual release cycle is 0.3.0, build 5.
BASE=e26fe9b6b709081c0a445d2f8f0d65871064bfcc
git merge-base --is-ancestor "$BASE" HEAD
COUNT=$(git rev-list --first-parent --count "$BASE"..HEAD)
[[ "$COUNT" -gt 0 ]] || { echo "No commits to release" >&2; exit 1; }
VERSION="0.3.$((COUNT - 1))"
BUILD=$((COUNT + 4))
OUT="$PWD/build/release"
ARCHIVE="$OUT/VoiceApp-$VERSION.zip"
SPARKLE=.build/artifacts/sparkle/Sparkle/bin

PLIST=build/VoiceApp.app/Contents/Info.plist
plutil -replace CFBundleShortVersionString -string "$VERSION" "$PLIST"
plutil -replace CFBundleVersion -string "$BUILD" "$PLIST"
scripts/sign-app.sh build/VoiceApp.app "$IDENTITY"
codesign --verify --deep --strict -R="identifier \"com.local.voiceapp\" and certificate leaf = H\"$IDENTITY\"" build/VoiceApp.app
scripts/make-dmg.sh --skip-build

rm -rf "$OUT"
mkdir -p "$OUT"
ditto -c -k --sequesterRsrc --keepParent build/VoiceApp.app "$ARCHIVE"
git log -1 --format=%s | sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g' > "$OUT/VoiceApp-$VERSION.html"

KEY=(--account voiceapp)
if [[ -n "${SPARKLE_KEY_FILE:-}" ]]; then
    KEY=(--ed-key-file "$SPARKLE_KEY_FILE")
fi
"$SPARKLE/generate_appcast" "${KEY[@]}" --embed-release-notes \
    --download-url-prefix "https://github.com/$REPO/releases/download/v$VERSION/" "$OUT"
swift scripts/verify-update.swift "$OUT" "$VERSION" "$BUILD" "$REPO"
mv "build/VoiceApp-$VERSION.dmg" "$OUT/"
echo "Prepared VoiceApp $VERSION (build $BUILD) in $OUT"
