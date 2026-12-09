#!/bin/zsh
# Copyright 2026 The Tsubasa Authors
# Use of this source code is governed by a GPL-3.0 license.
#
# Chromium's weekly security releases (point releases), in place: the build stays incremental.
#
#   chromium/point-release.sh --check      is there a newer ungoogled-chromium tag? (prints it)
#   chromium/point-release.sh              update the tree to the newest tag, build, package
#   chromium/point-release.sh --auto       the same, for the daily LaunchAgent: only on AC power,
#                                          and a new major version only gets a notification
#   --tag T            a given tag instead of the newest (same major version)
#   --prepare-only     stop after updating the tree (nothing built)
#   --dry-run          prepare the fresh tree and list what would change; the live tree is untouched
#
# How: the new source is prepared from scratch in a tree beside the live one (ungoogled-prep.sh,
# Tsubasa's patches, names and icons), then copied over the live tree by content (rsync -c): only
# files whose bytes changed get a new mtime, so ninja rebuilds just what the release touched. The
# toolchain, the build output and the built tools (bindgen, crubit) are left alone; a release that
# moves the clang or Rust revision stops here (that is the major-version procedure,
# tsubasa/docs/chromium-updates.md).
#
# Installing is never done here: the result is dist/<time>/Tsubasa.app, and a notification.
# Log: logs/point-release.log (by the LaunchAgent); state in logs/point-release.status.
set -u
repo=${0:A:h:h}
source $repo/chromium/env.sh
chromium=$TSUBASA_CHROMIUM
live=${UG_ROOT:-$chromium/ungoogled-macos}
next=$chromium/ungoogled-macos-next
logs=$chromium/logs
statusfile=$logs/point-release.status
seenfile=$logs/point-release.seen
lock=$logs/point-release.lock
export PATH="/opt/homebrew/opt/python@3.13/libexec/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:$HOME/.nvm/versions/node/v22.19.0/bin:$PATH"
mkdir -p $logs

check=false; auto=false; prepare_only=false; dry=false; want=""
while (( $# )); do
  case $1 in
    --check) check=true; shift ;;
    --auto) auto=true; shift ;;
    --prepare-only) prepare_only=true; shift ;;
    --dry-run) dry=true; shift ;;
    --tag) want=$2; shift 2 ;;
    *) echo "point-release.sh [--check|--auto] [--tag T] [--prepare-only|--dry-run]" >&2; exit 2 ;;
  esac
done

stamp() { date '+%Y-%m-%d %H:%M:%S'; }
step() { echo "\n=== $(stamp) $1 ===\n"; echo "$(stamp) $1" >> $statusfile; }
notify() { osascript -e "display notification \"$1\" with title \"Tsubasa: Chromium update\"" 2>/dev/null; }
fail() { step "FAILED: $1"; notify "Stopped: $1"; rm -f $lock; exit 1; }

current=$(git -C $live/ungoogled-chromium describe --tags --exact-match 2>/dev/null) || { echo "no tag checked out in $live/ungoogled-chromium" >&2; exit 1; }
if [[ -z $want ]]; then
  want=$(git ls-remote --tags https://github.com/ungoogled-software/ungoogled-chromium.git |
    grep -oE 'refs/tags/[0-9]+\.[0-9.]+-[0-9]+$' | sed 's|refs/tags/||' | sort -V | tail -1)
  [[ -n $want ]] || { echo "couldn't list ungoogled-chromium's tags" >&2; exit 1; }
fi
major() { echo ${1%%.*}; }

if $check; then
  if [[ $want == $current ]]; then echo "up to date: $current"
  elif [[ $(major $want) != $(major $current) ]]; then echo "new major version: $want (tree: $current)"
  else echo "point release: $want (tree: $current)"; fi
  exit 0
fi
# A newer tag only: --tag can name the current one (a dry run of the whole path), never an older one.
if [[ $want != $current && $(printf '%s\n' $current $want | sort -V | tail -1) != $want ]]; then
  echo "$want is older than the tree's $current" >&2; exit 1
fi
if $auto && [[ $want == $current ]]; then echo "$(stamp) up to date: $current"; exit 0; fi
if [[ $(major $want) != $(major $current) ]]; then
  # Notify once per tag; the major-version procedure is done by hand.
  if [[ $(cat $seenfile 2>/dev/null) != $want ]]; then
    notify "Chromium $(major $want) is out ($want): a major update, see docs/chromium-updates.md"
    echo $want > $seenfile
  fi
  echo "new major version $want: not done in place" >&2
  exit 0
