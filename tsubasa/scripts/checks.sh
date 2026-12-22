#!/bin/zsh
# Copyright 2026 The Tsubasa Authors
# Use of this source code is governed by a GPL-3.0 license.
#
# The test host's checks, five at a time, on the invisible bench display, watched: it fails if any
# window of theirs showed on the person's screen.
#
#   tsubasa/scripts/checks.sh OUT_DIR spacetest themetest …     (pictures and logs in OUT_DIR)
R=${0:A:h:h:h}; source $R/chromium/env.sh
O=$1; shift; mkdir -p $O; O=${O:A}
H=$CARGO_TARGET_DIR/host; B=$R/spike/tools/bench-display.sh
[[ $H/offscreen-watch -nt $R/tsubasa/scripts/offscreen-watch.m ]] ||
  clang -fobjc-arc -framework AppKit -o $H/offscreen-watch $R/tsubasa/scripts/offscreen-watch.m
$B start >/dev/null; trap "$B stop >/dev/null" EXIT
$H/offscreen-watch host/test_host > $O/watch.log & W=$!
# Zombies: a thing used after it has gone stops the check, instead of now and then the browser.
one() { NSZombieEnabled=YES perl -e 'alarm 60; exec @ARGV' $H/test_host $H/libtsubasa_mac.dylib --$1 --snap $O/$1 > $O/$1.log 2>&1; local e=$?
  local bad=$(grep -E "FAIL( |ED)" $O/$1.log | head -5); echo "$1 exit $e${bad:+ $bad}"; [[ $e == 0 && -z $bad ]] || touch $O/failed; }
rm -f $O/failed; i=0; jobs=()
for t in $@; do one $t & jobs+=$!; (( ++i % 5 == 0 )) && { wait $jobs; jobs=() }; done; (( $#jobs )) && wait $jobs
kill $W; wait $W; clean=$?; cat $O/watch.log; [[ -e $O/failed ]] && exit 1; exit $clean
