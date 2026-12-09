#!/bin/zsh
# Leave /Applications/Tsubasa.app as the only Tsubasa that macOS knows.
#
#   chromium/lsclean.sh            unregister every other copy, register the installed one
#   chromium/lsclean.sh --list     only print the copies macOS knows
#
# Every copy of the app has the same bundle id, so to macOS (Launch Services) each is "Tsubasa, the
# default browser". With Tsubasa not running, a clicked link starts whichever copy it prefers, and
# the build outputs (out/Default, out/Release) and dist/ copies have no Tsubasa UI inside: they open
# a plain Chromium window. Seen 2026-12-06: a link started out/Default a minute after an install.
# package.sh runs this after installing and ungoogled-build.sh after building; a copy launched with
# `open -a` (or looked at in Finder) is registered again, so run it after doing that too.
set -e
lsregister=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
installed=/Applications/Tsubasa.app

copies() {
  $lsregister -dump 2>/dev/null | awk '
    /^path:/ { sub(/^path: +/, ""); sub(/ \(0x[0-9a-f]+\)$/, ""); path = $0 }
    /^identifier: +com\.adibashraf\.tsubasa *$/ { print path }
  ' | sort -u
}

if [[ $1 == --list ]]; then
  copies
  exit 0
fi

unregister() {
  $lsregister -u "$1" >/dev/null 2>&1 && return 0
  # Some copies can't be scanned (the dev build's: -10814); a path with nothing at it can be
  # unregistered, so move the copy aside for a moment, unless it's running.
  [[ -d $1 ]] && ! pgrep -f "^$1/Contents/MacOS/" >/dev/null || return 1
  mv "$1" "$1.lsclean" || return 1
  $lsregister -u "$1" >/dev/null 2>&1
  mv "$1.lsclean" "$1"
  ! copies | grep -qxF "$1"
}

copies | while IFS= read -r app; do
  [[ $app == $installed ]] && continue
  if unregister "$app"; then
    echo "lsclean: unregistered $app"
  else
    echo "lsclean: could not unregister $app" >&2
  fi
done
if [[ -d $installed ]]; then
  $lsregister -f -R "$installed"
  echo "lsclean: registered $installed"
fi
