#!/bin/zsh
# Packages a direct-edition release: signed, notarized, zipped, with the feed that Room reads for updates.
# Nothing is uploaded. The last lines print the command that publishes it.
set -euo pipefail

usage() {
    cat <<'USAGE'
Usage: release-direct.sh <tag> <output-directory> [release-notes.md]

  <tag>                GitHub release tag the files will be uploaded to, such as v1.4.0
  <output-directory>   a folder that does not exist yet

Environment:
  ROOM_SIGNING             certificate: a Developer ID identity in the keychain, notarized with notarytool
                           xcode: the account signed in to Xcode signs and notarizes in Apple's cloud
                           (default: certificate when the keychain holds one, otherwise xcode)
  ROOM_SIGN_IDENTITY       signing identity (default: the Developer ID Application identity for Room's team)
  ROOM_NOTARY_PROFILE      notarytool keychain profile (default: room-notary)
  ROOM_ALLOW_UNNOTARIZED=1 package without Apple's checks, signed for this Mac only
  ROOM_ED_KEY_FILE         update signing key file, instead of the "room" key in the keychain
USAGE
}

fail() { print -u2 -- "error: $1"; exit 1; }

[[ "${1:-}" == --help || "${1:-}" == -h ]] && { usage; exit 0; }
(( $# == 2 || $# == 3 )) || { usage >&2; exit 2; }
tag="$1"
output="${2:A}"
notes="${3:+${3:A}}"
[[ "$tag" =~ '^[A-Za-z0-9][A-Za-z0-9._-]*$' ]] || fail "'$tag' is not a plain release tag"
[[ ! -e "$output" ]] || fail "$output already exists; choose a new folder"
[[ -z "$notes" || -f "$notes" ]] || fail "no release notes at $notes"

source_dir="${0:A:h:h}"
info="$source_dir/Resources/Info.plist"
read_plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$2"; }
version="$(read_plist CFBundleShortVersionString "$info")"
build="$(read_plist CFBundleVersion "$info")"
feed="$(read_plist SUFeedURL "$info")"
team="$(read_plist teamID "$source_dir/scripts/ExportOptions-AppStore.plist")"
repository="https://github.com/Merkost/Room"

# Room offers an update only when its build number is higher than the one running.
published="$(curl -fsSL --max-time 30 "$feed" 2>/dev/null \
    | sed -nE 's:.*<sparkle\:version>([0-9]+)</sparkle\:version>.*:\1:p' | sort -n | tail -1 || true)"
if [[ -n "$published" ]] && (( build <= published )); then
    fail "build $build is not newer than the published build $published; raise CFBundleVersion in Resources/Info.plist"
fi

notarize=1
signing=""
if [[ "${ROOM_ALLOW_UNNOTARIZED:-}" == 1 ]]; then
    notarize=0
    identity="${ROOM_SIGN_IDENTITY:--}"
else
    identity="${ROOM_SIGN_IDENTITY:-$(security find-identity -v -p codesigning \
        | sed -nE "s/.*\"(Developer ID Application: [^\"]*\\($team\\))\".*/\1/p" | head -1)}"
    signing="${ROOM_SIGNING:-${${identity:+certificate}:-xcode}}"
    case "$signing" in
        certificate)
            [[ -n "$identity" ]] || fail "no Developer ID Application certificate for team $team in the keychain"
            profile="${ROOM_NOTARY_PROFILE:-room-notary}"
            xcrun notarytool history --keychain-profile "$profile" >/dev/null 2>&1 \
                || fail "notarytool cannot sign in with the '$profile' profile; run: xcrun notarytool store-credentials $profile" ;;
        xcode) identity=- ;;
        *) fail "ROOM_SIGNING is certificate or xcode" ;;
    esac
fi

work="$(mktemp -d "${TMPDIR:-/tmp}/Room-release.XXXXXX")"
trap 'rm -rf -- "$work"' EXIT
build_dir="${ROOM_BUILD_DIR:-$work/build}"
app="$work/app/Room.app"
hardened=0
[[ "$signing" == xcode ]] && hardened=1
ROOM_SIGN_IDENTITY="$identity" ROOM_HARDENED_RUNTIME=$hardened ROOM_BUILD_DIR="$build_dir" \
    zsh "$source_dir/scripts/build.sh" "$app"

