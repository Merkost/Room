#!/bin/zsh
# Room's promise: nothing you pick is ever deleted. The known calls that could are listed in promise-calls.txt.
# Usage: scripts/check-promise.sh [Sources]
# Uses only what macOS ships, so it can't pass just because a tool is missing.
set -u
root="${1:-Sources}"
root="${root%/}"
list="${0:A:h}/promise-calls.txt"
if [[ ! -d "$root" || ! -r "$list" ]]; then
  print -ru2 -- "Missing $root or $list"
  exit 2
fi
# A file or folder that can't be read, or a broken pattern, must not look like "no match". Exit codes
# don't tell them apart through xargs or a pipeline, so anything written to stderr fails the check.
errors="$(mktemp)" || exit 2
trap 'code=$?; [[ -s "$errors" ]] && { cat -- "$errors" >&3; code=2 }; rm -f -- "$errors"; exit $code' EXIT
exec 3>&2 2>"$errors"
typeset -A names listed found
# Not plain rename: Room has functions of its own by that name.
names=(
  remove 'removeItem|replaceItem|replaceItemAt|removefile|unlink|unlinkat|rmdir|renameat|renamex_np|renameatx_np'
  trash 'trashItem|recycle'
)
comment='^[[:space:]]*//'
fail=0

while read -r line; do
  words=(${=line%%\#*})
  (( $#words )) || continue
  key="$words[1] ${words[2,-2]}"
  listed[$key]=$words[-1]
done < "$list"

# Matches are whole identifiers, split out first: BSD grep -ow drops matches after a near miss on the same line.
for group in ${(k)names}; do
  for f in ${(f)"$(find -H "$root" -type f -exec grep -IlE "$names[$group]" {} +)"}; do
    count=$(grep -vE "$comment" "$f" | grep -oE '[A-Za-z0-9_]+' | grep -cxE "$names[$group]")
    key="$group ${f#$root/}"
    (( count )) && found[$key]=$count
  done
done

keys=(${(k)listed} ${(k)found})
for key in ${(uo)keys}; do
  if (( ${found[$key]:-0} != ${listed[$key]:-0} )); then
    print -r -- "$key: ${found[$key]:-0} calls, ${listed[$key]:-0} listed"
    fail=1
  fi
done

# A command that removes things needs no call of its own.
find -H "$root" -type f -exec grep -IHnE '"(rm|/bin/rm|/usr/bin/rm|-rf|-delete|gc|prune|remove)"' {} + | grep -vE ':[0-9]+:[[:space:]]*//' | while read -r line; do
  print -r -- "removing argument $line"
  fail=1
done

exit $fail
