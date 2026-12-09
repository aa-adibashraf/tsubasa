#!/bin/zsh
# Copyright 2026 The Tsubasa Authors
# Use of this source code is governed by a GPL-3.0 license.
#
# The local update feed's server (a LaunchAgent; see updates-server.plist).
#   chromium/updates-server.sh install | remove | status
set -e
here=${0:A:h}
label=com.adibashraf.tsubasa.updates
agent=~/Library/LaunchAgents/$label.plist
case $1 in
  install)
    mkdir -p ~/Library/LaunchAgents
    sed "s|__HOME__|$HOME|g" $here/updates-server.plist > $agent
    launchctl bootout gui/$(id -u)/$label 2>/dev/null || true
    launchctl bootstrap gui/$(id -u) $agent
    echo "updates-server: serving ~/Library/Application Support/Tsubasa Updates at http://127.0.0.1:8790/"
    ;;
  remove)
    launchctl bootout gui/$(id -u)/$label 2>/dev/null || true
    rm -f $agent
    echo "updates-server: removed"
    ;;
  status)
    launchctl print gui/$(id -u)/$label 2>/dev/null | grep -E "state =|pid =" || echo "not loaded"
    curl -s -o /dev/null -w "feed: HTTP %{http_code}\n" http://127.0.0.1:8790/appcast.xml || true
    ;;
  *) echo "updates-server.sh install | remove | status" >&2; exit 2 ;;
esac
