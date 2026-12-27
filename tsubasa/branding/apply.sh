#!/usr/bin/env bash
# Copies Tsubasa's icons over Helium's in a Chromium src tree. Run after `he setup`
# (or `he resources`), which puts Helium's own back.
#   tsubasa/branding/apply.sh $TSUBASA_WORK/chromium/ungoogled-macos/build/src
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
src="${1:?usage: apply.sh <chromium src>}"
n=0; skipped=()
while read -r from to; do
  to="${to%$'\r'}"  # (a Windows checkout)
  [[ -z "${from:-}" || "$from" == $'\r' || "$from" == \#* ]] && continue
  # Only replace files the tree has: a target missing from this Chromium (an icon added in a
  # later version, like 158's browser_logo.icon on ungoogled's 157) isn't built from anyway.
  if [[ ! -e "$src/$to" ]]; then skipped+=("$to"); continue; fi
  cp "$here/out/$from" "$src/$to"
  n=$((n+1))
done < "$here/resources.txt"
echo "Tsubasa branding: $n files copied into $src"
if ((${#skipped[@]})); then
  echo "skipped (not in this tree): ${skipped[*]}"
fi
