#!/usr/bin/env bash
# Run only on a fresh macOS runner, after compilation.
set -euo pipefail
[[ "${GITHUB_ACTIONS:-}" == true && "${RUNNER_ENVIRONMENT:-}" == github-hosted && "${GITHUB_REF:-}" == refs/heads/main ]] ||
    { echo "Signing requires the hosted main release job" >&2; exit 1; }
umask 077
dir=$(mktemp -d)
keychain="$dir/release.keychain-db"
cleanup() {
    security delete-keychain "$keychain" 2>/dev/null || true
    rm -rf "$dir"
}
trap cleanup EXIT

printf %s "${VOICEAPP_P12:?Missing certificate}" | base64 -D > "$dir/voiceapp.p12"
printf %s "${SPARKLE_PRIVATE_KEY:?Missing Sparkle key}" > "$dir/sparkle"
unset VOICEAPP_P12 SPARKLE_PRIVATE_KEY
password=$(openssl rand -hex 32)
security create-keychain -p "$password" "$keychain"
security unlock-keychain -p "$password" "$keychain"
security import "$dir/voiceapp.p12" -k "$keychain" -P '' -T /usr/bin/codesign
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$password" "$keychain" >/dev/null
security list-keychains -d user -s "$keychain" "$HOME/Library/Keychains/login.keychain-db"
SPARKLE_KEY_FILE="$dir/sparkle" scripts/release.sh --skip-build