# Xcode signs with the team's Developer ID, which Apple holds, then has Apple's notary service check the app.
notarize_with_xcode() {
    local archive="$work/Room.xcarchive" details="$work/Room.xcarchive/Info.plist" options="$work/export.plist"
    mkdir -p "$archive/Products/Applications"
    ditto "$app" "$archive/Products/Applications/Room.app"
    plutil -create xml1 "$details"
    plutil -insert ArchiveVersion -integer 2 "$details"
    plutil -insert Name -string Room "$details"
    plutil -insert SchemeName -string Room "$details"
    plutil -insert CreationDate -date "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$details"
    plutil -insert ApplicationProperties -dictionary "$details"
    plutil -insert ApplicationProperties.ApplicationPath -string Applications/Room.app "$details"
    plutil -insert ApplicationProperties.Architectures -json '["arm64"]' "$details"
    plutil -insert ApplicationProperties.CFBundleIdentifier -string "$(read_plist CFBundleIdentifier "$info")" "$details"
    plutil -insert ApplicationProperties.CFBundleShortVersionString -string "$version" "$details"
    plutil -insert ApplicationProperties.CFBundleVersion -string "$build" "$details"
    plutil -insert ApplicationProperties.Team -string "$team" "$details"
    plutil -create xml1 "$options"
    plutil -insert method -string developer-id "$options"
    plutil -insert destination -string upload "$options"
    plutil -insert teamID -string "$team" "$options"
    plutil -insert signingStyle -string automatic "$options"
    xcodebuild -exportArchive -archivePath "$archive" -exportOptionsPlist "$options" \
        -exportPath "$work/upload" -allowProvisioningUpdates \
        || fail "Xcode could not sign and upload the app; is the team's account signed in to Xcode?"
    print "Waiting for Apple to notarize..."
    local attempt
    for attempt in {1..80}; do
        if xcodebuild -exportNotarizedApp -archivePath "$archive" -exportPath "$work/notarized" >"$work/notary.log" 2>&1; then
            app="$work/notarized/Room.app"
            return
        fi
        if grep -qiE 'rejected|status: invalid' "$work/notary.log"; then
            cat "$work/notary.log" >&2
            fail "Apple did not accept the app"
        fi
        sleep 30
    done
    cat "$work/notary.log" >&2
    fail "Apple has not returned the notarized app yet"
}

if (( notarize )); then
    if [[ "$signing" == certificate ]]; then
        ditto -c -k --norsrc --noextattr --keepParent "$app" "$work/submission.zip"
        xcrun notarytool submit "$work/submission.zip" --keychain-profile "$profile" --wait | tee "$work/notary.log"
        grep -q 'status: Accepted' "$work/notary.log" || fail "Apple did not accept the app; see: xcrun notarytool log <id>"
        xcrun stapler staple "$app"
    else
        notarize_with_xcode
        identity="$(codesign -dvv "$app" 2>&1 | sed -nE 's/^Authority=(Developer ID Application: .*)$/\1/p' | head -1)"
        [[ "$identity" == *"($team)" ]] || fail "the app was not signed with team $team's Developer ID"
    fi
    xcrun stapler validate "$app"
    spctl --assess --type execute --verbose "$app"
    codesign --verify --deep --strict "$app"
fi

mkdir -p "$output"
name="Room-$version-macOS-arm64"
ditto -c -k --norsrc --noextattr --keepParent "$app" "$output/$name.zip"
notes_option="--generate-notes"
if [[ -n "$notes" ]]; then
    cp "$notes" "$output/$name.md"
    notes_option="--notes-file '$output/$name.md'"
fi

appcast_options=(--download-url-prefix "$repository/releases/download/$tag/" --link "$repository"
    --embed-release-notes --maximum-versions 1 --maximum-deltas 0 -o "$output/appcast.xml")
if [[ -n "${ROOM_ED_KEY_FILE:-}" ]]; then
    appcast_options+=(--ed-key-file "$ROOM_ED_KEY_FILE")
else
    appcast_options+=(--account room)
fi
"$build_dir/artifacts/sparkle/Sparkle/bin/generate_appcast" "${appcast_options[@]}" "$output"
grep -q 'sparkle:edSignature=' "$output/appcast.xml" || fail "the update was not signed; check the signing key"

print
print "Room $version ($build), signed with: $identity"
(( notarize )) || print "NOT NOTARIZED: for testing only."
print "Files are in $output"
print "To publish, as the latest release:"
print "  gh release create $tag '$output/$name.zip' '$output/appcast.xml' --repo Merkost/Room --latest $notes_option"
