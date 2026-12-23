#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Standalone local build. An ad-hoc signature is not a distribution identity.
set -euo pipefail
cd "$(dirname "$0")"
xcrun swift build -c release
bin="$(xcrun swift build -c release --show-bin-path)"
app="$PWD/LyricsAdapter.app"
work="$(mktemp -d "$PWD/.build/package.XXXXXXXX")"
trap 'rm -rf "$work"' EXIT
staged="$work/LyricsAdapter.app"
resources="$staged/Contents/Resources"
mkdir -p "$staged/Contents/MacOS" "$resources/Covers"
install -m 755 "$bin/LyricsAdapter" "$staged/Contents/MacOS/LyricsAdapter"
cp Info.plist "$staged/Contents/Info.plist"
cp Sources/LyricsAdapter/Covers/default.webp "$resources/Covers/"
cp LICENSE NOTICES.md "$resources/"
cp AppAssets/LICENSE "$resources/AppIcon-LICENSE"

# Include the matching source and build recipe, never local sessions or build products.
# The allowlist is intentional: do not zip the working directory recursively.
COPYFILE_DISABLE=1 /usr/bin/zip -Xq "$resources/CorrespondingSource.zip" \
    Package.swift Build.command Info.plist LICENSE NOTICES.md README.md .gitignore \
    AppAssets/{icon.png,LICENSE} Sources/LyricsAdapter/*.swift \
    Sources/LyricsAdapter/Covers/default.webp Tests/LyricsAdapterTests/*.swift

iconset="$work/AppIcon.iconset"
mkdir -p "$iconset"
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" AppAssets/icon.png --out "$iconset/icon_${size}x${size}.png" >/dev/null
    sips -z "$((size*2))" "$((size*2))" AppAssets/icon.png --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$resources/AppIcon.icns"
codesign --force --sign - "$staged"
codesign --verify --strict "$staged"
if [[ -e "$app" || -L "$app" ]]; then
    if [[ -L "$app" || "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist" 2>/dev/null)" != "app.lyricsadapter.swiftui" ]]; then
        echo "目标不是此原生播放器的应用包，未覆盖：$app" >&2
        exit 1
    fi
    mv "$app" "$work/old.app"
fi
if ! mv "$staged" "$app"; then
    if [[ -d "$work/old.app" ]]; then mv "$work/old.app" "$app"; fi
    exit 1
fi
printf '已生成：%s\n' "$app"
if [[ ${1:-} != --package-only ]]; then open "$app"; fi
