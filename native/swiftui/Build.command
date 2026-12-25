#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Standalone local build. An ad-hoc signature is not a distribution identity.
set -euo pipefail
cd "$(dirname "$0")"
if [[ -d Vendor ]]; then
    [[ -f Vendor/GRDB.swift/Package.swift && -f Vendor/melismakit/Package.swift ]]
    xcrun swift build -c release
else
    xcrun swift build -c release --disable-automatic-resolution
fi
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
cp -Rp Sources/LyricsAdapter/Resources/*.lproj "$resources/"
cp LICENSE NOTICES.md "$resources/"
cp AppAssets/LICENSE "$resources/AppIcon-LICENSE"

# Bundle.module must also work after the checkout and .build are removed.
for name in GRDB_GRDB MelismaKit_MelismaKit MelismaKit_MelismaBackground; do
    cp -Rp "$bin/$name.bundle" "$resources/"
done
test -s "$resources/MelismaKit_MelismaKit.bundle/Contents/Resources/Shaders/LyricsMetal.metal"
test -s "$resources/MelismaKit_MelismaBackground.bundle/Contents/Resources/Shaders/FluidBackdrop.metal"
test -s "$resources/GRDB_GRDB.bundle/Contents/Resources/PrivacyInfo.xcprivacy"

# Include the exact library sources and licenses, but not upstream fixtures,
# repository metadata or unrelated executables. Never archive this whole folder.
export COPYFILE_DISABLE=1
sourceRoot="$work/source"
mkdir -p "$sourceRoot/Vendor"
if [[ -d Vendor ]]; then
    # Rebuilding from a distributed source archive, without network or git.
    cp -p Vendor/Package.resolved "$sourceRoot/Vendor/Package.resolved"
    vendor="$PWD/Vendor"
else
    # A root SCM lock makes SwiftPM prefetch remotes even with local package paths.
    # Ship the exact upstream revisions as metadata inside Vendor instead.
    cp -p Package.resolved "$sourceRoot/Vendor/Package.resolved"
    vendor="$PWD/.build/checkouts"
    for package in GRDB.swift melismakit; do
        git -C "$vendor/$package" diff --quiet HEAD -- || exit 1
        revision="$(git -C "$vendor/$package" rev-parse HEAD)"
        grep -Fq "$revision" Package.resolved || exit 1
    done
fi
(
    cd "$vendor"
    find GRDB.swift/GRDB GRDB.swift/Sources/GRDBSQLite \
        melismakit/Sources/{MelismaModel,MelismaTTML,MelismaKit,MelismaBackground} \
        -type f \( -name '*.swift' -o -name '*.metal' -o -name '*.h' -o -name '*.modulemap' -o -name '*.xcprivacy' \) \
        -print | LC_ALL=C sort | tar -cf - -T - GRDB.swift/LICENSE melismakit/{LICENSE,NOTICE}
) | tar -xf - -C "$sourceRoot/Vendor"
cp -p Packaging/GRDB.swift "$sourceRoot/Vendor/GRDB.swift/Package.swift"
cp -p Packaging/MelismaKit.swift "$sourceRoot/Vendor/melismakit/Package.swift"
cp "$vendor/GRDB.swift/LICENSE" "$resources/GRDB-LICENSE"
cp "$vendor/melismakit/LICENSE" "$resources/MelismaKit-LICENSE"
cp "$vendor/melismakit/NOTICE" "$resources/MelismaKit-NOTICE"

archive="$resources/CorrespondingSource.zip"
/usr/bin/zip -Xq "$archive" Package.swift Build.command Info.plist LICENSE NOTICES.md README.md .gitignore \
    Packaging/{GRDB,MelismaKit}.swift AppAssets/{icon.png,LICENSE} Sources/LyricsAdapter/*.swift \
    Sources/StatusLyricsAppKit/*.m Sources/StatusLyricsAppKit/include/*.h \
    Sources/LyricsAdapter/Covers/default.webp Sources/LyricsAdapter/Resources/*.lproj/*.strings Tests/LyricsAdapterTests/*.swift
(cd "$sourceRoot"; find Vendor -type f | LC_ALL=C sort | /usr/bin/zip -Xq "$archive" -@)

iconset="$work/AppIcon.iconset"
mkdir -p "$iconset"
for size in 16 32 128 256 512; do
    sips -z "$size" "$size" AppAssets/icon.png --out "$iconset/icon_${size}x${size}.png" >/dev/null
    sips -z "$((size*2))" "$((size*2))" AppAssets/icon.png --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$iconset" -o "$resources/AppIcon.icns"
sparkle=""
if [[ -d "$bin/Sparkle.framework" ]]; then
    sparkle="$bin/Sparkle.framework"
elif [[ -d "$PWD/.build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework" ]]; then
    sparkle="$PWD/.build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework"
fi
if [[ -n "$sparkle" ]]; then
    frameworks="$staged/Contents/Frameworks"
    mkdir -p "$frameworks"
    cp -Rp "$sparkle" "$frameworks/"
    if ! otool -l "$staged/Contents/MacOS/LyricsAdapter" | grep -q "@executable_path/../Frameworks"; then
        install_name_tool -add_rpath "@executable_path/../Frameworks" "$staged/Contents/MacOS/LyricsAdapter"
    fi
    find "$frameworks/Sparkle.framework" -type d \( -name "*.xpc" -o -name "*.app" \) -print0 | while IFS= read -r -d '' item; do
        codesign --force --sign - "$item"
    done
    if [[ -f "$frameworks/Sparkle.framework/Versions/B/Autoupdate" ]]; then
        codesign --force --sign - "$frameworks/Sparkle.framework/Versions/B/Autoupdate"
    fi
    codesign --force --sign - "$frameworks/Sparkle.framework"
fi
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
