#!/bin/zsh
# Design gates for Room (18-BUILD-PLAN-AND-TESTS.md §6).
# Usage: scripts/check-design-gates.sh [--report|--counts] [Sources/RoomApp]
# --report prints violations above the per-file ceilings. --counts emits the raw ceiling format.
# Allowed exceptions: Sources/RoomApp/Design/ (RoomTokens and friends) and lines carrying `// design-gate: allow <reason>`.
set -u
mode=strict
if [[ "${1:-}" == --report || "${1:-}" == --counts ]]; then
  mode="${1#--}"
  shift
fi
root="${1:-Sources/RoomApp}"
root="${root%/}"
if [[ ! -d "$root" ]]; then
  print -ru2 -- "Missing source directory: $root"
  exit 2
fi
# A file or folder that can't be read, or a broken pattern, must not look like "no match". Exit codes
# don't tell them apart through xargs or a pipeline, so anything written to stderr fails the gates.
errors="$(mktemp)" || exit 2
findings=""
trap 'code=$?; [[ -s "$errors" ]] && { cat -- "$errors" >&3; code=2 }; rm -f -- "$errors" $findings; exit $code' EXIT
exec 3>&2 2>"$errors"
if [[ "$mode" != strict ]]; then
  findings="$(mktemp)" || exit 2
fi
fail=0
report() {
  if [[ "$mode" == strict ]]; then
    print -r -- "$1"
  else
    print -r -- "$1" >> "$findings"
  fi
  fail=1
}

# Before anything else, so no design run passes while a new call deletes files.
if [[ "$mode" != counts ]]; then
  zsh "${0:A:h}/check-promise.sh" "${0:A:h:h}/Sources" 2>&3 || exit $?
fi

files=(${(f)"$(find "$root" -name '*.swift' -not -path '*/Design/*' | sort)"})
if (( ! $#files )); then
  print -ru2 -- "No Swift files under $root"
  exit 2
fi
# One grep per rule over every file: a process per file and rule took minutes.
scan() {
  print -rN -- "${files[@]}" | xargs -0 grep -Hn "$@"
}
# Filters on a finding must look past "file:line:", or a file's name could decide them.
line=':[0-9]+:.*'
allow="${line}design-gate: allow"

# G1 literal fonts and sizes
scan -E '\.font\(\.system\(size:|Font\.system\(size:|\.system\(size: *[0-9]' | grep -vE "$allow" | while read -r l; do report "G1 literal font  $l"; done
# G2 literal colours and tints
scan -E 'Color\(red:|Color\(hue:|NSColor\(red:|NSColor\(srgbRed:|Color\(white:|\.tint\(Color\.|#[0-9A-Fa-f]{6}' | grep -vE "$allow" | while read -r l; do report "G2 literal colour $l"; done
scan -E '\.(green|orange|red|cyan|blue|purple|pink|yellow|mint|teal|indigo)\b' | grep -E "${line}(Color|tint|foreground|fill|stroke)" | grep -vE "$allow" | while read -r l; do report "G2 system hue    $l"; done
# G3 literal radii and opacity surfaces
scan -E 'cornerRadius: *[0-9]|\.opacity\(0\.0[0-9]+\)' | grep -vE "$allow" | while read -r l; do report "G3 literal shape $l"; done
# G4 ad-hoc animations
scan -E '\.smooth\(duration:|\.spring\(response:|\.easeInOut\(duration:|\.easeOut\(duration:|\.linear\(duration:' | grep -vE "$allow" | while read -r l; do report "G4 literal motion $l"; done
# G5 no tilt: rotation and 3D are banned except the spinner glyph
scan -E 'rotationEffect|rotation3DEffect|projectionEffect|transform3D|CATransform3D|\.rotate\(' | grep -vE "$allow spinner" | while read -r l; do report "G5 rotation      $l"; done
# G6 no browser
scan -iE 'chrome|chromium|WKWebView|SFSafariViewController' | grep -vE "$allow" | while read -r l; do report "G6 browser       $l"; done
# G7 reduce-motion recomputed outside RoomMotion
scan -E 'motionEnabled *&& *!reduceMotion' | while read -r l; do report "G7 motion policy $l (use @Environment(\\.roomMotion))"; done
# G9 Hide masking (PE-25): figures in masked views must go through RoomMaskable
files=(${(M)files:#(*Overview*|*Rooms*|*MenuBar*|*DiskMap*|*Caches*|*Receipt*|*History*|*/Views/Shell/*|*RoomRootView.swift|*RoomSheets.swift|*Developer*)})
if (( $#files )); then
  scan -E 'Text\((RoomFormat\.|.*formatted\(\.byteCount|.*ByteCountFormatter)' | grep -vE "${line}RoomMaskable" | grep -vE "$allow" | while read -r l; do report "G9 unmasked size $l (wrap in RoomMaskable)"; done
fi
# G10 debug-only affordances (AP-14, AP-15, MBF-6): the Trash and menu bar simulators must sit in a file guarded by #if DEBUG
grep -rlE 'Simulate Trash Emptied|RoomDebugTrashSimulator|RoomDebugMenuBarScenario' --include='*.swift' "$root" | while read -r f; do
  grep -q '^[[:space:]]*#if DEBUG[[:space:]]*$' "$f" || report "G10 debug-only     $f (wrap the simulator in #if DEBUG)"
done
# G8 Trash is never emptied (PR-15, CA-A6): whole tree, Design/ included, no allow escape
grep -rnE 'emptyTrash|empty (the )?trash|kAEEmptyTrash|"empty"' --include='*.swift' "$root" | grep -viE 'Text\(|String\(localized|//' | while read -r l; do report "G8 trash emptying $l"; done
if [[ "$mode" != strict ]]; then
  counts() {
    awk -v root="$root/" '{
      offset = index($0, root)
      if (offset == 0) next
      filename = substr($0, offset + length(root))
      sub(/:[0-9]+:.*/, "", filename)
      sub(/ \(wrap.*/, "", filename)
      print $1, filename
    }' "$findings" | sort | uniq -c | awk '{ count = $1; sub(/^ *[0-9]+ /, ""); print $0, count }'
  }
  if [[ "$mode" == counts ]]; then
    counts
    exit 0
  fi
  baseline="${0:A:h}/design-gate-baseline.txt"
  # The rule and file are everything before the last field: file names may hold spaces.
  counts | awk '
    /^#/ || NF < 3 { next }
    { found = $NF; key = $0; sub(/ +[0-9]+$/, "", key) }
    FILENAME != "-" { ceiling[key] = found; next }
    found > ceiling[key] {
      printf "%s: %d findings, ceiling %d\n", key, found, ceiling[key]
      failed = 1
    }
    END { exit failed }
  ' "$baseline" -
  exit $?
fi
[[ -s "$errors" ]] && exit 2
(( fail )) && { print "design gates: FAIL"; exit 1 } || { print "design gates: pass"; exit 0 }
