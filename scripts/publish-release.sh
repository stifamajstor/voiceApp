#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
repo=stifamajstor/voiceApp
commit=$(git rev-parse HEAD)
[[ "${GITHUB_REF:-}" == refs/heads/main && "${GITHUB_SHA:-}" == "$commit" && "${GITHUB_REPOSITORY:-}" == "$repo" ]] ||
    { echo "Refusing to publish outside the main release job" >&2; exit 1; }

plist=build/VoiceApp.app/Contents/Info.plist
version=$(plutil -extract CFBundleShortVersionString raw "$plist")
build=$(plutil -extract CFBundleVersion raw "$plist")
tag="v$version"
if git show-ref --verify --quiet "refs/tags/$tag" && [[ "$(git rev-parse "$tag^{commit}")" != "$commit" ]]; then
    echo "$tag points to a different commit" >&2
    exit 1
fi
out=build/release
swift scripts/verify-update.swift "$out" "$version" "$build" "$repo"
assets=("$out/VoiceApp-$version.zip" "$out/VoiceApp-$version.dmg" "$out/appcast.xml")

# Older jobs may finish after a newer merge. Keep Sparkle pointing at the newest build.
latest=$(gh api "repos/$repo/releases/latest" --jq .tag_name)
mark_latest=true
if [[ "$latest" == "$tag" || "$(printf '%s\n' "$latest" "$tag" | sort -V | tail -1)" != "$tag" ]]; then
    mark_latest=false
fi

if release=$(gh release view "$tag" --repo "$repo" --json isDraft,targetCommitish); then
    [[ "$(jq -r .targetCommitish <<<"$release")" == "$commit" ]] ||
        { echo "$tag belongs to a different commit" >&2; exit 1; }
    if [[ "$(jq -r .isDraft <<<"$release")" == false ]]; then
        echo "$tag is already published"
        exit 0
    fi
    gh release upload "$tag" --repo "$repo" --clobber "${assets[@]}"
    gh release edit "$tag" --repo "$repo" --draft=false --latest="$mark_latest"
else
    gh release create "$tag" --repo "$repo" --target "$commit" --title "VoiceApp $version" \
        --generate-notes --latest="$mark_latest" "${assets[@]}"
fi