fi
if $auto && ! pmset -g batt | grep -q "AC Power"; then echo "on battery: later"; exit 0; fi
if [[ -e $lock ]] && kill -0 $(cat $lock) 2>/dev/null; then echo "already running (pid $(cat $lock))" >&2; exit 1; fi
if pgrep -f "ninja -C out/" >/dev/null; then echo "a build is running: later" >&2; exit 1; fi
echo $$ > $lock
: > $statusfile
step "$current → $want"

step "a fresh tree for $want ($next)"
rm -rf $next
git clone -q $live $next || fail "clone of the macOS tree"
git -C $live/ungoogled-chromium fetch -q --tags origin || fail "fetching ungoogled-chromium's tags"
git clone -q $live/ungoogled-chromium $next/ungoogled-chromium || fail "clone of ungoogled-chromium"
git -C $next/ungoogled-chromium checkout -q $want || fail "checkout $want"
mkdir -p $next/build
ln -s $live/build/download_cache $next/build/download_cache  # the toolchain archives, shared

step "source: download, prune, ungoogled + macOS patches, domain substitution (ungoogled-prep.sh)"
UG_ROOT=$next zsh $repo/chromium/ungoogled-prep.sh || fail "prep (logs/ungoogled-macos-next-prep.status)"

for f in tools/clang/scripts/update.py:CLANG_REVISION tools/rust/update_rust.py:RUST_REVISION; do
  a=$(grep "^${f#*:} = " $live/build/src/${f%%:*}); b=$(grep "^${f#*:} = " $next/build/src/${f%%:*})
  [[ $a == $b ]] || fail "$want moves the toolchain (${f#*:}): do it as a major update"
done

step "Tsubasa's patches"
out=$(cd $next/build/src && QUILT_PATCHES=$repo/chromium/patches quilt push -a 2>&1)
rc=$?; echo $out
(( rc == 0 )) || fail "a Tsubasa patch doesn't apply on $want: $(echo $out | grep -m1 '^Applying patch')"
if echo $out | grep -q "with fuzz"; then
  fail "a Tsubasa patch applies only with fuzz on $want (check and refresh it): $(echo $out | awk '/^Applying patch/ {p=$3} /with fuzz/ {print p; exit}')"
fi

step "names and icons"
UG_ROOT=$next zsh -c "source $repo/tsubasa/scripts/dev.sh && ug brand" || fail "branding"

step "into the live tree by content (only changed files get a new mtime)"
excludes=(--exclude=/out/ --exclude=/third_party/llvm-build/ --exclude=/third_party/rust-toolchain/
  --exclude=/third_party/rust-toolchain-intermediate/ --exclude=/third_party/node/mac_arm64/
  --exclude=/third_party/devtools-frontend/src/node_modules/esbuild)
changes=$logs/point-release-$want.changes
if $dry; then
  rsync -rlpc --dry-run --itemize-changes $excludes $next/build/src/ $live/build/src/ > $changes
  echo "would change or add: $(grep -c '^>f' $changes) files (list: $changes); fresh tree kept in $next"
  step "dry run done"; rm -f $lock; exit 0
fi
# No -t: a copied file gets the time of the copy, newer than every output, so ninja sees it.
rsync -rlpc --itemize-changes $excludes $next/build/src/ $live/build/src/ > $changes || fail "copying into the live tree"
# Files the release removed stay (nothing in gn globs; deleting could take built tools with them).
rsync -rlpc --dry-run --delete --itemize-changes $excludes $next/build/src/ $live/build/src/ |
  grep '^\*deleting' > $changes.gone
echo "changed or new: $(grep -c '^>f' $changes) files; left in place though gone from $want: $(wc -l < $changes.gone | tr -d ' ')"
git -C $live/ungoogled-chromium checkout -q $want || fail "checkout $want in the live tree"
cp $next/build/namesubs.tar.gz $next/build/domsubcache.tar.gz $live/build/ || fail "name/domain backups"
rm -rf $next
step "tree on $want"
if $prepare_only; then rm -f $lock; exit 0; fi

step "build (release, incremental)"
UG_ROOT=$live caffeinate -ims zsh $repo/chromium/ungoogled-build.sh --skip-tools --release || fail "the build (logs/ungoogled-build.status)"
step "package (not installed)"
pkg=$(UG_ROOT=$live zsh $repo/chromium/package.sh --no-install 2>&1 | tail -1)
echo $pkg
[[ $pkg == "package: "*"(signed, verified)" ]] || fail "packaging"
app=${${pkg#package: }% (signed, verified)}
step "DONE: $app ($want), ready to install"
notify "Chromium $want is built: $app. Install when Tsubasa is quit; publish with chromium/release.sh prepare, then publish, on the person's word."
rm -f $lock
