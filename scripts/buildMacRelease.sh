#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Local or dedicated signing Mac. Build the tracked commit with its locked dependencies.
set -euo pipefail
cd "$(dirname "$0")/.."
[[ "$(uname -s)/$(uname -m)" == Darwin/arm64 && "$(node -p process.arch)" == arm64 ]] ||
    { echo "Use an Apple Silicon Mac and arm64 Node." >&2; exit 1; }
[[ "$(node -p process.versions.node)" == "$(cat .nvmrc)" ]] ||
    { echo "Use Node $(cat .nvmrc)." >&2; exit 1; }
sha="$(git rev-parse --verify HEAD)"
if [[ "${GITHUB_ACTIONS:-}" == true ]]; then
    bash scripts/macRunnerGuard.sh
    [[ "$sha" == "$GITHUB_SHA" ]] || { echo 'Unexpected release checkout.' >&2; exit 1; }
    unset CSC_LINK CSC_KEY_PASSWORD APPLE_ID APPLE_APP_SPECIFIC_PASSWORD APPLE_TEAM_ID
    unset APPLE_API_KEY APPLE_API_KEY_ID APPLE_API_ISSUER
fi
changes="$(git status --porcelain --untracked-files=normal)"
[[ -z "$changes" ]] || { echo "Commit or set aside local changes before signing." >&2; exit 1; }
destination="$PWD/release/mac-$sha"
[[ ! -e "$destination" ]] || { echo "Already built: $destination" >&2; exit 1; }

unset SPARKLE_ED_PRIVATE_KEY GH_TOKEN GITHUB_TOKEN LA_APP_VERSION LA_BUILD_VERSION
export APPLE_KEYCHAIN_PROFILE="${APPLE_KEYCHAIN_PROFILE:-LyricsAdapter}"
export SPARKLE_KEYCHAIN_ACCOUNT="${SPARKLE_KEYCHAIN_ACCOUNT:-com.lyricsadapter.app.sparkle.xwsjjctz}"
export SPARKLE_PUBLIC_ED_KEY="$(node -p 'require("./scripts/macReleaseManifest.cjs").publicKey')"
node scripts/checkMacRelease.cjs

mkdir -p release
work="$(mktemp -d "$PWD/release/.mac-build.XXXXXXXX")"
trap 'rm -rf -- "$work"' EXIT
git archive "$sha" | tar -x -C "$work"
cd "$work"
npm ci
npm run native:rebuild:macos-statusbar
npm run build
node scripts/buildMacRecovery.cjs
node scripts/buildMacMigration.cjs
bash native/swiftui/Build.command --release --output-dir "$work/release"
node scripts/macReleaseManifest.cjs release "$sha"
mv release "$destination"
echo "Signed and notarized $sha in $destination. No GitHub upload."
