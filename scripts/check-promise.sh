#!/bin/zsh
# Room's promise: nothing you pick is ever deleted. Every call that could is listed in promise-calls.txt.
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
typeset -A names listed found
names=(
  remove 'removeItem|replaceItemAt|unlink|unlinkat|rmdir|renamex_np|renameatx_np'
  trash 'trashItem'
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
find -H "$root" -type f -exec grep -IHnE '"(rm|-rf|gc|prune|remove)"' {} + | grep -vE ':[0-9]+:[[:space:]]*//' | while read -r line; do
  print -r -- "removing argument $line"
  fail=1
done

exit $fail
