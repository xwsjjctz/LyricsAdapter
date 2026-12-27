#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-only
# Local ad-hoc packaging (default) or signed + notarized arm64 release build.
#
# Usage:
#   ./Build.command                                   # Build ad-hoc LyricsAdapter.app and open it
#   ./Build.command --package-only                    # Build ad-hoc LyricsAdapter.app without opening
#   ./Build.command --release --output-dir <dir>      # Build, Developer ID sign, notarize, DMG + ZIP + latest-mac.yml + appcast.xml
#   ./Build.command --release --unsigned --output-dir <dir>  # Build ad-hoc DMG only (no auto-update metadata)
set -euo pipefail
# Only the metadata signer needs this key. Keep it out of build tools and the assistant.
export -n SPARKLE_ED_PRIVATE_KEY
cd "$(dirname "$0")"

package_only=false
release_mode=false
unsigned_mode=false
output_dir=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --package-only)
            package_only=true
            shift
            ;;
        --release)
            release_mode=true
            package_only=true
            shift
            ;;
        --unsigned)
            unsigned_mode=true
            shift
            ;;
        --output-dir)
            [[ $# -ge 2 ]] || { echo "Missing argument for --output-dir" >&2; exit 1; }
            output_dir="$2"
            shift 2
            ;;
        *)
            echo "Unknown option: $1" >&2
            exit 1
            ;;
    esac
done

if [[ "${LA_SIGN_MODE:-}" == "release" ]]; then
    release_mode=true
    package_only=true
fi

# Resolve app version: LA_APP_VERSION > root package.json > Info.plist
app_version="${LA_APP_VERSION:-}"
if [[ -z "$app_version" && -f "../../package.json" ]] && command -v node >/dev/null 2>&1; then
    app_version="$(node -p 'require("../../package.json").version')"
fi
if [[ -z "$app_version" ]]; then
    app_version="$(plutil -extract CFBundleShortVersionString raw Info.plist)"
fi
build_version="${LA_BUILD_VERSION:-$app_version}"

if [[ "$release_mode" == true && "$unsigned_mode" == false ]]; then
    : "${SPARKLE_PUBLIC_ED_KEY:?Signed releases require a Sparkle public key}"
    if [[ -z "${SPARKLE_KEYCHAIN_ACCOUNT:-}" || ( "${GITHUB_ACTIONS:-}" == true && "${RUNNER_ENVIRONMENT:-}" != self-hosted ) ]]; then
        : "${SPARKLE_ED_PRIVATE_KEY:?Signed releases require a Sparkle signing key}"
    fi
fi

build_flags=(-c release --arch arm64 -Xswiftc -Osize -Xlinker -dead_strip)
if [[ -d Vendor ]]; then
    [[ -f Vendor/GRDB.swift/Package.swift && -f Vendor/melismakit/Package.swift ]]
    xcrun swift build "${build_flags[@]}"
else
    xcrun swift build "${build_flags[@]}" --disable-automatic-resolution
fi
bin="$(xcrun swift build -c release --arch arm64 --show-bin-path)"
app="$PWD/LyricsAdapter.app"
work="$(mktemp -d "$PWD/.build/package.XXXXXXXX")"

temp_keychain=""
orig_keychains=()
cleanup() {
    if [[ -n "$temp_keychain" ]]; then
        if [[ ${#orig_keychains[@]} -gt 0 ]]; then
            /usr/bin/security list-keychains -d user -s "${orig_keychains[@]}" >/dev/null 2>&1 || true
        fi
        /usr/bin/security delete-keychain "$temp_keychain" >/dev/null 2>&1 || true
    fi
    rm -rf "$work"
}
trap cleanup EXIT

staged="$work/LyricsAdapter.app"
resources="$staged/Contents/Resources"
mkdir -p "$staged/Contents/MacOS" "$resources/Covers"
install -m 755 "$bin/LyricsAdapter" "$staged/Contents/MacOS/LyricsAdapter"
xcrun strip -x "$staged/Contents/MacOS/LyricsAdapter"
cp Info.plist "$staged/Contents/Info.plist"
plutil -replace CFBundleShortVersionString -string "$app_version" "$staged/Contents/Info.plist"
plutil -replace CFBundleVersion -string "$build_version" "$staged/Contents/Info.plist"
if [[ "$release_mode" == true && "$unsigned_mode" == false ]]; then
    if [[ -z "${SPARKLE_ED_PRIVATE_KEY:-}" ]]; then
        sparkle_bin="$PWD/.build/artifacts/sparkle/Sparkle/bin"
        public_key="$("$sparkle_bin/generate_keys" --account "$SPARKLE_KEYCHAIN_ACCOUNT" -p)"
        [[ "$public_key" == "$SPARKLE_PUBLIC_ED_KEY" ]] || { echo 'Unexpected Sparkle public key' >&2; exit 1; }
    fi
    assistant="${output_dir:-$PWD/release}/LyricsAdapter-Migration-${app_version}-mac-arm64.zip"
    test -s "$assistant" || { echo "Build the signed migration assistant first." >&2; exit 1; }
    digest="$(shasum -a 256 "$assistant" | cut -d' ' -f1)"
    recovery="${output_dir:-$PWD/release}/LyricsAdapter-Recovery-${app_version}-mac-arm64.zip"
    test -s "$recovery" || { echo "Build the signed recovery player first." >&2; exit 1; }
    plutil -insert LARecoverySHA256 -string "$(shasum -a 256 "$recovery" | cut -d' ' -f1)" "$staged/Contents/Info.plist"
    plutil -insert LAMigrationSHA256 -string "$digest" "$staged/Contents/Info.plist"
    plutil -replace SUPublicEDKey -string "$SPARKLE_PUBLIC_ED_KEY" "$staged/Contents/Info.plist"
fi
cp Sources/LyricsAdapter/Covers/default.webp Sources/LyricsAdapter/Covers/wall-background.jpg Sources/LyricsAdapter/Covers/source-*.png "$resources/Covers/"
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
# SwiftPM checkouts are read-only. Squirrel.Mac removes quarantine from
# every extracted file before the swap and aborts on a read-only resource.
install -m 0644 "$vendor/GRDB.swift/LICENSE" "$resources/GRDB-LICENSE"
install -m 0644 "$vendor/melismakit/LICENSE" "$resources/MelismaKit-LICENSE"
install -m 0644 "$vendor/melismakit/NOTICE" "$resources/MelismaKit-NOTICE"

archive="$resources/CorrespondingSource.zip"
/usr/bin/zip -9Xq "$archive" Package.swift Build.command Info.plist LICENSE NOTICES.md README.md .gitignore \
    Packaging/{GRDB.swift,MelismaKit.swift,LyricsAdapter.entitlements,Migration/Relaunch.swift} AppAssets/{icon.png,LICENSE} \
    Sources/LyricsAdapter/*.swift Sources/StatusLyricsAppKit/*.m Sources/StatusLyricsAppKit/include/*.h \
    Sources/LyricsAdapter/Covers/default.webp Sources/LyricsAdapter/Covers/wall-background.jpg Sources/LyricsAdapter/Covers/source-*.png \
    Sources/LyricsAdapter/Resources/*.lproj/*.strings Tests/LyricsAdapterTests/*.swift
(cd "$sourceRoot"; find Vendor -type f | LC_ALL=C sort | /usr/bin/zip -9Xq "$archive" -@)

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
if [[ "$release_mode" == true && "$unsigned_mode" == false && -z "$sparkle" ]]; then
    echo 'Missing Sparkle.framework' >&2
    exit 1
fi
sparkleDst=""
if [[ -n "$sparkle" ]]; then
    frameworks="$staged/Contents/Frameworks"
    mkdir -p "$frameworks"
    cp -Rp "$sparkle" "$frameworks/"
    sparkleDst="$frameworks/Sparkle.framework"
    # macOS 仅适配 arm64：移除 Sparkle 的 x86_64 切片、编译期头文件与多余语言包。
    rm -rf "$sparkleDst/Headers" "$sparkleDst/PrivateHeaders" "$sparkleDst/Modules" \
        "$sparkleDst/Versions/B/Headers" "$sparkleDst/Versions/B/PrivateHeaders" "$sparkleDst/Versions/B/Modules"
    for lproj in "$sparkleDst/Versions/B/Resources/"*.lproj; do
        [[ -d "$lproj" ]] || continue
        case "$(basename "$lproj")" in
            Base.lproj|en.lproj|zh_CN.lproj|zh-Hans.lproj) ;;
            *) rm -rf "$lproj" ;;
        esac
    done
    while IFS= read -r -d '' macho; do
        archs="$(xcrun lipo -archs "$macho" 2>/dev/null || true)"
        if [[ "$archs" == *"arm64"* && "$archs" != "arm64" ]]; then
            xcrun lipo -thin arm64 "$macho" -output "$macho.arm64"
            mv "$macho.arm64" "$macho"
        fi
    done < <(find "$sparkleDst/Versions/B" -type f -perm -111 -print0)
    if ! xcrun otool -l "$staged/Contents/MacOS/LyricsAdapter" | grep -F "@executable_path/../Frameworks" >/dev/null; then
        xcrun install_name_tool -add_rpath "@executable_path/../Frameworks" "$staged/Contents/MacOS/LyricsAdapter"
    fi
fi

# Resolve signing identity & flags.
sign_identity="-"
sign_flags=(--force)
entitlements_file="$PWD/Packaging/LyricsAdapter.entitlements"

setup_release_signing() {
    if [[ -n "${CSC_LINK:-}" ]]; then
        [[ -n "${CSC_KEY_PASSWORD:-}" ]] || { echo "Missing CSC_KEY_PASSWORD for CSC_LINK." >&2; exit 1; }
        local p12="$work/cert.p12"
        if [[ -f "$CSC_LINK" ]]; then
            cp "$CSC_LINK" "$p12"
        else
            printf '%s' "$CSC_LINK" | base64 --decode > "$p12"
        fi
        temp_keychain="$work/signing.keychain-db"
        local kc_pass
        kc_pass="$(uuidgen)"
        while IFS= read -r line; do
            line="${line#"${line%%[![:space:]]*}"}"
            line="${line#\"}"
            line="${line%\"}"
            [[ -n "$line" ]] && orig_keychains+=("$line")
        done < <(/usr/bin/security list-keychains -d user)

        /usr/bin/security create-keychain -p "$kc_pass" "$temp_keychain"
        /usr/bin/security set-keychain-settings -lut 21600 "$temp_keychain"
        /usr/bin/security unlock-keychain -p "$kc_pass" "$temp_keychain"
        /usr/bin/security import "$p12" -P "$CSC_KEY_PASSWORD" -A -t cert -f pkcs12 -k "$temp_keychain" >/dev/null
        /usr/bin/security set-key-partition-list -S apple-tool:,apple:,codesign: -k "$kc_pass" "$temp_keychain" >/dev/null
        /usr/bin/security list-keychains -d user -s "$temp_keychain" "${orig_keychains[@]}"
        sign_identity="$(/usr/bin/security find-identity -v -p codesigning "$temp_keychain" \
            | awk -F'"' '/Developer ID Application:/ { print $2; exit }')"
    elif [[ -n "${LA_SIGN_IDENTITY:-}" ]]; then
        sign_identity="$LA_SIGN_IDENTITY"
    elif [[ -n "${CSC_NAME:-}" ]]; then
        sign_identity="$CSC_NAME"
    else
        sign_identity="$(/usr/bin/security find-identity -v -p codesigning \
            | awk -F'"' '/Developer ID Application:/ { print $2; exit }')"
    fi
    if [[ -z "$sign_identity" || "$sign_identity" == "-" ]]; then
        echo "No Developer ID Application signing identity found." >&2
        exit 1
    fi
    sign_flags=(--force --options runtime --timestamp)
    if [[ -n "$temp_keychain" ]]; then
        sign_flags+=(--keychain "$temp_keychain")
    fi
}

notarize_file() {
    local target="$1"
    local args=(notarytool submit "$target" --wait)
    if [[ -n "${APPLE_ID:-}" && -n "${APPLE_APP_SPECIFIC_PASSWORD:-}" && -n "${APPLE_TEAM_ID:-}" ]]; then
        args+=(--apple-id "$APPLE_ID" --password "$APPLE_APP_SPECIFIC_PASSWORD" --team-id "$APPLE_TEAM_ID")
    elif [[ -n "${APPLE_API_KEY:-}" && -n "${APPLE_API_KEY_ID:-}" && -n "${APPLE_API_ISSUER:-}" ]]; then
        args+=(--key "$APPLE_API_KEY" --key-id "$APPLE_API_KEY_ID" --issuer "$APPLE_API_ISSUER")
    else
        local profile="${APPLE_KEYCHAIN_PROFILE:-LyricsAdapter}"
        args+=(--keychain-profile "$profile")
        if [[ -n "${APPLE_KEYCHAIN:-}" ]]; then
            args+=(--keychain "$APPLE_KEYCHAIN")
        fi
    fi
    xcrun "${args[@]}"
}

if [[ "$release_mode" == true && "$unsigned_mode" == false ]]; then
    setup_release_signing
    # The old updater invokes this exact path in the new bundle. Keep only
    # the signed launcher, not Electron or a copy of Squirrel.framework.
    mkdir -p "$staged/Contents/Helpers" "$resources/LegacyUpdater/Resources"
    xcrun swiftc -parse-as-library -target arm64-apple-macos15 -Osize Packaging/Migration/Relaunch.swift \
        Sources/LyricsAdapter/{NativeUpdateVersion,ElectronUpdateCache}.swift \
        -o "$staged/Contents/Helpers/ShipIt"
    /usr/bin/codesign "${sign_flags[@]}" --sign "$sign_identity" "$staged/Contents/Helpers/ShipIt"
    ln -s ../../../Helpers/ShipIt "$resources/LegacyUpdater/Resources/ShipIt"
    ln -s ../Resources/LegacyUpdater "$staged/Contents/Frameworks/Squirrel.framework"
fi

if [[ -n "$sparkleDst" ]]; then
    find "$sparkleDst" -type d \( -name "*.xpc" -o -name "*.app" \) -print0 | while IFS= read -r -d '' item; do
        /usr/bin/codesign "${sign_flags[@]}" --sign "$sign_identity" "$item"
    done
    if [[ -f "$sparkleDst/Versions/B/Autoupdate" ]]; then
        /usr/bin/codesign "${sign_flags[@]}" --sign "$sign_identity" "$sparkleDst/Versions/B/Autoupdate"
    fi
    /usr/bin/codesign "${sign_flags[@]}" --sign "$sign_identity" "$sparkleDst"
fi

if [[ "$release_mode" == true && "$unsigned_mode" == false ]]; then
    /usr/bin/codesign "${sign_flags[@]}" --entitlements "$entitlements_file" --sign "$sign_identity" "$staged"
else
    /usr/bin/codesign --force --sign - "$staged"
fi
/usr/bin/codesign --verify --deep --strict "$staged"

if [[ "$release_mode" == true ]]; then
    out_dir="${output_dir:-$PWD/release}"
    mkdir -p "$out_dir"
    out_dir="$(cd "$out_dir" && pwd)"
    dmg_name="LyricsAdapter-${app_version}-mac-arm64.dmg"
    zip_name="LyricsAdapter-${app_version}-mac-arm64.zip"

    if [[ "$unsigned_mode" == false ]]; then
        notarize_zip="$work/notarize-app.zip"
        /usr/bin/ditto -c -k --keepParent "$staged" "$notarize_zip"
        notarize_file "$notarize_zip"
        xcrun stapler staple "$staged"
        xcrun stapler validate "$staged"
        /usr/sbin/spctl --assess --type execute --verbose=2 "$staged"

        # The assistant must recognize this signed parent and send an empty test
        # snapshot. No live settings or Keychain entries are read by this check.
        "$staged/Contents/MacOS/LyricsAdapter" --verify-electron-assistant "$assistant"

        # Publish ZIP after stapling so Squirrel.Mac & Sparkle receive a stapled .app.
        rm -f "$out_dir/$zip_name"
        /usr/bin/ditto -c -k --keepParent "$staged" "$out_dir/$zip_name"
        # Check the archive actually consumed by the old Electron client.
        handoff="$work/handoff"
        /usr/bin/ditto -x -k "$out_dir/$zip_name" "$handoff"
        test -x "$handoff/LyricsAdapter.app/Contents/Frameworks/Squirrel.framework/Resources/ShipIt"
        readonly_files="$(find "$handoff/LyricsAdapter.app" \( -type f -o -type d \) ! -perm -0200 -print)"
        if [[ -n "$readonly_files" ]]; then
            printf 'Squirrel.Mac cannot install read-only bundle entries:\n%s\n' "$readonly_files" >&2
            exit 1
        fi
        /usr/bin/codesign --verify --deep --strict "$handoff/LyricsAdapter.app"
    fi

    dmg_root="$work/dmg-root"
    mkdir -p "$dmg_root"
    cp -Rp "$staged" "$dmg_root/LyricsAdapter.app"
    ln -s /Applications "$dmg_root/Applications"
    rm -f "$out_dir/$dmg_name"
    /usr/bin/hdiutil create -volname "LyricsAdapter" -srcfolder "$dmg_root" \
        -ov -format UDZO "$out_dir/$dmg_name" >/dev/null

    if [[ "$unsigned_mode" == false ]]; then
        dmg_sign_flags=(--force --timestamp)
        if [[ -n "$temp_keychain" ]]; then
            dmg_sign_flags+=(--keychain "$temp_keychain")
        fi
        /usr/bin/codesign "${dmg_sign_flags[@]}" --sign "$sign_identity" "$out_dir/$dmg_name"
        notarize_file "$out_dir/$dmg_name"
        xcrun stapler staple "$out_dir/$dmg_name"
        xcrun stapler validate "$out_dir/$dmg_name"

        # Local release checks use Sparkle's signer without exporting the Keychain secret.
        signature=""
        if [[ -z "${SPARKLE_ED_PRIVATE_KEY:-}" ]]; then
            signature="$("$sparkle_bin/sign_update" --account "$SPARKLE_KEYCHAIN_ACCOUNT" -p "$out_dir/$zip_name")"
            test -n "$signature"
        fi
        SPARKLE_ED_PRIVATE_KEY="${SPARKLE_ED_PRIVATE_KEY:-}" node ../../scripts/generateMacUpdateMetadata.cjs \
            --ed-signature "$signature" \
            --dir "$out_dir" \
            --version "$app_version" \
            --build-version "$build_version" \
            --arch arm64 \
            --zip "$zip_name" \
            --dmg "$dmg_name"
        printf '已生成签名公证发布包：%s 与 %s\n' "$out_dir/$dmg_name" "$out_dir/$zip_name"
    else
        printf '已生成未签名 DMG：%s\n' "$out_dir/$dmg_name"
    fi
    exit 0
fi

if [[ -e "$app" || -L "$app" ]]; then
    existing_id="$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist" 2>/dev/null || true)"
    if [[ -L "$app" || ( "$existing_id" != "com.lyricsadapter.app" && "$existing_id" != "app.lyricsadapter.swiftui" ) ]]; then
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
if [[ "$package_only" == false ]]; then open "$app"; fi
