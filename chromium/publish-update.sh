#!/bin/zsh
# Copyright 2026 The Tsubasa Authors
# Use of this source code is governed by a GPL-3.0 license.
#
# Puts a packaged Tsubasa.app in the update feed: a zip of it and a signed appcast (Sparkle's
# EdDSA key, account "tsubasa", in the login keychain). The feed is a local folder for now; Sparkle
# only fetches over http(s), so installed copies read it from http://127.0.0.1:8790/ (something
# must serve the folder there; see tsubasa/docs/handoff-essentials.md § 3).
#
#   chromium/package.sh --identity "Developer ID Application: …" --no-install
#   chromium/publish-update.sh                      the newest dist/<time>/Tsubasa.app
#   chromium/publish-update.sh path/to/Tsubasa.app [--notarize]
#
# --notarize sends the app to Apple's notary service (keychain profile "tsubasa") and staples the
# ticket: needed once copies travel to other Macs (a local feed's downloads aren't quarantined).
set -e
here=${0:A:h}
source $here/env.sh
sparkle=$TSUBASA_CHROMIUM/vendor/Sparkle-2.10.1
feed_dir=${TSUBASA_FEED_DIR:-$HOME/Library/Application Support/Tsubasa Updates}
feed_prefix=${TSUBASA_FEED_PREFIX:-http://127.0.0.1:8790/}
app="" notarize=false
for a in "$@"; do
  case $a in
    --notarize) notarize=true ;;
    *) app=$a ;;
  esac
done
if [[ -z $app ]]; then
  app=$(/bin/ls -d $TSUBASA_CHROMIUM/dist/*/Tsubasa.app 2>/dev/null | tail -1)
fi
[[ -d $app ]] || { echo "publish-update: no Tsubasa.app (run chromium/package.sh --no-install first)" >&2; exit 1; }
plist="$app/Contents/Info.plist"
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$plist")
/usr/libexec/PlistBuddy -c 'Print :SUFeedURL' "$plist" >/dev/null 2>&1 ||
  { echo "publish-update: $app has no SUFeedURL (packaged without Sparkle?)" >&2; exit 1; }
codesign --verify --deep --strict "$app"
if $notarize; then
  tmp=$(mktemp -d)
  ditto -c -k --keepParent "$app" $tmp/Tsubasa.zip
  xcrun notarytool submit $tmp/Tsubasa.zip --keychain-profile tsubasa --wait
  xcrun stapler staple "$app"
  rm -rf $tmp
fi
mkdir -p "$feed_dir"
ditto -c -k --sequesterRsrc --keepParent "$app" "$feed_dir/Tsubasa-$version.zip"
# Only the newest stays (it's on the internal disk: ~180 MB each).
/bin/ls -t "$feed_dir"/Tsubasa-*.zip | tail -n +2 | while read old; do rm -f "$old"; done
$sparkle/bin/generate_appcast --account tsubasa --maximum-versions 1 --download-url-prefix "$feed_prefix" "$feed_dir"
echo "publish-update: $version in \"$feed_dir/appcast.xml\""
