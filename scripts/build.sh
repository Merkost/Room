#!/bin/zsh
set -euo pipefail
source_dir="${0:A:h:h}"
configuration="${ROOM_CONFIGURATION:-release}"
task_build_dir="${ROOM_BUILD_DIR:-${TMPDIR:-/tmp}/Room-build}"
app_destination="${1:-${source_dir:h}/Room.app}"
# "-" signs for this Mac only. A Developer ID identity also turns on the hardened runtime, ready to notarize.
sign_identity="${ROOM_SIGN_IDENTITY:--}"
if [[ "${ROOM_EDITION:-}" == store ]]; then
    print -u2 "error: build.sh packages the direct edition; use scripts/build-store.sh for the Store"
    exit 1
fi
task_bundle_stage="$(mktemp -d "${TMPDIR:-/tmp}/Room-bundle.XXXXXX")"
trap 'if [[ -d "$task_bundle_stage" ]]; then rm -r -- "$task_bundle_stage"; fi' EXIT
staged_app="$task_bundle_stage/Room.app"

swift build --package-path "$source_dir" --scratch-path "$task_build_dir" --configuration "$configuration" --product Room
binary_dir="$(swift build --package-path "$source_dir" --scratch-path "$task_build_dir" --configuration "$configuration" --show-bin-path)"
mkdir -p "$staged_app/Contents/MacOS" "$staged_app/Contents/Resources"
cp "$binary_dir/Room" "$staged_app/Contents/MacOS/Room"
resources="$binary_dir/Room_RoomApp.bundle/Contents/Resources"
if [[ ! -d "$resources" ]]; then
    resources="$binary_dir/Room_RoomApp.bundle"
fi
for localization in "$resources"/*.lproj(N/); do
    cp -R "$localization" "$staged_app/Contents/Resources/"
done
for asset in Fraunces-Variable.ttf OFL-Fraunces.txt; do
    if [[ ! -f "$resources/$asset" ]]; then
        print -u2 "error: $asset is missing from $resources; the display font and its licence must ship with the app"
        exit 1
    fi
    cp "$resources/$asset" "$staged_app/Contents/Resources/"
done
cp "$source_dir/Resources/Info.plist" "$staged_app/Contents/Info.plist"
# Shortcuts finds Room's actions through this file. Xcode makes it; a SwiftPM build has to ask for it.
build_config="${(C)configuration}"
objects="$task_build_dir/out/Intermediates.noindex/Room.build/$build_config/Room-p.build/Objects-normal/arm64"
if [[ ! -d "$objects" ]]; then
    print -u2 "error: compiler output for Shortcuts actions is missing at $objects"
    exit 1
fi
find "$objects" -name '*.swiftconstvalues' > "$task_bundle_stage/constvalues.txt"
find "$source_dir/Sources/RoomApp" -name '*.swift' > "$task_bundle_stage/sources.txt"
swiftc_path="$(xcrun --find swiftc)"
xcrun appintentsmetadataprocessor --output "$staged_app/Contents/Resources" \
    --toolchain-dir "${swiftc_path:h:h:h}" --module-name RoomApp --sdk-root "$(xcrun --show-sdk-path)" \
    --xcode-version "$(xcodebuild -version | awk '/Build version/ { print $3 }')" --platform-family macOS \
    --deployment-target 26.0 --target-triple arm64-apple-macos26.0 \
    --source-file-list "$task_bundle_stage/sources.txt" --swift-const-vals-list "$task_bundle_stage/constvalues.txt" \
    --force --quiet-warnings >/dev/null 2>&1
if [[ ! -f "$staged_app/Contents/Resources/Metadata.appintents/extract.actionsdata" ]]; then
    print -u2 "error: Shortcuts actions were not described; Room's App Intents would be missing"
    exit 1
fi
# Sparkle installs updates. Room is not sandboxed, so its sandbox helpers are left out.
mkdir -p "$staged_app/Contents/Frameworks"
sparkle="$staged_app/Contents/Frameworks/Sparkle.framework"
ditto "$binary_dir/Sparkle.framework" "$sparkle"
rm -r -- "$sparkle/Versions/B/XPCServices" "$sparkle/XPCServices"
cp "$task_build_dir/artifacts/sparkle/Sparkle/LICENSE" "$staged_app/Contents/Resources/LICENSE-Sparkle.txt"
# Replace the build folder's search paths, which name this Mac, with the one inside the app.
binary="$staged_app/Contents/MacOS/Room"
for rpath in ${(f)"$(otool -l "$binary" | awk '/LC_RPATH/ { getline; getline; sub(/^ *path /, ""); sub(/ \(offset [0-9]+\)$/, ""); print }')"}; do
    if [[ "$rpath" == /Users/* || "$rpath" == /private/* || "$rpath" == /var/* ]]; then
        install_name_tool -delete_rpath "$rpath" "$binary"
    fi
done
install_name_tool -add_rpath @executable_path/../Frameworks "$binary"
# Debug symbols name this Mac's source folders.
strip -S "$binary"
# The Icon Composer document gives macOS 26 its layered icon with dark, tinted and clear appearances.
if xcrun --find actool >/dev/null 2>&1; then
    xcrun actool "$source_dir/Resources/Room.icon" --compile "$staged_app/Contents/Resources" --platform macosx \
        --minimum-deployment-target 26.0 --app-icon Room --target-device mac \
        --output-partial-info-plist "$task_bundle_stage/icon-info.plist" >/dev/null
else
    cp "$source_dir/Resources/Room.icns" "$staged_app/Contents/Resources/Room.icns"
fi
xattr -cr "$staged_app"
sign_options=(--force --sign "$sign_identity")
if [[ "$sign_identity" != - ]]; then
    sign_options+=(--options runtime --timestamp)
elif [[ "${ROOM_HARDENED_RUNTIME:-}" == 1 ]]; then
    # For Xcode to sign again later: it keeps the hardened runtime that notarizing needs.
    sign_options+=(--options runtime)
fi
# Inside out: each piece must be signed before what contains it.
for piece in "$sparkle/Versions/B/Autoupdate" "$sparkle/Versions/B/Updater.app" "$sparkle" "$staged_app"; do
    codesign "${sign_options[@]}" "$piece"
done
codesign --verify --deep --strict "$staged_app"
mkdir -p "${app_destination:h}"
ditto --norsrc --noextattr "$staged_app" "$app_destination"
ditto -c -k --norsrc --noextattr --keepParent "$staged_app" "${app_destination:r}-macOS.zip"
print "Built $app_destination"
print "Packaged ${app_destination:r}-macOS.zip"
