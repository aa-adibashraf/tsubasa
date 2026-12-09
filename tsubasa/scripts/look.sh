#!/bin/zsh
# Tsubasa over a Chrome browser window, on the main screen (for looking at it with
# the person; the window comes up on the screen in use).
#
#   tsubasa/scripts/look.sh [extra Helium flags]
#   PAGES=url,url,... tsubasa/scripts/look.sh
#   HELIUM=1 tsubasa/scripts/look.sh   the old Helium dev build (the base until 2026-11-25), with
#                                      its own dev profile
#
# Builds libtsubasa_mac (Tsubasa's native UI) first. Quit with ⌘Q, or: pkill -f out/Default/Tsubasa.app
set -e
here=${0:A:h}
source $here/../../chromium/env.sh
lib=$($here/../host/build.sh | tail -1)
# The dev build on ungoogled-chromium (Chromium 157), with its own dev profile (Helium's was made
# by 158: 157 would refuse it).
out=${UG_ROOT:-$TSUBASA_CHROMIUM/ungoogled-macos}/build/src/out/Default
profile="$HOME/Library/Application Support/com.adibashraf.tsubasa.ungoogled-dev"
base=ungoogled-chromium
if [[ -n $HELIUM ]]; then
  out=$TSUBASA_CHROMIUM/helium-macos/build/src/out/Default
  profile="$HOME/Library/Application Support/net.imput.helium.dev"
  base=Helium
fi
H=$out/Tsubasa.app/Contents/MacOS/Tsubasa
# Chrome hands a second launch on the same profile to the instance already
# running (with whatever it loaded then): quit the dev build first. Only the dev
# build's path matches; your everyday Helium is untouched.
if pgrep -f 'out/Default/Tsubasa.app/Contents/MacOS/Tsubasa' >/dev/null; then
  echo "look.sh: quitting the dev build that's still running"
  pkill -f 'out/Default/Tsubasa.app/Contents/MacOS/Tsubasa'
  for i in {1..40}; do pgrep -f 'out/Default/Tsubasa.app/Contents/MacOS/Tsubasa' >/dev/null || break; sleep 0.25; done
fi
echo "look.sh: $base built $(stat -f '%Sm' $out/libchrome_dll.dylib), libtsubasa_mac built $(stat -f '%Sm' $lib)"
# Which view takes each click goes to this log (for the agent to read).
log=$TSUBASA_CACHE/tsubasa-look.log
echo "look.sh: log in $log"
export TSUBASA_DEBUG_HIT=1
export TSUBASA_EXTENSIONS_DIR=${TSUBASA_EXTENSIONS_DIR:-$TSUBASA_CHROMIUM/tsubasa-extensions}
exec 2> $log
exec $H --user-data-dir="$profile" \
  --use-mock-keychain --disable-features=DialMediaRouteProvider,TabHoverCards,TabHoverCardImages --no-first-run \
  --tsubasa-browser \
  --tsubasa-pages=${PAGES:-https://news.ycombinator.com,https://en.wikipedia.org/wiki/Halftone,https://github.com/anomalyco/rune,https://www.youtube.com} \
  --tsubasa-ui=$lib "$@"
